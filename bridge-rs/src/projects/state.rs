//! What is kept of projects (projects.json) and what only the running bridge knows. A project's notes and its reports are
//! files of their own in projects/<id>/.

use super::turns::Live;
use super::{Projects, St};
use crate::config::write_private;
use crate::json::{self, Value};
use crate::platform::{self, Platform};
use crate::protocol::*;
use crate::rt;
use crate::text::js_len;
use serde::{Deserialize, Serialize};
use std::sync::{Arc, Mutex};

pub const MAX_ENTRIES: usize = 100;
pub const MAX_SPANS: usize = 40;
pub const MAX_OUTPUTS: usize = 80;
/// The most a project's notes may be (characters).
pub const MAX_NOTES: usize = 64 * 1024;

/// The git side of a task's worktree, on the computer of the agent it was made for.
#[derive(Serialize, Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct Tree {
    pub agent: String,
    /// Desktop peer id when the worktree lives on a desktop local workspace instead of the agent host.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub peer_id: Option<String>,
    /// the project's checkout it belongs to
    pub root: String,
    /// where the task works in it
    pub cwd: String,
    pub base_head: String,
}

/// How a task's permission mode goes with its coordinator's approve-all (approve.rs).
#[derive(Serialize, Deserialize, Clone, Debug, Default, PartialEq)]
#[serde(rename_all = "camelCase", default)]
pub struct Follow {
    /// the user set its mode: the coordinator's leaves it alone
    pub by_hand: bool,
    /// the bridge put its conversation on approve-all and has not taken it off again
    pub on: bool,
    /// the mode it was in before
    #[serde(skip_serializing_if = "Option::is_none")]
    pub before: Option<String>,
}
impl Follow { fn is_plain(&self) -> bool { *self == Follow::default() } }

#[derive(Serialize, Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct TaskRec {
    pub task: ProjectTask,
    pub entries: Vec<ProjectEntry>,
    pub brief: String,
    /// where its agent works (on that agent's computer)
    pub cwd: String,
    /// It works in `cwd` through the Leash app on the bridge's own computer, as its agent does not see that computer's files
    /// (own.rs). Only in a project that is bound to no computer; what a bound one's tasks get is in `ProjRec.workspace`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace: Option<SessionWorkspaceRef>,
    /// its conversation has the brief
    pub briefed: bool,
    /// when its agent got it
    pub since: Millis,
    pub tree: Option<Tree>,
    /// files counted in its stats
    pub paths: Vec<String>,
    /// `summary` is the coordinator's
    pub summed_up: bool,
    /// the user or the coordinator put it where it is: the end of a turn under way does not move it
    pub marked: bool,
    #[serde(default, skip_serializing_if = "Follow::is_plain")]
    pub follow: Follow,
    /// one change of its mode at a time
    #[serde(skip)]
    pub follow_turn: Arc<Mutex<()>>,
    #[serde(skip)]
    pub live: Option<Live>,
    /// (turn_start, turn_seq) of the last turn that ended
    #[serde(skip)]
    pub ended: (u64, u64),
    /// its conversation is being made; called_off: it was stopped before it had the brief
    #[serde(skip)]
    pub starting: bool,
    #[serde(skip)]
    pub called_off: bool,
    /// prompts queued for the hub (between send_task and its return); the bool marks the initial brief
    #[serde(skip)]
    pub sending: Vec<(rt::Cancel, bool)>,
    /// its worktree is being merged or removed
    #[serde(skip)]
    pub tidying: bool,
    /// the turn under way (or just ended) had a message directly from the user
    #[serde(skip)]
    pub by_user: bool,
    /// the user sent a reply/prompt queued for this task's next turn
    #[serde(skip)]
    pub user_sent: bool,
}

