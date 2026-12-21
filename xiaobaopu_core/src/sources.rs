//! 小宝核心 MVP-3：Legado 风格书源引擎（MVP 子集，无 JS）。
//!
//! 用户可以导入自己的 JSON 书源，由小宝核心独立完成搜索、详情、目录、正文抓取。
//! 本模块只提供通用抓取能力，不内置任何书源，也不包含破解、签名或绕过付费墙的逻辑。
//!
//! 支持的规则子集：
//! - `bookSourceName` / `bookSourceUrl` / `searchUrl`（`{{key}}` 占位）
//! - `ruleSearch`：`bookList`、`name`、`author`、`bookUrl`、`coverUrl`、`intro`
//! - `ruleBookInfo`：`name`、`author`、`coverUrl`、`intro`、`tocUrl`
//! - `ruleToc`：`chapterList`、`chapterName`、`chapterUrl`
//! - `ruleContent`：`content`
//! - 选择器：`class.X`、`id.X`、`tag.X[.index]`、`css:...`、`@css:...`
//! - 提取器：`text`、`ownText`、`href`、`src`、`html`、`attr:name`；缺省取 text
//! - 不支持：`@js:`、`<js>`、Legado 的复杂正则替换、POST 书源、WebView/登录书源等。

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

use scraper::{ElementRef, Html, Selector};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

use crate::{library, online, runtime_dir, BridgeResponse};

const SOURCES_FILE: &str = "book_sources.json";
const MAX_SOURCES: usize = 500;
const MAX_FETCH_BYTES: usize = 8 * 1024 * 1024;
const MAX_CHAPTERS: usize = 20_000;

#[derive(Debug, Clone, Serialize, Deserialize)]
struct StoredSource {
    id: String,
    name: String,
    url: String,
    source: Value,
}

#[derive(Debug, Default, Serialize, Deserialize)]
struct SourceStore {
    sources: Vec<StoredSource>,
}

fn sources_lock() -> &'static Mutex<()> {
    static LOCK: OnceLock<Mutex<()>> = OnceLock::new();
    LOCK.get_or_init(|| Mutex::new(()))
}

fn sources_path(runtime_dir: &Path) -> PathBuf {
    runtime_dir.join(SOURCES_FILE)
}

/// 书源是否存在（只读书源文件，供书源阅读进度/书签校验）。
pub(crate) fn source_exists(runtime_dir: &Path, source_id: &str) -> Result<bool, String> {
    let store = load_store(&sources_path(runtime_dir))?;
    Ok(store.sources.iter().any(|source| source.id == source_id))
}

fn load_store(path: &Path) -> Result<SourceStore, String> {
    if !path.exists() {
        return Ok(SourceStore::default());
    }
    let bytes = fs::read(path).map_err(|e| format!("read book sources failed: {e}"))?;
    serde_json::from_slice(&bytes).map_err(|e| format!("book sources file is corrupt: {e}"))
}

fn save_store(path: &Path, store: &SourceStore) -> Result<(), String> {
    let bytes = serde_json::to_vec_pretty(store).map_err(|e| format!("encode book sources: {e}"))?;
    let tmp = path.with_extension("json.tmp");
    fs::write(&tmp, bytes).map_err(|e| format!("write book sources temp failed: {e}"))?;
    if path.exists() {
        let _ = fs::remove_file(path);
    }
    fs::rename(&tmp, path).map_err(|e| format!("replace book sources failed: {e}"))
}

fn json_response(status: u16, value: &Value) -> BridgeResponse {
    BridgeResponse::json(status, value.to_string())
}

fn error_response(status: u16, code: &str, message: &str) -> BridgeResponse {
    BridgeResponse::error(status, code, message)
}

fn now_millis() -> u128 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis())
        .unwrap_or_default()
}

fn summary_json(source: &StoredSource) -> Value {
    json!({ "id": source.id, "name": source.name, "url": source.url })
}

fn get_str<'a>(value: &'a Value, key: &str) -> Option<&'a str> {
    value
        .get(key)
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
}

fn rule<'a>(source: &'a Value, section: &str, key: &str) -> Option<&'a str> {
    get_str(source.get(section)?, key)
}

