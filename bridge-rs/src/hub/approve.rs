//! Approve-all: what runs everything without asking. Antigravity has Turbo for it (the bridge answers its requests), Claude
//! Code and Codex a mode of their own (Bypass permissions, Full access). Here: whether a conversation is on it, whether
//! the user put it there, and putting a project's task on it or taking it off again when its coordinator changes
//! (projects/approve.rs decides that).

use super::calls::{is_mode, synthetic};
use super::inbound::{normalized_mode, session_mode};
use super::sessions::{flat_options, mode_option, with_current_mode};
use super::state::{Session, State};
use super::util::spread;
use super::{Hub, HubEvent, Locked};
use crate::acp::{AcpProcess, RpcError, RpcResult};
use crate::client::ClientRef;
use crate::json::Value;
use crate::protocol::{self, RequestMethod, SessionFlagsPush};
use std::sync::{Arc, Mutex};

/// How long an agent may take over a change of mode that the user did not ask of this very conversation.
const MODE_MS: u64 = 10_000;

/// What became of putting a task's conversation on approve-all, or taking it off.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Followed {
    /// it is on now; before: the mode it was in (None: it only has Turbo, and keeps its mode)
    On { before: Option<String> },
    Off,
    /// it was on already, and not through us
    Already,
    /// it is in Plan or Don't Ask, which approve-all does not beat
    Held,
    /// this agent, or this conversation, has no such mode
    NotOffered,
    /// the user chose its mode
    ByHand,
    /// it can only be changed once it is loaded
    NotLoaded,
}

/// A mode of the agent's own that asks for nothing. Antigravity's and Codex's "auto" is not one: it still asks at times.
fn runs_everything(mode: &str) -> bool {
    matches!(normalized_mode(mode).as_str(), "bypasspermissions" | "bypass" | "yolo" | "fullaccess" | "agentfullaccess" | "dangerfullaccess" | "unrestricted")
}

/// Plan and Don't Ask beat approve-all.
fn beats_approve_all(mode: &str) -> bool { matches!(normalized_mode(mode).as_str(), "plan" | "dontask") }

fn approves_all(s: &Session) -> bool {
    let mode = session_mode(s);
    let is = |f: fn(&str) -> bool| mode.as_deref().is_some_and(f);
    !is(beats_approve_all) && (s.auto_approve || is(runs_everything))
}

/// The modes a conversation offers, as option values or mode ids.
fn modes_of(s: &Session) -> Vec<String> {
    let mut all: Vec<String> = flat_options(&mode_option(&s.config_options)).iter().filter_map(|o| o.get("value").as_str().map(String::from)).collect();
    all.extend(s.modes.get("availableModes").items().iter().filter_map(|m| m.get("id").as_str().map(String::from)));
    all
}

/// Its present mode, in both places an agent may have it.
pub(super) fn set_mode_in(s: &mut Session, mode: &str) {
    s.modes = with_current_mode(&s.modes, mode);
    if s.config_options.is_null() { return; }
    s.config_options = Value::Array(s.config_options.items().iter().map(|o| if is_mode(o) { let mut o = spread(&Value::object(), o); o.set("currentValue", mode); o } else { o.clone() }).collect());
}

/// A call from an app of the user's. The bridge's stand-in clients and the extensions have a tag: what they do an agent may
/// have asked for.
pub(super) fn from_user(client: Option<&ClientRef>) -> bool { client.is_none_or(|c| c.tag.is_none()) }

impl Hub {
    // ------------------------------------------------------------------ whose doing it is

    /// Its mode or Turbo was set by a call. Only the user's own makes it theirs, and theirs to be on approve-all.
    pub(super) fn mode_chosen(&self, st: &mut State, sid: &str, by_user: bool) {
        let Some(s) = st.sessions.get_mut(sid) else { return };
        let all = approves_all(s);
        if by_user { s.mode_by_user = Some(all); } else if !all { s.mode_by_user = s.mode_by_user.map(|_| false); }
        if st.project_sessions.contains_key(sid) { st.outbox.push(HubEvent::Mode { session_id: sid.to_string(), by_user }); }
    }

