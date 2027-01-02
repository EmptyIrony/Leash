//! The hub owns one agent process (`agy acp`, claude-agent-acp, codex-acp), keeps each session's event log and fans
//! everything out to the connected phones. hub.mjs in one struct, split by concern:
//!
//! - state.rs: what is kept (sessions, logs, subagents, pending requests)
//! - agent.rs: starting, restarting and stopping the agent; the helper process
//! - log.rs: recording updates, trimming, bridge/media
//! - subagents.rs: child sessions, and the ones made up from agy's invoke_subagent
//! - inbound.rs: what the agent sends (notifications, permission and MCP requests)
//! - working.rs: keeps the agent waiting for an MCP call that takes long
//! - locks.rs: "open elsewhere" locks and idle closing
//! - sessions.rs: session/new, load, list and attach
//! - turns.rs: prompts, steering, the queue
//! - sent.rs: what became of each prompt an app sent, so none runs twice
//! - extras.rs: "!" shell, /btw, uploads, browsing and reading files
//! - calls.rs: the phone's calls, dispatched
//! - approve.rs: approve-all (Turbo, Bypass permissions, Full access), and a project's tasks put on it
//!
//! Concurrency: the state sits behind one mutex that is never held across a blocking call (the agent, the helper);
//! work that waits runs on the caller's thread with the lock let go, and listeners run once it is.

pub mod util;
pub mod snapshot;
pub mod state;
mod agent;
mod log;
mod subagents;
mod inbound;
mod locks;
mod nearby;
mod promptcache;
mod sent;
mod sessions;
mod turns;
mod extras;
mod undo;
pub mod update;
mod working;
mod calls;
mod approve;
pub mod toolnotes;
pub mod projectnotes;

pub use approve::Followed;
pub use locks::COORDINATOR_IDLE_CLOSE_MS;
pub use state::SessionView;
pub use update::{AgentUpdateOutcome, UpdateAgentFn};
use crate::acp::{RpcError, RpcResult};
use crate::client::{ClientRef, Clients};
use crate::json::Value;
use crate::platform::{self, Env};
use crate::protocol::{self, AgentProblem, AgentProblemKind, AgentState, AgentSummary, BridgeHost, BridgeInfo, AgentRequest, QuotaInfo, QuotaPush, UndoMode};
use crate::rt::{self, Cancel, TimerId};
use state::*;
use std::collections::{HashMap, HashSet, VecDeque};
use std::ops::{Deref, DerefMut};
use std::sync::{Arc, Mutex, MutexGuard, Weak};

pub const BRIDGE_VERSION: &str = match option_env!("LEASH_BRIDGE_VERSION") {
    Some(v) if !v.is_empty() => v,
    _ => env!("CARGO_PKG_VERSION"),
};
pub const BRIDGE_PROTOCOL: u32 = 1;
/// Phone attachments (base64 grows them by 4/3; the bridge accepts frames up to 48 MiB).
pub const MAX_UPLOAD: usize = 25 * 1024 * 1024;

pub type LogFn = Arc<dyn Fn(String) + Send + Sync>;
pub type LocksFn = Arc<dyn Fn() -> RpcResult<Value> + Send + Sync>;
/// Request for `SubagentStatusFn`: bound child conversation IDs plus parent root sessions with unbound subagents.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct SubagentQuery {
    pub child_ids: Vec<String>,
    pub parent_ids: Vec<String>,
}

/// Live status of an Antigravity subagent conversation from `conversation_summaries.db`.
#[derive(Clone, Debug, PartialEq)]
pub struct SubagentStatus {
    pub conversation_id: String,
    pub parent_id: String,
    pub role: Option<String>,
    pub type_name: Option<String>,
    pub created_at_ms: u64,
    pub modified_at_ms: u64,
    pub busy: bool,
    pub killed: bool,
}

/// Live status of Antigravity synthetic subagents from the agent's status DB.
pub type SubagentStatusFn = Arc<dyn Fn(&SubagentQuery) -> Result<Vec<SubagentStatus>, String> + Send + Sync>;
/// recheck(): the agent's command, now found: {command, args?, env?}
pub type RecheckFn = Arc<dyn Fn() -> Option<Value> + Send + Sync>;
/// Removes a /btw fork's conversation from the agent's own storage once it is closed (agy keeps every one).
pub type CleanupForkFn = Arc<dyn Fn(&str) -> Result<(), String> + Send + Sync>;

