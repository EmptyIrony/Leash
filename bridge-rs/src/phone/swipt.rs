//! The bridge as an MCP client of Swipt: the session-ful Streamable HTTP transport (initialize, Mcp-Session-Id), each
//! POST carried by the Leash app on the phone (client.rs relay_post).

use super::PhoneError;
use crate::client::RelayResult;
use crate::json::{self, Value};
use crate::rt::{self, Cancel};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

/// Offered to Swipt in initialize; it answers with the revision it speaks, and that one is used.
const SWIPT_MCP_VERSION: &str = "2025-06-18";

/// One HTTP POST: (body, headers, timeout) -> {status, headers (lower-case), body}, or why no answer came.
pub type PostFn = Arc<dyn Fn(String, Value, u64) -> RelayResult + Send + Sync>;

fn split_events(body: &str) -> Vec<&str> {
    // events end at a blank line: \n\n, \r\n\r\n or a mix
    let mut out = Vec::new();
    let (b, mut start, mut i) = (body.as_bytes(), 0, 0);
    while i < b.len() {
        if b[i] == b'\n' {
            let j = i + 1 + usize::from(b.get(i + 1) == Some(&b'\r'));
            if b.get(j) == Some(&b'\n') { out.push(&body[start..i - usize::from(i > 0 && b[i - 1] == b'\r')]); start = j + 1; i = j + 1; continue; }
        }
        i += 1;
    }
    out.push(&body[start..]);
    out
}

/// The JSON-RPC answer to request id in an HTTP response body: plain JSON, or a text/event-stream whose events are
/// JSON-RPC messages (notifications such as progress come before the answer and are skipped).
pub fn mcp_answer(content_type: &str, body: &str, id: u64) -> Option<Value> {
    let pick = |m: &Value| (m.is_object() && m.get("id") == &Value::from(id) && (m.has("result") || m.has("error"))).then(|| m.clone());
    if content_type.len() >= 17 && content_type[..17].eq_ignore_ascii_case("text/event-stream") {
        for event in split_events(body) {
            let data: Vec<&str> = event.split('\n').map(|l| l.strip_suffix('\r').unwrap_or(l)).filter_map(|l| l.strip_prefix("data:")).map(|l| l.strip_prefix(' ').unwrap_or(l)).collect();
            if data.is_empty() { continue; }
            let Ok(m) = json::parse(&data.join("\n")) else { continue };
            if let Some(hit) = pick(&m) { return Some(hit); }
        }
        return None;
    }
    let m = json::parse(body).ok()?;
    match &m { Value::Array(a) => a.iter().find_map(pick), _ => pick(&m) }
}

#[derive(Default)]
struct Session { id: Option<String>, protocol: Option<String> }

/// One MCP session with Swipt (it keeps a JavaScript session per MCP session).
pub struct SwiptClient {
    post: PostFn,
    version: String,
    session: Mutex<Session>,
    /// held while initialize runs: requests that start together share one handshake
    starting: Mutex<()>,
    next_id: AtomicU64,
}

fn clip(s: &str) -> String { s.trim().chars().take(200).collect() }

impl SwiptClient {
    pub fn new(post: PostFn, version: &str) -> SwiptClient {
        SwiptClient { post, version: version.into(), session: Mutex::new(Session::default()), starting: Mutex::new(()), next_id: AtomicU64::new(1) }
    }

    fn headers(&self) -> Value {
        let s = self.session.lock().unwrap();
        let mut h = obj! { "content-type" => "application/json", "accept" => "application/json, text/event-stream" };
        if let Some(id) = &s.id { h.set("mcp-session-id", id.as_str()); }
        if let Some(p) = &s.protocol { h.set("mcp-protocol-version", p.as_str()); }
        h
    }

    fn do_post(&self, body: Value, timeout_ms: u64) -> Result<Value, PhoneError> {
        (self.post)(body.to_json(), self.headers(), timeout_ms).map_err(|(k, d)| PhoneError::new(&k, d))
    }