/// 递归检查规则中是否包含本引擎不支持的 JavaScript。
fn check_no_javascript(value: &Value) -> Result<(), String> {
    match value {
        Value::String(text) => {
            if text.contains("@js:") || text.contains("<js>") {
                return Err("JavaScript book source rules are not supported in this MVP".to_owned());
            }
            Ok(())
        }
        Value::Array(items) => {
            for item in items {
                check_no_javascript(item)?;
            }
            Ok(())
        }
        Value::Object(map) => {
            for item in map.values() {
                check_no_javascript(item)?;
            }
            Ok(())
        }
        _ => Ok(()),
    }
}

fn validate_source(value: &Value) -> Result<(String, String), String> {
    let name = get_str(value, "bookSourceName")
        .ok_or_else(|| "bookSourceName is required".to_owned())?;
    if name.chars().count() > 120 {
        return Err("bookSourceName is too long".to_owned());
    }
    let url_text = get_str(value, "bookSourceUrl")
        .ok_or_else(|| "bookSourceUrl is required".to_owned())?;
    let parsed = url::Url::parse(url_text).map_err(|_| "bookSourceUrl is not a valid URL".to_owned())?;
    if !matches!(parsed.scheme(), "http" | "https") {
        return Err("bookSourceUrl must be an http/https URL".to_owned());
    }
    check_no_javascript(value)?;
    Ok((name.to_owned(), parsed.to_string()))
}

// ---- JSON API 书源：JSONPath 子集 ----

#[derive(Clone, Debug)]
enum JsonStep {
    Key(String),
    Wildcard,
    Index(usize),
    NegativeIndex(isize),
}

fn json_path_for(rule_text: &str) -> Option<String> {
    let trimmed = rule_text.trim();
    let path = trimmed
        .strip_prefix("@json:")
        .or_else(|| trimmed.strip_prefix("json:"))
        .unwrap_or(trimmed)
        .trim();
    if path.starts_with('$') {
        Some(path.to_owned())
    } else {
        None
    }
}

fn parse_json_path(path: &str) -> Option<Vec<JsonStep>> {
    let chars: Vec<char> = path.trim().chars().collect();
    if chars.first() != Some(&'$') {
        return None;
    }
    let mut steps = Vec::new();
    let mut index = 1;
    while index < chars.len() {
        match chars[index] {
            '.' => {
                index += 1;
                if chars.get(index) == Some(&'*') {
                    steps.push(JsonStep::Wildcard);
                    index += 1;
                    continue;
                }
                let start = index;
                while index < chars.len()
                    && (chars[index].is_alphanumeric()
                        || matches!(chars[index], '_' | '-' | '$'))
                {
                    index += 1;
                }
                if start == index {
                    return None;
                }
                steps.push(JsonStep::Key(chars[start..index].iter().collect()));
            }
            '[' => {
                index += 1;
                let start = index;
                while index < chars.len() && chars[index] != ']' {
                    index += 1;
                }
                if index >= chars.len() {
                    return None;
                }
                let inner: String = chars[start..index].iter().collect();
                index += 1;
                let inner = inner.trim();
                if inner == "*" {
                    steps.push(JsonStep::Wildcard);
                } else if (inner.starts_with('\'') && inner.ends_with('\''))
                    || (inner.starts_with('"') && inner.ends_with('"'))
                {
                    if inner.len() < 2 {
                        return None;
                    }
                    let key: String = inner[1..inner.len() - 1].to_owned();
                    steps.push(JsonStep::Key(key));
                } else if let Ok(parsed) = inner.parse::<isize>() {
                    if parsed < 0 {
                        steps.push(JsonStep::NegativeIndex(parsed));
                    } else {
                        steps.push(JsonStep::Index(parsed as usize));
                    }
                } else {
                    // 过滤表达式 [?()] / 切片 / 递归等暂不支持。
                    return None;
                }
            }
            _ => return None,
        }
    }
    Some(steps)
}