/// The user's extensions (extensions.rs; the code itself runs in the sidecar, on Bun).
pub trait ExtensionsApi: Send + Sync {
    fn size(&self) -> usize;
    /// {mcpServers, prompts, ids, names} for a conversation being created, or null
    fn declare(&self, args: Value) -> RpcResult<Value>;
    /// the same for one being loaded (args has sessionId)
    fn declarations(&self, args: Value) -> RpcResult<Value>;
    fn bind(&self, ids: &Value, session_id: &str);
    fn drop_ids(&self, ids: &Value);
    fn retire(&self, hub_id: &str, session_id: &str, keep: &Value);
    fn serves(&self, hub_id: &str, session_id: &str, name: &str) -> bool;
    /// All active MCP server wire names registered for `name` in `(hub_id, session_id)`, newest first.
    /// During a reload (between `declarations` and `retire`), both the new and old entries may briefly coexist.
    fn wire_names(&self, hub_id: &str, session_id: &str, name: &str) -> Vec<String> {
        self.serves(hub_id, session_id, name).then(|| vec![name.to_string()]).unwrap_or_default()
    }
    /// The newest MCP server name registered on the wire for `name` in `(hub_id, session_id)`, when served.
    /// For Antigravity stdio relays this carries a per-session suffix so concurrent sessions never collide.
    fn wire_name(&self, hub_id: &str, session_id: &str, name: &str) -> Option<String> {
        self.wire_names(hub_id, session_id, name).into_iter().next()
    }
    /// Whether `wire_name` is an active MCP server name this bridge registered for `name` in `(hub_id, session_id)`.
    fn serves_wire(&self, hub_id: &str, session_id: &str, name: &str, wire_name: &str) -> bool {
        self.wire_names(hub_id, session_id, name).iter().any(|w| w == wire_name)
    }
    fn names(&self, hub_id: &str, session_id: &str) -> Vec<String>;
    fn binding(&self, _hub_id: &str, _session_id: &str, _name: &str) -> Option<Value> { None }
    fn owns(&self, server_id: &str) -> bool;
    /// Gives an existing conversation one of the extensions (the Team's tools), from its next load on.
    fn grant(&self, _hub_id: &str, _session_id: &str, _name: &str, _binding: Value) {}
    /// Nobody goes on with the conversation, or with the part of it that `gone` finds texts in; `heir` goes on with the rest
    /// (ext/mod.rs).
    fn abandoned(&self, _hub_id: &str, _session_id: &str, _gone: Option<&dyn Fn(&str) -> bool>, _heir: Option<&str>) {}
    fn handle(&self, hub_id: &str, params: Value, cancel: Cancel) -> RpcResult;
}

/// "Phone Use": the MCP server that operates the iPhone a conversation is shown on (phone.rs).
pub trait PhoneApi: Send + Sync {
    fn declare(&self) -> Value;
    fn bind(&self, server_id: &str, session_id: &str);
    fn drop_server(&self, server_id: &str);
    fn has(&self, session_id: &str) -> bool;
    fn declarations(&self, session_id: &str) -> Vec<Value>;
    fn handle(&self, params: Value, cancel: Cancel) -> RpcResult;
}

