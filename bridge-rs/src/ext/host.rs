//! One per bridge: the extensions, which conversation has which, and the answers to their MCP requests.

use super::{clean_tool, listener::Listener, patience, text_result, to_result, AttachCtx, CallCtx, Extension, InstructionsCtx, PermissionFn, MAX_REMEMBERED, MCP_VERSION, META_SERVER_INFO, STDIO_VERSIONS};
use crate::acp::{RpcError, RpcResult};
use crate::hub::{ExtensionsApi, LogFn};
use crate::json::{self, Value};
use crate::rt::{self, Cancel};
use std::collections::HashMap;
use std::sync::{Arc, Mutex, Weak};

pub struct HostOptions {
    pub extensions: Vec<Arc<dyn Extension>>,
    /// where extensions.json (which conversation has which, with its binding) is kept
    pub state_dir: Option<String>,
    pub version: String,
    pub log: LogFn,
    /// the stdio MCP server an agent without MCP over ACP runs: [command, args…] (the bridge's own `mcp-relay`)
    pub relay_command: Vec<String>,
}

#[derive(Clone)]
pub(super) struct Srv {
    hub_id: String,
    agent_id: String,
    ext: Arc<dyn Extension>,
    binding: Value,
    session_id: Option<String>,
    cwd: String,
    in_mcp: bool,
    key: Option<String>,
    /// The MCP server `name` sent on the wire for this session (may carry a per-session suffix on `agy`).
    wire_name: String,
    /// Monotonic insertion order so `wire_names` / `wire_name` always prefer the newest server on reload.
    seq: u64,
    instructions: Option<String>,
}

#[derive(Default)]
struct St {
    servers: HashMap<String, Srv>,
    next_seq: u64,
    /// relay key -> serverId
    by_key: HashMap<String, String>,
    /// hubId -> {sessionId -> {name -> binding}}, oldest first (persisted)
    hubs: Value,
}

pub struct ExtensionHost {
    exts: Vec<Arc<dyn Extension>>,
    version: String,
    log: LogFn,
    state_file: Option<String>,
    relay: Vec<String>,
    st: Mutex<St>,
    /// relay key + ' ' + request id (JSON) -> its Stop
    calls: Mutex<HashMap<String, Cancel>>,
    listener: Mutex<Option<Listener>>,
    /// the hub's native approval gate for mutating bridge-run extension tools (unset: mutating tools fail closed)
    permission: Mutex<Option<PermissionFn>>,
    me: Weak<ExtensionHost>,
}

struct Open<'a> { hub_id: &'a str, agent_id: &'a str, cwd: &'a str, transport: &'a str, in_mcp: bool, unique_names: bool, session_id: Option<&'a str>, forked_from: Option<&'a str>, cached: bool }

impl ExtensionHost {
    pub fn new(o: HostOptions) -> Arc<Self> {
        let state_file = o.state_dir.as_ref().map(|d| format!("{}/extensions.json", d));
        let mut hubs = Value::object();
        if let Some(f) = &state_file {
            if let Some(j) = std::fs::read_to_string(f).ok().and_then(|t| json::parse(&t).ok()) { if j.get("hubs").is_object() { hubs = j.get("hubs").clone(); } }
        }
        Arc::new_cyclic(|me| ExtensionHost {
            exts: o.extensions, version: o.version, log: o.log, state_file, relay: o.relay_command,
            st: Mutex::new(St { hubs, ..Default::default() }), calls: Mutex::new(HashMap::new()), listener: Mutex::new(None),
            permission: Mutex::new(None), me: me.clone(),
        })
    }

    /// Wire the hub's native approval gate (permission card, session mode and Turbo rules) for extensions that run
    /// mutating tools on the bridge's behalf (the remote workspace extension).
    pub fn set_permission(&self, f: PermissionFn) { *self.permission.lock().unwrap() = Some(f); }

    fn log(&self, s: String) { (self.log)(s) }
    fn ext(&self, name: &str) -> Option<&Arc<dyn Extension>> { self.exts.iter().find(|e| e.name() == name) }
    pub fn extension_names(&self) -> Vec<String> { self.exts.iter().map(|e| e.name().to_string()).collect() }

