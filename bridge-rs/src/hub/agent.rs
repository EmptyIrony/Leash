//! The agent process: start, initialize, exit and restart; what session/new|load params get; the helper.

use super::state::*;
use super::{Core, Hub};
use crate::acp::{self, AcpEvent, AcpProcess, AcpSpawn, EventSink, RpcError, RpcResult};
use crate::crypto;
use crate::json::Value;
use crate::platform::Env;
use crate::protocol::{self, CallFailure, CallProblem, AgentProblem, AgentProblemKind, AgentPush, AgentUpdateFailure, OkResult, ResolveReason};
use crate::rt::{self, Deferred};
use crate::text::{js_tail, js_trim};
use std::io::{Read, Write};
use std::process::Stdio;
use std::sync::{Arc, Mutex};

impl Hub {
    /// Start the agent and initialize it (blocks until the agent answers or fails).
    pub fn start_agent(&self) {
        let (agent, generation) = {
            let mut st = self.lock();
            if st.stopping { return; }
            if let Some(t) = st.restart_timer.take() { rt::clear_timer(t); }
            if let Some(u) = st.unavailable.clone() {
                st.agent_error = Some(AgentProblem { kind: AgentProblemKind::NotInstalled, code: None, signal: None, detail: None, install: Some(u) });
                self.set_agent_state(&mut st, "down");
                self.finish_update_restart(&mut st, false, Some((AgentUpdateFailure::RestartFailed, None)));
                return;
            }
            self.set_agent_state(&mut st, "starting");
            st.start_failed = false;
            st.agent_gen += 1;
            let generation = st.agent_gen;
            let w = self.weak();
            let sink: EventSink = Arc::new(move |e| { if let Some(h) = Hub::from_weak(&w) { h.on_agent_event(generation, e); } });
            let log = { let w = self.weak(); Arc::new(move |s: String| { if let Some(h) = Hub::from_weak(&w) { h.log(s); } }) };
            let agent = AcpProcess::start(AcpSpawn { command: &st.agent_command, args: &st.agent_args, cwd: Some(&self.agent_cwd), env: &st.agent_env, log }, sink);
            st.agent = Some(agent.clone());
            (agent, generation)
        };
        let init = obj! {
            "protocolVersion" => 1,
            "clientCapabilities" => obj! {
                "fs" => obj! { "readTextFile" => false, "writeTextFile" => false },
                "terminal" => false,
                "elicitation" => obj! { "form" => obj! {} },
                // subagents as child sessions (ACP subagents RFD: subagent_update; do not declare _meta.jetbrains.air,
                // which makes claude-agent-acp / codex-acp treat the client as JetBrains AIR and downgrade subagents
                // to AIR's subagent_spawned draft)
                "subagents" => obj! {},
                // session cursors, rewind & prompt suggestions (ACP unstable; claude-agent-acp enables these from here)
                "session" => obj! { "cursors" => obj! {}, "rewind" => obj! {}, "promptSuggestions" => obj! {} },
            },
            "clientInfo" => obj! { "name" => "leash-bridge", "title" => "Leash", "version" => super::BRIDGE_VERSION },
        };
        let r = agent.call("initialize", init, 60000);
        let mut st = self.lock();
        if st.agent_gen != generation || !st.agent.as_ref().is_some_and(|a| a.same(&agent)) { return; }
        match r {
            Ok(info) => {
                st.native_subagents = info.at(&["agentCapabilities", "subagents"]).truthy();
                let ai = if info.get("agentInfo").is_null() { Value::object() } else { info.get("agentInfo").clone() };
                st.agent_info = info;
                st.steering_broken = false;
                st.agent_error = None;
                st.restart_delay = 1000;
                self.set_agent_state(&mut st, "ready");
                self.finish_update_restart(&mut st, true, None);
                self.log(format!("agent ready: {}", ai.to_json()));
            }
            Err(e) => {
                self.start_failed(&mut st, &e.message);
                drop(st);
                agent.stop();
            }
        }
    }

