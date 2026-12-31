//! Projects (bridge-rs/src/projects) as the apps get them: one long-running coordinator conversation per project that
//! hands work to parallel tasks, each a conversation of its own. The `projects` push and `ready`'s `projects` carry
//! [`ProjectsBoard`], everything the apps list; long texts (the shared notes, a task's answers, a report's body) are
//! asked for one at a time (`projects/context`, `projects/task`, `projects/report`). The coordinator's own chat is an
//! ordinary conversation (`bridge/attach`, `session/prompt` with its `sessionId`).

use super::{BoardProblem, BoardWork, Count, Millis, SessionWorkspaceRef, TeamAttachment, TeamImage};
use serde::{Deserialize, Serialize};
use typeshare_annotation::typeshare;

/// A project's colour, a role of the apps' own palettes.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum ProjectTint {
    Indigo,
    Cyan,
    Mint,
    Amber,
    Coral,
    Magenta,
}

/// Where a task stands.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum ProjectTaskStatus {
    /// Its agent is at it (or about to be).
    Working,
    /// It cannot go on without the user: `wait` says why.
    WaitingOnYou,
    /// Its agent is through; the user or the coordinator checks it.
    ReadyForReview,
    Done,
}

/// Why a task waits on the user.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum ProjectWaitReason {
    /// A tool needs the user's permission (`requestKey`: the request in `pending`).
    Permission,
    /// The agent asked the user a question with a form (`requestKey`).
    Question,
    /// A choice the user has to make (`detail`: what, in the coordinator's words).
    Decision,
    /// Its turn failed (`detail`: the agent's words).
    Failed,
    /// Its agent is not running.
    AgentDown,
    /// Its turn was stopped before it was through (by the user, or by a restart).
    Stopped,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectTaskWait {
    pub reason: ProjectWaitReason,
    pub at: Millis,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub request_key: Option<String>,
    /// The agent's or the coordinator's own words, shown as they are.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
}

/// Where a task's agent works.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum ProjectIsolation {
    /// In the project's folder, with everyone else.
    Shared,
    /// In a git worktree of its own (`worktree`).
    Worktree,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum ProjectWorktreeState {
    /// It is there, with its branch.
    Active,
    /// Its branch was merged into the project's folder and the worktree removed.
    Merged,
    /// It was removed without a merge (the user said so).
    Removed,
}

/// A task's own git worktree.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectWorktree {
    pub path: String,
    pub branch: String,
    /// The branch (or commit) of the project's folder it started from.
    pub base: String,
    pub state: ProjectWorktreeState,
    /// Commits on its branch that the base does not have.
    pub ahead: Count,
    /// It has changes that are not committed.
    pub dirty: bool,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum ProjectOutputKind {
    /// A file it made or changed (`target`: its path).
    File,
    /// A git commit (`target`: its hash).
    Commit,
    /// A git branch (`target`: its name).
    Branch,
    /// A plan, a study, a report in Markdown (`target`: its path).
    Doc,
    /// A test, build or lint run (`target`: the command; `passed`).
    Check,
    /// A web address (`target`).
    Link,
}

/// Something a task produced.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectOutput {
    pub id: String,
    pub kind: ProjectOutputKind,
    pub label: String,
    pub target: String,
    pub at: Millis,
    /// file: lines added and removed so far.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub adds: Option<Count>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub dels: Option<Count>,
    /// check: how it went.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub passed: Option<bool>,
}

/// One turn's stretch of time (`end` absent: it is still going).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectSpan {
    pub start: Millis,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub end: Option<Millis>,
}

/// What a task's turns came to, or a whole project's.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct ProjectStats {
    pub turns: Count,
    pub tools: Count,
    /// Time its agents worked (parallel turns each count; a turn under way counts once it ends).
    pub active_ms: Millis,
    /// Files changed, and the lines.
    pub files: Count,
    pub adds: Count,
    pub dels: Count,
    pub commits: Count,
    pub checks_passed: Count,
    pub checks_failed: Count,
}

