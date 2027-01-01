//! A project's tasks follow its coordinator's approve-all: Antigravity's Turbo, Claude Code's Bypass permissions, Codex's
//! Full access (hub/approve.rs), each by what it means. Nothing else follows: not Plan, not Accept edits.
//!
//! - Only the user's own switch in an app counts, and only the coordinator's. An agent can take the coordinator off it,
//!   which ends it for the tasks too, but never put it on; a task passes nothing on.
//! - A task starts on it before its first prompt when the coordinator is on it. A switch reaches the live tasks at once;
//!   one that is not loaded gets the right setting when it is (conversation_up).
//! - Off, a task goes back to the mode it had. One whose mode the user set by hand is left alone from then on.
//! - Plan and Don't Ask beat it: a task in one of them stays there.
//! - In an archived project it is not switched on; that is made up for when the project is restored.

use super::state::{Follow, ProjRec, TaskRec};
use super::{Guard, Projects, St};
use crate::hub::{Followed, Hub};
use crate::rt;

impl Projects {
    /// Whether the project's tasks are to be on approve-all. None: leave them, it cannot be told now (the coordinator is not
    /// loaded), or the project is archived.
    fn wants(&self, p: &ProjRec) -> Option<bool> {
        let Some(sid) = p.coordinator.session_id.as_deref().filter(|_| p.coordinator.approve_all) else { return Some(false) };
        let on = self.hubs.get(&p.agent)?.user_approves_all(sid)?;
        if on && p.archived() { None } else { Some(on) }
    }

    /// The mode or Turbo of a project's conversation was set.
    pub(super) fn on_mode(&self, h: &Hub, sid: &str, by_user: bool) {
        let mut st = self.lock();
        let Some((pid, tid)) = Self::whose(&st, h, sid) else { return };
        match tid {
            None => {
                let Some(p) = st.project_mut(&pid).filter(|p| p.agent == h.id && p.coordinator.session_id.as_deref() == Some(sid)) else { return };
                let on = h.user_approves_all(sid) == Some(true);
                if p.coordinator.approve_all != on { self.coordinator_is(&mut st, &pid, on); }
                self.follow_all(&st, &pid);
            }
            Some(tid) => {
                let Some(t) = st.task_mut(&pid, &tid).filter(|t| t.task.agent == h.id && t.task.session_id.as_deref() == Some(sid)) else { return };
                if by_user {
                    t.follow = Follow { by_hand: true, ..Default::default() };
                    self.save_soon(&mut st);
                } else if t.follow.on {
                    // it may have left Plan for approve-all, which is over by now
                    self.follow_soon(&pid, &tid);
                }
            }
        }
    }

    fn coordinator_is(&self, st: &mut St, pid: &str, on: bool) {
        let Some(p) = st.project_mut(pid) else { return };
        p.coordinator.approve_all = on;
        self.log(format!("projects: the coordinator of {} is {} approve-all; its tasks follow", pid, if on { "on" } else { "no longer on" }));
        self.save_soon(st);
    }

    /// A coordinator has a new conversation, which starts in its agent's default mode: that ends it for the tasks, unless
    /// the user has switched the new one already.
    pub(super) fn new_approve_all(&self, st: &mut St, pid: &str, h: &Hub, sid: &str) {
        let on = h.user_approves_all(sid) == Some(true);
        if st.project(pid).is_some_and(|p| p.coordinator.approve_all != on) { self.coordinator_is(st, pid, on); }
        self.follow_all(st, pid);
    }

    /// A conversation of a project's is loaded, or took the place of one that was undone (the hub tells, holding nothing).
    pub(super) fn conversation_up(&self, h: &Hub, sid: &str) {
        let (pid, tid) = {
            let mut st = self.lock();
            let Some((pid, tid)) = Self::whose(&st, h, sid) else { return };
            let Some(p) = st.project(&pid) else { return };
            let Some(tid) = tid else {
                if p.agent != h.id || p.coordinator.session_id.as_deref() != Some(sid) { return; }
                // as far as the agent brought it back that way
                let was = p.coordinator.approve_all;
                let on = h.keeps_approve_all(sid, was);
                if was != on { self.coordinator_is(&mut st, &pid, on); }
                self.follow_all(&st, &pid);
                return;
            };
            if p.task(&tid).is_none_or(|t| t.task.agent != h.id || t.task.session_id.as_deref() != Some(sid)) { return; }
            (pid, tid)
        };
        self.follow(&pid, &tid, true);
    }

    /// The live tasks that are not as the coordinator is, each on a thread of its own: one that cannot holds up no other.
    pub(super) fn follow_all(&self, st: &St, pid: &str) {
        let Some(p) = st.project(pid) else { return };
        let Some(on) = self.wants(p) else { return };
        for t in p.tasks.iter().filter(|t| t.task.session_id.is_some() && !t.follow.by_hand && t.follow.on != on) { self.follow_soon(pid, t.id()); }
    }

    fn follow_soon(&self, pid: &str, tid: &str) {
        let (me, pid, tid) = (self.clone(), pid.to_string(), tid.to_string());
        rt::spawn("project-approve", move || me.follow(&pid, &tid, false));
    }