    /// The agent did not get as far as `ready`: it answered an error or nothing, or it exited.
    fn start_failed(&self, st: &mut State, why: &str) {
        st.start_failed = true;
        let err = format!("{}{}", why, tail_text(st, " | "));
        st.agent_error = Some(AgentProblem { kind: AgentProblemKind::StartFailed, code: None, signal: None, detail: Some(err.clone()), install: None });
        self.finish_update_restart(st, false, Some((AgentUpdateFailure::RestartFailed, Some(err.clone()))));
        self.log(format!("agent initialize failed: {}", err));
    }

    pub(crate) fn set_agent_state(&self, st: &mut State, state: &'static str) {
        st.agent_state = state;
        st.outbox.push(super::HubEvent::Agent(state));
        self.broadcast(protocol::push("agent", &AgentPush { agent_id: self.id.clone(), agent: self.summary_of(st) }));
    }

    pub(super) fn on_agent_event(&self, generation: u64, e: AcpEvent) {
        match e {
            AcpEvent::Stderr(t) => {
                let mut st = self.lock();
                for line in t.split('\n') {
                    if js_trim(line).is_empty() { continue; }
                    st.stderr_tail.push_back(line.to_string());
                    if st.stderr_tail.len() > 50 { st.stderr_tail.pop_front(); }
                }
            }
            AcpEvent::Notification { method, params } => { if self.lock().agent_gen == generation { self.on_agent_notification(&method, params); } }
            AcpEvent::Request { id, method, params } => { if self.lock().agent_gen == generation { self.on_agent_request(id, &method, params); } }
            AcpEvent::Exit { code, signal, error } => self.on_agent_exit(generation, code, signal, error),
        }
    }

    fn on_agent_exit(&self, generation: u64, code: Option<i32>, signal: Option<i32>, err: Option<String>) {
        let mut st = self.lock();
        if st.agent_gen != generation || st.agent.is_none() { return; }
        let code_s = code.map(|c| c.to_string()).unwrap_or_else(|| "null".into());
        let sig = signal.map(acp::signal_name);
        self.log(format!("agent exited code={} signal={}{}", code_s, sig.clone().unwrap_or_else(|| "null".into()), err.as_ref().map(|e| format!(" err={}", e)).unwrap_or_default()));
        // `start_agent` still waits for the first answer, and finds the agent gone
        if st.agent_state == "starting" && !st.start_failed {
            self.start_failed(&mut st, &format!("agent process exited{}", err.as_ref().map(|e| format!(": {}", e)).unwrap_or_default()));
        }
        if st.agent_error.is_none() {
            let tail = tail_text(&st, "");
            st.agent_error = Some(AgentProblem { kind: AgentProblemKind::Exited, code, signal: sig, detail: (!tail.is_empty()).then_some(tail), install: None });
        }
        st.agent = None;
        // nobody is left to read what its MCP calls return: end the scripts they started on the phone
        for c in std::mem::take(&mut st.mcp_calls).into_values() { c.cancel(); }
        st.children.clear();
        st.synth_tool_children.clear();
        st.synth_manage_tools.clear();
        st.native_subagents = false;
        for key in st.pending.keys() { self.resolve_pending(&mut st, &key, ResolveReason::AgentExited, None); }
        for sid in st.sessions.keys() {
            let s = st.sessions.get_mut(&sid).unwrap();
            s.loaded = false;
            s.loading = None;
            s.prompt_suggestions = None;
            if s.running {
                s.running = false;
                s.last_stop_reason = Some("agent_exited".into());
                self.broadcast_turn(&mut st, &sid);
            } else if s.end_pending {
                s.end_pending = false;
                s.last_stop_reason = Some("agent_exited".into());
                s.turn_ended_at = Some(rt::now_ms());
                let v = s.view();
                st.outbox.push(super::HubEvent::TurnEnd(v));
                self.broadcast_turn(&mut st, &sid);
            }
        }
        self.set_agent_state(&mut st, "down");
        if st.stopping { return; }
        let delay = st.restart_delay;
        st.restart_delay = (st.restart_delay * 2).min(30000);
        let w = self.weak();
        st.restart_timer = Some(rt::set_timeout(delay, move || { if let Some(h) = Hub::from_weak(&w) { h.start_agent(); } }));
    }

