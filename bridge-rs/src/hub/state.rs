//! What a hub keeps: its sessions with their logs, subagents, permission requests waiting on a phone.

use super::snapshot::CompactedEv;
use crate::acp::{AcpProcess, RpcResult};
use crate::client::ClientRef;
use crate::json::Value;
use crate::rt::{self, Deferred, TimerId};
use std::collections::{HashMap, HashSet, VecDeque};
use std::sync::Arc;

/// A Map that keeps insertion order (JS Map), with a hash index.
#[derive(Clone)]
pub struct OMap<V> { keys: Vec<String>, map: HashMap<String, V> }

impl<V> Default for OMap<V> { fn default() -> Self { OMap { keys: Vec::new(), map: HashMap::new() } } }

impl<V> OMap<V> {
    pub fn get(&self, k: &str) -> Option<&V> { self.map.get(k) }
    pub fn get_mut(&mut self, k: &str) -> Option<&mut V> { self.map.get_mut(k) }
    pub fn has(&self, k: &str) -> bool { self.map.contains_key(k) }
    pub fn insert(&mut self, k: String, v: V) { if self.map.insert(k.clone(), v).is_none() { self.keys.push(k); } }
    pub fn remove(&mut self, k: &str) -> Option<V> {
        let v = self.map.remove(k)?;
        self.keys.retain(|x| x != k);
        Some(v)
    }
    pub fn keys(&self) -> Vec<String> { self.keys.clone() }
    pub fn values(&self) -> impl Iterator<Item = &V> { self.keys.iter().map(move |k| &self.map[k]) }
    pub fn iter(&self) -> impl Iterator<Item = (&String, &V)> { self.keys.iter().map(move |k| (k, &self.map[k])) }
    pub fn len(&self) -> usize { self.keys.len() }
    pub fn is_empty(&self) -> bool { self.keys.is_empty() }
    pub fn clear(&mut self) { self.keys.clear(); self.map.clear(); }
    pub fn retain(&mut self, mut f: impl FnMut(&str, &V) -> bool) {
        let map = &mut self.map;
        self.keys.retain(|k| { let keep = f(k, &map[k]); if !keep { map.remove(k); } keep });
    }
}

pub struct LogEntry { pub seq: u64, pub update: Arc<Value>, pub phone: Arc<Value>, pub refs: Vec<String> }

pub struct MediaItem { pub mime_type: String, pub data: Arc<String>, pub uses: usize }

#[derive(Clone)]
pub struct QueueItem {
    pub id: String,
    pub blocks: Vec<Value>,
    /// what phones see of its text (a project's prompt without its wrapper), and with its links as `echo_text`
    pub text: String,
    pub image_count: usize,
    pub file_count: usize,
    pub echo_text: String,
    /// its text as the agent gets it, to know the agent's own echo of it by
    pub sent_text: String,
    /// a prompt of the bridge's own into a project's conversation (projectnotes.rs)
    pub note: Option<crate::protocol::ProjectNote>,
    /// The connection that sent it (`LeashMeta.clientId` on its echo).
    pub client_id: Option<String>,
    pub at: u64,
    pub echoed: bool,
    /// it waited in the queue before it was taken out to go to the agent
    pub waited: bool,
    /// the id its app gave it (sent.rs), and that app's device
    pub prompt_id: Option<String>,
    pub device: Option<String>,
}

impl QueueItem {
    pub fn summary(&self) -> crate::protocol::QueuedPrompt {
        crate::protocol::QueuedPrompt { id: self.id.clone(), text: self.text.clone(), image_count: self.image_count as u64, file_count: self.file_count as u64, at: self.at, prompt_id: self.prompt_id.clone() }
    }
}

#[derive(Clone)]
pub struct Unlisted { pub at: String, pub title: Value, pub prompted: bool }

/// Where `Session::title` came from. A title from `session_info_update` (`Info`) is authoritative and must not be
/// overwritten by a lower-signal title from `session/list` (`List`, e.g. agy's truncated first user message).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum TitleSource {
    #[default]
    None,
    List,
    Info,
}

