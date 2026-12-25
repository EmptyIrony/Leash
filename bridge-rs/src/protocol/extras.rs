//! What a phone does in a conversation beside talking to the agent: "!" shell commands (`bridge/shell`, the `shell`
//! push), side questions (`bridge/btw`), the agent's own log (`bridge/agentLog`), and the notices the bridge puts in a
//! conversation's log. Also the pushes that only say something changed (`usage_changed`) or pass an agent's
//! notification on (`notification`).

use super::{Count, Millis};
use crate::json::Value;
use serde::{Deserialize, Serialize};
use typeshare_annotation::typeshare;

/// `bridge/shell` params: run `command` in the conversation's folder on the agent's host, between turns. An `id` runs once:
/// a repeated one fails with `alreadySent` (-32024).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ShellParams {
    pub session_id: String,
    /// The command's own id, made by the app (a UUID); `AttachParams.outbox` asks after it like after a prompt's.
    pub id: String,
    pub command: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

/// The `bridge/shell` result. The command and its output went into the conversation's log, and (unless a turn could not
/// start) to the model as a turn.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ShellResult {
    /// Absent when the command was killed (by a signal, or when it ran too long).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub exit_code: Option<Count>,
    /// It ran past the time limit and was stopped.
    pub timed_out: bool,
    /// Its output was cut to the limit.
    pub truncated: bool,
    /// The model got it as a turn.
    pub prompted: bool,
}

/// The `shell` push: a shell command started or ended in a conversation.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ShellPush {
    pub agent_id: String,
    pub session_id: String,
    pub running: bool,
}

/// `bridge/btw` params: a side question about the conversation, answered from its context without adding to it.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BtwParams {
    pub session_id: String,
    pub question: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

/// The `bridge/btw` result.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BtwAnswer {
    /// The answer (empty when the agent gave none).
    pub text: String,
    pub duration_ms: Millis,
    /// The model that answered, when known.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
}

/// The `bridge/agentLog` result: the agent's last stderr lines, oldest first.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AgentLogResult {
    pub lines: Vec<String>,
}

/// The `usage_changed` push: new usage was recorded (or a budget changed); a usage view on screen asks again.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UsageChangedPush {}

/// The `notification` push: an agent's notification the bridge does not handle itself, passed on. Its `params` (the
/// agent's) are loose JSON beside these.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct NotificationPush {
    pub agent_id: String,
    pub method: String,
}

/// What a notice in a conversation's log is about. The apps word it.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum NoticeKind {
    /// The start of the conversation is left out of what the app got (open it on the computer to see all of it).
    HistoryTruncated,
    /// The agent failed the prompt (`description`: its error).
    PromptFailed,
    /// A subagent failed (`description`: what it said).
    SubagentFailed,
    /// The conversation so far was replaced by a summary (`compaction`: why and how much).
    ContextCompacted,
}

/// Why an agent compacted a conversation's context.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum CompactionCause {
    /// It was idle and its prompt cache about to expire: a summary is cheaper to send again than all of it.
    Idle,
    /// The context was full.
    Automatic,
    /// The user asked for it.
    Manual,
}

/// A finished compaction.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ContextCompaction {
    pub cause: CompactionCause,
    /// When (bridge ms).
    pub at: Millis,
    /// What the context held before and after (tokens).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub before_tokens: Option<Count>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub after_tokens: Option<Count>,
    /// The tool call that showed it running; the notice takes its place.
    pub tool_call_id: String,
}

/// How a notice is shown.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum NoticeSeverity {
    Info,
    Warning,
    Error,
}

/// A notice the bridge puts in a conversation's log: an update `{sessionUpdate: "notice", ...these, _meta}` among the
/// agent's ACP updates (`_meta.leash` as on the bridge's other synthetic updates).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BridgeNotice {
    pub notice: NoticeKind,
    pub severity: NoticeSeverity,
    /// The agent's own words about it (an error message), when there are any; not for every kind.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    /// Of `contextCompacted`.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub compaction: Option<ContextCompaction>,
}

impl BridgeNotice {
    /// The notice as a log update, with the bridge's `_meta` (keys: sessionUpdate, the notice's fields, _meta).
    pub fn update(&self, meta: Value) -> Value {
        let mut out = obj! { "sessionUpdate" => "notice" };
        if let Value::Object(m) = super::to_value(self) { out.obj_mut().extend(&m); }
        out.set("_meta", meta);
        out
    }
}