impl TaskRec {
    pub fn id(&self) -> &str { &self.task.id }
    pub fn waits_for_answer(&self) -> bool { self.task.wait.as_ref().is_some_and(|w| w.request_key.is_some()) }
    /// Its agent is at it, or would be if the user answered it.
    pub fn under_way(&self) -> bool { self.task.status == ProjectTaskStatus::Working || self.waits_for_answer() }
    /// It is being started or handed on, or its worktree is going.
    pub fn moving(&self) -> bool { self.starting || self.tidying || self.task.handoff.is_some() }
    pub fn tree_is_active(&self) -> bool { self.task.worktree.as_ref().is_some_and(|w| w.state == ProjectWorktreeState::Active) }
    /// Its conversation works in a worktree that is gone: it cannot go on there.
    pub fn homeless(&self) -> bool { !self.tree_is_active() && self.tree.as_ref().is_some_and(|t| t.cwd == self.cwd && (t.agent == self.task.agent || self.workspace.is_some())) }

    pub fn entry(&mut self, kind: ProjectEntryKind, fill: impl FnOnce(&mut ProjectEntry)) {
        let mut e = ProjectEntry { id: crate::crypto::random_hex(5), at: rt::now_ms(), kind, agent: None, text: None, work: None, status: None, reason: None, to: None };
        fill(&mut e);
        self.entries.push(e);
        if self.entries.len() > MAX_ENTRIES { let n = self.entries.len() - MAX_ENTRIES; self.entries.drain(..n); }
    }

    /// Where it stands now.
    pub fn stand(&mut self, status: ProjectTaskStatus, wait: Option<ProjectTaskWait>) {
        let t = &mut self.task;
        if t.status != status || t.wait.as_ref().map(|w| w.reason) != wait.as_ref().map(|w| w.reason) { t.status_at = rt::now_ms(); }
        t.status = status;
        t.wait = wait;
    }
    /// The same, with a line in its record (not for what the user answers with a tap).
    pub fn stand_noted(&mut self, status: ProjectTaskStatus, wait: Option<ProjectTaskWait>) {
        let (reason, text) = (wait.as_ref().map(|w| w.reason), wait.as_ref().and_then(|w| w.detail.clone()));
        self.stand(status, wait);
        self.entry(ProjectEntryKind::Status, |e| { e.status = Some(status); e.reason = reason; e.text = text; });
    }
}

pub fn wait(reason: ProjectWaitReason, detail: Option<String>) -> Option<ProjectTaskWait> {
    Some(ProjectTaskWait { reason, at: rt::now_ms(), request_key: None, detail: detail.filter(|d| !d.is_empty()) })
}

#[derive(Serialize, Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct CoordRec {
    pub session_id: Option<String>,
    pub cwd: String,
    pub since: Millis,
    pub step: String,
    pub context_used: Option<Count>,
    pub context_size: Option<Count>,
    pub earlier: Vec<ProjectPastSession>,
    pub error: Option<BoardProblem>,
    /// the user's first message, until a conversation has it
    pub goal: Option<String>,
    /// it has had a turn (an agent may not keep a conversation that has not)
    pub used: bool,
    /// the notes frozen into this conversation's system prompt (clipped); None for conversations from before this change
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub prompt_notes: Option<String>,
    /// the revision `prompt_notes` came from
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub prompt_notes_revision: Option<Count>,
    /// the latest revision of the notes known to be in this conversation's active context
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub seen_notes_revision: Option<Count>,
    /// the user has this conversation on approve-all, and so the project's tasks (approve.rs). Kept to tell after a restart
    /// whether the agent brought it back that way; an agent that did not ends it.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub approve_all: bool,
    /// bumped on compaction or history cut so an in-flight prompt started earlier does not claim its notes survived
    #[serde(skip)]
    pub context_gen: u64,
    /// notes revision currently in flight at `context_gen` (avoids repeating on a mid-turn steer)
    #[serde(skip)]
    pub inflight_notes: Option<(u64, Count)>,
    #[serde(skip)]
    pub starting: bool,
    /// the turn under way (its start) and whether the user started it
    #[serde(skip)]
    pub turn: u64,
    #[serde(skip)]
    pub by_user: bool,
    /// the turn about to start has the goal, the user's words
    #[serde(skip)]
    pub goal_sent: bool,
    /// prompts queued for the hub (between send_coordinator and its return)
    #[serde(skip)]
    pub sending: Vec<rt::Cancel>,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct ProjRec {
    pub id: String,
    pub name: String,
    pub tint: ProjectTint,
    pub agent: String,
    pub cwd: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace: Option<SessionWorkspaceRef>,
    pub coordinator: CoordRec,
    pub tasks: Vec<TaskRec>,
    pub context: ProjectContextInfo,
    /// the last revision of the notes the user wrote
    pub user_revision: Count,
    pub reports: Vec<ProjectReportHead>,
    pub wakes: bool,
    pub wakes_used: Count,
    /// tasks whose news the coordinator has not had
    pub news: Vec<String>,
    pub archived_at: Option<Millis>,
    pub created_at: Millis,
    pub updated_at: Millis,
    /// tasks have been at work since the user was last told that all are through
    pub batch: bool,
    #[serde(skip)]
    pub notes: String,
    #[serde(skip)]
    pub wake_timer: Option<u64>,
}