pub struct Session {
    pub session_id: String,
    pub cwd: Option<String>,
    pub epoch: String,
    pub events: VecDeque<LogEntry>,
    /// Compacted older events evicted from `events` when it passed `max_events`, served to paged history callers.
    pub archive: Vec<CompactedEv>,
    pub archive_tools: HashMap<String, usize>,
    pub archive_trimmed: bool,
    /// What each tool call of the log has said so far, for the notes on its next event (toolnotes.rs).
    pub tool_notes: super::toolnotes::ToolNotes,
    /// a project's prompts being read out of an agent's replay (projectnotes.rs)
    pub project_notes: super::projectnotes::ProjectNotes,
    pub media: HashMap<String, MediaItem>,
    pub seq: u64,
    pub trimmed: bool,
    pub loaded: bool,
    pub loading: Option<Deferred<RpcResult<()>>>,
    pub running: bool,
    pub last_stop_reason: Option<String>,
    /// the last turn failed (stop reason "error"): how, and whether because the agent was gone
    pub last_error: Option<String>,
    pub agent_gone: bool,
    pub config_options: Value,
    pub modes: Value,
    pub chosen_mode: Option<String>,
    /// The user set its mode or Turbo from an app, and whether that left it on approve-all, as it still is (approve.rs).
    /// None: whatever it is in came from the agent or from us.
    pub mode_by_user: Option<bool>,
    /// It takes the place of a project's conversation after an undo and is being given that one's mode.
    pub mode_settling: bool,
    pub title: Value,
    pub title_source: TitleSource,
    /// Last cleaned non-empty title observed from `session/list` (to tell a real post-info rename from a stale list title).
    pub last_list_title: Option<String>,
    pub updated_at: Value,
    pub unlisted: Option<Unlisted>,
    pub synth_user_text: String,
    pub auto_approve: bool,
    /// Tool keys (`leash_workspace:Write`, `local_mcp:db__write`, …) the user chose `allow_always` for in this conversation.
    pub allowed_tools: HashSet<String>,
    /// Exact risky workspace calls the user just approved once on an Antigravity escalation card, so the bridge gate
    /// does not ask a second time for the same call.
    pub approved_once_calls: VecDeque<String>,
    /// Logged once per session when an unrecognized Antigravity permission request arrives in Auto on a workspace conversation.
    pub logged_unrecognized_agy_auto: bool,
    pub queue: Vec<QueueItem>,
    /// the queue outlived a rewind: what the user writes in place of the undone message goes before it
    pub queue_rewound: bool,
    pub steer_after_pending: bool,
    pub hold_queue: bool,
    pub accum_usage: Option<Value>,
    pub accum_models: Vec<crate::usage::ModelUsageEntry>,
    pub last_usage_model: Option<String>,
    pub turn_usage_fallback: Option<Value>,
    pub last_session_cost_usd: Option<f64>,
    pub turn_cost_latest: Option<f64>,
    /// What the agent last said its context holds (`usage_update.used`).
    pub context_used: Option<u64>,
    /// The last model request as far as the prompt cache goes, and what the apps show of it (promptcache.rs).
    pub cache_note: Option<crate::usage::cache::CacheNote>,
    pub cache_message: Option<String>,
    pub cache: Option<crate::protocol::PromptCache>,
    /// The context was compacted between turns and nothing was sent since.
    pub compaction: Option<crate::protocol::ContextCompaction>,
    pub turn_start: u64,
    pub turn_first_output: u64,
    pub speed_clock: crate::usage::TurnSpeedClock,
    pub subscribers: Vec<ClientRef>,
    pub commands: Option<Value>,
    pub prompt_suggestions: Option<Value>,
    pub last_active: u64,
    pub ext_baseline: Option<f64>,
    pub released_elsewhere: bool,
    pub end_pending: bool,
    pub turn_ended_at: Option<u64>,
    pub inflight: i64,
    pub turn_seq: u64,
    pub shell_context: Vec<String>,
    pub shell_running: bool,
    pub end_noticed_at: Option<u64>,
    /// who wrote here, and the log before the last reload (sent.rs)
    pub wrote: Vec<super::sent::WroteMark>,
    pub prior: Option<super::sent::PriorLog>,
}

