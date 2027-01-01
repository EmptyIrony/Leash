//! What the hubs report, and where it leaves a task: a turn starts (working), asks (waiting on the user), ends (ready for
//! review, failed, stopped), its agent goes away. A turn under way is read every so often for its latest line, never per
//! chunk.

use super::outputs::{FileScope, Tools};
use super::state::{wait, MAX_SPANS};
use super::tasks::agent_was_gone;
use super::{Projects, St};
use crate::handoff::words::{clip_str, first_line, key, typed, TurnReader, MAX_TEXT};
use crate::hub::{Hub, HubEvent, SessionView};
use crate::json::Value;
use crate::protocol::*;
use crate::rt;
use std::sync::Arc;

/// A task's turn under way, read up to `seq`.
#[derive(Clone, Debug, Default)]
pub struct Live {
    pub start: u64,
    turn_seq: u64,
    seq: u64,
    reader: TurnReader,
    pub tools: Tools,
    /// its plan's current item
    plan: Option<String>,
    /// its latest tool's title or line of text
    line: String,
    text: String,
}

const STEP_LEN: usize = 120;

impl Live {
    fn new(v: &SessionView) -> Live { Live { start: v.turn_start, turn_seq: v.turn_seq, seq: v.turn_seq, ..Default::default() } }

    fn take(&mut self, u: &Value) {
        self.reader.take(u);
        self.tools.take(u);
        if u.at(&["_meta", "leash", "subagent"]).truthy() { return; }
        match u.get("sessionUpdate").as_str() {
            Some("plan") => {
                self.plan = u.get("entries").items().iter().find(|e| e.get("status").as_str() == Some("in_progress")).map(|e| first_line(e.get("content").str_or_empty(), STEP_LEN)).filter(|s| !s.is_empty());
            }
            Some("tool_call" | "tool_call_update") => {
                if let Some(t) = u.get("title").as_str().filter(|t| !t.trim().is_empty()) { self.line = first_line(t, STEP_LEN); }
                self.text.clear();
            }
            Some("agent_message_chunk") => {
                if let Some(t) = u.at(&["content", "text"]).as_str() { self.text.push_str(t); }
                if let Some(l) = self.text.lines().rev().map(str::trim).find(|l| !l.is_empty()) { self.line = clip_str(l, STEP_LEN); }
                // only its last line matters
                if self.text.len() > 4000 { if let Some(i) = self.text.rfind('\n') { self.text = self.text.split_off(i); } }
            }
            _ => {}
        }
    }
    fn step(&self) -> &str { self.plan.as_deref().unwrap_or(&self.line) }
}

/// A message the user typed in this conversation is among these.
fn user_spoke(events: &[(u64, Arc<Value>)]) -> bool { events.iter().any(|(_, u)| u.get("sessionUpdate").as_str() == Some("user_message_chunk") && typed(u)) }

impl Projects {
    pub(super) fn on_event(&self, h: &Hub, e: &HubEvent) {
        match e {
            HubEvent::Turn(v) => self.on_turn(h, v),
            HubEvent::TurnEnd(v) => self.on_turn_end(h, v),
            HubEvent::Attention(m) => self.on_request(h, m),
            HubEvent::Resolved { session_id, key, answered } => self.on_resolved(h, session_id, key, *answered),
            HubEvent::Context { session_id, used, size } => {
                let mut st = self.lock();
                if let Some((pid, None)) = Self::whose(&st, h, session_id) {
                    let Some(c) = st.project_mut(&pid).map(|p| &mut p.coordinator).filter(|c| c.session_id.as_deref() == Some(session_id)) else { return };
                    c.context_used = Some(*used);
                    c.context_size = Some(*size);
                    self.changed(&mut st);
                }
            }
            HubEvent::Agent(state) => self.on_agent(h, state),
            HubEvent::Forked { from, to, undo } => self.on_forked(h, from, to, *undo),
            HubEvent::Compacted { session_id } | HubEvent::Rewound { session_id } => self.on_context_cut(h, session_id),
            HubEvent::Mode { session_id, by_user } => self.on_mode(h, session_id, *by_user),
            HubEvent::Created(_) => {}
        }
    }

