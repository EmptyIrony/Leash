//! Hand-overs the user asks for: the holder writes a handoff note (its own turn, in its conversation, which then rests),
//! and the other agent gets it, in a new conversation of its own or the one it already has in the thread. Also what
//! every hand-over shares: who holds the thread, giving it to an agent, failing back, and which folder an agent works in.

use super::util::*;
use super::{params, s, Team, TeamState};
use crate::acp::{RpcError, RpcResult};
use crate::json::Value;
use crate::protocol::{CallFailure, CallProblem, TeamHandOverParams, TeamThreadParams};
use crate::rt;

/// What an agent taking a thread gets.
pub(crate) struct Give { pub note: Option<String>, pub from: Option<String>, pub question: String, pub fresh: bool, pub auto: bool, pub extra: Vec<Value> }

fn null_if_empty(s: &Option<String>) -> Value { s.as_deref().map(Value::from).unwrap_or(Value::Null) }

impl Team {
    /// Gives a thread to agent "to". The one holding it writes a handoff note first; then "to" gets the note and your
    /// question. fresh: in a new conversation of its own even if it has one in the thread. Returns at once.
    pub fn hand_over(&self, p: &Value) -> RpcResult {
        let p: TeamHandOverParams = params(p)?;
        let mut st = self.lock();
        let tid = Self::thread_id(&st, &p.thread_id)?;
        let to = p.to.clone();
        let fresh = p.fresh == Some(true);
        let t = st.threads.get(&tid).unwrap();
        if t.get("handoff").truthy() { return Err(RpcError::of(-32044, CallFailure::HandOverUnderway, "a hand-over of this thread is already under way")); }
        if t.get("doneAt").truthy() { return Err(RpcError::of(-32045, CallFailure::ThreadDone, "the thread is done; reopen it first")); }
        let holder = t.get("holder").as_str().map(String::from);
        if holder.as_deref() == Some(to.as_str()) && !fresh { return Err(RpcError::of(-32046, CallProblem::new(CallFailure::AlreadyHolds).agent(&to), format!("{} holds it already", self.label(&to)))); }
        if holder.as_deref() == Some(to.as_str()) && !t.at(&["sessions", &to]).truthy() { return Err(RpcError::of(-32048, CallProblem::new(CallFailure::NoConversationYet).agent(&to), format!("{} has no conversation in this thread yet", self.label(&to)))); }
        self.hub(&to)?;
        let q = clip_str(p.question.as_deref().unwrap_or(""), 2000);
        let Some(dir) = self.place_for(t, &to, p.cwd.as_deref()) else { return Err(self.needs_folder(&to)) };
        let t = st.threads.get_mut(&tid).unwrap();
        t.set("error", Value::Null);
        self.touched(t);
        // a hand-over its holder asked for in the turn it is in gives way to yours
        t.set("next", Value::Null);
        let extra = extra_blocks(p.images.as_deref().unwrap_or(&[]), p.attachments.as_deref().unwrap_or(&[]));
        let from = self.move_to(t, &to, &q, fresh, false, &extra.seen);
        match from {
            Some(from) => {
                let mut h = obj! { "from" => from.as_str(), "to" => to.as_str(), "question" => q.as_str(), "startedAt" => rt::now_ms(), "cwd" => dir.as_str() };
                if fresh { h.set("fresh", true); }
                t.set("handoff", h.clone());
                if extra.blocks.is_empty() { st.carry.remove(&tid); } else { st.carry.insert(tid.clone(), extra.blocks); }
                self.changed(&mut st, Some(&tid));
                let team = self.clone();
                let id = tid.clone();
                rt::spawn("team-handover", move || team.run_hand_over(&id, h));
            }
            None => {
                self.changed(&mut st, Some(&tid));
                self.give_later(&tid, &to, &dir, Give { note: None, from: None, question: q, fresh: false, auto: false, extra: extra.blocks });
            }
        }
        self.thread_result(&st, &tid)
    }

