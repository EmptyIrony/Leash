//! A task's life from the project's side: its conversation is made in the background and gets the brief, the user and the
//! coordinator say things to it, stop it, or put it where they want it.

use super::state::{wait, Follow, ProjRec, TaskRec, Tree};
use super::{moving, no_task, words, Notice, Projects, St};
use crate::acp::{RpcError, RpcResult};
use crate::handoff::words::{clip_str, MAX_TEXT};
use crate::hub::projectnotes::wrap;
use crate::hub::Hub;
use crate::json::Value;
use crate::protocol::*;
use crate::rt;

/// Something said to a task from the project.
#[derive(Clone)]
pub struct Say { pub by: ProjectAuthor, pub text: String, pub extra: Vec<Value> }

impl Say {
    fn kind(&self) -> ProjectNoteKind { if self.by == ProjectAuthor::You { ProjectNoteKind::Reply } else { ProjectNoteKind::Message } }
    fn from(&self) -> &'static str {
        if self.by == ProjectAuthor::You { "The user says this to you from the project in Leash." } else { "The project's coordinator says this to you." }
    }
}

pub struct NewTask { pub title: String, pub brief: String, pub agent: String, pub cwd: String, pub id: String, pub tree: Option<(Tree, ProjectWorktree)>, pub workspace: Option<SessionWorkspaceRef> }

fn text_block(text: String) -> Value { obj! { "type" => "text", "text" => text } }

/// A prompt of the bridge's: machine for the agent alone, words (never empty) for the user too.
pub fn prompt_of(key: &str, kind: ProjectNoteKind, events: Option<Vec<ProjectEvent>>, machine: &str, words: &str) -> Value {
    text_block(wrap(key, &ProjectNote { kind, events }, machine, words))
}

/// The agent was not there, as opposed to something it said.
pub fn agent_was_gone(e: &RpcError) -> bool {
    e.problem.as_ref().is_some_and(|p| matches!(p.kind, CallFailure::AgentExited | CallFailure::AgentNotReady | CallFailure::AgentRestarted))
}

impl Projects {
    /// A new task, on its way.
    pub(super) fn add_task(&self, st: &mut St, pid: &str, n: NewTask) {
        let now = rt::now_ms();
        let Some(p) = st.project_mut(pid) else { return };
        let (tree, worktree) = n.tree.unzip();
        let mut t = TaskRec {
            task: ProjectTask {
                id: n.id.clone(), title: n.title, agent: n.agent.clone(), session_id: None, earlier: vec![], status: ProjectTaskStatus::Working, status_at: now, wait: None,
                running: false, step: String::new(), summary: None, isolation: if worktree.is_some() { ProjectIsolation::Worktree } else { ProjectIsolation::Shared },
                worktree, handoff: None, outputs: vec![], spans: vec![], stats: ProjectStats::default(), created_at: now, updated_at: now,
            },
            entries: vec![], brief: n.brief.clone(), cwd: n.cwd, workspace: n.workspace, briefed: false, since: now, tree, paths: vec![], summed_up: false, marked: false,
            follow: Follow::default(), follow_turn: Default::default(), live: None, ended: (0, 0), starting: false, called_off: false, sending: vec![], tidying: false, by_user: false, user_sent: false,
        };
        t.entry(ProjectEntryKind::Brief, |e| { e.agent = Some(n.agent); e.text = Some(clip_str(&n.brief, MAX_TEXT)); });
        p.tasks.push(t);
        self.launch(st, pid, &n.id, None);
    }

