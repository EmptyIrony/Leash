//! The apps' projects/* calls.

use super::state::{context_info, CoordRec, ProjRec, MAX_NOTES};
use super::tasks::Say;
use super::{params, Projects};
use crate::acp::{RpcError, RpcResult};
use crate::handoff::words::{clip_str, extra_blocks};
use crate::json::Value;
use crate::protocol::*;
use crate::rt;
use crate::text::js_len;

const TINTS: [ProjectTint; 6] = [ProjectTint::Indigo, ProjectTint::Cyan, ProjectTint::Mint, ProjectTint::Amber, ProjectTint::Coral, ProjectTint::Magenta];

fn named(name: &str) -> RpcResult<String> {
    let n = clip_str(name, 80);
    if n.is_empty() { Err(RpcError::new(-32602, "a project needs a name")) } else { Ok(n) }
}
fn notes_fit(text: &str) -> RpcResult<()> {
    if js_len(text) > MAX_NOTES { Err(RpcError::new(-32602, format!("the notes may have {} characters at most", MAX_NOTES))) } else { Ok(()) }
}

impl Projects {
    pub fn handle(&self, method: &str, p: &Value) -> RpcResult {
        match method {
            "projects/list" => Ok(to_value(&ProjectsResult { board: self.board() })),
            "projects/create" => self.create(params(p)?),
            "projects/update" => self.update(params(p)?),
            "projects/archive" => self.archive(&params::<ProjectIdParams>(p)?.project_id),
            "projects/restore" => {
                let id = params::<ProjectIdParams>(p)?.project_id;
                let mut st = self.lock();
                let x = st.project_mut(&id).ok_or_else(|| super::no_project(&id))?;
                if x.archived_at.take().is_some() { x.touch(); }
                if let Some(sid) = x.coordinator.session_id.clone() {
                    if let Some(h) = self.hubs.get(&x.agent) {
                        h.mark_project(&sid, Some(&id));
                        self.grant_coordinator(h, x, &sid);
                    }
                }
                self.start_coordinator(&mut st, &id);
                self.follow_all(&st, &id);
                self.changed(&mut st);
                self.project_result(&st, &id)
            }
            "projects/resume" => {
                let id = params::<ProjectIdParams>(p)?.project_id;
                let mut st = self.lock();
                self.open(&mut st, &id)?;
                self.stepped_in(&mut st, &id);
                // one that could not start gets another try
                self.start_coordinator(&mut st, &id);
                self.project_result(&st, &id)
            }
            "projects/coordinatorReset" => self.reset_coordinator(&params::<ProjectIdParams>(p)?.project_id),
            "projects/context" => {
                let id = params::<ProjectIdParams>(p)?.project_id;
                let st = self.lock();
                Ok(notes_result(st.project(&id).ok_or_else(|| super::no_project(&id))?))
            }
            "projects/contextSet" => {
                let q: ProjectContextSetParams = params(p)?;
                notes_fit(&q.markdown)?;
                let mut st = self.lock();
                let x = self.open(&mut st, &q.project_id)?;
                if q.revision != x.context.revision { return Err(RpcError::of(-32056, CallFailure::ContextChanged, "the notes have changed since")); }
                if q.markdown != x.notes { self.set_notes(x, &q.markdown, ProjectAuthor::You); x.touch(); }
                let r = notes_result(x);
                self.changed(&mut st);
                Ok(r)
            }
            "projects/task" => {
                let q: ProjectTaskParams = params(p)?;
                let st = self.lock();
                let x = st.project(&q.project_id).ok_or_else(|| super::no_project(&q.project_id))?;
                let t = x.task(&q.task_id).ok_or_else(|| super::no_task(&q.task_id))?;
                Ok(to_value(&ProjectTaskDetail { task: self.task_view(t), entries: t.entries.clone() }))
            }
            "projects/taskReply" => {
                let q: ProjectTaskReplyParams = params(p)?;
                let (text, extra) = (clip_str(q.text.as_deref().unwrap_or(""), 100_000), extra_blocks(q.images.as_deref().unwrap_or(&[]), q.attachments.as_deref().unwrap_or(&[])));
                if text.is_empty() && extra.blocks.is_empty() { return Err(RpcError::new(-32602, "nothing to say")); }
                self.say(&q.project_id, &q.task_id, Say { by: ProjectAuthor::You, text, extra: extra.blocks })?;
                self.task_result(&self.lock(), &q.project_id, &q.task_id)
            }
            "projects/taskStop" => {
                let q: ProjectTaskParams = params(p)?;
                self.stop_task(&q.project_id, &q.task_id)?;
                self.task_result(&self.lock(), &q.project_id, &q.task_id)
            }
            "projects/taskStatus" => {
                let q: ProjectTaskStatusParams = params(p)?;
                if !matches!(q.status, ProjectTaskStatus::Done | ProjectTaskStatus::ReadyForReview) { return Err(RpcError::new(-32602, "a task is marked done or readyForReview")); }
                self.put(&q.project_id, &q.task_id, q.status, None, None)?;
                self.task_result(&self.lock(), &q.project_id, &q.task_id)
            }
            "projects/taskHandoff" => self.hand_off(params(p)?),
            "projects/taskWorktree" => self.end_worktree(params(p)?),
            "projects/report" => {
                let q: ProjectReportParams = params(p)?;
                let st = self.lock();
                let x = st.project(&q.project_id).ok_or_else(|| super::no_project(&q.project_id))?;
                let r = if x.reports.iter().any(|r| r.id == q.report_id) { self.read_report(&st, &q.project_id, &q.report_id) } else { None };
                r.map(|r| to_value(&r)).ok_or_else(|| RpcError::of(-32055, CallFailure::NoReport, format!("no report {}", q.report_id)))
            }
            _ => Err(RpcError::new(-32601, format!("Method not found: {}", method))),
        }
    }

