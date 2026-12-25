//! What became of every prompt and "!" command an app sent, by the id the app gave it: one that lost the connection sends
//! the message again under the same id, and the bridge runs it once.
//!
//! An id goes to disk (`prompts-<hub>.json`) before the agent or the shell gets its message, and again once that is over.
//! One that was only looked at, or waited in the queue, is kept in memory alone: after a restart the bridge does not know
//! it, which is right, since it never ran. One that was going to the agent when the bridge stopped is looked for in the
//! conversation the agent kept; if it is not plainly there, the bridge says it does not know (`unsure`), and never guesses.

use super::state::*;
use super::undo::{extract_turns, prompt_hash};
use super::{Core, Hub};
use crate::acp::{RpcError, RpcResult};
use crate::client::ClientRef;
use crate::json::{self, Value};
use crate::platform;
use crate::protocol::{self, CallFailure, PromptBasis, PromptHandling, PromptOutcome, PromptParams, PromptState, ShellParams, UnsendParams, UnsendResult};
use crate::rt::{self, Deferred};
use super::calls::params_of;
use std::collections::HashMap;

/// How long an id is remembered: far longer than an app keeps a message it has not seen confirmed without asking.
const KEEP_MS: u64 = 7 * 24 * 60 * 60 * 1000;
const KEEP_MAX: usize = 500;
/// A repeat waits this long for the first one, still being looked at, to be taken or refused.
const ACCEPT_WAIT_MS: u64 = 60000;

struct Sent {
    session: String,
    state: PromptState,
    shell: bool,
    at: u64,
    /// its id in the queue, once it waited there (`bridge/requeue` knows a message by that)
    queue_id: Option<String>,
    /// what the agent got, and the user turn before it (`prompt_hash`): how it is found again in the agent's own history
    text: Option<String>,
    prev: Option<String>,
    /// from before this bridge started: whether it arrived is not known yet
    stale: bool,
    taken: Deferred<()>,
}

#[derive(Default)]
pub struct SentLog { all: HashMap<String, Sent>, dirty: bool }

impl SentLog {
    fn set(&mut self, id: &str, state: PromptState) {
        let Some(e) = self.all.get_mut(id) else { return };
        if e.state != state && !matches!(state, PromptState::Accepted | PromptState::Queued) { self.dirty = true; }
        e.state = state;
        e.stale = false;
        e.at = rt::now_ms();
        e.taken.resolve(());
    }

    fn forget(&mut self, id: &str) { if let Some(e) = self.all.remove(id) { e.taken.resolve(()); } }

    fn insert(&mut self, id: &str, session: &str, shell: bool, state: PromptState) {
        self.prune();
        self.all.insert(id.to_string(), Sent { session: session.into(), state, shell, at: rt::now_ms(), queue_id: None, text: None, prev: None, stale: false, taken: Deferred::new() });
    }

    fn prune(&mut self) {
        let now = rt::now_ms();
        let over = |e: &Sent| matches!(e.state, PromptState::Done | PromptState::Dropped) || e.stale;
        self.all.retain(|_, e| !over(e) || now.saturating_sub(e.at) < KEEP_MS);
        if self.all.len() < KEEP_MAX { return; }
        let mut old: Vec<(u64, String)> = self.all.iter().filter(|(_, e)| over(e)).map(|(k, e)| (e.at, k.clone())).collect();
        old.sort();
        let extra = self.all.len() + 1 - KEEP_MAX;
        for (_, k) in old.into_iter().take(extra) { self.all.remove(&k); }
    }

