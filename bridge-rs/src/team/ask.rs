//! Talking to a thread's agents: prompts into their conversations, the handoff-note question (whose answer is the
//! note, not a timeline entry), and what each turn of a thread's conversation adds to the thread.

use super::util::*;
use super::Team;
use crate::client::ClientRef;
use crate::hub::{Hub, SessionView};
use crate::json::Value;
use crate::rt::{self, Deferred, TimerId};
use std::sync::{Arc, Mutex};

/// A question the bridge put to a conversation (a handoff note): its answer is the text of the turn that took it.
pub(crate) struct Asked {
    hub: Hub,
    sid: String,
    client: ClientRef,
    inner: Mutex<Inner>,
    ended: Deferred<Result<(), String>>,
}

#[derive(Default)]
struct Inner {
    /// where it waits in the queue (a busy conversation gets it after its turn)
    item_id: Option<String>,
    sent: bool,
    aborted: Option<String>,
    /// the prompt call has come back (turn ends heard before that wait in `early`)
    returned: bool,
    early: Vec<SessionView>,
    timer: Option<TimerId>,
}

impl Asked {
    fn live_waiting(&self, id: &str) -> Option<SessionView> {
        self.hub.session_view(&self.sid).filter(|v| v.queue_ids.iter().any(|q| q == id))
    }

    /// Takes the question back: out of the queue it waits in, or by stopping the turn that has it.
    pub(crate) fn abort(&self, why: &str) {
        let (item, sent) = {
            let mut i = self.inner.lock().unwrap();
            if i.aborted.is_some() || self.ended.is_done() { i.aborted.get_or_insert_with(|| why.to_string()); return; }
            i.aborted = Some(why.to_string());
            if let Some(t) = i.timer.take() { rt::clear_timer(t); }
            (i.item_id.clone(), i.sent)
        };
        if let Some(id) = item.as_deref().filter(|id| self.live_waiting(id).is_some()) {
            let _ = self.hub.unqueue(&obj! { "sessionId" => self.sid.as_str(), "id" => id });
        } else if sent {
            let (h, c, sid) = (self.hub.clone(), self.client.clone(), self.sid.clone());
            rt::spawn("team-cancel", move || { let _ = h.handle_call(Some(&c), "session/cancel", obj! { "sessionId" => sid.as_str() }); });
        }
        self.ended.resolve(Err(why.to_string()));
    }

    /// A turn of its conversation ended.
    fn on_end(self: &Arc<Self>, v: &SessionView) {
        let mut i = self.inner.lock().unwrap();
        if i.aborted.is_some() || self.ended.is_done() { return; }
        if !i.returned { i.early.push(v.clone()); return; }
        if let Some(id) = i.item_id.clone().filter(|id| v.queue_ids.contains(id)) {
            drop(i);
            // the turn before ours ended and ours goes out right after it, unless that turn was stopped and kept the
            // queue (a plain Stop): then ours never goes
            let a = self.clone();
            rt::spawn("team-ask-check", move || {
                if a.live_waiting(&id).is_some_and(|v| !v.running) { a.abort("its conversation was stopped before the note"); }
            });
            return;
        }
        if let Some(t) = i.timer.take() { rt::clear_timer(t); }
        drop(i);
        self.ended.resolve(Ok(()));
    }
}

impl Team {
    /// A prompt from the thread into agent's conversation in it; the agent works on in the background.
    pub(crate) fn prompt(&self, st: &super::TeamState, tid: &str, agent: &str, blocks: Vec<Value>) {
        let Some(t) = st.threads.get(tid) else { return };
        let sid = t.at(&["sessions", agent]).to_js_string();
        let cwd = t.at(&["cwds", agent]).as_str().filter(|c| !c.is_empty()).map(String::from);
        let Some(h) = self.hubs.get(agent).cloned() else { return };
        let (team, tid, agent) = (self.clone(), tid.to_string(), agent.to_string());
        rt::spawn("team-prompt", move || {
            // as Node: the turn starts after the caller (who holds the lock) has saved and pushed the board, so the board
            // and the call's result show the thread not running yet, and a busy push follows
            drop(team.lock());
            let r = h.ensure_loaded(&sid, cwd.as_deref()).and_then(|_| h.prompt(Some(&team.client), obj! { "sessionId" => sid.as_str(), "prompt" => blocks }));
            let Err(e) = r else { return };
            let mut st = team.lock();
            let Some(t) = st.threads.get_mut(&tid) else { return };
            t.set("error", obj! { "text" => format!("{}: {}", team.label(&agent), e.message), "at" => rt::now_ms() });
            Self::entry(t, "event", obj! { "agent" => agent.as_str(), "text" => e.message.as_str(), "error" => true });
            team.changed(&mut st, Some(&tid));
        });
    }

