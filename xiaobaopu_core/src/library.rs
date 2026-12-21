//! 小宝核心 MVP-1：本地 TXT 书架（自研存储、分章、检索）。
//!
//! 这是小宝核心自己的业务模块，不模仿也不依赖原作者核心；接口属于小宝核心
//! 扩展路由 `/api/v1/local/*`，App 接入时走同一套 FFI `request` / loopback。

use std::collections::HashMap;
use std::fs;
use std::io::{Cursor, Read};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

use crate::{json_escape, runtime_dir, BridgeResponse};

const LIBRARY_FILE: &str = "local_library.json";
const MAX_IMPORT_BYTES: usize = 8 * 1024 * 1024;
const MAX_EPUB_BYTES: usize = 32 * 1024 * 1024;
const MAX_EPUB_ENTRY_BYTES: usize = 8 * 1024 * 1024;
const MAX_EPUB_ENTRIES: usize = 4000;
const MAX_BOOKS: usize = 2000;
const MAX_CHAPTERS_PER_BOOK: usize = 20_000;

#[derive(Debug, Clone, Serialize, Deserialize)]
struct LocalChapter {
    title: String,
    content: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct LocalBook {
    id: String,
    title: String,
    author: String,
    added_at: u64,
    chapters: Vec<LocalChapter>,
}

#[derive(Debug, Default, Serialize, Deserialize)]
struct Library {
    books: Vec<LocalBook>,
}

fn library_lock() -> &'static Mutex<()> {
    static LOCK: OnceLock<Mutex<()>> = OnceLock::new();
    LOCK.get_or_init(|| Mutex::new(()))
}

fn library_path(runtime_dir: &Path) -> PathBuf {
    runtime_dir.join(LIBRARY_FILE)
}

fn load(path: &Path) -> Result<Library, String> {
    if !path.exists() {
        return Ok(Library::default());
    }
    let bytes = fs::read(path).map_err(|e| format!("read library failed: {e}"))?;
    serde_json::from_slice(&bytes).map_err(|e| format!("library file is corrupt: {e}"))
}

fn save(path: &Path, library: &Library) -> Result<(), String> {
    let bytes = serde_json::to_vec_pretty(library).map_err(|e| format!("encode library: {e}"))?;
    let tmp = path.with_extension("json.tmp");
    fs::write(&tmp, bytes).map_err(|e| format!("write library temp failed: {e}"))?;
    // Windows 的 rename 不能覆盖已存在目标；先删除旧文件再切换，保留临时文件直到
    // 写入完成。shortcut: 极端掉电瞬间可能缺少旧文件，后续应改成带日志的双文件切换。
    if path.exists() {
        let _ = fs::remove_file(path);
    }
    fs::rename(&tmp, path).map_err(|e| format!("replace library failed: {e}"))
}

fn now_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or_default()
}

fn json_response(status: u16, value: &Value) -> BridgeResponse {
    BridgeResponse::json(status, value.to_string())
}

fn error_response(status: u16, code: &str, message: &str) -> BridgeResponse {
    BridgeResponse::error(status, code, message)
}

fn init_failed() -> BridgeResponse {
    error_response(503, "core_not_initialized", "call init() before using the local library")
}

/// 解析 URL query 中的指定参数（支持 %XX 和 + 空格）。
pub(crate) fn query_param(query: &str, key: &str) -> Option<String> {
    for part in query.split('&') {
        let (name, value) = part.split_once('=').unwrap_or((part, ""));
        if name == key {
            return Some(percent_decode(value));
        }
    }
    None
}

