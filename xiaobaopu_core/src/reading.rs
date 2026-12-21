//! 小宝核心 MVP-4：本地书阅读进度与书签（自研 JSON 持久化）。
//!
//! 进度按本地书 id 记录「章节序号 + 章内偏移」，书签支持备注与章节标题；
//! 全部保存到 runtimeDir/reading_state.json，重启后恢复。

use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

use crate::{library, runtime_dir, BridgeResponse};

const READING_FILE: &str = "reading_state.json";
const MAX_BOOKMARKS_PER_BOOK: usize = 500;

#[derive(Debug, Clone, Serialize, Deserialize)]
struct ProgressEntry {
    book_id: String,
    chapter_index: usize,
    offset: usize,
    updated_at: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct Bookmark {
    id: String,
    book_id: String,
    chapter_index: usize,
    chapter_title: String,
    offset: usize,
    note: String,
    created_at: u64,
}

#[derive(Debug, Default, Serialize, Deserialize)]
struct ReadingState {
    progress: BTreeMap<String, ProgressEntry>,
    bookmarks: Vec<Bookmark>,
}

fn reading_lock() -> &'static Mutex<()> {
    static LOCK: OnceLock<Mutex<()>> = OnceLock::new();
    LOCK.get_or_init(|| Mutex::new(()))
}

fn reading_path(runtime_dir: &Path) -> PathBuf {
    runtime_dir.join(READING_FILE)
}

fn load_state(path: &Path) -> Result<ReadingState, String> {
    if !path.exists() {
        return Ok(ReadingState::default());
    }
    let bytes = fs::read(path).map_err(|e| format!("read reading state failed: {e}"))?;
    serde_json::from_slice(&bytes).map_err(|e| format!("reading state file is corrupt: {e}"))
}

fn save_state(path: &Path, state: &ReadingState) -> Result<(), String> {
    let bytes = serde_json::to_vec_pretty(state).map_err(|e| format!("encode reading state: {e}"))?;
    let tmp = path.with_extension("json.tmp");
    fs::write(&tmp, bytes).map_err(|e| format!("write reading state temp failed: {e}"))?;
    if path.exists() {
        let _ = fs::remove_file(path);
    }
    fs::rename(&tmp, path).map_err(|e| format!("replace reading state failed: {e}"))
}

fn now_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or_default()
}

fn now_millis() -> u128 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis())
        .unwrap_or_default()
}

fn json_response(status: u16, value: &Value) -> BridgeResponse {
    BridgeResponse::json(status, value.to_string())
}

fn error_response(status: u16, code: &str, message: &str) -> BridgeResponse {
    BridgeResponse::error(status, code, message)
}

fn progress_json(entry: &ProgressEntry) -> Value {
    json!({
        "bookId": entry.book_id,
        "chapterIndex": entry.chapter_index,
        "offset": entry.offset,
        "updatedAt": entry.updated_at,
    })
}

fn bookmark_json(bookmark: &Bookmark) -> Value {
    json!({
        "id": bookmark.id,
        "bookId": bookmark.book_id,
        "chapterIndex": bookmark.chapter_index,
        "chapterTitle": bookmark.chapter_title,
        "offset": bookmark.offset,
        "note": bookmark.note,
        "createdAt": bookmark.created_at,
    })
}

fn parse_nonnegative(value: &Value, key: &str) -> Result<usize, String> {
    value
        .get(key)
        .and_then(Value::as_u64)
        .map(|n| n as usize)
        .ok_or_else(|| format!("{key} must be a non-negative integer"))
}

fn validate_against_book(runtime_dir: &Path, book_id: &str, chapter_index: usize) -> Result<(), BridgeResponse> {
    match library::local_book_info(runtime_dir, book_id) {
        Ok(None) => Err(error_response(404, "book_not_found", "local book not found")),
        Err(message) => Err(error_response(500, "library_corrupt", &message)),
        Ok(Some(chapter_count)) => {
            if chapter_index >= chapter_count {
                Err(error_response(400, "bad_request", "chapter index out of range"))
            } else {
                Ok(())
            }
        }
    }
}

