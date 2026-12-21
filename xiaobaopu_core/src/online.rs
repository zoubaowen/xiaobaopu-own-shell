//! 小宝核心 MVP-2：自研在线书库接入 —— OPDS（Atom）目录浏览与下载导入。
//!
//! 首期只对接标准 OPDS 目录（如古腾堡计划等公共领域书库或用户自建 OPDS），
//! 不抓取任何需要破解、签名或绕过付费墙的第三方平台接口。用户显式添加目录并
//! 发起下载，下载到的 EPUB 交给本地书架模块解析入库。

use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

use crate::{library, runtime_dir, BridgeResponse};

const CATALOGS_FILE: &str = "online_catalogs.json";
const MAX_FEED_BYTES: usize = 4 * 1024 * 1024;
const MAX_EPUB_BYTES: usize = 32 * 1024 * 1024;

/// 内置公共领域书库（OPDS）。用户可以删除/忽略，也可以添加自己的 OPDS 地址。
const BUILTIN_CATALOGS: &[(&str, &str, &str)] = &[(
    "gutenberg",
    "古腾堡计划（公共领域）",
    "https://www.gutenberg.org/ebooks.opds/",
)];

#[derive(Debug, Clone, Serialize, Deserialize)]
struct StoredCatalog {
    id: String,
    title: String,
    url: String,
}

#[derive(Debug, Default, Serialize, Deserialize)]
struct CatalogStore {
    catalogs: Vec<StoredCatalog>,
}

fn catalogs_lock() -> &'static Mutex<()> {
    static LOCK: OnceLock<Mutex<()>> = OnceLock::new();
    LOCK.get_or_init(|| Mutex::new(()))
}

fn catalogs_path(runtime_dir: &Path) -> PathBuf {
    runtime_dir.join(CATALOGS_FILE)
}

fn load_store(path: &Path) -> Result<CatalogStore, String> {
    if !path.exists() {
        return Ok(CatalogStore::default());
    }
    let bytes = fs::read(path).map_err(|e| format!("read catalog store failed: {e}"))?;
    serde_json::from_slice(&bytes).map_err(|e| format!("catalog store is corrupt: {e}"))
}