    /// Makes the task a conversation, in the background, and gives it the brief (and what was said to it meanwhile).
    pub(super) fn launch(&self, st: &mut St, pid: &str, tid: &str, say: Option<Say>) {
        let Some(p) = st.project_mut(pid) else { return };
        p.batch = true;
        p.touch();
        let Some(t) = p.task_mut(tid) else { return };
        t.starting = true;
        t.called_off = false;
        t.marked = false;
        t.stand(ProjectTaskStatus::Working, None);
        t.task.updated_at = rt::now_ms();
        let (agent, cwd, own) = (t.task.agent.clone(), t.cwd.clone(), t.workspace.clone());
        let workspace = own.map(|ws| SessionWorkspaceRef { root: cwd.clone(), ..ws }).or_else(|| p.workspace_for(&cwd));
        self.changed(st);
        let (me, pid, tid) = (self.clone(), pid.to_string(), tid.to_string());
        rt::spawn("project-task", move || {
            drop(me.lock());   // the call that asked for it answers first
            let mut req = obj! { "cwd" => cwd.as_str() };
            if let Some(ws) = &workspace { req.set("workspace", to_value(ws)); }
            let made = me.hub(&agent).and_then(|h| h.new_session(Some(&me.client), req).map(|r| (h, r.get("sessionId").to_js_string())));
            let (mut st, follow) = match &made {
                Ok((h, sid)) => me.start_following(&pid, &tid, h, sid),
                Err(_) => (me.lock(), Follow::default()),
            };
            let key = st.key.clone();
            let Some(p) = st.project_mut(&pid) else { return };
            let archived = p.archived();
            let intro = p.task(&tid).map(|t| words::preamble(p, t)).unwrap_or_default();
            let Some(t) = p.task_mut(&tid) else { return };
            t.starting = false;
            let on = !t.called_off && !archived;
            let (h, sid) = match made {
                Ok(m) => m,
                Err(e) => { if on { me.failed_to_run(&mut st, &pid, &tid, &e); } return; }
            };
            t.task.session_id = Some(sid.clone());
            t.since = rt::now_ms();
            let mut blocks = Vec::new();
            let first = on && !t.briefed;
            if on {
                t.briefed = true;
                if first { blocks.push(prompt_of(&key, ProjectNoteKind::Brief, None, &intro, &t.brief)); }
                if let Some(s) = say {
                    // a conversation that carries on for one it has not seen
                    let machine = if first { s.from().to_string() } else { format!("{}\n\n{}\n{}", intro, words::carried_on(t), s.from()) };
                    let words = if s.text.is_empty() { &t.task.title } else { &s.text };
                    if !first || !s.text.is_empty() { blocks.push(prompt_of(&key, s.kind(), None, &machine, words)); }
                    blocks.extend(s.extra);
                }
            }
            me.adopt(&mut st, &h, &sid, &pid, Some(&tid));
            me.started(&mut st, &pid, &tid, &h, &sid, follow);
            if !blocks.is_empty() { me.send_task(&mut st, &pid, &tid, h, &sid, &cwd, blocks, first); }
            me.changed(&mut st);
        });
    }

    /// Puts a prompt into a conversation, in the background; a busy one gets it after its turn, or into it (into_turn) where
    /// its agent takes that. lost: it could not be put there, or its turn failed.
    pub(super) fn send(&self, h: Hub, sid: &str, cwd: &str, blocks: Vec<Value>, into_turn: bool, cancel: rt::Cancel, lost: impl FnOnce(&Projects, RpcError) + Send + 'static) {
        let (me, sid, cwd) = (self.clone(), sid.to_string(), cwd.to_string());
        rt::spawn("project-prompt", move || {
            drop(me.lock());   // as in launch
            #[cfg(test)]
            let mut _done: Option<Box<dyn Send>> = None;
            let r = if cancel.is_cancelled() {
                Ok(Value::Null)
            } else {
                h.ensure_loaded(&sid, Some(&cwd)).and_then(|_| {
                    #[cfg(test)]
                    { _done = me.run_before_prompt(&sid); }
                    if cancel.is_cancelled() { return Ok(Value::Null); }
                    let steer = into_turn && { let st = h.lock(); h.steers(&st) };
                    let mut req = obj! { "sessionId" => sid.as_str(), "prompt" => blocks };
                    if steer { req.set("steer", true); }
                    h.prompt_cancellable(Some(&me.client), req, Some(&cancel))
                })
            };
            me.finish_send(&h.id, &sid, &cancel);
            if !cancel.is_cancelled() { if let Err(e) = r { lost(&me, e); } }
        });
    }