/// A conversation a task or a coordinator moved on from.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectPastSession {
    pub agent: String,
    pub session_id: String,
    pub since: Millis,
    pub until: Millis,
}

/// A task on its way to another agent: the one that has it is writing its handoff note.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectHandoff {
    pub to: String,
    pub at: Millis,
}

/// One piece of a project's work, in a conversation of its own.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectTask {
    pub id: String,
    pub title: String,
    /// Who has it.
    pub agent: String,
    /// Its conversation (absent while it is being started).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub session_id: Option<String>,
    /// Conversations it had with other agents before, oldest first.
    pub earlier: Vec<ProjectPastSession>,
    pub status: ProjectTaskStatus,
    /// When it came to that status.
    pub status_at: Millis,
    /// waitingOnYou: why.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub wait: Option<ProjectTaskWait>,
    /// Its conversation is in a turn.
    pub running: bool,
    /// Its latest news in a line, in its agent's words ("" before there are any).
    pub step: String,
    /// What came of it, in a few lines (the coordinator's words, else the start of its agent's last answer).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub summary: Option<String>,
    pub isolation: ProjectIsolation,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub worktree: Option<ProjectWorktree>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub handoff: Option<ProjectHandoff>,
    /// Newest first.
    pub outputs: Vec<ProjectOutput>,
    /// Its turns, oldest first (the last 40).
    pub spans: Vec<ProjectSpan>,
    pub stats: ProjectStats,
    pub created_at: Millis,
    pub updated_at: Millis,
}

/// How many of a project's tasks stand where.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct ProjectCounts {
    pub working: Count,
    pub waiting: Count,
    pub review: Count,
    pub done: Count,
}

/// The conversation the user talks to a project through.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectCoordinator {
    /// Absent while it is being started, or when it could not be (`error`).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub session_id: Option<String>,
    /// When this conversation began.
    pub since: Millis,
    pub running: bool,
    /// Requests in it that wait for the user.
    pub pending: Count,
    /// Its last answer's first line ("" before there is one).
    pub step: String,
    /// Tokens in its context and the most it takes, when its agent says.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub context_used: Option<Count>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub context_size: Option<Count>,
    /// Its context is filling up: time for a fresh conversation (`projects/coordinatorReset`).
    pub crowded: bool,
    /// The conversations it had before, oldest first.
    pub earlier: Vec<ProjectPastSession>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<BoardProblem>,
}

/// Who wrote something.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum ProjectAuthor {
    You,
    Coordinator,
}

/// A project's shared notes without their text (`projects/context` has it).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectContextInfo {
    /// Goes up with every change; `projects/contextSet` names the one it was edited from.
    pub revision: Count,
    pub chars: Count,
    /// How they start.
    pub preview: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub updated_at: Option<Millis>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub by: Option<ProjectAuthor>,
}

/// News of tasks that reaches the coordinator on its own, as a prompt from the bridge.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectWakes {
    pub enabled: bool,
    /// Prompts of that kind in a row since the user last stepped in, and the most before they wait.
    pub used: Count,
    pub limit: Count,
    /// There is news, but the limit is reached: `projects/resume` (or a message to the coordinator) lets it through.
    pub held: bool,
}

/// A report the coordinator wrote, without its body.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectReportHead {
    pub id: String,
    pub at: Millis,
    pub title: String,
    /// What it comes to, in a sentence.
    pub headline: String,
}

/// A project: its coordinator, its tasks, its notes and its reports.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Project {
    pub id: String,
    pub name: String,
    pub tint: ProjectTint,
    /// The coordinator's agent, and its tasks' unless the user names another.
    pub agent: String,
    /// Its folder on that agent's computer (or on `workspace`'s desktop peer when bound to a local workspace).
    pub cwd: String,
    /// Desktop local workspace binding when this project runs on a desktop client's local folder.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace: Option<SessionWorkspaceRef>,
    pub coordinator: ProjectCoordinator,
    /// In the order they were started.
    pub tasks: Vec<ProjectTask>,
    pub counts: ProjectCounts,
    pub stats: ProjectStats,
    pub context: ProjectContextInfo,
    /// Newest first.
    pub reports: Vec<ProjectReportHead>,
    pub wakes: ProjectWakes,
    pub created_at: Millis,
    /// The last change worth noticing (a task's status, a report, a message; not every step).
    pub updated_at: Millis,
}