fn json_path_values(root: &Value, path: &str) -> Vec<Value> {
    let Some(steps) = parse_json_path(path) else {
        return Vec::new();
    };
    let mut current = vec![root.clone()];
    for step in &steps {
        let mut next = Vec::new();
        for value in &current {
            match step {
                JsonStep::Key(key) => {
                    if let Some(child) = value.get(key) {
                        next.push(child.clone());
                    }
                }
                JsonStep::Wildcard => match value {
                    Value::Object(map) => next.extend(map.values().cloned()),
                    Value::Array(items) => next.extend(items.iter().cloned()),
                    _ => {}
                },
                JsonStep::Index(index) => {
                    if let Value::Array(items) = value {
                        if let Some(item) = items.get(*index) {
                            next.push(item.clone());
                        }
                    }
                }
                JsonStep::NegativeIndex(offset) => {
                    if let Value::Array(items) = value {
                        let resolved = items.len() as isize + offset;
                        if resolved >= 0 {
                            if let Some(item) = items.get(resolved as usize) {
                                next.push(item.clone());
                            }
                        }
                    }
                }
            }
        }
        current = next;
    }
    current
}

fn json_value_text(value: &Value) -> String {
    match value {
        Value::Null => String::new(),
        Value::String(text) => text.clone(),
        Value::Bool(flag) => flag.to_string(),
        Value::Number(number) => number.to_string(),
        other => serde_json::to_string(other).unwrap_or_default(),
    }
}

// ---- Legado 风格选择器子集 ----

struct Step {
    css: String,
    index: Option<i32>,
}

fn parse_step(token: &str) -> Option<Step> {
    let token = token.trim();
    if token.is_empty() {
        return None;
    }
    if let Some(css) = token.strip_prefix("css:") {
        let css = css.trim();
        if css.is_empty() {
            return None;
        }
        return Some(Step { css: css.to_owned(), index: None });
    }
    let parts: Vec<&str> = token.split('.').collect();
    match parts.first().copied().unwrap_or("") {
        "class" if parts.len() >= 2 => {
            let class_name = parts[1].trim();
            if class_name.is_empty() {
                return None;
            }
            // 支持 class.foo.1 的索引写法。
            let index = parts.get(2).and_then(|v| v.parse::<i32>().ok());
            Some(Step { css: format!(".{class_name}"), index })
        }
        "id" if parts.len() >= 2 => {
            let id = parts[1].trim();
            if id.is_empty() {
                return None;
            }
            let index = parts.get(2).and_then(|v| v.parse::<i32>().ok());
            Some(Step { css: format!("#{id}"), index })
        }
        "tag" if parts.len() >= 2 => {
            let tag = parts[1].trim();
            if tag.is_empty() {
                return None;
            }
            let index = parts.get(2).and_then(|v| v.parse::<i32>().ok());
            Some(Step { css: tag.to_owned(), index })
        }
        // 没写 class/id/tag 前缀时，如果看起来像 CSS 选择器也接受。
        _ if token.contains(['#', '.', '>', '[', ':', ' ']) => {
            Some(Step { css: token.to_owned(), index: None })
        }
        _ => None,
    }
}

fn is_attr_like(token: &str) -> bool {
    !token.is_empty()
        && !matches!(token, "class" | "id" | "tag" | "css")
        && token
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | ':'))
}

fn is_extractor(token: &str) -> bool {
    matches!(token, "text" | "ownText" | "html" | "href" | "src")
        || token.starts_with("attr:")
        // Legado 中任意 HTML 属性可直接写 `@data-src` / `@content` 等。
        || is_attr_like(token)
}

fn css_matches(html: &str, css: &str) -> Vec<String> {
    let document = Html::parse_document(html);
    let Ok(selector) = Selector::parse(css) else {
        return Vec::new();
    };
    document.select(&selector).map(|element| element.html()).collect()
}

fn pick_index(matches: &[String], index: i32) -> Option<String> {
    let len = matches.len() as i32;
    let resolved = if index < 0 { len + index } else { index };
    if resolved < 0 || resolved >= len {
        None
    } else {
        Some(matches[resolved as usize].clone())
    }
}