    fn save(&self, st: &mut St) {
        let Some(file) = &self.state_file else { return };
        for (_, sessions) in st.hubs.obj_mut().iter_mut() {
            let Some(m) = sessions.as_object_mut() else { continue };
            let extra = m.len().saturating_sub(MAX_REMEMBERED);
            let old: Vec<String> = m.keys().take(extra).cloned().collect();
            for k in old { m.remove(&k); }
        }
        let text = obj! { "hubs" => st.hubs.clone() }.to_json_pretty() + "\n";
        if let Err(e) = crate::config::write_private(file, &text) { self.log(format!("extensions: could not save {}: {}", file, e)); }
    }

    fn open(&self, o: Open, picked: Vec<(Arc<dyn Extension>, Value)>) -> RpcResult {
        let (mut servers, mut prompts, mut ids, mut names) = (vec![], vec![], vec![], vec![]);
        let cx = InstructionsCtx { hub_id: o.hub_id, session_id: o.session_id, forked_from: o.forked_from, cached: o.cached };
        for (ext, binding) in picked {
            let server_id = format!("leash-ext-{}-{}", ext.name(), crate::crypto::uuid());
            let instructions = match ext.instructions_for(&binding, &cx) {
                Ok(t) => t.filter(|t| !t.is_empty()),
                Err(e) => { self.log(format!("extension {}: instructions failed: {}", ext.name(), e)); None }
            };
            let wire_name = if o.transport == "stdio" && o.unique_names && super::RESERVED.contains(&ext.name()) {
                let st = self.st.lock().unwrap();
                let mut candidate = format!("{}_{}", ext.name(), crate::crypto::random_hex(4));
                while st.servers.values().any(|s| s.wire_name == candidate) {
                    candidate = format!("{}_{}", ext.name(), crate::crypto::random_hex(4));
                }
                candidate
            } else {
                ext.name().to_string()
            };
            let mut srv = Srv { hub_id: o.hub_id.into(), agent_id: o.agent_id.into(), ext: ext.clone(), binding, session_id: o.session_id.map(String::from),
                cwd: o.cwd.into(), in_mcp: o.in_mcp, key: None, wire_name: wire_name.clone(), seq: 0, instructions: instructions.clone() };
            if o.transport == "stdio" {
                let url = self.listen().map_err(|e| RpcError::internal(format!("the extensions' relay could not listen: {}", e)))?;
                let key = crate::crypto::random_b64url(32);
                let env = arr![obj! { "name" => "LEASH_MCP_URL", "value" => url }, obj! { "name" => "LEASH_MCP_KEY", "value" => key.as_str() }];
                let (cmd, args) = self.relay.split_first().map(|(c, a)| (c.clone(), a.to_vec())).unwrap_or_default();
                servers.push(obj! { "name" => wire_name.as_str(), "command" => cmd, "args" => args, "env" => env });
                self.st.lock().unwrap().by_key.insert(key.clone(), server_id.clone());
                srv.key = Some(key);
            } else {
                servers.push(obj! { "type" => "acp", "name" => wire_name.as_str(), "serverId" => server_id.as_str() });
            }
            {
                let mut st = self.st.lock().unwrap();
                st.next_seq += 1;
                srv.seq = st.next_seq;
                st.servers.insert(server_id.clone(), srv);
            }
            if let Some(t) = instructions { if !o.in_mcp { prompts.push(Value::from(t)); } }
            ids.push(Value::from(server_id));
            names.push(Value::from(ext.name()));
        }
        Ok(obj! { "mcpServers" => servers, "prompts" => prompts, "ids" => ids, "names" => names })
    }

    fn listen(&self) -> std::io::Result<String> {
        let mut l = self.listener.lock().unwrap();
        if l.is_none() { *l = Some(Listener::start(self.me.clone(), self.log.clone())?); }
        Ok(l.as_ref().unwrap().url.clone())
    }

    pub(super) fn by_key(&self, key: &str) -> Option<Srv> {
        let st = self.st.lock().unwrap();
        st.by_key.get(key).and_then(|id| st.servers.get(id)).cloned()
    }

    pub(super) fn track(&self, call: String, c: Option<Cancel>) {
        let mut m = self.calls.lock().unwrap();
        match c { Some(c) => { m.insert(call, c); } None => { m.remove(&call); } }
    }
    pub(super) fn cancel_call(&self, call: &str) { if let Some(c) = self.calls.lock().unwrap().get(call) { c.cancel(); } }