    fn finish_send(&self, agent: &str, sid: &str, cancel: &rt::Cancel) {
        let mut st = self.lock();
        let Some((pid, tid)) = st.by_session.get(&crate::handoff::words::key(agent, sid)).cloned() else { return };
        match tid {
            Some(tid) => { if let Some(t) = st.task_mut(&pid, &tid) { t.sending.retain(|(c, _)| !c.same(cancel)); } }
            None => { if let Some(p) = st.project_mut(&pid) { p.coordinator.sending.retain(|c| !c.same(cancel)); } }
        }
    }

    pub(super) fn send_coordinator(&self, st: &mut St, pid: &str, h: Hub, sid: &str, cwd: &str, blocks: Vec<Value>, lost: impl FnOnce(&Projects, RpcError) + Send + 'static) {
        let cancel = rt::Cancel::new();
        if let Some(p) = st.project_mut(pid) { p.coordinator.sending.push(cancel.clone()); }
        self.send(h, sid, cwd, blocks, false, cancel, lost);
    }

    pub(super) fn send_task(&self, st: &mut St, pid: &str, tid: &str, h: Hub, sid: &str, cwd: &str, blocks: Vec<Value>, brief: bool) {
        let cancel = rt::Cancel::new();
        if let Some(t) = st.task_mut(pid, tid) { t.sending.push((cancel.clone(), brief)); }
        let (pid, tid, sid2) = (pid.to_string(), tid.to_string(), sid.to_string());
        self.send(h.clone(), sid, cwd, blocks, true, cancel, move |me, e| {
            let mut st = me.lock();
            let Some(t) = st.task_mut(&pid, &tid) else { return };
            // a turn that ran and failed has said so itself (turns.rs)
            if t.task.session_id.as_deref() != Some(&sid2) || t.task.status != ProjectTaskStatus::Working || t.live.is_some() || h.is_busy(&sid2) { return; }
            me.failed_to_run(&mut st, &pid, &tid, &e);
        });
    }

    /// Its conversation could not be made, or did not take a prompt.
    pub(super) fn failed_to_run(&self, st: &mut St, pid: &str, tid: &str, e: &RpcError) {
        self.log(format!("projects: task {} could not run: {}", tid, e.message));
        let Some(t) = st.task_mut(pid, tid) else { return };
        t.stand_noted(ProjectTaskStatus::WaitingOnYou, if agent_was_gone(e) { wait(ProjectWaitReason::AgentDown, None) } else { wait(ProjectWaitReason::Failed, Some(clip_str(&e.message, 600))) });
        self.settled(st, pid, tid, true, true);
    }

