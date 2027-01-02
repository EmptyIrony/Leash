//! Desktop local workspaces: a desktop client (macOS or Windows) advertises itself over its existing bridge WebSocket
//! (`workspace_announce`) with its allowed roots, enabled local MCP servers and local Skills. The bridge broadcasts
//! connected peers (`workspaces` push and `BridgeInfo.workspaces`), binds conversations started on a peer
//! ([`SessionWorkspaceRef`]), and forwards file, shell, MCP and skill operations back over the WebSocket
//! (`workspace_request` / `workspace_response` / `workspace_cancel`), mirroring Phone Use's relay.

use super::{Count, Millis, WorkspaceAbility};
use serde::{Deserialize, Serialize};
use typeshare_annotation::typeshare;

/// Operating system of a desktop workspace peer.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum WorkspacePeerPlatform {
    Macos,
    Windows,
    Linux,
}

impl WorkspacePeerPlatform {
    pub fn as_str(self) -> &'static str {
        match self {
            WorkspacePeerPlatform::Macos => "macos",
            WorkspacePeerPlatform::Windows => "windows",
            WorkspacePeerPlatform::Linux => "linux",
        }
    }
}

/// Summary of one tool exposed by a desktop peer's local MCP server.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceMcpToolSummary {
    pub name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    /// True when the MCP tool carries `annotations.readOnlyHint == true`.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub read_only: Option<bool>,
}

/// One local MCP server advertised by a desktop workspace peer.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceMcpServerInfo {
    /// Stable identifier for the server (used as namespace prefix on tool names).
    pub id: String,
    pub name: String,
    /// `"stdio"` or `"http"`.
    pub transport: String,
    pub tool_count: Count,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tools: Option<Vec<WorkspaceMcpToolSummary>>,
    /// Last startup or discovery error, if the server failed to load.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

/// One local Skill (`SKILL.md`) advertised by a desktop workspace peer.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceSkillInfo {
    pub name: String,
    pub description: String,
    /// Path to the skill's `SKILL.md` on the peer computer.
    pub path: String,
    /// Where the skill was discovered (`"claude"`, `"agents"`, `"codex"`, `"project"`, `"custom"`).
    pub source: String,
}

/// A desktop client acting as a local workspace host, as all clients see it in `BridgeInfo.workspaces` and `workspaces`.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspacePeerSummary {
    pub peer_id: String,
    pub name: String,
    pub platform: WorkspacePeerPlatform,
    /// Home folder on the peer computer (for `~` shortening).
    pub home: String,
    /// Allowed root directories on the peer computer; empty means no directory is permitted.
    pub roots: Vec<String>,
    pub mcp_servers: Vec<WorkspaceMcpServerInfo>,
    pub skills: Vec<WorkspaceSkillInfo>,
    pub online: bool,
}

/// The `workspace_announce` frame from a desktop client: enables, updates, or disables local workspace hosting on this
/// WebSocket connection.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceAnnounceFrame {
    pub enabled: bool,
    pub peer_id: String,
    pub name: String,
    pub platform: WorkspacePeerPlatform,
    pub home: String,
    pub roots: Vec<String>,
    pub mcp_servers: Vec<WorkspaceMcpServerInfo>,
    pub skills: Vec<WorkspaceSkillInfo>,
    /// What this computer can do for a conversation; absent: none of it, and the bridge says so instead of asking.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub abilities: Option<Vec<WorkspaceAbility>>,
}

/// The `workspaces` push: current online desktop workspace peers connected to this bridge.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspacesPush {
    pub peers: Vec<WorkspacePeerSummary>,
}

/// What a [`WorkspaceRequestPush`] asks a desktop peer to execute.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum WorkspaceRequestKind {
    /// One of the workspace's file and shell tools: a `WorkspaceToolPayload`, answered
    /// with the result type of its tool.
    WorkspaceTool,
    /// Return full MCP `tools/list` definitions for the requested local MCP server(s).
    McpListTools,
    /// Invoke a tool on one local MCP server (`serverId`, `tool`, `arguments`).
    McpCallTool,
    /// Read a local Skill's `SKILL.md` (or a file inside that skill's directory).
    ReadSkill,
    /// Browse a folder on the peer (returns `BrowseResult`).
    Browse,
    /// Read a file on the peer for the Inspector (returns `FileText` or `FileData`).
    ReadFile,
    /// Stream a file chunk on the peer (returns `FileChunk`).
    ReadFileChunk,
    /// Execute a `!` shell command in the session's root on the peer.
    Shell,
    /// Manage a project task's git worktree on the peer (`create`, `status`, `merge`, `remove`).
    Worktree,
    /// Read what an agent sees of a project beside it (a `WorkspaceContextArgs`, answered with `WorkspaceContext`). Asked
    /// only of a peer that announced `projectContext`.
    ProjectContext,
    /// Show that the app runs on the bridge's own computer, as the same user (a `WorkspaceSameComputerArgs`, answered with
    /// `WorkspaceSameComputerResult`; no `root`). Asked only of a peer that announced `sameComputer`.
    SameComputer,
}

/// The payload of a `sameComputer` request. The bridge has written a word into the file `id` of a folder both sides know
/// by themselves: `dev.leash.same-computer` in the user's own temporary folder on the computer's disk (macOS:
/// DARWIN_USER_TEMP_DIR). No path is sent, and the app opens nothing else.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceSameComputerArgs {
    /// 32 lowercase hex digits; the app refuses anything else.
    pub id: String,
}

/// What a `sameComputer` request is answered with. The bridge compares it with what it wrote.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceSameComputerResult {
    /// The file's content, when it is 64 lowercase hex digits and nothing more (an error otherwise).
    pub word: String,
}

/// The `workspace_request` push, to one desktop peer: run `kind` against `root` with JSON `payload` and answer with a
/// [`WorkspaceResponseFrame`] of the same `id` within `timeoutMs`.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceRequestPush {
    pub id: String,
    pub kind: WorkspaceRequestKind,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub root: Option<String>,
    /// JSON-encoded parameters for `kind`.
    pub payload: String,
    pub timeout_ms: Millis,
}

/// The `workspace_response` frame from a desktop peer answering a [`WorkspaceRequestPush`].
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceResponseFrame {
    pub id: String,
    pub ok: bool,
    /// JSON-encoded result when `ok` is true.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub payload: Option<String>,
    /// Error detail when `ok` is false.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

/// The `workspace_cancel` push, to one desktop peer: abort an in-flight [`WorkspaceRequestPush`] (such as a running shell command).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceCancelPush {
    pub id: String,
}

/// Binding of a conversation to a desktop peer's local project directory (and optional MCP/Skill subset).
/// Passed in `session/new` as `workspace` and carried back on [`SessionEntry`] and [`SessionCreatedPush`].
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SessionWorkspaceRef {
    pub peer_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub peer_name: Option<String>,
    pub root: String,
    /// Optional subset of peer MCP server IDs enabled for this conversation; absent uses all advertised servers.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub mcp_servers: Option<Vec<String>>,
    /// Optional subset of peer Skill names enabled for this conversation; absent uses all advertised skills.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub skills: Option<Vec<String>>,
}