    pub fn restart_agent(&self) -> RpcResult {
        let agent = {
            let mut st = self.lock();
            st.restart_delay = 1000;
            if st.unavailable.is_some() {
                let found = self.recheck.as_ref().and_then(|f| f());
                let Some(found) = found else {
                    self.set_agent_state(&mut st, "down");
                    self.finish_update_restart(&mut st, false, Some((AgentUpdateFailure::RestartFailed, None)));
                    return Ok(protocol::to_value(&OkResult { ok: true }));
                };
                st.agent_command = found.get("command").to_js_string();
                if let Some(a) = found.get("args").as_array() { st.agent_args = a.iter().map(|x| x.to_js_string()).collect(); }
                if let Some(e) = found.get("env").as_object() { st.agent_env = e.iter().map(|(k, v)| (k.clone(), v.to_js_string())).collect::<Env>(); }
                st.unavailable = None;
                st.agent_error = None;
                self.log(format!("agent found: {}", st.agent_command));
            }
            st.agent.clone()
        };
        match agent {
            Some(a) => a.stop(),
            None => { let h = self.clone(); rt::spawn("agent-start", move || h.start_agent()); }
        }
        Ok(protocol::to_value(&OkResult { ok: true }))
    }

    pub fn stop(&self) {
        let (agent, interrupted) = {
            let mut st = self.lock();
            if st.stopping { return; }
            st.stopping = true;
            if let Some(t) = st.restart_timer.take() { rt::clear_timer(t); }
            let mut ids: Vec<String> = st.sessions.values().filter(|s| s.running || s.end_pending).map(|s| s.session_id.clone()).collect();
            for id in &st.interrupted_on_restart {
                if !ids.contains(id) { ids.push(id.clone()); }
            }
            (st.agent.clone(), ids)
        };
        if let Some(path) = self.interrupted_file() {
            if interrupted.is_empty() {
                let _ = std::fs::remove_file(&path);
            } else {
                if let Some(dir) = std::path::Path::new(&path).parent() { let _ = std::fs::create_dir_all(dir); }
                let arr = Value::Array(interrupted.into_iter().map(Value::from).collect());
                let _ = std::fs::write(&path, arr.to_json());
            }
        }
        for t in self.timers.lock().unwrap().drain(..) { rt::clear_timer(t); }
        if let Some(q) = self.quota() { q.stop(); }
        if let Some(a) = agent { a.stop(); }
    }

    pub(crate) fn require_agent(&self, st: &State) -> RpcResult<AcpProcess> {
        match &st.agent {
            Some(a) if st.agent_state == "ready" => Ok(a.clone()),
            _ => {
                let err = st.agent_error.as_ref().map(|e| format!(": {}", super::problem_text(e))).unwrap_or_default();
                let problem = CallProblem { agent_problem: st.agent_error.clone(), ..CallProblem::new(CallFailure::AgentNotReady).agent(&self.id) };
                Err(RpcError::of(-32001, problem, format!("agent not ready ({}){}", st.agent_state, err)))
            }
        }
    }

    /// The agent, still the same one (it may have restarted while we waited).
    pub(crate) fn same_agent(st: &State, a: &AcpProcess) -> bool { st.agent.as_ref().is_some_and(|x| x.same(a)) }

    // ------------------------------------------------------------ what session/new|load|resume carry

    /// How this agent takes an extension's MCP server: stdio here, MCP over ACP on another computer when it has it.
    pub(crate) fn extension_transport(&self, st: &State) -> Value {
        if !self.remote { Value::from("stdio") } else if Core::phone_use(st) { Value::from("acp") } else { Value::Null }
    }

