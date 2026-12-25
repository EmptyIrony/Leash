//! A conversation as it runs: opening it and paging back through it (`bridge/attach`, `bridge/history`), its log
//! streaming in (the `update` push), its turn (`turn`), the queue (`queue`, `bridge/unqueue`, `bridge/requeue`),
//! sending and stopping (`session/prompt`, `bridge/continue`, `session/cancel`), the agent's questions for the user
//! (`request`, `resolved`) and the socket's own `error`.
//!
//! The ACP content these carry is the agents' and stays loose JSON on every side: each event's `update`, a request's
//! `params`, an answer's `result`, prompt blocks, and the agent's `configOptions` / `modes` / `availableCommands`. Those
//! keys are not fields here: the bridge sets them on the message after `to_value` (each type says which), and the apps
//! read them as JSON beside the typed rest. So a multi-megabyte attach, or a streamed token, never goes through serde or
//! Codable as a whole.

use super::{Count, Millis};
use crate::json::Value;
use serde::{Deserialize, Serialize};
use typeshare_annotation::typeshare;

/// `bridge/attach` params (and `session/load`, which attaches from the start). With the app's `epoch` and `sinceSeq`
/// the bridge sends only what came after, when it still has all of it.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AttachParams {
    pub session_id: String,
    /// The last `seq` the app has (0: none).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub since_seq: Option<Count>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub epoch: Option<String>,
    /// Where to load it when the bridge does not know yet.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cwd: Option<String>,
    /// A fresh snapshot is cut to its newest `pageBytes` (default 512 KB); older pages come from `bridge/history`.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub paged: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub page_bytes: Option<Count>,
    /// The ids of the prompts and shell commands the app has not seen confirmed: `AttachResult.outbox` says what became
    /// of each, as of this snapshot.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub outbox: Option<Vec<String>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

/// What became of a prompt (or a "!" shell command) by the id its app gave it.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum PromptState {
    /// The bridge has not taken it: it never got here, it was refused, or it still waited (in the queue, say) when the
    /// bridge stopped. Sending it is safe.
    Unknown,
    /// It is being looked at.
    Accepted,
    /// It waits in the conversation's queue.
    Queued,
    /// The agent has it, and its turn is not over.
    Running,
    /// The agent had it and its turn is over.
    Done,
    /// It was taken back before it went out, and will not run.
    Dropped,
    /// It was going to the agent when the bridge stopped, and nothing says whether it arrived: only the user can decide.
    Unsure,
}

/// One prompt's state in `AttachResult.outbox`.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct PromptStatus {
    pub id: String,
    pub state: PromptState,
}

/// One message waiting in a conversation's queue for the turn to end.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct QueuedPrompt {
    pub id: String,
    /// Its text blocks, joined.
    pub text: String,
    pub image_count: Count,
    pub file_count: Count,
    /// When it was queued (bridge ms).
    pub at: Millis,
    /// The id its app gave it (`PromptParams.id`); absent on the bridge's own.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub prompt_id: Option<String>,
}

/// The `bridge/attach` result. Beside these fields it carries, as loose ACP JSON: `events` (`[{seq, update}]`, the
/// snapshot or the catch-up), `configOptions`, `modes`, `availableCommands` (each may be null), `pending` (the
/// conversation's waiting requests, each an [`AgentRequest`] with its `params`) and `_dbg` (the bridge's timings).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AttachResult {
    pub session_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cwd: Option<String>,
    pub epoch: String,
    pub last_seq: Count,
    /// `events` start the transcript over (a snapshot); otherwise they follow what the app has (a catch-up).
    pub reset: bool,
    /// A prompt is in flight.
    pub running: bool,
    /// Subagents it started still working.
    pub subagents: Count,
    /// How its last turn ended (an ACP stop reason, `agent_exited` or `error`); absent while it runs.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub last_stop_reason: Option<String>,
    /// When the turn in flight started (bridge ms).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub turn_started_at: Option<Millis>,
    /// For the live tokens-per-second estimate from streamed bytes.
    pub bytes_per_token: f64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    /// Turbo: permission requests are approved by the bridge.
    pub auto_approve: bool,
    /// The agent can operate the phone in it (Phone Use).
    pub phone_use: bool,
    /// The bridge extensions it was given.
    pub extensions: Vec<String>,
    pub queue: Vec<QueuedPrompt>,
    /// A paged snapshot: older pages wait for `bridge/history` with `before: oldestCursor`.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub has_more: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub oldest_cursor: Option<Count>,
    /// Its prompt cache, when the bridge knows of one.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cache: Option<PromptCache>,
    /// What became of the prompts asked about (`AttachParams.outbox`), in that order.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub outbox: Option<Vec<PromptStatus>>,
}

