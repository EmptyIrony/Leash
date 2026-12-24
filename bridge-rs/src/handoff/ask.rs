//! A question the bridge puts to a conversation (a handoff note): the prompt goes out as the bridge's stand-in client,
//! and the text of the turn that took it is the answer. A busy conversation gets it after its turn, or into it.

use super::words::turn_summary;
use crate::client::ClientRef;
use crate::hub::{Hub, SessionView};
use crate::rt::{self, Deferred, TimerId};
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

/// One such question.
pub struct Asked {
    pub hub: Hub,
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
    pub fn abort(&self, why: &str) {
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
            rt::spawn("ask-cancel", move || { let _ = h.handle_call(Some(&c), "session/cancel", obj! { "sessionId" => sid.as_str() }); });
        }
        self.ended.resolve(Err(why.to_string()));
    }

    /// The turn that ended in `v` was the one before it: the question still waits in the queue.
    pub fn waits_behind(&self, v: &SessionView) -> bool {
        self.inner.lock().unwrap().item_id.as_ref().is_some_and(|id| v.queue_ids.contains(id))
    }

    /// A turn of its conversation ended.
    pub fn on_end(self: &Arc<Self>, v: &SessionView) {
        let mut i = self.inner.lock().unwrap();
        if i.aborted.is_some() || self.ended.is_done() { return; }
        if !i.returned { i.early.push(v.clone()); return; }
        if let Some(id) = i.item_id.clone().filter(|id| v.queue_ids.contains(id)) {
            drop(i);
            // the turn before ours ended and ours goes out right after it, unless that turn was stopped and kept the
            // queue (a plain Stop): then ours never goes
            let a = self.clone();
            rt::spawn("ask-check", move || {
                if a.live_waiting(&id).is_some_and(|v| !v.running) { a.abort("its conversation was stopped before the note"); }
            });
            return;
        }
        if let Some(t) = i.timer.take() { rt::clear_timer(t); }
        drop(i);
        self.ended.resolve(Ok(()));
    }
}

/// Who asks: a Team's or the projects' stand-in client, and what it is waiting for (sessionId -> the question).
pub struct Asker { client: ClientRef, asking: Mutex<HashMap<String, Arc<Asked>>> }

impl Asker {
    pub fn new(client: ClientRef) -> Self { Asker { client, asking: Mutex::new(HashMap::new()) } }

    pub fn get(&self, h: &Hub, sid: &str) -> Option<Arc<Asked>> { self.asking.lock().unwrap().get(sid).filter(|a| a.hub.same(h)).cloned() }
    pub fn is_asking(&self, sid: &str) -> bool { self.asking.lock().unwrap().contains_key(sid) }
    /// Takes back what it waits for in that conversation, if anything.
    pub fn abort(&self, sid: &str, why: &str) {
        let asked = self.asking.lock().unwrap().get(sid).cloned();
        if let Some(a) = asked { a.abort(why); }
    }

    /// Asks a conversation something and returns its answer: the text after its last tool call in the turn that took the
    /// question. A busy conversation gets it after its turn (or into it, where the agent takes steering).
    pub fn ask(&self, h: &Hub, sid: &str, text: &str, timeout_ms: u64, cwd: Option<&str>) -> Result<String, String> {
        let asked = Arc::new(Asked { hub: h.clone(), sid: sid.to_string(), client: self.client.clone(), inner: Mutex::new(Inner::default()), ended: Deferred::new() });
        self.asking.lock().unwrap().insert(sid.to_string(), asked.clone());
        let r = self.ask_with(h, &asked, text, timeout_ms, cwd);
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
}