impl ProjRec {
    pub fn task(&self, tid: &str) -> Option<&TaskRec> { self.tasks.iter().find(|t| t.task.id == tid) }
    pub fn task_mut(&mut self, tid: &str) -> Option<&mut TaskRec> { self.tasks.iter_mut().find(|t| t.task.id == tid) }
    pub fn archived(&self) -> bool { self.archived_at.is_some() }
    /// Something worth noticing happened (the board's order goes by it).
    pub fn touch(&mut self) { self.updated_at = rt::now_ms(); }
    /// Session workspace binding for a conversation working in `cwd` (either the project root or a task's worktree).
    pub fn workspace_for(&self, cwd: &str) -> Option<SessionWorkspaceRef> {
        let ws = self.workspace.as_ref()?;
        let root = if cwd.trim().is_empty() { ws.root.clone() } else { cwd.to_string() };
        Some(SessionWorkspaceRef { root, ..ws.clone() })
    }
}

/// The notes' info for a new text.
pub fn context_info(text: &str, revision: Count, by: Option<ProjectAuthor>) -> ProjectContextInfo {
    let preview = text.lines().map(str::trim).filter(|l| !l.is_empty()).take(4).collect::<Vec<_>>().join("\n");
    ProjectContextInfo { revision, chars: js_len(text) as u64, preview: crate::handoff::words::clip_str(&preview, 280), updated_at: by.map(|_| rt::now_ms()), by }
}

impl Projects {
    fn path(&self, parts: &[&str]) -> Option<String> {
        let dir = self.dir.as_deref()?;
        Some(platform::join(Platform::current(), &[&[dir], parts].concat()))
    }