    pub(crate) fn load(path: Option<&str>) -> SentLog {
        let mut log = SentLog::default();
        let Some(raw) = path.and_then(|p| std::fs::read_to_string(p).ok()) else { return log };
        for v in json::parse(&raw).unwrap_or(Value::Null).items() {
            let state = match v.get("state").as_str() { Some("done") => PromptState::Done, Some("dropped") => PromptState::Dropped, Some("running") => PromptState::Running, _ => continue };
            let (Some(id), Some(session)) = (v.get("id").as_str(), v.get("session").as_str()) else { continue };
            let text = |k: &str| v.get(k).as_str().map(String::from);
            log.all.insert(id.to_string(), Sent {
                session: session.into(), state, shell: v.get("shell").truthy(), at: v.get("at").as_u64().unwrap_or(0), queue_id: None,
                text: text("text"), prev: text("prev"), stale: state == PromptState::Running, taken: Deferred::new(),
            });
        }
        log
    }

    fn to_json(&self) -> String {
        let mut rows: Vec<(&String, &Sent)> = self.all.iter().filter(|(_, e)| !matches!(e.state, PromptState::Accepted | PromptState::Queued)).collect();
        rows.sort_by_key(|(k, e)| (e.at, k.as_str()));
        Value::Array(rows.into_iter().map(|(id, e)| {
            let state = match e.state { PromptState::Done => "done", PromptState::Dropped => "dropped", _ => "running" };
            let mut v = obj! { "id" => id.as_str(), "session" => e.session.as_str(), "state" => state, "at" => e.at };
            if e.shell { v.set("shell", true); }
            if let Some(t) = &e.text { v.set("text", t.as_str()); }
            if let Some(t) = &e.prev { v.set("prev", t.as_str()); }
            v
        }).collect()).to_json()
    }
}

/// Who wrote in a conversation and where in its log: what `PromptParams.after` is checked against.
#[derive(Clone)]
pub struct WroteMark { pub seq: u64, pub device: Option<String> }

/// The log a reload replaced (idle closing does that): a message written on it still fits when nothing was added.
pub struct PriorLog { epoch: String, wrote: Vec<WroteMark>, last_turn: Option<String>, same: bool }

fn last_turn_hash(s: &Session) -> Option<String> { extract_turns(s).last().map(|t| prompt_hash(&t.prompt_text)) }

impl Session {
    pub(crate) fn wrote(&mut self, device: Option<String>) {
        if self.wrote.len() >= 200 { self.wrote.drain(..100); }
        self.wrote.push(WroteMark { seq: self.seq, device });
    }
    /// Before a reload empties the log.
    pub(crate) fn keep_prior(&mut self) {
        if self.events.is_empty() { return; }
        self.prior = Some(PriorLog { epoch: self.epoch.clone(), last_turn: last_turn_hash(self), wrote: std::mem::take(&mut self.wrote), same: false });
    }
    /// After it, the agent's own history in the log.
    pub(crate) fn compare_prior(&mut self) {
        let last = last_turn_hash(self);
        if let Some(p) = &mut self.prior { p.same = p.last_turn == last; }
    }
    /// Someone other than `device` wrote here after `after`, or it cannot be told.
    fn moved_on(&self, after: &PromptBasis, device: Option<&str>) -> bool {
        let others = |wrote: &[WroteMark], from: u64| wrote.iter().any(|w| w.seq > from && (w.device.is_none() || w.device.as_deref() != device));
        if after.epoch == self.epoch { return others(&self.wrote, after.seq); }
        match &self.prior {
            Some(p) if p.epoch == after.epoch => !p.same || others(&p.wrote, after.seq) || others(&self.wrote, 0),
            _ => true,
        }
    }
}

/// Holds an id while its message is looked at; let go of without the message being taken, the id is free again.
struct Claim<'a> { hub: &'a Hub, id: String }
impl Drop for Claim<'_> {
    fn drop(&mut self) {
        let mut st = self.hub.lock();
        if st.sent.all.get(&self.id).is_some_and(|e| e.state == PromptState::Accepted) { st.sent.forget(&self.id); }
    }
}

pub(crate) fn device_of(client: Option<&ClientRef>) -> Option<String> { client.and_then(|c| c.prop("device").as_str().map(String::from)) }

impl Core {
    pub(crate) fn sent_file(&self) -> Option<String> { sent_path(self.state_dir.as_deref(), &self.id) }
}