    pub(super) fn whose(st: &St, h: &Hub, sid: &str) -> Option<(String, Option<String>)> { st.by_session.get(&key(&h.id, sid)).cloned() }

    /// The task whose present conversation this is.
    fn task_of(st: &St, h: &Hub, sid: &str) -> Option<(String, String)> {
        let (pid, tid) = Self::whose(st, h, sid)?;
        let tid = tid?;
        (st.project(&pid)?.task(&tid)?.task.session_id.as_deref() == Some(sid)).then_some((pid, tid))
    }

    fn on_turn(&self, h: &Hub, v: &SessionView) {
        let mut st = self.lock();
        let Some((pid, tid)) = Self::whose(&st, h, &v.session_id) else { return };
        match tid {
            None if v.running => {
                let events = h.events_after(&v.session_id, v.turn_seq);
                let Some(c) = st.project_mut(&pid).map(|p| &mut p.coordinator).filter(|c| c.session_id.as_deref() == Some(&v.session_id)) else { return };
                if c.turn != v.turn_start {
                    c.turn = v.turn_start;
                    c.used = true;
                    let spoke = user_spoke(&events);
                    c.by_user = spoke || std::mem::take(&mut c.goal_sent);
                    if spoke { self.stepped_in(&mut st, &pid); }
                }
            }
            Some(_) if v.running => if let Some((pid, tid)) = Self::task_of(&st, h, &v.session_id) { self.open_turn(&mut st, h, &pid, &tid, v); },
            _ => {}
        }
        self.show(&mut st);
    }

    pub(super) fn open_turn(&self, st: &mut St, h: &Hub, pid: &str, tid: &str, v: &SessionView) {
        let Some(p) = st.project_mut(pid) else { return };
        let Some(t) = p.task_mut(tid) else { return };
        // the same turn again (a subagent came or went), or one that is over by now
        if t.live.as_ref().is_some_and(|l| (l.start, l.turn_seq) == (v.turn_start, v.turn_seq)) || t.ended == (v.turn_start, v.turn_seq) || v.turn_start < t.ended.0 { return; }
        t.live = Some(Live::new(v));
        t.marked = false;
        t.by_user = std::mem::take(&mut t.user_sent);
        t.stand(ProjectTaskStatus::Working, None);
        t.task.spans.push(ProjectSpan { start: v.turn_start, end: None });
        if t.task.spans.len() > MAX_SPANS { t.task.spans.remove(0); }
        t.task.updated_at = rt::now_ms();
        p.batch = true;
        p.touch();
        self.read(st, h, pid, tid, u64::MAX);
        self.changed(st);
        self.watch_steps(st);
    }

    /// Reads on in a task's turn; what the user typed there meanwhile counts as theirs.
    fn read(&self, st: &mut St, h: &Hub, pid: &str, tid: &str, until: u64) {
        let Some(t) = st.task_mut(pid, tid) else { return };
        let (Some(l), Some(sid)) = (t.live.as_mut(), t.task.session_id.clone()) else { return };
        let mut events = h.events_after(&sid, l.seq);
        events.retain(|(s, _)| *s <= until);
        let spoke = user_spoke(&events);
        for (s, u) in &events { l.seq = *s; l.take(u); }
        let said = l.reader.take_you();
        if !l.step().is_empty() { t.task.step = l.step().to_string(); }
        let made = l.tools.drain();
        // "continue" is a button, not words
        if !said.is_empty() && !said.starts_with("<leash-continue>") { t.entry(ProjectEntryKind::You, |e| e.text = Some(clip_str(&said, MAX_TEXT))); }
        if !made.is_empty() {
            let scope = st.project(pid).and_then(|p| p.task(tid).map(|t| FileScope::for_task(&self.hubs, &self.places, &st.projects, p, t, false)));
            if let (Some(scope), Some(t)) = (scope, st.task_mut(pid, tid)) {
                for m in made { t.produced_in(m, &scope); }
            }
        }
        if spoke {
            if let Some(t) = st.task_mut(pid, tid) { t.by_user = true; }
            self.stepped_in(st, pid);
        }
    }