    /// Asks agent's conversation something and returns its answer: the text after its last tool call in the turn that
    /// took the question. A busy conversation gets it after its turn (or into it, where the agent takes steering).
    pub(crate) fn ask(&self, agent: &str, sid: &str, text: &str, timeout_ms: u64, cwd: Option<&str>) -> Result<String, String> {
        let h = self.hub(agent).map_err(|e| e.message)?;
        let asked = Arc::new(Asked { hub: h.clone(), sid: sid.to_string(), client: self.client.clone(), inner: Mutex::new(Inner::default()), ended: Deferred::new() });
        self.asking.lock().unwrap().insert(sid.to_string(), asked.clone());
        let r = self.ask_with(&h, &asked, text, timeout_ms, cwd);
        // only ours: a newer question may have taken the place
        let mut a = self.asking.lock().unwrap();
        if a.get(sid).is_some_and(|x| Arc::ptr_eq(x, &asked)) { a.remove(sid); }
        r
    }

    fn ask_with(&self, h: &Hub, asked: &Arc<Asked>, text: &str, timeout_ms: u64, cwd: Option<&str>) -> Result<String, String> {
        let sid = asked.sid.as_str();
        h.ensure_loaded(sid, cwd).map_err(|e| e.message)?;
        {
            let w = Arc::downgrade(asked);
            let mins = (timeout_ms as f64 / 60000.0).round();
            let why = format!("it took longer than {} min", crate::json::fmt_number(mins));
            let mut i = asked.inner.lock().unwrap();
            if let Some(why) = &i.aborted { return Err(why.clone()); }
            i.timer = Some(rt::set_timeout(timeout_ms, move || { if let Some(a) = w.upgrade() { a.abort(&why); } }));
            i.sent = true;
        }
        let can_steer = { let st = h.lock(); h.steers(&st) };
        let mut req = obj! { "sessionId" => sid, "prompt" => arr![obj! { "type" => "text", "text" => text }] };
        if can_steer { req.set("steer", true); }
        let r = h.prompt(Some(&self.client), req);
        let r = match r {
            Ok(r) => r,
            // a prompt that failed never ran: nothing to stop
            Err(e) => { asked.inner.lock().unwrap().sent = false; asked.abort(&e.message); return Err(e.message); }
        };
        // a turn that ran answers with the agent's PromptResponse; otherwise the bridge says what it did (PromptHandling)
        let outcome = r.get("outcome").as_str();
        let queued = matches!(outcome, Some("queued" | "queuedToSteer"));
        let steered = outcome == Some("steered");
        let (early, aborted) = {
            let mut i = asked.inner.lock().unwrap();
            i.returned = true;
            if queued { i.item_id = r.get("id").as_str().map(String::from); }
            (std::mem::take(&mut i.early), i.aborted.is_some())
        };
        if queued {
            // stopped while the prompt was on its way: take it back now
            if aborted { if let Some(id) = r.get("id").as_str() { let _ = h.unqueue(&obj! { "sessionId" => sid, "id" => id }); } }
            // a turn that ended before ours was queued is not ours
            let id = r.get("id").to_js_string();
            for v in early.iter().filter(|v| v.queue_ids.contains(&id)) { asked.on_end(v); }
        } else if steered {
            for v in &early { asked.on_end(v); }
        } else {
            // the prompt ran its turn to the end: that was ours
            if let Some(t) = asked.inner.lock().unwrap().timer.take() { rt::clear_timer(t); }
            asked.ended.resolve(Ok(()));
        }
        asked.ended.wait()?;
        let v = h.session_view(sid).ok_or_else(|| "its conversation is gone".to_string())?;
        match v.last_stop_reason.as_deref() {
            Some("cancelled") => return Err("its turn was stopped".into()),
            Some("error") => return Err("its turn failed".into()),
            Some("agent_exited") => return Err("the agent exited".into()),
            _ => {}
        }
        Ok(turn_summary(&h.events_after(sid, v.turn_seq), v.turn_seq).reply)
    }