    /// Where extension skill texts go: ACP's systemPrompt (append), agy's own _meta, or nowhere (the MCP instructions).
    pub(crate) fn prompt_route(&self, st: &State) -> Option<&'static str> {
        if Core::caps(st).at(&["sessionCapabilities", "systemPrompt"]).truthy() { return Some("acp"); }
        if self.prompt_via.as_deref() == Some("antigravity") { Some("antigravity") } else { None }
    }

    /// session/new|load|resume params with the skill texts added to the agent's system prompt.
    pub(crate) fn with_prompts(&self, st: &State, params: Value, prompts: &Value) -> Value {
        let ps = prompts.items();
        if ps.is_empty() { return params; }
        let text = ps.iter().map(|p| p.to_js_string()).collect::<Vec<_>>().join("\n\n");
        let mut params = params;
        match self.prompt_route(st) {
            Some("acp") => {
                let sp = params.get("systemPrompt");
                let mut own: Vec<Value> = if sp.get("mode").as_str() == Some("append") { sp.get("content").as_array().cloned().unwrap_or_default() } else { vec![] };
                own.push(obj! { "type" => "text", "text" => text });
                params.set("systemPrompt", obj! { "mode" => "append", "content" => own });
            }
            Some("antigravity") => {
                let meta = if params.get("_meta").is_null() { Value::object() } else { params.get("_meta").clone() };
                let ag = meta.get("antigravity");
                let before = ag.get("systemPrompt").get("append");
                let append = if before.truthy() { format!("{}\n\n{}", before.to_js_string(), text) } else { text };
                let mut sp = if ag.get("systemPrompt").is_null() { Value::object() } else { super::util::spread(&Value::object(), ag.get("systemPrompt")) };
                sp.set("append", append);
                let mut ag2 = super::util::spread(&Value::object(), ag);
                ag2.set("systemPrompt", sp);
                let mut meta2 = super::util::spread(&Value::object(), &meta);
                meta2.set("antigravity", ag2);
                params.set("_meta", meta2);
            }
            _ => {}
        }
        params
    }

    /// Merge this agent's _meta (e.g. Claude Code settings) into session/new|load|resume params.
    pub(crate) fn with_session_meta(&self, params: Value) -> Value {
        self.with_session_meta_for(params, &Value::Null, None)
    }

    /// Like `with_session_meta`, applying `workspace_session_meta` (e.g. Claude `disallowedTools`) ONLY when the
    /// `workspace` extension is actually attached to this session (`ext.names` contains `"workspace"`).
    /// When `local_mcp` is attached, adds exact allow rules ONLY for tools marked `readOnlyHint: true` (never a
    /// wildcard), so mutating local MCP tools always go through Claude's Auto mode classifier and the bridge gate.
    pub(crate) fn with_session_meta_for(
        &self,
        params: Value,
        ext: &Value,
        workspace: Option<&crate::protocol::SessionWorkspaceRef>,
    ) -> Value {
        fn merge(a: &Value, b: &Value) -> Value {
            if !a.is_object() { return b.clone(); }
            let mut out = a.clone();
            if let Some(bm) = b.as_object() {
                for (k, v) in bm.iter() {
                    let n = if v.is_object() { merge(a.get(k), v) } else { v.clone() };
                    out.set(k.clone(), n);
                }
            }
            out
        }
        let has_workspace = ext.get("names").items().iter().any(|n| n.as_str() == Some(crate::workspace::WORKSPACE_SERVER));
        let has_local_mcp = ext.get("names").items().iter().any(|n| n.as_str() == Some(crate::workspace::LOCAL_MCP_SERVER));
        let mut params = params;
        let base = if params.get("_meta").is_null() { Value::object() } else { params.get("_meta").clone() };
        // what config.json says wins over what the prompt cache's clock asks for
        let own = if self.cache_policy == crate::usage::cache::CachePolicy::Reported { merge(&base, &super::promptcache::raw_messages_meta()) } else { base };
        let chosen = if has_workspace {
            self.workspace_session_meta.as_ref().or(self.session_meta.as_ref())
        } else {
            self.session_meta.as_ref()
        };
        let mut meta = match chosen { Some(sm) => merge(&own, sm), None => own };
        if has_local_mcp && meta.at(&["claudeCode", "options", "settings", "permissions", "allow"]).is_array() {
            if let (Some(peers), Some(ws)) = (&self.workspace_peers, workspace) {
                let ro_rules = peers.read_only_local_mcp_allow_rules(ws);
                if !ro_rules.is_empty() {
                    let mut allow = meta.at(&["claudeCode", "options", "settings", "permissions", "allow"]).items().to_vec();
                    let mut added = false;
                    for rule in ro_rules {
                        if !allow.iter().any(|v| v.as_str() == Some(rule.as_str())) {
                            allow.push(Value::from(rule));
                            added = true;
                        }
                    }
                    if added {
                        let patch = obj! { "claudeCode" => obj! { "options" => obj! { "settings" => obj! { "permissions" => obj! { "allow" => allow } } } } };
                        meta = merge(&meta, &patch);
                    }
                }
            }
        }
        if has_workspace {
            let dir = std::env::var("CLAUDE_CONFIG_DIR").ok().filter(|d| !d.is_empty()).unwrap_or_else(|| format!("{}/.claude", self.home));
            meta = crate::workspace::agentcfg::with_claude_subagents(meta, &dir);
        }
        if meta.as_object().is_some_and(|m| !m.is_empty()) { params.set("_meta", meta); }
        params
    }

    /// What the extensions add to a conversation being created (or, with a session id, loaded); null without any.
    pub(crate) fn extensions_for(
        &self,
        cwd: &str,
        session_id: Option<&str>,
        thread: bool,
        project: Option<&str>,
        client_id: Option<&str>,
        workspace: Option<&crate::protocol::SessionWorkspaceRef>,
    ) -> RpcResult {
        let Some(ext) = &self.extensions else { return Ok(Value::Null) };
        let (transport, in_mcp, unique_names) = { let st = self.lock(); (self.extension_transport(&st), self.prompt_route(&st).is_none(), self.is_agy(&st)) };
        let mut args = obj! { "hubId" => self.id.as_str(), "agentLabel" => self.label.as_str(), "cwd" => cwd, "transport" => transport, "instructionsInMcp" => in_mcp, "uniqueNames" => unique_names };
        match session_id {
            Some(sid) => { args.set("sessionId", sid); args.set("cached", self.is_cached(sid)); ext.declarations(args) }
            None => {
                args.set("thread", thread);
                if let Some(p) = project { args.set("project", p); }
                if let Some(cid) = client_id { args.set("clientId", cid); }
                if let Some(ws) = workspace { args.set("workspace", crate::protocol::to_value(ws)); }
                ext.declare(args)
            }
        }
    }

    /// Like `extensions_for` for a forked conversation: passes `forkedFrom` so a project coordinator keeps the parent's system prompt.
    pub(crate) fn extensions_for_fork(&self, cwd: &str, from_sid: &str, project: Option<&str>, client_id: Option<&str>) -> RpcResult {
        let Some(ext) = &self.extensions else { return Ok(Value::Null) };
        let (transport, in_mcp, unique_names) = { let st = self.lock(); (self.extension_transport(&st), self.prompt_route(&st).is_none(), self.is_agy(&st)) };
        let mut args = obj! { "hubId" => self.id.as_str(), "agentLabel" => self.label.as_str(), "cwd" => cwd, "transport" => transport, "instructionsInMcp" => in_mcp, "uniqueNames" => unique_names, "thread" => false, "forkedFrom" => from_sid, "cached" => self.is_cached(from_sid) };
        if let Some(p) = project { args.set("project", p); }
        if let Some(cid) = client_id { args.set("clientId", cid); }
        if let Some(ws) = self.workspace_peers.as_ref().and_then(|p| p.session_workspace(from_sid)) {
            args.set("workspace", crate::protocol::to_value(&ws));
        }
        ext.declare(args)
    }

    // ------------------------------------------------------------ the helper

    /// Run the fs/quota helper (array command, e.g. [ssh, host, node, …/helper.mjs]); `input` goes to its stdin.
    /// `helper` None: this hub's own.
    pub fn run_helper(&self, args: &[String], timeout_ms: u64, helper: Option<&[String]>, input: Option<String>) -> RpcResult {
        let helper: Vec<String> = match helper.map(<[String]>::to_vec).or_else(|| self.helper.clone()) {
            Some(h) if !h.is_empty() => h,
            _ => return Err(RpcError::internal("no helper")),
        };
        let token = crypto::base64url(Value::Array(args.iter().map(|a| Value::from(a.as_str())).collect()).to_json().as_bytes());
        // run locally, the helper's $HOME is this hub's home (its sandbox)
        let mut env = self.lock().agent_env.clone();
        if helper == self.local_helper {
            env.insert("HOME".into(), self.home.clone());
            if cfg!(windows) { env.insert("USERPROFILE".into(), self.home.clone()); }
        }
        let mut a: Vec<String> = helper[1..].to_vec();
        a.push("--b64".into());
        a.push(token);
        let mut cmd = std::process::Command::new(&helper[0]);
        cmd.args(&a).env_clear().envs(env.iter()).stdout(Stdio::piped()).stderr(Stdio::piped())
            .stdin(if input.is_some() { Stdio::piped() } else { Stdio::null() });
        #[cfg(windows)]
        { use std::os::windows::process::CommandExt; cmd.creation_flags(0x0800_0000); }
        let mut child = crate::platform::spawn(cmd, true).map_err(|e| RpcError::internal(format!("helper failed: spawn {} {}", helper[0], acp::io_code(&e))))?;
        let pid = child.id();
        if let (Some(data), Some(mut w)) = (input, child.take_stdin()) {
            // the helper may exit before reading it all (EPIPE): its JSON says why
            rt::spawn("helper-stdin", move || { let _ = w.write_all(data.as_bytes()); });
        }
        let out = read_all(child.take_stdout());
        let err = read_all(child.take_stderr());
        let child = Arc::new(Mutex::new(child));
        let done: Deferred<bool> = Deferred::new();
        { let c = child.clone(); let d = done.clone(); rt::spawn("helper-wait", move || { loop { if let Ok(Some(_)) = c.lock().unwrap().try_wait() { break; } rt::sleep_ms(5); } d.resolve(true); }); }
        if done.wait_timeout(timeout_ms).is_none() {
            crate::platform::force_kill_pid_tree(pid, true);
            let _ = child.lock().unwrap().kill();
            return Err(RpcError::of(-32098, CallFailure::TimedOut, "helper timed out"));
        }
        let out = String::from_utf8_lossy(&out.wait()).into_owned();
        let err = String::from_utf8_lossy(&err.wait()).into_owned();
        let start = out.find('{').unwrap_or(out.len().saturating_sub(out.chars().last().map(char::len_utf8).unwrap_or(0)));
        let j = match crate::json::parse(&out[start..]) {
            Ok(j) => j,
            Err(_) => {
                let e = js_trim(&err);
                return Err(RpcError::internal(format!("helper returned no JSON{}", if err.is_empty() { String::new() } else { format!(": {}", js_tail(e, 200)) })));
            }
        };
        if j.get("error").truthy() {
            let e = j.get("error");
            // helper.mjs names the kind of the failures it knows (protocol/errors.rs) as the bridge does
            let mut err = RpcError::new(e.get("code").as_i64().unwrap_or(-32603), if e.get("message").is_null() { String::new() } else { e.get("message").to_js_string() });
            if e.has_val("problem") {
                err.problem = Some(protocol::from_value(e.get("problem")).map_err(|why| RpcError::internal(format!("helper error: {}", why)))?);
            }
            return Err(err);
        }
        Ok(j)
    }
}

fn read_all(r: Option<impl Read + Send + 'static>) -> Deferred<Vec<u8>> {
    let d = Deferred::new();
    let d2 = d.clone();
    match r {
        Some(mut r) => rt::spawn("helper-read", move || { let mut b = Vec::new(); let _ = r.read_to_end(&mut b); d2.resolve(b); }),
        None => { d.resolve(Vec::new()); }
    }
    d
}

/// The agent's last stderr lines, for error texts.
fn tail_text(st: &State, sep: &str) -> String {
    if st.stderr_tail.is_empty() { return String::new(); }
    let n = st.stderr_tail.len();
    let last: Vec<&str> = st.stderr_tail.iter().skip(n.saturating_sub(3)).map(String::as_str).collect();
    format!("{}{}", sep, last.join(" | "))
}

