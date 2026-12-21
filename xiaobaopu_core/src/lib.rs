//! 小宝核心（xiaobaopu_core）— 小宝科技独立自研的本地核心库。
//!
//! 这是 clean-room MVP：不链接、不反编译、不读取原作者 `prebuilt/core` 的内容，
//! 只提供与 App 壳解耦的公共入口，方便之后逐项实现书源、缓存、阅读与媒体能力。
//! 目前阶段只实现生命周期、会话能力校验、本机 loopback 健康检查和请求分发骨架；
//! 业务接口在未实现时返回明确的 501 JSON，不伪造成功结果。

use std::collections::{HashMap, HashSet};
use std::fmt::Write as _;
use std::fs;
use std::hash::{Hash, Hasher};
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

mod frb_generated;
mod library;
mod online;
mod reading;
mod source_reading;
mod sources;

pub const CORE_NAME: &str = "xiaobaopu_core";
pub const CORE_VERSION: &str = env!("CARGO_PKG_VERSION");
const MAX_HTTP_HEADER_BYTES: usize = 64 * 1024;
const MAX_HTTP_BODY_BYTES: usize = 1024 * 1024;

/// FFI 响应结构，字段顺序与 flutter_rust_bridge 生成绑定一致。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BridgeResponse {
    pub status: i32,
    pub content_type: String,
    pub body: Vec<u8>,
}

impl BridgeResponse {
    pub(crate) fn json(status: u16, body: impl Into<String>) -> Self {
        Self {
            status: i32::from(status),
            content_type: "application/json; charset=utf-8".to_owned(),
            body: body.into().into_bytes(),
        }
    }

    pub(crate) fn error(status: u16, code: &str, message: &str) -> Self {
        let escaped = json_escape(message);
        Self::json(
            status,
            format!(
                "{{\"error\":\"{}\",\"message\":\"{}\",\"core\":\"{}\",\"version\":\"{}\"}}",
                json_escape(code),
                escaped,
                CORE_NAME,
                CORE_VERSION
            ),
        )
    }
}

struct Server {
    stop: Arc<AtomicBool>,
    handle: Option<JoinHandle<()>>,
    port: u16,
}

struct RuntimeState {
    base_url: String,
    session_capability: String,
    runtime_dir: PathBuf,
    lan_share: bool,
    server: Server,
}

#[derive(Default)]
struct CancelState {
    active: HashSet<String>,
    pre_cancelled: HashSet<String>,
}

static RUNTIME: OnceLock<Mutex<Option<RuntimeState>>> = OnceLock::new();
static CANCEL: OnceLock<Mutex<CancelState>> = OnceLock::new();
static DEVICE_POOL_KEY: OnceLock<Mutex<Option<Vec<u8>>>> = OnceLock::new();

fn runtime() -> &'static Mutex<Option<RuntimeState>> {
    RUNTIME.get_or_init(|| Mutex::new(None))
}

fn cancel_state() -> &'static Mutex<CancelState> {
    CANCEL.get_or_init(|| Mutex::new(CancelState::default()))
}

fn pool_key() -> &'static Mutex<Option<Vec<u8>>> {
    DEVICE_POOL_KEY.get_or_init(|| Mutex::new(None))
}

fn json_escape(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for ch in input.chars() {
        match ch {
            '\\' => out.push_str("\\\\"),
            '"' => out.push_str("\\\""),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if c.is_control() => {
                let _ = write!(out, "\\u{:04x}", c as u32);
            }
            c => out.push(c),
        }
    }
    out
}

/// 生成每个进程/每次 init 独享的会话能力串。
///
/// shortcut: 当前用时间戳 + pid + 运行目录做哈希，不是密码学随机数；在真正对外
/// 提供 `/src/` 媒体与本地内容前必须换成操作系统 CSPRNG（升级时同步加测试）。
fn generate_capability(runtime_dir: &str) -> String {
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or_default();
    let mut hasher = std::collections::hash_map::DefaultHasher::new();
    nanos.hash(&mut hasher);
    std::process::id().hash(&mut hasher);
    runtime_dir.hash(&mut hasher);
    let first = hasher.finish();
    (nanos as u64).rotate_left(17).hash(&mut hasher);
    let second = hasher.finish();
    format!("{first:016x}{second:016x}")
}

/// 启动时由宿主配置的设备池加密密钥（32 字节）。
/// 当前只做校验与内存保管；落盘加密在实现设备池时启用。
pub fn set_device_pool_key(key: Vec<u8>) {
    if key.len() != 32 {
        // 不保存无效长度的密钥，避免之后误用它加密设备池。
        return;
    }
    if let Ok(mut guard) = pool_key().lock() {
        *guard = Some(key);
    }
}

pub fn version() -> String {
    format!("{CORE_NAME} {CORE_VERSION}")
}

pub fn status() -> String {
    let running = runtime()
        .lock()
        .map(|guard| guard.is_some())
        .unwrap_or(false);
    if running { "running" } else { "starting" }.to_owned()
}

pub fn base_url() -> String {
    runtime()
        .lock()
        .ok()
        .and_then(|guard| guard.as_ref().map(|state| state.base_url.clone()))
        .unwrap_or_default()
}

/// 当前运行目录；仅在 `init` 之后可用，供自研业务模块（如本地书架）落盘。
pub(crate) fn runtime_dir() -> Option<PathBuf> {
    runtime()
        .lock()
        .ok()
        .and_then(|guard| guard.as_ref().map(|state| state.runtime_dir.clone()))
}

pub fn session_capability() -> String {
    runtime()
        .lock()
        .ok()
        .and_then(|guard| {
            guard
                .as_ref()
                .map(|state| state.session_capability.clone())
        })
        .unwrap_or_default()
}

/// 幂等初始化。第二次调用且核心仍存活时直接返回 `"running"`。
///
/// 参数名与现有 App 壳调用契约保持一致；`mock_upstream_origin` 仅保留给测试/离线模式，
/// 当前 MVP 不访问任何上游网络。
pub fn init(
    config_path: String,
    pool_path: String,
    filter_path: String,
    runtime_dir: String,
    port: u16,
    lan_share: bool,
    mock_upstream_origin: String,
) -> Result<String, String> {
    let mut guard = runtime()
        .lock()
        .map_err(|_| "core runtime lock poisoned".to_owned())?;
    if guard.is_some() {
        return Ok("running".to_owned());
    }

    let dir = PathBuf::from(&runtime_dir);
    fs::create_dir_all(&dir).map_err(|error| format!("create runtime dir failed: {error}"))?;
    // 路径暂存在状态外不额外占用文件；实现配置/过滤/设备池时再读取校验。
    let _ = (&config_path, &pool_path, &filter_path, &mock_upstream_origin);

    let listener = TcpListener::bind(("127.0.0.1", port))
        .map_err(|error| format!("bind loopback adapter failed: {error}"))?;
    let bound_port = listener
        .local_addr()
        .map_err(|error| format!("read loopback address failed: {error}"))?
        .port();
    listener
        .set_nonblocking(true)
        .map_err(|error| format!("set loopback nonblocking failed: {error}"))?;

    let capability = generate_capability(&runtime_dir);
    let stop = Arc::new(AtomicBool::new(false));
    let server_stop = Arc::clone(&stop);
    let server_capability = capability.clone();
    let handle = thread::Builder::new()
        .name("xiaobaopu-core-http".to_owned())
        .spawn(move || {
            while !server_stop.load(Ordering::Relaxed) {
                match listener.accept() {
                    Ok((stream, _)) => serve_connection(stream, &server_capability),
                    Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                        thread::sleep(Duration::from_millis(10));
                    }
                    Err(_) => break,
                }
            }
        })
        .map_err(|error| format!("spawn loopback thread failed: {error}"))?;

    *guard = Some(RuntimeState {
        base_url: format!("http://127.0.0.1:{bound_port}"),
        session_capability: capability,
        runtime_dir: dir,
        lan_share,
        server: Server {
            stop,
            handle: Some(handle),
            port: bound_port,
        },
    });
    Ok("running".to_owned())
}

/// 停止 loopback 适配器并释放核心。可重复调用。
pub fn shutdown() {
    let server = runtime()
        .lock()
        .ok()
        .and_then(|mut guard| guard.take())
        .map(|state| state.server);
    if let Some(mut server) = server {
        server.stop.store(true, Ordering::Relaxed);
        if let Some(handle) = server.handle.take() {
            let _ = handle.join();
        }
        let _ = server.port;
    }
}

/// 取消一个请求。未知 id 会记入预取消集合，保证取消先于注册也生效。
pub fn cancel(request_id: String) -> bool {
    let Ok(mut state) = cancel_state().lock() else {
        return false;
    };
    if state.active.remove(&request_id) {
        return true;
    }
    state.pre_cancelled.insert(request_id);
    true
}

