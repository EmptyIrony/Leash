//! The connection's hello and the agents: `ready` (on connect) and `bridge/info` are [`BridgeInfo`]; `bridge/agents`
//! lists [`AgentSummary`]s; an agent's changes come as the `agent`, `agent_flags` and `agent_update` pushes. Its problems
//! and update failures are kinds the apps word themselves; `detail` is only ever the agent's or the CLI's own text.

use super::{BoardSnapshot, Count, Millis, ProjectsBoard, QuotaInfo, WorkspacePeerSummary};
use serde::{Deserialize, Serialize};
use typeshare_annotation::typeshare;

/// Where the bridge runs and what it offers.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BridgeHost {
    pub version: String,
    /// The wire protocol's version (`protocol` is a Swift keyword).
    pub protocol_version: Count,
    pub hostname: String,
    /// The bridge user's home folder.
    pub home: String,
    /// `darwin`, `linux`, `win32`.
    pub platform: String,
    /// It routes to several agents (`agent` in params picks one).
    pub multi_agent: bool,
    /// The Team board (`team/*`).
    pub team: bool,
    /// Usage reports (`bridge/usage`).
    pub usage: bool,
    /// This run of the bridge: a call sent again with its `once` key is only recognized by the run that had it first.
    pub boot: String,
}

/// The `ready` push (sent on connect, plus `pending`: the `request` pushes still waiting) and the `bridge/info` result.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BridgeInfo {
    pub bridge: BridgeHost,
    pub agents: Vec<AgentSummary>,
    /// Conversations with a turn in flight (or subagents still working).
    pub running: Vec<String>,
    /// The Team board; absent on a bridge without one.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub team: Option<BoardSnapshot>,
    /// The projects (`projects/*`); absent on a bridge without them.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub projects: Option<ProjectsBoard>,
    /// Connected desktop local workspace peers; absent when none are registered.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub workspaces: Option<Vec<WorkspacePeerSummary>>,
    /// A Mac with someone at it is connected: it alerts, the phones hold back.
    pub desk: bool,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum AgentState {
    Down,
    Starting,
    Ready,
}

impl AgentState {
    pub fn as_str(self) -> &'static str {
        match self { AgentState::Down => "down", AgentState::Starting => "starting", AgentState::Ready => "ready" }
    }
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum AgentProblemKind {
    /// Its command (or adapter) is not on the computer; `install`: what would fix it.
    NotInstalled,
    /// It started but did not initialize; `detail`: its error and last stderr lines.
    StartFailed,
    /// It exited (`code`, `signal`); `detail`: its last stderr lines. The bridge starts it again.
    Exited,
}

/// Why an agent is down.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AgentProblem {
    pub kind: AgentProblemKind,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub code: Option<i32>,
    /// `SIGKILL` style.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub signal: Option<String>,
    /// The agent's or the system's own words, shown as they are.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
    /// `notInstalled`: the ways to get it going, the first one first.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub install: Option<Vec<AgentInstall>>,
}

/// What an agent that is not installed lacks.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum MissingPiece {
    /// The Antigravity CLI (`agy`): install it and open a new terminal so PATH is refreshed, or set `command` to its
    /// full path.
    AgyCli,
    /// Bun, which runs the Claude Code and Codex adapters: this bridge build carries none (install it, or set LEASH_BUN).
    JsRuntime,
    /// The Claude Code ACP adapter (`run` installs it; it needs the claude CLI, logged in).
    ClaudeAdapter,
    /// The Codex ACP adapter (`run` installs it; it uses the Codex sign-in in ~/.codex, else `codex login`).
    CodexAdapter,
    /// The configured `command` (fix it in `configPath`).
    Command,
}

/// One way to get a missing agent going (`AgentProblem.install`). The bridge finds it on its next start.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AgentInstall {
    pub missing: MissingPiece,
    /// The shell command that installs it, run as it is.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub run: Option<String>,
    /// `command`: the command that was not found.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub command: Option<String>,
    /// `command`: the bridge's config file.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub config_path: Option<String>,
}

