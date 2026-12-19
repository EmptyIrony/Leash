//! The Team board (bridge-rs/src/team) as the apps get it: the `team` push, `ready`'s `team`, the `team/board` result,
//! and the other `team/*` calls' params and results. The bridge keeps its threads and schedules as it stores them
//! (team.json) and builds these from them for every board it sends; what only the bridge needs (folders, undo state,
//! the note an agent left for the next one before its turn ended) stays out.

use super::{Count, Millis};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashMap};
use typeshare_annotation::typeshare;

/// Everything an app draws the Team board from.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BoardSnapshot {
    /// The bridge's agents, in its order.
    pub members: Vec<BoardMember>,
    /// Threads not done.
    pub threads: Vec<BoardThread>,
    /// Threads done today, listed so one marked done by mistake can be reopened.
    pub done: Vec<BoardThread>,
    pub done_today: Count,
    pub schedules: Vec<BoardSchedule>,
    /// Automatic hand-overs in a row before the next one waits for the user (0: every one does).
    pub auto_limit: Count,
    /// The user's standing instructions per agent id, sent as the user's words with its work in every thread.
    #[typeshare(serialized_as = "HashMap<String, String>")]
    pub standing: BTreeMap<String, String>,
    pub updated_at: Millis,
}

/// The `team` push: the board changed.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TeamPush {
    pub board: BoardSnapshot,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BoardMember {
    /// The agent id ("claude", "codex", "agy").
    pub id: String,
    pub label: String,
    /// Its agent is running and answers.
    pub ready: bool,
    /// It runs on another computer (a remote bridge).
    pub remote: bool,
    /// Where it starts a thread given without a folder.
    pub home: String,
    /// One of its conversations is in a turn.
    pub working: bool,
}

/// One piece of work that agents pass between them.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BoardThread {
    pub id: String,
    pub title: String,
    pub created_at: Millis,
    pub updated_at: Millis,
    /// Who has it now (absent: nobody).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub holder: Option<String>,
    /// The agent it started with.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub usual: Option<String>,
    /// The agent it last came from.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub from: Option<String>,
    pub held_since: Millis,
    /// The user moved it off the agent it was with; handing it back there clears this.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub borrowed_from: Option<String>,
    /// A hand-over under way: the holder is writing its handoff note.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub handoff: Option<BoardHandoff>,
    /// Why the last hand-over or message did not go through (the thread stayed where it was).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<BoardProblem>,
    /// Each participant's current conversation in it: agent id -> session id.
    #[typeshare(serialized_as = "HashMap<String, String>")]
    pub sessions: BTreeMap<String, String>,
    /// Everyone who has worked on it, in order of joining.
    pub participants: Vec<String>,
    /// Conversations a participant moved on from (a fresh start), oldest first.
    pub retired: Vec<BoardRetired>,
    /// What the holder is doing with it, in its own words (its last answer's first line, or the user's question).
    pub step: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub done_at: Option<Millis>,
    /// Its timeline, oldest first (the last 200).
    pub entries: Vec<BoardEntry>,
    /// Hand-overs the agents made on their own in a row since the user last stepped in.
    pub auto: Count,
    /// A hand-over an agent asked for that waits for the user.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub approval: Option<BoardApproval>,
    /// What the holder asked for in the turn it is in (it happens when the turn ends).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub next: Option<BoardNext>,
    /// The schedule run that started it.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub schedule: Option<BoardRun>,
    /// Its holder's conversation is in a turn.
    pub running: bool,
    /// Its holder stopped while nobody drives it (it moved on its own, or a schedule started it).
    pub waiting: bool,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BoardHandoff {
    pub from: String,
    pub to: String,
    /// What the user wants from the agent it goes to ("" for nothing in particular).
    pub question: String,
    pub started_at: Millis,
    /// Into a new conversation of `to`'s even if it has one in the thread.
    pub fresh: bool,
}

/// Something that went wrong, and when.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BoardProblem {
    pub text: String,
    pub at: Millis,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BoardRetired {
    pub agent: String,
    pub session_id: String,
    pub until: Millis,
}

