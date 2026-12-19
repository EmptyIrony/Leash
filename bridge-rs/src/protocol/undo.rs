//! Going back in a conversation: "Undo to this point" (`bridge/undoPreview`, `bridge/undo`) and branching it off
//! into a new one (`bridge/fork`). A user message is named by its `seq`, its `messageId` or its `userIndex` (the
//! nth user message), tried in that order.

use super::Count;
use serde::{Deserialize, Serialize};
use typeshare_annotation::typeshare;

/// `bridge/undoPreview` params: what undoing to this user message would do.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UndoPreviewParams {
    pub session_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub seq: Option<Count>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub message_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub user_index: Option<Count>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

/// `bridge/undo` params: undo to this user message, and with `revertFiles` put the workspace's files back as they were
/// before it.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UndoParams {
    pub session_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub seq: Option<Count>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub message_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub user_index: Option<Count>,
    pub revert_files: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

/// How an undo goes back.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum UndoKind {
    /// The conversation itself loses the message and what followed (the agent rewinds it).
    Rewind,
    /// A new conversation branched before the message; the original stays.
    Fork,
    /// A fresh conversation in the same folder with the same settings; the original stays.
    NewSession,
}

/// Why a conversation cannot be undone to the message.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum UndoUnavailable {
    /// A turn, a shell command or a subagent is running.
    Busy,
    /// The bridge does not have the message in the conversation's log.
    MessageNotFound,
    /// The agent cannot go back to it.
    Unsupported,
}

/// Why the workspace's files cannot be put back with it (the conversation still can).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum FileRevertUnavailable {
    /// The bridge took no snapshot of the files before the message.
    NoCheckpoint,
    /// The folder is not a Git repository.
    NotGit,
    /// The snapshot is gone from the repository.
    MissingTree,
    /// Comparing with the snapshot failed.
    DiffFailed,
}

/// What undoing to the message would do.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UndoPlan {
    pub mode: UndoKind,
    /// The message's text: it goes back into the composer.
    pub prompt_text: String,
    /// Which user message it is (0: the first).
    pub turn_index: Count,
    /// How many turns go, the message's own included.
    pub turns_removed: Count,
    /// The files can be put back (there is a snapshot to compare with).
    pub can_revert_files: bool,
    /// How many files changed since the snapshot, and (at most 25 of) their paths in the repository.
    pub changed_file_count: Count,
    pub changed_files: Vec<String>,
    /// Git's HEAD moved since (commits are not undone).
    pub head_changed: bool,
    /// Why the files cannot be put back, when they cannot.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub file_revert_unavailable: Option<FileRevertUnavailable>,
}

/// The `bridge/undoPreview` result: the plan, or why there is none.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UndoPreview {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub plan: Option<UndoPlan>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub unavailable: Option<UndoUnavailable>,
}

/// The `bridge/undo` result.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UndoResult {
    pub mode: UndoKind,
    /// The conversation undone in.
    pub session_id: String,
    /// `fork`, `newSession`: the conversation to go on in.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub new_session_id: Option<String>,
    /// `rewind`: the log's identity and last seq after it (the app attaches again).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub epoch: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub last_seq: Option<Count>,
    /// The message's text, for the composer.
    pub prompt_text: String,
    pub files_reverted: bool,
    pub reverted_file_count: Count,
}

/// `bridge/fork` params: branch the conversation off into a new one, whole or (`seq` / `messageId` of an agent
/// reply) up to that reply.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ForkParams {
    pub session_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub seq: Option<Count>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub message_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

/// The `bridge/fork` result: the new conversation.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ForkResult {
    pub session_id: String,
    pub parent_session_id: String,
    pub cwd: String,
}