    /// The agent says which mode a project's conversation is in. It can take a conversation off the user's approve-all,
    /// never put one on it.
    pub(super) fn mode_said(&self, st: &mut State, sid: &str, mode: &Value) {
        let Some(mode) = mode.as_str().filter(|m| !m.is_empty() && st.project_sessions.contains_key(sid)) else { return };
        let Some(s) = st.sessions.get_mut(sid) else { return };
        // it may say so in one of its two places only
        set_mode_in(s, mode);
        // a replay, or a copy still being given its original's mode: project_up sees to it at the end
        if s.loading.is_some() || s.mode_settling { return; }
        self.mode_chosen(st, sid, false);
    }

    /// One change of a project conversation's mode at a time, so that what we do never lands on top of the user's choice.
    /// Held across a call to the agent; the state's lock is not.
    pub(super) fn mode_turn(&self, sid: &str) -> Option<Arc<Mutex<()>>> {
        if !self.lock().project_sessions.contains_key(sid) { return None; }
        Some(self.one_mode_turn(sid))
    }
    fn one_mode_turn(&self, sid: &str) -> Arc<Mutex<()>> { self.mode_turns.lock().unwrap().entry(sid.to_string()).or_default().clone() }

    /// It runs everything without asking, whoever put it there. None: no such conversation here.
    pub fn approves_all(&self, sid: &str) -> Option<bool> { self.lock().sessions.get(sid).map(approves_all) }

    /// The user chose its mode, in this run of the bridge.
    pub fn mode_by_user(&self, sid: &str) -> bool { self.lock().sessions.get(sid).is_some_and(|s| s.mode_by_user.is_some()) }

    /// It is on approve-all and the user put it there. None: not to be told before it is loaded (an agent's own mode may be
    /// another one then).
    pub fn user_approves_all(&self, sid: &str) -> Option<bool> {
        let st = self.lock();
        let s = st.sessions.get(sid)?;
        if !s.loaded && s.loading.is_none() && !s.auto_approve { return None; }
        Some(s.mode_by_user == Some(true) && approves_all(s))
    }

    /// A conversation that the user had on approve-all (was) is loaded again, or goes on in another one: whether it still is.
    pub fn keeps_approve_all(&self, sid: &str, was: bool) -> bool {
        let mut st = self.lock();
        let Some(s) = st.sessions.get_mut(sid) else { return false };
        let on = was && approves_all(s);
        s.mode_by_user = if on { Some(true) } else { s.mode_by_user.map(|_| false) };
        on
    }

    /// A project's conversation is loaded, or was made by an undo: projects/ puts its mode right before any prompt.
    pub(super) fn project_up(&self, sid: &str) {
        {
            let mut st = self.lock();
            if !st.project_sessions.contains_key(sid) { return; }
            if let Some(s) = st.sessions.get_mut(sid) { s.mode_settling = false; }
        }
        let f = self.project_loaded.lock().unwrap().clone();
        if let Some(f) = f { f(sid); }
    }

    // ------------------------------------------------------------------ switching

    /// Turbo for one conversation, told to every client.
    pub(super) fn put_turbo(&self, s: &mut Session, on: bool) {
        s.auto_approve = on;
        self.broadcast(protocol::push("session_flags", &SessionFlagsPush { agent_id: self.id.clone(), session_id: s.session_id.clone(), auto_approve: on }));
    }

