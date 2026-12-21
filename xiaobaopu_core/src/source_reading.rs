//! 小宝核心 MVP-4b：书源（在线书源引擎）阅读进度与书签。
//!
//! 书源章节没有本地书 id，这里按 `sourceId + bookUrl` 维度记录进度与书签，
//! 持久化到 runtimeDir/source_reading_state.json。

use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

use crate::{library, runtime_dir, sources, BridgeResponse};

const STATE_FILE: &str = "source_reading_state.json";
const MAX_BOOKMARKS_PER_BOOK: usize = 500;

#[derive(Debug, Clone, Serialize, Deserialize)]
struct SourceProgress {
    source_id: String,
    book_url: String,
    chapter_url: String,
    chapter_index: usize,
    chapter_title: String,
    offset: usize,
    updated_at: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct SourceBookmark {
    id: String,
    source_id: String,
    book_url: String,
    chapter_url: String,
    chapter_index: usize,
    chapter_title: String,
    offset: usize,
    note: String,
    created_at: u64,
}

#[derive(Debug, Default, Serialize, Deserialize)]
struct SourceReadingState {
    progress: BTreeMap<String, SourceProgress>,
    bookmarks: Vec<SourceBookmark>,
}

fn state_lock() -> &'static Mutex<()> {
    static LOCK: OnceLock<Mutex<()>> = OnceLock::new();
    LOCK.get_or_init(|| Mutex::new(()))
}

fn state_path(runtime_dir: &Path) -> PathBuf {
    runtime_dir.join(STATE_FILE)
}

fn load_state(path: &Path) -> Result<SourceReadingState, String> {
    if !path.exists() {
        return Ok(SourceReadingState::default());
    }
    let bytes = fs::read(path).map_err(|e| format!("read source reading state failed: {e}"))?;
    serde_json::from_slice(&bytes).map_err(|e| format!("source reading state is corrupt: {e}"))
}

