//! "Open elsewhere": a conversation another client (Claude Code in a terminal, the desktop app, the Antigravity app)
//! has open or is working in is refused or released here, so two writers never race on it. And idle closing.

use super::state::*;
use super::util::describe_holder;
use super::{busy, busy_id, Core, Hub};
use crate::acp::{RpcError, RpcResult};
use crate::json::Value;
use crate::protocol::{self, CallFailure, CallProblem, LockHolder, SessionLockedPush, SessionUnlockedPush};
use crate::rt::{self, Deferred};
use std::collections::HashMap;

/// Idle close limit for an active project's current coordinator: past claude-agent-acp's 54-minute idle compaction.
pub const COORDINATOR_IDLE_CLOSE_MS: u64 = 60 * 60 * 1000;

impl Hub {
    /// Sessions another live client has open (cached briefly; None when off or the check failed = fail open).
    pub(crate) fn foreign_locks(&self, max_age_ms: u64) -> Option<Value> {
        let f = self.locks_fn.clone()?;
        let wait = {
            let mut st = self.lock();
            if let Some(c) = &st.locks_cache { if rt::now_ms().saturating_sub(c.at) < max_age_ms { return Some(c.value.clone()); } }
            match &st.locks_inflight {
                Some(d) => d.clone(),
                None => {
                    let d: Deferred<Value> = Deferred::new();
                    st.locks_inflight = Some(d.clone());
                    let h = self.clone();
                    let d2 = d.clone();
                    rt::spawn("locks", move || {
                        let r = f();
                        let mut st = h.lock();
                        let v = match r {
                            Ok(v) => {
                                if v.get("ownWrites").truthy() { st.lock_own_writes = true; }
                                st.locks_cache = Some(LocksCache { at: rt::now_ms(), value: v.clone() });
                                v
                            }
                            Err(e) => { h.log(format!("lock check failed, allowing: {}", e.message)); Value::Null }
                        };
                        st.locks_inflight = None;
                        drop(st);
                        d2.resolve(v);
                    });
                    d
                }
            }
        };
        let v = wait.wait();
        if v.is_null() { None } else { Some(v) }
    }

    /// A "busy" holder for a session whose own turn just ended is the status DB catching up with us, not the desktop.
    pub(crate) fn own_busy_echo(st: &State, h: &Value) -> bool {
        if !(h.get("basis").as_str() == Some("busy") && st.lock_own_writes) { return false; }
        st.sessions.get(h.get("sessionId").str_or_empty()).and_then(|s| s.turn_ended_at).is_some_and(|t| rt::now_ms().saturating_sub(t) < 5000)
    }

    /// Refuse a session another client is running a turn in; drop our copy when someone else changed it since.
    pub(crate) fn check_lock(&self, sid: &str, for_prompt: bool, max_age_ms: u64) -> RpcResult<Option<Value>> {
        let Some(lk) = self.foreign_locks(max_age_ms) else { return Ok(None) };
        let (holder, running, loaded_idle, stale) = {
            let st = self.lock();
            let holder = lk.get("held").items().iter().find(|h| h.get("sessionId").as_str() == Some(sid) && !Self::own_busy_echo(&st, h)).cloned();
            let s = st.sessions.get(sid);
            let touched = lk.get("touched").get(sid).as_f64().unwrap_or(0.0);
            let loaded_idle = s.is_some_and(|s| s.loaded && !busy(&st, s));
            let stale = loaded_idle && s.and_then(|s| s.ext_baseline).is_some_and(|b| touched > b);
            (holder, s.is_some_and(|s| s.running), loaded_idle, stale)
        };
        if let Some(h) = holder {
            // our own turn: keep watching it; a "busy" holder is then most likely that very turn (shared status DB)
            if running && (!for_prompt || (h.get("basis").as_str() == Some("busy") && lk.get("ownWrites").truthy())) { return Ok(Some(lk)); }
            if loaded_idle { self.release_session(sid); }
            let by = if h.get("entrypoint").truthy() { h.get("entrypoint").to_js_string() } else { "other".into() };
            self.lock().locked_notified.insert(sid.to_string(), by);
            let holder = LockHolder { entrypoint: h.get("entrypoint").as_str().filter(|e| !e.is_empty()).map(String::from), pid: h.get("pid").as_u64() };
            return Err(RpcError::of(-32020, CallProblem { holder: Some(holder), ..CallFailure::LockedElsewhere.into() }, format!("conversation is busy in {}; wait until it finishes", describe_holder(&h))));
        }
        if stale {
            self.release_session(sid);
            if for_prompt { return Err(RpcError::of(-32021, CallFailure::ChangedElsewhere, "conversation changed on another device; reload it before sending")); }
        }
        Ok(Some(lk))
    }

