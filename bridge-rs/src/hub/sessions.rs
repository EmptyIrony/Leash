//! session/new, load and list, and a phone attaching to a conversation.

use super::snapshot::{
    compact_events, compact_events_indexed, fit_snapshot, is_truncation_marker, slice_history_page,
    CompactedEv, Ev, FitOpts, HISTORY_PAGE_BUDGET, HISTORY_PAGE_MAX, HISTORY_PAGE_MIN, SNAPSHOT_BUDGET,
};
use super::state::*;
use super::util::{clean_title, is_truncated_title, spread};
use super::{busy, subagents_running, Core, Hub};
use crate::acp::{AcpProcess, RpcError, RpcResult};
use crate::client::ClientRef;
use crate::json::Value;
use crate::protocol::{self, AgentFeature, CallFailure, CallProblem, AttachParams, AttachResult, HistoryParams, HistoryResult, PromptStatus, SessionCreatedPush, SessionInfoPush};
use super::calls::params_of;
use crate::rt::{self, Deferred};
use std::collections::HashSet;

pub(super) fn mode_option(config_options: &Value) -> Value {
    config_options.items().iter().find(|o| o.get("category").as_str() == Some("mode") || o.get("id").as_str() == Some("mode")).cloned().unwrap_or(Value::Null)
}

pub(crate) fn model_option(config_options: &Value) -> Value {
    config_options.items().iter().find(|o| o.get("category").as_str() == Some("model") || o.get("id").as_str() == Some("model")).cloned().unwrap_or(Value::Null)
}

pub(crate) fn is_orchestrator_choice(c: &Value) -> bool {
    c.get("value").str_or_empty().to_lowercase().contains("orchestrator")
        || c.get("name").str_or_empty().to_lowercase().contains("orchestrator")
}

pub(crate) fn is_orchestrator_model(value: &str, opt: &Value) -> bool {
    if value.to_lowercase().contains("orchestrator") { return true; }
    flat_options(opt).iter().find(|o| o.get("value").as_str() == Some(value)).is_some_and(is_orchestrator_choice)
}

fn orchestrator_family_token(current: &str) -> Option<String> {
    let lower = current.to_lowercase();
    let idx = lower.find("orchestrator")?;
    let rest = &lower[idx + "orchestrator".len()..];
    let rest = rest.strip_prefix('-').or_else(|| rest.strip_prefix('_')).or_else(|| rest.strip_prefix(' '))?;
    let tok: String = rest.chars().take_while(|c| c.is_ascii_alphanumeric()).collect();
    (!tok.is_empty()).then_some(tok)
}

fn pick_standalone_model(opt: &Value, current: &str, last_standalone: Option<&str>, prefer_family: bool) -> Option<String> {
    let standalone: Vec<Value> = flat_options(opt).into_iter()
        .filter(|o| o.get("value").as_str().is_some_and(|v| !v.is_empty()) && !is_orchestrator_choice(o))
        .collect();
    if standalone.is_empty() { return None; }
    let family_match = || {
        let tok = orchestrator_family_token(current)?;
        standalone.iter().find(|o| {
            o.get("value").str_or_empty().to_lowercase().contains(&tok)
                || o.get("name").str_or_empty().to_lowercase().contains(&tok)
        }).and_then(|o| o.get("value").as_str()).map(String::from)
    };
    let last_match = || {
        let last = last_standalone?;
        standalone.iter().any(|o| o.get("value").as_str() == Some(last)).then(|| last.to_string())
    };
    let chosen = if prefer_family { family_match().or_else(last_match) } else { last_match().or_else(family_match) };
    chosen.or_else(|| standalone[0].get("value").as_str().map(String::from))
}

/// An option's choices, groups flattened.
pub(crate) fn flat_options(opt: &Value) -> Vec<Value> {
    opt.get("options").items().iter().flat_map(|o| if o.get("options").is_array() { o.get("options").items().to_vec() } else { vec![o.clone()] }).collect()
}

pub(super) fn with_current_mode(modes: &Value, id: impl Into<Value>) -> Value {
    if modes.is_null() { return Value::Null; }
    let mut m = spread(&Value::object(), modes);
    m.set("currentModeId", id);
    m
}