    /// While turns run: their latest line, every so often.
    fn watch_steps(&self, st: &mut St) {
        if st.step_timer.is_some() { return; }
        let w = self.downgrade();
        st.step_timer = Some(rt::set_timeout(self.timing.step_ms, move || {
            let Some(me) = w.upgrade() else { return };
            let mut st = me.lock();
            st.step_timer = None;
            let live: Vec<(String, String, String)> = st.projects.iter().flat_map(|p| p.tasks.iter().filter(|t| t.live.is_some()).map(|t| (p.id.clone(), t.task.id.clone(), t.task.agent.clone()))).collect();
            if live.is_empty() { return; }
            for (pid, tid, agent) in live { if let Some(h) = me.hubs.get(&agent) { me.read(&mut st, h, &pid, &tid, u64::MAX); } }
            me.show(&mut st);
            me.watch_steps(&mut st);
        }));
    }

    fn on_turn_end(&self, h: &Hub, v: &SessionView) {
        let asked = self.asker.get(h, &v.session_id);
        self.turn_ended(h, v, asked.as_ref().is_some_and(|a| !a.waits_behind(v)));
        if let Some(a) = asked { a.on_end(v); }
    }

    fn turn_ended(&self, h: &Hub, v: &SessionView, is_note: bool) {
        let mut st = self.lock();
        let Some((pid, tid)) = Self::whose(&st, h, &v.session_id) else { return };
        if tid.is_none() { return self.coordinator_ended(&mut st, h, v, &pid); }
        let Some((pid, tid)) = Self::task_of(&st, h, &v.session_id) else { return };
        if st.task_mut(&pid, &tid).is_some_and(|t| t.live.as_ref().is_none_or(|l| l.start < v.turn_start)) { self.open_turn(&mut st, h, &pid, &tid, v); }
        let Some(l) = st.task_mut(&pid, &tid).and_then(|t| t.live.as_ref()) else { return };
        if l.start != v.turn_start { return; }   // the next one is under way already
        self.read(&mut st, h, &pid, &tid, v.last_seq);
        let archived = st.project(&pid).is_none_or(|p| p.archived());
        let Some(t) = st.task_mut(&pid, &tid) else { return };
        let l = t.live.take().expect("checked above");
        t.ended = (v.turn_start, v.turn_seq);
        let end = v.turn_ended_at.unwrap_or_else(rt::now_ms);
        let ms = end.saturating_sub(v.turn_start);
        if let Some(s) = t.task.spans.last_mut().filter(|s| s.end.is_none()) { s.end = Some(end); }
        t.task.stats.turns += 1;
        t.task.stats.tools += l.reader.tools as u64;
        t.task.stats.active_ms += ms;
        let reply = l.reader.reply().to_string();
        // the note for another agent is no answer (handoff.rs has it)
        if is_note { return self.changed(&mut st); }
        if !reply.is_empty() {
            let agent = t.task.agent.clone();
            t.entry(ProjectEntryKind::Agent, |e| { e.agent = Some(agent); e.text = Some(clip_str(&reply, MAX_TEXT)); e.work = Some(BoardWork { ms, tools: l.reader.tools as u64 }); });
            t.task.step = first_line(&reply, STEP_LEN);
            if !(t.marked && t.summed_up) { t.task.summary = Some(clip_str(&reply, 320)); t.summed_up = false; }
        }
        let stop = v.last_stop_reason.clone().unwrap_or_default();
        self.look_at_git(&pid, t, l.tools.commit_unseen());
        let t = st.task_mut(&pid, &tid).expect("looked up above");
        if t.marked { return self.settled(&mut st, &pid, &tid, false, false); }
        // a message that waited in the queue goes on in a turn of its own
        if h.session_view(&v.session_id).is_some_and(|now| now.running) { return self.changed(&mut st); }
        let mut own = false;
        match stop.as_str() {
            "cancelled" => {
                own = true;
                // a stopped hand-over has said so already
                if t.task.wait.as_ref().is_none_or(|w| w.reason != ProjectWaitReason::Stopped) { t.stand_noted(ProjectTaskStatus::WaitingOnYou, wait(ProjectWaitReason::Stopped, None)); }
            }
            "agent_exited" => t.stand_noted(ProjectTaskStatus::WaitingOnYou, wait(ProjectWaitReason::AgentDown, None)),
            "error" if v.agent_gone => t.stand_noted(ProjectTaskStatus::WaitingOnYou, wait(ProjectWaitReason::AgentDown, None)),
            "error" => t.stand_noted(ProjectTaskStatus::WaitingOnYou, wait(ProjectWaitReason::Failed, v.error.as_deref().map(|e| clip_str(e, 600)))),
            "refusal" => t.stand_noted(ProjectTaskStatus::WaitingOnYou, wait(ProjectWaitReason::Failed, None)),
            _ => t.stand(ProjectTaskStatus::ReadyForReview, None),
        }
        let by_user = t.by_user;
        self.settled(&mut st, &pid, &tid, !own && !archived, !own && !by_user);
    }