/// A conversation's context in the provider's prompt cache, and what sending it again costs (API prices, the context
/// alone: the next message costs at least this).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct PromptCache {
    /// When it runs out (bridge ms) unless the conversation is used before that.
    pub expires_at: Millis,
    /// How long it is kept after each use.
    pub ttl_ms: Millis,
    /// The provider does not say how long: `ttlMs` is the bridge's cautious guess.
    pub assumed: bool,
    pub context_tokens: Count,
    /// Reading the context from the cache.
    pub hit_usd: f64,
    /// Sending it anew once the cache is gone.
    pub miss_usd: f64,
    /// The difference is worth pointing out unasked.
    pub notable: bool,
    /// What the cache has saved this conversation so far.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub saved_usd: Option<f64>,
}

/// The `prompt_cache` push: a conversation's prompt cache was used, changed or is gone (`cache` absent).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct PromptCachePush {
    pub agent_id: String,
    pub session_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cache: Option<PromptCache>,
}

/// `bridge/history` params: the page before `before` (the last `oldestCursor`), at most `maxBytes` of it.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct HistoryParams {
    pub session_id: String,
    pub before: Count,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub max_bytes: Option<Count>,
    /// The epoch the app paged in; another one fails with -32024 (attach again).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub epoch: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

/// The `bridge/history` result; its `events` (`[{seq, update}]`, oldest first) are loose ACP JSON beside these.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct HistoryResult {
    pub session_id: String,
    pub epoch: String,
    pub has_more: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub oldest_cursor: Option<Count>,
}

/// The `update` push: one event of a conversation's log, to the apps attached to it. Its `update` is the agent's ACP
/// `session/update` content (with the bridge's `_meta.leash`), loose JSON beside these fields. This is the streaming hot
/// path: the bridge builds it with [`UpdatePush::frame`], and the apps read these four keys without decoding `update`.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UpdatePush {
    pub agent_id: String,
    pub session_id: String,
    /// The log's identity: another one means the bridge started it over (attach again).
    pub epoch: String,
    pub seq: Count,
}

impl UpdatePush {
    /// The push with its `update`, built directly (`protocol::push` would print and reparse the content per token).
    /// A test holds it to `push("update", ...)`.
    pub fn frame(&self, update: Value) -> Value {
        obj! { "op" => "update", "agentId" => self.agent_id.as_str(), "sessionId" => self.session_id.as_str(), "epoch" => self.epoch.as_str(), "seq" => self.seq, "update" => update }
    }
}

/// The `turn` push: a conversation's turn started or ended (or its subagents finished).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TurnPush {
    pub agent_id: String,
    pub session_id: String,
    /// A prompt is in flight.
    pub running: bool,
    /// Subagents it started still working: the turn is not over while there are any.
    pub subagents: Count,
    /// How it ended (as `AttachResult.lastStopReason`); absent while it is busy.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub stop_reason: Option<String>,
    /// While busy: when it started (bridge ms).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub started_at: Option<Millis>,
    /// Once over: when it ended (bridge ms, the clock of the read marks).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub turn_ended_at: Option<Millis>,
    /// For the live tokens-per-second estimate (the model may change between turns).
    pub bytes_per_token: f64,
}

/// The `queue` push: a conversation's queue changed.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct QueuePush {
    pub agent_id: String,
    pub session_id: String,
    pub items: Vec<QueuedPrompt>,
}

/// `session/prompt` params. Beside these, `prompt` (ACP content blocks, loose JSON): empty with `steer` sends what is
/// queued. Idle, it starts a turn; mid-turn it waits in the queue, or with `steer` goes in after the current step.
///
/// The bridge runs an `id` once: a repeated one is answered with what became of the first (`alreadySent`), so an app that
/// lost the connection sends the same message again under the same id.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct PromptParams {
    pub session_id: String,
    /// The message's own id, made by the app (a UUID). It comes back on the echo (`LeashMeta.promptId`).
    pub id: String,
    /// Sent by the app itself, some time after the user wrote it: what the conversation looked like to them. If someone
    /// else wrote in it since, the bridge does not send it (`movedOn`). Written before the app had loaded the conversation:
    /// an empty epoch, which fits nothing. Absent only when the user sends it now.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub after: Option<PromptBasis>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub steer: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

/// The point in a conversation's log that the user had seen when they wrote a message.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct PromptBasis {
    pub epoch: String,
    pub seq: Count,
}

/// What the bridge did with a message it did not run as a turn of its own.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum PromptOutcome {
    /// It waits in the queue for the turn to end (`id`: its queue id).
    Queued,
    /// It waits in the queue and goes in as a steer once the requests the turn waits on are answered.
    QueuedToSteer,
    /// It went into the running turn after the current step.
    Steered,
    /// `bridge/continue`: a turn is running already.
    AlreadyRunning,
    /// The bridge had this id before (`state`: what became of it); it did not run again.
    AlreadySent,
    /// Not sent: the conversation went on since `after`, or the bridge cannot tell. The user decides.
    MovedOn,
}

