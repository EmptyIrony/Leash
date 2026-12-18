//! A phone's call to this hub, dispatched (bridge/* are ours; the rest goes to the agent, minus a few).

use super::util::{spread, BLOCKED_METHODS};
use super::Hub;
use crate::acp::{RpcError, RpcResult};
use crate::client::ClientRef;
use crate::json::Value;
use crate::rt;

fn synthetic() -> Value { obj! { "leash" => obj! { "synthetic" => true } } }

fn is_mode(o: &Value) -> bool { o.get("category").as_str() == Some("mode") || o.get("id").as_str() == Some("mode") }

impl Hub {
    pub fn handle_call(&self, client: Option<&ClientRef>, method: &str, params: Value) -> RpcResult {
        let params = if params.is_null() { Value::object() } else { params };
        let sid = params.get("sessionId").as_str().unwrap_or("").to_string();
        match method {
            "bridge/info" => Ok(self.info()),
            "bridge/attach" => self.attach(client, &params),
            "bridge/history" => self.history(&params),
            "bridge/detach" => {
                let mut st = self.lock();
                if let Some(c) = client { c.subs.lock().unwrap().remove(&sid); }
                if let Some(s) = st.sessions.get_mut(&sid) {
                    if let Some(c) = client { s.unsubscribe(c); }
                    s.last_active = rt::now_ms();
                }
                Ok(obj! { "ok" => true })
            }
            "bridge/media" => self.media(&params),
            "bridge/browse" => self.browse(params.get("path")),
            "bridge/readFile" => self.read_file(&params),
            "bridge/readFileChunk" => self.read_file_chunk(&params),
            "bridge/upload" => self.upload(&params),
            "bridge/restartAgent" => self.restart_agent(),
            "bridge/updateAgent" => self.update_agent_rpc(),
            "bridge/shell" => self.shell(client, &params),
            "bridge/btw" => self.btw(&params),
            "bridge/continue" => self.continue_turn(client, params),
            "bridge/undoPreview" => self.undo_preview(&params),
            "bridge/undo" => self.undo(client, &params),
            "bridge/fork" => self.fork_session(client, &params),
            "bridge/agentLog" => Ok(obj! { "lines" => self.stderr_tail() }),
            "bridge/noticed" => {
                // a phone alerted about this itself (its own notification or a Live Activity alert): Bark need not push it too
                let mut st = self.lock();
                if params.get("turnEnd").truthy() {
                    let s = st.sessions.get_mut(&sid);
                    let ok = s.is_some();
                    if let Some(s) = s { s.end_noticed_at = Some(rt::now_ms()); }
                    return Ok(obj! { "ok" => ok });
                }
                let p = st.pending.get_mut(params.get("key").str_or_empty());
                let ok = p.is_some();
                if let Some(p) = p { p.noticed_at = Some(rt::now_ms()); }
                Ok(obj! { "ok" => ok })
            }
            "bridge/quota" => {
                use crate::protocol::QuotaResult;
                let r = match self.quota() {
                    None => QuotaResult { quota: None, error: Some("quota disabled".into()) },
                    Some(q) => match q.refresh(if params.get("force").truthy() { 0 } else { 120000 }) {
                        Ok(quota) => QuotaResult { quota, error: None },
                        Err(e) => QuotaResult { quota: q.latest(), error: Some(e) },
                    },
                };
                Ok(crate::protocol::to_value(&r))
            }
            "bridge/setAutoApprove" => self.set_auto_approve(&sid, params.get("enabled").truthy()),
            "bridge/setOrchestrator" => self.set_orchestrator(params.get("enabled").truthy()),
            "session/load" => { let mut p = spread(&Value::object(), &params); p.set("sinceSeq", 0); self.attach(client, &p) }
            "session/new" => self.new_session(client, params),
            "session/list" => self.list_sessions(params),
            "session/prompt" => self.prompt(client, params),
            "session/cancel" => self.cancel(&sid),
            "bridge/unqueue" => self.unqueue(&params),
            "bridge/requeue" => self.requeue(client, &params),
            "session/set_config_option" => self.set_config_option(method, params),
            "session/set_mode" => self.set_mode(method, params),
            _ => {
                if BLOCKED_METHODS.contains(&method) || method.starts_with("bridge/") { return Err(RpcError::new(-32601, format!("method not allowed: {}", method))); }
                let a = { let st = self.lock(); self.require_agent(&st)? };
                a.call(method, params, 0)
            }
        }
    }