    /// Reads projects.json. What the last run was in the middle of did not finish: those tasks wait for the user, and
    /// their news goes to the coordinator.
    pub(super) fn load(&self) {
        let mut st = self.lock();
        let Some(file) = self.path(&["projects.json"]) else { return };
        let Ok(text) = std::fs::read_to_string(&file) else { return };
        let Ok(data) = json::parse(&text) else {
            let aside = format!("{}.unreadable-{}", file, rt::now_ms());
            self.log(format!("projects: {} cannot be read; it is kept as {}", file, aside));
            let _ = std::fs::rename(&file, aside);
            return;
        };
        if let Some(k) = data.get("key").as_str().filter(|k| !k.is_empty()) { st.key = k.to_string(); }
        for v in data.get("projects").items() {
            let mut p: ProjRec = match from_value(v) {
                Ok(p) => p,
                Err(e) => { self.log(format!("projects: one cannot be read and is left as it is: {}", e)); st.unread.push(v.clone()); continue; }
            };
            if let Some(notes) = self.path(&["projects", &p.id, "context.md"]).and_then(|f| std::fs::read_to_string(f).ok()) {
                // edited outside of Leash meanwhile
                if js_len(&notes) as u64 != p.context.chars { p.context = context_info(&notes, p.context.revision + 1, Some(ProjectAuthor::You)); p.user_revision = p.context.revision; }
                p.notes = notes;
            }
            if !p.coordinator.used { p.coordinator.session_id = None; }
            let mut cut = Vec::new();
            for t in p.tasks.iter_mut() {
                let at = t.task.updated_at;
                for s in t.task.spans.iter_mut().filter(|s| s.end.is_none()) { s.end = Some(at.max(s.start)); }
                let was = t.under_way() || t.task.handoff.take().is_some();
                t.task.running = false;
                if was { t.stand_noted(ProjectTaskStatus::WaitingOnYou, wait(ProjectWaitReason::Stopped, None)); cut.push(t.task.id.clone()); }
            }
            if !p.archived() { for id in cut { if !p.news.contains(&id) { p.news.push(id); } } }
            Self::index(&mut st, &p);
            st.projects.push(p);
        }
        if self.reconcile_stats(&mut st) { self.save_soon(&mut st); }
    }

    pub(super) fn save_soon(&self, st: &mut St) {
        if self.dir.is_none() || st.save_timer.is_some() { return; }
        let w = self.downgrade();
        st.save_timer = Some(rt::set_timeout(self.timing.save_ms, move || { if let Some(p) = w.upgrade() { p.save_now(); } }));
    }

    pub fn save_now(&self) {
        let _one = self.saving.lock().unwrap();
        let Some(file) = self.path(&["projects.json"]) else { return };
        let data = {
            let mut st = self.lock();
            if let Some(id) = st.save_timer.take() { rt::clear_timer(id); }
            let mut all: Vec<Value> = st.projects.iter().map(to_value).collect();
            all.extend(st.unread.iter().cloned());
            obj! { "version" => 1, "key" => st.key.as_str(), "projects" => all }
        };
        self.write_file(&file, &data.to_json());
    }

    /// The whole file or none of it.
    fn write_file(&self, file: &str, text: &str) -> bool {
        let r = (|| -> std::io::Result<()> {
            if let Some(dir) = std::path::Path::new(file).parent() { std::fs::create_dir_all(dir)?; }
            let tmp = format!("{}.tmp", file);
            write_private(&tmp, text)?;
            std::fs::rename(&tmp, file)
        })();
        if let Err(e) = &r { self.log(format!("projects: cannot save {}: {}", file, e)); }
        r.is_ok()
    }

    pub(super) fn set_notes(&self, p: &mut ProjRec, text: &str, by: ProjectAuthor) {
        p.notes = text.to_string();
        p.context = context_info(text, p.context.revision + 1, Some(by));
        if by == ProjectAuthor::You { p.user_revision = p.context.revision; }
        if let Some(f) = self.path(&["projects", &p.id, "context.md"]) { self.write_file(&f, text); }
    }

    pub(super) fn keep_report(&self, st: &mut St, pid: &str, r: ProjectReport) {
        match self.path(&["projects", pid, "reports", &format!("{}.json", r.head.id)]) {
            Some(f) => { self.write_file(&f, &to_value(&r).to_json()); }
            None => { st.reports.insert(r.head.id.clone(), r); }
        }
    }
    pub(super) fn read_report(&self, st: &St, pid: &str, rid: &str) -> Option<ProjectReport> {
        if let Some(r) = st.reports.get(rid) { return Some(r.clone()); }
        // rid is one of the project's own (the caller looked it up)
        let text = std::fs::read_to_string(self.path(&["projects", pid, "reports", &format!("{}.json", rid)])?).ok()?;
        from_value(&json::parse(&text).ok()?).ok()
    }
}
