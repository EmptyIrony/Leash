//! The bridge as an MCP client of the remote workspace server: Phase 1's Streamable HTTP endpoint on the workspace
//! machine (POST /mcp). The Bearer token is added here and stays in the bridge; agents only ever see tool definitions
//! and results through `ExtensionHost` (workspace/ext.rs), never the URL's token.
//!
//! Outbound HTTP goes through the bridge's `FetchFn` (net.rs): the sidecar's Bun `fetch` in production, a test's own
//! closure in unit tests. No new crate, no TLS code here.

use super::args::MAX_BASH_TIMEOUT_MS;
use super::CONVERSATION_META;
use crate::json::Value;
use crate::net::{FetchFn, HttpRequest, HttpResponse};
use crate::phone::swipt::mcp_answer;
use crate::rt::{self, Cancel};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

/// Offered in initialize; the workspace server answers with the revision it speaks.
const MCP_VERSION: &str = "2025-06-18";
const INIT_TIMEOUT_MS: u64 = 5_000;
const LIST_TIMEOUT_MS: u64 = 5_000;
/// A tool call without a `timeout` of its own (Bash takes 120 s then).
const CALL_TIMEOUT_MS: u64 = 360_000;
/// On top of a command's own `timeout`: the way to the workspace machine and back.
const CALL_SLACK_MS: u64 = 30_000;
/// How long a tools/list answer is reused before asking the remote server again.
const TOOLS_TTL_MS: u64 = 30_000;

/// Why a request to the remote workspace failed. Its text never contains the token.
#[derive(Debug, Clone, PartialEq)]
pub struct RemoteError(pub String);

impl std::fmt::Display for RemoteError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result { f.write_str(&self.0) }
}

/// A short excerpt of text for an error message.
fn clip(s: &str) -> String { s.trim().chars().take(200).collect() }

#[derive(Default)]
struct Session { protocol: Option<String> }

#[derive(Default)]
struct ToolsCache {
    last_ok: Option<(u64, Vec<Value>)>,
    last_err: Option<(u64, String)>,
}

/// One configured remote workspace server, shared by every conversation the extension attaches to.
pub struct RemoteWorkspaceClient {
    url: String,
    token: String,
    post: FetchFn,
    session: Mutex<Session>,
    /// held while initialize runs: requests that start together share one handshake
    starting: Mutex<()>,
    /// serializes concurrent tools/list refreshes so callers share the cached result/error
    listing: Mutex<()>,
    next_id: AtomicU64,
    tools: Mutex<ToolsCache>,
}

impl RemoteWorkspaceClient {
    pub fn new(url: impl Into<String>, token: impl Into<String>, post: FetchFn) -> RemoteWorkspaceClient {
        RemoteWorkspaceClient {
            url: url.into(), token: token.into(), post,
            session: Mutex::new(Session::default()), starting: Mutex::new(()),
            listing: Mutex::new(()), next_id: AtomicU64::new(1),
            tools: Mutex::new(ToolsCache::default()),
        }
    }

    pub fn url(&self) -> &str { &self.url }

    /// Never let the token out through an error message, even if a server echoed it back.
    pub fn redact(&self, s: &str) -> String {
        if self.token.is_empty() { s.to_string() } else { s.replace(&self.token, "[redacted]") }
    }

    /// One POST /mcp with the Bearer token (and the negotiated protocol version once initialize has run).
    fn post_with_token(&self, body: String, protocol: Option<&str>, timeout_ms: u64) -> Result<HttpResponse, RemoteError> {
        let mut req = HttpRequest::post(&self.url, body).timeout(timeout_ms.max(1))
            .header("content-type", "application/json")
            .header("accept", "application/json, text/event-stream")
            .header("authorization", format!("Bearer {}", self.token));
        if let Some(p) = protocol { req = req.header("mcp-protocol-version", p); }
        (self.post)(req).map_err(|e| RemoteError(format!("the remote workspace could not be reached: {}", self.redact(&clip(&e)))))
    }