    fn coordinator_ended(&self, st: &mut St, h: &Hub, v: &SessionView, pid: &str) {
        let events = h.events_after(&v.session_id, v.turn_seq);
        let events: Vec<_> = events.into_iter().filter(|(s, _)| *s <= v.last_seq).collect();
        let Some(p) = st.project_mut(pid).filter(|p| p.coordinator.session_id.as_deref() == Some(&v.session_id)) else { return };
        let mut r = TurnReader::default();
        for (_, u) in &events { r.take(u); }
        let step = first_line(r.reply(), 160);
        if !step.is_empty() { p.coordinator.step = step; }
        p.touch();
        // said into the turn while it ran
        if !p.coordinator.by_user && user_spoke(&events) { p.coordinator.by_user = true; self.stepped_in(st, pid); }
        self.wake_soon(st, pid);
        self.changed(st);
    }

    // ------------------------------------------------------------------ requests

    fn on_request(&self, h: &Hub, m: &Value) {
        let mut st = self.lock();
        let sid = m.get("sessionId").str_or_empty();
        if let Some((pid, tid)) = Self::task_of(&st, h, sid) { self.ask_user(&mut st, h, sid, &pid, &tid); }
        else if Self::whose(&st, h, sid).is_some() { self.show(&mut st); }
    }

    /// The oldest request that waits in a task's conversation, if there is one.
    fn ask_user(&self, st: &mut St, h: &Hub, sid: &str, pid: &str, tid: &str) -> bool {
        // asked of the hub: it may have been answered by now
        let Some(r) = h.pending_of(sid).into_iter().next() else { return false };
        let Some(p) = st.project_mut(pid) else { return false };
        let Some(t) = p.task_mut(tid) else { return false };
        let question = r.method == RequestMethod::Elicitation;
        let what = if question { r.params.get("message") } else { r.params.at(&["toolCall", "title"]) };
        t.stand(ProjectTaskStatus::WaitingOnYou, Some(ProjectTaskWait {
            reason: if question { ProjectWaitReason::Question } else { ProjectWaitReason::Permission }, at: r.created_at, request_key: Some(r.key),
            detail: what.as_str().map(|w| clip_str(w, 400)).filter(|w| !w.is_empty()),
        }));
        t.task.updated_at = rt::now_ms();
        p.touch();
        self.changed(st);
        true
    }