/// Why a hand-over an agent asked for waits for the user.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum ApprovalReason {
    /// autoLimit automatic hand-overs in a row (the thread's `auto`).
    Limit,
    /// The agent it goes to is not running.
    Offline,
    /// The agent it goes to is on another computer and the folder there is not known yet.
    Folder,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BoardApproval {
    pub from: String,
    pub to: String,
    pub note: String,
    pub question: String,
    pub fresh: bool,
    pub reason: ApprovalReason,
    pub at: Millis,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum BoardNextKind {
    HandOver,
    Finish,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BoardNext {
    pub kind: BoardNextKind,
    /// handOver: the agent it goes to.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub to: Option<String>,
    pub at: Millis,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BoardRun {
    /// The schedule's id.
    pub id: String,
    pub at: Millis,
    /// The user's Run Now, not the day's own run.
    pub manual: bool,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum BoardEntryKind {
    /// The user said something (in the thread, or in a thread conversation itself: `agent` names whose).
    You,
    /// An agent's answer at the end of a turn, or its handoff note (`note`).
    Agent,
    /// The thread moved to `to` (from `from`; `auto`: the agent passed it on itself; `fresh`: a new conversation).
    Handoff,
    /// Something that happened: `event` names it, or `text` says it (`error`: it went wrong).
    Event,
}

/// What an `event` entry says happened, when it is one of these (otherwise its `text` says).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum BoardEvent {
    /// The user marked it done.
    Done,
    Reopened,
    /// The agent's turn was stopped.
    Stopped,
    /// The user let a waiting hand-over go ahead.
    Approved,
    /// The user kept it instead (`detail`: the agent it was not handed to, by name).
    Declined,
    /// The agent marked it done (`detail`: its summary).
    Finished,
}

/// A line of a thread's timeline: `kind` says which of the optional fields it has.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BoardEntry {
    pub id: String,
    pub at: Millis,
    pub kind: BoardEntryKind,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub event: Option<BoardEvent>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
    /// event: true when it went wrong (absent otherwise).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<bool>,
    /// agent: true for a handoff note (absent otherwise).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub note: Option<bool>,
    /// agent: what its turn took.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub work: Option<BoardWork>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub from: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub to: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub question: Option<String>,
    /// handoff: true into a new conversation (absent otherwise).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fresh: Option<bool>,
    /// handoff: true when the agent passed it on itself (absent otherwise).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub auto: Option<bool>,
    /// you, handoff: files that went with it (their place on the receiving agent's computer).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub files: Option<Vec<BoardFile>>,
    /// you, handoff: how many pictures went with it.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub images: Option<Count>,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BoardWork {
    /// How long the turn took.
    pub ms: Millis,
    /// How many tools it ran.
    pub tools: Count,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BoardFile {
    pub name: String,
    pub uri: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub size: Option<Count>,
}

/// A schedule: it starts a thread on its own at a time of day (the bridge computer's clock).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BoardSchedule {
    pub id: String,
    pub agent: String,
    pub title: String,
    pub text: String,
    pub cwd: String,
    /// "08:30"
    pub time: String,
    /// Weekday numbers (0 = Sunday), ascending; absent: every day.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub days: Option<Vec<Count>>,
    pub enabled: bool,
    /// When it runs next (absent: paused).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub next: Option<Millis>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub last_run_at: Option<Millis>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub last_thread_id: Option<String>,
    /// Why its last run could not start (it tries again a few minutes later).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<BoardProblem>,
    /// Its thread is being started right now.
    pub starting: bool,
}

// ------------------------------------------------------------------ calls

/// The result of the team/* calls that change one thread (start, send, handOver, cancelHandOver, approve, decline,
/// done, reopen, rename, runSchedule): the thread as it is now. The board follows as a `team` push.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TeamThreadResult {
    pub thread: BoardThread,
}

/// The `team/schedule` result.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TeamScheduleResult {
    pub schedule: BoardSchedule,
}

/// The `team/settings` result: the settings as they are now.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TeamSettingsResult {
    pub auto_limit: Count,
    #[typeshare(serialized_as = "HashMap<String, String>")]
    pub standing: BTreeMap<String, String>,
}

/// `team/start`: a new thread, a new conversation of `agent`'s in `cwd` (its home without one) started with `text`; or,
/// with `sessionId`, a conversation the user already has (then `text` may be absent). Without `title` it is named
/// after the conversation or the first line of `text`.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TeamStartParams {
    pub agent: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cwd: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub session_id: Option<String>,
}

/// A picture that goes with something the user says in a thread or a hand-over.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TeamImage {
    /// image/jpeg when absent.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub mime_type: Option<String>,
    /// base64
    pub data: String,
}

/// A file already uploaded to the holder's computer (the resource link `bridge/upload` gave back).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TeamAttachment {
    pub uri: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub mime_type: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub size: Option<Count>,
}

/// `team/send`: something the user says in a thread, to whoever holds it (text, pictures, files: at least one).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TeamSendParams {
    pub thread_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub images: Option<Vec<TeamImage>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub attachments: Option<Vec<TeamAttachment>>,
}

/// `team/handOver`: gives a thread to `to`; its holder writes a handoff note first. `cwd`: the folder on `to`'s
/// computer when it is another one and the bridge does not know it yet (the call fails with -32047, problem kind `needsFolder`).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TeamHandOverParams {
    pub thread_id: String,
    pub to: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub question: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cwd: Option<String>,
    /// A new conversation even if `to` has one in the thread (to its holder: start over with a clean context).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fresh: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub images: Option<Vec<TeamImage>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub attachments: Option<Vec<TeamAttachment>>,
}

/// `team/cancelHandOver`, `team/decline`, `team/done`, `team/reopen`.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TeamThreadParams {
    pub thread_id: String,
}

/// `team/approve`: lets a waiting hand-over go ahead, to the agent it named or to `to`.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TeamApproveParams {
    pub thread_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub to: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cwd: Option<String>,
}

/// `team/rename`
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TeamRenameParams {
    pub thread_id: String,
    pub title: String,
}

/// `team/settings`: what is present changes. `standing` names only the agents whose instructions change (empty text
/// removes theirs).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TeamSettingsParams {
    /// 0...100
    #[serde(skip_serializing_if = "Option::is_none")]
    pub auto_limit: Option<Count>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub standing: Option<HashMap<String, String>>,
}

/// `team/schedule`: a new schedule (no `id`: `agent`, `text` and `time` required) or a change to one (what is present
/// changes). `days`: weekday numbers, 0 = Sunday; all seven is every day.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TeamScheduleParams {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    /// "08:30" (or "8:30")
    #[serde(skip_serializing_if = "Option::is_none")]
    pub time: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub days: Option<Vec<Count>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cwd: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub enabled: Option<bool>,
}

/// `team/unschedule`, `team/runSchedule`: a schedule's id.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TeamScheduleIdParams {
    pub id: String,
}
