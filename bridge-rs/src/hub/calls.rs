//! A phone's call to this hub, dispatched (bridge/* are ours; the rest goes to the agent, minus a few).

use super::approve::{from_user, set_mode_in};
use super::util::{spread, BLOCKED_METHODS};
use super::Hub;
use crate::acp::{RpcError, RpcResult};
use crate::client::ClientRef;
use crate::json::Value;
use crate::protocol::{self, AgentFeature, CallFailure, CallProblem, LeashMeta, AgentFlagsPush, AgentLogResult, AutoApproveParams, CancelParams, AutoApproveResult, DetachParams, NoticedParams, OkResult, OrchestratorParams, OrchestratorResult};
use crate::rt;
use serde::de::DeserializeOwned;

/// A call's params as their protocol type, strictly (-32602 when they do not match).
pub(crate) fn params_of<T: DeserializeOwned>(params: &Value) -> Result<T, RpcError> {
    protocol::from_value(params).map_err(|e| RpcError::new(-32602, e))
}

pub(super) fn synthetic() -> Value { LeashMeta::synthetic().meta() }

pub(super) fn is_mode(o: &Value) -> bool { o.get("category").as_str() == Some("mode") || o.get("id").as_str() == Some("mode") }

impl Hub {
    pub fn handle_call(&self, client: Option<&ClientRef>, method: &str, params: Value) -> RpcResult {
        let params = if params.is_null() { Value::object() } else { params };
        match method {
            "bridge/info" => Ok(protocol::to_value(&self.info())),
            "bridge/attach" => self.attach(client, &params),
            "bridge/history" => self.history(&params),
            "bridge/detach" => {
                let p: DetachParams = params_of(&params)?;
                let mut st = self.lock();
                if let Some(c) = client { c.subs.lock().unwrap().remove(&p.session_id); }
                if let Some(s) = st.sessions.get_mut(&p.session_id) {
                    if let Some(c) = client { s.unsubscribe(c); }
                    s.last_active = rt::now_ms();
                }
                Ok(protocol::to_value(&OkResult { ok: true }))
            }
            "bridge/media" => self.media(&params),
            "bridge/browse" => self.browse(&params),
            "bridge/readFile" => self.read_file(&params),
            "bridge/readFileChunk" => self.read_file_chunk(&params),
            "bridge/upload" => self.upload(&params),
            "bridge/restartAgent" => self.restart_agent(),
            "bridge/updateAgent" => self.update_agent_rpc(),
            "bridge/shell" => self.shell_once(client, &params),
            "bridge/btw" => self.btw(&params),
            "bridge/continue" => self.continue_turn(client, params),
            "bridge/undoPreview" => self.undo_preview(&params),
            "bridge/undo" => self.undo(client, &params),
            "bridge/fork" => self.fork_session(client, &params),
            "bridge/agentLog" => Ok(protocol::to_value(&AgentLogResult { lines: self.stderr_tail() })),
            "bridge/noticed" => {
                // a phone alerted about this itself (its own notification or a Live Activity alert): Bark need not push it too
                let p: NoticedParams = params_of(&params)?;
                let mut st = self.lock();
                if p.turn_end == Some(true) {
                    let s = st.sessions.get_mut(p.session_id.as_deref().unwrap_or(""));
                    let ok = s.is_some();
                    if let Some(s) = s { s.end_noticed_at = Some(rt::now_ms()); }
                    return Ok(protocol::to_value(&OkResult { ok }));
                }
                let pending = st.pending.get_mut(p.key.as_deref().unwrap_or(""));
                let ok = pending.is_some();
                if let Some(pending) = pending { pending.noticed_at = Some(rt::now_ms()); }
                Ok(protocol::to_value(&OkResult { ok }))
            }
            "bridge/quota" => {
                use crate::protocol::{QuotaParams, QuotaResult};
                let p: QuotaParams = params_of(&params)?;
                let r = match self.quota() {
                    None => QuotaResult { quota: None, error: Some("quota disabled".into()) },
                    Some(q) => match q.refresh(if p.force == Some(true) { 0 } else { 120000 }) {
                        Ok(quota) => QuotaResult { quota, error: None },
                        Err(e) => QuotaResult { quota: q.latest(), error: Some(e) },
                    },
                };
                Ok(crate::protocol::to_value(&r))
            }
            "bridge/setAutoApprove" => { let p: AutoApproveParams = params_of(&params)?; self.set_auto_approve(&p.session_id, p.enabled, from_user(client)) }
            "bridge/setOrchestrator" => { let p: OrchestratorParams = params_of(&params)?; self.set_orchestrator(p.enabled) }
            "session/load" => { let mut p = spread(&Value::object(), &params); p.set("sinceSeq", 0); self.attach(client, &p) }
            "session/new" => self.new_session(client, params),
            "session/list" => self.list_sessions(params),
            "session/prompt" => self.prompt_once(client, params),
            "bridge/unsend" => self.unsend(&params),
            "session/cancel" => {
                let p: CancelParams = params_of(&params)?;
                // one that comes late, for a turn that is over, must not stop the next
                let late = p.turn_started_at.is_some_and(|t| self.lock().sessions.get(&p.session_id).is_some_and(|s| s.turn_start != t));
                if late { return Ok(protocol::to_value(&OkResult { ok: true })); }
                self.cancel(&p.session_id)
            }
            "bridge/unqueue" => self.unqueue(&params),
            "bridge/requeue" => self.requeue(client, &params),
            "session/set_config_option" => self.set_config_option(method, params, from_user(client)),
            "session/set_mode" => self.set_mode(method, params, from_user(client)),
            _ => {
                if BLOCKED_METHODS.contains(&method) || method.starts_with("bridge/") { return Err(RpcError::new(-32601, format!("method not allowed: {}", method))); }
                let a = { let st = self.lock(); self.require_agent(&st)? };
                a.call(method, params, 0)
            }
        }
    }