/// What the phone needs to make a PhoneApi for this hub.
pub struct PhoneCtx { pub clients: Clients, pub state_file: Option<String>, pub version: &'static str, pub log: LogFn }
pub type PhoneFactory = Arc<dyn Fn(PhoneCtx) -> Arc<dyn PhoneApi> + Send + Sync>;

/// A quota poller (quota.rs).
pub trait QuotaApi: Send + Sync {
    fn latest(&self) -> Value;
    fn refresh(&self, max_age_ms: u64) -> Result<Value, String>;
    fn set_on_update(&self, f: Box<dyn Fn(Value) + Send + Sync>);
    /// Cancel any in-flight poll and stop its child process when the bridge/hub shuts down.
    fn stop(&self) {}
}

/// Every exit of an agent's quota reading (pushes, bridge/quota, hello/state, bridge/usage) goes through
/// here: the poller's loose reading becomes a typed `QuotaInfo` carrying the bridge-priced baselines
/// (`usage::budget::live_quota`).
pub struct AgentQuota { agent: String, inner: Arc<dyn QuotaApi> }

impl AgentQuota {
    pub fn latest(&self) -> Option<QuotaInfo> { crate::usage::budget::live_quota(&self.agent, &self.inner.latest()) }
    pub fn refresh(&self, max_age_ms: u64) -> Result<Option<QuotaInfo>, String> {
        self.inner.refresh(max_age_ms).map(|q| crate::usage::budget::live_quota(&self.agent, &q))
    }
    pub fn stop(&self) { self.inner.stop(); }
}

pub enum Locks { Default, Off, With(LocksFn) }
/// Persist the global Orchestrator preference (agy) to config.json.
pub type OrchestratorChangeFn = Arc<dyn Fn(bool) + Send + Sync>;

pub struct HubOptions {
    pub id: String,
    pub label: String,
    pub agent_command: String,
    pub agent_args: Vec<String>,
    pub agent_cwd: String,
    pub agent_env: Env,
    pub log: LogFn,
    pub max_events: usize,
    pub home: String,
    pub session_meta: Option<Value>,
    pub helper: Option<Vec<String>>,
    pub max_listed: usize,
    pub list_per_cwd: bool,
    pub idle_close_ms: u64,
    pub locks: Locks,
    pub locks_max_age_ms: u64,
    pub lock_sweep_ms: u64,
    pub subagent_status: Option<SubagentStatusFn>,
    pub subagent_poll_ms: u64,
    pub synth_subagent_grace_ms: u64,
    pub turbo: Option<bool>,
    pub btw: Option<bool>,
    pub cleanup_fork: Option<CleanupForkFn>,
    /// Not installed: what would fix it (AgentProblem.install).
    pub unavailable: Option<Vec<crate::protocol::AgentInstall>>,
    pub recheck: Option<RecheckFn>,
    pub state_dir: Option<String>,
    pub extensions: Option<Arc<dyn ExtensionsApi>>,
    pub prompt_via: Option<String>,
    pub default_mode: Option<String>,
    pub orchestrator: Option<bool>,
    pub on_orchestrator_change: Option<OrchestratorChangeFn>,
    pub remote: Option<bool>,
    /// whether a remote agent runs in a container on this computer (config.json); None: found out when it matters (nearby.rs)
    pub container: Option<bool>,
    pub phone: Option<PhoneFactory>,
    pub usage: Option<crate::usage::UsageStore>,
    /// How long the agent's prompt cache is kept (the hint above the composer).
    pub prompt_cache: crate::usage::cache::CachePolicy,
    /// Native harness updater (`agy update`, `claude update`, `codex update`).
    pub update_agent: Option<UpdateAgentFn>,
    /// the helper run on this computer: [bun, flags…, .../remote/helper.mjs]
    pub local_helper: Vec<String>,
    /// Optional replacement `session_meta` applied only to sessions where the `workspace` MCP extension actually
    /// attached (so an agent that cannot accept bridge MCP servers — e.g. a remote/Docker adapter without MCP over
    /// ACP — never gets its local tools disabled via `disallowedTools` without having the workspace tools).
    pub workspace_session_meta: Option<Value>,
    /// Shared desktop workspace peer registry (for per-session desktop workspace routing).
    pub workspace_peers: Option<Arc<crate::workspace::WorkspacePeers>>,
}

impl Default for HubOptions {
    fn default() -> Self {
        let home = platform::home_dir();
        HubOptions {
            id: "agy".into(), label: "Antigravity".into(), agent_command: String::new(), agent_args: vec!["acp".into()],
            agent_cwd: home.clone(), agent_env: platform::process_env(), log: Arc::new(|s| println!("{}", s)), max_events: 10000,
            home, session_meta: None, helper: None, max_listed: 0, list_per_cwd: false, idle_close_ms: 20 * 60 * 1000,
            locks: Locks::Default, locks_max_age_ms: 3000, lock_sweep_ms: 15000, subagent_status: None, subagent_poll_ms: 2500, synth_subagent_grace_ms: 4000, turbo: None, btw: None, cleanup_fork: None, unavailable: None,
            recheck: None, state_dir: None, extensions: None, prompt_via: None, default_mode: None, orchestrator: None, on_orchestrator_change: None, remote: None, container: None, phone: None, usage: None,
            prompt_cache: Default::default(), update_agent: None,
            local_helper: vec!["bun".into(), "helper.mjs".into()],
            workspace_session_meta: None,
            workspace_peers: None,
        }
    }
}

/// What a hub tells the rest of the bridge (EventEmitter events of hub.mjs).
#[derive(Clone, Debug)]
pub enum HubEvent {
    /// a turn ended (its prompt returned and its last subagent finished)
    TurnEnd(SessionView),
    /// a turn's state changed (the Team board shows who works)
    Turn(SessionView),
    Created(SessionView),
    /// a permission or elicitation request waits on a phone: {key, method, sessionId, params, ...}
    Attention(Value),
    /// such a request no longer waits (answered: a client answered it, else it was withdrawn)
    Resolved { session_id: String, key: String, answered: bool },
    /// what a project conversation's context holds (tokens), as its agent says
    Context { session_id: String, used: u64, size: u64 },
    /// the agent came up or went down (agent_state)
    Agent(&'static str),
    /// a conversation was branched off `from`; undo: it takes its place (an undo that needs a new conversation)
    Forked { from: String, to: String, undo: bool },
    /// a conversation's context was compacted (earlier in-conversation turns may have been summarized away)
    Compacted { session_id: String },
    /// a conversation's history was rewound in place
    Rewound { session_id: String },
    /// the mode or Turbo of a project's conversation was set; by_user: from an app (else by the agent or an extension)
    Mode { session_id: String, by_user: bool },
}

/// Machine-only text the bridge appends to a conversation's next prompt (projects/ current notes), with a completion
/// callback told whether the prompt reached the agent. Dropping without calling `finish` settles it as not delivered.
pub struct PromptAddition {
    pub text: String,
    finish: Option<Box<dyn FnOnce(bool) + Send>>,
}

impl PromptAddition {
    pub fn new(text: String, finish: impl FnOnce(bool) + Send + 'static) -> Self {
        PromptAddition { text, finish: Some(Box::new(finish)) }
    }
    pub fn finish(mut self, delivered: bool) {
        if let Some(f) = self.finish.take() { f(delivered); }
    }
}

impl Drop for PromptAddition {
    fn drop(&mut self) {
        if let Some(f) = self.finish.take() { f(false); }
    }
}

pub type ProjectPromptFn = Arc<dyn Fn(&str) -> Option<PromptAddition> + Send + Sync>;

/// Told that a project's conversation is loaded (no hub lock held).
pub type ProjectLoadedFn = Arc<dyn Fn(&str) + Send + Sync>;

pub type Listener = Arc<dyn Fn(&HubEvent) + Send + Sync>;

pub struct Core {
    pub id: String,
    pub label: String,
    pub home: String,
    pub agent_cwd: String,
    pub max_events: usize,
    pub session_meta: Option<Value>,
    pub workspace_session_meta: Option<Value>,
    pub workspace_peers: Option<Arc<crate::workspace::WorkspacePeers>>,
    pub helper: Option<Vec<String>>,
    pub local_helper: Vec<String>,
    pub max_listed: usize,
    pub list_per_cwd: bool,
    pub idle_close_ms: u64,
    pub locks_max_age_ms: u64,
    pub lock_reuse_ms: u64,
    pub default_mode: Option<String>,
    pub on_orchestrator_change: Option<OrchestratorChangeFn>,
    pub turbo: bool,
    /// /btw as config.json sets it (None: on when there is a helper or the agent can fork a session)
    pub btw_opt: Option<bool>,
    pub cleanup_fork: Option<CleanupForkFn>,
    pub remote: bool,
    container: Option<bool>,
    /// what nearby.rs found out about the agent with this pid
    container_seen: Mutex<Option<(Option<u32>, bool)>>,
    pub prompt_via: Option<String>,
    pub state_dir: Option<String>,
    pub recheck: Option<RecheckFn>,
    pub locks_fn: Option<LocksFn>,
    pub subagent_status: Option<SubagentStatusFn>,
    pub synth_subagent_grace_ms: u64,
    pub extensions: Option<Arc<dyn ExtensionsApi>>,
    pub phone: Arc<dyn PhoneApi>,
    pub usage: Option<crate::usage::UsageStore>,
    pub cache_policy: crate::usage::cache::CachePolicy,
    pub update_agent: Option<UpdateAgentFn>,
    pub quota: Mutex<Option<Arc<AgentQuota>>>,
    pub clients: Clients,
    log_fn: LogFn,
    st: Mutex<State>,
    listeners: Mutex<Vec<Listener>>,
    timers: Mutex<Vec<TimerId>>,
    project_prompt: Mutex<Option<ProjectPromptFn>>,
    project_loaded: Mutex<Option<ProjectLoadedFn>>,
    /// by session: whoever changes the mode of a project's conversation (approve.rs)
    mode_turns: Mutex<HashMap<String, Arc<Mutex<()>>>>,
    /// this start of the hub: ends its request keys and queue ids, so an answer to an old one finds nothing
    boot: String,
    sent_write: Mutex<()>,
}

/// A hub; clones share it.
#[derive(Clone)]
pub struct Hub(Arc<Core>);

impl Deref for Hub { type Target = Core; fn deref(&self) -> &Core { &self.0 } }

/// A hub that something it owns can point back to (the agy lock asks for the agent's pid).
#[derive(Clone)]
pub struct WeakHub(std::sync::Weak<Core>);
impl WeakHub { pub fn upgrade(&self) -> Option<Hub> { self.0.upgrade().map(Hub) } }
impl Hub {
    pub fn downgrade(&self) -> WeakHub { WeakHub(Arc::downgrade(&self.0)) }
    /// The running agent's pid.
    pub fn agent_pid(&self) -> Option<u32> { self.lock().agent.as_ref().and_then(|a| a.pid()) }
    /// Whether the hub currently has a live agent child process.
    pub fn has_live_agent(&self) -> bool { self.lock().agent.as_ref().is_some_and(|a| a.is_alive()) }
}

/// The locked state. Events queued while it is held go to the listeners when it is let go.
pub struct Locked<'a> { core: &'a Core, g: Option<MutexGuard<'a, State>> }

impl Deref for Locked<'_> { type Target = State; fn deref(&self) -> &State { self.g.as_ref().unwrap() } }
impl DerefMut for Locked<'_> { fn deref_mut(&mut self) -> &mut State { self.g.as_mut().unwrap() } }

impl Drop for Locked<'_> {
    fn drop(&mut self) {
        let Some(mut g) = self.g.take() else { return };
        let events = std::mem::take(&mut g.outbox);
        drop(g);
        if events.is_empty() { return; }
        let ls = self.core.listeners.lock().unwrap().clone();
        for e in &events { for l in &ls { l(e); } }
    }
}

struct NoPhone;
impl PhoneApi for NoPhone {
    fn declare(&self) -> Value { obj! { "type" => "acp", "name" => "phone", "serverId" => crate::crypto::uuid() } }
    fn bind(&self, _: &str, _: &str) {}
    fn drop_server(&self, _: &str) {}
    fn has(&self, _: &str) -> bool { false }
    fn declarations(&self, _: &str) -> Vec<Value> { Vec::new() }
    fn handle(&self, _: Value, _: Cancel) -> RpcResult { Err(RpcError::of(-32601, crate::protocol::CallProblem { feature: Some(crate::protocol::AgentFeature::PhoneUse), ..crate::protocol::CallFailure::Unsupported.into() }, "phone use is not available")) }
}

impl Core {
    pub fn log(&self, s: impl AsRef<str>) { (self.log_fn)(format!("[{}] {}", self.id, s.as_ref())) }
    /// A key for a request (`r`) or a queued message (`q`): `claude:r3.5f0c2a`.
    pub(crate) fn next_key(&self, st: &mut State, kind: char) -> String {
        let n = st.next_key;
        st.next_key += 1;
        format!("{}:{}{}.{}", self.id, kind, n, self.boot)
    }
    pub fn lock(&self) -> Locked<'_> { Locked { core: self, g: Some(self.st.lock().unwrap()) } }