impl Hub {
    pub fn new_session(&self, client: Option<&ClientRef>, params: Value) -> RpcResult {
        let (agent, phone_use_ok) = { let st = self.lock(); (self.require_agent(&st)?, Core::phone_use(&st)) };
        // phoneUse: the conversation gets the "phone" MCP server (phone.rs); teamThread: it is created for a thread of the
        // Team board (extensions may attach to it, the bridge's own "team" tools do); projectCoordinator: it is the
        // coordinator's of that project (it gets the "project" tools). The flags are ours, not the agent's.
        let phone_use = params.get("phoneUse").truthy();
        let team_thread = params.get("teamThread").truthy();
        let project = params.get("projectCoordinator").as_str().map(String::from);
        let workspace: Option<crate::protocol::SessionWorkspaceRef> = if params.get("workspace").is_object() {
            let mut ws: crate::protocol::SessionWorkspaceRef = protocol::from_value(params.get("workspace"))
                .map_err(|e| RpcError::new(-32602, format!("invalid workspace: {}", e)))?;
            if ws.peer_id.trim().is_empty() || ws.root.trim().is_empty() {
                return Err(RpcError::new(-32602, "workspace requires non-empty peerId and root"));
            }
            if ws.peer_name.is_none() {
                ws.peer_name = self.workspace_peers.as_ref().and_then(|p| p.peer(&ws.peer_id)).map(|p| p.name);
            }
            Some(ws)
        } else {
            None
        };
        let mut rest = params.clone();
        rest.remove("phoneUse");
        rest.remove("teamThread");
        rest.remove("projectCoordinator");
        rest.remove("workspace");
        // For a desktop peer workspace, the project root lives on the desktop PC (e.g. D:\Projects\App), not on the
        // agent host (e.g. Linux Docker). Start the agent in its own home directory so ACP session/new always succeeds,
        // while the workspace binding carries the true desktop root.
        let agent_cwd = if workspace.is_some() {
            self.home.clone()
        } else if rest.get("cwd").truthy() {
            rest.get("cwd").to_js_string()
        } else {
            self.home.clone()
        };
        let display_cwd = workspace.as_ref().map(|w| w.root.clone()).unwrap_or_else(|| agent_cwd.clone());
        if phone_use && !phone_use_ok { return Err(RpcError::of(-32601, CallProblem::unsupported(&self.id, AgentFeature::PhoneUse), format!("{} cannot use an MCP server that Leash serves (it has no MCP over ACP)", self.label))); }
        let phone = if phone_use { Some(self.phone.declare()) } else { None };
        let client_id = client.map(|c| c.wire_id());
        let ext = self.extensions_for(&agent_cwd, None, team_thread, project.as_deref(), client_id.as_deref(), workspace.as_ref())?;
        let drop_all = |phone: &Option<Value>, ext: &Value| {
            if let Some(p) = phone { self.phone.drop_server(p.get("serverId").str_or_empty()); }
            if let Some(e) = &self.extensions { if !ext.is_null() { e.drop_ids(ext.get("ids")); } }
        };
        if workspace.is_some() && !ext.get("names").items().iter().any(|n| n.as_str() == Some(crate::workspace::WORKSPACE_SERVER)) {
            drop_all(&phone, &ext);
            return Err(RpcError::of(
                -32601,
                CallProblem::unsupported(&self.id, AgentFeature::Workspace),
                format!("{} cannot use a remote workspace (no MCP transport)", self.label),
            ));
        }
        let mut mcp: Vec<Value> = rest.get("mcpServers").items().to_vec();
        if let Some(p) = &phone { mcp.push(p.clone()); }
        mcp.extend(ext.get("mcpServers").items().iter().cloned());
        rest.set("mcpServers", mcp);
        rest.set("cwd", agent_cwd.as_str());
        let call = { let st = self.lock(); self.with_session_meta_for(self.with_prompts(&st, rest, ext.get("prompts")), &ext, workspace.as_ref()) };
        let r = match agent.call("session/new", call, 0) { Ok(r) => r, Err(e) => { drop_all(&phone, &ext); return Err(e); } };
        let sid = r.get("sessionId").to_js_string();
        if let Some(p) = &phone { self.phone.bind(p.get("serverId").str_or_empty(), &sid); }
        if let Some(e) = &self.extensions { if !ext.is_null() { e.bind(ext.get("ids"), &sid); } }
        if let (Some(peers), Some(ws)) = (&self.workspace_peers, &workspace) {
            peers.bind_session(&sid, ws.clone());
        }
        {
            let mut st = self.lock();
            let s = self.session_mut(&mut st, &sid, Some(&agent_cwd));
            s.config_options = r.get("configOptions").clone();
            s.modes = r.get("modes").clone();
            // Fresh session created by this bridge starts at $0.0 cumulative wire cost.
            s.last_session_cost_usd = Some(0.0);
        }
        self.apply_default_mode(&agent, &sid);
        self.apply_orchestrator_policy(&agent, &sid, false, false);
        let view = {
            let mut st = self.lock();
            if !Self::same_agent(&st, &agent) { return Err(RpcError::of(-32099, CallFailure::AgentRestarted, "agent restarted during session/new")); }
            let s = st.sessions.get_mut(&sid).unwrap();
            s.loaded = true;
            s.last_active = rt::now_ms();
            s.unlisted = Some(Unlisted { at: rt::iso_now(), title: Value::Null, prompted: false });
            if let Some(c) = client { s.subscribe(c); }
            let v = s.view();
            st.outbox.push(super::HubEvent::Created(v.clone()));
            v
        };
        // any lock snapshot taken before now is a valid baseline for "changed elsewhere since we had it"
        if self.locks_fn.is_some() {
            let h = self.clone();
            let sid = sid.clone();
            rt::spawn("baseline", move || {
                if let Some(lk) = h.foreign_locks(60000) {
                    let mut st = h.lock();
                    if let Some(s) = st.sessions.get_mut(&sid) { if s.ext_baseline.is_none() { s.ext_baseline = lk.get("now").as_f64(); } }
                }
            });
        }
        self.broadcast(protocol::push("session_created", &SessionCreatedPush {
            agent_id: self.id.clone(),
            session_id: sid.clone(),
            cwd: Some(display_cwd),
            workspace: workspace.clone(),
        }));
        let _ = view;
        let st = self.lock();
        let s = st.sessions.get(&sid).unwrap();
        let mut out = spread(&Value::object(), &r);
        if !s.config_options.is_null() { out.set("configOptions", s.config_options.clone()); }
        if !s.modes.is_null() { out.set("modes", s.modes.clone()); }
        out.set("epoch", s.epoch.as_str());
        out.set("lastSeq", s.seq);
        out.set("phoneUse", phone.is_some());
        out.set("extensions", if ext.is_null() { Value::Array(vec![]) } else { ext.get("names").clone() });
        if let Some(ws) = workspace { out.set("workspace", protocol::to_value(&ws)); }
        Ok(out)
    }