/// The `session/prompt` and `bridge/continue` result when the bridge did not run a turn for it. One that ran answers
/// when the turn ends, with the agent's ACP `PromptResponse` (`stopReason`, `usage`), loose JSON.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct PromptHandling {
    pub outcome: PromptOutcome,
    /// `queued`, `queuedToSteer`: the queued message's id (absent when only earlier queued ones go in).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub id: Option<String>,
    /// `alreadySent`: what became of the first one.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub state: Option<PromptState>,
}

impl PromptHandling {
    pub fn new(outcome: PromptOutcome) -> Self { PromptHandling { outcome, id: None, state: None } }
    pub fn queued(outcome: PromptOutcome, id: Option<String>) -> Self { PromptHandling { outcome, id, state: None } }
}

/// `bridge/unsend` params: the user discarded a message the bridge may have (`id`: `PromptParams.id`). One it does not
/// have, or that waits in the queue, will not run any more.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UnsendParams {
    pub session_id: String,
    pub id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

/// The `bridge/unsend` result: `dropped`, or what it had already become.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UnsendResult {
    pub state: PromptState,
}

/// `bridge/continue` params: go on with an interrupted turn (no new message on screen).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ContinueParams {
    pub session_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

/// `session/cancel` params: Stop. The queue stays for the user to send, edit or drop. The result is an `OkResult`.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct CancelParams {
    pub session_id: String,
    /// The turn the user stopped (its `startedAt`): one that comes late must not stop the next turn. Absent: any turn.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub turn_started_at: Option<Millis>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

/// `bridge/unqueue` params: take a queued message back (-32024 when it went out already).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UnqueueParams {
    pub session_id: String,
    pub id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

/// The `bridge/unqueue` result; the message's `prompt` (its ACP content blocks) is loose JSON beside it.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UnqueueResult {
    pub id: String,
}

/// `bridge/requeue` params, the undo of a dropped queued message: its `prompt` (loose JSON, as `bridge/unqueue`
/// returned it) goes back in at `index` (clamped; the end when absent), under its old `id` while no other has it.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct RequeueParams {
    pub session_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub index: Option<Count>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

/// The `bridge/requeue` result: where it went.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct RequeueResult {
    pub id: String,
    pub index: Count,
}

/// What an agent asks the user.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
pub enum RequestMethod {
    /// May it run a tool (ACP `session/request_permission`).
    #[serde(rename = "session/request_permission")]
    Permission,
    /// A question or a form (MCP-style `elicitation/create`).
    #[serde(rename = "elicitation/create")]
    Elicitation,
}

impl RequestMethod {
    pub fn of(method: &str) -> Option<RequestMethod> {
        match method {
            "session/request_permission" => Some(RequestMethod::Permission),
            "elicitation/create" => Some(RequestMethod::Elicitation),
            _ => None,
        }
    }
}

/// The subagent a request came from (it is filed under the conversation that started it).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct RequestSubagent {
    pub session_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    /// The kind of subagent (Claude Code's agent type).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
}

/// A request waiting for the user: the `request` push, and each of `ready`'s and `bridge/attach`'s `pending`. Its
/// `params` (the agent's, with the bridge's tool notes on a permission's `toolCall`) are loose JSON beside these.
/// Answer it with `{op: "reply", key, result}`.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AgentRequest {
    pub agent_id: String,
    /// The bridge's id for it (`claude:r3.5f0c`: its agent first; the end is this bridge run's, so no later request has it).
    pub key: String,
    pub method: RequestMethod,
    pub session_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub subagent: Option<RequestSubagent>,
    /// When the agent asked (bridge ms).
    pub created_at: Millis,
}

/// Why a request stopped waiting.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum ResolveReason {
    /// A device answered it (`result`: the answer).
    Answered,
    /// The turn was stopped (`result`: the cancel outcome the agent got).
    Cancelled,
    /// The agent exited.
    AgentExited,
}

/// The `resolved` push: a request is no longer waiting. `result` (when there is one) is loose JSON beside these.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ResolvedPush {
    pub key: String,
    pub session_id: String,
    pub reason: ResolveReason,
}

/// What was wrong with a frame the bridge could not take.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum FrameProblem {
    /// Not JSON.
    InvalidJson,
    /// An `op` the bridge does not know (`unknownOp`).
    UnknownOp,
}

/// The `error` push: a frame from the app the bridge could not take (a call's own errors come in its `result`).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ErrorPush {
    pub problem: FrameProblem,
    /// `unknownOp`: the op the frame named (absent when it named none).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub unknown_op: Option<String>,
}
