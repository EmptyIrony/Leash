//! The Node sidecar (sidecar/sidecar.mjs, built into the binary): it runs the user's extensions and makes the
//! bridge's outbound HTTPS requests. JSON-RPC over its stdio, through the same pipe code as an agent (acp.rs).

use super::{AttachCtx, CallCtx, Extension};
use crate::acp::{AcpEvent, AcpProcess, AcpSpawn, RpcError};
use crate::hub::LogFn;
use crate::json::Value;
use crate::net::{FetchFn, HttpRequest, HttpResponse};
use crate::platform::Env;
use crate::rt::Cancel;
use std::sync::Arc;

pub const SCRIPT: &str = include_str!("../../sidecar/sidecar.mjs");
/// How long attach, instructions and tools may take (a tool call has no limit: Stop ends it).
const ASK_TIMEOUT_MS: u64 = 60_000;

pub struct Sidecar { proc: AcpProcess }

impl Sidecar {
    /// Starts `node` with the sidecar script; its log lines and its stderr go to `log`.
    pub fn start(node: &str, env: &Env, log: LogFn) -> Arc<Sidecar> {
        let args = vec!["--input-type=module".to_string(), "--eval".to_string(), SCRIPT.to_string()];
        let l2 = log.clone();
        let sink = Arc::new(move |ev: AcpEvent| match ev {
            AcpEvent::Notification { method, params } if method == "log" => l2(params.get("text").to_js_string()),
            AcpEvent::Stderr(s) => l2(format!("sidecar: {}", s)),
            AcpEvent::Exit { code, signal, error } => l2(format!("the Node sidecar exited (code {:?}, signal {:?}{})", code, signal, error.map(|e| format!(", {}", e)).unwrap_or_default())),
            _ => {}
        });
        let proc = AcpProcess::start(AcpSpawn { command: node, args: &args, cwd: None, env, log }, sink);
        Arc::new(Sidecar { proc })
    }

    pub fn is_alive(&self) -> bool { self.proc.is_alive() }
    pub fn stop(&self) { self.proc.stop(); }

    fn ask(&self, method: &str, params: Value, timeout_ms: u64, cancel: Option<&Cancel>) -> Result<Value, String> {
        self.proc.call_cancellable(method, params, timeout_ms, cancel).map_err(|e: RpcError| {
            if e.code == -32099 { "the Node sidecar is not running".to_string() } else { e.message }
        })
    }

    /// The extensions config.json turns on, loaded from dir/<name>/index.mjs (or the entry's "path", relative to dir).
    pub fn load(self: &Arc<Self>, config: &Value, dir: &str, version: &str) -> Vec<Arc<dyn Extension>> {
        if !config.is_object() || config.as_object().unwrap().is_empty() { return vec![]; }
        let r = match self.ask("ext/load", obj! { "config" => config.clone(), "dir" => dir, "version" => version }, 120_000, None) { Ok(r) => r, Err(_) => return vec![] };
        r.get("extensions").items().iter().map(|e| Arc::new(NodeExt {
            name: e.get("name").to_js_string(), title: e.get("title").to_js_string(), sc: self.clone(),
        }) as Arc<dyn Extension>).collect()
    }

    /// Outbound HTTPS through the sidecar's fetch.
    pub fn fetch_fn(self: &Arc<Self>) -> FetchFn {
        let me = self.clone();
        Arc::new(move |req: HttpRequest| {
            let wait = req.timeout_ms.max(1) + 5000;
            me.ask("http/fetch", req.to_json(), wait, None).map(|v| HttpResponse::from_json(&v))
        })
    }

    /// Antigravity's conversation summaries through Node's built-in SQLite (for Windows without the sqlite3 command).
    pub fn summaries_fn(self: &Arc<Self>) -> crate::agylock::ReadDbFn {
        let me = self.clone();
        Arc::new(move |db: &str| {
            let r = me.ask("agy/summaries", obj! { "db" => db, "sql" => crate::agylock::SQL }, 10_000, None)?;
            Ok(r.get("rows").items().iter().filter_map(|x| { let f = |i: usize| x.idx(i).str_or_empty().to_string(); crate::agylock::row(&f(0), &f(1), &f(2), &f(3)) }).collect())
        })
    }

    /// Deletes a /btw fork's conversation_summaries.db row through Node's built-in SQLite.
    pub fn forget_fn(self: &Arc<Self>) -> crate::agylock::ForgetRowFn {
        let me = self.clone();
        Arc::new(move |db: &str, id: &str| me.ask("agy/forget", obj! { "db" => db, "id" => id }, 10_000, None).map(|_| ()))
    }

    pub fn close_extensions(&self) { let _ = self.ask("ext/close", Value::object(), 10_000, None); }
}

/// An extension of the user's, running in the sidecar.
struct NodeExt { name: String, title: String, sc: Arc<Sidecar> }

impl NodeExt {
    fn ask(&self, method: &str, mut p: Value, timeout_ms: u64, cancel: Option<&Cancel>) -> Result<Value, String> {
        p.set("name", self.name.as_str());
        self.sc.ask(method, p, timeout_ms, cancel)
    }
}

impl Extension for NodeExt {
    fn name(&self) -> &str { &self.name }
    fn title(&self) -> &str { &self.title }
    fn attach(&self, cx: &AttachCtx) -> Result<Value, String> {
        let p = obj! { "agentId" => cx.agent_id, "agentLabel" => cx.agent_label, "cwd" => cx.cwd, "thread" => cx.thread };
        Ok(self.ask("ext/attach", p, ASK_TIMEOUT_MS, None)?.get("binding").clone())
    }
    fn instructions(&self, binding: &Value) -> Result<Option<String>, String> {
        let r = self.ask("ext/instructions", obj! { "binding" => binding.clone() }, ASK_TIMEOUT_MS, None)?;
        Ok(r.get("text").as_str().map(String::from))
    }
    fn tools(&self, binding: &Value) -> Result<Vec<Value>, String> {
        Ok(self.ask("ext/tools", obj! { "binding" => binding.clone() }, ASK_TIMEOUT_MS, None)?.get("tools").items().to_vec())
    }
    fn call(&self, tool: &str, args: &Value, cx: &CallCtx, cancel: &Cancel) -> Result<Value, String> {
        let p = obj! { "tool" => tool, "args" => args.clone(), "binding" => cx.binding.clone(), "agentId" => cx.agent_id,
            "sessionId" => cx.session_id.map(Value::from).unwrap_or(Value::Null), "cwd" => cx.cwd };
        Ok(self.ask("ext/call", p, 0, Some(cancel))?.get("result").clone())
    }
}