    /// Stops a hand-over while the note is being written: the agent's turn is cancelled and it keeps the thread.
    pub fn cancel_hand_over(&self, p: &Value) -> RpcResult {
        let p: TeamThreadParams = params(p)?;
        let mut st = self.lock();
        let tid = Self::thread_id(&st, &p.thread_id)?;
        let t = st.threads.get(&tid).unwrap();
        if !t.get("handoff").truthy() { return self.thread_result(&st, &tid); }
        let from_sid = t.at(&["sessions", t.at(&["handoff", "from"]).str_or_empty()]).to_js_string();
        self.fail(&mut st, &tid, "You stopped the hand-over.", false);
        self.changed(&mut st, Some(&tid));
        let result = self.thread_result(&st, &tid);
        drop(st);
        // the note request comes out of the queue it waits in, or the turn writing the note stops
        self.asker.abort(&from_sid, "You stopped the hand-over.");
        result
    }

    pub(crate) fn needs_folder(&self, agent: &str) -> RpcError {
        RpcError::of(-32047, CallProblem::new(CallFailure::NeedsFolder).agent(agent), format!("{} works on another computer: say which folder there has this project", self.label(agent)))
    }

    /// The note, then the hand-over (on a thread of its own).
    fn run_hand_over(&self, tid: &str, h: Value) {
        let (from, to) = (s(&h, "from").to_string(), s(&h, "to").to_string());
        let same_computer = !self.remote(&from) && !self.remote(&to);
        let (sid, cwd) = {
            let st = self.lock();
            let Some(t) = st.threads.get(tid) else { return };
            (t.at(&["sessions", &from]).to_js_string(), t.at(&["cwds", &from]).as_str().map(String::from))
        };
        let req = note_request(&self.label(&to), s(&h, "question"), same_computer, from == to);
        let note = self.ask(&from, &sid, &req, self.note_timeout_ms, cwd.as_deref());
        let mut st = self.lock();
        let still = st.threads.get(tid).is_some_and(|t| t.get("handoff") == &h);
        let note = match note {
            Err(e) => {
                if still {
                    self.fail(&mut st, tid, &format!("{} could not write its handoff note: {}", self.label(&from), e), false);
                    self.changed(&mut st, Some(tid));
                }
                return;
            }
            Ok(n) => n,
        };
        if !still { return; }   // stopped meanwhile
        let note = { let n = clip_str(&note, MAX_TEXT); if n.is_empty() { format!("({} wrote no note.)", self.label(&from)) } else { n } };
        let t = st.threads.get_mut(tid).unwrap();
        Self::entry(t, "agent", obj! { "agent" => from.as_str(), "text" => note.as_str(), "note" => true, "work" => Value::Null });
        t.set("handoff", Value::Null);
        let extra = st.carry.remove(tid).unwrap_or_default();
        self.changed(&mut st, Some(tid));
        drop(st);
        let g = Give { note: Some(note), from: Some(from), question: s(&h, "question").to_string(), fresh: h.get("fresh").truthy(), auto: false, extra };
        if let Err(e) = self.give(tid, &to, s(&h, "cwd"), g) { self.fail_give(tid, &e); }
    }

    /// give() on a thread of its own; a failure fails the hand-over back.
    pub(crate) fn give_later(&self, tid: &str, to: &str, dir: &str, g: Give) {
        let (team, tid, to, dir) = (self.clone(), tid.to_string(), to.to_string(), dir.to_string());
        rt::spawn("team-give", move || { if let Err(e) = team.give(&tid, &to, &dir, g) { team.fail_give(&tid, &e); } });
    }