    /// Returns at once: the coordinator's conversation starts in the background.
    fn create(&self, q: ProjectCreateParams) -> RpcResult {
        let name = named(&q.name)?;
        let notes = q.context.unwrap_or_default();
        notes_fit(&notes)?;
        let h = self.hub(&q.agent)?;
        let now = rt::now_ms();
        let workspace = q.workspace.map(|mut ws| {
            ws.root = ws.root.trim().to_string();
            ws
        });
        if let Some(ws) = &workspace {
            if ws.peer_id.trim().is_empty() || ws.root.is_empty() {
                return Err(RpcError::new(-32602, "workspace needs peerId and root"));
            }
        }
        let cwd = workspace.as_ref().map(|ws| ws.root.clone())
            .or_else(|| q.cwd.map(|c| c.trim().to_string()).filter(|c| !c.is_empty()))
            .unwrap_or_else(|| h.home.clone());
        let mut st = self.lock();
        let id = loop { let id = crate::crypto::random_hex(4); if st.project(&id).is_none() { break id; } };
        let mut p = ProjRec {
            id: id.clone(), name, tint: q.tint.unwrap_or(TINTS[st.projects.len() % TINTS.len()]), agent: h.id.clone(), cwd: cwd.clone(), workspace,
            coordinator: CoordRec {
                session_id: None, cwd, since: now, step: String::new(), context_used: None, context_size: None, earlier: vec![], error: None,
                goal: q.goal.map(|g| g.trim().to_string()).filter(|g| !g.is_empty()), used: false,
                prompt_notes: None, prompt_notes_revision: None, seen_notes_revision: None, approve_all: false, context_gen: 0, inflight_notes: None,
                starting: false, turn: 0, by_user: false, goal_sent: false, sending: vec![],
            },
            tasks: vec![], context: context_info("", 0, None), user_revision: 0, reports: vec![], wakes: true, wakes_used: 0, news: vec![], archived_at: None,
            created_at: now, updated_at: now, batch: false, notes: String::new(), wake_timer: None,
        };
        if !notes.trim().is_empty() { self.set_notes(&mut p, &notes, ProjectAuthor::You); }
        st.projects.push(p);
        self.start_coordinator(&mut st, &id);
        self.project_result(&st, &id)
    }