    /// Switch a freshly created or loaded session to the default mode (for agy: "auto", matching the CLI, since `agy acp`
    /// starts every new/loaded session in "default"). Keeps a mode the user chose earlier in this bridge's lifetime, and
    /// leaves non-default modes the agent reports alone.
    pub(crate) fn apply_default_mode(&self, agent: &AcpProcess, sid: &str) {
        let Some(default_mode) = &self.default_mode else { return };
        let (opt, modes, target, current) = {
            let st = self.lock();
            let Some(s) = st.sessions.get(sid) else { return };
            let opt = mode_option(&s.config_options);
            let current = if !opt.get("currentValue").is_null() { opt.get("currentValue").clone() } else { s.modes.get("currentModeId").clone() };
            let target = s.chosen_mode.clone().or_else(|| if current.is_null() || current.as_str() == Some("default") { Some(default_mode.clone()) } else { None });
            (opt, s.modes.clone(), target, current)
        };
        let Some(target) = target else { return };
        if current.as_str() == Some(target.as_str()) { return; }
        let in_config = !opt.is_null() && flat_options(&opt).iter().any(|o| o.get("value").as_str() == Some(target.as_str()));
        let in_modes = modes.get("availableModes").items().iter().any(|m| m.get("id").as_str() == Some(target.as_str()));
        if !in_config && !in_modes { return; }
        let r = if in_config {
            agent.call("session/set_config_option", obj! { "sessionId" => sid, "configId" => opt.get("id").clone(), "value" => target.as_str() }, 0)
        } else {
            agent.call("session/set_mode", obj! { "sessionId" => sid, "modeId" => target.as_str() }, 0)
        };
        match r {
            Err(e) => self.log(format!("default mode \"{}\" failed for {}: {}", target, sid, e.message)),
            Ok(res) => {
                let mut st = self.lock();
                if !Self::same_agent(&st, agent) { return; }
                let Some(s) = st.sessions.get_mut(sid) else { return };
                if in_config {
                    if !res.get("configOptions").items().is_empty() { s.config_options = res.get("configOptions").clone(); }
                    else if !s.config_options.is_null() {
                        let id = opt.get("id");
                        s.config_options = Value::Array(s.config_options.items().iter().map(|o| if o.get("id") == id { let mut o = spread(&Value::object(), o); o.set("currentValue", target.as_str()); o } else { o.clone() }).collect());
                    }
                }
                s.modes = with_current_mode(&s.modes, target.as_str());
            }
        }
    }

    /// When Orchestrator is turned off globally for agy, switch a session off any orchestrator model slug onto a
    /// standalone model (which also restores adjustable thought_level / effort in agy acp).
    pub(crate) fn apply_orchestrator_policy(&self, agent: &AcpProcess, sid: &str, prefer_family: bool, record: bool) {
        let (opt, target) = {
            let st = self.lock();
            if st.orchestrator != Some(false) { return; }
            let Some(s) = st.sessions.get(sid) else { return };
            let opt = model_option(&s.config_options);
            let current = opt.get("currentValue").as_str().unwrap_or("");
            if opt.is_null() || current.is_empty() || !is_orchestrator_model(current, &opt) { return; }
            let Some(target) = pick_standalone_model(&opt, current, st.last_standalone_model.as_deref(), prefer_family) else { return };
            if target == current { return; }
            (opt, target)
        };
        match agent.call("session/set_config_option", obj! { "sessionId" => sid, "configId" => opt.get("id").clone(), "value" => target.as_str() }, 0) {
            Err(e) => self.log(format!("standalone model \"{}\" failed for {}: {}", target, sid, e.message)),
            Ok(res) => {
                let mut st = self.lock();
                if !Self::same_agent(&st, agent) { return; }
                let Some(s) = st.sessions.get_mut(sid) else { return };
                if !res.get("configOptions").items().is_empty() { s.config_options = res.get("configOptions").clone(); }
                else if !s.config_options.is_null() {
                    let id = opt.get("id");
                    s.config_options = Value::Array(s.config_options.items().iter().map(|o| if o.get("id") == id { let mut o = spread(&Value::object(), o); o.set("currentValue", target.as_str()); o } else { o.clone() }).collect());
                }
                if record && !s.config_options.is_null() {
                    let opts = s.config_options.clone();
                    self.record(&mut st, sid, obj! { "sessionUpdate" => "config_option_update", "configOptions" => opts, "_meta" => crate::protocol::LeashMeta::synthetic().meta() });
                }
            }
        }
    }

