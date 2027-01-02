//! A task to another agent: the one that has it writes a note (its own turn, in its conversation, which then rests), and
//! the other gets the brief and the note in a new conversation. An agent that is not there, or whose conversation cannot go
//! on, is not asked: the other gets what the record has.

use super::state::{wait, Follow, TaskRec};
use super::tasks::{prompt_of, Say};
use super::turns::reason_of;
use super::{moving, words, Projects, St};
use crate::acp::{RpcError, RpcResult};
use crate::handoff::words::{clip_str, note_request, MAX_TEXT};
use crate::handoff::{needs_folder, same_computer};
use crate::hub::projectnotes::wrap;
use crate::hub::Hub;
use crate::protocol::*;
use crate::rt;

/// A hand-over under way.
struct Move { pid: String, tid: String, from: Hub, to: Hub, sid: String, old_cwd: String, way: Way, question: String, at: u64 }

/// Where the other agent goes on.
pub(super) struct Way {
    pub cwd: String,
    pub isolation: ProjectIsolation,
    /// what its conversation is bound to: the project's binding, or the task's own
    pub workspace: Option<SessionWorkspaceRef>,
    /// the task's own (`TaskRec.workspace`)
    pub own: Option<SessionWorkspaceRef>,
    /// it sees what the one before it left there
    pub near: bool,
    /// a folder the user named: news for the Places' keeper
    pub learned: bool,
}

impl Projects {
    /// Where an agent works when `from` works in `dir`; `given`: what the user or the coordinator said. The bool: that is
    /// news (the caller tells the Places' keeper once it holds no lock).
    pub(super) fn folder_for(&self, home: (&str, &str), from: (&str, &str), to: &Hub, given: Option<&str>) -> RpcResult<(String, bool)> {
        for (agent, dir) in [from, home] { if agent == to.id || same_computer(&self.hubs, agent, &to.id) { return Ok((dir.to_string(), false)); } }
        if let Some(dir) = given.map(str::trim).filter(|d| !d.is_empty()) {
            self.places.learn(&self.hubs, home.0, home.1, &to.id, dir);
            return Ok((dir.to_string(), true));
        }
        self.places.find(&self.hubs, home.0, home.1, &to.id).or_else(|| self.places.find(&self.hubs, from.0, from.1, &to.id)).map(|d| (d, false)).ok_or_else(|| needs_folder(to))
    }

    /// projects/taskHandoff. Returns at once.
    pub(super) fn hand_off(&self, p: ProjectTaskHandoffParams) -> RpcResult {
        let (pid, tid) = (p.project_id.as_str(), p.task_id.as_str());
        let (home, proj_ws, was, to) = {
            let mut st = self.lock();
            let (home, proj_ws) = { let p = self.open(&mut st, pid)?; ((p.agent.clone(), p.cwd.clone()), p.workspace.clone()) };
            let t = self.open_task(&mut st, pid, tid)?;
            if t.moving() { return Err(moving()); }
            if t.task.agent == p.to { return Err(RpcError::of(-32046, CallProblem::new(CallFailure::AlreadyHolds).agent(&p.to), format!("{} has it already", self.label(&p.to)))); }
            (home, proj_ws, t.clone(), self.hub(&p.to)?)
        };
        // may ask other computers: no lock
        let way = self.way((&home.0, &home.1), proj_ws, &was, &to, p.cwd.as_deref())?;
        let learned = way.learned;
        let from = was.task.agent.clone();
        let mut st = self.lock();
        let t = self.open_task(&mut st, pid, tid)?;
        // something else came first meanwhile
        if t.moving() || t.task.agent != from || t.cwd != was.cwd || t.tree_is_active() != was.tree_is_active() { return Err(moving()); }
        let question = clip_str(p.question.as_deref().unwrap_or(""), 2000);
        let writer = self.hubs.get(&from).filter(|h| h.agent_state() == "ready" && t.briefed && !t.homeless()).cloned();
        match (writer, t.task.session_id.clone()) {
            (Some(h), Some(sid)) => {
                let m = Move { pid: pid.into(), tid: tid.into(), from: h, to, sid, old_cwd: t.cwd.clone(), way, question, at: rt::now_ms() };
                t.task.handoff = Some(ProjectHandoff { to: p.to.clone(), at: m.at });
                t.marked = false;
                if !t.waits_for_answer() { t.stand(ProjectTaskStatus::Working, None); }
                t.task.updated_at = m.at;
                let me = self.clone();
                rt::spawn("project-handoff", move || { drop(me.lock()); me.run_hand_off(m); });
            }
            _ => {
                self.leave_conversation(t);
                t.entry(ProjectEntryKind::Handoff, |e| { e.agent = Some(from); e.to = Some(p.to.clone()); e.text = Some(question.clone()).filter(|q| !q.is_empty()); });
                t.task.agent = p.to.clone();
                (t.cwd, t.task.isolation, t.workspace) = (way.cwd, way.isolation, way.own);
                // one that never had its brief starts with that; anyone else is told what was before
                let say = (t.briefed || !question.is_empty()).then(|| Say { by: ProjectAuthor::You, text: question, extra: vec![] });
                self.launch(&mut st, pid, tid, say);
            }
        }
        self.stepped_in(&mut st, pid);
        let r = self.task_result(&st, pid, tid);
        drop(st);
        if learned { self.places.keep(); }
        r
    }