    /// The answer to a stdio client's initialize (the session-ful revisions).
    pub(super) fn initialize(&self, e: &Srv, asked: &Value) -> Value {
        let v = asked.as_str().filter(|v| STDIO_VERSIONS.contains(v)).unwrap_or(STDIO_VERSIONS[0]);
        let mut r = obj! { "protocolVersion" => v, "capabilities" => obj! { "tools" => Value::object() }, "serverInfo" => self.info(e) };
        self.add_instructions(e, &mut r);
        obj! { "result" => r }
    }

    fn info(&self, e: &Srv) -> Value { obj! { "name" => format!("leash-{}", e.ext.name()), "title" => e.ext.title(), "version" => self.version.as_str() } }
    fn add_instructions(&self, e: &Srv, r: &mut Value) {
        if e.in_mcp { if let Some(t) = &e.instructions { r.set("instructions", t.as_str()); } }
    }

    /// An MCP request to one of the servers: {result} or {error}.
    pub(super) fn mcp(&self, e: &Srv, method: &str, params: &Value, cancel: &Cancel) -> Value {
        match method {
            "server/discover" => {
                let mut r = obj! { "resultType" => "complete", "supportedVersions" => arr![MCP_VERSION], "capabilities" => obj! { "tools" => Value::object() }, "ttlMs" => 0, "cacheScope" => "private" };
                self.add_instructions(e, &mut r);
                let mut meta = Value::object();
                meta.set(META_SERVER_INFO, self.info(e));
                r.set("_meta", meta);
                obj! { "result" => r }
            }
            "tools/list" => obj! { "result" => obj! { "resultType" => "complete", "tools" => self.tools(e) } },
            "tools/call" => self.call(e, params, cancel),
            "ping" => obj! { "result" => Value::object() },
            m => obj! { "error" => obj! { "code" => -32601, "message" => format!("Method not found: {}", m) } },
        }
    }

    fn tools(&self, e: &Srv) -> Vec<Value> {
        let list = e.ext.tools(&e.binding).unwrap_or_else(|err| { self.log(format!("extension {}: tools failed: {}", e.ext.name(), err)); vec![] });
        list.iter().filter_map(clean_tool).collect()
    }

    fn call(&self, e: &Srv, params: &Value, cancel: &Cancel) -> Value {
        let name = params.get("name").to_js_string();
        let args = if params.get("arguments").is_object() { params.get("arguments").clone() } else { Value::object() };
        if !params.get("name").is_string() || !self.tools(e).iter().any(|t| t.get("name").as_str() == Some(name.as_str())) {
            return obj! { "error" => obj! { "code" => -32602, "message" => format!("Unknown tool: {}", name) } };
        }
        let started = rt::now_ms();
        let _deadline = patience::deadline_ms(&e.agent_id, e.key.is_some()).map(|ms| patience::Deadline::after(ms, cancel));
        let cx = CallCtx { binding: &e.binding, agent_id: &e.agent_id, session_id: e.session_id.as_deref(), cwd: &e.cwd,
            hub_id: &e.hub_id, permission: self.permission.lock().unwrap().clone() };
        let (ext, ms) = (e.ext.name(), || rt::now_ms() - started);
        match e.ext.call(&name, &args, &cx, cancel) {
            Ok(r) => {
                let result = to_result(&r);
                let how = if result.get("isError").as_bool() == Some(true) { "answered an error" } else { "done" };
                self.log(format!("extension {}: {} for {} {} in {} ms", ext, name, e.agent_id, how, ms()));
                obj! { "result" => result }
            }
            Err(err) => {
                self.log(format!("extension {}: {} for {} failed: {}", ext, name, e.agent_id, err));
                obj! { "result" => text_result(&format!("{} failed: {}", name, err), true) }
            }
        }
    }

    pub fn close(&self) {
        for c in self.calls.lock().unwrap().values() { c.cancel(); }
        if let Some(l) = self.listener.lock().unwrap().take() { l.close(); }
        for e in &self.exts { e.close(); }
    }

