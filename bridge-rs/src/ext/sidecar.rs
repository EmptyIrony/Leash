//! The sidecar (sidecar/sidecar.mjs, built into the binary, run on the bridge's Bun: runtime.rs): it runs the user's
//! extensions and makes the bridge's outbound HTTPS requests. JSON-RPC over its stdio, through the same pipe code as an
//! agent (acp.rs).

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
    /// Starts `bun` with the sidecar script; its log lines and its stderr go to `log`.
    pub fn start(bun: &str, env: &Env, log: LogFn) -> Arc<Sidecar> {
        let args: Vec<String> = crate::runtime::RUN_FLAGS.iter().map(|s| s.to_string()).chain(["--eval".to_string(), SCRIPT.to_string()]).collect();
        let l2 = log.clone();
        let sink = Arc::new(move |ev: AcpEvent| match ev {
            AcpEvent::Notification { method, params } if method == "log" => l2(params.get("text").to_js_string()),
            AcpEvent::Stderr(s) => l2(format!("sidecar: {}", s)),
            AcpEvent::Exit { code, signal, error } => l2(format!("the sidecar exited (code {:?}, signal {:?}{})", code, signal, error.map(|e| format!(", {}", e)).unwrap_or_default())),
            _ => {}
        });
        let proc = AcpProcess::start(AcpSpawn { command: bun, args: &args, cwd: None, env, log }, sink);
        Arc::new(Sidecar { proc })
    }

    pub fn is_alive(&self) -> bool { self.proc.is_alive() }
    pub fn stop(&self) { self.proc.stop(); }

    fn ask(&self, method: &str, params: Value, timeout_ms: u64, cancel: Option<&Cancel>) -> Result<Value, String> {
        self.proc.call_cancellable(method, params, timeout_ms, cancel).map_err(|e: RpcError| {
            if e.code == -32099 { "the sidecar is not running".to_string() } else { e.message }
        })
    }

    /// The extensions config.json turns on, loaded from dir/<name>/index.mjs (or the entry's "path", relative to dir).
    pub fn load(self: &Arc<Self>, config: &Value, dir: &str, version: &str) -> Vec<Arc<dyn Extension>> {
        if !config.is_object() || config.as_object().unwrap().is_empty() { return vec![]; }
        let r = match self.ask("ext/load", obj! { "config" => config.clone(), "dir" => dir, "version" => version }, 120_000, None) { Ok(r) => r, Err(_) => return vec![] };
        r.get("extensions").items().iter().map(|e| Arc::new(JsExt {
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

    pub fn close_extensions(&self) { let _ = self.ask("ext/close", Value::object(), 10_000, None); }
}

/// An extension of the user's, running in the sidecar.
struct JsExt { name: String, title: String, sc: Arc<Sidecar> }

impl JsExt {
    fn ask(&self, method: &str, mut p: Value, timeout_ms: u64, cancel: Option<&Cancel>) -> Result<Value, String> {
        p.set("name", self.name.as_str());
        self.sc.ask(method, p, timeout_ms, cancel)
    }
}

impl Extension for JsExt {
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