/// 统一的 FFI 请求入口（后续由 App 壳的 backend 调用）。
///
/// 本阶段只处理核心自描述接口，业务接口返回 501，避免 App 误以为数据已加载。
pub fn request(
    request_id: String,
    method: String,
    path: String,
    query: String,
    body: Vec<u8>,
    timeout_ms: i64,
) -> BridgeResponse {
    {
        let Ok(mut state) = cancel_state().lock() else {
            return BridgeResponse::error(500, "core_unavailable", "cancel state unavailable");
        };
        if state.pre_cancelled.remove(&request_id) {
            return BridgeResponse::error(499, "cancelled", "request cancelled before start");
        }
        state.active.insert(request_id.clone());
    }

    let started = Instant::now();
    let response = if timeout_ms > 0 && started.elapsed() > Duration::from_millis(timeout_ms as u64) {
        BridgeResponse::error(504, "timeout", "request deadline exceeded")
    } else if method.trim().is_empty() {
        BridgeResponse::error(400, "bad_request", "method is required")
    } else if !path.starts_with('/') {
        BridgeResponse::error(400, "bad_request", "path must start with '/' (use '/' for root)" )
    } else {
        dispatch_trusted(&method, &path, &query, &body)
    };

    if let Ok(mut state) = cancel_state().lock() {
        state.active.remove(&request_id);
    }
    response
}

fn dispatch_trusted(method: &str, path: &str, query: &str, body: &[u8]) -> BridgeResponse {
    // 注意：FFI 调用来自本进程内已授权的 App 壳，不经过 socket，也不需要 capability。
    let is_health = path == "/health";
    let method = method.trim().to_ascii_uppercase();
    if is_health || path == "/api/v1/system/info" {
        if method != "GET" {
            return BridgeResponse::error(405, "method_not_allowed", "only GET is supported");
        }
        return system_info_response(Some(query), true, body.len());
    }
    if path == "/api/v1/system/echo" {
        if method != "POST" {
            return BridgeResponse::error(405, "method_not_allowed", "only POST is supported");
        }
        return BridgeResponse::json(
            200,
            format!("{{\"receivedBytes\":{},\"note\":\"echo metadata only\"}}", body.len()),
        );
    }
    if path == "/api/v1/local" || path.starts_with("/api/v1/local/") {
        return library::handle(&method, path, query, body);
    }
    if path == "/api/v1/online" || path.starts_with("/api/v1/online/") {
        return online::handle(&method, path, query, body);
    }
    if path == "/api/v1/sources" || path.starts_with("/api/v1/sources/") {
        return sources::handle(&method, path, query, body);
    }
    if path == "/api/v1/reading" || path.starts_with("/api/v1/reading/") {
        if path == "/api/v1/reading/source" || path.starts_with("/api/v1/reading/source/") {
            return source_reading::handle(&method, path, query, body);
        }
        return reading::handle(&method, path, query, body);
    }
    not_implemented(path)
}

fn system_info_response(query: Option<&str>, trusted: bool, body_len: usize) -> BridgeResponse {
    let q = query.map(json_escape).unwrap_or_default();
    let _ = (trusted, body_len);
    let mut text = format!(
        "{{\"status\":\"ok\",\"core\":\"{}\",\"version\":\"{}\",\"capabilities\":{{\"reader\":false,\"search\":false,\"media\":false,\"sync\":false}},\"query\":\"{}\"",
        CORE_NAME, CORE_VERSION, q
    );
    if let Ok(guard) = runtime().lock() {
        if let Some(state) = guard.as_ref() {
            text.push_str(&format!(
                ",\"runtimeDir\":\"{}\",\"lanShare\":{},\"port\":{}",
                json_escape(&state.runtime_dir.display().to_string()),
                state.lan_share,
                state.server.port
            ));
        }
    }
    text.push('}');
    BridgeResponse::json(200, text)
}

fn not_implemented(path: &str) -> BridgeResponse {
    BridgeResponse::error(
        501,
        "not_implemented",
        &format!("own-core endpoint not implemented yet: {}", path),
    )
}

fn serve_connection(mut stream: TcpStream, session_capability: &str) {
    let _ = stream.set_read_timeout(Some(Duration::from_secs(2)));
    let _ = stream.set_write_timeout(Some(Duration::from_secs(2)));
    let Ok(Some(request)) = read_http_request(&mut stream) else {
        return;
    };
    let response = handle_http_request(&request, session_capability);
    let _ = write_http_response(&mut stream, &response);
}

struct HttpRequest {
    method: String,
    target: String,
    headers: HashMap<String, String>,
    body: Vec<u8>,
}

fn read_http_request(stream: &mut TcpStream) -> Result<Option<HttpRequest>, String> {
    let mut buffer = Vec::with_capacity(4096);
    let mut chunk = [0u8; 4096];
    let header_end = loop {
        if let Some(pos) = find_header_end(&buffer) {
            break pos;
        }
        if buffer.len() > MAX_HTTP_HEADER_BYTES {
            return Err("header too large".to_owned());
        }
        let read = stream
            .read(&mut chunk)
            .map_err(|error| format!("read failed: {error}"))?;
        if read == 0 {
            return Ok(None);
        }
        buffer.extend_from_slice(&chunk[..read]);
    };

    let head = String::from_utf8_lossy(&buffer[..header_end]).into_owned();
    let mut lines = head.split("\r\n");
    let request_line = lines.next().unwrap_or_default();
    let mut parts = request_line.split_whitespace();
    let method = parts.next().unwrap_or_default().to_owned();
    let target = parts.next().unwrap_or_default().to_owned();
    if method.is_empty() || target.is_empty() {
        return Err("malformed request line".to_owned());
    }
    let mut headers = HashMap::new();
    for line in lines {
        if let Some((name, value)) = line.split_once(':') {
            headers.insert(name.trim().to_ascii_lowercase(), value.trim().to_owned());
        }
    }
    let content_length = headers
        .get("content-length")
        .and_then(|value| value.parse::<usize>().ok())
        .unwrap_or(0);
    if content_length > MAX_HTTP_BODY_BYTES {
        return Err("body too large".to_owned());
    }
    let body_start = header_end + 4;
    let mut body = buffer[body_start..].to_vec();
    while body.len() < content_length {
        let read = stream
            .read(&mut chunk)
            .map_err(|error| format!("read body failed: {error}"))?;
        if read == 0 {
            break;
        }
        body.extend_from_slice(&chunk[..read]);
    }
    body.truncate(content_length);
    Ok(Some(HttpRequest {
        method,
        target,
        headers,
        body,
    }))
}

fn find_header_end(buffer: &[u8]) -> Option<usize> {
    buffer.windows(4).position(|window| window == b"\r\n\r\n")
}

fn handle_http_request(request: &HttpRequest, session_capability: &str) -> BridgeResponse {
    let (path, query) = request
        .target
        .split_once('?')
        .map(|(p, q)| (p, q))
        .unwrap_or((request.target.as_str(), ""));
    let method = request.method.to_ascii_uppercase();

    // /health 是 App 启动轮询用的只读探针，不暴露任何用户数据。
    if path == "/health" {
        if method != "GET" {
            return BridgeResponse::error(405, "method_not_allowed", "only GET is supported");
        }
        return system_info_response(Some(query), false, 0);
    }

    let Some(stripped_path) = authorized_path(path, &request.headers, session_capability) else {
        return BridgeResponse::error(401, "unauthorized", "missing or invalid session capability");
    };
    dispatch_trusted(&method, &stripped_path, query, &request.body)
}

/// 支持三种携带 capability 的方式：路径前缀 `/_session/<cap>/...`、
/// `Authorization: Bearer <cap>` 或 `Cookie: xbp_session=<cap>`。
fn authorized_path(
    path: &str,
    headers: &HashMap<String, String>,
    expected: &str,
) -> Option<String> {
    let prefix = format!("/_session/{expected}");
    if let Some(rest) = path.strip_prefix(&prefix) {
        let rest = if rest.is_empty() { "/" } else { rest };
        if rest.starts_with('/') {
            return Some(rest.to_owned());
        }
    }
    if let Some(auth) = headers.get("authorization") {
        if let Some(token) = auth.strip_prefix("Bearer ").or_else(|| auth.strip_prefix("bearer ")) {
            if constant_time_eq(token.trim(), expected) {
                return Some(path.to_owned());
            }
        }
    }
    if let Some(cookie) = headers.get("cookie") {
        for part in cookie.split(';') {
            if let Some((name, value)) = part.trim().split_once('=') {
                if name.trim() == "xbp_session" && constant_time_eq(value.trim(), expected) {
                    return Some(path.to_owned());
                }
            }
        }
    }
    None
}