    pub fn list_sessions(&self, params: Value) -> RpcResult {
        let agent = { let st = self.lock(); self.require_agent(&st)? };
        let h = self.clone();
        let locks = rt::background("locks", move || h.foreign_locks(10000));
        let r = agent.call("session/list", params.clone(), 0);
        let lk = locks.wait();
        let r = r?;
        let hidden = self.lock().hidden_sessions.clone();
        let mut list: Vec<Value> = r.get("sessions").items().iter().filter(|it| !hidden.contains(it.get("sessionId").str_or_empty())).cloned().collect();
        let unscoped = params.get("cwd").is_null() && params.get("cursor").is_null();
        if self.list_per_cwd && unscoped { list = self.with_scoped_lists(&agent, list); }
        let mut st = self.lock();
        // a "busy" mark made by our own turn (the status DB is shared with the desktop app) is not someone else's lock
        let ours = |h: &Value| Self::own_busy_echo(&st, h)
            || (h.get("basis").as_str() == Some("busy") && lk.as_ref().is_some_and(|l| l.get("ownWrites").truthy()) && st.sessions.get(h.get("sessionId").str_or_empty()).is_some_and(|s| s.running));
        let held_by: Vec<(String, Value)> = lk.as_ref().map(|l| l.get("held").items().iter().filter(|h| !ours(h)).map(|h| (h.get("sessionId").to_js_string(), h.clone())).collect()).unwrap_or_default();
        // Clean titles from the agent's list, sync them onto live sessions, and broadcast session_info once on a real
        // change. A title from session_info_update beats any list title that was already there, the first list title
        // seen after it, or a truncated first message; a list title that genuinely changes afterwards (e.g. /rename)
        // wins and is pushed once.
        let mut info_pushes: Vec<SessionInfoPush> = Vec::new();
        for it in &mut list {
            let sid = it.get("sessionId").str_or_empty().to_string();
            if sid.is_empty() { continue; }
            let raw_title = it.get("title").as_str().map(str::to_string);
            let cleaned = raw_title.as_deref().and_then(clean_title);
            let truncated = matches!((raw_title.as_deref(), cleaned.as_deref()), (Some(r), Some(c)) if is_truncated_title(r, c));
            if let Some(ref t) = cleaned {
                if raw_title.as_deref() != Some(t.as_str()) {
                    it.set("title", t.as_str());
                }
                st.known_titles.insert(sid.clone(), t.clone());
            } else if !it.get("title").is_null() {
                it.set("title", Value::Null);
            }
            let Some(s) = st.sessions.get_mut(&sid) else { continue };
            let Some(t) = cleaned else {
                if s.title_source == TitleSource::Info && s.title.as_str().is_some_and(|cur| !cur.is_empty()) {
                    it.set("title", s.title.clone());
                }
                continue;
            };
            let prev_list = s.last_list_title.replace(t.clone());
            if s.title_source == TitleSource::Info && s.title.as_str().is_some_and(|cur| !cur.is_empty()) {
                let list_changed = prev_list.as_deref().is_some_and(|p| p != t.as_str());
                if !list_changed || truncated {
                    it.set("title", s.title.clone());
                    continue;
                }
            }
            if s.title.as_str() != Some(t.as_str()) {
                s.title = Value::from(t.as_str());
                s.title_source = TitleSource::List;
                if s.updated_at.is_null() && it.get("updatedAt").truthy() {
                    s.updated_at = it.get("updatedAt").clone();
                }
                info_pushes.push(SessionInfoPush {
                    agent_id: self.id.clone(),
                    session_id: sid,
                    title: Some(t),
                    updated_at: s.updated_at.as_str().map(String::from),
                });
            } else if s.title_source == TitleSource::None {
                s.title_source = TitleSource::List;
            }
        }
        if params.get("cursor").is_null() { list = Self::with_unlisted(&mut st, list, params.get("cwd")); }
        for it in &list {
            if let Some(at) = it.get("updatedAt").as_str().and_then(crate::usage::budget::parse_iso_ms) { st.listed_at.insert(it.get("sessionId").to_js_string(), at); }
            if it.get("sessionId").truthy() && it.get("cwd").truthy() { st.known_cwds.insert(it.get("sessionId").to_js_string(), it.get("cwd").to_js_string()); }
        }
        if self.max_listed > 0 && list.len() > self.max_listed {
            list.sort_by(|a, b| str_of(b.get("updatedAt")).cmp(&str_of(a.get("updatedAt"))));
            list.truncate(self.max_listed);
        }
        let sessions: Vec<Value> = list.iter().map(|it| {
            let sid = it.get("sessionId").str_or_empty();
            let s = st.sessions.get(sid);
            let h = held_by.iter().rev().find(|(k, _)| k == sid).map(|(_, h)| h);
            let subagents = if s.is_some() { subagents_running(&st, sid) } else { 0 };
            let running = s.is_some_and(|s| s.running);
            let busy = running || subagents > 0;
            let mut out = spread(&Value::object(), it);
            out.set("_leash", obj! {
                "agent" => self.id.as_str(), "running" => running, "subagents" => subagents, "loaded" => s.is_some_and(|s| s.loaded),
                "lockedBy" => h.map(|h| if h.get("entrypoint").truthy() { h.get("entrypoint").clone() } else { Value::from("other") }),
                "pending" => st.pending.values().filter(|p| p.session_id == sid).count(),
                // how this bridge's last turn in it ended (the phone's Live Activity fills in a turn it missed)
                "stopReason" => if busy { Value::Null } else {
                    s.and_then(|s| s.last_stop_reason.clone())
                        .or_else(|| st.interrupted_on_restart.contains(sid).then(|| "agent_exited".into()))
                        .into()
                },
                "turnEndedAt" => if busy { Value::Null } else { s.and_then(|s| s.turn_ended_at).into() },
            });
            out
        }).collect();
        let mut out = spread(&Value::object(), &r);
        out.set("sessions", sessions);
        drop(st);
        for msg in info_pushes {
            self.broadcast(protocol::push("session_info", &msg));
        }
        Ok(out)
    }