    fn args<'a>(a: &'a Value) -> (&'a str, &'a str, &'a str, &'a str, bool) {
        let hub = a.get("hubId").str_or_empty();
        let agent = a.get("agentId").as_str().unwrap_or(hub);
        (hub, agent, a.get("cwd").str_or_empty(), a.get("transport").str_or_empty(), a.get("instructionsInMcp").truthy())
    }
}

impl ExtensionsApi for ExtensionHost {
    fn size(&self) -> usize { self.exts.len() }

    fn declare(&self, a: Value) -> RpcResult<Value> {
        let (hub_id, agent_id, cwd, transport, in_mcp) = Self::args(&a);
        let label = a.get("agentLabel").as_str().unwrap_or(agent_id);
        let client_id = a.get("clientId").as_str().filter(|s| !s.is_empty());
        let forked_from = a.get("forkedFrom").as_str().filter(|s| !s.is_empty());
        let workspace: Option<crate::protocol::SessionWorkspaceRef> = if a.get("workspace").is_object() {
            crate::protocol::from_value(a.get("workspace")).ok()
        } else {
            None
        };
        let mut picked = vec![];
        for ext in &self.exts {
            let cx = AttachCtx {
                agent_id, agent_label: label, cwd, thread: a.get("thread").truthy(),
                project: a.get("project").as_str(), client_id, forked_from,
                workspace: workspace.as_ref(),
            };
            let binding = ext.attach(&cx).unwrap_or_else(|e| { self.log(format!("extension {}: attach failed: {}", ext.name(), e)); Value::Null });
            if binding.is_null() || binding.as_bool() == Some(false) { continue; }
            if transport.is_empty() {
                self.log(format!("extension {}: {} takes no MCP server from the bridge (no MCP over ACP, and it runs on another computer)", ext.name(), agent_id));
                continue;
            }
            picked.push((ext.clone(), if binding.as_bool() == Some(true) { Value::object() } else { binding }));
        }
        self.open(Open { hub_id, agent_id, cwd, transport, in_mcp, unique_names: a.get("uniqueNames").truthy(), session_id: None, forked_from, cached: a.get("cached").truthy() }, picked)
    }

    fn declarations(&self, a: Value) -> RpcResult<Value> {
        let (hub_id, agent_id, cwd, transport, in_mcp) = Self::args(&a);
        let sid = a.get("sessionId").str_or_empty();
        let kept = self.st.lock().unwrap().hubs.get(hub_id).get(sid).clone();
        let empty = || obj! { "mcpServers" => arr![], "prompts" => arr![], "ids" => arr![], "names" => arr![] };
        if transport.is_empty() { return Ok(empty()); }
        let Some(kept_map) = kept.as_object() else { return Ok(empty()); };
        // a binding saved by an earlier session is only re-served when the extension still allows it for this agent
        let picked = kept_map.iter().filter_map(|(n, b)| self.ext(n).filter(|e| e.allows(hub_id, agent_id, b)).map(|e| (e.clone(), b.clone()))).collect();
        self.open(Open { hub_id, agent_id, cwd, transport, in_mcp, unique_names: a.get("uniqueNames").truthy(), session_id: Some(sid), forked_from: None, cached: a.get("cached").truthy() }, picked)
    }

    fn bind(&self, ids: &Value, session_id: &str) {
        if ids.items().is_empty() { return; }
        let mut st = self.st.lock().unwrap();
        let mut kept = Value::object();
        let mut hub = None;
        let mut opened = vec![];
        for id in ids.items() {
            if let Some(e) = st.servers.get_mut(id.str_or_empty()) {
                e.session_id = Some(session_id.into());
                opened.push(e.clone());
                kept.set(e.ext.name(), e.binding.clone());
                hub.get_or_insert(e.hub_id.clone());
            }
        }
        let hub = hub.unwrap_or_else(|| "undefined".into());
        if !st.hubs.get(&hub).is_object() { st.hubs.set(hub.as_str(), Value::object()); }
        let sessions = st.hubs.get_mut(&hub).unwrap();
        sessions.remove(session_id);
        sessions.set(session_id, kept);
        self.save(&mut st);
        drop(st);
        for e in opened { e.ext.bound(&e.binding, &e.hub_id, session_id, e.instructions.as_deref()); }
    }