    fn set_auto_approve(&self, sid: &str, enabled: bool, by_user: bool) -> RpcResult {
        let turn = self.mode_turn(sid);
        let _turn = turn.as_ref().map(|t| t.lock().unwrap());
        let mut st = self.lock();
        if !st.sessions.has(sid) { return Err(RpcError::of(-32004, CallFailure::UnknownSession, "unknown session")); }
        if !self.turbo && enabled { return Err(RpcError::of(-32601, CallProblem::unsupported(&self.id, AgentFeature::Turbo), format!("{} has no Turbo; use its own permission modes", self.label))); }
        self.put_turbo(st.sessions.get_mut(sid).unwrap(), enabled);
        self.mode_chosen(&mut st, sid, by_user);
        // approve anything already waiting
        if enabled { self.approve_waiting(&mut st, sid); }
        Ok(protocol::to_value(&AutoApproveResult { auto_approve: enabled }))
    }

    fn set_orchestrator(&self, enabled: bool) -> RpcResult {
        {
            let mut st = self.lock();
            if st.orchestrator.is_none() { return Err(RpcError::of(-32601, CallProblem::unsupported(&self.id, AgentFeature::Orchestrator), format!("{} has no Orchestrator setting", self.label))); }
            st.orchestrator = Some(enabled);
        }
        if let Some(cb) = &self.on_orchestrator_change { cb(enabled); }
        self.broadcast(protocol::push("agent_flags", &AgentFlagsPush { agent_id: self.id.clone(), orchestrator: enabled }));
        if !enabled {
            let (agent, sids) = {
                let st = self.lock();
                if st.agent_state == "ready" {
                    (st.agent.clone(), st.sessions.values().filter(|s| s.loaded && !s.running).map(|s| s.session_id.clone()).collect::<Vec<_>>())
                } else {
                    (None, Vec::new())
                }
            };
            if let Some(agent) = agent {
                for sid in sids { self.apply_orchestrator_policy(&agent, &sid, true, true); }
            }
        }
        Ok(protocol::to_value(&OrchestratorResult { orchestrator: enabled }))
    }