    /// Claude Code lists a conversation only once it has a first message, so a list asked for right after session/new
    /// lacks it (and a phone that replaces its list with that one loses the row). Until the agent lists it, we do.
    fn with_unlisted(st: &mut State, list: Vec<Value>, cwd: &Value) -> Vec<Value> {
        let seen: HashSet<String> = list.iter().map(|it| it.get("sessionId").to_js_string()).collect();
        let mut extra = Vec::new();
        for sid in st.sessions.keys() {
            let s = st.sessions.get_mut(&sid).unwrap();
            let Some(u) = s.unlisted.clone() else { continue };
            if seen.contains(&sid) { s.unlisted = None; continue; }   // the agent has it now: its word from here on
            // closed without a message: there is nothing to open again
            if !s.loaded && !u.prompted { continue; }
            if !cwd.is_null() && s.cwd.as_deref() != cwd.as_str() { continue; }
            let title = if !s.title.is_null() { s.title.clone() } else { u.title.clone() };
            extra.push(obj! { "sessionId" => sid.as_str(), "cwd" => s.cwd.clone(), "title" => title, "updatedAt" => u.at.as_str() });
        }
        if extra.is_empty() { list } else { let mut l = list; l.extend(extra); l }
    }

    /// Claude Code's SDK looks for a session's cwd only in the first 64 KB of its transcript, so a session whose first
    /// prompt carries a photo has none there and an unscoped list leaves it out; a list scoped to a directory falls back
    /// to that directory. Ask each directory we know of once and add what the full list missed.
    fn with_scoped_lists(&self, agent: &AcpProcess, list: Vec<Value>) -> Vec<Value> {
        let mut seen: HashSet<String> = list.iter().map(|s| s.get("sessionId").to_js_string()).collect();
        let mut cwds: Vec<String> = Vec::new();
        let mut add = |c: Option<String>| { if let Some(c) = c.filter(|c| !c.is_empty()) { if !cwds.contains(&c) { cwds.push(c); } } };
        for s in &list { add(s.get("cwd").as_str().map(String::from)); }
        {
            let st = self.lock();
            for c in st.known_cwds.values() { add(Some(c.clone())); }
            for s in st.sessions.values() { add(s.cwd.clone()); }
        }
        let pages: Vec<Deferred<Value>> = cwds.into_iter().map(|cwd| {
            let a = agent.clone();
            rt::background("list", move || a.call("session/list", obj! { "cwd" => cwd }, 0).unwrap_or(Value::Null))
        }).collect();
        let mut extra = Vec::new();
        for p in pages {
            for it in p.wait().get("sessions").items() {
                let sid = it.get("sessionId");
                if sid.truthy() && seen.insert(sid.to_js_string()) { extra.push(it.clone()); }
            }
        }
        if extra.is_empty() { return list; }
        self.log(format!("session/list: {} session(s) found only in a per-directory list", extra.len()));
        let mut l = list;
        l.extend(extra);
        l
    }