    /// Where `to` goes on with a task. Asks the computers involved; hold no lock.
    pub(super) fn way(&self, home: (&str, &str), proj_ws: Option<SessionWorkspaceRef>, t: &TaskRec, to: &Hub, given: Option<&str>) -> RpcResult<Way> {
        let said = given.map(str::trim).filter(|d| !d.is_empty());
        let tree = t.tree.as_ref().filter(|_| t.tree_is_active());
        let sees = |agent: &str| agent == to.id || same_computer(&self.hubs, agent, &to.id);
        if let Some(ws) = proj_ws {
            // its worktree goes along on the same desktop workspace peer (or on the same computer)
            let (cwd, isolation) = match tree.filter(|w| w.peer_id.is_some() || sees(&w.agent)) {
                Some(w) => (w.cwd.clone(), ProjectIsolation::Worktree),
                None => (said.unwrap_or(home.1).to_string(), ProjectIsolation::Shared),
            };
            return Ok(Way { workspace: Some(SessionWorkspaceRef { root: cwd.clone(), ..ws }), cwd, isolation, own: None, near: true, learned: false });
        }
        let on_this_computer = |agent: &str| self.hubs.get(agent).is_some_and(|h| !h.remote);
        // a worktree the app here made is one of this computer's (own.rs)
        if let Some(w) = tree.filter(|w| if w.peer_id.is_some() { !to.remote } else { sees(&w.agent) }) {
            return Ok(Way { cwd: w.cwd.clone(), isolation: ProjectIsolation::Worktree, workspace: None, own: None, near: true, learned: false });
        }
        let here = t.workspace.is_some() || on_this_computer(&t.task.agent);
        let bound = |dir: &str, isolation: ProjectIsolation| -> RpcResult<Option<Way>> {
            Ok(self.bind_here(home.0, to, dir)?.map(|ws| Way { cwd: dir.to_string(), isolation, workspace: Some(ws.clone()), own: Some(ws), near: here, learned: false }))
        };
        // one that the task already has through the app stays with it
        if said.is_none() && let Some(w) = tree.filter(|w| w.peer_id.is_some()) && let Some(way) = bound(&w.cwd, ProjectIsolation::Worktree)? { return Ok(way); }
        let at = if t.homeless() || t.task.isolation == ProjectIsolation::Worktree { home } else { (t.task.agent.as_str(), t.cwd.as_str()) };
        match self.folder_for(home, at, to, said) {
            Ok((cwd, learned)) => Ok(Way { cwd, isolation: ProjectIsolation::Shared, workspace: None, own: None, near: sees(&t.task.agent) || here && !to.remote, learned }),
            Err(e) => {
                let (dir, isolation) = match tree.filter(|w| w.peer_id.is_some() || on_this_computer(&w.agent)) {
                    Some(w) => (w.cwd.as_str(), ProjectIsolation::Worktree),
                    None => (if here { at.1 } else { home.1 }, ProjectIsolation::Shared),
                };
                bound(dir, isolation)?.ok_or(e)
            }
        }
    }