    /// Send to every client (hub.broadcast: agentId added).
    pub fn broadcast(&self, msg: Value) {
        let mut m = msg;
        m.set("agentId", self.id.as_str());
        self.clients.send_all(&m);
    }

    pub fn quota(&self) -> Option<Arc<AgentQuota>> { self.quota.lock().unwrap().clone() }

    pub fn phone_use(st: &State) -> bool { st.agent_info.at(&["agentCapabilities", "mcpCapabilities", "acp"]).truthy() }
    pub fn protocol_steers(st: &State) -> bool { st.agent_info.at(&["_meta", "steering", "supported"]).truthy() && !st.steering_broken }
    /// Whether this hub runs Antigravity (`agy acp`), known from its config (`prompt_via`) or its ACP capabilities.
    pub fn is_agy(&self, st: &State) -> bool {
        self.prompt_via.as_deref() == Some("antigravity")
            || st.agent_info.at(&["agentCapabilities", "_meta", "antigravity"]).truthy()
    }
    pub fn prompt_steers(&self, st: &State) -> bool { self.is_agy(st) && !st.steering_broken }
    pub fn steers(&self, st: &State) -> bool { Self::protocol_steers(st) || self.prompt_steers(st) }
    pub fn caps(st: &State) -> &Value { st.agent_info.get("agentCapabilities") }
    /// The agent takes ACP session/fork (agy 1.5.23+), so /btw can ask a throwaway fork over ACP.
    pub fn can_fork_btw(st: &State) -> bool { Self::caps(st).at(&["sessionCapabilities", "fork"]).truthy() }
    /// /btw side questions: as config.json says, else when the helper (Claude Code) or a session fork can answer them.
    pub fn side_questions(&self, st: &State) -> bool { self.btw_opt.unwrap_or(self.helper.is_some() || Self::can_fork_btw(st)) }
    /// Native ACP rewind RPC method advertised by the agent ("session/rewind" or "_session/rewind").
    pub fn rewind_method(st: &State) -> Option<&'static str> {
        if Self::caps(st).at(&["sessionCapabilities", "rewind"]).truthy()
            || Self::caps(st).at(&["session_capabilities", "rewind"]).truthy()
        {
            return Some("session/rewind");
        }
        let has_air_rewind = |v: &Value| v.items().iter().any(|c| c.as_str() == Some("sessionRewind"));
        if has_air_rewind(st.agent_info.at(&["_meta", "jetbrains", "air", "capabilities"]))
            || has_air_rewind(Self::caps(st).at(&["_meta", "jetbrains", "air", "capabilities"]))
        {
            return Some("_session/rewind");
        }
        None
    }
    /// Undo mode supported by this agent ("rewind" for native in-place rewind, "fork" for per-turn fork, None otherwise).
    pub fn undo_capability(st: &State) -> Option<UndoMode> {
        if Self::rewind_method(st).is_some() {
            Some(UndoMode::Rewind)
        } else if Self::can_fork_btw(st) {
            Some(UndoMode::Fork)
        } else {
            None
        }
    }
    pub(crate) fn interrupted_file(&self) -> Option<String> {
        self.state_dir.as_ref().map(|d| platform::join(platform::Platform::current(), &[d, &format!("interrupted-{}.json", self.id)]))
    }
    pub(crate) fn hidden_file(&self) -> Option<String> {
        self.state_dir.as_ref().map(|d| platform::join(platform::Platform::current(), &[d, &format!("hidden-{}.json", self.id)]))
    }
    /// Remember an uncleaned /btw fork ID under `~/.leash/` so it stays out of Leash's session list across restarts.
    pub(crate) fn persist_hidden_session(&self, sid: &str) {
        let Some(path) = self.hidden_file() else { return };
        let mut ids: Vec<String> = std::fs::read_to_string(&path).ok()
            .and_then(|raw| crate::json::parse(&raw).ok())
            .map(|v| v.items().iter().filter_map(|x| x.as_str().filter(|s| !s.is_empty()).map(String::from)).collect())
            .unwrap_or_default();
        ids.retain(|x| x != sid);
        ids.push(sid.to_string());
        if ids.len() > 500 { ids.drain(..ids.len() - 500); }
        if let Some(dir) = std::path::Path::new(&path).parent() { let _ = std::fs::create_dir_all(dir); }
        let arr = Value::Array(ids.into_iter().map(Value::from).collect());
        if let Err(e) = crate::config::write_private(&path, &arr.to_json()) {
            self.log(format!("failed to persist hidden session {}: {}", sid, e));
        }
    }
}