    /// A task came to rest. tell: the coordinator hears of it; heard: so does the user (not of what they did themselves).
    pub(super) fn settled(&self, st: &mut St, pid: &str, tid: &str, tell: bool, heard: bool) {
        let Some(p) = st.project_mut(pid) else { return };
        p.touch();
        let now = p.updated_at;
        let Some(t) = p.task_mut(tid) else { return };
        t.task.updated_at = now;
        let waiting = t.task.wait.clone()
            .filter(|w| w.request_key.is_none() && t.task.status == ProjectTaskStatus::WaitingOnYou && !matches!(w.reason, ProjectWaitReason::Decision | ProjectWaitReason::Stopped))
            .map(|w| (w, t.task.clone()));
        let through = p.batch && !p.tasks.iter().any(TaskRec::under_way);
        if through { p.batch = false; }
        if tell && !p.archived() {
            if p.wakes && !p.news.iter().any(|x| x == tid) { p.news.push(tid.to_string()); }
        } else { p.news.retain(|x| x != tid); }
        // Only fall back to direct task/round notices when the coordinator will not be told or cannot answer.
        let will_wake = tell && !self.coordinator_unavailable(p);
        if heard && !p.archived() && !will_wake {
            // one or the other: a round that ends with a task waiting has been heard of
            if let Some((w, t)) = waiting {
                self.notice(Notice::Waiting { agent_label: self.label(&t.agent), project_id: p.id.clone(), project: p.name.clone(), task_id: t.id, title: t.title, reason: w.reason, detail: w.detail, at: w.at });
            } else if through {
                let c = super::view::counts(p);
                self.notice(Notice::Through { project_id: p.id.clone(), project: p.name.clone(), ready: c.review + c.done, total: p.tasks.len() as u64, at: now });
            }
        }
        if tell { self.wake_soon(st, pid); }
        self.changed(st);
    }

    /// The user stepped in: news may reach the coordinator again.
    pub(super) fn stepped_in(&self, st: &mut St, pid: &str) {
        let Some(p) = st.project_mut(pid) else { return };
        p.wakes_used = 0;
        p.touch();
        self.wake_soon(st, pid);
        self.changed(st);
    }