    /// Ok(None): Swipt no longer knows the session.
    fn exchange(&self, method: &str, params: Option<Value>, timeout_ms: u64, cancel: Option<&Cancel>) -> Result<Option<(Value, Value)>, PhoneError> {
        let id = self.next_id.fetch_add(1, Ordering::SeqCst);
        if cancel.is_some_and(Cancel::is_cancelled) { return Err(PhoneError::new("cancelled", "")); }
        // Stopped while Swipt works on it: say so (MCP's notifications/cancelled). Swipt then ends the script and answers
        // the request, so the POST below still returns, with what it has to say about the cancelled call.
        let finished = Arc::new(AtomicBool::new(false));
        if let Some(c) = cancel {
            let (post, headers, f) = (self.post.clone(), self.headers(), finished.clone());
            c.on_cancel(move || {
                if f.load(Ordering::SeqCst) { return; }
                let body = obj! { "jsonrpc" => "2.0", "method" => "notifications/cancelled", "params" => obj! { "requestId" => id, "reason" => "stopped" } }.to_json();
                rt::spawn("swipt-cancel", move || { let _ = post(body, headers, 15000); });
            });
        }
        let mut msg = obj! { "jsonrpc" => "2.0", "id" => id, "method" => method };
        if let Some(p) = params { msg.set("params", p); }
        let res = self.do_post(msg, timeout_ms);
        finished.store(true, Ordering::SeqCst);
        let res = res?;
        let (status, body) = (res.get("status").as_u64().unwrap_or(0), res.get("body").str_or_empty());
        let more = |s: &str| if body.is_empty() { s.to_string() } else { format!("{}: {}", s, clip(body)) };
        if status == 401 { return Err(PhoneError::new("auth", "HTTP 401")); }
        if status == 403 { return Err(PhoneError::new("refused", more("HTTP 403"))); }
        if status == 404 && self.session.lock().unwrap().id.is_some() { return Ok(None); }
        let msg = mcp_answer(res.at(&["headers", "content-type"]).str_or_empty(), body, id)
            .ok_or_else(|| PhoneError::new("protocol", more(&format!("HTTP {}", status))))?;
        Ok(Some((res, msg)))
    }

    /// initialize + notifications/initialized, once; a failed start is tried again by the next request.
    fn start(&self, timeout_ms: u64) -> Result<(), PhoneError> {
        let _g = self.starting.lock().unwrap();
        if self.session.lock().unwrap().protocol.is_some() { return Ok(()); }
        let init = obj! { "protocolVersion" => SWIPT_MCP_VERSION, "capabilities" => Value::object(),
            "clientInfo" => obj! { "name" => "leash-bridge", "title" => "Leash", "version" => self.version.as_str() } };
        let Some((res, msg)) = self.exchange("initialize", Some(init), timeout_ms, None)? else {
            return Err(PhoneError::new("protocol", "initialize: HTTP 404"));
        };
        if !msg.get("error").is_null() { return Err(PhoneError::new("protocol", format!("initialize: {}", msg.at(&["error", "message"]).as_str().unwrap_or("error")))); }
        {
            let mut s = self.session.lock().unwrap();
            s.id = res.at(&["headers", "mcp-session-id"]).as_str().map(String::from);
            s.protocol = Some(msg.at(&["result", "protocolVersion"]).as_str().unwrap_or(SWIPT_MCP_VERSION).to_string());
        }
        let done = self.do_post(obj! { "jsonrpc" => "2.0", "method" => "notifications/initialized" }, timeout_ms)?;
        let status = done.get("status").as_u64().unwrap_or(0);
        if status >= 400 { self.forget(); return Err(PhoneError::new("protocol", format!("initialized: HTTP {}", status))); }
        Ok(())
    }

    pub fn forget(&self) { *self.session.lock().unwrap() = Session::default(); }
    pub fn session_id(&self) -> Option<String> { self.session.lock().unwrap().id.clone() }

