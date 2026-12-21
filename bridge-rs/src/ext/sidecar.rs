//! The sidecar (sidecar/sidecar.mjs, built into the binary, run on the bridge's Bun: runtime.rs): it runs the user's
//! extensions and makes the bridge's outbound HTTPS requests. JSON-RPC over its stdio, through the same pipe code as an
//! agent (acp.rs). Extensions with a `start(bridge)` hook also act as bridge clients over the same pipe: they receive
//! pushed frames (`bridge/event`) and invoke bridge/ACP RPCs (`bridge/call`, `bridge/reply`).

use super::{AttachCtx, CallCtx, Extension};
use crate::acp::{AcpEvent, AcpProcess, AcpSpawn, RpcError};
use crate::client::{Client, ClientRef};
use crate::hub::LogFn;
use crate::json::Value;
use crate::net::{FetchFn, HttpRequest, HttpResponse};
use crate::platform::Env;
use crate::rt::{self, Cancel};
use crate::server::Front;
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

pub const SCRIPT: &str = include_str!("../../sidecar/sidecar.mjs");
/// How long attach, instructions, tools and start may take (a tool call has no limit: Stop ends it).
const ASK_TIMEOUT_MS: u64 = 60_000;

#[derive(Default)]
struct BridgeState {
    front: Option<Arc<dyn Front>>,
    clients: HashMap<String, ClientRef>,
    starters: Vec<String>,
}

pub struct Sidecar {
    proc: AcpProcess,
    log: LogFn,
    bridge: Arc<Mutex<BridgeState>>,
}

fn detach_all(bridge: &Arc<Mutex<BridgeState>>) {
    let (front, clients): (Option<Arc<dyn Front>>, Vec<ClientRef>) = {
        let mut st = bridge.lock().unwrap();
        (st.front.clone(), st.clients.drain().map(|(_, c)| c).collect())
    };
    if let Some(f) = front {
        for c in clients { f.remove_client(&c); }
    }
}

fn handle_bridge_request(
    proc: &AcpProcess,
    bridge: &Arc<Mutex<BridgeState>>,
    id: Value,
    method: &str,
    params: Value,
) {
    let name = params.get("name").str_or_empty().to_string();
    let (front, client) = {
        let st = bridge.lock().unwrap();
        (st.front.clone(), st.clients.get(&name).cloned())
    };
    let (Some(front), Some(client)) = (front, client) else {
        let _ = proc.respond_error(&id, RpcError::new(-32001, format!("extension {} is not attached to the bridge", name)).to_json());
        return;
    };
    match method {
        "bridge/call" => {
            let rpc_method = params.get("method").to_js_string();
            let rpc_params = if params.get("params").is_null() { Value::object() } else { params.get("params").clone() };
            match front.handle_call(&client, &rpc_method, rpc_params) {
                Ok(res) => { let _ = proc.respond(&id, res); }
                Err(e) => { let _ = proc.respond_error(&id, e.to_json()); }
            }
        }
        "bridge/reply" => {
            let key = params.get("key").to_js_string();
            let result = params.get("result").clone();
            let error = params.get("error").clone();
            match front.reply(&client, &key, result, error) {
                Ok(_) => { let _ = proc.respond(&id, obj! { "ok" => true }); }
                Err(e) => { let _ = proc.respond_error(&id, e.to_json()); }
            }
        }
        other => {
            let _ = proc.respond_error(&id, RpcError::new(-32601, format!("Method not found: {}", other)).to_json());
        }
    }
}

impl Sidecar {
    /// Starts `bun` with the sidecar script; its log lines and its stderr go to `log`.
    pub fn start(bun: &str, env: &Env, log: LogFn) -> Arc<Sidecar> {
        let args: Vec<String> = crate::runtime::RUN_FLAGS.iter().map(|s| s.to_string()).chain(["--eval".to_string(), SCRIPT.to_string()]).collect();
        let bridge = Arc::new(Mutex::new(BridgeState::default()));
        let proc_cell: Arc<Mutex<Option<AcpProcess>>> = Arc::new(Mutex::new(None));
        let (l2, b2, p2) = (log.clone(), bridge.clone(), proc_cell.clone());
        let sink = Arc::new(move |ev: AcpEvent| match ev {
            AcpEvent::Notification { method, params } if method == "log" => l2(params.get("text").to_js_string()),
            AcpEvent::Request { id, method, params } => {
                let (b, p) = (b2.clone(), p2.clone());
                rt::spawn("ext-bridge-rpc", move || {
                    let Some(proc) = p.lock().unwrap().clone() else { return };
                    handle_bridge_request(&proc, &b, id, &method, params);
                });
            }
            AcpEvent::Stderr(s) => l2(format!("sidecar: {}", s)),
            AcpEvent::Exit { code, signal, error } => {
                detach_all(&b2);
                l2(format!("the sidecar exited (code {:?}, signal {:?}{})", code, signal, error.map(|e| format!(", {}", e)).unwrap_or_default()));
            }
            _ => {}
        });
        let proc = AcpProcess::start(AcpSpawn { command: bun, args: &args, cwd: None, env, log: log.clone() }, sink);
        *proc_cell.lock().unwrap() = Some(proc.clone());
        Arc::new(Sidecar { proc, log, bridge })
    }