pub(crate) fn handle(method: &str, path: &str, _query: &str, body: &[u8]) -> BridgeResponse {
    let Some(runtime_dir) = runtime_dir() else {
        return error_response(503, "core_not_initialized", "call init() before using reading state");
    };
    let Ok(_guard) = reading_lock().lock() else {
        return error_response(500, "reading_state_unavailable", "reading state lock poisoned");
    };
    let file = reading_path(&runtime_dir);
    let mut state = match load_state(&file) {
        Ok(state) => state,
        Err(message) => return error_response(500, "reading_state_corrupt", &message),
    };

    if path == "/api/v1/reading/progress" {
        if method != "GET" {
            return error_response(405, "method_not_allowed", "use GET");
        }
        let mut entries: Vec<&ProgressEntry> = state.progress.values().collect();
        entries.sort_by(|a, b| b.updated_at.cmp(&a.updated_at));
        return json_response(
            200,
            &json!({ "progress": entries.iter().map(|entry| progress_json(entry)).collect::<Vec<_>>() }),
        );
    }

    if let Some(rest) = path.strip_prefix("/api/v1/reading/progress/") {
        let book_id = rest.trim_matches('/');
        if book_id.is_empty() || book_id.contains('/') {
            return error_response(404, "not_found", "invalid progress route");
        }
        return match method {
            "GET" => match state.progress.get(book_id) {
                Some(entry) => json_response(200, &json!({ "progress": progress_json(entry) })),
                None => json_response(200, &json!({ "progress": Value::Null })),
            },
            "PUT" | "POST" => {
                let Ok(value) = serde_json::from_slice::<Value>(body) else {
                    return error_response(400, "bad_request", "body must be valid JSON");
                };
                let chapter_index = match parse_nonnegative(&value, "chapterIndex") {
                    Ok(index) => index,
                    Err(message) => return error_response(400, "bad_request", &message),
                };
                let offset = match value.get("offset") {
                    Some(Value::Null) | None => 0,
                    Some(raw) => match raw.as_u64().map(|n| n as usize) {
                        Some(n) => n,
                        None => return error_response(400, "bad_request", "offset must be a non-negative integer"),
                    },
                };
                if let Err(response) = validate_against_book(&runtime_dir, book_id, chapter_index) {
                    return response;
                }
                let entry = ProgressEntry {
                    book_id: book_id.to_owned(),
                    chapter_index,
                    offset,
                    updated_at: now_secs(),
                };
                let previous = state.progress.insert(book_id.to_owned(), entry.clone());
                match save_state(&file, &state) {
                    Ok(()) => json_response(200, &json!({ "progress": progress_json(&entry) })),
                    Err(message) => {
                        match previous {
                            Some(previous) => {
                                state.progress.insert(book_id.to_owned(), previous);
                            }
                            None => {
                                state.progress.remove(book_id);
                            }
                        }
                        error_response(500, "reading_write_failed", &message)
                    }
                }
            }
            "DELETE" => {
                let removed = state.progress.remove(book_id);
                if removed.is_none() {
                    return json_response(200, &json!({ "deleted": false }));
                }
                match save_state(&file, &state) {
                    Ok(()) => json_response(200, &json!({ "deleted": true })),
                    Err(message) => {
                        if let Some(previous) = removed {
                            state.progress.insert(book_id.to_owned(), previous);
                        }
                        error_response(500, "reading_write_failed", &message)
                    }
                }
            }
            _ => error_response(405, "method_not_allowed", "use GET, PUT or DELETE"),
        };
    }

    if let Some(rest) = path.strip_prefix("/api/v1/reading/bookmarks/") {
        let mut segments = rest.split('/');
        let book_id = segments.next().unwrap_or("");
        if book_id.is_empty() {
            return error_response(404, "not_found", "missing book id");
        }
        let bookmark_id = segments.next().filter(|s| !s.is_empty());
        if segments.next().is_some() {
            return error_response(404, "not_found", "invalid bookmark route");
        }
        return match (method, bookmark_id) {
            ("GET", None) => {
                let bookmarks: Vec<&Bookmark> = state.bookmarks.iter().filter(|b| b.book_id == book_id).collect();
                json_response(
                    200,
                    &json!({ "bookmarks": bookmarks.iter().map(|b| bookmark_json(b)).collect::<Vec<_>>() }),
                )
            }
            ("POST", None) => {
                let Ok(value) = serde_json::from_slice::<Value>(body) else {
                    return error_response(400, "bad_request", "body must be valid JSON");
                };
                let chapter_index = match parse_nonnegative(&value, "chapterIndex") {
                    Ok(index) => index,
                    Err(message) => return error_response(400, "bad_request", &message),
                };
                if let Err(response) = validate_against_book(&runtime_dir, book_id, chapter_index) {
                    return response;
                }
                if state.bookmarks.iter().filter(|b| b.book_id == book_id).count() >= MAX_BOOKMARKS_PER_BOOK {
                    return error_response(409, "bookmark_limit", "too many bookmarks for this book");
                }
                let offset = value.get("offset").and_then(Value::as_u64).map(|n| n as usize).unwrap_or(0);
                let chapter_title = value.get("title").and_then(Value::as_str).unwrap_or("").trim();
                let note = value.get("note").and_then(Value::as_str).unwrap_or("").trim();
                if chapter_title.chars().count() > 200 || note.chars().count() > 500 {
                    return error_response(400, "bad_request", "title or note is too long");
                }
                let bookmark = Bookmark {
                    id: format!("bm_{:x}_{}", now_millis(), state.bookmarks.len()),
                    book_id: book_id.to_owned(),
                    chapter_index,
                    chapter_title: chapter_title.to_owned(),
                    offset,
                    note: note.to_owned(),
                    created_at: now_secs(),
                };
                let summary = bookmark_json(&bookmark);
                state.bookmarks.push(bookmark);
                match save_state(&file, &state) {
                    Ok(()) => json_response(201, &json!({ "bookmark": summary })),
                    Err(message) => {
                        state.bookmarks.pop();
                        error_response(500, "reading_write_failed", &message)
                    }
                }
            }
            ("DELETE", Some(id)) => {
                let Some(position) = state.bookmarks.iter().position(|b| b.book_id == book_id && b.id == id) else {
                    return error_response(404, "bookmark_not_found", "bookmark not found");
                };
                let removed = state.bookmarks.remove(position);
                match save_state(&file, &state) {
                    Ok(()) => json_response(200, &json!({ "deleted": id })),
                    Err(message) => {
                        state.bookmarks.insert(position, removed);
                        error_response(500, "reading_write_failed", &message)
                    }
                }
            }
            _ => error_response(405, "method_not_allowed", "use GET, POST or DELETE"),
        };
    }

    error_response(404, "not_found", "unknown reading route")
}