    /// Approves the permission requests that wait in a conversation.
    pub(super) fn approve_waiting(&self, st: &mut Locked<'_>, sid: &str) {
        let waiting: Vec<(String, Value)> = st.pending.values()
            .filter(|p| p.session_id == sid && p.method == RequestMethod::Permission)
            .map(|p| (p.key.clone(), p.params.get("options").clone())).collect();
        for (key, options) in waiting {
            let opts = options.items();
            let pick = opts.iter().find(|o| o.get("kind").as_str() == Some("allow_once"))
                .or_else(|| opts.iter().find(|o| o.get("kind").to_js_string().starts_with("allow")));
            if let Some(pick) = pick {
                let _ = self.reply_locked(st, None, &key, obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => pick.get("optionId").clone() } }, Value::Null);
            }
        }
    }

    /// Puts a task's conversation on approve-all (and approves what waits there), or takes it off: back to the mode
    /// back, else to its default. One whose mode the user chose stays as it is. Calls the agent; hold no lock.
    pub fn follow_approve_all(&self, sid: &str, on: bool, back: Option<&str>) -> RpcResult<Followed> {
        let turn = self.one_mode_turn(sid);
        let _turn = turn.lock().unwrap();
        let (agent, target, before) = {
            let mut st = self.lock();
            let Some(s) = st.sessions.get_mut(sid) else { return Ok(Followed::NotLoaded) };
            if s.mode_by_user.is_some() { return Ok(Followed::ByHand); }
            let up = s.loaded || s.loading.is_some();
            let mode = session_mode(s);
            let held = mode.as_deref().is_some_and(beats_approve_all);
            let modes = modes_of(s);
            let own = modes.iter().find(|m| runs_everything(m)).cloned();
            let target = if on {
                match own {
                    None if self.turbo => {
                        if s.auto_approve { return Ok(Followed::Already); }
                        self.put_turbo(s, true);
                        if !held { self.approve_waiting(&mut st, sid); }
                        return Ok(Followed::On { before: None });
                    }
                    _ if !up => return Ok(Followed::NotLoaded),
                    None => return Ok(Followed::NotOffered),
                    _ if held => return Ok(Followed::Held),
                    _ if approves_all(s) => return Ok(Followed::Already),
                    Some(m) => m,
                }
            } else {
                if s.auto_approve { self.put_turbo(s, false); }
                if own.is_none() && (up || self.turbo) { return Ok(Followed::Off); }
                if !up { return Ok(Followed::NotLoaded); }
                // it may go back to approve-all by itself when it leaves Plan
                if held { return Ok(Followed::Held); }
                if !mode.as_deref().is_some_and(runs_everything) { return Ok(Followed::Off); }
                let asks = |m: &&String| !runs_everything(m) && !beats_approve_all(m);
                [back, self.default_mode.as_deref(), Some("default")].into_iter().flatten()
                    .find_map(|want| modes.iter().filter(asks).find(|m| m.as_str() == want))
                    .or_else(|| modes.iter().find(asks)).cloned()
                    .ok_or_else(|| RpcError::internal("it offers no mode that asks"))?
            };
            (self.require_agent(&st)?, target, mode)
        };
        self.put_mode(&agent, sid, &target)?;
        if !on { return Ok(Followed::Off); }
        self.approve_waiting(&mut self.lock(), sid);
        Ok(Followed::On { before })
    }

    /// A mode the conversation offers, set by the bridge: its phones see it as if it had been chosen in an app.
    fn put_mode(&self, agent: &AcpProcess, sid: &str, mode: &str) -> RpcResult<()> {
        let opt = self.lock().sessions.get(sid).map(|s| mode_option(&s.config_options)).unwrap_or(Value::Null);
        let in_config = flat_options(&opt).iter().any(|o| o.get("value").as_str() == Some(mode));
        let r = if in_config {
            agent.call("session/set_config_option", obj! { "sessionId" => sid, "configId" => opt.get("id").clone(), "value" => mode }, MODE_MS)?
        } else {
            agent.call("session/set_mode", obj! { "sessionId" => sid, "modeId" => mode }, MODE_MS)?
        };
        let mut st = self.lock();
        if !Self::same_agent(&st, agent) { return Ok(()); }
        let Some(s) = st.sessions.get_mut(sid) else { return Ok(()) };
        if in_config && !r.get("configOptions").items().is_empty() { s.config_options = r.get("configOptions").clone(); }
        set_mode_in(s, mode);
        // during a load nobody reads along: the attach that follows has it
        if s.loading.is_some() { return Ok(()); }
        let (options, has_modes) = (s.config_options.clone(), !s.modes.is_null());
        if in_config { self.record(&mut st, sid, obj! { "sessionUpdate" => "config_option_update", "configOptions" => options, "_meta" => synthetic() }); }
        if has_modes || !in_config { self.record(&mut st, sid, obj! { "sessionUpdate" => "current_mode_update", "currentModeId" => mode, "_meta" => synthetic() }); }
        Ok(())
    }
}