/// An archived project, as the list of them shows it.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ArchivedProject {
    pub id: String,
    pub name: String,
    pub tint: ProjectTint,
    pub agent: String,
    pub tasks: Count,
    pub archived_at: Millis,
}

/// Every project, for the apps to draw from.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectsBoard {
    /// Those with something waiting on the user first, then by `updatedAt`, newest first.
    pub projects: Vec<Project>,
    /// Newest first.
    pub archived: Vec<ArchivedProject>,
    /// Tasks (and coordinators) waiting on the user, over all projects.
    pub waiting: Count,
    pub updated_at: Millis,
}

/// The `projects` push: something in them changed.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectsPush {
    pub board: ProjectsBoard,
}

/// The project a conversation belongs to (`SessionEntry.project`).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SessionProjectRef {
    pub id: String,
    pub name: String,
    /// The task it is the conversation of (absent: it is the coordinator's).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub task_id: Option<String>,
    /// An earlier conversation of the coordinator's or the task's.
    pub earlier: bool,
    pub archived: bool,
}

// ------------------------------------------------------------------ in a conversation

/// Who a prompt in a project's conversation came from, when it was not typed there by the user.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum ProjectNoteKind {
    /// The bridge briefed the conversation (a coordinator's start, with the notes and the tasks so far).
    Start,
    /// The coordinator gave the task out.
    Brief,
    /// The coordinator said something to the task.
    Message,
    /// The user said something to the task from the project (not in the conversation itself).
    Reply,
    /// The bridge told the coordinator what became of tasks (`events`).
    Events,
    /// Another agent handed the task on with a note.
    Handoff,
}

/// A task's news as the coordinator was told.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectEvent {
    pub task_id: String,
    pub title: String,
    pub status: ProjectTaskStatus,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reason: Option<ProjectWaitReason>,
}

/// `_meta.leash.project` on the echo of such a prompt: its content is the words alone, without what the bridge put
/// around them for the agent.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectNote {
    pub kind: ProjectNoteKind,
    /// events: which tasks (absent otherwise).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub events: Option<Vec<ProjectEvent>>,
}

// ------------------------------------------------------------------ one at a time

/// The `projects/context` and `projects/contextSet` result: the shared notes.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectContextResult {
    pub markdown: String,
    pub info: ProjectContextInfo,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum ProjectEntryKind {
    /// What the coordinator asked for when it gave the task out.
    Brief,
    /// The coordinator said something to it.
    Coordinator,
    /// The user said something to it.
    You,
    /// Its agent's answer at the end of a turn (`work`).
    Agent,
    /// It came to `status` (`reason`; `text`: a word on it, if any).
    Status,
    /// It went from `agent` to `to` (`text`: the note).
    Handoff,
}

/// A line of a task's record: `kind` says which of the optional fields it has.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectEntry {
    pub id: String,
    pub at: Millis,
    pub kind: ProjectEntryKind,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub work: Option<BoardWork>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub status: Option<ProjectTaskStatus>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reason: Option<ProjectWaitReason>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub to: Option<String>,
}

/// The `projects/task` result: a task with its record.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectTaskDetail {
    pub task: ProjectTask,
    /// Oldest first (the last 100).
    pub entries: Vec<ProjectEntry>,
}

/// How a number in a report looks.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum ProjectTone {
    Neutral,
    Good,
    Attention,
    Bad,
}

/// A number the coordinator put at the top of a report, in its own words.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectMetric {
    pub label: String,
    pub value: String,
    pub tone: ProjectTone,
}

/// A task's row in a report's timeline, as it was when the report was written.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectLane {
    pub task_id: String,
    pub title: String,
    pub agent: String,
    pub status: ProjectTaskStatus,
    pub spans: Vec<ProjectSpan>,
}