fn percent_decode(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        match bytes[i] {
            b'%' if i + 2 < bytes.len() => {
                let hex = std::str::from_utf8(&bytes[i + 1..i + 3]).ok();
                if let Some(value) = hex.and_then(|h| u8::from_str_radix(h, 16).ok()) {
                    out.push(value);
                    i += 3;
                    continue;
                }
                out.push(b'%');
                i += 1;
            }
            b'+' => {
                out.push(b' ');
                i += 1;
            }
            other => {
                out.push(other);
                i += 1;
            }
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// 判断一行是否为常见中文小说章节标题。
///
/// shortcut: 只识别“第N章/节/回/卷/话”、Chapter N、序章/楔子/尾声/番外等常见标题；
/// 复杂命名或自定义规则需在后续版本引入用户规则文件，而不是猜测。
fn is_chapter_heading(line: &str) -> bool {
    let trimmed = line.trim();
    if trimmed.is_empty() || trimmed.chars().count() > 60 {
        return false;
    }
    if trimmed.starts_with("Chapter ") || trimmed.starts_with("CHAPTER ") {
        return trimmed.chars().nth(8).map(|c| c.is_ascii_digit()).unwrap_or(false);
    }
    if matches!(trimmed, "序章" | "楔子" | "尾声" | "后记" | "番外")
        || trimmed.starts_with("序章 ")
        || trimmed.starts_with("楔子 ")
        || trimmed.starts_with("尾声 ")
        || trimmed.starts_with("番外")
    {
        return true;
    }
    let chars: Vec<char> = trimmed.chars().collect();
    if chars.first() != Some(&'第') {
        return false;
    }
    let limit = chars.len().min(14);
    for i in 1..limit {
        let ch = chars[i];
        if matches!(ch, '章' | '节' | '回' | '卷' | '话') {
            // “第”和单位之间只能出现数字/常见中文数字，避免把普通句子当标题。
            return chars[1..i].iter().all(|c| {
                c.is_ascii_digit()
                    || "零一二三四五六七八九十百千万两〇甲乙丙丁".contains(*c)
                    || *c == ' '
            }) && i > 1;
        }
    }
    false
}

fn split_chapters(content: &str) -> Vec<LocalChapter> {
    let lines: Vec<&str> = content.lines().collect();
    let headings: Vec<usize> = lines
        .iter()
        .enumerate()
        .filter(|(_, line)| is_chapter_heading(line))
        .map(|(index, _)| index)
        .collect();

    if headings.is_empty() {
        let body = lines.join("\n").trim().to_owned();
        if body.is_empty() {
            return Vec::new();
        }
        return vec![LocalChapter {
            title: "正文".to_owned(),
            content: body,
        }];
    }

    let mut chapters = Vec::new();
    let prefix = lines[..headings[0]].join("\n").trim().to_owned();
    if !prefix.is_empty() {
        chapters.push(LocalChapter {
            title: "前言".to_owned(),
            content: prefix,
        });
    }
    for (position, start) in headings.iter().enumerate() {
        let end = headings.get(position + 1).copied().unwrap_or(lines.len());
        let title = lines[*start].trim().to_owned();
        let body = lines[start + 1..end].join("\n").trim().to_owned();
        if body.is_empty() && position + 1 == headings.len() {
            // 末尾空标题没有正文，不生成空章节。
            continue;
        }
        chapters.push(LocalChapter {
            title,
            content: body,
        });
        if chapters.len() >= MAX_CHAPTERS_PER_BOOK {
            break;
        }
    }
    chapters
}

fn short_book_json(book: &LocalBook) -> Value {
    json!({
        "id": book.id,
        "title": book.title,
        "author": book.author,
        "addedAt": book.added_at,
        "chapterCount": book.chapters.len(),
    })
}

fn detail_book_json(book: &LocalBook) -> Value {
    json!({
        "id": book.id,
        "title": book.title,
        "author": book.author,
        "addedAt": book.added_at,
        "chapterCount": book.chapters.len(),
        "chapters": book.chapters.iter().enumerate().map(|(index, chapter)| json!({
            "index": index,
            "title": chapter.title,
            "charCount": chapter.content.chars().count(),
        })).collect::<Vec<_>>(),
    })
}

fn make_id(library: &Library, title: &str) -> String {
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or_default();
    let mut candidate = format!("local_{nanos:x}");
    let mut suffix = 0u32;
    while library.books.iter().any(|b| b.id == candidate) {
        suffix += 1;
        candidate = format!("local_{nanos:x}_{suffix}");
    }
    let _ = title;
    candidate
}

pub(crate) fn handle(
    method: &str,
    path: &str,
    query: &str,
    body: &[u8],
) -> BridgeResponse {
    let Some(runtime_dir) = runtime_dir() else {
        return init_failed();
    };
    let Ok(_guard) = library_lock().lock() else {
        return error_response(500, "library_unavailable", "library lock poisoned");
    };
    let file = library_path(&runtime_dir);
    let mut library = match load(&file) {
        Ok(library) => library,
        Err(message) => return error_response(500, "library_corrupt", &message),
    };

    if path == "/api/v1/local/books/txt" {
        if method != "POST" {
            return error_response(405, "method_not_allowed", "use POST with raw TXT bytes");
        }
        return import_txt_raw(&mut library, &file, query, body);
    }

    if path == "/api/v1/local/books/epub" {
        if method != "POST" {
            return error_response(405, "method_not_allowed", "use POST with raw EPUB bytes");
        }
        return import_epub(&mut library, &file, query, body);
    }

    if path == "/api/v1/local/books" {
        return match method {
            "GET" => json_response(
                200,
                &json!({ "books": library.books.iter().map(short_book_json).collect::<Vec<_>>() }),
            ),
            "POST" => import_book(&mut library, &file, body),
            _ => error_response(405, "method_not_allowed", "use GET or POST"),
        };
    }

    if path == "/api/v1/local/search" {
        if method != "GET" {
            return error_response(405, "method_not_allowed", "use GET");
        }
        let needle = query_param(query, "query").unwrap_or_default();
        let needle = needle.trim().to_lowercase();
        if needle.is_empty() {
            return error_response(400, "bad_request", "query is required");
        }
        return search_library(&library, &needle);
    }

    let Some(rest) = path.strip_prefix("/api/v1/local/books/") else {
        return error_response(404, "not_found", "unknown local library route");
    };
    let mut segments = rest.split('/');
    let Some(book_id) = segments.next().filter(|s| !s.is_empty()) else {
        return error_response(404, "not_found", "missing book id");
    };
    let book_index = library.books.iter().position(|b| b.id == book_id);

    match (method, segments.next(), segments.next()) {
        ("GET", None, None) => match book_index {
            Some(index) => json_response(200, &json!({ "book": detail_book_json(&library.books[index]) })),
            None => error_response(404, "book_not_found", "local book not found"),
        },
        ("DELETE", None, None) => match book_index {
            Some(index) => {
                library.books.remove(index);
                match save(&file, &library) {
                    Ok(()) => json_response(200, &json!({ "deleted": book_id })),
                    Err(message) => error_response(500, "library_write_failed", &message),
                }
            }
            None => error_response(404, "book_not_found", "local book not found"),
        },
        ("GET", Some("chapters"), Some(index_text)) => {
            let Some(book) = book_index.map(|i| &library.books[i]) else {
                return error_response(404, "book_not_found", "local book not found");
            };
            let Ok(index) = index_text.parse::<usize>() else {
                return error_response(400, "bad_request", "chapter index must be a number");
            };
            match book.chapters.get(index) {
                Some(chapter) => json_response(
                    200,
                    &json!({
                        "bookId": book.id,
                        "index": index,
                        "title": chapter.title,
                        "content": chapter.content,
                    }),
                ),
                None => error_response(404, "chapter_not_found", "chapter index out of range"),
            }
        }
        _ => error_response(404, "not_found", "unknown local library route"),
    }
}

/// 读取 Zip 条目并限制解压后的字节数，防止压缩炸弹。
fn read_zip_entry(
    archive: &mut zip::ZipArchive<Cursor<&[u8]>>,
    name: &str,
    max: usize,
) -> Result<Vec<u8>, String> {
    let mut entry = archive
        .by_name(name)
        .map_err(|e| format!("missing EPUB entry {name}: {e}"))?;
    if entry.size() > max as u64 {
        return Err(format!("EPUB entry too large: {name}"));
    }
    let mut buffer = Vec::new();
    entry
        .by_ref()
        .take((max + 1) as u64)
        .read_to_end(&mut buffer)
        .map_err(|e| format!("read EPUB entry {name} failed: {e}"))?;
    if buffer.len() > max {
        return Err(format!("EPUB entry too large: {name}"));
    }
    Ok(buffer)
}

fn read_zip_text(
    archive: &mut zip::ZipArchive<Cursor<&[u8]>>,
    name: &str,
    max: usize,
) -> Result<String, String> {
    let bytes = read_zip_entry(archive, name, max)?;
    Ok(String::from_utf8_lossy(&bytes).into_owned())
}

fn normalize_zip_name(name: &str) -> String {
    name.replace('\\', "/").trim_start_matches("./").to_owned()
}

/// 把 OPF 内相对 href 解析成 Zip 内绝对路径，并处理 ../ 与 %XX。
fn resolve_epub_href(base_dir: &str, href: &str) -> String {
    let without_fragment = href.split('#').next().unwrap_or(href);
    let without_query = without_fragment.split('?').next().unwrap_or(without_fragment);
    let decoded = percent_decode(without_query);
    let mut parts: Vec<&str> = Vec::new();
    for segment in base_dir.split('/').filter(|s| !s.is_empty()) {
        parts.push(segment);
    }
    for segment in decoded.split('/') {
        match segment {
            "" | "." => {}
            ".." => {
                parts.pop();
            }
            other => parts.push(other),
        }
    }
    parts.join("/")
}

fn decode_xml_entities(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut rest = input;
    while let Some(index) = rest.find('&') {
        out.push_str(&rest[..index]);
        rest = &rest[index..];
        let Some(end) = rest.find(';') else {
            out.push_str(rest);
            return out;
        };
        let entity = &rest[1..end];
        let decoded = match entity {
            "amp" => Some('&'),
            "lt" => Some('<'),
            "gt" => Some('>'),
            "quot" => Some('"'),
            "apos" => Some('\''),
            "nbsp" => Some(' '),
            other if other.starts_with("#x") || other.starts_with("#X") => {
                u32::from_str_radix(&other[2..], 16).ok().and_then(char::from_u32)
            }
            other if other.starts_with('#') => {
                other[1..].parse::<u32>().ok().and_then(char::from_u32)
            }
            _ => None,
        };
        match decoded {
            Some(ch) => {
                out.push(ch);
                rest = &rest[end + 1..];
            }
            None => {
                out.push('&');
                rest = &rest[1..];
            }
        }
    }
    out.push_str(rest);
    out
}

/// 去掉 head/script/style 这些不可见块（大小写不敏感，保持字节对齐用 ASCII lowercase）。
fn remove_html_blocks(input: &str, tag: &str) -> String {
    let lower = input.to_ascii_lowercase();
    let open_needle = format!("<{tag}");
    let close_needle = format!("</{tag}>");
    let mut out = String::with_capacity(input.len());
    let mut position = 0;
    while let Some(relative_start) = lower[position..].find(&open_needle) {
        let start = position + relative_start;
        // 避免把 <header> 当成 <head>：检查标签名后面的字符是 '>' 或空白。
        let after_name = start + open_needle.len();
        let boundary_ok = lower[after_name..]
            .chars()
            .next()
            .map(|c| c == '>' || c.is_ascii_whitespace())
            .unwrap_or(false);
        if !boundary_ok {
            out.push_str(&input[position..after_name]);
            position = after_name;
            continue;
        }
        out.push_str(&input[position..start]);
        let Some(relative_end) = lower[start..].find(&close_needle) else {
            // 没有闭合标签：剩余内容属于不可见块，直接结束。
            return out;
        };
        position = start + relative_end + close_needle.len();
    }
    out.push_str(&input[position..]);
    out
}

fn extract_heading(input: &str, tag: &str) -> Option<String> {
    let lower = input.to_ascii_lowercase();
    let open_needle = format!("<{tag}");
    let close_needle = format!("</{tag}>");
    let start = lower.find(&open_needle)?;
    let after_open = lower[start..].find('>')? + start + 1;
    let end = lower[after_open..].find(&close_needle)? + after_open;
    let raw = &input[after_open..end];
    let text = html_fragment_to_text(raw);
    let trimmed = text.trim().to_owned();
    if trimmed.is_empty() { None } else { Some(trimmed.chars().take(120).collect()) }
}

fn extract_epub_chapter_title(input: &str, chapter_index: usize) -> String {
    for tag in ["h1", "h2", "h3", "title"] {
        if let Some(title) = extract_heading(input, tag) {
            return title;
        }
    }
    format!("第{}章", chapter_index)
}

fn html_fragment_to_text(input: &str) -> String {
    let mut out = String::with_capacity(input.len() / 2);
    let bytes = input.as_bytes();
    let mut index = 0;
    while index < bytes.len() {
        if bytes[index] == b'<' {
            if let Some(relative_end) = input[index..].find('>') {
                let tag = &input[index + 1..index + relative_end];
                let trimmed = tag.trim_start_matches('/').trim();
                let name = trimmed
                    .split_whitespace()
                    .next()
                    .unwrap_or("")
                    .trim_end_matches('/')
                    .to_ascii_lowercase();
                if tag.starts_with('/')
                    && matches!(
                        name.as_str(),
                        "p" | "div" | "li" | "h1" | "h2" | "h3" | "h4" | "h5" | "h6"
                            | "tr" | "section" | "article" | "blockquote" | "pre"
                    )
                {
                    out.push('\n');
                } else if !tag.starts_with('/')
                    && matches!(name.as_str(), "br" | "hr" | "p" | "div" | "li" | "tr")
                {
                    out.push('\n');
                }
                index += relative_end + 1;
                continue;
            }
            break;
        }
        if bytes[index] == b'&' {
            if let Some(relative_end) = input[index..].find(';') {
                if relative_end <= 12 {
                    let entity = &input[index..index + relative_end + 1];
                    let decoded = decode_xml_entities(entity);
                    if decoded != entity {
                        out.push_str(&decoded);
                        index += relative_end + 1;
                        continue;
                    }
                }
            }
        }
        let ch = input[index..].chars().next().unwrap_or('\u{FFFD}');
        out.push(ch);
        index += ch.len_utf8();
    }
    out
}

/// 把 XHTML 转成可读纯文本，合并多余空行并去掉每行首尾空白。
pub(crate) fn html_to_plain_text(input: &str) -> String {
    let mut content = input.to_owned();
    for tag in ["head", "script", "style"] {
        content = remove_html_blocks(&content, tag);
    }
    let raw = html_fragment_to_text(&content);
    let mut lines: Vec<String> = Vec::new();
    for line in raw.lines() {
        let collapsed = line.split_whitespace().collect::<Vec<_>>().join(" ");
        let trimmed = collapsed.trim();
        if trimmed.is_empty() {
            if !lines.is_empty() && lines.last().map(|l| !l.is_empty()).unwrap_or(false) {
                lines.push(String::new());
            }
        } else {
            lines.push(trimmed.to_owned());
        }
    }
    while lines.last().map(|l| l.is_empty()).unwrap_or(false) {
        lines.pop();
    }
    lines.join("\n")
}

struct EpubPackage {
    title: String,
    author: String,
    spine_hrefs: Vec<String>,
}

fn parse_epub_package(opf_xml: &str) -> Result<EpubPackage, String> {
    let document = roxmltree::Document::parse(opf_xml)
        .map_err(|e| format!("invalid OPF package document: {e}"))?;
    let root = document.root_element();
    let mut title = String::new();
    let mut author = String::new();
    let mut manifest: HashMap<String, String> = HashMap::new();
    let mut spine_ids: Vec<String> = Vec::new();
    for node in root.descendants().filter(|n| n.is_element()) {
        let name = node.tag_name().name();
        match name {
            "title" if title.is_empty() => {
                title = node.text().unwrap_or("").trim().to_owned();
            }
            "creator" if author.is_empty() => {
                author = node.text().unwrap_or("").trim().to_owned();
            }
            "item" => {
                if let (Some(id), Some(href)) = (node.attribute("id"), node.attribute("href")) {
                    manifest.insert(id.to_owned(), href.to_owned());
                }
            }
            "itemref" => {
                if let Some(idref) = node.attribute("idref") {
                    spine_ids.push(idref.to_owned());
                }
            }
            _ => {}
        }
    }
    let mut spine_hrefs = Vec::new();
    for id in spine_ids {
        if let Some(href) = manifest.get(&id) {
            spine_hrefs.push(href.clone());
        }
    }
    if spine_hrefs.is_empty() {
        // 有些简化 EPUB 没有 spine：退回 manifest 中可识别的 XHTML 文档顺序。
        for href in manifest.values() {
            let lower = href.to_ascii_lowercase();
            if lower.contains(".xhtml") || lower.contains(".html") || lower.contains(".htm") {
                spine_hrefs.push(href.clone());
            }
        }
    }
    Ok(EpubPackage {
        title,
        author,
        spine_hrefs,
    })
}

fn parse_epub_chapters(archive: &mut zip::ZipArchive<Cursor<&[u8]>>) -> Result<EpubPackageChapters, String> {
    let container = read_zip_text(archive, "META-INF/container.xml", 1024 * 1024)?;
    let container_doc = roxmltree::Document::parse(&container)
        .map_err(|e| format!("invalid EPUB container.xml: {e}"))?;
    let opf_path = container_doc
        .descendants()
        .find(|n| n.is_element() && n.tag_name().name() == "rootfile")
        .and_then(|n| n.attribute("full-path"))
        .map(normalize_zip_name)
        .ok_or_else(|| "EPUB container.xml has no rootfile".to_owned())?;
    let opf_xml = read_zip_text(archive, &opf_path, 2 * 1024 * 1024)?;
    let package = parse_epub_package(&opf_xml)?;
    let base_dir = opf_path.rsplit_once('/').map(|(dir, _)| dir).unwrap_or("");
    let mut chapters = Vec::new();
    for href in &package.spine_hrefs {
        let entry_path = resolve_epub_href(base_dir, href);
        let Ok(xhtml) = read_zip_text(archive, &entry_path, MAX_EPUB_ENTRY_BYTES) else {
            continue;
        };
        let content = html_to_plain_text(&xhtml);
        if content.is_empty() {
            continue;
        }
        let title = extract_epub_chapter_title(&xhtml, chapters.len() + 1);
        chapters.push(LocalChapter { title, content });
        if chapters.len() >= MAX_CHAPTERS_PER_BOOK {
            break;
        }
    }
    Ok(EpubPackageChapters { package, chapters })
}

struct EpubPackageChapters {
    package: EpubPackage,
    chapters: Vec<LocalChapter>,
}

/// 自动识别常见中文 TXT 编码：UTF-8（含 BOM）、UTF-16 LE/BE（BOM）、GB18030/GBK。
fn decode_txt_bytes(bytes: &[u8]) -> (String, &'static str) {
    if bytes.starts_with(&[0xEF, 0xBB, 0xBF]) {
        return (String::from_utf8_lossy(&bytes[3..]).into_owned(), "utf-8");
    }
    if bytes.starts_with(&[0xFF, 0xFE]) {
        let (text, _, _) = encoding_rs::UTF_16LE.decode(&bytes[2..]);
        return (text.into_owned(), "utf-16le");
    }
    if bytes.starts_with(&[0xFE, 0xFF]) {
        let (text, _, _) = encoding_rs::UTF_16BE.decode(&bytes[2..]);
        return (text.into_owned(), "utf-16be");
    }
    if let Ok(text) = std::str::from_utf8(bytes) {
        return (text.to_owned(), "utf-8");
    }
    let (text, _, _) = encoding_rs::GB18030.decode(bytes);
    (text.into_owned(), "gb18030")
}

fn import_txt_raw(library: &mut Library, file: &Path, query: &str, body: &[u8]) -> BridgeResponse {
    if body.len() > MAX_IMPORT_BYTES {
        return error_response(413, "payload_too_large", "book content exceeds 8 MiB");
    }
    if library.books.len() >= MAX_BOOKS {
        return error_response(409, "library_full", "local library reached its book limit");
    }
    if body.is_empty() {
        return error_response(400, "bad_request", "TXT body is empty");
    }
    let (content, encoding) = decode_txt_bytes(body);
    if content.trim().is_empty() {
        return error_response(400, "bad_request", "TXT body contains no readable text");
    }
    let query_title = query_param(query, "title").unwrap_or_default();
    let query_author = query_param(query, "author").unwrap_or_default();
    let title = if query_title.trim().is_empty() { "未命名书籍" } else { query_title.trim() };
    let author = query_author.trim();
    if title.chars().count() > 200 || author.chars().count() > 120 {
        return error_response(400, "bad_request", "title or author is too long");
    }
    let chapters = split_chapters(&content);
    if chapters.is_empty() {
        return error_response(400, "bad_request", "content produced no readable chapters");
    }
    let book = LocalBook {
        id: make_id(library, title),
        title: title.to_owned(),
        author: author.to_owned(),
        added_at: now_secs(),
        chapters,
    };
    let summary = detail_book_json(&book);
    library.books.push(book);
    match save(file, library) {
        Ok(()) => json_response(201, &json!({ "book": summary, "encoding": encoding })),
        Err(message) => {
            library.books.pop();
            error_response(500, "library_write_failed", &message)
        }
    }
}

/// 查询本地书是否存在并返回章节数（只读库文件，供阅读进度/书签校验）。
pub(crate) fn local_book_info(runtime_dir: &Path, book_id: &str) -> Result<Option<usize>, String> {
    let library = load(&library_path(runtime_dir))?;
    Ok(library
        .books
        .iter()
        .find(|book| book.id == book_id)
        .map(|book| book.chapters.len()))
}

/// 供在线 OPDS 下载模块调用：在独立的库锁保护下把下载到的 EPUB 字节导入书架。
pub(crate) fn import_epub_download(query: &str, body: &[u8]) -> BridgeResponse {
    let Some(runtime_dir) = runtime_dir() else {
        return init_failed();
    };
    let Ok(_guard) = library_lock().lock() else {
        return error_response(500, "library_unavailable", "library lock poisoned");
    };
    let file = library_path(&runtime_dir);
    let mut library = match load(&file) {
        Ok(library) => library,
        Err(message) => return error_response(500, "library_corrupt", &message),
    };
    import_epub(&mut library, &file, query, body)
}

fn import_epub(library: &mut Library, file: &Path, query: &str, body: &[u8]) -> BridgeResponse {
    if body.len() > MAX_EPUB_BYTES {
        return error_response(413, "payload_too_large", "EPUB exceeds 32 MiB");
    }
    if library.books.len() >= MAX_BOOKS {
        return error_response(409, "library_full", "local library reached its book limit");
    }
    if body.is_empty() {
        return error_response(400, "bad_request", "EPUB body is empty");
    }
    let mut archive = match zip::ZipArchive::new(Cursor::new(body)) {
        Ok(archive) => archive,
        Err(_) => return error_response(400, "invalid_epub", "body is not a readable EPUB/ZIP archive"),
    };
    if archive.len() > MAX_EPUB_ENTRIES {
        return error_response(413, "payload_too_large", "EPUB contains too many entries");
    }
    let parsed = match parse_epub_chapters(&mut archive) {
        Ok(parsed) => parsed,
        Err(message) => return error_response(422, "invalid_epub", &message),
    };
    if parsed.chapters.is_empty() {
        return error_response(422, "unsupported_epub", "EPUB has no readable spine chapters");
    }
    let query_title = query_param(query, "title").unwrap_or_default();
    let query_author = query_param(query, "author").unwrap_or_default();
    let title = if query_title.trim().is_empty() {
        if parsed.package.title.is_empty() { "未命名书籍".to_owned() } else { parsed.package.title }
    } else {
        query_title.trim().to_owned()
    };
    let author = if query_author.trim().is_empty() { parsed.package.author } else { query_author.trim().to_owned() };
    if title.chars().count() > 200 || author.chars().count() > 120 {
        return error_response(400, "bad_request", "title or author is too long");
    }
    let book = LocalBook {
        id: make_id(library, &title),
        title,
        author,
        added_at: now_secs(),
        chapters: parsed.chapters,
    };
    let summary = detail_book_json(&book);
    library.books.push(book);
    match save(file, library) {
        Ok(()) => json_response(201, &json!({ "book": summary })),
        Err(message) => {
            library.books.pop();
            error_response(500, "library_write_failed", &message)
        }
    }
}

fn import_book(library: &mut Library, file: &Path, body: &[u8]) -> BridgeResponse {
    if body.len() > MAX_IMPORT_BYTES {
        return error_response(413, "payload_too_large", "book content exceeds 8 MiB");
    }
    if library.books.len() >= MAX_BOOKS {
        return error_response(409, "library_full", "local library reached its book limit");
    }
    let Ok(value) = serde_json::from_slice::<Value>(body) else {
        return error_response(400, "bad_request", "body must be valid JSON");
    };
    let title = value.get("title").and_then(Value::as_str).unwrap_or("").trim();
    let author = value.get("author").and_then(Value::as_str).unwrap_or("").trim();
    let content = value.get("content").and_then(Value::as_str).unwrap_or("");
    if title.is_empty() {
        return error_response(400, "bad_request", "title is required");
    }
    if title.chars().count() > 200 || author.chars().count() > 120 {
        return error_response(400, "bad_request", "title or author is too long");
    }
    if content.trim().is_empty() {
        return error_response(400, "bad_request", "content is required");
    }
    let chapters = split_chapters(content);
    if chapters.is_empty() {
        return error_response(400, "bad_request", "content produced no readable chapters");
    }
    let book = LocalBook {
        id: make_id(library, title),
        title: title.to_owned(),
        author: author.to_owned(),
        added_at: now_secs(),
        chapters,
    };
    let summary = detail_book_json(&book);
    library.books.push(book);
    match save(file, library) {
        Ok(()) => json_response(201, &json!({ "book": summary })),
        Err(message) => {
            library.books.pop();
            error_response(500, "library_write_failed", &message)
        }
    }
}

fn search_library(library: &Library, needle: &str) -> BridgeResponse {
    let mut results = Vec::new();
    for book in &library.books {
        let title_match = book.title.to_lowercase().contains(needle);
        let author_match = book.author.to_lowercase().contains(needle);
        if title_match || author_match {
            results.push(json!({
                "bookId": book.id,
                "bookTitle": book.title,
                "author": book.author,
                "matchedIn": if title_match { "title" } else { "author" },
            }));
        }
        for (index, chapter) in book.chapters.iter().enumerate() {
            if chapter.title.to_lowercase().contains(needle) {
                results.push(json!({
                    "bookId": book.id,
                    "bookTitle": book.title,
                    "chapterIndex": index,
                    "chapterTitle": chapter.title,
                    "matchedIn": "chapterTitle",
                }));
            } else if chapter.content.to_lowercase().contains(needle) {
                let occurrences = chapter.content.to_lowercase().matches(needle).count();
                results.push(json!({
                    "bookId": book.id,
                    "bookTitle": book.title,
                    "chapterIndex": index,
                    "chapterTitle": chapter.title,
                    "matchedIn": "content",
                    "occurrences": occurrences,
                }));
            }
            if results.len() >= 100 {
                return json_response(200, &json!({ "query": needle, "truncated": true, "results": results }));
            }
        }
    }
    json_response(200, &json!({ "query": needle, "truncated": false, "results": results }))
}

/// JSON 字符串转义复用于错误消息（避免 library 模块重复实现）。
#[allow(dead_code)]
fn escape_for_message(message: &str) -> String {
    json_escape(message)
}