    /// One JSON-RPC request (with an id): its result, or why no usable answer came.
    fn exchange(&self, method: &str, params: Option<Value>, timeout_ms: u64, cancel: Option<&Cancel>) -> Result<Value, RemoteError> {
        let id = self.next_id.fetch_add(1, Ordering::SeqCst);
        if cancel.is_some_and(Cancel::is_cancelled) { return Err(RemoteError("cancelled before it reached the remote workspace".into())); }
        let protocol = self.session.lock().unwrap().protocol.clone();
        let mut msg = obj! { "jsonrpc" => "2.0", "id" => id, "method" => method };
        if let Some(p) = params { msg.set("params", p); }
        // Stopped while the remote machine works on it: tell the server (MCP's notifications/cancelled; Phase 1's
        // server acknowledges it with 202 and keeps running). The answer, if one still comes, is ignored by the host.
        let finished = Arc::new(AtomicBool::new(false));
        if let Some(c) = cancel {
            let (post, url, token, f) = (self.post.clone(), self.url.clone(), self.token.clone(), finished.clone());
            c.on_cancel(move || {
                if f.load(Ordering::SeqCst) { return; }
                let body = obj! { "jsonrpc" => "2.0", "method" => "notifications/cancelled", "params" => obj! { "requestId" => id, "reason" => "stopped" } }.to_json();
                rt::spawn("workspace-cancel", move || {
                    let req = HttpRequest::post(&url, body).timeout(10_000)
                        .header("content-type", "application/json")
                        .header("authorization", format!("Bearer {}", token));
                    let _ = post(req);
                });
            });
        }
        let res = self.post_with_token(msg.to_json(), protocol.as_deref(), timeout_ms);
        finished.store(true, Ordering::SeqCst);
        let res = res?;
        let (status, body) = (res.status, res.body);
        if status == 401 || status == 403 {
            return Err(RemoteError(format!("the remote workspace refused the bridge's token (HTTP {})", status)));
        }
        if !(200..300).contains(&status) {
            let detail = if body.trim().is_empty() { String::new() } else { format!(": {}", clip(&self.redact(&body))) };
            return Err(RemoteError(format!("the remote workspace answered HTTP {}{}", status, detail)));
        }
        let ctype = res.headers.get("content-type").map(|v| v.to_js_string()).unwrap_or_default();
        let Some(answer) = mcp_answer(&ctype, &body, id) else {
            return Err(RemoteError(format!("the remote workspace did not answer with JSON-RPC (HTTP {})", status)));
        };
        if !answer.get("error").is_null() {
            let m = answer.at(&["error", "message"]).as_str().map(String::from)
                .unwrap_or_else(|| format!("error {}", answer.at(&["error", "code"]).to_js_string()));
            return Err(RemoteError(self.redact(&m)));
        }
        Ok(answer.get("result").clone())
    }

    /// initialize + notifications/initialized, once; a failed start is tried again by the next request.
    fn start(&self, timeout_ms: u64) -> Result<(), RemoteError> {
        let _g = self.starting.lock().unwrap();
        if self.session.lock().unwrap().protocol.is_some() { return Ok(()); }
        let init = obj! { "protocolVersion" => MCP_VERSION, "capabilities" => Value::object(),
            "clientInfo" => obj! { "name" => "leash-bridge", "title" => "Leash", "version" => env!("CARGO_PKG_VERSION") } };
        let res = self.exchange("initialize", Some(init), timeout_ms, None)?;
        let version = res.get("protocolVersion").as_str().filter(|s| !s.is_empty()).unwrap_or(MCP_VERSION).to_string();
        let note = obj! { "jsonrpc" => "2.0", "method" => "notifications/initialized" }.to_json();
        let done = self.post_with_token(note, Some(&version), timeout_ms)?;
        if done.status == 401 || done.status == 403 {
            return Err(RemoteError(format!("the remote workspace refused the bridge's token (HTTP {})", done.status)));
        }
        if !(200..300).contains(&done.status) {
            return Err(RemoteError(format!("the remote workspace refused initialized (HTTP {})", done.status)));
        }
        self.session.lock().unwrap().protocol = Some(version);
        Ok(())
    }