fn trimmed_text(element: &ElementRef<'_>, own_only: bool) -> String {
    let text = if own_only {
        element
            .children()
            .filter_map(|child| child.value().as_text().map(|t| t.text.to_string()))
            .collect::<String>()
    } else {
        element.text().collect::<String>()
    };
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn first_fragment_element(fragment: &str) -> Option<String> {
    let document = Html::parse_document(fragment);
    document
        .select(&Selector::parse("body > *").ok()?)
        .next()
        .map(|element| element.html())
        .or_else(|| Some(document.root_element().html()))
}

fn extract_from_fragment(fragment: &str, extractor: Option<&str>) -> Option<String> {
    let element_html = first_fragment_element(fragment)?;
    let document = Html::parse_document(&element_html);
    let element = document.select(&Selector::parse("body > *").ok()?).next()?;
    match extractor.unwrap_or("text") {
        "text" => Some(trimmed_text(&element, false)),
        "ownText" => Some(trimmed_text(&element, true)),
        "html" => Some(element.inner_html()),
        "href" => element.value().attr("href").map(str::trim).filter(|s| !s.is_empty()).map(str::to_owned),
        "src" => element.value().attr("src").map(str::trim).filter(|s| !s.is_empty()).map(str::to_owned),
        other if other.starts_with("attr:") => element
            .value()
            .attr(&other[5..])
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_owned),
        other if is_attr_like(other) => element
            .value()
            .attr(other)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_owned),
        _ => None,
    }
}

/// 从一段 HTML 或某个列表项片段中提取单字段值。
///
/// 支持 Legado 常见字段规则语法：
/// - `ruleA || ruleB`：按顺序尝试备选规则，返回第一个非空结果
/// - `rule##正则##替换`：对提取结果做正则替换（可连续多组 `##`）
fn extract_value(root_html: &str, rule_text: &str) -> Option<String> {
    for alternative in rule_text.split("||") {
        let alternative = alternative.trim();
        if alternative.is_empty() {
            continue;
        }
        if let Some(value) = extract_and_chain(root_html, alternative) {
            if !value.trim().is_empty() {
                return Some(value);
            }
        }
    }
    None
}

/// `ruleA && ruleB`：依次执行多个规则，把各自非空结果按行拼接。
fn extract_and_chain(root_html: &str, rule_text: &str) -> Option<String> {
    let pieces: Vec<&str> = rule_text
        .split("&&")
        .map(str::trim)
        .filter(|piece| !piece.is_empty())
        .collect();
    if pieces.is_empty() {
        return None;
    }
    if pieces.len() == 1 {
        return extract_value_single(root_html, pieces[0]);
    }
    let mut collected = Vec::new();
    for piece in pieces {
        if let Some(value) = extract_value_single(root_html, piece) {
            if !value.trim().is_empty() {
                collected.push(value);
            }
        }
    }
    if collected.is_empty() {
        None
    } else {
        Some(collected.join("\n"))
    }
}

fn extract_value_single(root_html: &str, rule_text: &str) -> Option<String> {
    let mut parts = rule_text.split("##");
    let selector_part = parts.next().unwrap_or(rule_text).trim();
    let raw = extract_value_raw(root_html, selector_part)?;
    let mut current = raw;
    let mut replacements: Vec<&str> = parts.collect();
    // 只有 `##正则` 没有替换文本时等价于替换为空串（删除匹配内容）。
    if replacements.len() % 2 == 1 {
        replacements.push("");
    }
    let mut index = 0;
    while index + 1 < replacements.len() {
        let pattern = replacements[index].trim();
        let replacement = replacements[index + 1];
        index += 2;
        if pattern.is_empty() {
            continue;
        }
        let Ok(regex) = regex::Regex::new(pattern) else {
            continue;
        };
        current = regex.replace_all(&current, replacement).into_owned();
    }
    Some(current.trim().to_owned())
}