/// How a conversation's last turn can be undone.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum UndoMode {
    /// In place (ACP rewind).
    Rewind,
    /// A new conversation branched before the turn.
    Fork,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum AgentUpdateStage {
    Updating,
    /// Installed; the agent starts again.
    Restarting,
    Updated,
    UpToDate,
    Failed,
}

/// Why a native update failed.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum AgentUpdateFailure {
    /// The agent's CLI is not on the computer.
    CliNotFound,
    /// The update command ran too long and was stopped.
    TimedOut,
    /// The update command failed; `detail`: its last output lines.
    CommandFailed,
    /// It could not be run or asked; `detail`: the system's error.
    Error,
    /// Updated, but the agent did not start again; `detail`: why, as `AgentProblem.detail`.
    RestartFailed,
    /// Updated, but the agent was not ready again in time.
    RestartTimedOut,
}

/// A native harness self-update (`bridge/updateAgent`), as it goes.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AgentUpdate {
    pub state: AgentUpdateStage,
    /// Set when `state` is `failed`.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub failure: Option<AgentUpdateFailure>,
    /// The CLI's own last output lines (or the error under `failure`), shown as they are.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub version: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub previous_version: Option<String>,
    /// When it got to `state`.
    pub at: Millis,
}

/// An agent the bridge runs, and what it can do.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AgentSummary {
    pub id: String,
    pub label: String,
    pub state: AgentState,
    /// Why it is down (absent while it runs).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<AgentProblem>,
    /// What the agent calls itself (ACP `agentInfo` title or name), once it has started.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    /// Takes images in a prompt.
    pub image_input: bool,
    /// The home folder on its computer.
    pub home: String,
    /// Takes a message mid-turn at a step boundary ("Send next").
    pub steering: bool,
    /// Antigravity's Turbo: the bridge approves every permission prompt.
    pub turbo: bool,
    /// /btw side questions.
    pub btw: bool,
    /// Takes the phone MCP server (Phone Use).
    pub phone_use: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub undo: Option<UndoMode>,
    /// Takes ACP `session/fork`.
    pub fork: bool,
    /// `bridge/updateAgent` works for it.
    pub can_update: bool,
    /// The last native update, if one ran since the bridge started.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub update: Option<AgentUpdate>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub quota: Option<QuotaInfo>,
    /// Antigravity's global Orchestrator setting; absent on agents without one.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub orchestrator: Option<bool>,
}

/// The `bridge/agents` result.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AgentsResult {
    pub agents: Vec<AgentSummary>,
}

/// The `agent` push: an agent started, stopped or changed what it can do.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AgentPush {
    pub agent_id: String,
    pub agent: AgentSummary,
}

/// The `agent_flags` push: its Orchestrator setting changed (`bridge/setOrchestrator`).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AgentFlagsPush {
    pub agent_id: String,
    pub orchestrator: bool,
}

/// The `agent_update` push.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AgentUpdatePush {
    pub agent_id: String,
    pub update: AgentUpdate,
}

/// The `desk` push: whether a Mac with someone at it is connected (`ready`'s `desk`) changed.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct DeskPush {
    pub attended: bool,
}

/// `bridge/restartAgent` and `bridge/updateAgent` params: the agent (the bridge's default one when absent).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AgentParams {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

/// The `bridge/updateAgent` result: the update as it starts (or the one already going: `alreadyUpdating`); the
/// `agent_update` pushes follow it.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AgentUpdateResult {
    pub update: AgentUpdate,
    pub already_updating: bool,
}

/// `bridge/setOrchestrator` params.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct OrchestratorParams {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
    pub enabled: bool,
}

/// The `bridge/setOrchestrator` result.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct OrchestratorResult {
    pub orchestrator: bool,
}

/// The result of a call that only does something (`bridge/restartAgent`, `bridge/detach`, `bridge/noticed`): `ok` false
/// when there was nothing to do (`bridge/noticed` for a request or conversation the bridge no longer has).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct OkResult {
    pub ok: bool,
}