    /// Release loaded sessions another client has open (or used since we loaded them) and tell the phones.
    pub fn sweep_locks(&self) -> Vec<String> {
        let (loaded, any_notified) = {
            let st = self.lock();
            let loaded: Vec<String> = st.sessions.values().filter(|s| s.loaded && !busy(&st, s) && s.loading.is_none()).map(|s| s.session_id.clone()).collect();
            (loaded, !st.locked_notified.is_empty())
        };
        if loaded.is_empty() && !any_notified { return vec![]; }
        let Some(lk) = self.foreign_locks(self.locks_max_age_ms) else { return vec![] };
        let held_by: HashMap<String, Value> = {
            let st = self.lock();
            lk.get("held").items().iter().filter(|h| !Self::own_busy_echo(&st, h)).map(|h| (h.get("sessionId").to_js_string(), h.clone())).collect()
        };
        {
            let mut st = self.lock();
            for sid in st.locked_notified.keys() {
                if held_by.contains_key(&sid) { continue; }
                st.locked_notified.remove(&sid);
                self.broadcast(protocol::push("session_unlocked", &SessionUnlockedPush { agent_id: self.id.clone(), session_id: sid.clone() }));
            }
        }
        let mut released = Vec::new();
        for sid in loaded {
            let h = held_by.get(&sid);
            let changed = { let st = self.lock(); st.sessions.get(&sid).and_then(|s| s.ext_baseline).is_some_and(|b| lk.get("touched").get(&sid).as_f64().unwrap_or(0.0) > b) };
            if h.is_none() && !changed { continue; }
            self.release_session(&sid);
            if let Some(h) = h {
                let by = if h.get("entrypoint").truthy() { h.get("entrypoint").to_js_string() } else { "other".into() };
                self.lock().locked_notified.insert(sid.clone(), by.clone());
                self.broadcast(protocol::push("session_locked", &SessionLockedPush { agent_id: self.id.clone(), session_id: sid.clone(), locked_by: by }));
            }
            released.push(sid);
        }
        released
    }

    pub(crate) fn release_session(&self, sid: &str) {
        let agent = { let st = self.lock(); st.agent.clone().filter(|_| Core::caps(&st).at(&["sessionCapabilities", "close"]).truthy()) };
        if let Some(a) = agent { let _ = a.call("session/close", obj! { "sessionId" => sid }, 15000); }
        let mut st = self.lock();
        if let Some(s) = st.sessions.get_mut(sid) {
            s.loaded = false;
            s.ext_baseline = None;
            s.released_elsewhere = true;   // next prompt: -32021 (reload first) rather than "attach first"
            self.forget_compaction(s);
        }
        self.forget_cache(&mut st, sid);
        self.log(format!("released {} (open or changed elsewhere)", sid));
    }

    /// Close sessions nobody is watching (each loaded Claude session is a live `claude` process).
    /// Current coordinators of active projects get at least `COORDINATOR_IDLE_CLOSE_MS` (60 min) so
    /// claude-agent-acp's 54-minute idle compaction can run; a higher `idle_close_ms` wins.
    pub fn close_idle_sessions(&self, now: u64) -> Vec<String> {
        let (agent, candidates) = {
            let st = self.lock();
            let Some(a) = st.agent.clone() else { return vec![] };
            if st.agent_state != "ready" || !Core::caps(&st).at(&["sessionCapabilities", "close"]).truthy() { return vec![]; }
            (a, st.sessions.keys())
        };
        let mut closed = Vec::new();
        for sid in candidates {
            {
                let st = self.lock();
                let Some(s) = st.sessions.get(&sid) else { continue };
                if !s.loaded || s.loading.is_some() || busy_id(&st, &sid) || !s.subscribers.is_empty() { continue; }
                if st.pending.values().any(|p| p.session_id == sid) { continue; }
                let is_coordinator = st.project_sessions.get(&sid).is_some_and(|p| !p.is_empty());
                let limit_ms = if is_coordinator { self.idle_close_ms.max(COORDINATOR_IDLE_CLOSE_MS) } else { self.idle_close_ms };
                if now.saturating_sub(s.last_active) < limit_ms { continue; }
            }
            let _ = agent.call("session/close", obj! { "sessionId" => sid.as_str() }, 15000);
            if let Some(s) = self.lock().sessions.get_mut(&sid) { s.loaded = false; }
            self.log(format!("closed idle session {}", sid));
            closed.push(sid);
        }
        closed
    }
}