/// This run of the bridge (`BridgeHost.boot`): what it only keeps in memory is gone under another one.
pub fn boot_id() -> &'static str {
    static ID: std::sync::OnceLock<String> = std::sync::OnceLock::new();
    ID.get_or_init(|| crate::crypto::random_hex(6))
}

fn bytes_per_token_path(state_dir: Option<&str>, id: &str) -> Option<String> {
    state_dir.map(|d| platform::join(platform::Platform::current(), &[d, &format!("bytes-per-token-{}.json", id)]))
}

/// The learned bytes-per-token for the session's current model, rounded for the wire.
pub(crate) fn session_bytes_per_token(st: &State, s: &Session) -> f64 {
    crate::usage::bytes_per_token::wire(st.bytes_per_token.get(Some(&session_model_key(s))))
}

impl Core {
    pub(crate) fn persist_bytes_per_token(&self, snapshot: Value) {
        let Some(path) = bytes_per_token_path(self.state_dir.as_deref(), &self.id) else { return };
        if let Some(dir) = std::path::Path::new(&path).parent() { let _ = std::fs::create_dir_all(dir); }
        if let Err(e) = crate::config::write_private(&path, &snapshot.to_json()) {
            self.log(format!("failed to persist bytes-per-token: {}", e));
        }
    }
}

/// The model a session's bytes-per-token is learned and looked up under: the model option's current value
/// (Claude's "default" resolves to its described family), "unknown" when the agent has no model option.
pub(crate) fn session_model_key(s: &Session) -> String {
    crate::usage::resolve_session_model(&s.config_options, None)
}

fn load_interrupted_ids(state_dir: Option<&str>, id: &str) -> HashSet<String> {
    let Some(dir) = state_dir else { return HashSet::new() };
    let path = platform::join(platform::Platform::current(), &[dir, &format!("interrupted-{}.json", id)]);
    let Ok(raw) = std::fs::read_to_string(&path) else { return HashSet::new() };
    let _ = std::fs::remove_file(&path);
    crate::json::parse(&raw).ok().map(|v| v.items().iter().filter_map(|x| x.as_str().filter(|s| !s.is_empty()).map(String::from)).collect()).unwrap_or_default()
}

fn load_hidden_ids(state_dir: Option<&str>, id: &str) -> HashSet<String> {
    let Some(dir) = state_dir else { return HashSet::new() };
    let path = platform::join(platform::Platform::current(), &[dir, &format!("hidden-{}.json", id)]);
    let Ok(raw) = std::fs::read_to_string(&path) else { return HashSet::new() };
    crate::json::parse(&raw).ok().map(|v| v.items().iter().filter_map(|x| x.as_str().filter(|s| !s.is_empty()).map(String::from)).collect()).unwrap_or_default()
}

