//! Why the bridge failed a call: `{op: "result", id, error: {code, message, problem?, data?}}`. `problem` is the bridge's
//! own ([`CallProblem`]): a kind the apps word in the user's language, with the numbers and names the words need. The
//! English `message` is for logs only. An error the agent sent (passed on as it came) has no `problem`; its `data`, if
//! any, is the agent's, and the apps show its message as it is.

use super::{AgentProblem, Count};
use serde::{Deserialize, Serialize};
use typeshare_annotation::typeshare;

/// What went wrong.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum CallFailure {
    /// The bridge has no such conversation (any more).
    UnknownSession,
    /// The conversation is not open on the bridge: attach to it first.
    NotAttached,
    /// The message to undo or fork from is not in the conversation.
    MessageNotFound,
    /// A picture of the conversation is no longer kept.
    ImageNotAvailable,
    /// Another app has the conversation open and busy (`holder`).
    LockedElsewhere,
    /// The conversation moved on on another device: reload it, then try again.
    ChangedElsewhere,
    /// The agent is working (in this conversation, or with `agent` in any of its conversations): wait for it.
    AgentWorking,
    /// Requests are waiting for an answer: answer them first.
    RequestsPending,
    /// A "!" shell command is already running in the conversation.
    ShellRunning,
    /// The queued message went out already.
    AlreadySent,
    /// The conversation's log started over on the bridge: attach again.
    Reattach,
    /// The request was answered already.
    AlreadyResolved,
    /// The agent (`agent`, when the call did not name it) is not running; `agentProblem` says why when it is down.
    AgentNotReady,
    /// The agent restarted while the call ran.
    AgentRestarted,
    /// The agent's process ended while the call ran.
    AgentExited,
    /// The agent or the agent's host did not answer in time.
    TimedOut,
    /// The bridge is shutting down.
    BridgeStopping,
    /// The agent (`agent`) cannot do this (`feature`).
    Unsupported,
    /// The agent cannot open earlier conversations.
    CannotResume,
    /// No agent of that id (`agent`) on the bridge.
    UnknownAgent,
    /// The agent would not rewind the conversation (`rewind` says why).
    RewindRefused,
    /// No snapshot of the files was kept for the message, so its file changes cannot be reverted.
    NoCheckpoint,
    /// The path is outside the home folder.
    OutsideHome,
    /// The path is a folder (or something else that is not a file).
    NotAFile,
    /// The file is over the limit (`size`, `limit`, bytes).
    FileTooLarge,
    /// No file at `path`.
    FileNotFound,
    /// `path` could not be read or listed (`io`: the system's code, `EACCES` style).
    FileUnreadable,
    /// An attached file did not arrive whole on the agent's host, or could not be stored.
    UploadFailed,
    /// Team: no such thread.
    NoThread,
    /// Team: the conversation is already in a thread.
    AlreadyInThread,
    /// Team: nobody holds the thread; hand it to an agent.
    NobodyHolds,
    /// Team: a hand-over of the thread is under way.
    HandOverUnderway,
    /// Team: the thread is done; reopen it first.
    ThreadDone,
    /// Team: `agent` holds the thread already.
    AlreadyHolds,
    /// Team: `agent` works on another computer; say which folder there has the project.
    NeedsFolder,
    /// Team: `agent` has no conversation in the thread yet.
    NoConversationYet,
    /// Team: no such schedule.
    NoSchedule,
    /// Team: the schedule is starting already.
    ScheduleStarting,
    /// Team: nothing in the thread waits for approval.
    NothingToApprove,
    /// Projects: no such project.
    NoProject,
    /// Projects: no such task in the project.
    NoTask,
    /// Projects: no such report in the project.
    NoReport,
    /// Projects: the project is archived; restore it first.
    ProjectArchived,
    /// Projects: the shared notes changed since the revision they were edited from.
    ContextChanged,
    /// Projects: the task is being started or handed on; wait for that.
    TaskBusy,
    /// Projects: the task's worktree has work that was not merged.
    WorktreeUnmerged,
    /// Projects: the task's branch does not merge cleanly (or the project's folder has changes in the way); nothing was
    /// changed.
    MergeConflict,
    /// Projects: a command the task started still runs in its worktree (`command`): stop it or wait for it. Nothing was
    /// changed.
    CommandRunning,
    /// Desktop workspace peer is offline or disconnected.
    WorkspaceOffline,
    /// The Leash app on the computer that has the folder `path` does not open it to agents (the user has to allow it there).
    WorkspaceFolderNotAllowed,
}

/// What an agent cannot do (`unsupported`).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum AgentFeature {
    /// Steer a running turn.
    Steering,
    /// Undo to this message.
    UndoHere,
    /// Fork a conversation.
    Fork,
    /// Fork from a message before the end.
    ForkMidway,
    Turbo,
    Orchestrator,
    /// Side questions (`bridge/btw`).
    SideQuestions,
    /// Update itself (`bridge/updateAgent`).
    NativeUpdate,
    /// Use an MCP server Leash serves (Phone Use).
    PhoneUse,
    /// Attach a remote or desktop workspace via MCP.
    Workspace,
}

/// Why the agent would not rewind (`rewindRefused`).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum RewindRefusal {
    /// It is in the middle of a turn.
    Busy,
    /// Background tasks or subagents are still running.
    BackgroundWork,
    /// Its provider refused.
    ProviderRefused,
    /// It gave no reason.
    Refused,
}

/// Who holds a conversation (`lockedElsewhere`), as the agent's session lock says.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct LockHolder {
    /// The app: `cli` (Claude Code in a terminal), `claude-desktop`, or another name.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub entrypoint: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pid: Option<Count>,
}

/// `error.problem` on a call the bridge failed itself: the kind, and what its words need.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct CallProblem {
    pub kind: CallFailure,
    /// The agent it is about, an id from `agents` (the apps show its name).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
    /// `agentNotReady`: why the agent is down (absent while it starts).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent_problem: Option<AgentProblem>,
    /// `lockedElsewhere`: who holds the conversation.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub holder: Option<LockHolder>,
    /// `unsupported`: what the agent cannot do.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub feature: Option<AgentFeature>,
    /// `rewindRefused`: why.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub rewind: Option<RewindRefusal>,
    /// `fileTooLarge`: the file's size and the limit, in bytes.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub size: Option<Count>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub limit: Option<Count>,
    /// `fileNotFound`, `fileUnreadable`: the path (absolute when the bridge got that far). `workspaceFolderNotAllowed`: the
    /// folder.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
    /// `fileUnreadable`: the system's error code (`EACCES`, `EISDIR`, …), shown as it is.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub io: Option<String>,
    /// `commandRunning`: the command, its first 200 characters.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub command: Option<String>,
}

impl CallProblem {
    pub fn new(kind: CallFailure) -> Self {
        CallProblem { kind, agent: None, agent_problem: None, holder: None, feature: None, rewind: None, size: None, limit: None, path: None, io: None, command: None }
    }
    pub fn agent(mut self, id: &str) -> Self { self.agent = Some(id.to_string()); self }
    pub fn unsupported(agent: &str, feature: AgentFeature) -> Self { CallProblem { feature: Some(feature), ..Self::new(CallFailure::Unsupported).agent(agent) } }
}

impl From<CallFailure> for CallProblem {
    fn from(kind: CallFailure) -> Self { CallProblem::new(kind) }
}