fn save_store(path: &Path, store: &CatalogStore) -> Result<(), String> {
    let bytes = serde_json::to_vec_pretty(store).map_err(|e| format!("encode catalog store: {e}"))?;
    let tmp = path.with_extension("json.tmp");
    fs::write(&tmp, bytes).map_err(|e| format!("write catalog temp failed: {e}"))?;
    if path.exists() {
        let _ = fs::remove_file(path);
    }
    fs::rename(&tmp, path).map_err(|e| format!("replace catalog store failed: {e}"))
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

/// 只允许 http/https，拒绝 file/javascript/data 等本地或脚本协议。
///
/// shortcut: 没有做完整的私网地址/重定向拦截（用户可在局域网自建 OPDS 书库），
/// 后续如果需要把目录来源开放给不可信第三方，再补 SSRF 白名单。
fn validate_remote_url(raw: &str) -> Result<url::Url, String> {
    let parsed = url::Url::parse(raw.trim()).map_err(|_| "invalid URL".to_owned())?;
    if !matches!(parsed.scheme(), "http" | "https") {
        return Err("only http/https URLs are allowed".to_owned());
    }
    if parsed.host_str().map(|h| h.is_empty()).unwrap_or(true) {
        return Err("URL must include a host".to_owned());
    }
    Ok(parsed)
}

fn build_agent() -> ureq::Agent {
    ureq::AgentBuilder::new()
        .timeout_connect(Duration::from_secs(8))
        .timeout_read(Duration::from_secs(20))
        .timeout_write(Duration::from_secs(10))
        .build()
}

fn read_limited(reader: impl Read, max: usize) -> Result<Vec<u8>, String> {
    let mut buffer = Vec::new();
    reader
        .take((max + 1) as u64)
        .read_to_end(&mut buffer)
        .map_err(|e| format!("read response failed: {e}"))?;
    if buffer.len() > max {
        return Err("response body too large".to_owned());
    }
    Ok(buffer)
}

pub(crate) fn fetch_bytes(url: &str, max: usize, accept: &str) -> Result<Vec<u8>, String> {
    let parsed = validate_remote_url(url)?;
    let response = build_agent()
        .get(parsed.as_str())
        .set("User-Agent", "xiaobaopu_core/0.1 (OPDS reader)")
        .set("Accept", accept)
        .call()
        .map_err(|e| format!("request failed: {e}"))?;
    let status = response.status();
    if !(200..300).contains(&status) {
        return Err(format!("upstream returned HTTP {status}"));
    }
    read_limited(response.into_reader(), max)
}

fn catalog_json(catalog: &StoredCatalog, builtin: bool) -> Value {
    json!({
        "id": catalog.id,
        "title": catalog.title,
        "url": catalog.url,
        "builtin": builtin,
    })
}

fn all_catalogs(store: &CatalogStore) -> Vec<(StoredCatalog, bool)> {
    let mut result: Vec<(StoredCatalog, bool)> = BUILTIN_CATALOGS
        .iter()
        .map(|(id, title, url)| {
            (
                StoredCatalog {
                    id: (*id).to_owned(),
                    title: (*title).to_owned(),
                    url: (*url).to_owned(),
                },
                true,
            )
        })
        .collect();
    for catalog in &store.catalogs {
        if !result.iter().any(|(c, _)| c.id == catalog.id) {
            result.push((catalog.clone(), false));
        }
    }
    result
}

fn find_catalog(store: &CatalogStore, id: &str) -> Option<(StoredCatalog, bool)> {
    all_catalogs(store).into_iter().find(|(c, _)| c.id == id)
}

fn new_catalog_id(store: &CatalogStore) -> String {
    let millis = now_millis();
    let mut suffix = 0u32;
    loop {
        let candidate = if suffix == 0 {
            format!("opds_{millis:x}")
        } else {
            format!("opds_{millis:x}_{suffix}")
        };
        if !find_catalog(store, &candidate).is_some() {
            return candidate;
        }
        suffix += 1;
    }
}

fn resolve_link(base: &url::Url, href: &str) -> Option<String> {
    let joined = base.join(href).ok()?;
    if !matches!(joined.scheme(), "http" | "https") {
        return None;
    }
    Some(joined.to_string())
}

struct ParsedEntry {
    title: String,
    id: String,
    author: String,
    summary: String,
    navigation_url: Option<String>,
    acquisition_url: Option<String>,
    acquisition_type: Option<String>,
    cover_url: Option<String>,
}

fn parse_feed(feed_url: &str, xml: &str) -> Result<(String, Vec<ParsedEntry>, Option<String>), String> {
    let base = url::Url::parse(feed_url).map_err(|_| "invalid feed URL".to_owned())?;
    let document = roxmltree::Document::parse(xml).map_err(|e| format!("invalid OPDS feed XML: {e}"))?;
    let root = document.root_element();
    let feed_title = root
        .children()
        .find(|n| n.is_element() && n.tag_name().name() == "title")
        .and_then(|n| n.text())
        .unwrap_or("OPDS 目录")
        .trim()
        .to_owned();
    // OPDS 分页：Atom <link rel="next" href="...">；相对地址按当前 feed 解析。
    let next_url = root
        .children()
        .filter(|n| n.is_element() && n.tag_name().name() == "link")
        .find(|link| link.attribute("rel").map(str::trim) == Some("next"))
        .and_then(|link| link.attribute("href"))
        .and_then(|href| resolve_link(&base, href.split('#').next().unwrap_or(href)));
    let mut entries = Vec::new();
    for entry in root.children().filter(|n| n.is_element() && n.tag_name().name() == "entry") {
        let title = entry
            .children()
            .find(|n| n.is_element() && n.tag_name().name() == "title")
            .and_then(|n| n.text())
            .unwrap_or("")
            .trim()
            .to_owned();
        if title.is_empty() {
            continue;
        }
        let id = entry
            .children()
            .find(|n| n.is_element() && n.tag_name().name() == "id")
            .and_then(|n| n.text())
            .unwrap_or("")
            .trim()
            .to_owned();
        let author = entry
            .children()
            .find(|n| n.is_element() && n.tag_name().name() == "author")
            .and_then(|author| {
                author
                    .children()
                    .find(|n| n.is_element() && n.tag_name().name() == "name")
                    .and_then(|n| n.text())
            })
            .unwrap_or("")
            .trim()
            .to_owned();
        let summary = entry
            .children()
            .find(|n| n.is_element() && matches!(n.tag_name().name(), "summary" | "content"))
            .and_then(|n| n.text())
            .unwrap_or("")
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ");
        let mut navigation_url = None;
        let mut acquisition_url = None;
        let mut acquisition_type = None;
        let mut cover_url = None;
        for link in entry.children().filter(|n| n.is_element() && n.tag_name().name() == "link") {
            let Some(href) = link.attribute("href") else { continue };
            let rel = link.attribute("rel").unwrap_or("").trim();
            let media_type = link.attribute("type").unwrap_or("").trim();
            let href = href.split('#').next().unwrap_or(href);
            let resolved = resolve_link(&base, href);
            if rel == "http://opds-spec.org/image" || rel == "http://opds-spec.org/image/thumbnail" || rel == "http://opds-spec.org/cover" {
                if cover_url.is_none() {
                    cover_url = resolved;
                }
                continue;
            }
            let is_acquisition = rel == "http://opds-spec.org/acquisition"
                || rel.starts_with("http://opds-spec.org/acquisition/");
            let is_navigation = rel == "subsection"
                || (media_type.starts_with("application/atom+xml") && rel != "self")
                || (media_type.contains("profile=opds-catalog") && rel != "self");
            if is_acquisition {
                if acquisition_url.is_none() || (media_type == "application/epub+zip") {
                    acquisition_url = resolved;
                    acquisition_type = Some(media_type.to_owned());
                }
            } else if is_navigation && navigation_url.is_none() {
                navigation_url = resolved;
            } else if acquisition_url.is_none() && media_type == "application/epub+zip" {
                acquisition_url = resolved;
                acquisition_type = Some(media_type.to_owned());
            }
        }
        entries.push(ParsedEntry {
            title,
            id,
            author,
            summary: summary.chars().take(500).collect(),
            navigation_url,
            acquisition_url,
            acquisition_type,
            cover_url,
        });
    }
    Ok((feed_title, entries, next_url))
}

pub(crate) fn handle(method: &str, path: &str, query: &str, body: &[u8]) -> BridgeResponse {
    let Some(runtime_dir) = runtime_dir() else {
        return error_response(503, "core_not_initialized", "call init() before using online catalogs");
    };
    let Ok(_guard) = catalogs_lock().lock() else {
        return error_response(500, "catalog_store_unavailable", "catalog lock poisoned");
    };
    let file = catalogs_path(&runtime_dir);
    let mut store = match load_store(&file) {
        Ok(store) => store,
        Err(message) => return error_response(500, "catalog_store_corrupt", &message),
    };

    if path == "/api/v1/online/catalogs" {
        return match method {
            "GET" => json_response(
                200,
                &json!({
                    "catalogs": all_catalogs(&store)
                        .iter()
                        .map(|(catalog, builtin)| catalog_json(catalog, *builtin))
                        .collect::<Vec<_>>()
                }),
            ),
            "POST" => add_catalog(&mut store, &file, body),
            _ => error_response(405, "method_not_allowed", "use GET or POST"),
        };
    }

    if path == "/api/v1/online/opds/import" {
        if method != "POST" {
            return error_response(405, "method_not_allowed", "use POST");
        }
        let Ok(value) = serde_json::from_slice::<Value>(body) else {
            return error_response(400, "bad_request", "body must be valid JSON");
        };
        let Some(catalog_id) = value.get("catalogId").and_then(Value::as_str) else {
            return error_response(400, "bad_request", "catalogId is required");
        };
        let Some(acquisition_url) = value.get("acquisitionUrl").and_then(Value::as_str) else {
            return error_response(400, "bad_request", "acquisitionUrl is required");
        };
        if find_catalog(&store, catalog_id).is_none() {
            return error_response(404, "catalog_not_found", "online catalog not found");
        }
        if let Err(message) = validate_remote_url(acquisition_url) {
            return error_response(400, "bad_request", &message);
        }
        let bytes = match fetch_bytes(acquisition_url, MAX_EPUB_BYTES, "application/epub+zip,application/octet-stream,*/*") {
            Ok(bytes) => bytes,
            Err(message) => return error_response(502, "upstream_fetch_failed", &message),
        };
        let title = value.get("title").and_then(Value::as_str).unwrap_or("").trim();
        let author = value.get("author").and_then(Value::as_str).unwrap_or("").trim();
        let mut import_query = String::new();
        if !title.is_empty() {
            import_query.push_str(&format!("title={}", encode_query_component(title)));
        }
        if !author.is_empty() {
            if !import_query.is_empty() {
                import_query.push('&');
            }
            import_query.push_str(&format!("author={}", encode_query_component(author)));
        }
        drop(_guard);
        return library::import_epub_download(&import_query, &bytes);
    }

    let Some(rest) = path.strip_prefix("/api/v1/online/catalogs/") else {
        return error_response(404, "not_found", "unknown online catalog route");
    };
    let mut segments = rest.split('/');
    let Some(catalog_id) = segments.next().filter(|s| !s.is_empty()) else {
        return error_response(404, "not_found", "missing catalog id");
    };

    match (method, segments.next(), segments.next()) {
        ("DELETE", None, None) => match find_catalog(&store, catalog_id) {
            None => error_response(404, "catalog_not_found", "online catalog not found"),
            Some((_, true)) => {
                error_response(400, "builtin_catalog", "built-in catalog cannot be deleted")
            }
            Some((_, false)) => {
                store.catalogs.retain(|c| c.id != catalog_id);
                match save_store(&file, &store) {
                    Ok(()) => json_response(200, &json!({ "deleted": catalog_id })),
                    Err(message) => error_response(500, "catalog_write_failed", &message),
                }
            }
        },
        ("GET", Some("feed"), None) => {
            let Some((catalog, _)) = find_catalog(&store, catalog_id) else {
                return error_response(404, "catalog_not_found", "online catalog not found");
            };
            let requested_url = crate::library::query_param(query, "url").filter(|s| !s.trim().is_empty());
            let feed_url = requested_url.unwrap_or(catalog.url);
            if let Err(message) = validate_remote_url(&feed_url) {
                return error_response(400, "bad_request", &message);
            }
            let bytes = match fetch_bytes(
                &feed_url,
                MAX_FEED_BYTES,
                "application/atom+xml,application/xml;q=0.9,*/*;q=0.8",
            ) {
                Ok(bytes) => bytes,
                Err(message) => return error_response(502, "upstream_fetch_failed", &message),
            };
            let xml = String::from_utf8_lossy(&bytes);
            match parse_feed(&feed_url, &xml) {
                Ok((title, entries, next_url)) => json_response(
                    200,
                    &json!({
                        "catalogId": catalog.id,
                        "feedUrl": feed_url,
                        "title": title,
                        "nextUrl": next_url,
                        "entries": entries.iter().map(|entry| json!({
                            "title": entry.title,
                            "id": entry.id,
                            "author": entry.author,
                            "summary": entry.summary,
                            "navigationUrl": entry.navigation_url,
                            "acquisitionUrl": entry.acquisition_url,
                            "acquisitionType": entry.acquisition_type,
                            "coverUrl": entry.cover_url,
                        })).collect::<Vec<_>>(),
                    }),
                ),
                Err(message) => error_response(502, "invalid_opds_feed", &message),
            }
        }
        _ => error_response(404, "not_found", "unknown online catalog route"),
    }
}

fn add_catalog(store: &mut CatalogStore, file: &Path, body: &[u8]) -> BridgeResponse {
    if store.catalogs.len() >= 100 {
        return error_response(409, "catalog_limit", "too many custom catalogs");
    }
    let Ok(value) = serde_json::from_slice::<Value>(body) else {
        return error_response(400, "bad_request", "body must be valid JSON");
    };
    let title = value.get("title").and_then(Value::as_str).unwrap_or("").trim();
    let url_text = value.get("url").and_then(Value::as_str).unwrap_or("").trim();
    if title.is_empty() || title.chars().count() > 100 {
        return error_response(400, "bad_request", "title is required and must be at most 100 characters");
    }
    let Ok(parsed) = validate_remote_url(url_text) else {
        return error_response(400, "bad_request", "url must be a valid http/https URL");
    };
    let catalog = StoredCatalog {
        id: new_catalog_id(store),
        title: title.to_owned(),
        url: parsed.to_string(),
    };
    let summary = catalog_json(&catalog, false);
    store.catalogs.push(catalog);
    match save_store(file, store) {
        Ok(()) => json_response(201, &json!({ "catalog": summary })),
        Err(message) => {
            store.catalogs.pop();
            error_response(500, "catalog_write_failed", &message)
        }
    }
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