fn constant_time_eq(left: &str, right: &str) -> bool {
    let a = left.as_bytes();
    let b = right.as_bytes();
    if a.len() != b.len() || a.is_empty() {
        return false;
    }
    let mut diff = 0u8;
    for index in 0..a.len() {
        diff |= a[index] ^ b[index];
    }
    diff == 0
}

fn reason_phrase(status: i32) -> &'static str {
    match status {
        200 => "OK",
        201 => "Created",
        400 => "Bad Request",
        401 => "Unauthorized",
        404 => "Not Found",
        405 => "Method Not Allowed",
        409 => "Conflict",
        413 => "Payload Too Large",
        422 => "Unprocessable Entity",
        499 => "Client Closed Request",
        500 => "Internal Server Error",
        501 => "Not Implemented",
        502 => "Bad Gateway",
        503 => "Service Unavailable",
        504 => "Gateway Timeout",
        _ => "OK",
    }
}

fn write_http_response(stream: &mut TcpStream, response: &BridgeResponse) -> std::io::Result<()> {
    let head = format!(
        "HTTP/1.1 {} {}\r\nContent-Type: {}\r\nContent-Length: {}\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n",
        response.status,
        reason_phrase(response.status),
        response.content_type,
        response.body.len()
    );
    stream.write_all(head.as_bytes())?;
    stream.write_all(&response.body)?;
    stream.flush()
}

#[cfg(test)]
mod tests {
    use super::*;

    // 全局 runtime / loopback 端口是进程级状态，集成测试必须串行执行。
    static TEST_LOCK: Mutex<()> = Mutex::new(());

    fn http_request(address: &str, request: &str) -> String {
        let mut stream = TcpStream::connect(address).expect("connect loopback");
        stream
            .set_read_timeout(Some(Duration::from_secs(3)))
            .unwrap();
        stream.write_all(request.as_bytes()).unwrap();
        let mut raw = Vec::new();
        stream.read_to_end(&mut raw).unwrap();
        String::from_utf8_lossy(&raw).into_owned()
    }