impl Session {
    pub fn new(session_id: &str, cwd: Option<String>) -> Self {
        Session {
            session_id: session_id.to_string(), cwd, epoch: rt_epoch(), events: VecDeque::new(),
            archive: Vec::new(), archive_tools: HashMap::new(), archive_trimmed: false, tool_notes: Default::default(), project_notes: Default::default(),
            media: HashMap::new(), seq: 0,
            trimmed: false, loaded: false, loading: None, running: false, last_stop_reason: None, last_error: None, agent_gone: false, config_options: Value::Null,
            modes: Value::Null, chosen_mode: None, mode_by_user: None, mode_settling: false, title: Value::Null, title_source: TitleSource::None, last_list_title: None, updated_at: Value::Null, unlisted: None,
            synth_user_text: String::new(), auto_approve: false, allowed_tools: HashSet::new(), approved_once_calls: VecDeque::new(), logged_unrecognized_agy_auto: false, queue: Vec::new(), queue_rewound: false, steer_after_pending: false, hold_queue: false, accum_usage: None,
            accum_models: Vec::new(), last_usage_model: None, turn_usage_fallback: None, last_session_cost_usd: None, turn_cost_latest: None,
            context_used: None, cache_note: None, cache_message: None, cache: None, compaction: None,
            turn_start: 0, turn_first_output: 0, speed_clock: crate::usage::TurnSpeedClock::default(), subscribers: Vec::new(), commands: None, prompt_suggestions: None, last_active: 0, ext_baseline: None,
            released_elsewhere: false, end_pending: false, turn_ended_at: None, inflight: 0, turn_seq: 0, shell_context: Vec::new(),
            shell_running: false, end_noticed_at: None, wrote: Vec::new(), prior: None,
        }
    }
    pub fn reset_for_reload(&mut self) {
        self.keep_prior();
        self.epoch = rt_epoch();
        self.events.clear();
        self.archive.clear();
        self.archive_tools.clear();
        self.archive_trimmed = false;
        self.tool_notes = Default::default();
        self.project_notes = Default::default();
        self.media.clear();
        self.prompt_suggestions = None;
        self.seq = 0;
        self.trimmed = false;
    }
    pub fn subscribe(&mut self, c: &ClientRef) {
        if !self.subscribers.iter().any(|x| Arc::ptr_eq(x, c)) { self.subscribers.push(c.clone()); }
        c.subs.lock().unwrap().insert(self.session_id.clone());
    }
    pub fn unsubscribe(&mut self, c: &ClientRef) { self.subscribers.retain(|x| !Arc::ptr_eq(x, c)); }
    pub fn queue_summary(&self) -> Vec<crate::protocol::QueuedPrompt> { self.queue.iter().map(QueueItem::summary).collect() }
    pub fn view(&self) -> SessionView {
        SessionView {
            session_id: self.session_id.clone(), cwd: self.cwd.clone(), running: self.running, last_stop_reason: self.last_stop_reason.clone(),
            turn_start: self.turn_start, turn_ended_at: self.turn_ended_at, end_noticed_at: self.end_noticed_at, turn_seq: self.turn_seq,
            title: self.title.clone(), loaded: self.loaded, queue_ids: self.queue.iter().map(|q| q.id.clone()).collect(), error: self.last_error.clone(), agent_gone: self.agent_gone, last_seq: self.seq,
        }
    }
}

pub(crate) fn rt_epoch() -> String { crate::crypto::random_hex(6) }

/// A git working-tree snapshot captured before a user turn ran, so "Undo to this point" can optionally revert files.
#[derive(Clone, Debug)]
pub struct FileCheckpoint {
    pub turn_index: usize,
    pub prompt_hash: String,
    pub first_seq: u64,
    pub message_id: Option<String>,
    pub tree: String,
    pub root: String,
    pub head: Option<String>,
    pub at: u64,
}

/// A session as hub events carry it (the fields team.rs and notify.rs read, at the moment of the event).
#[derive(Clone, Debug)]
pub struct SessionView {
    pub session_id: String,
    pub cwd: Option<String>,
    pub running: bool,
    pub last_stop_reason: Option<String>,
    pub turn_start: u64,
    pub turn_ended_at: Option<u64>,
    pub end_noticed_at: Option<u64>,
    pub turn_seq: u64,
    pub title: Value,
    pub loaded: bool,
    /// what waited in its queue at that moment (a turn that ends hands straight to it)
    pub queue_ids: Vec<String>,
    /// last_stop_reason "error": what failed, and whether the agent was gone
    pub error: Option<String>,
    pub agent_gone: bool,
    /// the log's end at that moment (what comes after a turn's end is the next one's)
    pub last_seq: u64,
}

/// A subagent session the agent announced (or the bridge made up from agy's invoke_subagent).
#[derive(Clone)]
pub struct Child {
    pub root: String,
    pub parent: String,
    pub title: Value,
    pub description: Value,
    pub state: Value,
    pub model_config: Value,
    pub live: bool,
    pub synthetic: bool,
    pub tool_call_id: Value,
    pub agy_conversation_id: Option<String>,
    pub launched_at: u64,
    pub launch_completed_at: u64,
    pub seen_busy_in_db: bool,
    pub settled: bool,
    pub modeled: bool,
    pub prompted: bool,
    pub replied: bool,
}

/// Pending agy subagent management / messaging tool call tracked across tool_call -> tool_call_update.
#[derive(Clone, Debug, PartialEq)]
pub enum SynthManageAction {
    KillAll,
    Kill(Vec<String>),
    List,
    SendMessage { recipient: String, message: Option<String> },
}

