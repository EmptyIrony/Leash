//! What the Team puts into a conversation: prompts from the thread (your words, a hand-over) and the question for a
//! handoff note (handoff/ask.rs). Also what a turn's end adds to the thread.

use super::util::*;
use super::Team;
use crate::handoff::Asked;
use crate::hub::{Hub, SessionView};
use crate::json::Value;
use crate::rt;
use std::sync::Arc;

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
        self.asker.ask(&h, sid, text, timeout_ms, cwd)
    }

    /// A turn of a hub's conversation ended: the thread it belongs to hears of it, then a question waiting on it.
    pub(crate) fn on_turn_end(&self, h: &Hub, v: &SessionView) {
        let asked = self.asker.get(h, &v.session_id);
        self.turn_ended(h, v, asked.as_ref());
        if let Some(a) = asked { a.on_end(v); }
    }

    /// Each turn of a thread's conversation adds what you said there and the agent's answer to the thread.
    fn turn_ended(&self, h: &Hub, v: &SessionView, asked: Option<&Arc<Asked>>) {
        // the turn that answers the bridge's question is the note, not an entry (unless the question still waits
        // behind it)
        if asked.is_some_and(|a| !a.waits_behind(v)) { return; }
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