fn extract_value_raw(root_html: &str, rule_text: &str) -> Option<String> {
    // JSON API 书源：规则以 `$`（或 `@json:`/`json:` + `$`）开头时按 JSONPath 取值。
    if let Some(path) = json_path_for(rule_text) {
        if let Ok(value) = serde_json::from_str::<Value>(root_html) {
            return json_path_values(&value, &path)
                .into_iter()
                .next()
                .map(|value| json_value_text(&value));
        }
    }
    let tokens: Vec<&str> = rule_text
        .split('@')
        .map(str::trim)
        .filter(|token| !token.is_empty())
        .collect();
    if tokens.is_empty() {
        return None;
    }
    let mut selector_count = tokens.len();
    let extractor = if is_extractor(tokens[tokens.len() - 1]) {
        selector_count -= 1;
        Some(tokens[tokens.len() - 1])
    } else {
        None
    };
    let selectors = &tokens[..selector_count];
    if selectors.is_empty() {
        return extract_from_fragment(root_html, extractor);
    }

    let mut current = vec![root_html.to_owned()];
    for (position, token) in selectors.iter().enumerate() {
        let step = parse_step(token)?;
        let mut next = Vec::new();
        for fragment in &current {
            let matches = css_matches(fragment, &step.css);
            if matches.is_empty() {
                continue;
            }
            if let Some(index) = step.index {
                if let Some(chosen) = pick_index(&matches, index) {
                    next.push(chosen);
                }
            } else if position + 1 == selectors.len() {
                // 字段规则的最后一层没有写索引时取第一个匹配。
                if let Some(first) = matches.first() {
                    next.push(first.clone());
                }
            } else if let Some(first) = matches.first() {
                next.push(first.clone());
            }
        }
        current = next;
        if current.is_empty() {
            return None;
        }
    }
    extract_from_fragment(&current[0], extractor)
}

/// 列表规则：支持 `ruleA && ruleB` 按顺序合并多个选择器的全部匹配。
fn select_list(root_html: &str, rule_text: &str) -> Vec<String> {
    let alternatives: Vec<&str> = rule_text
        .split("&&")
        .map(str::trim)
        .filter(|part| !part.is_empty())
        .collect();
    if alternatives.len() <= 1 {
        return select_list_single(root_html, rule_text);
    }
    let mut merged = Vec::new();
    for alternative in alternatives {
        merged.extend(select_list_single(root_html, alternative));
    }
    merged
}

fn select_list_single(root_html: &str, rule_text: &str) -> Vec<String> {
    // JSON API 书源列表：`$.data.list[*]` 返回对象序列化后的条目字符串。
    if let Some(path) = json_path_for(rule_text) {
        if let Ok(value) = serde_json::from_str::<Value>(root_html) {
            return json_path_values(&value, &path)
                .into_iter()
                .map(|value| json_value_text(&value))
                .filter(|text| !text.is_empty())
                .collect();
        }
    }
    let tokens: Vec<&str> = rule_text
        .split('@')
        .map(str::trim)
        .filter(|token| !token.is_empty())
        .collect();
    if tokens.is_empty() {
        return Vec::new();
    }
    let steps: Vec<Step> = tokens.iter().filter_map(|token| parse_step(token)).collect();
    if steps.is_empty() {
        return Vec::new();
    }
    let mut current = vec![root_html.to_owned()];
    for (position, step) in steps.iter().enumerate() {
        let is_last = position + 1 == steps.len();
        let mut next = Vec::new();
        for fragment in &current {
            let matches = css_matches(fragment, &step.css);
            if matches.is_empty() {
                continue;
            }
            if let Some(index) = step.index {
                if let Some(chosen) = pick_index(&matches, index) {
                    next.push(chosen);
                }
            } else if is_last {
                next.extend(matches);
            } else if let Some(first) = matches.first() {
                next.push(first.clone());
            }
        }
        current = next;
        if current.is_empty() {
            break;
        }
    }
    current
}

// ---- 抓取与解析 ----

fn decode_html(bytes: &[u8]) -> String {
    if let Ok(text) = std::str::from_utf8(bytes) {
        return text.to_owned();
    }
    let (text, _, _) = encoding_rs::GB18030.decode(bytes);
    text.into_owned()
}

fn fetch_html(url: &str) -> Result<String, String> {
    let bytes = online::fetch_bytes(
        url,
        MAX_FETCH_BYTES,
        "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
    )?;
    Ok(decode_html(&bytes))
}