    fn handing<'a>(st: &'a mut St, m: &Move) -> Option<&'a mut TaskRec> { st.task_mut(&m.pid, &m.tid).filter(|t| t.task.handoff.as_ref().is_some_and(|h| h.at == m.at && h.to == m.to.id)) }

    fn run_hand_off(&self, m: Move) {
        let key = self.lock().key.clone();
        let ask = note_request(&m.to.label, &m.question, m.way.near, false);
        let text = wrap(&key, &ProjectNote { kind: ProjectNoteKind::Handoff, events: None }, &ask, if m.question.is_empty() { &m.to.label } else { &m.question });
        let note = self.asker.ask(&m.from, &m.sid, &text, self.timing.note_ms, Some(&m.old_cwd));
        let from_down = m.from.agent_state() != "ready";
        {
            let mut st = self.lock();
            let archived = st.project(&m.pid).is_none_or(|p| p.archived());
            let Some(t) = Self::handing(&mut st, &m) else { return };   // stopped meanwhile
            if archived { t.task.handoff = None; return self.changed(&mut st); }
            if let Err(e) = &note {
                t.task.handoff = None;
                let reason = if from_down { ProjectWaitReason::AgentDown } else { ProjectWaitReason::Failed };
                t.stand_noted(ProjectTaskStatus::WaitingOnYou, wait(reason, Some(format!("{}: {}", m.from.label, clip_str(e, 500)))));
                return self.settled(&mut st, &m.pid, &m.tid, false, true);
            }
        }
        let note = clip_str(&note.unwrap_or_default(), MAX_TEXT);
        let mut req = obj! { "cwd" => m.way.cwd.as_str() };
        if let Some(ws) = &m.way.workspace { req.set("workspace", to_value(ws)); }
        let made = self.hub(&m.to.id).and_then(|h| h.new_session(Some(&self.client), req)).map(|r| r.get("sessionId").to_js_string());
        let (mut st, follow) = match &made {
            Ok(sid) => self.start_following(&m.pid, &m.tid, &m.to, sid),
            Err(_) => (self.lock(), Follow::default()),
        };
        if Self::handing(&mut st, &m).is_none() {
            // stopped meanwhile: nobody goes on in the new one
            if let Ok(sid) = &made { self.take_back(&m.to, sid, &follow); }
            return;
        }
        let Some(p) = st.project(&m.pid) else { return };
        let archived = p.archived();
        let Some(mut t) = p.task(&m.tid).cloned() else { return };
        (t.cwd, t.task.isolation, t.task.agent) = (m.way.cwd.clone(), m.way.isolation, m.to.id.clone());
        let intro = words::preamble(p, &t);
        let Some(t) = Self::handing(&mut st, &m) else { return };
        t.task.handoff = None;
        if archived { return self.changed(&mut st); }
        let sid = match made {
            Ok(s) => s,
            Err(e) => {
                t.stand_noted(ProjectTaskStatus::WaitingOnYou, wait(reason_of(&e), Some(format!("{}: {}", m.to.label, clip_str(&e.message, 500)))));
                return self.settled(&mut st, &m.pid, &m.tid, false, true);
            }
        };
        self.leave_conversation(t);
        t.entry(ProjectEntryKind::Handoff, |e| { e.agent = Some(m.from.id.clone()); e.to = Some(m.to.id.clone()); e.text = Some(note.clone()).filter(|n| !n.is_empty()); });
        t.task.agent = m.to.id.clone();
        (t.cwd, t.task.isolation, t.workspace) = (m.way.cwd.clone(), m.way.isolation, m.way.own.clone());
        t.task.session_id = Some(sid.clone());
        t.since = rt::now_ms();
        t.task.updated_at = t.since;
        t.stand(ProjectTaskStatus::Working, None);
        let wants = if m.question.is_empty() { String::new() } else { format!("\nWhat the user wants from you now: {}", m.question) };
        let machine = format!("{}\n{}\n\n{} had this task until now and hands it to you.{} Its handoff note follows.", intro, clip_str(&t.brief, MAX_TEXT), m.from.label, wants);
        let block = prompt_of(&key, ProjectNoteKind::Handoff, None, &machine, if note.is_empty() { &t.task.title } else { &note });
        self.adopt(&mut st, &m.to, &sid, &m.pid, Some(&m.tid));
        self.started(&mut st, &m.pid, &m.tid, &m.to, &sid, follow);
        if let Some(p) = st.project_mut(&m.pid) { p.batch = true; p.touch(); }
        self.send_task(&mut st, &m.pid, &m.tid, m.to.clone(), &sid, &m.way.cwd, vec![block], false);
        self.changed(&mut st);
    }
}