impl Hub {
    pub fn new(o: HubOptions) -> Hub {
        let lock_reuse_ms = if o.locks_max_age_ms > 0 && o.lock_sweep_ms > 0 { o.locks_max_age_ms.max(o.lock_sweep_ms + 5000) } else { o.locks_max_age_ms };
        let has_helper = o.helper.is_some();
        let clients = Clients::new();
        let id = o.id.clone();
        let log_fn = o.log.clone();
        let hub_log: LogFn = { let l = o.log.clone(); let id = id.clone(); Arc::new(move |s| l(format!("[{}] {}", id, s))) };
        let phone: Arc<dyn PhoneApi> = match &o.phone {
            Some(f) => f(PhoneCtx { clients: clients.clone(), state_file: o.state_dir.as_ref().map(|d| platform::join(platform::Platform::current(), &[d, &format!("phone-use-{}.json", id)])), version: BRIDGE_VERSION, log: hub_log }),
            None => Arc::new(NoPhone),
        };
        let interrupted_on_restart = load_interrupted_ids(o.state_dir.as_deref(), &id);
        let hidden_sessions = load_hidden_ids(o.state_dir.as_deref(), &id);
        let checkpoints = undo::load_checkpoints(o.state_dir.as_deref(), &id);
        let sent = sent::SentLog::load(sent::sent_path(o.state_dir.as_deref(), &id).as_deref());
        if sent.is_unread() { (o.log)(format!("the record of sent prompts ({}) cannot be read: a message an app asks about may have run", id)); }
        let bytes_per_token = crate::usage::BytesPerToken::load(bytes_per_token_path(o.state_dir.as_deref(), &id).as_deref());
        let state_dir = o.state_dir.clone();
        let idle_close_ms = o.idle_close_ms;
        let lock_sweep_ms = o.lock_sweep_ms;
        let subagent_poll_ms = o.subagent_poll_ms;
        let core = Arc::new_cyclic(|weak: &Weak<Core>| {
            // "open elsewhere" locks: on for hubs with a helper (Claude Code) unless turned off
            let locks_fn: Option<LocksFn> = match o.locks {
                Locks::Off => None,
                Locks::With(f) => Some(f),
                Locks::Default if has_helper => {
                    let w = weak.clone();
                    Some(Arc::new(move || match w.upgrade() { Some(c) => Hub(c).run_helper(&["locks".to_string()], 10000, None, None), None => Err(RpcError::internal("hub gone")) }))
                }
                Locks::Default => None,
            };
            Core {
                id: o.id, label: o.label, home: o.home, agent_cwd: o.agent_cwd, max_events: o.max_events, session_meta: o.session_meta,
                workspace_session_meta: o.workspace_session_meta,
                workspace_peers: o.workspace_peers,
                helper: o.helper, local_helper: o.local_helper, max_listed: o.max_listed, list_per_cwd: o.list_per_cwd, idle_close_ms,
                locks_max_age_ms: o.locks_max_age_ms, lock_reuse_ms, default_mode: o.default_mode, on_orchestrator_change: o.on_orchestrator_change,
                turbo: o.turbo.unwrap_or(!has_helper), btw_opt: o.btw, cleanup_fork: o.cleanup_fork,
                remote: o.remote.unwrap_or(has_helper), container: o.container, container_seen: Mutex::new(None), prompt_via: o.prompt_via, state_dir, recheck: o.recheck, locks_fn,
                subagent_status: o.subagent_status, synth_subagent_grace_ms: o.synth_subagent_grace_ms,
                extensions: o.extensions.filter(|e| e.size() > 0), phone, usage: o.usage, cache_policy: o.prompt_cache, update_agent: o.update_agent, quota: Mutex::new(None), clients, log_fn,
                st: Mutex::new(State {
                    agent: None, agent_gen: 0, agent_state: "down", start_failed: false, agent_info: Value::Null, agent_error: None, agent_command: o.agent_command,
                    agent_args: o.agent_args, agent_env: o.agent_env, unavailable: o.unavailable, restart_delay: 1000, restart_timer: None,
                    stopping: false, steering_broken: false, native_subagents: false, stderr_tail: VecDeque::new(), sessions: OMap::default(),
                    pending: OMap::default(), next_key: 1, sent, known_cwds: OMap::default(), known_titles: OMap::default(), listed_at: OMap::default(), children: OMap::default(),
                    synth_tool_children: OMap::default(), synth_manage_tools: HashMap::new(), subagent_poll_inflight: false, mcp_calls: HashMap::new(),
                    agy_calls: Default::default(),
                    locks_cache: None, locks_inflight: None, lock_own_writes: false, locked_notified: OMap::default(), outbox: Vec::new(),
                    btw_forks: HashMap::new(), hidden_sessions, interrupted_on_restart,
                    orchestrator: o.orchestrator, project_key: String::new(), project_sessions: HashMap::new(), last_standalone_model: None, checkpoints, agent_update: None, bytes_per_token,
                }),
                listeners: Mutex::new(Vec::new()),
                timers: Mutex::new(Vec::new()),
                project_prompt: Mutex::new(None),
                project_loaded: Mutex::new(None),
                mode_turns: Mutex::new(HashMap::new()),
                boot: crate::crypto::random_hex(3),
                sent_write: Mutex::new(()),
            }
        });
        let hub = Hub(core);
        // Claude deletes its session file on a clean exit, so a desktop visit can leave no trace: watch loaded sessions.
        if hub.locks_fn.is_some() && lock_sweep_ms > 0 {
            let w = hub.weak();
            let t = rt::set_interval(lock_sweep_ms, move || { if let Some(c) = w.upgrade() { let _ = Hub(c).sweep_locks(); } });
            hub.timers.lock().unwrap().push(t);
        }
        // Reconcile synthetic agy subagents against Antigravity's status DB while any are marked running.
        if hub.subagent_status.is_some() && subagent_poll_ms > 0 {
            let w = hub.weak();
            let t = rt::set_interval(subagent_poll_ms, move || { if let Some(c) = w.upgrade() { let _ = Hub(c).poll_synthetic_subagents(); } });
            hub.timers.lock().unwrap().push(t);
        }
        // Close sessions nobody is watching (each loaded Claude session is a live `claude` process).
        if idle_close_ms > 0 {
            let w = hub.weak();
            let t = rt::set_interval(idle_close_ms.min(60000), move || { if let Some(c) = w.upgrade() { Hub(c).close_idle_sessions(rt::now_ms()); } });
            hub.timers.lock().unwrap().push(t);
        }
        hub
    }