    /// A turn of a hub's conversation ended: the thread it belongs to hears of it, then a question waiting on it.
    pub(crate) fn on_turn_end(&self, h: &Hub, v: &SessionView) {
        let asked = self.asking.lock().unwrap().get(&v.session_id).filter(|a| a.hub.same(h)).cloned();
        self.turn_ended(h, v, asked.as_ref());
        if let Some(a) = asked { a.on_end(v); }
    }

    /// Each turn of a thread's conversation adds what you said there and the agent's answer to the thread.
    fn turn_ended(&self, h: &Hub, v: &SessionView, asked: Option<&Arc<Asked>>) {
        // the turn that answers the bridge's question is the note, not an entry (unless the question still waits
        // behind it)
        if let Some(a) = asked {
            let item = a.inner.lock().unwrap().item_id.clone();
            if !item.is_some_and(|id| v.queue_ids.contains(&id)) { return; }
        }
        let events = h.events_after(&v.session_id, v.turn_seq);
        let mut st = self.lock();
        let Some(tid) = st.by_session.get(&key(&h.id, &v.session_id)).cloned() else { return };
        let Some(t) = st.threads.get_mut(&tid) else { return };
        // an earlier conversation it moved on from is not the thread's any more
        if t.at(&["sessions", &h.id]).as_str() != Some(v.session_id.as_str()) { return; }
        let sum = turn_summary(&events, v.turn_seq);
        let stop = v.last_stop_reason.clone().unwrap_or_default();
        // what the thread sent itself is in it already (your words there, or a hand-over)
        if !sum.you.is_empty() { Self::entry(t, "you", obj! { "text" => clip_str(&sum.you, MAX_TEXT), "agent" => h.id.as_str() }); }
        if !sum.reply.is_empty() {
            let now = rt::now_ms();
            let start = if v.turn_start > 0 { v.turn_start } else { now };
            let ms = v.turn_ended_at.unwrap_or(now).saturating_sub(start);
            Self::entry(t, "agent", obj! { "agent" => h.id.as_str(), "text" => clip_str(&sum.reply, MAX_TEXT), "note" => false, "work" => obj! { "ms" => ms, "tools" => sum.tools } });
            if t.get("holder").as_str() == Some(h.id.as_str()) { t.set("step", first_line(&sum.reply, 80)); }
        }
        if stop == "cancelled" { Self::entry(t, "event", obj! { "agent" => h.id.as_str(), "text" => "stopped" }); }
        // you said something in its conversation itself: you drive it
        if !sum.you.is_empty() { self.touched(t); }
        let next = t.get("next").clone();
        t.set("next", Value::Null);
        if t.get("holder").as_str() == Some(h.id.as_str()) && !t.get("handoff").truthy() && !t.get("doneAt").truthy() {
            let normal = !["cancelled", "error", "agent_exited"].contains(&stop.as_str());
            if next.truthy() && normal { self.carry_out(&mut st, &tid, &h.id, &next); }
            else {
                let t = st.threads.get_mut(&tid).unwrap();
                if next.truthy() {
                    let text = if next.get("finish").truthy() { "Its turn did not end normally, so the thread stays open.".to_string() }
                        else { format!("Its turn did not end normally, so the hand-over to {} did not happen.", self.label(next.get("to").str_or_empty())) };
                    Self::entry(t, "event", obj! { "agent" => h.id.as_str(), "text" => text });
                }
                if t.get("unattended").truthy() && !t.get("approval").truthy() { t.set("waiting", obj! { "agent" => h.id.as_str(), "at" => rt::now_ms() }); }
            }
        }
        self.changed(&mut st, Some(&tid));
    }
}