    #[test]
    fn lifecycle_and_health() {
        let _test_guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        shutdown();
        set_device_pool_key(vec![7u8; 32]);
        let dir = std::env::temp_dir().join(format!("xbp-core-test-{}", std::process::id()));
        let running = init(
            String::new(),
            String::new(),
            String::new(),
            dir.display().to_string(),
            0,
            false,
            String::new(),
        )
        .expect("init");
        assert_eq!(running, "running");
        assert_eq!(status(), "running");
        assert_eq!(version(), "xiaobaopu_core 0.1.0");
        assert_eq!(
            init(
                String::new(),
                String::new(),
                String::new(),
                dir.display().to_string(),
                0,
                false,
                String::new()
            )
            .unwrap(),
            "running"
        );
        let base = base_url();
        assert!(base.starts_with("http://127.0.0.1:"));
        let addr = base.trim_start_matches("http://");
        let capability = session_capability();
        assert_eq!(capability.len(), 32);

        let health = http_request(addr, "GET /health HTTP/1.1\r\nHost: localhost\r\n\r\n");
        assert!(health.starts_with("HTTP/1.1 200 OK"), "{health}");
        assert!(health.contains("\"core\":\"xiaobaopu_core\""), "{health}");

        let denied = http_request(addr, "GET /api/v1/system/info HTTP/1.1\r\nHost: localhost\r\n\r\n");
        assert!(denied.starts_with("HTTP/1.1 401 Unauthorized"), "{denied}");

        let allowed = http_request(
            addr,
            &format!(
                "GET /_session/{capability}/api/v1/system/info?x=1 HTTP/1.1\r\nHost: localhost\r\n\r\n"
            ),
        );
        assert!(allowed.starts_with("HTTP/1.1 200 OK"), "{allowed}");
        assert!(allowed.contains("\"version\":\"0.1.0\""), "{allowed}");

        let bearer = http_request(
            addr,
            &format!(
                "GET /api/v1/system/info HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer {capability}\r\n\r\n"
            ),
        );
        assert!(bearer.starts_with("HTTP/1.1 200 OK"), "{bearer}");

        let cookie = http_request(
            addr,
            &format!(
                "GET /api/v1/system/info HTTP/1.1\r\nHost: localhost\r\nCookie: a=b; xbp_session={capability}\r\n\r\n"
            ),
        );
        assert!(cookie.starts_with("HTTP/1.1 200 OK"), "{cookie}");

        let not_impl = http_request(
            addr,
            &format!(
                "GET /_session/{capability}/api/v1/search?query=test HTTP/1.1\r\nHost: localhost\r\n\r\n"
            ),
        );
        assert!(not_impl.starts_with("HTTP/1.1 501 Not Implemented"), "{not_impl}");
        assert!(not_impl.contains("\"error\":\"not_implemented\""), "{not_impl}");

        shutdown();
        assert_eq!(status(), "starting");
        assert_eq!(base_url(), "");
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn ffi_dispatch_and_cancellation() {
        let _test_guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        shutdown();
        let info = request("r1".into(), "GET".into(), "/api/v1/system/info".into(), "a=1".into(), vec![], 0);
        assert_eq!(info.status, 200);
        let text = String::from_utf8(info.body).unwrap();
        assert!(text.contains("\"core\":\"xiaobaopu_core\""), "{text}");

        let bad_path = request("r2".into(), "GET".into(), "api/v1/system/info".into(), String::new(), vec![], 0);
        assert_eq!(bad_path.status, 400);

        let unknown = request("r3".into(), "GET".into(), "/api/v1/search".into(), String::new(), vec![], 0);
        assert_eq!(unknown.status, 501);
        assert_eq!(unknown.content_type, "application/json; charset=utf-8");
        assert!(String::from_utf8(unknown.body).unwrap().contains("not_implemented"));

        // 取消先于注册：cancel 返回 true，随后的同名请求立即被取消。
        assert!(cancel("future-request".into()));
        let cancelled = request("future-request".into(), "GET".into(), "/api/v1/system/info".into(), String::new(), vec![], 0);
        assert_eq!(cancelled.status, 499);
        let after = request("future-request".into(), "GET".into(), "/api/v1/system/info".into(), String::new(), vec![], 0);
        assert_eq!(after.status, 200);
    }

    #[test]
    fn response_escapes_json_and_rejects_bad_methods() {
        let _test_guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let info = request("esc".into(), "GET".into(), "/api/v1/system/info".into(), "q=\"x\"\n".into(), vec![], 0);
        assert_eq!(info.status, 200);
        let text = String::from_utf8(info.body).unwrap();
        assert!(text.contains("q=\\\"x\\\""), "{text}");
        assert!(!text.contains('\n'));

        let post_health = request("m1".into(), "POST".into(), "/health".into(), String::new(), vec![], 0);
        assert_eq!(post_health.status, 405);
        let bad_method = request("m2".into(), "".into(), "/health".into(), String::new(), vec![], 0);
        assert_eq!(bad_method.status, 400);
    }

    #[test]
    fn local_txt_library_import_read_search_persist() {
        let _test_guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        shutdown();
        let dir = std::env::temp_dir().join(format!("xbp-core-library-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        let init_args = || {
            (
                String::new(),
                String::new(),
                String::new(),
                dir.display().to_string(),
                0u16,
                false,
                String::new(),
            )
        };
        let args = init_args();
        init(args.0, args.1, args.2, args.3, args.4, args.5, args.6).expect("init");

        let body = r#"{"title":"小宝历险记","author":"小宝科技","content":"简介段落\n第一章 出发\n小宝出发了。\n第二章 归来\n小宝带着朋友回来了。\n"}"#;
        let created = request("imp".into(), "POST".into(), "/api/v1/local/books".into(), String::new(), body.as_bytes().to_vec(), 0);
        assert_eq!(created.status, 201, "{}", String::from_utf8_lossy(&created.body));
        let created_json: serde_json::Value = serde_json::from_slice(&created.body).unwrap();
        assert_eq!(created_json["book"]["chapterCount"].as_u64(), Some(3));
        let book_id = created_json["book"]["id"].as_str().unwrap().to_owned();
        assert!(book_id.starts_with("local_"));

        let list = request("list".into(), "GET".into(), "/api/v1/local/books".into(), String::new(), vec![], 0);
        assert_eq!(list.status, 200);
        let list_json: serde_json::Value = serde_json::from_slice(&list.body).unwrap();
        assert_eq!(list_json["books"].as_array().unwrap().len(), 1);

        let chapter = request(
            "chapter".into(),
            "GET".into(),
            format!("/api/v1/local/books/{book_id}/chapters/1"),
            String::new(),
            vec![],
            0,
        );
        assert_eq!(chapter.status, 200, "{}", String::from_utf8_lossy(&chapter.body));
        let chapter_json: serde_json::Value = serde_json::from_slice(&chapter.body).unwrap();
        assert_eq!(chapter_json["title"].as_str(), Some("第一章 出发"));
        assert!(chapter_json["content"].as_str().unwrap().contains("小宝出发了"));

        let missing_chapter = request(
            "missing-ch".into(),
            "GET".into(),
            format!("/api/v1/local/books/{book_id}/chapters/99"),
            String::new(),
            vec![],
            0,
        );
        assert_eq!(missing_chapter.status, 404);

        // 搜索通过 loopback HTTP 走会话鉴权 + URL 解码。
        let addr = base_url().trim_start_matches("http://").to_owned();
        let capability = session_capability();
        let encoded = "%E5%B0%8F%E5%AE%9D%E5%B8%A6%E7%9D%80";
        let searched = http_request(
            &addr,
            &format!(
                "GET /_session/{capability}/api/v1/local/search?query={encoded} HTTP/1.1\r\nHost: localhost\r\n\r\n"
            ),
        );
        assert!(searched.starts_with("HTTP/1.1 200 OK"), "{searched}");
        assert!(searched.contains("\"matchedIn\":\"content\""), "{searched}");
        assert!(searched.contains(&book_id), "{searched}");

        let unauth = http_request(&addr, "GET /api/v1/local/books HTTP/1.1\r\nHost: localhost\r\n\r\n");
        assert!(unauth.starts_with("HTTP/1.1 401 Unauthorized"), "{unauth}");

        // 重新 init 后书架仍从 runtime_dir/local_library.json 恢复。
        shutdown();
        let args = init_args();
        init(args.0, args.1, args.2, args.3, args.4, args.5, args.6).expect("re-init");
        let after_restart = request("list2".into(), "GET".into(), "/api/v1/local/books".into(), String::new(), vec![], 0);
        let persisted: serde_json::Value = serde_json::from_slice(&after_restart.body).unwrap();
        assert_eq!(persisted["books"].as_array().unwrap().len(), 1);

        let bad = request("bad".into(), "POST".into(), "/api/v1/local/books".into(), String::new(), b"{}".to_vec(), 0);
        assert_eq!(bad.status, 400);

        let deleted = request(
            "del".into(),
            "DELETE".into(),
            format!("/api/v1/local/books/{book_id}"),
            String::new(),
            vec![],
            0,
        );
        assert_eq!(deleted.status, 200, "{}", String::from_utf8_lossy(&deleted.body));
        let empty = request("list3".into(), "GET".into(), "/api/v1/local/books".into(), String::new(), vec![], 0);
        let empty_json: serde_json::Value = serde_json::from_slice(&empty.body).unwrap();
        assert!(empty_json["books"].as_array().unwrap().is_empty());

        shutdown();
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn local_epub_import_parses_package_and_html() {
        use std::io::Cursor;
        use zip::write::SimpleFileOptions;
        let _test_guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        shutdown();
        let dir = std::env::temp_dir().join(format!("xbp-core-epub-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        init(
            String::new(),
            String::new(),
            String::new(),
            dir.display().to_string(),
            0,
            false,
            String::new(),
        )
        .expect("init");

        // 构造一个最小但结构完整的 EPUB 3 容器。
        let mut cursor = Cursor::new(Vec::new());
        {
            let mut writer = zip::ZipWriter::new(&mut cursor);
            let stored = SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored);
            let deflated = SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
            writer.start_file("mimetype", stored).unwrap();
            writer.write_all(b"application/epub+zip").unwrap();
            writer.start_file("META-INF/container.xml", deflated).unwrap();
            writer
                .write_all(
                    br#"<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#,
                )
                .unwrap();
            writer.start_file("OEBPS/content.opf", deflated).unwrap();
            writer
                .write_all(
                    r#"<?xml version="1.0" encoding="utf-8"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>小宝的EPUB</dc:title><dc:creator>小宝科技</dc:creator></metadata><manifest><item id="c1" href="chapters/ch1.xhtml" media-type="application/xhtml+xml"/><item id="c2" href="chapters/ch2.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c1"/><itemref idref="c2"/></spine></package>"#.as_bytes(),
                )
                .unwrap();
            writer.start_file("OEBPS/chapters/ch1.xhtml", deflated).unwrap();
            writer
                .write_all(
                    "<html><head><title>目录里的标题</title><style>p{color:red}</style></head><body><h1>第一章&nbsp;出发</h1><p>小宝 &amp; 朋友一起出发。</p><script>alert('x')</script></body></html>".as_bytes(),
                )
                .unwrap();
            writer.start_file("OEBPS/chapters/ch2.xhtml", deflated).unwrap();
            writer
                .write_all(
                    "<html><body><h2>第二章 归来</h2><p>他们回家了。</p><p>第二段。</p></body></html>".as_bytes(),
                )
                .unwrap();
            writer.finish().unwrap();
        }
        let epub_bytes = cursor.into_inner();

        let created = request(
            "epub".into(),
            "POST".into(),
            "/api/v1/local/books/epub".into(),
            String::new(),
            epub_bytes.clone(),
            0,
        );
        assert_eq!(created.status, 201, "{}", String::from_utf8_lossy(&created.body));
        let created_json: serde_json::Value = serde_json::from_slice(&created.body).unwrap();
        assert_eq!(created_json["book"]["title"].as_str(), Some("小宝的EPUB"));
        assert_eq!(created_json["book"]["author"].as_str(), Some("小宝科技"));
        assert_eq!(created_json["book"]["chapterCount"].as_u64(), Some(2));
        let book_id = created_json["book"]["id"].as_str().unwrap().to_owned();
        let titles: Vec<&str> = created_json["book"]["chapters"]
            .as_array()
            .unwrap()
            .iter()
            .map(|c| c["title"].as_str().unwrap())
            .collect();
        assert_eq!(titles, vec!["第一章 出发", "第二章 归来"]);

        let chapter = request(
            "epub-ch".into(),
            "GET".into(),
            format!("/api/v1/local/books/{book_id}/chapters/0"),
            String::new(),
            vec![],
            0,
        );
        let chapter_json: serde_json::Value = serde_json::from_slice(&chapter.body).unwrap();
        let text = chapter_json["content"].as_str().unwrap();
        assert!(text.contains("小宝 & 朋友一起出发。"), "{text}");
        assert!(!text.contains("color:red"), "style block leaked: {text}");
        assert!(!text.contains("alert"), "script block leaked: {text}");
        assert!(!text.contains("<p>"), "html tags leaked: {text}");

        // query 参数可覆盖元数据里的标题/作者（UTF-8 百分号编码）。
        let overridden = request(
            "epub2".into(),
            "POST".into(),
            "/api/v1/local/books/epub".into(),
            "title=%E6%96%B0%E6%A0%87%E9%A2%98&author=X".into(),
            epub_bytes.clone(),
            0,
        );
        assert_eq!(overridden.status, 201, "{}", String::from_utf8_lossy(&overridden.body));
        let overridden_json: serde_json::Value = serde_json::from_slice(&overridden.body).unwrap();
        assert_eq!(overridden_json["book"]["title"].as_str(), Some("新标题"));
        assert_eq!(overridden_json["book"]["author"].as_str(), Some("X"));

        let invalid = request(
            "bad-epub".into(),
            "POST".into(),
            "/api/v1/local/books/epub".into(),
            String::new(),
            b"not a zip".to_vec(),
            0,
        );
        assert_eq!(invalid.status, 400);

        shutdown();
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn online_opds_catalog_browse_and_download_import() {
        use std::io::{Cursor, Read, Write};
        use std::net::TcpListener;
        use zip::write::SimpleFileOptions;

        let _test_guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        shutdown();
        let dir = std::env::temp_dir().join(format!("xbp-core-opds-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);

        // 构造一个最小 EPUB，供本地 mock OPDS 服务器提供下载。
        let mut zip_cursor = Cursor::new(Vec::new());
        {
            let mut writer = zip::ZipWriter::new(&mut zip_cursor);
            let deflated = SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
            writer.start_file("mimetype", SimpleFileOptions::default()).unwrap();
            writer.write_all(b"application/epub+zip").unwrap();
            writer.start_file("META-INF/container.xml", deflated).unwrap();
            writer
                .write_all(br#"<?xml version="1.0"?><container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#)
                .unwrap();
            writer.start_file("content.opf", deflated).unwrap();
            writer
                .write_all(br#"<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>OPDS Book</dc:title></metadata><manifest><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c1"/></spine></package>"#)
                .unwrap();
            writer.start_file("ch1.xhtml", deflated).unwrap();
            writer
                .write_all("<html><body><h1>第一章</h1><p>Hello from OPDS!</p></body></html>".as_bytes())
                .unwrap();
            writer.finish().unwrap();
        }
        let epub = zip_cursor.into_inner();
        let feed = r#"<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom" xmlns:opds="http://opds-spec.org/2010/catalog">
  <title>Mock OPDS Catalog</title><id>urn:mock:feed</id>
  <link rel="next" href="/catalog.opds?page=2"/>
  <entry>
    <title>Test Public Domain Book</title><id>urn:mock:book:1</id>
    <author><name>Mock Author</name></author>
    <summary>A small public-domain test book.</summary>
    <link rel="http://opds-spec.org/acquisition" href="/books/one.epub" type="application/epub+zip"/>
  </entry>
</feed>"#.to_owned();

        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        let feed_clone = feed.clone();
        let epub_clone = epub.clone();
        let server = std::thread::spawn(move || {
            for _ in 0..2 {
                let (mut stream, _) = listener.accept().unwrap();
                let mut request = [0u8; 2048];
                let read = stream.read(&mut request).unwrap_or(0);
                let text = String::from_utf8_lossy(&request[..read]);
                let path = text.lines().next().unwrap_or("").split_whitespace().nth(1).unwrap_or("");
                let (content_type, body): (&str, &[u8]) = if path == "/catalog.opds" {
                    ("application/atom+xml", feed_clone.as_bytes())
                } else if path == "/books/one.epub" {
                    ("application/epub+zip", &epub_clone)
                } else {
                    ("text/plain", b"not found")
                };
                let header = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: {content_type}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len()
                );
                stream.write_all(header.as_bytes()).unwrap();
                stream.write_all(body).unwrap();
            }
        });

        init(
            String::new(),
            String::new(),
            String::new(),
            dir.display().to_string(),
            0,
            false,
            String::new(),
        )
        .expect("init");

        // 内置 OPDS 书库存在，添加用户 OPDS 目录（指向本地 mock 服务）。
        let builtin = request("cat-list".into(), "GET".into(), "/api/v1/online/catalogs".into(), String::new(), vec![], 0);
        assert_eq!(builtin.status, 200);
        let builtin_json: serde_json::Value = serde_json::from_slice(&builtin.body).unwrap();
        assert!(builtin_json["catalogs"].as_array().unwrap().iter().any(|c| c["id"] == "gutenberg"));

        let add_body = format!("{{\"title\":\"Mock Library\",\"url\":\"http://{address}/catalog.opds\"}}");
        let added = request("cat-add".into(), "POST".into(), "/api/v1/online/catalogs".into(), String::new(), add_body.into_bytes(), 0);
        assert_eq!(added.status, 201, "{}", String::from_utf8_lossy(&added.body));
        let added_json: serde_json::Value = serde_json::from_slice(&added.body).unwrap();
        let catalog_id = added_json["catalog"]["id"].as_str().unwrap().to_owned();

        let bad_add = request("cat-bad".into(), "POST".into(), "/api/v1/online/catalogs".into(), String::new(), b"{\"title\":\"Bad\",\"url\":\"file:///etc/passwd\"}".to_vec(), 0);
        assert_eq!(bad_add.status, 400);

        let feed_response = request("cat-feed".into(), "GET".into(), format!("/api/v1/online/catalogs/{catalog_id}/feed"), String::new(), vec![], 0);
        assert_eq!(feed_response.status, 200, "{}", String::from_utf8_lossy(&feed_response.body));
        let feed_json: serde_json::Value = serde_json::from_slice(&feed_response.body).unwrap();
        assert_eq!(feed_json["title"].as_str(), Some("Mock OPDS Catalog"));
        assert_eq!(feed_json["nextUrl"].as_str(), Some(format!("http://{address}/catalog.opds?page=2").as_str()));
        let entries = feed_json["entries"].as_array().unwrap();
        assert_eq!(entries.len(), 1);
        assert_eq!(entries[0]["title"].as_str(), Some("Test Public Domain Book"));
        assert_eq!(entries[0]["author"].as_str(), Some("Mock Author"));
        assert_eq!(entries[0]["acquisitionType"].as_str(), Some("application/epub+zip"));
        let acquisition_url = entries[0]["acquisitionUrl"].as_str().unwrap().to_owned();
        assert_eq!(acquisition_url, format!("http://{address}/books/one.epub"));

        let import_body = format!(
            "{{\"catalogId\":\"{catalog_id}\",\"acquisitionUrl\":\"{acquisition_url}\",\"title\":\"OPDS 下载测试\"}}"
        );
        let imported = request("opds-import".into(), "POST".into(), "/api/v1/online/opds/import".into(), String::new(), import_body.into_bytes(), 0);
        assert_eq!(imported.status, 201, "{}", String::from_utf8_lossy(&imported.body));
        let imported_json: serde_json::Value = serde_json::from_slice(&imported.body).unwrap();
        assert_eq!(imported_json["book"]["title"].as_str(), Some("OPDS 下载测试"));
        assert_eq!(imported_json["book"]["chapterCount"].as_u64(), Some(1));
        let book_id = imported_json["book"]["id"].as_str().unwrap().to_owned();

        let chapter = request("opds-ch".into(), "GET".into(), format!("/api/v1/local/books/{book_id}/chapters/0"), String::new(), vec![], 0);
        let chapter_json: serde_json::Value = serde_json::from_slice(&chapter.body).unwrap();
        assert!(chapter_json["content"].as_str().unwrap().contains("Hello from OPDS!"));

        let bad_import = request("opds-bad".into(), "POST".into(), "/api/v1/online/opds/import".into(), String::new(), format!("{{\"catalogId\":\"{catalog_id}\",\"acquisitionUrl\":\"file:///etc/passwd\"}}").into_bytes(), 0);
        assert_eq!(bad_import.status, 400);

        let deleted = request("cat-del".into(), "DELETE".into(), format!("/api/v1/online/catalogs/{catalog_id}"), String::new(), vec![], 0);
        assert_eq!(deleted.status, 200);
        let builtin_delete = request("cat-del-builtin".into(), "DELETE".into(), "/api/v1/online/catalogs/gutenberg".into(), String::new(), vec![], 0);
        assert_eq!(builtin_delete.status, 400);

        server.join().unwrap();
        shutdown();
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn local_raw_txt_import_detects_gb18030_encoding() {
        let _test_guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        shutdown();
        let dir = std::env::temp_dir().join(format!("xbp-core-gbk-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        init(
            String::new(),
            String::new(),
            String::new(),
            dir.display().to_string(),
            0,
            false,
            String::new(),
        )
        .expect("init");

        let original = "第一章 开始\n这是 GBK 编码的中文正文。\n第二章 结束\n一切正常。";
        let (encoded, _, had_errors) = encoding_rs::GB18030.encode(original);
        assert!(!had_errors);

        let created = request(
            "gbk-import".into(),
            "POST".into(),
            "/api/v1/local/books/txt".into(),
            "title=%E5%B0%8F%E5%AE%9D%E4%B8%AD%E6%96%87&author=%E5%B0%8F%E5%AE%9D".into(),
            encoded.into_owned(),
            0,
        );
        assert_eq!(created.status, 201, "{}", String::from_utf8_lossy(&created.body));
        let created_json: serde_json::Value = serde_json::from_slice(&created.body).unwrap();
        assert_eq!(created_json["encoding"].as_str(), Some("gb18030"));
        assert_eq!(created_json["book"]["title"].as_str(), Some("小宝中文"));
        assert_eq!(created_json["book"]["author"].as_str(), Some("小宝"));
        assert_eq!(created_json["book"]["chapterCount"].as_u64(), Some(2));
        let book_id = created_json["book"]["id"].as_str().unwrap().to_owned();

        let chapter = request(
            "gbk-chapter".into(),
            "GET".into(),
            format!("/api/v1/local/books/{book_id}/chapters/0"),
            String::new(),
            vec![],
            0,
        );
        let chapter_json: serde_json::Value = serde_json::from_slice(&chapter.body).unwrap();
        assert!(chapter_json["content"].as_str().unwrap().contains("这是 GBK 编码的中文正文。"));

        let utf8_created = request(
            "utf8-raw-import".into(),
            "POST".into(),
            "/api/v1/local/books/txt".into(),
            "title=UTF8Book".into(),
            "第一章 开始\nUTF-8 正文。".as_bytes().to_vec(),
            0,
        );
        assert_eq!(utf8_created.status, 201);
        let utf8_json: serde_json::Value = serde_json::from_slice(&utf8_created.body).unwrap();
        assert_eq!(utf8_json["encoding"].as_str(), Some("utf-8"));

        shutdown();
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn legado_style_book_source_search_info_toc_content() {
        use serde_json::json;
        use std::io::{Read, Write};
        use std::net::TcpListener;

        let _test_guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        shutdown();
        let dir = std::env::temp_dir().join(format!("xbp-core-sources-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);

        let pages: Vec<(&str, &str)> = vec![
            ("/search", r#"<html><body><ul class="book-list"><li class="book"><a class="name" href="/book/1">测试小说</a><span class="author">作者甲</span><img class="cover" src="/cover/1.jpg"></li></ul></body></html>"#),
            ("/book/1", r#"<html><body><h1 class="title">测试小说</h1><span class="author">作者甲</span><a id="toc" href="/toc/1" data-toc="/toc/1">目录</a><p class="intro">一段简介</p><span class="extra">补充</span></body></html>"#),
            ("/toc/1", r#"<html><body><div class="chapters"><a href="/chapter/1">第一章 开始</a><a href="/chapter/2">第二章 继续</a></div></body></html>"#),
            ("/chapter/1", r#"<html><body><div id="content"><p>这是正文第一段。</p><p>第二段 &amp; 结束。</p></div><div id="other">不要的内容</div></body></html>"#),
        ];
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        let server = std::thread::spawn(move || {
            for _ in 0..pages.len() {
                let (mut stream, _) = listener.accept().unwrap();
                let mut request = [0u8; 4096];
                let read = stream.read(&mut request).unwrap_or(0);
                let text = String::from_utf8_lossy(&request[..read]);
                let path = text.lines().next().unwrap_or("").split_whitespace().nth(1).unwrap_or("");
                let body = pages
                    .iter()
                    .find(|(prefix, _)| path.starts_with(prefix))
                    .map(|(_, body)| *body)
                    .unwrap_or("<html><body>not found</body></html>");
                let header = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len()
                );
                stream.write_all(header.as_bytes()).unwrap();
                stream.write_all(body.as_bytes()).unwrap();
            }
        });

        init(
            String::new(),
            String::new(),
            String::new(),
            dir.display().to_string(),
            0,
            false,
            String::new(),
        )
        .expect("init");

        let source_json = json!({
            "bookSourceName": "测试书源",
            "bookSourceUrl": format!("http://{address}"),
            "searchUrl": "/search?q={{key}}",
            "ruleSearch": {
                "bookList": "class.book-list@tag.li",
                "name": "class.missing@text || tag.a.0@text",
                "author": "class.author@text ##作者##作家",
                "bookUrl": "tag.a.0@href",
                "coverUrl": "class.cover@src"
            },
            "ruleBookInfo": {
                "name": "class.title@text",
                "author": "class.author@text",
                "intro": "class.intro@text && class.extra@text",
                "tocUrl": "id.toc@data-toc"
            },
            "ruleToc": {
                "chapterList": "class.chapters@tag.a",
                "chapterName": "text",
                "chapterUrl": "href"
            },
            "ruleContent": { "content": "id.content@html" }
        });
        let imported = request(
            "src-import".into(),
            "POST".into(),
            "/api/v1/sources".into(),
            String::new(),
            source_json.to_string().into_bytes(),
            0,
        );
        assert_eq!(imported.status, 201, "{}", String::from_utf8_lossy(&imported.body));
        let imported_json: serde_json::Value = serde_json::from_slice(&imported.body).unwrap();
        let source_id = imported_json["sources"][0]["id"].as_str().unwrap().to_owned();
        assert_eq!(imported_json["sources"][0]["name"].as_str(), Some("测试书源"));

        // 重复 URL 拒绝；JavaScript 书源明确拒绝。
        let duplicate = request("src-dup".into(), "POST".into(), "/api/v1/sources".into(), String::new(), source_json.to_string().into_bytes(), 0);
        assert_eq!(duplicate.status, 409);
        let js_source = json!({
            "bookSourceName": "JS Source",
            "bookSourceUrl": "https://example.invalid",
            "searchUrl": "@js:result",
            "ruleSearch": {}
        });
        let js_imported = request("src-js".into(), "POST".into(), "/api/v1/sources".into(), String::new(), js_source.to_string().into_bytes(), 0);
        assert_eq!(js_imported.status, 400, "{}", String::from_utf8_lossy(&js_imported.body));

        let listed = request("src-list".into(), "GET".into(), "/api/v1/sources".into(), String::new(), vec![], 0);
        let listed_json: serde_json::Value = serde_json::from_slice(&listed.body).unwrap();
        assert_eq!(listed_json["sources"].as_array().unwrap().len(), 1);

        let searched = request("src-search".into(), "GET".into(), format!("/api/v1/sources/{source_id}/search"), "key=hello".into(), vec![], 0);
        assert_eq!(searched.status, 200, "{}", String::from_utf8_lossy(&searched.body));
        let searched_json: serde_json::Value = serde_json::from_slice(&searched.body).unwrap();
        let results = searched_json["results"].as_array().unwrap();
        assert_eq!(results.len(), 1);
        assert_eq!(results[0]["name"].as_str(), Some("测试小说"));
        assert_eq!(results[0]["author"].as_str(), Some("作家甲"));
        let book_url = results[0]["bookUrl"].as_str().unwrap().to_owned();
        assert_eq!(book_url, format!("http://{address}/book/1"));
        assert_eq!(results[0]["coverUrl"].as_str(), Some(format!("http://{address}/cover/1.jpg").as_str()));

        let encoded_book = crate::library::query_param(&format!("url={book_url}"), "url").unwrap();
        let book = request("src-book".into(), "GET".into(), format!("/api/v1/sources/{source_id}/book"), format!("url={encoded_book}"), vec![], 0);
        assert_eq!(book.status, 200, "{}", String::from_utf8_lossy(&book.body));
        let book_json: serde_json::Value = serde_json::from_slice(&book.body).unwrap();
        assert_eq!(book_json["book"]["name"].as_str(), Some("测试小说"));
        assert_eq!(book_json["book"]["author"].as_str(), Some("作者甲"));
        assert_eq!(book_json["book"]["intro"].as_str(), Some("一段简介\n补充"));
        let toc_url = book_json["book"]["tocUrl"].as_str().unwrap().to_owned();
        assert_eq!(toc_url, format!("http://{address}/toc/1"));

        let toc = request("src-toc".into(), "GET".into(), format!("/api/v1/sources/{source_id}/toc"), format!("url={toc_url}"), vec![], 0);
        assert_eq!(toc.status, 200, "{}", String::from_utf8_lossy(&toc.body));
        let toc_json: serde_json::Value = serde_json::from_slice(&toc.body).unwrap();
        let chapters = toc_json["chapters"].as_array().unwrap();
        assert_eq!(chapters.len(), 2);
        assert_eq!(chapters[0]["title"].as_str(), Some("第一章 开始"));
        let chapter_url = chapters[0]["url"].as_str().unwrap().to_owned();
        assert_eq!(chapter_url, format!("http://{address}/chapter/1"));

        let content = request("src-content".into(), "GET".into(), format!("/api/v1/sources/{source_id}/content"), format!("url={chapter_url}"), vec![], 0);
        assert_eq!(content.status, 200, "{}", String::from_utf8_lossy(&content.body));
        let content_json: serde_json::Value = serde_json::from_slice(&content.body).unwrap();
        let text = content_json["content"].as_str().unwrap();
        assert!(text.contains("这是正文第一段。"), "{text}");
        assert!(text.contains("第二段 & 结束。"), "{text}");
        assert!(!text.contains("不要的内容"), "other element leaked: {text}");
        assert!(!text.contains("<p>"), "html tags leaked: {text}");

        let deleted = request("src-del".into(), "DELETE".into(), format!("/api/v1/sources/{source_id}"), String::new(), vec![], 0);
        assert_eq!(deleted.status, 200);

        server.join().unwrap();
        shutdown();
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn reading_progress_and_bookmarks_persist() {
        let _test_guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        shutdown();
        let dir = std::env::temp_dir().join(format!("xbp-core-reading-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        let init_args = || {
            (
                String::new(),
                String::new(),
                String::new(),
                dir.display().to_string(),
                0u16,
                false,
                String::new(),
            )
        };
        let args = init_args();
        init(args.0, args.1, args.2, args.3, args.4, args.5, args.6).expect("init");

        let body = r#"{"title":"阅读测试","author":"小宝","content":"第一章 开始\n正文一。\n第二章 继续\n正文二。"}"#;
        let created = request("read-import".into(), "POST".into(), "/api/v1/local/books".into(), String::new(), body.as_bytes().to_vec(), 0);
        assert_eq!(created.status, 201, "{}", String::from_utf8_lossy(&created.body));
        let created_json: serde_json::Value = serde_json::from_slice(&created.body).unwrap();
        let book_id = created_json["book"]["id"].as_str().unwrap().to_owned();

        let initial = request("progress-get0".into(), "GET".into(), format!("/api/v1/reading/progress/{book_id}"), String::new(), vec![], 0);
        assert_eq!(initial.status, 200);
        let initial_json: serde_json::Value = serde_json::from_slice(&initial.body).unwrap();
        assert!(initial_json["progress"].is_null());

        let saved = request("progress-save".into(), "PUT".into(), format!("/api/v1/reading/progress/{book_id}"), String::new(), br#"{"chapterIndex":1,"offset":120}"#.to_vec(), 0);
        assert_eq!(saved.status, 200, "{}", String::from_utf8_lossy(&saved.body));
        let saved_json: serde_json::Value = serde_json::from_slice(&saved.body).unwrap();
        assert_eq!(saved_json["progress"]["chapterIndex"].as_u64(), Some(1));
        assert_eq!(saved_json["progress"]["offset"].as_u64(), Some(120));

        let progress_list = request("progress-list".into(), "GET".into(), "/api/v1/reading/progress".into(), String::new(), vec![], 0);
        let progress_list_json: serde_json::Value = serde_json::from_slice(&progress_list.body).unwrap();
        assert_eq!(progress_list_json["progress"].as_array().unwrap().len(), 1);

        let invalid_progress = request("progress-bad".into(), "PUT".into(), format!("/api/v1/reading/progress/{book_id}"), String::new(), br#"{"chapterIndex":9,"offset":0}"#.to_vec(), 0);
        assert_eq!(invalid_progress.status, 400);
        let negative_progress = request("progress-neg".into(), "PUT".into(), format!("/api/v1/reading/progress/{book_id}"), String::new(), br#"{"chapterIndex":-1,"offset":0}"#.to_vec(), 0);
        assert_eq!(negative_progress.status, 400);
        let unknown_book = request("progress-missing".into(), "PUT".into(), "/api/v1/reading/progress/local_unknown".into(), String::new(), br#"{"chapterIndex":0,"offset":0}"#.to_vec(), 0);
        assert_eq!(unknown_book.status, 404);

        let bookmark_body = r#"{"chapterIndex":1,"offset":0,"title":"第二章 继续","note":"精彩","extra":"ignored"}"#;
        let bookmark_created = request("bm-add".into(), "POST".into(), format!("/api/v1/reading/bookmarks/{book_id}"), String::new(), bookmark_body.as_bytes().to_vec(), 0);
        assert_eq!(bookmark_created.status, 201, "{}", String::from_utf8_lossy(&bookmark_created.body));
        let bookmark_json: serde_json::Value = serde_json::from_slice(&bookmark_created.body).unwrap();
        let bookmark_id = bookmark_json["bookmark"]["id"].as_str().unwrap().to_owned();
        assert_eq!(bookmark_json["bookmark"]["chapterTitle"].as_str(), Some("第二章 继续"));
        assert_eq!(bookmark_json["bookmark"]["note"].as_str(), Some("精彩"));

        let invalid_bookmark = request("bm-bad".into(), "POST".into(), format!("/api/v1/reading/bookmarks/{book_id}"), String::new(), br#"{"chapterIndex":9,"offset":0}"#.to_vec(), 0);
        assert_eq!(invalid_bookmark.status, 400);

        // 重启核心后进度和书签都还在。
        shutdown();
        let args = init_args();
        init(args.0, args.1, args.2, args.3, args.4, args.5, args.6).expect("re-init");
        let progress_after = request("progress-after".into(), "GET".into(), format!("/api/v1/reading/progress/{book_id}"), String::new(), vec![], 0);
        let progress_after_json: serde_json::Value = serde_json::from_slice(&progress_after.body).unwrap();
        assert_eq!(progress_after_json["progress"]["chapterIndex"].as_u64(), Some(1));
        assert_eq!(progress_after_json["progress"]["offset"].as_u64(), Some(120));

        let bookmarks = request("bm-list".into(), "GET".into(), format!("/api/v1/reading/bookmarks/{book_id}"), String::new(), vec![], 0);
        let bookmarks_json: serde_json::Value = serde_json::from_slice(&bookmarks.body).unwrap();
        assert_eq!(bookmarks_json["bookmarks"].as_array().unwrap().len(), 1);

        let bookmark_deleted = request("bm-del".into(), "DELETE".into(), format!("/api/v1/reading/bookmarks/{book_id}/{bookmark_id}"), String::new(), vec![], 0);
        assert_eq!(bookmark_deleted.status, 200);
        let bookmarks_after = request("bm-list2".into(), "GET".into(), format!("/api/v1/reading/bookmarks/{book_id}"), String::new(), vec![], 0);
        let bookmarks_after_json: serde_json::Value = serde_json::from_slice(&bookmarks_after.body).unwrap();
        assert!(bookmarks_after_json["bookmarks"].as_array().unwrap().is_empty());

        let progress_deleted = request("progress-del".into(), "DELETE".into(), format!("/api/v1/reading/progress/{book_id}"), String::new(), vec![], 0);
        assert_eq!(progress_deleted.status, 200);
        let progress_after_delete = request("progress-end".into(), "GET".into(), format!("/api/v1/reading/progress/{book_id}"), String::new(), vec![], 0);
        let progress_after_delete_json: serde_json::Value = serde_json::from_slice(&progress_after_delete.body).unwrap();
        assert!(progress_after_delete_json["progress"].is_null());

        shutdown();
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn source_reading_progress_and_bookmarks_persist() {
        use serde_json::json;
        let _test_guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        shutdown();
        let dir = std::env::temp_dir().join(format!("xbp-core-source-reading-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        let init_args = || {
            (
                String::new(),
                String::new(),
                String::new(),
                dir.display().to_string(),
                0u16,
                false,
                String::new(),
            )
        };
        let args = init_args();
        init(args.0, args.1, args.2, args.3, args.4, args.5, args.6).expect("init");

        let source = json!({
            "bookSourceName": "Source Reading Test",
            "bookSourceUrl": "https://example.invalid",
            "searchUrl": "/search?q={{key}}",
            "ruleSearch": { "bookList": "class.book" }
        });
        let imported = request("src-read-import".into(), "POST".into(), "/api/v1/sources".into(), String::new(), source.to_string().into_bytes(), 0);
        assert_eq!(imported.status, 201, "{}", String::from_utf8_lossy(&imported.body));
        let imported_json: serde_json::Value = serde_json::from_slice(&imported.body).unwrap();
        let source_id = imported_json["sources"][0]["id"].as_str().unwrap().to_owned();
        let book_url = "https://example.invalid/book/1";
        let chapter_url = "https://example.invalid/ch/1";
        let enc_book = "https%3A%2F%2Fexample.invalid%2Fbook%2F1";
        let progress_query = format!("sourceId={source_id}&bookUrl={enc_book}");
        let bookmarks_query = format!("sourceId={source_id}&bookUrl={enc_book}");
        let progress_path = "/api/v1/reading/source/progress".to_owned();
        let bookmarks_path = "/api/v1/reading/source/bookmarks".to_owned();

        let initial = request("sr-progress0".into(), "GET".into(), progress_path.clone(), progress_query.clone(), vec![], 0);
        assert_eq!(initial.status, 200);
        let initial_json: serde_json::Value = serde_json::from_slice(&initial.body).unwrap();
        assert!(initial_json["progress"].is_null());

        let body = json!({
            "chapterUrl": chapter_url,
            "chapterIndex": 0,
            "chapterTitle": "第一章 起点",
            "offset": 480
        });
        let saved = request("sr-progress-save".into(), "PUT".into(), progress_path.clone(), progress_query.clone(), body.to_string().into_bytes(), 0);
        assert_eq!(saved.status, 200, "{}", String::from_utf8_lossy(&saved.body));
        let saved_json: serde_json::Value = serde_json::from_slice(&saved.body).unwrap();
        assert_eq!(saved_json["progress"]["chapterTitle"].as_str(), Some("第一章 起点"));
        assert_eq!(saved_json["progress"]["offset"].as_u64(), Some(480));
        assert_eq!(saved_json["progress"]["bookUrl"].as_str(), Some(book_url));

        let bookmark = json!({
            "chapterUrl": chapter_url,
            "chapterIndex": 0,
            "chapterTitle": "第一章 起点",
            "note": "精彩"
        });
        let bookmark_created = request("sr-bm-add".into(), "POST".into(), bookmarks_path.clone(), bookmarks_query.clone(), bookmark.to_string().into_bytes(), 0);
        assert_eq!(bookmark_created.status, 201, "{}", String::from_utf8_lossy(&bookmark_created.body));
        let bookmark_json: serde_json::Value = serde_json::from_slice(&bookmark_created.body).unwrap();
        let bookmark_id = bookmark_json["bookmark"]["id"].as_str().unwrap().to_owned();
        assert_eq!(bookmark_json["bookmark"]["note"].as_str(), Some("精彩"));

        let missing_source = request("sr-missing".into(), "GET".into(), "/api/v1/reading/source/progress".into(), "sourceId=nope&bookUrl=https%3A%2F%2Fexample.invalid%2Fbook%2F1".into(), vec![], 0);
        assert_eq!(missing_source.status, 404);
        let bad_url = request("sr-bad-url".into(), "PUT".into(), "/api/v1/reading/source/progress".into(), format!("sourceId={source_id}&bookUrl=file%3A%2F%2F%2Fetc%2Fpasswd"), body.to_string().into_bytes(), 0);
        assert_eq!(bad_url.status, 400);
        let bad_index = request("sr-bad-index".into(), "PUT".into(), progress_path.clone(), progress_query.clone(), br#"{"chapterUrl":"https://example.invalid/ch/2","chapterIndex":-1}"#.to_vec(), 0);
        assert_eq!(bad_index.status, 400);

        // 重启核心后书源进度与书签保留。
        shutdown();
        let args = init_args();
        init(args.0, args.1, args.2, args.3, args.4, args.5, args.6).expect("re-init");
        let progress_after = request("sr-progress-after".into(), "GET".into(), progress_path.clone(), progress_query.clone(), vec![], 0);
        let progress_after_json: serde_json::Value = serde_json::from_slice(&progress_after.body).unwrap();
        assert_eq!(progress_after_json["progress"]["offset"].as_u64(), Some(480));
        assert_eq!(progress_after_json["progress"]["chapterUrl"].as_str(), Some(chapter_url));

        let bookmarks = request("sr-bm-list".into(), "GET".into(), bookmarks_path.clone(), bookmarks_query.clone(), vec![], 0);
        let bookmarks_json: serde_json::Value = serde_json::from_slice(&bookmarks.body).unwrap();
        assert_eq!(bookmarks_json["bookmarks"].as_array().unwrap().len(), 1);

        let delete_path = format!("/api/v1/reading/source/bookmarks/{bookmark_id}");
        let delete_query = format!("sourceId={source_id}&bookUrl={enc_book}");
        let deleted = request("sr-bm-del".into(), "DELETE".into(), delete_path, delete_query, vec![], 0);
        assert_eq!(deleted.status, 200);
        let bookmarks_after = request("sr-bm-list2".into(), "GET".into(), bookmarks_path, bookmarks_query.clone(), vec![], 0);
        let bookmarks_after_json: serde_json::Value = serde_json::from_slice(&bookmarks_after.body).unwrap();
        assert!(bookmarks_after_json["bookmarks"].as_array().unwrap().is_empty());

        let progress_deleted = request("sr-progress-del".into(), "DELETE".into(), progress_path, progress_query.clone(), vec![], 0);
        assert_eq!(progress_deleted.status, 200);

        shutdown();
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn legado_json_api_book_source_search_info_toc_content() {
        use serde_json::json;
        use std::io::{Read, Write};
        use std::net::TcpListener;

        let _test_guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        shutdown();
        let dir = std::env::temp_dir().join(format!("xbp-core-json-source-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);

        let pages: Vec<(&str, String)> = vec![
            (
                "/search",
                json!({
                    "code": 0,
                    "data": { "list": [{
                        "id": "1",
                        "title": "JSON小说",
                        "author": "作者JSON",
                        "cover": "/img/1.jpg",
                        "url": "/book/1",
                        "intro": "搜索简介"
                    }] }
                })
                .to_string(),
            ),
            (
                "/book/1",
                json!({
                    "data": {
                        "name": "JSON小说",
                        "author": "作者JSON",
                        "intro": "JSON 简介",
                        "tocUrl": "/toc/1"
                    }
                })
                .to_string(),
            ),
            (
                "/toc/1",
                json!({
                    "data": { "chapters": [
                        {"title": "第一章 JSON", "url": "/chapter/1"},
                        {"title": "第二章 JSON", "url": "/chapter/2"}
                    ] }
                })
                .to_string(),
            ),
            (
                "/chapter/1",
                json!({ "data": { "content": "JSON 正文第一段。\n第二段。" } }).to_string(),
            ),
        ];
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        let server = std::thread::spawn(move || {
            for _ in 0..pages.len() {
                let (mut stream, _) = listener.accept().unwrap();
                let mut request = [0u8; 4096];
                let read = stream.read(&mut request).unwrap_or(0);
                let text = String::from_utf8_lossy(&request[..read]);
                let path = text.lines().next().unwrap_or("").split_whitespace().nth(1).unwrap_or("");
                let body = pages
                    .iter()
                    .find(|(prefix, _)| path.starts_with(prefix))
                    .map(|(_, body)| body.as_str())
                    .unwrap_or(r#"{"error":"not found"}"#);
                let header = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len()
                );
                stream.write_all(header.as_bytes()).unwrap();
                stream.write_all(body.as_bytes()).unwrap();
            }
        });

        init(
            String::new(),
            String::new(),
            String::new(),
            dir.display().to_string(),
            0,
            false,
            String::new(),
        )
        .expect("init");

        let source_json = json!({
            "bookSourceName": "JSON 测试书源",
            "bookSourceUrl": format!("http://{address}"),
            "searchUrl": "/search?q={{key}}",
            "ruleSearch": {
                "bookList": "$.data.list[*]",
                "name": "$.title",
                "author": "$.author",
                "bookUrl": "$.url",
                "coverUrl": "$.cover",
                "intro": "$.intro"
            },
            "ruleBookInfo": {
                "name": "@json:$.data.name",
                "author": "$.data.author",
                "intro": "$.data.intro",
                "tocUrl": "$.data.tocUrl"
            },
            "ruleToc": {
                "chapterList": "$.data.chapters[*]",
                "chapterName": "$.title",
                "chapterUrl": "$.url"
            },
            "ruleContent": { "content": "$.data.content" }
        });
        let imported = request("json-src-import".into(), "POST".into(), "/api/v1/sources".into(), String::new(), source_json.to_string().into_bytes(), 0);
        assert_eq!(imported.status, 201, "{}", String::from_utf8_lossy(&imported.body));
        let imported_json: serde_json::Value = serde_json::from_slice(&imported.body).unwrap();
        let source_id = imported_json["sources"][0]["id"].as_str().unwrap().to_owned();

        let searched = request("json-src-search".into(), "GET".into(), format!("/api/v1/sources/{source_id}/search"), "key=hello".into(), vec![], 0);
        assert_eq!(searched.status, 200, "{}", String::from_utf8_lossy(&searched.body));
        let searched_json: serde_json::Value = serde_json::from_slice(&searched.body).unwrap();
        let results = searched_json["results"].as_array().unwrap();
        assert_eq!(results.len(), 1);
        assert_eq!(results[0]["name"].as_str(), Some("JSON小说"));
        assert_eq!(results[0]["author"].as_str(), Some("作者JSON"));
        assert_eq!(results[0]["intro"].as_str(), Some("搜索简介"));
        let book_url = results[0]["bookUrl"].as_str().unwrap().to_owned();
        assert_eq!(book_url, format!("http://{address}/book/1"));
        assert_eq!(results[0]["coverUrl"].as_str(), Some(format!("http://{address}/img/1.jpg").as_str()));

        let book = request("json-src-book".into(), "GET".into(), format!("/api/v1/sources/{source_id}/book"), format!("url={book_url}"), vec![], 0);
        assert_eq!(book.status, 200, "{}", String::from_utf8_lossy(&book.body));
        let book_json: serde_json::Value = serde_json::from_slice(&book.body).unwrap();
        assert_eq!(book_json["book"]["name"].as_str(), Some("JSON小说"));
        assert_eq!(book_json["book"]["intro"].as_str(), Some("JSON 简介"));
        let toc_url = book_json["book"]["tocUrl"].as_str().unwrap().to_owned();
        assert_eq!(toc_url, format!("http://{address}/toc/1"));

        let toc = request("json-src-toc".into(), "GET".into(), format!("/api/v1/sources/{source_id}/toc"), format!("url={toc_url}"), vec![], 0);
        assert_eq!(toc.status, 200, "{}", String::from_utf8_lossy(&toc.body));
        let toc_json: serde_json::Value = serde_json::from_slice(&toc.body).unwrap();
        let chapters = toc_json["chapters"].as_array().unwrap();
        assert_eq!(chapters.len(), 2);
        assert_eq!(chapters[0]["title"].as_str(), Some("第一章 JSON"));
        let chapter_url = chapters[0]["url"].as_str().unwrap().to_owned();
        assert_eq!(chapter_url, format!("http://{address}/chapter/1"));

        let content = request("json-src-content".into(), "GET".into(), format!("/api/v1/sources/{source_id}/content"), format!("url={chapter_url}"), vec![], 0);
        assert_eq!(content.status, 200, "{}", String::from_utf8_lossy(&content.body));
        let content_json: serde_json::Value = serde_json::from_slice(&content.body).unwrap();
        let text = content_json["content"].as_str().unwrap();
        assert!(text.contains("JSON 正文第一段。"), "{text}");
        assert!(text.contains("第二段。"), "{text}");

        server.join().unwrap();
        shutdown();
        let _ = fs::remove_dir_all(&dir);
    }
}