fn encode_query_component(input: &str) -> String {
    let mut out = String::new();
    for byte in input.as_bytes() {
        match byte {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => out.push(*byte as char),
            b' ' => out.push_str("%20"),
            other => out.push_str(&format!("%{other:02X}")),
        }
    }
    out
}

fn resolve_url(base: &str, href: &str) -> Option<String> {
    let base = url::Url::parse(base).ok()?;
    let resolved = base.join(href.trim()).ok()?;
    if matches!(resolved.scheme(), "http" | "https") {
        Some(resolved.to_string())
    } else {
        None
    }
}

fn validate_remote(url_text: &str) -> Result<(), String> {
    let parsed = url::Url::parse(url_text.trim()).map_err(|_| "invalid URL".to_owned())?;
    if !matches!(parsed.scheme(), "http" | "https") {
        return Err("only http/https URLs are allowed".to_owned());
    }
    Ok(())
}

fn source_for<'a>(store: &'a SourceStore, id: &str) -> Option<&'a StoredSource> {
    store.sources.iter().find(|source| source.id == id)
}

fn build_search_url(source: &Value, base_url: &str, key: &str) -> Result<String, String> {
    let raw = get_str(source, "searchUrl").ok_or_else(|| "searchUrl is required".to_owned())?;
    // Legado 可能用 && 提供多条搜索地址；MVP 只取第一条。
    let first = raw.split("&&").next().unwrap_or(raw).trim();
    if first.starts_with("@js:") || first.contains("<js>") {
        return Err("JavaScript searchUrl is not supported".to_owned());
    }
    let replaced = first
        .replace("{{key}}", &encode_query_component(key))
        .replace("{{page}}", "1");
    let base = url::Url::parse(base_url).map_err(|_| "invalid bookSourceUrl".to_owned())?;
    let joined = base.join(&replaced).map_err(|_| "invalid searchUrl".to_owned())?;
    if !matches!(joined.scheme(), "http" | "https") {
        return Err("searchUrl must resolve to http/https".to_owned());
    }
    Ok(joined.to_string())
}