pub(crate) fn sent_path(state_dir: Option<&str>, id: &str) -> Option<String> {
    state_dir.map(|d| platform::join(platform::Platform::current(), &[d, &format!("prompts-{}.json", id)]))
}

impl Hub {
    /// What became of `id`. One from before a restart is looked for in the conversation as the agent has it.
    pub(crate) fn sent_state(&self, st: &mut State, id: &str) -> PromptState {
        let Some(e) = st.sent.all.get(id) else { return PromptState::Unknown };
        if !e.stale { return e.state; }
        let arrived = !e.shell && e.text.is_some() && st.sessions.get(&e.session).filter(|s| s.loaded).is_some_and(|s| {
            let turns: Vec<String> = extract_turns(s).iter().map(|t| prompt_hash(&t.prompt_text)).collect();
            (0..turns.len()).any(|i| Some(&turns[i]) == e.text.as_ref() && i.checked_sub(1).map(|p| &turns[p]) == e.prev.as_ref())
        });
        if !arrived { return PromptState::Unsure; }
        st.sent.set(id, PromptState::Done);
        PromptState::Done
    }

    /// The id is this call's (Ok), or the bridge had it before: what became of that one.
    fn claim(&self, id: &str, sid: &str, shell: bool) -> Result<Claim<'_>, PromptState> {
        let until = rt::now_ms() + ACCEPT_WAIT_MS;
        loop {
            let first = {
                let mut st = self.lock();
                match self.sent_state(&mut st, id) {
                    PromptState::Unknown => {
                        st.sent.insert(id, sid, shell, PromptState::Accepted);
                        return Ok(Claim { hub: self, id: id.to_string() });
                    }
                    PromptState::Accepted => st.sent.all[id].taken.clone(),
                    known => return Err(known),
                }
            };
            let left = until.saturating_sub(rt::now_ms());
            if left == 0 || first.wait_timeout(left).is_none() { return Err(PromptState::Accepted); }
        }
    }

    /// `session/prompt` from an app: once per id.
    pub fn prompt_once(&self, client: Option<&ClientRef>, params: Value) -> RpcResult {
        let p: PromptParams = params_of(&params)?;
        if p.id.is_empty() { return Err(RpcError::new(-32602, "id required")); }
        // without a message (send what is queued) there is nothing to keep from running twice
        if params.get("prompt").items().is_empty() { return self.prompt(client, params); }
        let _claim = match self.claim(&p.id, &p.session_id, false) {
            Ok(c) => c,
            Err(state) => return Ok(protocol::to_value(&PromptHandling { state: Some(state), ..PromptHandling::new(PromptOutcome::AlreadySent) })),
        };
        self.prompt(client, params)
    }

    /// `bridge/shell` from an app: once per id.
    pub fn shell_once(&self, client: Option<&ClientRef>, params: &Value) -> RpcResult {
        let p: ShellParams = params_of(params)?;
        if p.id.is_empty() { return Err(RpcError::new(-32602, "id required")); }
        let _claim = self.claim(&p.id, &p.session_id, true).map_err(|_| RpcError::of(-32024, CallFailure::AlreadySent, "the bridge had this command before"))?;
        self.shell(client, params)
    }

    /// The user discarded a message the bridge may have, or may yet get from a slow connection.
    pub fn unsend(&self, params: &Value) -> RpcResult {
        let p: UnsendParams = params_of(params)?;
        let state = match self.claim(&p.id, &p.session_id, false) {
            Ok(_claim) => { self.lock().sent.set(&p.id, PromptState::Dropped); PromptState::Dropped }
            Err(PromptState::Queued) => {
                let mut st = self.lock();
                let s = st.sessions.get_mut(&p.session_id);
                match s.and_then(|s| s.queue.iter().position(|q| q.prompt_id.as_ref() == Some(&p.id)).map(|i| (s, i))) {
                    Some((s, i)) => {
                        s.queue.remove(i);
                        if s.queue.is_empty() { s.steer_after_pending = false; }
                        self.broadcast_queue(&st, &p.session_id);
                        st.sent.set(&p.id, PromptState::Dropped);
                        PromptState::Dropped
                    }
                    None => PromptState::Running,   // just taken from the queue
                }
            }
            Err(state) => state,
        };
        self.save_sent();
        Ok(protocol::to_value(&UnsendResult { state }))
    }

    /// Refused with `movedOn`: the app sends this by itself, and the conversation is not what its user saw.
    pub(crate) fn moved_on(&self, st: &State, sid: &str, after: Option<&PromptBasis>, client: Option<&ClientRef>) -> bool {
        after.is_some_and(|a| st.sessions.get(sid).is_none_or(|s| s.moved_on(a, device_of(client).as_deref())))
    }

    pub(crate) fn sent_queued(&self, st: &mut State, items: &[QueueItem]) {
        for it in items {
            let Some(id) = &it.prompt_id else { continue };
            st.sent.set(id, PromptState::Queued);
            if let Some(e) = st.sent.all.get_mut(id) { e.queue_id = Some(it.id.clone()); }
        }
    }

    /// `items` are about to go to the agent (`save_sent` before they do).
    pub(crate) fn sent_running(&self, st: &mut State, sid: &str, items: &[QueueItem]) {
        let ids: Vec<&String> = items.iter().filter(|it| !it.echoed).filter_map(|it| it.prompt_id.as_ref()).collect();
        if ids.is_empty() { return; }
        let words = super::undo::queue_items_prompt_text(items);
        let text = (!words.trim().is_empty()).then(|| prompt_hash(&words));
        let prev = st.sessions.get(sid).and_then(last_turn_hash);
        for id in ids {
            st.sent.set(id, PromptState::Running);
            if let Some(e) = st.sent.all.get_mut(id) { e.text = text.clone(); e.prev = prev.clone(); }
        }
    }

    pub(crate) fn sent_set(&self, st: &mut State, id: &str, state: PromptState) { st.sent.set(id, state); }

    /// The conversation's turn is over: so is every message in it.
    pub(crate) fn sent_done(&self, st: &mut State, sid: &str) {
        let ids: Vec<String> = st.sent.all.iter().filter(|(_, e)| e.session == sid && !e.shell && !e.stale && e.state == PromptState::Running).map(|(k, _)| k.clone()).collect();
        for id in ids { st.sent.set(&id, PromptState::Done); }
    }

    /// These did not get to the agent and wait nowhere: an app that still has them may send them again.
    pub(crate) fn sent_lost(&self, st: &mut State, ids: &[String]) {
        for id in ids {
            if st.sent.all.get(id).is_some_and(|e| matches!(e.state, PromptState::Accepted | PromptState::Queued)) { st.sent.forget(id); }
        }
    }

    /// The id of the message that waited under `queue_id` and was taken back (`bridge/requeue` puts it in again).
    pub(crate) fn sent_requeued(&self, st: &State, queue_id: &str) -> Option<String> {
        st.sent.all.iter().find(|(_, e)| e.state == PromptState::Dropped && e.queue_id.as_deref() == Some(queue_id)).map(|(k, _)| k.clone())
    }

    /// To disk, if there is news. Called with no lock held.
    pub(crate) fn save_sent(&self) {
        let _writing = self.sent_write.lock().unwrap();
        let text = {
            let mut st = self.lock();
            if !std::mem::take(&mut st.sent.dirty) { return; }
            st.sent.to_json()
        };
        let Some(path) = self.sent_file() else { return };
        if let Some(dir) = std::path::Path::new(&path).parent() { let _ = std::fs::create_dir_all(dir); }
        // beside it, then over it: a bridge killed here leaves the old file, not half a new one
        let tmp = format!("{}.new", path);
        if let Err(e) = crate::config::write_private(&tmp, &text).map_err(|e| e.to_string()).and_then(|_| std::fs::rename(&tmp, &path).map_err(|e| e.to_string())) {
            self.log(format!("failed to save the sent prompts: {}", e));
        }
    }
}