    fn set_config_option(&self, method: &str, params: Value, by_user: bool) -> RpcResult {
        let sid = params.get("sessionId").str_or_empty();
        let turn = self.mode_turn(sid);
        let _turn = turn.as_ref().map(|t| t.lock().unwrap());
        let a = { let st = self.lock(); self.require_agent(&st)? };
        let r = a.call(method, params.clone(), 0)?;
        let mut st = self.lock();
        let (is_model, val_str, opt_for_model, mode) = {
            let Some(s) = st.sessions.get_mut(sid) else { return Ok(r) };
            let has_opts = !r.get("configOptions").items().is_empty();
            let opts = if has_opts { r.get("configOptions") } else { &s.config_options };
            let opt = opts.items().iter().find(|o| o.get("id") == params.get("configId")).cloned().unwrap_or(Value::Null);
            let mode = ((opt.get("category").as_str() == Some("mode") || params.get("configId").as_str() == Some("mode")) && params.get("value").is_string()).then(|| params.get("value").to_js_string());
            if let Some(v) = mode.clone() {
                s.chosen_mode = Some(v.clone());
                if !s.modes.is_null() { let mut m = spread(&Value::object(), &s.modes); m.set("currentModeId", v); s.modes = m; }
            }
            let is_model = (opt.get("category").as_str() == Some("model") || params.get("configId").as_str() == Some("model")) && params.get("value").is_string();
            let val_str = if is_model { params.get("value").to_js_string() } else { String::new() };
            if has_opts {
                s.config_options = r.get("configOptions").clone();
                // another model has no cache of the conversation
                if is_model && s.cache.is_some() { self.broadcast_cache(s); }
                self.record(&mut st, sid, obj! { "sessionUpdate" => "config_option_update", "configOptions" => r.get("configOptions").clone(), "_meta" => synthetic() });
            } else if !s.config_options.is_null() && !params.get("value").is_null() {
                let id = params.get("configId");
                let val = params.get("value");
                s.config_options = Value::Array(s.config_options.items().iter().map(|o| if o.get("id") == id { let mut o = spread(&Value::object(), o); o.set("currentValue", val.clone()); o } else { o.clone() }).collect());
                if is_model && s.cache.is_some() { self.broadcast_cache(s); }
            }
            (is_model, val_str, opt, mode)
        };
        if let Some(m) = mode {
            if r.get("configOptions").items().is_empty() && let Some(s) = st.sessions.get_mut(sid) { set_mode_in(s, &m); }
            self.mode_chosen(&mut st, sid, by_user);
        }
        if is_model && !super::sessions::is_orchestrator_model(&val_str, &opt_for_model) {
            st.last_standalone_model = Some(val_str);
        }
        Ok(r)
    }

    fn set_mode(&self, method: &str, params: Value, by_user: bool) -> RpcResult {
        let sid = params.get("sessionId").str_or_empty();
        let turn = self.mode_turn(sid);
        let _turn = turn.as_ref().map(|t| t.lock().unwrap());
        let a = { let st = self.lock(); self.require_agent(&st)? };
        let r = a.call(method, params.clone(), 0)?;
        let mode = params.get("modeId").clone();
        let mut st = self.lock();
        let Some(s) = st.sessions.get_mut(sid) else { return Ok(r) };
        if let Some(m) = mode.as_str() { s.chosen_mode = Some(m.to_string()); }
        if !s.modes.is_null() { let mut m = spread(&Value::object(), &s.modes); m.set("currentModeId", mode.clone()); s.modes = m; }
        if !s.config_options.is_null() && mode.is_string() {
            s.config_options = Value::Array(s.config_options.items().iter().map(|o| if is_mode(o) { let mut o = spread(&Value::object(), o); o.set("currentValue", mode.clone()); o } else { o.clone() }).collect());
        }
        self.record(&mut st, sid, obj! { "sessionUpdate" => "current_mode_update", "currentModeId" => mode, "_meta" => synthetic() });
        self.mode_chosen(&mut st, sid, by_user);
        Ok(r)
    }
}