/// The `projects/report` result: the coordinator's words, and what the bridge counted when it wrote them.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectReport {
    pub head: ProjectReportHead,
    /// Markdown.
    pub body: String,
    /// At most six.
    pub metrics: Vec<ProjectMetric>,
    pub counts: ProjectCounts,
    pub stats: ProjectStats,
    pub lanes: Vec<ProjectLane>,
    /// The tasks' outputs worth showing, newest first (at most 40).
    pub outputs: Vec<ProjectOutput>,
}

// ------------------------------------------------------------------ calls

/// The `projects/list` result.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectsResult {
    pub board: ProjectsBoard,
}

/// The result of the calls that change a project (create, update, restore, resume, coordinatorReset). The board follows
/// as a `projects` push.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectResult {
    pub project: Project,
}

/// The result of the calls that change a task (taskReply, taskStop, taskStatus, taskHandoff, taskWorktree).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectTaskResult {
    pub task: ProjectTask,
}

/// `projects/create`: a project and its coordinator's conversation. `goal`: the user's first message to it.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectCreateParams {
    pub name: String,
    pub agent: String,
    /// The agent's home when absent.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cwd: Option<String>,
    /// Bind this project (its coordinator and all tasks) to a desktop peer's local workspace.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace: Option<SessionWorkspaceRef>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tint: Option<ProjectTint>,
    /// The shared notes to start with (Markdown).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub context: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub goal: Option<String>,
}

/// `projects/update`: what is present changes. `cwd` holds for tasks started from then on.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectUpdateParams {
    pub project_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tint: Option<ProjectTint>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cwd: Option<String>,
    /// Updated desktop workspace binding (root, MCP servers, Skills) for tasks started from now on.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace: Option<SessionWorkspaceRef>,
    /// Task news reaches the coordinator on its own.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub wakes: Option<bool>,
}

/// `projects/archive` (its running turns are stopped, nothing is deleted), `projects/restore`, `projects/resume`,
/// `projects/coordinatorReset` (a new conversation of the same agent's, briefed by the bridge) and `projects/context`.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectIdParams {
    pub project_id: String,
}

/// `projects/contextSet`: the notes as the user edited them from `revision`; it fails with `contextChanged` when they
/// have changed since.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectContextSetParams {
    pub project_id: String,
    pub markdown: String,
    pub revision: Count,
}

/// `projects/task` and `projects/taskStop` (stops its turn).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectTaskParams {
    pub project_id: String,
    pub task_id: String,
}

/// `projects/taskReply`: the user to a task (text, pictures, files: at least one). A busy one gets it when it can.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectTaskReplyParams {
    pub project_id: String,
    pub task_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub images: Option<Vec<TeamImage>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub attachments: Option<Vec<TeamAttachment>>,
}

/// `projects/taskStatus`: the user marks a task done (`done`) or takes that back (`readyForReview`).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectTaskStatusParams {
    pub project_id: String,
    pub task_id: String,
    pub status: ProjectTaskStatus,
}

/// `projects/taskHandoff`: gives a task to another agent, with a note from the one that has it. `cwd`: the folder on
/// its computer when that is another one and the bridge does not know it (the call fails with `needsFolder`).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectTaskHandoffParams {
    pub project_id: String,
    pub task_id: String,
    pub to: String,
    /// What the user wants from it.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub question: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cwd: Option<String>,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum ProjectWorktreeAction {
    /// Merges its branch into the project's folder, then removes the worktree (`mergeConflict`: nothing was changed).
    Merge,
    /// Removes the worktree. Without `force` it fails with `worktreeUnmerged` when work would be lost.
    Remove,
}

/// `projects/taskWorktree`
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectTaskWorktreeParams {
    pub project_id: String,
    pub task_id: String,
    pub action: ProjectWorktreeAction,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub force: Option<bool>,
}

/// `projects/report`
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectReportParams {
    pub project_id: String,
    pub report_id: String,
}