    /// "to" takes the thread: its own conversation in it carries on, or a new one starts with the note.
    pub(crate) fn give(&self, tid: &str, to: &str, dir: &str, g: Give) -> Result<(), String> {
        let h = self.hub(to).map_err(|e| e.message)?;
        let (back, inherited_ws) = {
            let st = self.lock();
            let t = st.threads.get(tid);
            let back = t.is_some_and(|t| t.at(&["sessions", to]).truthy()) && !g.fresh;
            let ws = t.and_then(|t| {
                let stored = t.get("workspace");
                if stored.is_object() { return Some(stored.clone()); }
                // Fallback for threads started before workspace was recorded on the thread: inspect the source session.
                let from_id = g.from.as_deref().or_else(|| t.get("holder").as_str());
                let from_sid = from_id.and_then(|aid| t.at(&["sessions", aid]).as_str());
                let from_hub = from_id.and_then(|aid| self.hubs.get(aid));
                from_hub.zip(from_sid)
                    .and_then(|(fh, fsid)| fh.workspace_peers.as_ref().and_then(|wp| wp.session_workspace(fsid)))
                    .map(|w| crate::protocol::to_value(&w))
            });
            (back, ws)
        };
        if !back {
            let mut req = obj! { "cwd" => dir, "teamThread" => true };
            if let Some(ref ws) = inherited_ws { req.set("workspace", ws.clone()); }
            let r = h.new_session(Some(&self.client), req).map_err(|e| e.message)?;
            let sid = r.get("sessionId").to_js_string();
            let mut st = self.lock();
            let mut learn = None;
            if let Some(t) = st.threads.get_mut(tid) {
                // the conversation it moves on from stays in the thread (and in the list, marked) as an earlier one
                let old = t.at(&["sessions", to]).clone();
                if old.truthy() {
                    let r = obj! { "agent" => to, "sessionId" => old, "cwd" => t.at(&["cwds", to]).clone(), "until" => rt::now_ms() };
                    match t.get_mut("retired").and_then(Value::as_array_mut) { Some(a) => a.push(r), None => t.set("retired", vec![r]) }
                }
                t.get_mut("sessions").map(|m| m.set(to, sid.as_str()));
                let stored_dir = inherited_ws.as_ref().and_then(|w| w.get("root").as_str()).unwrap_or(dir);
                t.get_mut("cwds").map(|m| m.set(to, stored_dir));
                if let Some(ref ws) = inherited_ws && !t.get("workspace").is_object() {
                    t.set("workspace", ws.clone());
                }
                if inherited_ws.is_none() {
                    if let Some(f) = &g.from { if let Some(fd) = t.at(&["cwds", f]).as_str().filter(|d| !d.is_empty()) { learn = Some((f.clone(), fd.to_string())); } }
                }
            }
            st.by_session.insert(key(to, &sid), tid.to_string());
            if let Some((f, fd)) = learn { self.places.learn(&self.hubs, &f, &fd, to, dir); }
            drop(st);
            h.unwatch(&sid, &self.client);
        }
        let sid = {
            let mut st = self.lock();
            let Some(t) = st.threads.get_mut(tid) else { return Ok(()) };
            t.set("step", if g.question.is_empty() { "Picking up".to_string() } else { first_line(&g.question, 80) });
            t.set("undo", Value::Null);
            t.at(&["sessions", to]).to_js_string()
        };
        let same_computer = g.from.as_ref().is_none_or(|f| !self.remote(f) && !h.remote);
        // a conversation that is open now has the tools only if it was opened with them; one that is not opens with them
        let tools = h.extensions.as_ref().is_some_and(|e| e.names(&h.id, &sid).iter().any(|n| n == TEAM_SERVER)
            && (!h.session_view(&sid).is_some_and(|v| v.loaded) || e.serves(&h.id, &sid, TEAM_SERVER)));
        let mut st = self.lock();
        let Some(t) = st.threads.get(tid) else { return Ok(()) };
        let from_label = g.from.as_deref().map(|f| self.label(f));
        let text = packet(&Packet {
            title: s(t, "title"), from: from_label.as_deref(), note: g.note.as_deref(), question: &g.question, back, same_computer,
            self_: g.from.as_deref() == Some(to), auto: g.auto, tools,
        });
        let text = [standing_text(st.standing.get(to).as_str()), text].into_iter().filter(|x| !x.is_empty()).collect::<Vec<_>>().join("\n\n");
        let mut blocks = vec![obj! { "type" => "text", "text" => text }];
        blocks.extend(g.extra);
        self.prompt(&st, tid, to, blocks);
        self.changed(&mut st, Some(tid));
        Ok(())
    }

    /// Who holds the thread now, for a hand-over (yours or an agent's): the thread's timeline and lanes follow it.
    /// Returns who held it.
    pub(crate) fn move_to(&self, t: &mut Value, to: &str, question: &str, fresh: bool, auto: bool, seen: &Value) -> Option<String> {
        let from = t.get("holder").as_str().map(String::from);
        // what a hand-over that does not happen puts back
        t.set("undo", obj! { "holder" => t.get("holder").clone(), "from" => t.get("from").clone(), "heldSince" => t.get("heldSince").clone(), "borrowedFrom" => t.get("borrowedFrom").clone() });
        let mut e = obj! { "from" => null_if_empty(&from), "to" => to, "question" => question };
        if fresh { e.set("fresh", true); }
        if auto { e.set("auto", true); }
        if let Some(m) = seen.as_object() { e.obj_mut().extend(m); }
        Self::entry(t, "handoff", e);
        if !t.get("participants").items().iter().any(|p| p.as_str() == Some(to)) {
            match t.get_mut("participants").and_then(Value::as_array_mut) { Some(a) => a.push(to.into()), None => t.set("participants", arr![to]) }
        }
        t.set("from", null_if_empty(&from));
        t.set("holder", to);
        t.set("heldSince", rt::now_ms());
        t.set("waiting", Value::Null);
        // back home: no longer borrowed; otherwise it stays borrowed from where it started. The agents' own passing is
        // the work's flow, nothing you borrowed.
        if auto { t.set("borrowedFrom", Value::Null); }
        else if let Some(f) = &from {
            let home = t.get("borrowedFrom").as_str().map(String::from).unwrap_or_else(|| f.clone());
            t.set("borrowedFrom", if to == home { Value::Null } else { Value::from(home) });
        }
        from
    }