    /// Brings a task's conversation in line with the coordinator as it is by now. up: it was just loaded, so what we had set
    /// may be gone. Calls its agent; hold no lock.
    fn follow(&self, pid: &str, tid: &str, up: bool) {
        let Some(turn) = self.lock().task_mut(pid, tid).map(|t| t.follow_turn.clone()) else { return };
        let _turn = turn.lock().unwrap();
        let (mut tried, mut again) = (None, true);
        loop {
            let job = {
                let st = self.lock();
                st.project(pid).and_then(|p| self.job(p, p.task(tid)?, up))
            };
            let Some((h, sid, on, before)) = job else { return };
            if tried == Some(on) { return; }
            let r = h.follow_approve_all(&sid, on, before.as_deref());
            let failed = r.is_err();
            let mut st = self.lock();
            let Some(t) = st.task_mut(pid, tid) else { return };
            if t.task.session_id.as_deref() != Some(sid.as_str()) {
                // it went on in another conversation meanwhile
                let mut left = Follow::default();
                self.note(tid, &mut left, on, r);
                return self.take_back(&h, &sid, &left);
            }
            self.note(tid, &mut t.follow, on, r);
            self.save_soon(&mut st);
            // once more around: a switch in the meantime did not find it out of line, as what we did was not noted yet
            tried = Some(on);
            // off is worth another try
            if failed && !on && std::mem::take(&mut again) { tried = None; }
        }
    }

    /// What is to be done about a task: its hub and conversation, on or off, and the mode it had before.
    fn job(&self, p: &ProjRec, t: &TaskRec, up: bool) -> Option<(Hub, String, bool, Option<String>)> {
        let on = match self.wants(p) { None if up => false, w => w? };
        let f = &t.follow;
        if f.by_hand || (f.on == on && !(on && up)) { return None; }
        Some((self.hubs.get(&t.task.agent)?.clone(), t.task.session_id.clone()?, on, f.before.clone()))
    }

    /// Keeps what became of a switch.
    fn note(&self, tid: &str, f: &mut Follow, on: bool, r: crate::acp::RpcResult<Followed>) {
        let why = match r {
            Ok(Followed::On { before }) => { f.on = true; f.before = f.before.take().or(before); return; }
            Ok(Followed::Off) => { f.on = false; f.before = None; return; }
            Ok(Followed::ByHand) => { *f = Follow { by_hand: true, ..Default::default() }; return; }
            Ok(Followed::Already | Followed::NotLoaded) => return,
            Ok(Followed::Held) => "it is in a mode that beats it".to_string(),
            Ok(Followed::NotOffered) => "its agent offers no such mode here; it keeps its own".to_string(),
            Err(e) => {
                // it may have done it all the same (a time-out): to be taken back when the coordinator is off it
                if on { f.on = true; }
                e.message
            }
        };
        self.log(format!("projects: task {} was not {} approve-all: {}", tid, if on { "put on" } else { "taken off" }, why));
    }

    /// A conversation the task has left is not on approve-all because of the coordinator any more.
    pub(super) fn take_back(&self, h: &Hub, sid: &str, f: &Follow) {
        if !f.on { return; }
        let (me, h, sid, before) = (self.clone(), h.clone(), sid.to_string(), f.before.clone());
        rt::spawn("project-approve", move || {
            if let Err(e) = h.follow_approve_all(&sid, false, before.as_deref()) { me.log(format!("projects: {} was not taken off approve-all: {}", sid, e.message)); }
        });
    }

    /// The user's choice for a task goes along to its next conversation as far as it keeps the coordinator's approve-all
    /// away. That they had put it on approve-all themselves does not: the next one follows like any other.
    pub(super) fn hand_holds(&self, t: &TaskRec) -> bool {
        let all = || Some(self.hubs.get(&t.task.agent)?.approves_all(t.task.session_id.as_deref()?)).flatten();
        t.follow.by_hand && all() != Some(true)
    }

    /// A conversation just made for a task, before it gets a prompt: on approve-all if the coordinator is. Returns with the
    /// lock, so that nothing changes before the task has it; started then keeps the result.
    pub(super) fn start_following(&self, pid: &str, tid: &str, h: &Hub, sid: &str) -> (Guard<'_>, Follow) {
        let mut f = Follow::default();
        let mut tried = None;
        loop {
            let st = self.lock();
            let now = st.project(pid).and_then(|p| Some((self.hand_holds(p.task(tid)?), self.wants(p) == Some(true))));
            let Some((by_hand, wanted)) = now else { return (st, f) };
            f.by_hand |= by_hand;
            let on = wanted && !f.by_hand;
            if on == f.on || tried == Some(on) { return (st, f); }
            drop(st);
            let r = h.follow_approve_all(sid, on, f.before.as_deref());
            self.note(tid, &mut f, on, r);
            tried = Some(on);
        }
    }

    /// The task has the conversation (adopted): from here on a switch finds it.
    pub(super) fn started(&self, st: &mut St, pid: &str, tid: &str, h: &Hub, sid: &str, mut f: Follow) {
        // set in an app in the moment it took
        if h.mode_by_user(sid) { f = Follow { by_hand: true, ..Default::default() }; }
        if let Some(t) = st.task_mut(pid, tid) { t.follow = f; }
        self.follow_all(st, pid);
    }
}
