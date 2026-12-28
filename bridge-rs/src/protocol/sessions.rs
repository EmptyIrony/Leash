//! The conversation list and what changes in it: the `sessions` push and `session/list`'s merged result
//! ([`SessionList`]), one push per change (`session_created`, `session_info`, `session_flags`, `session_locked`,
//! `session_unlocked`, `session_rewound`), and who read what (`read`, `bridge/read`, `bridge/noticed`).
//! The bridge keeps agents' list items as the agents send them and builds these where they go out (router/list.rs).

use super::{Count, Millis, SessionProjectRef, SessionWorkspaceRef};
use serde::{Deserialize, Serialize};
use typeshare_annotation::typeshare;

/// The Team thread a conversation belongs to.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SessionThreadRef {
    pub id: String,
    pub title: String,
    /// The thread is done.
    pub done: bool,
    /// An earlier conversation of the thread's agent (it went on in a fresh one).
    pub earlier: bool,
}

/// One conversation in the list.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SessionEntry {
    pub session_id: String,
    /// The agent it belongs to.
    pub agent: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cwd: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    /// The agent's ISO 8601 time of its last change.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub updated_at: Option<String>,
    /// A prompt is in flight.
    pub running: bool,
    /// Subagents it started still working.
    pub subagents: Count,
    /// Loaded in the agent here.
    pub loaded: bool,
    /// Requests waiting for the user.
    pub pending: Count,
    /// Open in another client right now (`cli`, `claude-desktop`, …, `other`): it cannot be opened here.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub locked_by: Option<String>,
    /// How the bridge's last turn in it ended (an ACP stop reason, or `agent_exited`), and when (bridge ms); absent
    /// while it is busy.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub stop_reason: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub turn_ended_at: Option<Millis>,
    /// When it was last read on any device (bridge ms), and whether it was marked unread by hand.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub seen_at: Option<Millis>,
    pub marked_unread: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub thread: Option<SessionThreadRef>,
    /// The project whose coordinator or task it is.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub project: Option<SessionProjectRef>,
    /// Desktop peer workspace binding when this conversation works on a desktop client's local folder.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub workspace: Option<SessionWorkspaceRef>,
}

/// Every agent's conversations, newest first: the `sessions` push (when the list changed) and the `session/list`
/// result without an `agent`. Agents in `failed` could not be asked this time (down, or too slow): keep their rows.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SessionList {
    pub sessions: Vec<SessionEntry>,
    pub failed: Vec<String>,
}

/// The `session_created` push: a conversation started here (or branched off by undo).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SessionCreatedPush {
    pub agent_id: String,
    pub session_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cwd: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub workspace: Option<SessionWorkspaceRef>,
}

/// The `session_info` push: the agent retitled a conversation.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SessionInfoPush {
    pub agent_id: String,
    pub session_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub updated_at: Option<String>,
}

/// The `session_flags` push: Turbo (`bridge/setAutoApprove`) changed for a conversation.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SessionFlagsPush {
    pub agent_id: String,
    pub session_id: String,
    pub auto_approve: bool,
}

/// The `session_locked` push: opened in another client on the computer; the bridge let go of its copy.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SessionLockedPush {
    pub agent_id: String,
    pub session_id: String,
    /// As `SessionEntry.lockedBy`.
    pub locked_by: String,
}

/// The `session_unlocked` push: closed there again.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SessionUnlockedPush {
    pub agent_id: String,
    pub session_id: String,
}

/// The `session_rewound` push: undo cut the transcript back (attach again).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SessionRewoundPush {
    pub agent_id: String,
    pub session_id: String,
    pub epoch: String,
    pub last_seq: Count,
}

/// A conversation's read state: the `read` push (it changed on some device) and the `bridge/read` result.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SessionRead {
    pub session_id: String,
    /// Bridge ms; absent: never read.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub seen_at: Option<Millis>,
    pub marked_unread: bool,
}

/// `bridge/read` params: read now, or (`unread`) marked unread by hand.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ReadParams {
    pub session_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub unread: Option<bool>,
}

/// `bridge/detach` params: stop sending this client the conversation's updates.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct DetachParams {
    pub session_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

/// `bridge/setAutoApprove` params (Turbo for one conversation).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AutoApproveParams {
    pub session_id: String,
    pub enabled: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

/// The `bridge/setAutoApprove` result.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AutoApproveResult {
    pub auto_approve: bool,
}

/// `bridge/noticed` params: this device alerted the user itself, so Bark need not push it too. Either a request
/// (`key`, which names its agent) or a conversation's finished turn (`sessionId` with `turnEnd`, and its `agent`).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct NoticedParams {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub key: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub session_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub turn_end: Option<bool>,
}