    fn drop_ids(&self, ids: &Value) {
        let mut st = self.st.lock().unwrap();
        for id in ids.items() {
            if let Some(e) = st.servers.remove(id.str_or_empty()) { if let Some(k) = e.key { st.by_key.remove(&k); } }
        }
    }

    fn retire(&self, hub_id: &str, session_id: &str, keep: &Value) {
        let old: Vec<Value> = {
            let st = self.st.lock().unwrap();
            st.servers.iter().filter(|(id, e)| e.hub_id == hub_id && e.session_id.as_deref() == Some(session_id) && !keep.items().iter().any(|k| k.as_str() == Some(id.as_str())))
                .map(|(id, _)| Value::from(id.as_str())).collect()
        };
        self.drop_ids(&Value::Array(old));
    }

    fn grant(&self, hub_id: &str, session_id: &str, name: &str, binding: Value) {
        if self.ext(name).is_none() { return; }
        let mut st = self.st.lock().unwrap();
        if !st.hubs.get(hub_id).is_object() { st.hubs.set(hub_id, Value::object()); }
        let sessions = st.hubs.get_mut(hub_id).unwrap();
        let mut kept = if sessions.get(session_id).is_object() { sessions.get(session_id).clone() } else { Value::object() };
        if kept.get(name).truthy() { return; }
        kept.set(name, binding);
        sessions.remove(session_id);
        sessions.set(session_id, kept);
        self.save(&mut st);
    }

    fn abandoned(&self, hub_id: &str, session_id: &str, gone: Option<&dyn Fn(&str) -> bool>, heir: Option<&str>) {
        for e in &self.exts { e.abandoned(hub_id, session_id, gone, heir); }
    }

    fn serves(&self, hub_id: &str, session_id: &str, name: &str) -> bool {
        self.st.lock().unwrap().servers.values().any(|e| e.hub_id == hub_id && e.session_id.as_deref() == Some(session_id) && e.ext.name() == name)
    }

    fn wire_names(&self, hub_id: &str, session_id: &str, name: &str) -> Vec<String> {
        let st = self.st.lock().unwrap();
        let mut found: Vec<(u64, &str)> = st.servers.values()
            .filter(|e| e.hub_id == hub_id && e.session_id.as_deref() == Some(session_id) && e.ext.name() == name)
            .map(|e| (e.seq, e.wire_name.as_str()))
            .collect();
        found.sort_by_key(|b| std::cmp::Reverse(b.0));
        let mut out = Vec::with_capacity(found.len());
        for (_, w) in found {
            if !out.iter().any(|x: &String| x == w) { out.push(w.to_string()); }
        }
        out
    }

    fn wire_name(&self, hub_id: &str, session_id: &str, name: &str) -> Option<String> {
        self.wire_names(hub_id, session_id, name).into_iter().next()
    }

    fn serves_wire(&self, hub_id: &str, session_id: &str, name: &str, wire_name: &str) -> bool {
        self.wire_names(hub_id, session_id, name).iter().any(|w| w == wire_name)
    }

    fn names(&self, hub_id: &str, session_id: &str) -> Vec<String> {
        let st = self.st.lock().unwrap();
        st.hubs.get(hub_id).get(session_id).as_object().map(|m| m.keys().filter(|n| self.ext(n).is_some()).cloned().collect()).unwrap_or_default()
    }

    fn binding(&self, hub_id: &str, session_id: &str, name: &str) -> Option<Value> {
        let v = self.st.lock().unwrap().hubs.get(hub_id).get(session_id).get(name).clone();
        (!v.is_null()).then_some(v)
    }

    fn owns(&self, server_id: &str) -> bool { self.st.lock().unwrap().servers.contains_key(server_id) }

    fn handle(&self, hub_id: &str, params: Value, cancel: Cancel) -> RpcResult {
        let server_id = params.get("serverId").to_js_string();
        let e = self.st.lock().unwrap().servers.get(&server_id).filter(|e| e.hub_id == hub_id).cloned();
        let Some(e) = e else { return Err(RpcError::new(-33001, format!("no MCP server {} on this connection", server_id))) };
        let p = if params.get("params").is_object() { params.get("params").clone() } else { Value::object() };
        Ok(self.mcp(&e, params.get("method").str_or_empty(), &p, &cancel))
    }
}