fn save_state(path: &Path, state: &SourceReadingState) -> Result<(), String> {
    let bytes = serde_json::to_vec_pretty(state).map_err(|e| format!("encode source reading state: {e}"))?;
    let tmp = path.with_extension("json.tmp");
    fs::write(&tmp, bytes).map_err(|e| format!("write source reading temp failed: {e}"))?;
    if path.exists() {
        let _ = fs::remove_file(path);
    }
    fs::rename(&tmp, path).map_err(|e| format!("replace source reading state failed: {e}"))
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

fn key_of(source_id: &str, book_url: &str) -> String {
    format!("{source_id}\n{book_url}")
}

fn progress_json(entry: &SourceProgress) -> Value {
    json!({
        "sourceId": entry.source_id,
        "bookUrl": entry.book_url,
        "chapterUrl": entry.chapter_url,
        "chapterIndex": entry.chapter_index,
        "chapterTitle": entry.chapter_title,
        "offset": entry.offset,
        "updatedAt": entry.updated_at,
    })
}

fn bookmark_json(bookmark: &SourceBookmark) -> Value {
    json!({
        "id": bookmark.id,
        "sourceId": bookmark.source_id,
        "bookUrl": bookmark.book_url,
        "chapterUrl": bookmark.chapter_url,
        "chapterIndex": bookmark.chapter_index,
        "chapterTitle": bookmark.chapter_title,
        "offset": bookmark.offset,
        "note": bookmark.note,
        "createdAt": bookmark.created_at,
    })
}

fn validate_url(raw: &str, label: &str) -> Result<String, String> {
    let parsed = url::Url::parse(raw.trim()).map_err(|_| format!("{label} is not a valid URL"))?;
    if !matches!(parsed.scheme(), "http" | "https") {
        return Err(format!("{label} must be http/https"));
    }
    Ok(parsed.to_string())
}

fn nonnegative(value: &Value, key: &str) -> Result<usize, String> {
    value
        .get(key)
        .and_then(Value::as_u64)
        .map(|n| n as usize)
        .ok_or_else(|| format!("{key} must be a non-negative integer"))
}

pub(crate) fn handle(method: &str, path: &str, query: &str, body: &[u8]) -> BridgeResponse {
    let Some(runtime_dir) = runtime_dir() else {
        return error_response(503, "core_not_initialized", "call init() before using source reading state");
    };
    let Ok(_guard) = state_lock().lock() else {
        return error_response(500, "source_reading_unavailable", "source reading lock poisoned");
    };
    let file = state_path(&runtime_dir);
    let mut state = match load_state(&file) {
        Ok(state) => state,
        Err(message) => return error_response(500, "source_reading_corrupt", &message),
    };

    if path == "/api/v1/reading/source/progress" {
        let Some(source_id) = library::query_param(query, "sourceId") else {
            return error_response(400, "bad_request", "sourceId is required");
        };
        let Some(book_url) = library::query_param(query, "bookUrl") else {
            return error_response(400, "bad_request", "bookUrl is required");
        };
        if let Err(message) = validate_url(&book_url, "bookUrl") {
            return error_response(400, "bad_request", &message);
        }
        let Ok(exists) = sources::source_exists(&runtime_dir, &source_id) else {
            return error_response(500, "source_store_corrupt", "read book sources failed");
        };
        if !exists {
            return error_response(404, "source_not_found", "book source not found");
        }
        let key = key_of(&source_id, &book_url);
        return match method {
            "GET" => match state.progress.get(&key) {
                Some(entry) => json_response(200, &json!({ "progress": progress_json(entry) })),
                None => json_response(200, &json!({ "progress": Value::Null })),
            },
            "PUT" | "POST" => {
                let Ok(value) = serde_json::from_slice::<Value>(body) else {
                    return error_response(400, "bad_request", "body must be valid JSON");
                };
                let chapter_url = match value.get("chapterUrl").and_then(Value::as_str) {
                    Some(raw) => match validate_url(raw, "chapterUrl") {
                        Ok(url) => url,
                        Err(message) => return error_response(400, "bad_request", &message),
                    },
                    None => return error_response(400, "bad_request", "chapterUrl is required"),
                };
                let chapter_index = match nonnegative(&value, "chapterIndex") {
                    Ok(index) => index,
                    Err(message) => return error_response(400, "bad_request", &message),
                };
                let chapter_title = value.get("chapterTitle").and_then(Value::as_str).unwrap_or("").trim();
                if chapter_title.chars().count() > 200 {
                    return error_response(400, "bad_request", "chapterTitle is too long");
                }
                let offset = value.get("offset").and_then(Value::as_u64).map(|n| n as usize).unwrap_or(0);
                let entry = SourceProgress {
                    source_id: source_id.clone(),
                    book_url: book_url.clone(),
                    chapter_url,
                    chapter_index,
                    chapter_title: chapter_title.to_owned(),
                    offset,
                    updated_at: now_secs(),
                };
                let previous = state.progress.insert(key.clone(), entry.clone());
                match save_state(&file, &state) {
                    Ok(()) => json_response(200, &json!({ "progress": progress_json(&entry) })),
                    Err(message) => {
                        match previous {
                            Some(previous) => {
                                state.progress.insert(key, previous);
                            }
                            None => {
                                state.progress.remove(&key);
                            }
                        }
                        error_response(500, "source_reading_write_failed", &message)
                    }
                }
            }
            "DELETE" => {
                let removed = state.progress.remove(&key);
                if removed.is_none() {
                    return json_response(200, &json!({ "deleted": false }));
                }
                match save_state(&file, &state) {
                    Ok(()) => json_response(200, &json!({ "deleted": true })),
                    Err(message) => {
                        if let Some(previous) = removed {
                            state.progress.insert(key, previous);
                        }
                        error_response(500, "source_reading_write_failed", &message)
                    }
                }
            }
            _ => error_response(405, "method_not_allowed", "use GET, PUT or DELETE"),
        };
    }

    if path == "/api/v1/reading/source/bookmarks" {
        let Some(source_id) = library::query_param(query, "sourceId") else {
            return error_response(400, "bad_request", "sourceId is required");
        };
        let Some(book_url) = library::query_param(query, "bookUrl") else {
            return error_response(400, "bad_request", "bookUrl is required");
        };
        if let Err(message) = validate_url(&book_url, "bookUrl") {
            return error_response(400, "bad_request", &message);
        }
        let Ok(exists) = sources::source_exists(&runtime_dir, &source_id) else {
            return error_response(500, "source_store_corrupt", "read book sources failed");
        };
        if !exists {
            return error_response(404, "source_not_found", "book source not found");
        }
        return match method {
            "GET" => {
                let bookmarks: Vec<&SourceBookmark> = state
                    .bookmarks
                    .iter()
                    .filter(|b| b.source_id == source_id && b.book_url == book_url)
                    .collect();
                json_response(
                    200,
                    &json!({ "bookmarks": bookmarks.iter().map(|b| bookmark_json(b)).collect::<Vec<_>>() }),
                )
            }
            "POST" => {
                let Ok(value) = serde_json::from_slice::<Value>(body) else {
                    return error_response(400, "bad_request", "body must be valid JSON");
                };
                let chapter_url = match value.get("chapterUrl").and_then(Value::as_str) {
                    Some(raw) => match validate_url(raw, "chapterUrl") {
                        Ok(url) => url,
                        Err(message) => return error_response(400, "bad_request", &message),
                    },
                    None => return error_response(400, "bad_request", "chapterUrl is required"),
                };
                let chapter_index = match nonnegative(&value, "chapterIndex") {
                    Ok(index) => index,
                    Err(message) => return error_response(400, "bad_request", &message),
                };
                if state
                    .bookmarks
                    .iter()
                    .filter(|b| b.source_id == source_id && b.book_url == book_url)
                    .count()
                    >= MAX_BOOKMARKS_PER_BOOK
                {
                    return error_response(409, "bookmark_limit", "too many bookmarks for this book");
                }
                let chapter_title = value.get("chapterTitle").and_then(Value::as_str).unwrap_or("").trim();
                let note = value.get("note").and_then(Value::as_str).unwrap_or("").trim();
                if chapter_title.chars().count() > 200 || note.chars().count() > 500 {
                    return error_response(400, "bad_request", "chapterTitle or note is too long");
                }
                let offset = value.get("offset").and_then(Value::as_u64).map(|n| n as usize).unwrap_or(0);
                let bookmark = SourceBookmark {
                    id: format!("sbm_{:x}_{}", now_millis(), state.bookmarks.len()),
                    source_id: source_id.clone(),
                    book_url: book_url.clone(),
                    chapter_url,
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
                        error_response(500, "source_reading_write_failed", &message)
                    }
                }
            }
            _ => error_response(405, "method_not_allowed", "use GET or POST"),
        };
    }

    if let Some(bookmark_id) = path.strip_prefix("/api/v1/reading/source/bookmarks/") {
        if method != "DELETE" {
            return error_response(405, "method_not_allowed", "use DELETE");
        }
        let bookmark_id = bookmark_id.trim_matches('/');
        if bookmark_id.is_empty() || bookmark_id.contains('/') {
            return error_response(404, "not_found", "invalid bookmark route");
        }
        let Some(source_id) = library::query_param(query, "sourceId") else {
            return error_response(400, "bad_request", "sourceId is required");
        };
        let Some(book_url) = library::query_param(query, "bookUrl") else {
            return error_response(400, "bad_request", "bookUrl is required");
        };
        let Some(position) = state
            .bookmarks
            .iter()
            .position(|b| b.id == bookmark_id && b.source_id == source_id && b.book_url == book_url)
        else {
            return error_response(404, "bookmark_not_found", "bookmark not found");
        };
        let removed = state.bookmarks.remove(position);
        return match save_state(&file, &state) {
            Ok(()) => json_response(200, &json!({ "deleted": bookmark_id })),
            Err(message) => {
                state.bookmarks.insert(position, removed);
                error_response(500, "source_reading_write_failed", &message)
            }
        };
    }

    error_response(404, "not_found", "unknown source reading route")
}