    /// One MCP request: initialize first if needed, then the request itself.
    pub fn request(&self, method: &str, params: Value, timeout_ms: u64, cancel: Option<&Cancel>) -> Result<Value, RemoteError> {
        self.start(INIT_TIMEOUT_MS)?;
        self.exchange(method, Some(params), timeout_ms.max(1), cancel)
    }

    /// The last tool list the server gave, without asking it.
    pub fn known_tools(&self) -> Option<Vec<Value>> { self.tools.lock().unwrap().last_ok.as_ref().map(|(_, t)| t.clone()) }

    /// The remote server's tool list (Refresh: at most every TOOLS_TTL_MS). Both successes and failures are cached
    /// for TOOLS_TTL_MS so an unreachable host does not stall every subsequent tool call or queue callers.
    pub fn list_tools(&self) -> Result<Vec<Value>, String> {
        let check_cache = || -> Option<Result<Vec<Value>, String>> {
            let g = self.tools.lock().unwrap();
            let now = rt::now_ms();
            if let Some((at, tools)) = g.last_ok.as_ref() && now.saturating_sub(*at) < TOOLS_TTL_MS {
                return Some(Ok(tools.clone()));
            }
            if let Some((at, err)) = g.last_err.as_ref() && now.saturating_sub(*at) < TOOLS_TTL_MS {
                if let Some((_, tools)) = g.last_ok.as_ref() { return Some(Ok(tools.clone())); }
                return Some(Err(err.clone()));
            }
            None
        };
        if let Some(cached) = check_cache() { return cached; }
        let _listing = self.listing.lock().unwrap();
        if let Some(cached) = check_cache() { return cached; }
        match self.request("tools/list", Value::object(), LIST_TIMEOUT_MS, None) {
            Ok(r) => {
                let tools: Vec<Value> = r.get("tools").items().iter().filter(|t| t.get("name").is_string()).cloned().collect();
                let mut g = self.tools.lock().unwrap();
                g.last_ok = Some((rt::now_ms(), tools.clone()));
                g.last_err = None;
                Ok(tools)
            }
            Err(e) => {
                let mut g = self.tools.lock().unwrap();
                g.last_err = Some((rt::now_ms(), e.0.clone()));
                if let Some((_, tools)) = g.last_ok.as_ref() { return Ok(tools.clone()); }
                Err(e.0)
            }
        }
    }

    /// Forward one tools/call to the remote server and return its MCP result ({content, isError}) as is.
    /// `conversation` is the one the call is from, for what stays after it (background commands).
    pub fn call_tool(&self, name: &str, arguments: &Value, conversation: Option<&str>, cancel: &Cancel) -> Result<Value, String> {
        if cancel.is_cancelled() { return Err("cancelled before it reached the remote workspace".into()); }
        let own = arguments.get(if name == "BashOutput" { "wait" } else { "timeout" }).as_f64().filter(|n| n.is_finite() && *n > 0.0);
        let timeout_ms = own.map(|n| (n as u64).min(MAX_BASH_TIMEOUT_MS) + CALL_SLACK_MS).unwrap_or(CALL_TIMEOUT_MS);
        let mut params = obj! { "name" => name, "arguments" => arguments.clone() };
        if let Some(c) = conversation { params.set("_meta", obj! { CONVERSATION_META => c }); }
        let r = self.request("tools/call", params, timeout_ms, Some(cancel)).map_err(|e| e.0)?;
        self.tools.lock().unwrap().last_err = None;
        if r.get("content").is_array() { Ok(r) } else { Ok(Value::from(format!("the remote workspace answered: {}", r.to_json()))) }
    }
}