    pub fn same(&self, o: &Hub) -> bool { Arc::ptr_eq(&self.0, &o.0) }
    pub(crate) fn weak(&self) -> Weak<Core> { Arc::downgrade(&self.0) }
    pub(crate) fn from_weak(w: &Weak<Core>) -> Option<Hub> { w.upgrade().map(Hub) }

    pub fn on(&self, l: Listener) { self.listeners.lock().unwrap().push(l); }

    pub fn attach_quota(&self, poller: Arc<dyn QuotaApi>) {
        let w = self.weak();
        let agent = self.id.clone();
        poller.set_on_update(Box::new(move |q| {
            let Some(c) = w.upgrade() else { return };
            if let Some(quota) = crate::usage::budget::live_quota(&agent, &q) {
                c.broadcast(protocol::push("quota", &QuotaPush { agent_id: agent.clone(), quota }));
            }
        }));
        *self.quota.lock().unwrap() = Some(Arc::new(AgentQuota { agent: self.id.clone(), inner: poller }));
    }

    // ------------------------------------------------------------ clients

    /// Standalone use (tests / single agent): own client registry + 'ready'. With a Router, use attach_client.
    pub fn add_client(&self, c: &ClientRef) {
        self.clients.add(c);
        c.send(ready_msg(&self.info(), self.pending_items()));
    }

    pub fn attach_client(&self, c: &ClientRef) { self.clients.add(c); }

    pub fn remove_client(&self, c: &ClientRef) {
        self.clients.remove(c);
        let subs: Vec<String> = c.subs.lock().unwrap().iter().cloned().collect();
        let mut st = self.lock();
        for sid in subs {
            if let Some(s) = st.sessions.get_mut(&sid) { s.unsubscribe(c); s.last_active = rt::now_ms(); }
        }
    }

    pub fn agent_state(&self) -> &'static str { self.lock().agent_state }
    pub fn is_unavailable(&self) -> bool { self.lock().unavailable.is_some() }

    pub fn agent_summary(&self) -> AgentSummary { let st = self.lock(); self.summary_of(&st) }

    /// What the apps know of this agent (`ready`'s agents, bridge/agents, the `agent` push).
    pub(crate) fn summary_of(&self, st: &State) -> AgentSummary {
        let info = st.agent_info.get("agentInfo");
        let name = [info.get("title"), info.get("name")].into_iter().find_map(|v| v.as_str().filter(|s| !s.is_empty()).map(String::from));
        AgentSummary {
            id: self.id.clone(), label: self.label.clone(), state: wire_state(st.agent_state), error: st.agent_error.clone(),
            name, image_input: Core::caps(st).at(&["promptCapabilities", "image"]).truthy(), home: self.home.clone(),
            steering: self.steers(st), turbo: self.turbo, btw: self.side_questions(st), phone_use: Core::phone_use(st),
            undo: Core::undo_capability(st), fork: Core::can_fork_btw(st), can_update: self.update_agent.is_some(),
            update: st.agent_update.clone(), quota: self.quota().and_then(|q| q.latest()), orchestrator: st.orchestrator,
        }
    }

    /// Where this bridge runs; a Router says what else it offers.
    pub fn bridge_host(&self) -> BridgeHost {
        BridgeHost {
            version: BRIDGE_VERSION.into(), protocol_version: BRIDGE_PROTOCOL.into(), hostname: platform::hostname(), home: self.home.clone(),
            platform: platform::Platform::node_name().into(), multi_agent: false, team: false, usage: false, boot: boot_id().into(),
        }
    }

    /// Conversations with a turn in flight, or subagents still working.
    pub fn running_ids(&self) -> Vec<String> {
        let st = self.lock();
        st.sessions.values().filter(|s| busy(&st, s)).map(|s| s.session_id.clone()).collect()
    }

    /// Standalone use (tests / one agent, no Router): just this agent, no Team.
    pub fn info(&self) -> BridgeInfo {
        let workspaces = self.workspace_peers.as_ref().map(|p| p.peers()).filter(|v| !v.is_empty());
        BridgeInfo { bridge: self.bridge_host(), agents: vec![self.agent_summary()], running: self.running_ids(), team: None, projects: None, workspaces, desk: false }
    }

    /// The apps' form of a waiting permission / elicitation request (`ready`'s and `bridge/attach`'s `pending`): a
    /// `AgentRequest` with the agent's `params` beside it.
    pub fn pending_item(&self, p: &Pending) -> Value {
        let req = AgentRequest {
            agent_id: self.id.clone(), key: p.key.clone(), method: p.method, session_id: p.session_id.clone(),
            subagent: p.subagent.clone(), created_at: p.created_at,
        };
        let mut v = protocol::to_value(&req);
        v.set("params", p.params.clone());
        v
    }

    /// The `request` push.
    pub fn pending_msg(&self, p: &Pending) -> Value {
        let mut m = obj! { "op" => "request" };
        if let Value::Object(item) = self.pending_item(p) { m.obj_mut().extend(&item); }
        m
    }