    pub fn ensure_loaded(&self, sid: &str, cwd: Option<&str>) -> RpcResult<()> {
        let (agent, use_cwd, d, caps) = {
            let mut st = self.lock();
            let s = self.session_mut(&mut st, sid, cwd);
            if s.loaded { return Ok(()); }
            if let Some(d) = s.loading.clone() { drop(st); return d.wait(); }
            let agent = self.require_agent(&st)?;
            let caps = Core::caps(&st).clone();
            let known = st.known_cwds.get(sid).cloned();
            let s = st.sessions.get_mut(sid).unwrap();
            let use_cwd = [cwd.map(String::from), s.cwd.clone(), known].into_iter().flatten().find(|c| !c.is_empty()).unwrap_or_else(|| self.home.clone());
            s.cwd = Some(use_cwd.clone());
            s.reset_for_reload();
            let d: Deferred<RpcResult<()>> = Deferred::new();
            s.loading = Some(d.clone());
            // the load's replay announces them again
            st.children.retain(|_, c| c.root != sid);
            let prefix = format!("{}:", sid);
            st.synth_tool_children.retain(|k, _| !k.starts_with(&prefix));
            st.synth_manage_tools.retain(|k, _| !k.starts_with(&prefix));
            (agent, use_cwd, d, caps)
        };
        let r = self.load(&agent, sid, &use_cwd, &caps);
        {
            let mut st = self.lock();
            let known_title = st.known_titles.get(sid).cloned();
            if let Some(s) = st.sessions.get_mut(sid) {
                if s.loading.as_ref().is_some_and(|x| x.same(&d)) {
                    if r.is_ok() {
                        if s.last_list_title.is_none() {
                            s.last_list_title = known_title.clone();
                        }
                        if s.title_source == TitleSource::None && s.title.is_null() {
                            if let Some(t) = known_title {
                                s.title = Value::from(t);
                                s.title_source = TitleSource::List;
                            }
                        }
                    }
                    self.replayed(s);
                    if r.is_ok() { s.compare_prior(); }
                    s.loading = None;
                }
            }
        }
        d.resolve(r.clone());
        r
    }

    /// The working directory to hand to the agent harness for `sid`: for a peer-bound desktop workspace session,
    /// always this hub's own `home` (never the desktop path), so load/fork/btw never pass a Windows or remote path
    /// as a local directory on the bridge host (BR S2).
    pub(crate) fn agent_cwd(&self, sid: &str, fallback: Option<&str>) -> String {
        if self.workspace_peers.as_ref().is_some_and(|wp| wp.session_workspace(sid).is_some()) {
            return self.home.clone();
        }
        fallback.filter(|s| !s.is_empty()).map(String::from).unwrap_or_else(|| self.home.clone())
    }

    /// session/load (or resume). A conversation created with Phone Use keeps its "phone" server across reloads (its tools
    /// would be gone without) and one created with extensions keeps theirs, with the same bindings.
    fn load(&self, agent: &AcpProcess, sid: &str, cwd: &str, caps: &Value) -> RpcResult<()> {
        let agent_cwd = self.agent_cwd(sid, Some(cwd));
        let ext = self.extensions_for(&agent_cwd, Some(sid), false, None, None, None)?;
        let phone_use = { let st = self.lock(); Core::phone_use(&st) };
        let mut mcp: Vec<Value> = if phone_use { self.phone.declarations(sid) } else { vec![] };
        mcp.extend(ext.get("mcpServers").items().iter().cloned());
        let method = if caps.get("loadSession").truthy() { "session/load" } else if caps.at(&["sessionCapabilities", "resume"]).truthy() { "session/resume" } else { "" };
        if method.is_empty() { return Err(RpcError::of(-32003, CallProblem::new(CallFailure::CannotResume).agent(&self.id), "agent cannot load or resume sessions")); }
        let ws = self.workspace_peers.as_ref().and_then(|p| p.session_workspace(sid));
        let params = self.with_session_meta_for(obj! { "sessionId" => sid, "cwd" => agent_cwd.as_str(), "mcpServers" => mcp }, &ext, ws.as_ref());
        let drop_ext = || if let Some(e) = &self.extensions { if !ext.is_null() { e.drop_ids(ext.get("ids")); } };
        let with = { let st = self.lock(); self.with_prompts(&st, params.clone(), ext.get("prompts")) };
        let r = match agent.call(method, with, 0) {
            Ok(r) => r,
            Err(e) => {
                // an agent may refuse a skill text other than the one the conversation started with (Codex: "Changing
                // systemPrompt requires ..."): the conversation opens without the change rather than not at all
                if ext.get("prompts").items().is_empty() || !e.message.to_lowercase().contains("systemprompt") { drop_ext(); return Err(e); }
                self.log(format!("load {} without the extensions' skill text: {}", sid, e.message));
                match agent.call(method, params, 0) { Ok(r) => r, Err(e2) => { drop_ext(); return Err(e2); } }
            }
        };
        if let Some(e) = &self.extensions { if !ext.is_null() { e.retire(&self.id, sid, ext.get("ids")); } }
        {
            let mut st = self.lock();
            if !Self::same_agent(&st, agent) { return Err(RpcError::of(-32099, CallFailure::AgentRestarted, "agent restarted during load")); }
            let s = st.sessions.get_mut(sid).unwrap();
            if !r.get("configOptions").items().is_empty() { s.config_options = r.get("configOptions").clone(); }
            if r.get("modes").truthy() { s.modes = r.get("modes").clone(); }
            if s.last_session_cost_usd.is_none() {
                s.last_session_cost_usd = self.usage.as_ref().and_then(|u| u.session_cost_baseline(&self.id, sid));
            }
        }
        self.apply_default_mode(agent, sid);
        self.project_up(sid);
        let mut st = self.lock();
        if !Self::same_agent(&st, agent) { return Err(RpcError::of(-32099, CallFailure::AgentRestarted, "agent restarted during load")); }
        self.restore_cache(&mut st, sid);
        self.restore_compaction(&mut st, sid);
        let s = st.sessions.get_mut(sid).unwrap();
        s.loaded = true;
        s.last_active = rt::now_ms();
        s.released_elsewhere = false;
        Ok(())
    }

