//! The board as the apps get it, from what is kept and what the hubs say right now.

use super::state::{ProjRec, TaskRec};
use super::{no_project, no_task, Notice, Projects, St, WAKE_LIMIT};
use crate::acp::RpcResult;
use crate::handoff::words::key;
use crate::json::Value;
use crate::protocol::*;
use crate::rt;

/// A context this full (percent) is due for a fresh conversation.
const CROWDED: u64 = 70;

pub fn counts(p: &ProjRec) -> ProjectCounts {
    let mut c = ProjectCounts::default();
    for t in &p.tasks {
        *match t.task.status {
            ProjectTaskStatus::Working => &mut c.working,
            ProjectTaskStatus::WaitingOnYou => &mut c.waiting,
            ProjectTaskStatus::ReadyForReview => &mut c.review,
            ProjectTaskStatus::Done => &mut c.done,
        } += 1;
    }
    c
}

pub fn stats(p: &ProjRec) -> ProjectStats {
    p.tasks.iter().fold(ProjectStats::default(), |a, t| {
        let s = &t.task.stats;
        ProjectStats {
            turns: a.turns + s.turns, tools: a.tools + s.tools, active_ms: a.active_ms + s.active_ms, files: a.files + s.files, adds: a.adds + s.adds,
            dels: a.dels + s.dels, commits: a.commits + s.commits, checks_passed: a.checks_passed + s.checks_passed, checks_failed: a.checks_failed + s.checks_failed,
        }
    })
}

/// Which conversation of a project's this is, for a push about it.
#[derive(Clone, Debug)]
pub struct Place {
    pub project_id: String,
    pub project: String,
    pub task: Option<(String, String)>,
    /// the coordinator's last turn was the user's doing
    pub by_user: bool,
}

impl Projects {
    pub(super) fn is_busy(&self, agent: &str, sid: Option<&str>) -> bool { sid.is_some_and(|s| self.hubs.get(agent).is_some_and(|h| h.is_busy(s))) }

    pub(super) fn task_view(&self, t: &TaskRec) -> ProjectTask {
        ProjectTask { running: self.is_busy(&t.task.agent, t.task.session_id.as_deref()), ..t.task.clone() }
    }

    /// News is queued for the coordinator, but the wake limit has been reached.
    pub(super) fn wakes_held(p: &ProjRec) -> bool {
        p.wakes && p.wakes_used >= WAKE_LIMIT && !p.news.is_empty()
    }

    /// Whether task news cannot reach a working coordinator, so direct waiting/through notices fall back on.
    pub(super) fn coordinator_unavailable(&self, p: &ProjRec) -> bool {
        !p.wakes
            || Self::wakes_held(p)
            || p.coordinator.session_id.is_none()
            || self.hubs.get(&p.agent).is_none_or(|h| h.agent_state() != "ready")
    }

    pub(super) fn view(&self, p: &ProjRec) -> Project {
        let c = &p.coordinator;
        let pending = c.session_id.as_deref().and_then(|s| Some(self.hubs.get(&p.agent)?.pending_of(s).len())).unwrap_or(0) as u64;
        Project {
            id: p.id.clone(), name: p.name.clone(), tint: p.tint, agent: p.agent.clone(), cwd: p.cwd.clone(), workspace: p.workspace.clone(),
            coordinator: ProjectCoordinator {
                session_id: c.session_id.clone(), since: c.since, running: self.is_busy(&p.agent, c.session_id.as_deref()), pending, step: c.step.clone(),
                context_used: c.context_used, context_size: c.context_size,
                crowded: matches!((c.context_used, c.context_size), (Some(u), Some(s)) if s > 0 && u * 100 >= s * CROWDED),
                earlier: c.earlier.clone(), error: c.error.clone(),
            },
            tasks: p.tasks.iter().map(|t| self.task_view(t)).collect(), counts: counts(p), stats: stats(p), context: p.context.clone(), reports: p.reports.clone(),
            wakes: ProjectWakes { enabled: p.wakes, used: p.wakes_used, limit: WAKE_LIMIT, held: Self::wakes_held(p) },
            created_at: p.created_at, updated_at: p.updated_at,
        }
    }

    pub fn board(&self) -> ProjectsBoard { self.board_of(&self.lock()) }

    pub(super) fn board_of(&self, st: &St) -> ProjectsBoard {
        let waits = |p: &Project| p.counts.waiting + u64::from(p.coordinator.pending > 0);
        let mut projects: Vec<Project> = st.projects.iter().filter(|p| !p.archived()).map(|p| self.view(p)).collect();
        projects.sort_by_key(|p| (waits(p) == 0, std::cmp::Reverse(p.updated_at)));
        let mut archived: Vec<ArchivedProject> = st.projects.iter().filter_map(|p| Some(ArchivedProject {
            id: p.id.clone(), name: p.name.clone(), tint: p.tint, agent: p.agent.clone(), tasks: p.tasks.len() as u64, archived_at: p.archived_at?,
        })).collect();
        archived.sort_by_key(|a| std::cmp::Reverse(a.archived_at));
        ProjectsBoard { waiting: projects.iter().map(waits).sum(), projects, archived, updated_at: rt::now_ms() }
    }