    fn update(&self, q: ProjectUpdateParams) -> RpcResult {
        let name = q.name.as_deref().map(named).transpose()?;
        let mut st = self.lock();
        let p = self.open(&mut st, &q.project_id)?;
        if let Some(n) = name { p.name = n; }
        if let Some(t) = q.tint { p.tint = t; }
        if let Some(mut ws) = q.workspace {
            ws.root = ws.root.trim().to_string();
            if !ws.peer_id.trim().is_empty() && !ws.root.is_empty() {
                p.cwd = ws.root.clone();
                p.workspace = Some(ws);
            }
        } else if let Some(c) = q.cwd.map(|c| c.trim().to_string()).filter(|c| !c.is_empty()) {
            p.cwd = c.clone();
            if let Some(ws) = &mut p.workspace { ws.root = c; }
        }
        if let Some(w) = q.wakes { p.wakes = w; if !w { p.news.clear(); } }
        p.touch();
        self.changed(&mut st);
        self.project_result(&st, &q.project_id)
    }

    /// Everything in it stops; nothing is deleted.
    fn archive(&self, pid: &str) -> RpcResult {
        let mut st = self.lock();
        let p = st.project_mut(pid).ok_or_else(|| super::no_project(pid))?;
        let mut busy: Vec<(String, String)> = vec![];
        let mut handing: Vec<String> = vec![];
        let mut cancels: Vec<rt::Cancel> = vec![];
        if !p.archived() {
            p.archived_at = Some(rt::now_ms());
            p.touch();
            p.news.clear();
            p.batch = false;
            if let Some(t) = p.wake_timer.take() { rt::clear_timer(t); }
            cancels.extend(std::mem::take(&mut p.coordinator.sending));
            if let Some(sid) = p.coordinator.session_id.as_deref() {
                if let Some(h) = self.hubs.get(&p.agent) { h.mark_project(sid, None); }
            }
            busy.extend(p.coordinator.session_id.clone().map(|s| (p.agent.clone(), s)));
            for t in p.tasks.iter_mut() {
                let pending = std::mem::take(&mut t.sending);
                let had_pending = !pending.is_empty();
                let had_brief = pending.iter().any(|(_, b)| *b);
                cancels.extend(pending.into_iter().map(|(c, _)| c));
                let is_busy = t.task.session_id.as_deref().is_some_and(|sid| self.hubs.get(&t.task.agent).is_some_and(|h| h.is_busy(sid)));
                if let Some(sid) = t.task.session_id.clone() {
                    if t.task.handoff.is_some() { handing.push(sid.clone()); }
                    if is_busy { busy.push((t.task.agent.clone(), sid)); }
                }
                if t.starting || t.task.handoff.is_some() || (had_pending && !is_busy && t.under_way()) {
                    t.task.handoff = None;
                    t.called_off = t.starting;
                    if had_brief && !is_busy && t.task.stats.turns == 0 && t.live.is_none() { t.briefed = false; }
                    t.stand_noted(ProjectTaskStatus::WaitingOnYou, super::state::wait(ProjectWaitReason::Stopped, None));
                }
            }
        }
        self.changed(&mut st);
        let r = to_value(&ProjectsResult { board: self.board_of(&st) });
        let conversations: Vec<(String, String)> = st.by_session.iter().filter(|(_, (p, _))| p == pid)
            .filter_map(|(k, _)| k.split_once(' ')).map(|(agent, sid)| (agent.to_string(), sid.to_string())).collect();
        drop(st);
        for c in cancels { c.cancel(); }
        for sid in handing { self.asker.abort(&sid, "the project was archived"); }
        for (agent, sid) in busy { if let Some(h) = self.hubs.get(&agent).filter(|h| h.is_busy(&sid)) { let _ = h.cancel(&sid); } }
        // after the turns, which could start another command
        for (agent, sid) in conversations { if let Some(h) = self.hubs.get(&agent) { h.abandoned(&sid, None, None); } }
        Ok(r)
    }
}

fn notes_result(p: &ProjRec) -> Value { to_value(&ProjectContextResult { markdown: p.notes.clone(), info: p.context.clone() }) }