pub(crate) fn handle(method: &str, path: &str, query: &str, body: &[u8]) -> BridgeResponse {
    let Some(runtime_dir) = runtime_dir() else {
        return error_response(503, "core_not_initialized", "call init() before using book sources");
    };
    let Ok(_guard) = sources_lock().lock() else {
        return error_response(500, "source_store_unavailable", "book source lock poisoned");
    };
    let file = sources_path(&runtime_dir);
    let mut store = match load_store(&file) {
        Ok(store) => store,
        Err(message) => return error_response(500, "source_store_corrupt", &message),
    };

    if path == "/api/v1/sources" {
        return match method {
            "GET" => json_response(
                200,
                &json!({ "sources": store.sources.iter().map(summary_json).collect::<Vec<_>>() }),
            ),
            "POST" => import_sources(&mut store, &file, body),
            _ => error_response(405, "method_not_allowed", "use GET or POST"),
        };
    }

    let Some(rest) = path.strip_prefix("/api/v1/sources/") else {
        return error_response(404, "not_found", "unknown book source route");
    };
    let mut segments = rest.split('/');
    let Some(source_id) = segments.next().filter(|s| !s.is_empty()) else {
        return error_response(404, "not_found", "missing source id");
    };

    match (method, segments.next(), segments.next()) {
        ("DELETE", None, None) => match source_for(&store, source_id) {
            None => error_response(404, "source_not_found", "book source not found"),
            Some(existing) => {
                let removed = existing.clone();
                store.sources.retain(|source| source.id != source_id);
                match save_store(&file, &store) {
                    Ok(()) => json_response(200, &json!({ "deleted": removed.id })),
                    Err(message) => error_response(500, "source_write_failed", &message),
                }
            }
        },
        ("GET", Some("search"), None) => {
            let Some(stored) = source_for(&store, source_id) else {
                return error_response(404, "source_not_found", "book source not found");
            };
            let key = crate::library::query_param(query, "key").unwrap_or_default();
            let key = key.trim();
            if key.is_empty() {
                return error_response(400, "bad_request", "key is required");
            }
            if key.chars().count() > 100 {
                return error_response(400, "bad_request", "key is too long");
            }
            let search_url = match build_search_url(&stored.source, &stored.url, key) {
                Ok(url) => url,
                Err(message) => return error_response(422, "invalid_source", &message),
            };
            let html = match fetch_html(&search_url) {
                Ok(html) => html,
                Err(message) => return error_response(502, "upstream_fetch_failed", &message),
            };
            let Some(book_list_rule) = rule(&stored.source, "ruleSearch", "bookList") else {
                return error_response(422, "missing_rule", "ruleSearch.bookList is required");
            };
            let items = select_list(&html, book_list_rule);
            let mut results = Vec::new();
            for item in items {
                let name = rule(&stored.source, "ruleSearch", "name")
                    .and_then(|selector| extract_value(&item, selector))
                    .unwrap_or_default();
                if name.is_empty() {
                    continue;
                }
                let author = rule(&stored.source, "ruleSearch", "author")
                    .and_then(|selector| extract_value(&item, selector))
                    .unwrap_or_default();
                let book_url = rule(&stored.source, "ruleSearch", "bookUrl")
                    .and_then(|selector| extract_value(&item, selector))
                    .and_then(|href| resolve_url(&search_url, &href));
                let cover_url = rule(&stored.source, "ruleSearch", "coverUrl")
                    .and_then(|selector| extract_value(&item, selector))
                    .and_then(|src| resolve_url(&search_url, &src));
                let intro = rule(&stored.source, "ruleSearch", "intro")
                    .and_then(|selector| extract_value(&item, selector))
                    .unwrap_or_default();
                results.push(json!({
                    "name": name,
                    "author": author,
                    "bookUrl": book_url,
                    "coverUrl": cover_url,
                    "intro": intro,
                }));
                if results.len() >= 200 {
                    break;
                }
            }
            json_response(
                200,
                &json!({ "sourceId": stored.id, "query": key, "results": results }),
            )
        }
        ("GET", Some("book"), None) => {
            let Some(stored) = source_for(&store, source_id) else {
                return error_response(404, "source_not_found", "book source not found");
            };
            let Some(book_url) = crate::library::query_param(query, "url") else {
                return error_response(400, "bad_request", "url is required");
            };
            if let Err(message) = validate_remote(&book_url) {
                return error_response(400, "bad_request", &message);
            }
            let html = match fetch_html(&book_url) {
                Ok(html) => html,
                Err(message) => return error_response(502, "upstream_fetch_failed", &message),
            };
            let extract = |key: &str| {
                rule(&stored.source, "ruleBookInfo", key).and_then(|selector| extract_value(&html, selector))
            };
            let name = extract("name").unwrap_or_default();
            if name.is_empty() {
                return error_response(422, "invalid_source", "ruleBookInfo.name returned no text");
            }
            let author = extract("author").unwrap_or_default();
            let intro = extract("intro").unwrap_or_default();
            let cover_url = extract("coverUrl").and_then(|src| resolve_url(&book_url, &src));
            let toc_url = extract("tocUrl")
                .and_then(|href| resolve_url(&book_url, &href))
                .unwrap_or_else(|| book_url.clone());
            json_response(
                200,
                &json!({
                    "sourceId": stored.id,
                    "book": {
                        "name": name,
                        "author": author,
                        "intro": intro,
                        "coverUrl": cover_url,
                        "tocUrl": toc_url,
                        "bookUrl": book_url,
                    }
                }),
            )
        }
        ("GET", Some("toc"), None) => {
            let Some(stored) = source_for(&store, source_id) else {
                return error_response(404, "source_not_found", "book source not found");
            };
            let Some(toc_url) = crate::library::query_param(query, "url") else {
                return error_response(400, "bad_request", "url is required");
            };
            if let Err(message) = validate_remote(&toc_url) {
                return error_response(400, "bad_request", &message);
            }
            let html = match fetch_html(&toc_url) {
                Ok(html) => html,
                Err(message) => return error_response(502, "upstream_fetch_failed", &message),
            };
            let Some(chapter_list_rule) = rule(&stored.source, "ruleToc", "chapterList") else {
                return error_response(422, "missing_rule", "ruleToc.chapterList is required");
            };
            let items = select_list(&html, chapter_list_rule);
            let mut chapters = Vec::new();
            for item in items {
                let Some(name) = rule(&stored.source, "ruleToc", "chapterName")
                    .and_then(|selector| extract_value(&item, selector))
                else {
                    continue;
                };
                let Some(href) = rule(&stored.source, "ruleToc", "chapterUrl")
                    .and_then(|selector| extract_value(&item, selector))
                else {
                    continue;
                };
                let Some(resolved) = resolve_url(&toc_url, &href) else {
                    continue;
                };
                chapters.push(json!({
                    "index": chapters.len(),
                    "title": name,
                    "url": resolved,
                }));
                if chapters.len() >= MAX_CHAPTERS {
                    break;
                }
            }
            if chapters.is_empty() {
                return error_response(422, "invalid_source", "ruleToc returned no chapters");
            }
            json_response(
                200,
                &json!({ "sourceId": stored.id, "tocUrl": toc_url, "chapters": chapters }),
            )
        }
        ("GET", Some("content"), None) => {
            let Some(stored) = source_for(&store, source_id) else {
                return error_response(404, "source_not_found", "book source not found");
            };
            let Some(chapter_url) = crate::library::query_param(query, "url") else {
                return error_response(400, "bad_request", "url is required");
            };
            if let Err(message) = validate_remote(&chapter_url) {
                return error_response(400, "bad_request", &message);
            }
            let Some(content_rule) = rule(&stored.source, "ruleContent", "content") else {
                return error_response(422, "missing_rule", "ruleContent.content is required");
            };
            let html = match fetch_html(&chapter_url) {
                Ok(html) => html,
                Err(message) => return error_response(502, "upstream_fetch_failed", &message),
            };
            let Some(raw) = extract_value(&html, content_rule) else {
                return error_response(422, "invalid_source", "ruleContent.content returned no text");
            };
            let content = library::html_to_plain_text(&raw);
            if content.trim().is_empty() {
                return error_response(422, "empty_content", "chapter content is empty");
            }
            json_response(
                200,
                &json!({ "sourceId": stored.id, "url": chapter_url, "content": content }),
            )
        }
        _ => error_response(404, "not_found", "unknown book source route"),
    }
}