    pub(super) fn open_task<'a>(&self, st: &'a mut St, pid: &str, tid: &str) -> RpcResult<&'a mut TaskRec> { self.open(st, pid)?.task_mut(tid).ok_or_else(|| no_task(tid)) }

    /// The user or the coordinator says something to a task. A busy one gets it when it can.
    pub(super) fn say(&self, pid: &str, tid: &str, say: Say) -> RpcResult<()> {
        let mut st = self.lock();
        let key = st.key.clone();
        let intro = { let p = self.open(&mut st, pid)?; p.task(tid).filter(|t| !t.briefed).map(|t| words::preamble(p, t)) };
        let t = self.open_task(&mut st, pid, tid)?;
        if t.moving() { return Err(moving()); }
        let h = self.hub(&t.task.agent.clone())?;
        let kind = if say.by == ProjectAuthor::You { ProjectEntryKind::You } else { ProjectEntryKind::Coordinator };
        if !say.text.is_empty() { t.entry(kind, |e| e.text = Some(clip_str(&say.text, MAX_TEXT))); }
        t.task.updated_at = rt::now_ms();
        let by = say.by;
        if by == ProjectAuthor::You {
            t.user_sent = true;
            if t.live.is_some() { t.by_user = true; }
        }
        if t.homeless() || t.task.session_id.is_none() {
            // its worktree is gone, or it never got to start: it goes on in a new conversation
            let home = st.project(pid).map(|p| p.cwd.clone()).unwrap_or_default();
            let t = st.task_mut(pid, tid).expect("looked up above");
            if t.homeless() { t.cwd = home; t.task.isolation = ProjectIsolation::Shared; }
            self.leave_conversation(t);
            self.launch(&mut st, pid, tid, Some(say));
        } else {
            let (sid, cwd) = (t.task.session_id.clone().unwrap_or_default(), t.cwd.clone());
            // stopped before it had its brief: that comes first
            let had_brief = intro.is_some();
            let mut blocks: Vec<Value> = intro.map(|i| prompt_of(&key, ProjectNoteKind::Brief, None, &i, &t.brief)).into_iter().collect();
            t.briefed = true;
            if !t.waits_for_answer() { t.stand(ProjectTaskStatus::Working, None); }
            t.marked = false;
            if !say.text.is_empty() { blocks.push(prompt_of(&key, say.kind(), None, say.from(), &say.text)); }
            blocks.extend(say.extra);
            let p = st.project_mut(pid).expect("looked up above");
            p.batch = true;
            p.touch();
            self.send_task(&mut st, pid, tid, h, &sid, &cwd, blocks, had_brief);
            self.changed(&mut st);
        }
        if by == ProjectAuthor::You { self.stepped_in(&mut st, pid); }
        Ok(())
    }

    /// Its conversation becomes an earlier one.
    pub(super) fn leave_conversation(&self, t: &mut TaskRec) {
        let by_hand = self.hand_holds(t);
        let follow = std::mem::replace(&mut t.follow, Follow { by_hand, ..Default::default() });
        if let Some(sid) = t.task.session_id.take() {
            if let Some(h) = self.hubs.get(&t.task.agent) { self.take_back(h, &sid, &follow); }
            t.task.earlier.push(ProjectPastSession { agent: t.task.agent.clone(), session_id: sid, since: t.since, until: rt::now_ms() });
        }
        t.live = None;
    }

    /// Stops what a task is doing: its turn, its start or its hand-over.
    pub(super) fn stop_task(&self, pid: &str, tid: &str) -> RpcResult<()> {
        let mut st = self.lock();
        let t = self.open_task(&mut st, pid, tid)?;
        let (sid, handing) = (t.task.session_id.clone().unwrap_or_default(), t.task.handoff.take().is_some());
        let pending = std::mem::take(&mut t.sending);
        let had_pending = !pending.is_empty();
        let had_brief = pending.iter().any(|(_, b)| *b);
        let cancels: Vec<rt::Cancel> = pending.into_iter().map(|(c, _)| c).collect();
        let h = self.hubs.get(&t.task.agent).cloned();
        let busy = h.as_ref().is_some_and(|h| !sid.is_empty() && h.is_busy(&sid));
        if handing || t.starting || (had_pending && !busy && t.under_way()) {
            t.called_off = t.starting;
            if had_brief && !busy && t.task.stats.turns == 0 && t.live.is_none() { t.briefed = false; }
            t.stand_noted(ProjectTaskStatus::WaitingOnYou, wait(ProjectWaitReason::Stopped, None));
            self.settled(&mut st, pid, tid, false, false);
        }
        drop(st);
        for c in cancels { c.cancel(); }
        if handing { self.asker.abort(&sid, "the hand-over was stopped"); }
        // the turn's end says it is stopped
        else if let Some(h) = h.filter(|_| busy) { h.cancel(&sid)?; }
        Ok(())
    }

    /// Puts a task somewhere by hand; that holds until its next turn starts.
    pub(super) fn put(&self, pid: &str, tid: &str, status: ProjectTaskStatus, decision: Option<String>, summary: Option<String>) -> RpcResult<()> {
        let mut st = self.lock();
        let t = self.open_task(&mut st, pid, tid)?;
        if t.moving() { return Err(moving()); }
        // A turn already running on the hub may not have reached on_turn yet: adopt it before marking so the late event does not clear the mark.
        let running = t.live.is_none().then(|| {
            let h = self.hubs.get(&t.task.agent)?.clone();
            let v = h.session_view(t.task.session_id.as_deref()?).filter(|v| v.running)?;
            Some((h, v))
        }).flatten();
        if let Some((h, v)) = running { self.open_turn(&mut st, &h, pid, tid, &v); }
        let t = self.open_task(&mut st, pid, tid)?;
        if let Some(s) = summary { t.task.summary = Some(s); t.summed_up = true; }
        let same = t.task.status == status && status != ProjectTaskStatus::WaitingOnYou;
        t.marked = true;
        if !same { t.stand_noted(status, decision.and_then(|d| wait(ProjectWaitReason::Decision, Some(d)))); }
        // Coordinator calls set_task_status during its own turn and answers; only that answer signals.
        self.settled(&mut st, pid, tid, false, false);
        Ok(())
    }

    /// An id that no task of the project has.
    pub(super) fn new_task_id(p: &ProjRec) -> String {
        loop { let id = crate::crypto::random_hex(3); if p.task(&id).is_none() { return id; } }
    }
}