    pub fn attach(&self, client: Option<&ClientRef>, params: &Value) -> RpcResult {
        let p: AttachParams = params_of(params)?;
        if p.session_id.is_empty() { return Err(RpcError::new(-32602, "sessionId required")); }
        let sid = p.session_id.clone();
        let cwd = p.cwd.clone().filter(|s| !s.is_empty());
        let since = p.since_seq.unwrap_or(0) as f64;
        let dbg_in = rt::now_ms();
        // loading a copy (or sending) waits for a fresh check; one still open is shown on a recent one, then checked again
        let warm = self.lock().sessions.get(&sid).is_some_and(|s| s.loaded);
        let lk = self.check_lock(&sid, false, if warm { self.lock_reuse_ms } else { self.locks_max_age_ms })?;
        let dbg_lock = rt::now_ms();
        let was_loaded = self.lock().sessions.get(&sid).is_some_and(|s| s.loaded);
        self.ensure_loaded(&sid, cwd.as_deref())?;
        let dbg_load = rt::now_ms();
        let mut st = self.lock();
        let pending: Vec<Value> = st.pending.values().filter(|p| p.session_id == sid).map(|p| self.pending_item(p)).collect();
        let subagents = subagents_running(&st, &sid);
        let outbox = p.outbox.as_ref().map(|ids| ids.iter().map(|id| PromptStatus { id: id.clone(), state: self.asked_state(&mut st, id) }).collect());
        let sweep = warm && was_loaded && st.locks_cache.as_ref().is_some_and(|c| rt::now_ms().saturating_sub(c.at) >= self.locks_max_age_ms);
        let was_interrupted = st.interrupted_on_restart.remove(&sid);
        let s = st.sessions.get_mut(&sid).unwrap();
        if was_interrupted && !s.running && s.last_stop_reason.is_none() {
            s.last_stop_reason = Some("agent_exited".into());
        }
        // with ownWrites the load itself may bump "touched": take the baseline after it (local clock, small slack)
        if !was_loaded {
            s.ext_baseline = lk.as_ref().map(|l| if l.get("ownWrites").truthy() { (rt::now_ms() + 3000) as f64 } else { l.get("now").as_f64().unwrap_or(0.0) });
            if lk.as_ref().is_some_and(|l| !l.get("ownWrites").truthy() && l.get("now").is_null()) { s.ext_baseline = None; }
        }
        let paged = p.paged == Some(true);
        let page_budget = parse_page_budget(p.page_bytes);
        let first_seq = s.events.front().map(|e| e.seq).unwrap_or(s.seq + 1);
        // only the phone's forms leave the bridge
        let for_phone = |it: &mut dyn Iterator<Item = &LogEntry>| -> Vec<Ev> { it.map(|e| Ev { seq: e.seq, update: (*e.phone).clone() }).collect() };
        let epoch = p.epoch.as_deref().unwrap_or("");
        let mut events = None;
        if !epoch.is_empty() && epoch == s.epoch && since >= first_seq as f64 - 1.0 && since <= s.seq as f64 {
            let missed = fit_snapshot(for_phone(&mut s.events.iter().filter(|e| e.seq as f64 > since)), SNAPSHOT_BUDGET, FitOpts { shed: false, ..Default::default() });
            // a catch-up never leaves a hole: if some of it would not fit, the phone starts over from a snapshot
            if !is_truncation_marker(missed.first()) { events = Some(missed); }
        }
        let reset = events.is_none();
        let mut has_more: Option<bool> = None;
        let mut oldest_cursor: Option<u64> = None;
        let mut events = match events {
            Some(e) => e,
            None if paged => {
                let compacted = full_compacted(s);
                let page = slice_history_page(&compacted, None, page_budget, s.archive_trimmed);
                has_more = Some(page.has_more);
                oldest_cursor = page.oldest_cursor;
                page.events
            }
            None => fit_snapshot(compact_events(for_phone(&mut s.events.iter())), SNAPSHOT_BUDGET, FitOpts { trimmed: s.trimmed, ..Default::default() }),
        };
        if let Some(c) = client { s.subscribe(c); }
        s.last_active = rt::now_ms();
        if reset {
            super::subagents::carry_forward_subagents(&st, &sid, &mut events);
        }
        let s = st.sessions.get(&sid).unwrap();
        let result = AttachResult {
            session_id: sid.clone(), cwd: s.cwd.clone(), epoch: s.epoch.clone(), last_seq: s.seq, reset,
            running: s.running, subagents: subagents as u64, last_stop_reason: s.last_stop_reason.clone(),
            turn_started_at: (busy(&st, s) && s.turn_start > 0).then_some(s.turn_start),
            bytes_per_token: super::session_bytes_per_token(&st, s),
            title: s.title.as_str().map(String::from), auto_approve: s.auto_approve,
            phone_use: self.phone.has(&sid),
            extensions: self.extensions.as_ref().map(|e| e.names(&self.id, &sid)).unwrap_or_default(),
            queue: s.queue_summary(), has_more, oldest_cursor, cache: super::promptcache::current(s).cloned(), outbox,
        };
        // the ACP content goes in beside the typed fields as it is (protocol/conversation.rs)
        let mut out = protocol::to_value(&result);
        out.set("events", Value::Array(events.iter().map(Ev::to_value).collect()));
        out.set("configOptions", s.config_options.clone());
        out.set("modes", s.modes.clone());
        out.set("availableCommands", s.commands.clone());
        out.set("promptSuggestions", s.prompt_suggestions.clone());
        out.set("pending", pending);
        out.set("_dbg", obj! { "hubIn" => dbg_in, "lock" => dbg_lock - dbg_in, "load" => dbg_load - dbg_lock, "events" => events.len(), "hubOut" => rt::now_ms() });
        drop(st);
        // what turns up is handled as the sweep does: released and, if busy elsewhere, session_locked to the phones
        if sweep { let h = self.clone(); rt::spawn("sweep", move || { let _ = h.sweep_locks(); }); }
        Ok(out)
    }