    pub fn is_alive(&self) -> bool { self.proc.is_alive() }
    pub fn stop(&self) {
        detach_all(&self.bridge);
        self.proc.stop();
    }

    fn ask(&self, method: &str, params: Value, timeout_ms: u64, cancel: Option<&Cancel>) -> Result<Value, String> {
        self.proc.call_cancellable(method, params, timeout_ms, cancel).map_err(|e: RpcError| {
            if e.code == -32099 { "the sidecar is not running".to_string() } else { e.message }
        })
    }

    /// The extensions config.json turns on, loaded from dir/<name>/index.mjs (or the entry's "path", relative to dir).
    /// Returns the MCP extensions for `ExtensionHost`; extensions declaring `start(bridge)` are remembered for `attach_bridge()`.
    pub fn load(self: &Arc<Self>, config: &Value, dir: &str, version: &str) -> Vec<Arc<dyn Extension>> {
        if !config.is_object() || config.as_object().unwrap().is_empty() { return vec![]; }
        let r = match self.ask("ext/load", obj! { "config" => config.clone(), "dir" => dir, "version" => version }, 120_000, None) { Ok(r) => r, Err(_) => return vec![] };
        let mut mcp_exts = Vec::new();
        let mut starters = Vec::new();
        for e in r.get("extensions").items() {
            let name = e.get("name").to_js_string();
            let title = e.get("title").to_js_string();
            if e.get("start").as_bool() == Some(true) { starters.push(name.clone()); }
            if e.get("mcp").as_bool() != Some(false) {
                mcp_exts.push(Arc::new(JsExt { name, title, sc: self.clone() }) as Arc<dyn Extension>);
            }
        }
        self.bridge.lock().unwrap().starters = starters;
        mcp_exts
    }

    /// Registers a bridge-side client on `front` for each extension that exports `start(bridge)`.
    /// Call before starting agents so extensions observe initial state transitions, then call `start_extensions()`.
    pub fn attach_bridge(&self, front: Arc<dyn Front>) {
        detach_all(&self.bridge);
        let registered: Vec<ClientRef> = {
            let mut st = self.bridge.lock().unwrap();
            st.front = Some(front.clone());
            let mut clients = Vec::with_capacity(st.starters.len());
            for name in st.starters.clone() {
                let proc = self.proc.clone();
                let ext_name = name.clone();
                let client = Client::tagged(
                    &format!("ext:{}", name),
                    Box::new(move |ev: Value| {
                        let _ = proc.notify("bridge/event", obj! { "name" => ext_name.as_str(), "event" => ev });
                    }),
                );
                st.clients.insert(name, client.clone());
                clients.push(client);
            }
            clients
        };
        for c in registered { front.add_client(&c); }
    }

    /// Runs each `start(bridge)` hook in the sidecar; a failing hook is logged and detached without affecting others.
    pub fn start_extensions(&self) {
        let starters = self.bridge.lock().unwrap().starters.clone();
        for name in starters {
            if let Err(e) = self.ask("ext/start", obj! { "name" => name.as_str() }, ASK_TIMEOUT_MS, None) {
                (self.log)(format!("extension {}: start failed: {}", name, e));
                let (front, client) = {
                    let mut st = self.bridge.lock().unwrap();
                    (st.front.clone(), st.clients.remove(&name))
                };
                if let (Some(f), Some(c)) = (front, client) { f.remove_client(&c); }
            }
        }
    }

    /// Outbound HTTPS through the sidecar's fetch.
    pub fn fetch_fn(self: &Arc<Self>) -> FetchFn {
        let me = self.clone();
        Arc::new(move |req: HttpRequest| {
            let wait = req.timeout_ms.max(1) + 5000;
            me.ask("http/fetch", req.to_json(), wait, None).map(|v| HttpResponse::from_json(&v))
        })
    }

    pub fn close_extensions(&self) {
        let _ = self.ask("ext/close", Value::object(), 10_000, None);
        detach_all(&self.bridge);
    }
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
        let p = obj! {
            "agentId" => cx.agent_id,
            "agentLabel" => cx.agent_label,
            "cwd" => cx.cwd,
            "thread" => cx.thread,
            "clientId" => cx.client_id.map(Value::from).unwrap_or(Value::Null),
        };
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