    /// Something visible may have changed: the board goes out in a moment, once for all that comes together.
    pub(super) fn show(&self, st: &mut St) {
        if st.push_timer.is_some() { return; }
        let w = self.downgrade();
        st.push_timer = Some(rt::set_timeout(self.timing.push_ms, move || {
            let Some(p) = w.upgrade() else { return };
            let mut st = p.lock();
            st.push_timer = None;
            let mut b = p.board_of(&st);
            if let Some(last) = &st.sent {
                let at = std::mem::replace(&mut b.updated_at, last.updated_at);
                if b == *last { return; }
                b.updated_at = at;
            }
            (p.broadcast)(push("projects", &ProjectsPush { board: b.clone() }));
            st.sent = Some(b);
        }));
    }

    /// What is kept changed too.
    pub(super) fn changed(&self, st: &mut St) { self.save_soon(st); self.show(st); }

    pub(super) fn project_result(&self, st: &St, pid: &str) -> RpcResult {
        Ok(to_value(&ProjectResult { project: self.view(st.project(pid).ok_or_else(|| no_project(pid))?) }))
    }
    pub(super) fn task_result(&self, st: &St, pid: &str, tid: &str) -> RpcResult {
        let t = st.project(pid).ok_or_else(|| no_project(pid))?.task(tid).ok_or_else(|| no_task(tid))?;
        Ok(to_value(&ProjectTaskResult { task: self.task_view(t) }))
    }

    /// Marks a conversation list's sessions that belong to a project (session._leash.project).
    pub fn mark(&self, sessions: &mut Value) {
        let st = self.lock();
        let Some(list) = sessions.as_array_mut() else { return };
        for s in list.iter_mut() {
            let (agent, sid) = (s.at(&["_leash", "agent"]).to_js_string(), s.get("sessionId").to_js_string());
            let Some((p, tid)) = st.by_session.get(&key(&agent, &sid)).and_then(|(pid, tid)| Some((st.project(pid)?, tid))) else { continue };
            let current = match tid { Some(t) => p.task(t).and_then(|t| t.task.session_id.as_deref()), None => p.coordinator.session_id.as_deref() };
            let mut r = obj! { "id" => p.id.as_str(), "name" => p.name.as_str(), "earlier" => current != Some(sid.as_str()), "archived" => p.archived() };
            if let Some(t) = tid { r.set("taskId", t.as_str()); }
            let mut l = if s.get("_leash").is_object() { s.get("_leash").clone() } else { Value::object() };
            l.set("project", r);
            s.set("_leash", l);
        }
    }

    pub fn place(&self, agent: &str, sid: &str) -> Option<Place> {
        let st = self.lock();
        let (pid, tid) = st.by_session.get(&key(agent, sid))?;
        let p = st.project(pid)?;
        let by_user = match tid.as_deref() {
            None => p.coordinator.by_user,
            // An earlier task session is never prompted by the bridge, so any turn on it was started by the user.
            Some(t) => p.task(t).filter(|t| t.task.session_id.as_deref() == Some(sid)).map_or(true, |t| t.by_user),
        };
        Some(Place {
            project_id: p.id.clone(), project: p.name.clone(), by_user,
            task: tid.as_deref().and_then(|t| p.task(t)).map(|t| (t.task.id.clone(), t.task.title.clone())),
        })
    }

    fn alerted(&self, t: &TaskRec, at: u64) -> bool {
        t.task.session_id.as_deref().and_then(|s| self.hubs.get(&t.task.agent)?.session_view(s)).is_some_and(|v| v.end_noticed_at.is_some_and(|n| n >= at))
    }

    /// What a notice said still holds, and no device alerted about it itself (bridge/noticed with a task's conversation).
    pub fn still(&self, n: &Notice) -> bool {
        let st = self.lock();
        let open = |pid: &str| st.project(pid).filter(|p| !p.archived());
        match n {
            Notice::Waiting { project_id, task_id, at, .. } => open(project_id).and_then(|p| p.task(task_id)).is_some_and(|t| t.task.wait.as_ref().is_some_and(|w| w.at == *at) && !self.alerted(t, *at)),
            Notice::Through { project_id, at, .. } => open(project_id).is_some_and(|p| !p.batch && !p.tasks.iter().any(|t| self.alerted(t, *at))),
        }
    }
}