    fn on_resolved(&self, h: &Hub, sid: &str, key: &str, answered: bool) {
        let mut st = self.lock();
        let Some((pid, tid)) = Self::task_of(&st, h, sid) else { if Self::whose(&st, h, sid).is_some() { self.show(&mut st); } return };
        if st.task_mut(&pid, &tid).is_none_or(|t| t.task.wait.as_ref().and_then(|w| w.request_key.as_deref()) != Some(key)) { return; }
        if self.ask_user(&mut st, h, sid, &pid, &tid) { return; }
        // withdrawn with its turn: the turn's end says what became of it
        if !answered && !h.is_busy(sid) { return; }
        let Some(p) = st.project_mut(&pid) else { return };
        if let Some(t) = p.task_mut(&tid) { t.stand(ProjectTaskStatus::Working, None); }
        p.touch();
        self.changed(&mut st);
    }

    // ------------------------------------------------------------------ agents and forks

    fn on_agent(&self, h: &Hub, state: &str) {
        let mut st = self.lock();
        self.show(&mut st);
        if state != "ready" { return; }
        // what waited for it: coordinators that never had a conversation, and news
        let ids: Vec<(String, bool)> = st.projects.iter().filter(|p| p.agent == h.id && !p.archived()).map(|p| (p.id.clone(), p.coordinator.session_id.is_none())).collect();
        for (id, start) in ids {
            if start { self.start_coordinator(&mut st, &id); }
            self.wake_soon(&mut st, &id);
        }
    }

    /// Compaction or in-place rewind may have dropped newer notes from the coordinator's conversation history,
    /// leaving only what is frozen in its system prompt.
    fn on_context_cut(&self, h: &Hub, sid: &str) {
        let mut st = self.lock();
        let Some((pid, None)) = Self::whose(&st, h, sid) else { return };
        let Some(p) = st.project_mut(&pid).filter(|p| p.coordinator.session_id.as_deref() == Some(sid)) else { return };
        let c = &mut p.coordinator;
        c.context_gen += 1;
        c.inflight_notes = None;
        c.seen_notes_revision = c.prompt_notes_revision;
        self.save_soon(&mut st);
    }

    /// An undo that needed a new conversation: it takes the old one's place.
    fn on_forked(&self, h: &Hub, from: &str, to: &str, undo: bool) {
        if !undo { return; }
        let bound = h.extensions.as_ref().and_then(|e| e.binding(&h.id, to, super::PROJECT_SERVER));
        let mut st = self.lock();
        let Some((pid, tid)) = Self::whose(&st, h, from) else { return };
        let Some(p) = st.project_mut(&pid) else { return };
        let now = rt::now_ms();
        match &tid {
            None => {
                let c = &mut p.coordinator;
                if c.session_id.as_deref() != Some(from) { return; }
                c.earlier.push(ProjectPastSession { agent: h.id.clone(), session_id: from.to_string(), since: c.since, until: now });
                c.session_id = Some(to.to_string());
                c.since = now;
                if let Some(b) = bound.as_ref().filter(|b| b.get("notes").is_string()) {
                    c.prompt_notes = Some(b.get("notes").str_or_empty().to_string());
                    c.prompt_notes_revision = b.get("notesRevision").as_u64();
                }
                c.context_gen += 1;
                c.inflight_notes = None;
                c.seen_notes_revision = c.prompt_notes_revision;
                h.mark_project(from, None);
            }
            Some(tid) => {
                let Some(t) = p.task_mut(tid).filter(|t| t.task.session_id.as_deref() == Some(from)) else { return };
                // the new one is a copy of it, mode and all
                let follow = t.follow.clone();
                self.leave_conversation(t);
                t.follow = follow;
                t.task.session_id = Some(to.to_string());
                t.since = now;
            }
        }
        st.by_session.insert(key(&h.id, to), (pid, tid));
        self.changed(&mut st);
    }
}

/// As a task's own error does it: an answer the caller of a hub got.
pub(super) fn reason_of(e: &crate::acp::RpcError) -> ProjectWaitReason { if agent_was_gone(e) { ProjectWaitReason::AgentDown } else { ProjectWaitReason::Failed } }