    /// Fetch one older page of compacted conversation history strictly before `before` (the previous `oldestCursor`).
    pub fn history(&self, params: &Value) -> RpcResult {
        let p: HistoryParams = params_of(params)?;
        let sid = p.session_id.as_str();
        if sid.is_empty() { return Err(RpcError::new(-32602, "sessionId required")); }
        if p.before == 0 { return Err(RpcError::new(-32602, "before must be a positive integer")); }
        let before = p.before;
        let budget = parse_page_budget(p.max_bytes);
        let req_epoch = p.epoch.as_deref().unwrap_or("");
        let st = self.lock();
        let Some(s) = st.sessions.get(sid) else {
            return Err(RpcError::of(-32004, CallFailure::UnknownSession, "unknown session"));
        };
        if !s.loaded {
            return Err(RpcError::of(-32024, CallFailure::Reattach, "session not loaded; re-attach first"));
        }
        if !req_epoch.is_empty() && req_epoch != s.epoch {
            return Err(RpcError::of(-32024, CallFailure::Reattach, "session epoch changed; re-attach first"));
        }
        let compacted = full_compacted(s);
        let page = slice_history_page(&compacted, Some(before), budget, s.archive_trimmed);
        let mut out = protocol::to_value(&HistoryResult { session_id: sid.to_string(), epoch: s.epoch.clone(), has_more: page.has_more, oldest_cursor: page.oldest_cursor });
        out.set("events", Value::Array(page.events.iter().map(Ev::to_value).collect()));
        Ok(out)
    }
}

fn parse_page_budget(n: Option<u64>) -> usize {
    match n {
        Some(n) if n > 0 => (n.min(usize::MAX as u64) as usize).clamp(HISTORY_PAGE_MIN, HISTORY_PAGE_MAX),
        _ => HISTORY_PAGE_BUDGET,
    }
}

fn full_compacted(s: &Session) -> Vec<CompactedEv> {
    let mut combined = Vec::with_capacity(s.archive.len() + s.events.len());
    combined.extend(s.archive.iter().cloned());
    for e in &s.events {
        combined.push(CompactedEv { first_seq: e.seq, ev: Ev { seq: e.seq, update: (*e.phone).clone() } });
    }
    compact_events_indexed(combined)
}

/// String(v ?? '')
fn str_of(v: &Value) -> String { if v.is_null() { String::new() } else { v.to_js_string() } }