    fn set_auto_approve(&self, sid: &str, enabled: bool) -> RpcResult {
        let mut st = self.lock();
        if !st.sessions.has(sid) { return Err(RpcError::new(-32004, "unknown session")); }
        if !self.turbo && enabled { return Err(RpcError::new(-32601, format!("{} has no Turbo; use its own permission modes", self.label))); }
        st.sessions.get_mut(sid).unwrap().auto_approve = enabled;
        self.broadcast(obj! { "op" => "session_flags", "sessionId" => sid, "autoApprove" => enabled });
        // approve anything already waiting
        if enabled {
            let waiting: Vec<(String, Value)> = st.pending.values()
                .filter(|p| p.session_id == sid && p.method == "session/request_permission")
                .map(|p| (p.key.clone(), p.params.get("options").clone())).collect();
            for (key, options) in waiting {
                let opts = options.items();
                let pick = opts.iter().find(|o| o.get("kind").as_str() == Some("allow_once"))
                    .or_else(|| opts.iter().find(|o| o.get("kind").to_js_string().starts_with("allow")));
                if let Some(pick) = pick {
                    let _ = self.reply_locked(&mut st, None, &key, obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => pick.get("optionId").clone() } }, Value::Null);
                }
            }
        }
        Ok(obj! { "ok" => true, "autoApprove" => enabled })
    }

    fn set_orchestrator(&self, enabled: bool) -> RpcResult {
        {
            let mut st = self.lock();
            if st.orchestrator.is_none() { return Err(RpcError::new(-32601, format!("{} has no Orchestrator setting", self.label))); }
            st.orchestrator = Some(enabled);
        }
        if let Some(cb) = &self.on_orchestrator_change { cb(enabled); }
        self.broadcast(obj! { "op" => "agent_flags", "orchestrator" => enabled });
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
        Ok(obj! { "ok" => true, "orchestrator" => enabled })
    }

    fn set_config_option(&self, method: &str, params: Value) -> RpcResult {
        let a = { let st = self.lock(); self.require_agent(&st)? };
        let r = a.call(method, params.clone(), 0)?;
        let sid = params.get("sessionId").str_or_empty();
        let mut st = self.lock();
        let (is_model, val_str, opt_for_model) = {
            let Some(s) = st.sessions.get_mut(sid) else { return Ok(r) };
            let opts = if r.get("configOptions").is_null() { &s.config_options } else { r.get("configOptions") };
            let opt = opts.items().iter().find(|o| o.get("id") == params.get("configId")).cloned().unwrap_or(Value::Null);
            if (opt.get("category").as_str() == Some("mode") || params.get("configId").as_str() == Some("mode")) && params.get("value").is_string() {
                let v = params.get("value").to_js_string();
                s.chosen_mode = Some(v.clone());
                if !s.modes.is_null() { let mut m = spread(&Value::object(), &s.modes); m.set("currentModeId", v); s.modes = m; }
            }
            let is_model = (opt.get("category").as_str() == Some("model") || params.get("configId").as_str() == Some("model")) && params.get("value").is_string();
            let val_str = if is_model { params.get("value").to_js_string() } else { String::new() };
            if r.get("configOptions").truthy() {
                s.config_options = r.get("configOptions").clone();
                self.record(&mut st, sid, obj! { "sessionUpdate" => "config_option_update", "configOptions" => r.get("configOptions").clone(), "_meta" => synthetic() });
            }
            (is_model, val_str, opt)
        };
        if is_model && !super::sessions::is_orchestrator_model(&val_str, &opt_for_model) {
            st.last_standalone_model = Some(val_str);
        }
        Ok(r)
    }

    fn set_mode(&self, method: &str, params: Value) -> RpcResult {
        let a = { let st = self.lock(); self.require_agent(&st)? };
        let r = a.call(method, params.clone(), 0)?;
        let sid = params.get("sessionId").str_or_empty();
        let mode = params.get("modeId").clone();
        let mut st = self.lock();
        let Some(s) = st.sessions.get_mut(sid) else { return Ok(r) };
        if let Some(m) = mode.as_str() { s.chosen_mode = Some(m.to_string()); }
        if !s.modes.is_null() { let mut m = spread(&Value::object(), &s.modes); m.set("currentModeId", mode.clone()); s.modes = m; }
        if !s.config_options.is_null() && mode.is_string() {
            s.config_options = Value::Array(s.config_options.items().iter().map(|o| if is_mode(o) { let mut o = spread(&Value::object(), o); o.set("currentValue", mode.clone()); o } else { o.clone() }).collect());
        }
        self.record(&mut st, sid, obj! { "sessionUpdate" => "current_mode_update", "currentModeId" => mode, "_meta" => synthetic() });
        Ok(r)
    }
}