fn import_sources(store: &mut SourceStore, file: &Path, body: &[u8]) -> BridgeResponse {
    let Ok(value) = serde_json::from_slice::<Value>(body) else {
        return error_response(400, "bad_request", "body must be valid JSON");
    };
    let entries: Vec<Value> = match value {
        Value::Array(items) => items,
        Value::Object(_) => vec![value],
        _ => return error_response(400, "bad_request", "body must be a JSON object or array of book sources"),
    };
    if entries.is_empty() {
        return error_response(400, "bad_request", "no book sources provided");
    }
    if store.sources.len() + entries.len() > MAX_SOURCES {
        return error_response(409, "source_limit", "too many book sources");
    }
    let mut prepared = Vec::new();
    for entry in &entries {
        let (name, url) = match validate_source(entry) {
            Ok(pair) => pair,
            Err(message) => return error_response(400, "invalid_source", &message),
        };
        if store.sources.iter().any(|existing| existing.url == url)
            || prepared.iter().any(|(_, existing_url, _): &(String, String, Value)| existing_url == &url)
        {
            return error_response(409, "source_already_exists", "a book source with the same bookSourceUrl already exists");
        }
        prepared.push((name, url, entry.clone()));
    }
    let before = store.sources.len();
    let start = now_millis();
    let mut summaries = Vec::new();
    for (offset, (name, url, source)) in prepared.into_iter().enumerate() {
        let stored = StoredSource {
            id: format!("src_{:x}_{}", start, offset),
            name,
            url,
            source,
        };
        summaries.push(summary_json(&stored));
        store.sources.push(stored);
    }
    match save_store(file, store) {
        Ok(()) => json_response(201, &json!({ "sources": summaries })),
        Err(message) => {
            store.sources.truncate(before);
            error_response(500, "source_write_failed", &message)
        }
    }
}