    /// You did something in the thread: the automatic hand-overs count from zero again, and you drive it.
    pub(crate) fn touched(&self, t: &mut Value) {
        t.set("auto", 0);
        t.set("unattended", false);
        t.set("waiting", Value::Null);
        if t.get("approval").truthy() {
            let text = format!("The hand-over to {} that waited for you is dropped.", self.label(t.at(&["approval", "to"]).str_or_empty()));
            Self::entry(t, "event", obj! { "agent" => Value::Null, "text" => text });
            t.set("approval", Value::Null);
        }
    }

    pub(crate) fn fail_give(&self, tid: &str, e: &str) {
        let mut st = self.lock();
        let Some(t) = st.threads.get(tid) else { return };
        let why = format!("{} could not take it over: {}", self.label(s(t, "holder")), e);
        self.fail(&mut st, tid, &why, false);
        // nobody drives it: the agent it stays with waits for you
        let t = st.threads.get_mut(tid).unwrap();
        if t.get("unattended").truthy() && t.get("holder").truthy() {
            let w = obj! { "agent" => t.get("holder").clone(), "at" => rt::now_ms() };
            t.set("waiting", w);
        }
        self.changed(&mut st, Some(tid));
    }

    /// A hand-over that did not happen: the thread goes back to the agent it came from (or to nobody), with why.
    pub(crate) fn fail(&self, st: &mut TeamState, tid: &str, why: &str, quiet: bool) {
        st.carry.remove(tid);
        if let Some(t) = st.threads.get_mut(tid) { self.fail_thread(t, why, quiet); }
    }

    pub(crate) fn fail_thread(&self, t: &mut Value, why: &str, quiet: bool) {
        let undo = t.get("undo").clone();
        if let Some(u) = undo.as_object() { for (k, v) in u.iter() { t.set(k.clone(), v.clone()); } }
        else {
            let mut holder = t.at(&["handoff", "from"]).clone();
            if holder.is_null() { holder = t.get("from").clone(); }
            t.set("holder", holder);
            t.set("from", Value::Null);
            t.set("heldSince", rt::now_ms());
            if t.get("borrowedFrom") == t.get("holder") { t.set("borrowedFrom", Value::Null); }
        }
        t.set("undo", Value::Null);
        t.set("handoff", Value::Null);
        t.set("error", obj! { "text" => why, "at" => rt::now_ms() });
        if !quiet { self.log(format!("team: {}", why)); }
        Self::entry(t, "event", obj! { "agent" => Value::Null, "text" => why, "error" => true });
    }

    // ------------------------------------------------------------------ folders

    /// Where "to" works on this thread: its folder in it, the one you name, the same folder on the same computer, or one
    /// learned from an earlier hand-over between these computers (None: ask).
    pub(crate) fn place_for(&self, t: &Value, to: &str, cwd: Option<&str>) -> Option<String> {
        if t.at(&["cwds", to]).truthy() { return Some(t.at(&["cwds", to]).to_js_string()); }
        if let Some(c) = cwd.filter(|c| !c.is_empty()) { return Some(c.to_string()); }
        let from = t.get("holder").as_str().or_else(|| t.get("participants").idx(0).as_str()).map(String::from);
        let dir = from.as_ref().and_then(|f| t.at(&["cwds", f]).as_str().filter(|d| !d.is_empty()).map(String::from));
        let Some(dir) = dir else { return self.hubs.get(to).map(|h| h.home.clone()) };
        self.places.find(&self.hubs, &from.unwrap(), &dir, to)
    }
}