#[derive(Clone)]
pub struct Pending {
    pub key: String,
    pub rpc_id: Value,
    pub method: crate::protocol::RequestMethod,
    pub params: Value,
    pub session_id: String,
    pub subagent: Option<crate::protocol::RequestSubagent>,
    pub created_at: u64,
    pub noticed_at: Option<u64>,
    /// Set for a permission the bridge itself asks for (a bridge-run mutating tool): the waiting thread gets the final
    /// outcome here; `rpc_id` is null so nothing is answered on the agent's connection.
    pub bridge_waiter: Option<std::sync::mpsc::Sender<Value>>,
    /// The bridge-gated tool this permission is about ("server:tool"): "always allow" is kept under this name.
    pub tool_key: Option<String>,
    /// Exact call key (`risk::call_key`) for a recognized Antigravity workspace card shown in Auto mode, so approving it
    /// once lets the matching bridge risk gate pass without a second card.
    pub agy_call_key: Option<String>,
}

pub struct LocksCache { pub at: u64, pub value: Value }

pub struct State {
    pub agent: Option<AcpProcess>,
    /// which start of the agent `agent` is (exit events of an older one are ignored)
    pub agent_gen: u64,
    pub agent_state: &'static str,
    /// this start of the agent failed, and `agent_error` says why
    pub start_failed: bool,
    pub agent_info: Value,
    /// why the agent is down (the apps word it)
    pub agent_error: Option<crate::protocol::AgentProblem>,
    pub agent_command: String,
    pub agent_args: Vec<String>,
    pub agent_env: crate::platform::Env,
    pub unavailable: Option<Vec<crate::protocol::AgentInstall>>,
    pub restart_delay: u64,
    pub restart_timer: Option<TimerId>,
    pub stopping: bool,
    pub steering_broken: bool,
    pub native_subagents: bool,
    pub stderr_tail: VecDeque<String>,
    pub sessions: OMap<Session>,
    pub pending: OMap<Pending>,
    pub next_key: u64,
    /// what became of the prompts the apps sent (sent.rs)
    pub sent: super::sent::SentLog,
    pub known_cwds: OMap<String>,
    /// Last cleaned title reported by `session/list` for each conversation.
    pub known_titles: OMap<String>,
    /// When each listed conversation last changed, as the agent says (`updatedAt`, ms).
    pub listed_at: OMap<u64>,
    pub children: OMap<Child>,
    pub synth_tool_children: OMap<String>,
    pub synth_manage_tools: HashMap<String, SynthManageAction>,
    pub subagent_poll_inflight: bool,
    pub mcp_calls: HashMap<String, rt::Cancel>,
    /// Active Antigravity MCP calls tracked by `(session, toolCallId)` so bare updates/requests can be tied.
    pub agy_calls: crate::workspace::agycall::Calls,
    pub locks_cache: Option<LocksCache>,
    pub locks_inflight: Option<Deferred<Value>>,
    pub lock_own_writes: bool,
    pub locked_notified: OMap<String>,
    /// hub events to hand to listeners once the lock is let go
    pub outbox: Vec<super::HubEvent>,
    /// /btw forks with a prompt in flight: fork sessionId -> the answer so far
    pub btw_forks: HashMap<String, String>,
    /// /btw forks, left out of session/list for as long as the bridge runs (agy keeps listing them after close)
    pub hidden_sessions: HashSet<String>,
    /// Sessions that were running when the previous bridge shut down; shown as `agent_exited` on first attach.
    pub interrupted_on_restart: HashSet<String>,
    /// this bridge's wrapper key and the projects' conversations: "", or for an active project's current coordinator its project id
    pub project_key: String,
    pub project_sessions: HashMap<String, String>,
    /// Antigravity Orchestrator toggle (None: agent has no Orchestrator; Some(bool): global preference, default true)
    pub orchestrator: Option<bool>,
    /// Last explicitly chosen non-orchestrator model on this hub (used as fallback when Orchestrator is off)
    pub last_standalone_model: Option<String>,
    /// Per-session pre-turn workspace file checkpoints (git tree SHAs), persisted under state_dir.
    pub checkpoints: HashMap<String, Vec<FileCheckpoint>>,
    /// Learned UTF-8 bytes per output token by model, persisted under state_dir (see usage::bytes_per_token).
    pub bytes_per_token: crate::usage::BytesPerToken,
    /// Live state of native harness self-update (`bridge/updateAgent`).
    pub agent_update: Option<crate::protocol::AgentUpdate>,
}