    /// The result of an MCP request; cancelling ends it in Swipt. Swipt ends a session that sat idle for an hour (and
    /// all of them when it restarts): the request then goes out once more in a new session, whose JavaScript session
    /// starts empty.
    pub fn request(&self, method: &str, params: Value, timeout_ms: u64, cancel: Option<&Cancel>) -> Result<Value, PhoneError> {
        for attempt in 0.. {
            self.start(timeout_ms.min(30000))?;
            let Some((_, msg)) = self.exchange(method, Some(params.clone()), timeout_ms, cancel)? else {
                self.forget();
                if attempt == 0 { continue; }
                return Err(PhoneError::new("protocol", "Swipt keeps ending the MCP session"));
            };
            let err = msg.get("error");
            if !err.is_null() {
                let m = err.get("message").as_str().map(String::from).unwrap_or_else(|| format!("error {}", err.get("code").to_js_string()));
                return Err(PhoneError::new("protocol", m));
            }
            return Ok(msg.get("result").clone());
        }
        unreachable!()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mcp_answer_finds_the_answer_in_json_and_in_an_event_stream() {
        let answer = obj! { "jsonrpc" => "2.0", "id" => 7, "result" => obj! { "ok" => true } };
        assert_eq!(mcp_answer("application/json", &answer.to_json(), 7), Some(answer.clone()));
        assert_eq!(mcp_answer("application/json", &answer.to_json(), 8), None);
        assert_eq!(mcp_answer("application/json; charset=utf-8", "not json", 7), None);
        let stream = format!(": keepalive\r\n\r\nevent: message\r\ndata: {{\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\",\"params\":{{}}}}\r\n\r\nevent: message\ndata: {}\n\n", answer.to_json());
        assert_eq!(mcp_answer("text/event-stream", &stream, 7), Some(answer.clone()));
        assert_eq!(mcp_answer("TEXT/EVENT-STREAM", &stream, 7), Some(answer));
        assert_eq!(mcp_answer("text/event-stream", &stream, 9), None);
        let e = mcp_answer("application/json", r#"{"jsonrpc":"2.0","id":7,"error":{"code":-1,"message":"x"}}"#, 7).unwrap();
        assert_eq!(e.at(&["error", "code"]).as_f64(), Some(-1.0));
        assert!(mcp_answer("application/json", r#"[{"jsonrpc":"2.0","method":"x"},{"jsonrpc":"2.0","id":7,"result":1}]"#, 7).is_some());
    }

    #[test]
    fn one_handshake_for_requests_that_start_together_and_a_time_limit_is_a_phone_error() {
        let inits = Arc::new(AtomicU64::new(0));
        let i2 = inits.clone();
        let post: PostFn = Arc::new(move |body: String, _h: Value, _t: u64| {
            let m = json::parse(&body).unwrap();
            let method = m.get("method").to_js_string();
            if method == "initialize" {
                i2.fetch_add(1, Ordering::SeqCst);
                rt::sleep_ms(50);
                let r = obj! { "jsonrpc" => "2.0", "id" => m.get("id").clone(), "result" => obj! { "protocolVersion" => "2025-06-18" } };
                return Ok(obj! { "status" => 200, "headers" => obj! { "content-type" => "application/json", "mcp-session-id" => "s1" }, "body" => r.to_json() });
            }
            if method.starts_with("notifications/") { return Ok(obj! { "status" => 202, "headers" => Value::object(), "body" => "" }); }
            if method == "slow" { return Err(("timeout".to_string(), "1 s".to_string())); }
            let r = obj! { "jsonrpc" => "2.0", "id" => m.get("id").clone(), "result" => obj! { "tools" => Vec::<Value>::new() } };
            Ok(obj! { "status" => 200, "headers" => obj! { "content-type" => "application/json" }, "body" => r.to_json() })
        });
        let s = Arc::new(SwiptClient::new(post, "1"));
        let ds: Vec<_> = (0..3).map(|_| { let s = s.clone(); rt::background("req", move || s.request("tools/list", Value::object(), 5000, None).is_ok()) }).collect();
        assert!(ds.iter().all(|d| d.wait()));
        assert_eq!(inits.load(Ordering::SeqCst), 1);
        assert_eq!(s.session_id().as_deref(), Some("s1"));
        let e = s.request("slow", Value::object(), 1000, None).unwrap_err();
        assert_eq!(e.kind, "timeout");
        assert!(e.text().contains("did not answer in time"));
    }
}