    pub fn pending_items(&self) -> Vec<Value> { let st = self.lock(); st.pending.values().map(|p| self.pending_item(p)).collect() }
    /// None: no longer waiting; Some(noticed_at)
    pub fn pending_noticed(&self, key: &str) -> Option<Option<u64>> { self.lock().pending.get(key).map(|p| p.noticed_at) }

    /// Known from its own work, its agent's list, or projects.json: after a restart a project's conversation is known only
    /// by the last until the agent has listed it, and a client's wrong guess would settle it in another hub.
    pub fn owns_session(&self, id: &str) -> bool { let st = self.lock(); st.sessions.has(id) || st.known_cwds.has(id) || st.project_sessions.contains_key(id) }
    pub fn session_view(&self, id: &str) -> Option<SessionView> { self.lock().sessions.get(id).map(Session::view) }

    /// The log after `seq`, as recorded (team.rs reads a turn's output).
    pub fn events_after(&self, id: &str, seq: u64) -> Vec<(u64, Arc<Value>)> {
        let st = self.lock();
        // seqs only go up: a turn under way is read again and again, without going over the whole log
        st.sessions.get(id).map(|s| s.events.range(s.events.partition_point(|e| e.seq <= seq)..).map(|e| (e.seq, e.update.clone())).collect()).unwrap_or_default()
    }

    // ------------------------------------------------------------ projects (projects/)

    /// The key of the wrappers the bridge writes (projectnotes.rs).
    pub fn set_project_key(&self, key: &str) { self.lock().project_key = key.to_string(); }
    /// Hook supplying machine-only notes to append to a coordinator's next prompt (called with no hub lock held).
    pub fn set_project_prompt(&self, f: ProjectPromptFn) { *self.project_prompt.lock().unwrap() = Some(f); }
    /// Hook run when a project's conversation is loaded or made by an undo, before any prompt goes to it.
    pub fn set_project_loaded(&self, f: ProjectLoadedFn) { *self.project_loaded.lock().unwrap() = Some(f); }
    pub(crate) fn take_project_prompt(&self, sid: &str) -> Option<PromptAddition> {
        let f = self.project_prompt.lock().unwrap().clone()?;
        f(sid)
    }
    /// A project's conversation: `Some(pid)` for an active project's current coordinator, `None` for a task, earlier
    /// coordinator, or archived project. Replayed prompts of the bridge's are unwrapped for all of them.
    pub fn mark_project(&self, sid: &str, coordinator_of: Option<&str>) { self.lock().project_sessions.insert(sid.to_string(), coordinator_of.unwrap_or("").to_string()); }
    /// A prompt is in flight there, or a subagent is still working.
    pub fn is_busy(&self, sid: &str) -> bool { busy_id(&self.lock(), sid) }
    /// The requests that wait on a phone in a conversation, oldest first.
    pub fn pending_of(&self, sid: &str) -> Vec<Pending> { self.lock().pending.values().filter(|p| p.session_id == sid).cloned().collect() }

    pub fn stderr_tail(&self) -> Vec<String> { self.lock().stderr_tail.iter().cloned().collect() }

    pub fn agent_error(&self) -> Option<AgentProblem> { self.lock().agent_error.clone() }
    /// A prompt is in flight in one of its conversations (the Team board's "working").
    pub fn any_running(&self) -> bool { self.lock().sessions.values().any(|s| s.running) }
    /// The client no longer keeps the conversation open (the Team's stand-in client: idle closing must close it).
    pub fn unwatch(&self, sid: &str, c: &ClientRef) {
        if let Some(s) = self.lock().sessions.get_mut(sid) { s.unsubscribe(c); }
        c.subs.lock().unwrap().remove(sid);
    }
}

/// The hub's agent state on the wire.
pub(crate) fn wire_state(s: &str) -> AgentState {
    match s { "ready" => AgentState::Ready, "starting" => AgentState::Starting, _ => AgentState::Down }
}

/// An agent problem in the bridge's own log and RPC errors (the apps word it themselves).
pub fn problem_text(p: &AgentProblem) -> String {
    let what = match p.kind {
        AgentProblemKind::NotInstalled => "not installed".to_string(),
        AgentProblemKind::StartFailed => "did not start".to_string(),
        AgentProblemKind::Exited => format!(
            "exited (code {}{})",
            p.code.map(|c| c.to_string()).unwrap_or_else(|| "null".into()),
            p.signal.as_ref().map(|s| format!(", {}", s)).unwrap_or_default()
        ),
    };
    let install = p.install.as_deref().filter(|i| !i.is_empty()).map(|i| crate::agents::install_hint(i, None));
    match p.detail.as_ref().or(install.as_ref()) { Some(d) => format!("{}: {}", what, d), None => what }
}

/// The `ready` push: the bridge's info plus the requests still waiting (`pending`: `AgentRequest`s, each with its
/// loose ACP `params`, as `Hub::pending_item` makes them).
pub fn ready_msg(info: &BridgeInfo, pending: Vec<Value>) -> Value {
    let mut m = protocol::push("ready", info);
    m.set("pending", Value::Array(pending));
    m
}

/// Subagents of `s` still working. Only ones heard live count: a load's replay can end on a stale "running".
pub(crate) fn subagents_running(st: &State, sid: &str) -> usize {
    st.children.values().filter(|c| c.root == sid && c.live && util::child_busy(&c.state)).count()
}

/// A prompt is in flight, or a subagent it started is still working (background subagents outlive the turn).
pub(crate) fn busy(st: &State, s: &Session) -> bool { s.running || subagents_running(st, &s.session_id) > 0 }
pub(crate) fn busy_id(st: &State, sid: &str) -> bool { st.sessions.get(sid).is_some_and(|s| busy(st, s)) }
#[cfg(test)]
mod tests;
#[cfg(test)]
mod transport_tests;
