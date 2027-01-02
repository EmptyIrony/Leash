//! Dynamic desktop workspace peers over the existing bridge WebSocket (mirroring Phone Use):
//!
//!   agent harness ── mcp/message (ACP) ──▶ bridge (WorkspaceExtension / LocalMcpExtension)
//!                                              │
//!                                  workspace_request / workspace_response (WebSocket)
//!                                              ▼
//!                                   Desktop Leash (Windows / macOS)
//!                                    ├── Confined project workspace (Read/Write/Edit/Glob/Grep/Bash)
//!                                    ├── Local MCP servers (stdio / HTTP)
//!                                    └── Local Skills (SKILL.md discovery & read)
//!
//! Zero extra tokens, ports, or bridge config.json edits are needed. Cloud sessions (created without `workspace`)
//! do not attach a peer binding and remain 100% unchanged.

use crate::acp::RpcError;
use crate::client::ClientRef;
use crate::ext::{AttachCtx, CallCtx, Extension, PermissionAsk, PermissionDecision};
use crate::json::{self, Value};
use crate::protocol::{
    self, CallFailure, CallProblem, SessionWorkspaceRef, WorkspaceAbility, WorkspaceAnnounceFrame, WorkspaceCancelPush,
    WorkspaceMcpServerInfo, WorkspacePeerSummary, WorkspaceRequestKind, WorkspaceRequestPush,
    WorkspaceResponseFrame, WorkspaceSameComputerArgs, WorkspaceSameComputerResult, WorkspaceSkillInfo, WorkspacesPush,
};
use crate::rt::{Cancel, Deferred};
use super::own::Word;
use std::collections::{BTreeSet, HashMap, VecDeque};
use std::sync::{Arc, Mutex, OnceLock};

pub const LOCAL_MCP_SERVER: &str = "local_mcp";
const MAX_REMEMBERED_SESSIONS: usize = 500;
const MCP_LIST_TIMEOUT_MS: u64 = 8_000;
const MCP_CALL_TIMEOUT_MS: u64 = 120_000;
const MAX_PERMISSION_STRING: usize = 2000;
const MAX_TITLE_CHARS: usize = 120;
const PROOF_TIMEOUT_MS: u64 = 5_000;
const LOOK_TIMEOUT_MS: u64 = 10_000;

/// Structured failure from calling a desktop workspace peer, so RPC endpoints return protocol `CallFailure` kinds
/// (`WorkspaceOffline` / `TimedOut`) instead of raw English sentences.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum PeerCallError {
    Offline { peer_id: String, detail: String },
    TimedOut { peer_id: String, timeout_secs: u64 },
    Cancelled,
    Other(String),
}

impl std::fmt::Display for PeerCallError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            PeerCallError::Offline { detail, .. } => f.write_str(detail),
            PeerCallError::TimedOut { peer_id, timeout_secs } => {
                write!(f, "workspace peer '{}' timed out after {}s", peer_id, timeout_secs)
            }
            PeerCallError::Cancelled => f.write_str("cancelled"),
            PeerCallError::Other(msg) => f.write_str(msg),
        }
    }
}

impl PeerCallError {
    pub fn into_rpc_error(self) -> RpcError {
        let msg = self.to_string();
        match self {
            PeerCallError::Offline { peer_id, .. } => {
                RpcError::of(-32060, CallProblem { path: Some(peer_id), ..CallFailure::WorkspaceOffline.into() }, msg)
            }
            PeerCallError::TimedOut { .. } => RpcError::of(-32098, CallFailure::TimedOut, msg),
            PeerCallError::Cancelled | PeerCallError::Other(_) => RpcError::internal(msg),
        }
    }
}

struct PeerConn {
    client: ClientRef,
    info: WorkspacePeerSummary,
    /// this connection has shown that the app is on the bridge's own computer (own.rs)
    own: bool,
}

/// The app on this computer as it was when it was last connected.
struct Left { name: String, switched_off: bool }

/// Why the app on this computer cannot open a folder for an agent, as far as the bridge knows.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum NotHere {
    /// No connected app has shown to be on this computer since the bridge started. Whether Leash is closed here or its
    /// local workspace is off cannot be told: an app with it off says nothing of itself.
    Unseen,
    /// It was connected and is not any more.
    Left { name: String },
    /// The user switched its local workspace off while it was connected.
    SwitchedOff { name: String },
    /// It is connected and did not answer in time.
    Silent { name: String },
    /// It does not open this folder (`why`: its own words).
    Refused { name: String, why: String },
}

struct PendingCall {
    client_id: u64,
    peer_id: String,
    tx: Deferred<Result<Value, PeerCallError>>,
}

#[derive(Default)]
struct State {
    peers: HashMap<String, PeerConn>,
    /// Last announced summary per peer id (retained across temporary disconnects so reloads keep tool schemas).
    known_peers: HashMap<String, WorkspacePeerSummary>,
    /// What each peer announced it can do; kept with `known_peers`, so an offline computer is not mistaken for an old one.
    abilities: HashMap<String, Vec<WorkspaceAbility>>,
    /// Latest known `readOnlyHint` per `(peer_id, prefixed_tool_name)` from peer announces and live `tools/list`.
    local_mcp_read_only: HashMap<(String, String), bool>,
    waits: HashMap<String, PendingCall>,
    /// Persisted sessionId -> desktop workspace binding (oldest first, capped at MAX_REMEMBERED_SESSIONS).
    sessions: VecDeque<(String, SessionWorkspaceRef)>,
    /// Peers that conversations were bound to because they were on this computer, kept with `sessions`. Another computer
    /// can come under the same id (a copied home folder): nothing is asked of a connection that has not shown it is here.
    own_only: BTreeSet<String>,
    left: Option<Left>,
}

pub(crate) fn sanitize_mcp_segment(s: &str) -> String {
    let out: String = s.chars().map(|c| if c.is_ascii_alphanumeric() || c == '_' || c == '-' { c } else { '_' }).collect();
    if out.is_empty() { "server".into() } else { out }
}

fn drain_client_waits(st: &mut State, client_id: u64) -> Vec<(String, Deferred<Result<Value, PeerCallError>>)> {
    let mut dropped = Vec::new();
    let keys: Vec<String> = st.waits.iter().filter(|(_, w)| w.client_id == client_id).map(|(k, _)| k.clone()).collect();
    for k in keys {
        if let Some(w) = st.waits.remove(&k) {
            dropped.push((w.peer_id, w.tx));
        }
    }
    dropped
}

/// Shared registry of online desktop workspace peers and persisted per-session bindings.
pub struct WorkspacePeers {
    state_file: Option<String>,
    st: Mutex<State>,
    /// Serializes atomic disk writes of `workspace-sessions.json` outside `st`.
    saving: Mutex<()>,
    /// Where own.rs writes its words; unset: no app can show that it is on this computer.
    private: OnceLock<String>,
}

impl WorkspacePeers {
    pub fn new(state_dir: Option<&str>) -> Arc<Self> {
        let state_file = state_dir.map(|d| format!("{}/workspace-sessions.json", d));
        let mut st = State::default();
        if let Some(ref f) = state_file {
            if let Ok(raw) = std::fs::read_to_string(f) {
                let read = json::parse(&raw).unwrap_or_default();
                st.own_only = read.get("ownOnly").items().iter().filter_map(|x| x.as_str().map(String::from)).collect();
                match read.get("sessions").as_object().cloned() {
                    Some(map) => {
                        for (sid, val) in map.iter() {
                            if let Ok(binding) = protocol::from_value::<SessionWorkspaceRef>(val) {
                                st.sessions.push_back((sid.clone(), binding));
                            }
                        }
                    }
                    None => {
                        // Keep an unreadable/corrupt file aside instead of silently overwriting it on the next bind.
                        let aside = format!("{}.unreadable-{}", f, crate::rt::now_ms());
                        let _ = std::fs::rename(f, aside);
                    }
                }
            }
        }
        Arc::new(WorkspacePeers { state_file, st: Mutex::new(st), saving: Mutex::new(()), private: OnceLock::new() })
    }

    /// Apps can show from here on that they are on this computer, with words in `folder` (own::private_folder).
    pub fn keep_words_in(&self, folder: String) { let _ = self.private.set(folder); }

    /// Whether an app can show at all that it is on this computer.
    pub fn can_prove(&self) -> bool { self.private.get().is_some() }

    /// This connection of the peer's has shown that it is on the bridge's own computer.
    pub fn is_own(&self, peer_id: &str) -> bool {
        self.st.lock().unwrap_or_else(|p| p.into_inner()).peers.get(peer_id).is_some_and(|p| p.own)
    }

    /// Has the peer show that it is on the bridge's own computer, unless its connection did before. Anything but the right
    /// answer, in time, on the same connection is a no. Blocks.
    pub fn prove(self: &Arc<Self>, peer_id: &str) -> bool {
        let Some(base) = self.private.get() else { return false };
        let asked = {
            let st = self.st.lock().unwrap_or_else(|p| p.into_inner());
            let Some(p) = st.peers.get(peer_id) else { return false };
            if p.own { return true; }
            if !st.abilities.get(peer_id).is_some_and(|a| a.contains(&WorkspaceAbility::SameComputer)) { return false; }
            p.client.id
        };
        let Ok(word) = Word::write(base) else { return false };
        let args = protocol::to_value(&WorkspaceSameComputerArgs { id: word.id.clone() });
        let said = self.call_peer_typed(peer_id, WorkspaceRequestKind::SameComputer, None, args, PROOF_TIMEOUT_MS, None);
        let right = said.ok().and_then(|v| protocol::from_value::<WorkspaceSameComputerResult>(&v).ok()).is_some_and(|r| r.word == word.word);
        if !right { return false; }
        let mut st = self.st.lock().unwrap_or_else(|p| p.into_inner());
        let Some(p) = st.peers.get_mut(peer_id).filter(|p| p.client.id == asked) else { return false };
        p.own = true;
        st.left = None;
        true
    }

    /// The app on the bridge's own computer that opens `folder` to agents. The app itself looks at the folder, as it does
    /// for every request. From here on its id stands for this computer (see `own_only`). Blocks.
    pub fn on_this_computer(self: &Arc<Self>, folder: &str) -> Result<WorkspacePeerSummary, NotHere> {
        let mut why = None;
        for p in self.peers() {
            if !self.prove(&p.peer_id) { continue; }
            match self.call_peer_typed(&p.peer_id, WorkspaceRequestKind::Browse, Some(folder), Value::object(), LOOK_TIMEOUT_MS, None) {
                Ok(_) => {
                    self.st.lock().unwrap_or_else(|e| e.into_inner()).own_only.insert(p.peer_id.clone());
                    return Ok(p);
                }
                Err(PeerCallError::Other(e)) => why = Some(NotHere::Refused { name: p.name, why: e }),
                Err(PeerCallError::TimedOut { .. } | PeerCallError::Cancelled) => why = why.or(Some(NotHere::Silent { name: p.name })),
                // it went this moment: `left` has it
                Err(PeerCallError::Offline { .. }) => {}
            }
        }
        Err(why.unwrap_or_else(|| match &self.st.lock().unwrap_or_else(|p| p.into_inner()).left {
            Some(l) if l.switched_off => NotHere::SwitchedOff { name: l.name.clone() },
            Some(l) => NotHere::Left { name: l.name.clone() },
            None => NotHere::Unseen,
        }))
    }

    /// Process a `workspace_announce` frame from a desktop client. Returns `true` if the online peer snapshot changed.
    pub fn announce(&self, client: &ClientRef, frame: WorkspaceAnnounceFrame) -> bool {
        let peer_id = frame.peer_id.trim().to_string();
        if peer_id.is_empty() || peer_id.len() > 64 {
            return false;
        }
        let (changed, dropped, reason) = {
            let mut st = self.st.lock().unwrap_or_else(|p| p.into_inner());
            let own = st.peers.values().find(|p| p.client.id == client.id && p.own).map(|p| p.info.name.clone());
            if !frame.enabled {
                if let Some(name) = own { st.left = Some(Left { name, switched_off: true }); }
                let before = st.peers.len();
                let removed_ids: Vec<String> = st.peers.iter().filter(|(_, p)| p.client.id == client.id).map(|(id, _)| id.clone()).collect();
                st.peers.retain(|_, p| p.client.id != client.id);
                for id in removed_ids {
                    st.known_peers.remove(&id);
                    st.local_mcp_read_only.retain(|(pid, _), _| pid != &id);
                }
                st.known_peers.remove(&peer_id);
                st.local_mcp_read_only.retain(|(pid, _), _| pid != &peer_id);
                let dropped = drain_client_waits(&mut st, client.id);
                (st.peers.len() != before, dropped, "the desktop workspace peer disabled local workspace hosting")
            } else {
                // If this socket previously announced under a different peer_id, drop the stale entry.
                st.peers.retain(|id, p| p.client.id != client.id || id == &peer_id);
                let name = {
                    let trimmed = frame.name.trim();
                    if trimmed.is_empty() { peer_id.clone() } else { trimmed.to_string() }
                };
                let next = WorkspacePeerSummary {
                    peer_id: peer_id.clone(),
                    name,
                    platform: frame.platform,
                    home: frame.home,
                    roots: frame.roots,
                    mcp_servers: frame.mcp_servers,
                    skills: frame.skills,
                    online: true,
                };
                let displaced_client = st.peers.get(&peer_id).and_then(|old| {
                    if old.client.id != client.id { Some(old.client.id) } else { None }
                });
                let changed = st.peers.get(&peer_id).map(|p| p.info != next || p.client.id != client.id).unwrap_or(true);
                st.local_mcp_read_only.retain(|(pid, _), _| pid != &peer_id);
                for srv in &next.mcp_servers {
                    let sid = sanitize_mcp_segment(&srv.id);
                    for t in srv.tools.as_deref().unwrap_or(&[]) {
                        if !t.name.is_empty() {
                            st.local_mcp_read_only.insert((peer_id.clone(), format!("{}__{}", sid, t.name)), t.read_only.unwrap_or(false));
                        }
                    }
                }
                st.abilities.insert(peer_id.clone(), frame.abilities.unwrap_or_default());
                st.known_peers.insert(peer_id.clone(), next.clone());
                st.peers.insert(peer_id, PeerConn { client: client.clone(), info: next, own: own.is_some() });
                let dropped = displaced_client.map(|old_id| drain_client_waits(&mut st, old_id)).unwrap_or_default();
                (changed, dropped, "the desktop workspace peer reconnected")
            }
        };
        for (pid, tx) in dropped {
            tx.resolve(Err(PeerCallError::Offline { peer_id: pid, detail: reason.into() }));
        }
        changed
    }

    /// Clean up peer registration and fail any in-flight requests owned by a disconnected socket.
    /// Returns `true` if the online peer snapshot changed.
    pub fn on_disconnect(&self, client_id: u64) -> bool {
        let (changed, dropped) = {
            let mut st = self.st.lock().unwrap_or_else(|p| p.into_inner());
            let own = st.peers.values().find(|p| p.client.id == client_id && p.own).map(|p| p.info.name.clone());
            if let Some(name) = own { st.left = Some(Left { name, switched_off: false }); }
            let before = st.peers.len();
            let gone: Vec<String> = st.peers.iter().filter(|(_, p)| p.client.id == client_id).map(|(id, _)| id.clone()).collect();
            for id in &gone {
                if let Some(cached) = st.known_peers.get_mut(id) {
                    cached.online = false;
                }
            }
            st.peers.retain(|_, p| p.client.id != client_id);
            let dropped = drain_client_waits(&mut st, client_id);
            (st.peers.len() != before, dropped)
        };
        for (pid, tx) in dropped {
            tx.resolve(Err(PeerCallError::Offline { peer_id: pid, detail: "the desktop workspace peer disconnected".into() }));
        }
        changed
    }

    /// Resolve a pending request from a `workspace_response` frame sent by `client_id`.
    pub fn on_response(&self, client_id: u64, frame: WorkspaceResponseFrame) {
        let wait = {
            let mut st = self.st.lock().unwrap_or_else(|p| p.into_inner());
            if st.waits.get(&frame.id).is_some_and(|w| w.client_id == client_id) {
                st.waits.remove(&frame.id)
            } else {
                None
            }
        };
        let Some(wait) = wait else { return };
        if frame.ok {
            let val = match frame.payload {
                Some(ref raw) if !raw.is_empty() => match json::parse(raw) {
                    Ok(v) => v,
                    Err(e) => {
                        wait.tx.resolve(Err(PeerCallError::Other(format!("workspace peer returned invalid JSON: {}", e))));
                        return;
                    }
                },
                _ => Value::object(),
            };
            wait.tx.resolve(Ok(val));
        } else {
            let msg = frame.error.filter(|e| !e.trim().is_empty()).unwrap_or_else(|| "workspace peer returned an error".into());
            wait.tx.resolve(Err(PeerCallError::Other(msg)));
        }
    }

    /// Snapshot of currently online desktop peers, sorted deterministically.
    pub fn peers(&self) -> Vec<WorkspacePeerSummary> {
        let st = self.st.lock().unwrap_or_else(|p| p.into_inner());
        let mut out: Vec<WorkspacePeerSummary> = st.peers.values().map(|p| p.info.clone()).collect();
        out.sort_by(|a, b| a.name.to_lowercase().cmp(&b.name.to_lowercase()).then_with(|| a.peer_id.cmp(&b.peer_id)));
        out
    }

    pub fn peer(&self, peer_id: &str) -> Option<WorkspacePeerSummary> {
        self.st.lock().unwrap_or_else(|p| p.into_inner()).peers.get(peer_id).map(|p| p.info.clone())
    }

    /// Online peer summary, falling back to the last known summary if the peer temporarily disconnected.
    pub fn peer_or_cached(&self, peer_id: &str) -> Option<WorkspacePeerSummary> {
        let st = self.st.lock().unwrap_or_else(|p| p.into_inner());
        st.peers.get(peer_id).map(|p| p.info.clone())
            .or_else(|| st.known_peers.get(peer_id).cloned())
    }

    /// True when this computer has announced itself without `ability`. An unknown (offline) computer lacks nothing: asking
    /// it says that it is offline.
    pub fn lacks(&self, peer_id: &str, ability: WorkspaceAbility) -> bool {
        self.st.lock().unwrap_or_else(|p| p.into_inner()).abilities.get(peer_id).is_some_and(|a| !a.contains(&ability))
    }

    pub fn set_local_mcp_read_only(&self, peer_id: &str, prefixed_tool: &str, read_only: bool) {
        self.st.lock().unwrap_or_else(|p| p.into_inner())
            .local_mcp_read_only.insert((peer_id.to_string(), prefixed_tool.to_string()), read_only);
    }

    pub fn is_local_mcp_read_only(&self, peer_id: &str, prefixed_tool: &str) -> bool {
        self.st.lock().unwrap_or_else(|p| p.into_inner())
            .local_mcp_read_only.get(&(peer_id.to_string(), prefixed_tool.to_string())).copied().unwrap_or(false)
    }

    pub fn is_known_local_mcp_tool(&self, peer_id: &str, prefixed_tool: &str) -> bool {
        self.st.lock().unwrap_or_else(|p| p.into_inner())
            .local_mcp_read_only.contains_key(&(peer_id.to_string(), prefixed_tool.to_string()))
    }

    /// Exact Claude `permissions.allow` rules for `local_mcp` tools marked `readOnlyHint: true` on `ws`'s peer.
    /// Never emits a wildcard (and skips any tool name containing `*` or `?`), so mutating local MCP tools always go
    /// through Claude's Auto mode classifier and the bridge gate.
    pub fn read_only_local_mcp_allow_rules(&self, ws: &SessionWorkspaceRef) -> Vec<String> {
        let Some(peer) = self.peer_or_cached(&ws.peer_id) else { return vec![] };
        let servers = filter_mcp_servers(&peer.mcp_servers, ws.mcp_servers.as_deref());
        let mut rules = Vec::new();
        for srv in servers {
            let sid = sanitize_mcp_segment(&srv.id);
            for t in srv.tools.unwrap_or_default() {
                if t.read_only == Some(true) && !t.name.is_empty() && !t.name.contains('*') && !t.name.contains('?') {
                    rules.push(format!("mcp__{}__{}__{}", LOCAL_MCP_SERVER, sid, t.name));
                }
            }
        }
        rules.sort();
        rules.dedup();
        rules
    }

    /// Wire push frame for broadcasting peer changes.
    pub fn push_frame(&self) -> Value {
        protocol::push("workspaces", &WorkspacesPush { peers: self.peers() })
    }

    /// Persist a conversation's desktop workspace binding atomically.
    /// Acquires `saving` BEFORE snapshotting `st` (BR R2) so two concurrent bindings can never write an older
    /// snapshot over a newer one, while still dropping `st` before any disk I/O.
    pub fn bind_session(&self, session_id: &str, binding: SessionWorkspaceRef) {
        if session_id.is_empty() { return; }
        let _one = self.saving.lock().unwrap_or_else(|p| p.into_inner());
        let snapshot = {
            let mut st = self.st.lock().unwrap_or_else(|p| p.into_inner());
            st.sessions.retain(|(sid, _)| sid != session_id);
            st.sessions.push_back((session_id.to_string(), binding));
            while st.sessions.len() > MAX_REMEMBERED_SESSIONS {
                st.sessions.pop_front();
            }
            self.state_file.as_ref().map(|_| {
                let mut sessions = Value::object();
                for (sid, b) in &st.sessions {
                    sessions.set(sid.clone(), protocol::to_value(b));
                }
                let mut all = obj! { "sessions" => sessions };
                if !st.own_only.is_empty() { all.set("ownOnly", st.own_only.iter().map(|x| Value::from(x.as_str())).collect::<Vec<_>>()); }
                all.to_json_pretty() + "\n"
            })
        };
        if let Some(text) = snapshot {
            self.write_snapshot_locked(&text);
        }
    }

    pub fn session_workspace(&self, session_id: &str) -> Option<SessionWorkspaceRef> {
        let st = self.st.lock().unwrap_or_else(|p| p.into_inner());
        st.sessions.iter().rev().find(|(sid, _)| sid == session_id).map(|(_, b)| b.clone())
    }

    /// Stamp `_leash.workspace` on every listed session that belongs to a desktop workspace peer.
    pub fn mark_sessions(&self, list: &mut Value) {
        let st = self.st.lock().unwrap_or_else(|p| p.into_inner());
        if st.sessions.is_empty() { return; }
        let by_sid: HashMap<&str, &SessionWorkspaceRef> = st.sessions.iter().map(|(s, b)| (s.as_str(), b)).collect();
        let Some(items) = list.as_array_mut() else { return };
        for item in items.iter_mut() {
            let sid = item.get("sessionId").str_or_empty();
            if let Some(binding) = by_sid.get(sid) {
                let mut enriched = (*binding).clone();
                if let Some(online) = st.peers.get(&enriched.peer_id) {
                    enriched.peer_name = Some(online.info.name.clone());
                }
                if !item.get("_leash").is_object() {
                    item.set("_leash", Value::object());
                }
                if let Some(l) = item.get_mut("_leash") {
                    l.set("workspace", protocol::to_value(&enriched));
                }
            }
        }
    }

    fn write_snapshot_locked(&self, text: &str) {
        let Some(ref file) = self.state_file else { return };
        if let Some(dir) = std::path::Path::new(file).parent() {
            let _ = std::fs::create_dir_all(dir);
        }
        let tmp = format!("{}.{}.tmp", file, crate::crypto::random_hex(4));
        if crate::config::write_private(&tmp, text).is_ok() {
            if std::fs::rename(&tmp, file).is_err() {
                let _ = std::fs::remove_file(&tmp);
            }
        }
    }

    /// Send a request over WebSocket to a connected desktop peer and await its response (with cancellation support).
    pub fn call_peer_typed(
        self: &Arc<Self>,
        peer_id: &str,
        kind: WorkspaceRequestKind,
        root: Option<&str>,
        payload: Value,
        timeout_ms: u64,
        cancel: Option<&Cancel>,
    ) -> Result<Value, PeerCallError> {
        if cancel.is_some_and(Cancel::is_cancelled) {
            return Err(PeerCallError::Cancelled);
        }
        // a new connection of an app that stands for this computer shows that first
        let proving = kind == WorkspaceRequestKind::SameComputer;
        if !proving && self.unproven(peer_id) { self.prove(peer_id); }
        let req_id = format!("ws-{}", crate::crypto::uuid());
        let tx: Deferred<Result<Value, PeerCallError>> = Deferred::new();
        // Look up peer and register the waiter under ONE lock so a disconnect cannot slip in between (BR S6).
        let client = {
            let mut st = self.st.lock().unwrap_or_else(|p| p.into_inner());
            let Some(peer) = st.peers.get(peer_id) else {
                return Err(PeerCallError::Offline {
                    peer_id: peer_id.to_string(),
                    detail: format!(
                        "workspace peer '{}' is offline — open Leash on that computer with Local Workspace enabled",
                        peer_id
                    ),
                });
            };
            if !proving && !peer.own && st.own_only.contains(peer_id) {
                return Err(PeerCallError::Offline {
                    peer_id: peer_id.to_string(),
                    detail: format!("the app connected as workspace peer '{}' has not shown that it is on the bridge's computer, where this work belongs — open Leash there with Local Workspace enabled", peer_id),
                });
            }
            let client = peer.client.clone();
            st.waits.insert(req_id.clone(), PendingCall { client_id: client.id, peer_id: peer_id.to_string(), tx: tx.clone() });
            client
        };
        if cancel.is_some_and(Cancel::is_cancelled) {
            self.st.lock().unwrap_or_else(|p| p.into_inner()).waits.remove(&req_id);
            return Err(PeerCallError::Cancelled);
        }
        // Send workspace_request BEFORE registering cancel handler so workspace_cancel can never overtake it (BR S6).
        client.send(protocol::push(
            "workspace_request",
            &WorkspaceRequestPush {
                id: req_id.clone(),
                kind,
                root: root.map(String::from),
                payload: payload.to_json(),
                timeout_ms,
            },
        ));
        if let Some(c) = cancel {
            let peers_weak = Arc::downgrade(self);
            let req_id_c = req_id.clone();
            let client_c = client.clone();
            let tx_c = tx.clone();
            c.on_cancel(move || {
                let removed = peers_weak.upgrade()
                    .and_then(|p| p.st.lock().unwrap_or_else(|e| e.into_inner()).waits.remove(&req_id_c))
                    .is_some();
                if removed {
                    client_c.send(protocol::push("workspace_cancel", &WorkspaceCancelPush { id: req_id_c }));
                }
                tx_c.resolve(Err(PeerCallError::Cancelled));
            });
        }
        match tx.wait_timeout(timeout_ms) {
            Some(r) => r,
            None => {
                self.st.lock().unwrap_or_else(|p| p.into_inner()).waits.remove(&req_id);
                client.send(protocol::push("workspace_cancel", &WorkspaceCancelPush { id: req_id }));
                Err(PeerCallError::TimedOut { peer_id: peer_id.to_string(), timeout_secs: (timeout_ms / 1000).max(1) })
            }
        }
    }

    /// Stands for this computer and is connected, but this connection has not shown it.
    fn unproven(&self, peer_id: &str) -> bool {
        let st = self.st.lock().unwrap_or_else(|p| p.into_inner());
        st.own_only.contains(peer_id) && st.peers.get(peer_id).is_some_and(|p| !p.own)
    }

    pub fn call_peer(
        self: &Arc<Self>,
        peer_id: &str,
        kind: WorkspaceRequestKind,
        root: Option<&str>,
        payload: Value,
        timeout_ms: u64,
        cancel: Option<&Cancel>,
    ) -> Result<Value, String> {
        self.call_peer_typed(peer_id, kind, root, payload, timeout_ms, cancel).map_err(|e| e.to_string())
    }
}

/// Filter a peer's advertised skills by an optional session allowlist.
pub fn filter_skills(skills: &[WorkspaceSkillInfo], allow: Option<&[String]>) -> Vec<WorkspaceSkillInfo> {
    match allow {
        None => skills.to_vec(),
        Some(list) => skills.iter().filter(|s| list.iter().any(|n| n == &s.name)).cloned().collect(),
    }
}

/// Filter a peer's advertised MCP servers by an optional session allowlist (ignoring servers with errors or 0 tools unless still listed).
pub fn filter_mcp_servers(servers: &[WorkspaceMcpServerInfo], allow: Option<&[String]>) -> Vec<WorkspaceMcpServerInfo> {
    match allow {
        None => servers.to_vec(),
        Some(list) => servers.iter().filter(|s| list.iter().any(|id| id == &s.id)).cloned().collect(),
    }
}

/// Build the `ReadSkill` tool schema exposed on peer-bound workspace sessions that have local Skills enabled.
pub fn read_skill_tool_schema() -> Value {
    obj! {
        "name" => "ReadSkill",
        "description" => "Read the full SKILL.md instructions (or a referenced file inside that skill's folder) for an enabled local Skill on the user's desktop computer.",
        "inputSchema" => obj! {
            "type" => "object",
            "properties" => obj! {
                "name" => obj! { "type" => "string", "description" => "Exact name of the local Skill to read." },
                "file" => obj! { "type" => "string", "description" => "Optional relative path inside the skill folder (defaults to SKILL.md)." }
            },
            "required" => arr!["name"],
            "additionalProperties" => false
        },
        "annotations" => obj! { "readOnlyHint" => true },
        // Claude Code hides MCP tools behind a search otherwise
        "_meta" => obj! { "anthropic/alwaysLoad" => true }
    }
}

/// Build the system-prompt instructions for a conversation attached to a desktop peer workspace.
pub fn peer_workspace_instructions(
    peer_name: &str,
    platform: &str,
    root: &str,
    skills: &[WorkspaceSkillInfo],
) -> String {
    let mut s = format!(
        "This conversation is attached to the user's local desktop workspace on \"{}\" ({}) at root directory `{}`.\n\
         All project files, git repositories, builds, and tests live on that computer — NOT on the bridge/container host.\n\
         Your file and shell tools (`Read`, `Write`, `Edit`, `Glob`, `Grep`, `Bash`) are served by the `{}` MCP server and act on that computer: use them for every file and command. \
         Paths are relative to `{}` or absolute within it; every command starts there. Another folder or system you are told about as your working directory belongs to the bridge's computer, not to this project.",
        peer_name, platform, root, super::WORKSPACE_SERVER, root
    );
    if !skills.is_empty() {
        s.push_str("\n\nAvailable local Skills on this desktop (call `ReadSkill` with the skill `name` to load full instructions when relevant):");
        for sk in skills {
            s.push_str(&format!("\n- **{}**: {}", sk.name, sk.description));
        }
    }
    s
}

/// Extension `"local_mcp"` exposing MCP servers running locally on the conversation's bound desktop peer.
pub struct LocalMcpExtension {
    peers: Arc<WorkspacePeers>,
}

impl LocalMcpExtension {
    pub fn new(peers: Arc<WorkspacePeers>) -> Self {
        LocalMcpExtension { peers }
    }

    fn allowed_servers(binding: &Value) -> Option<Vec<String>> {
        let arr = binding.get("servers").as_array()?;
        Some(arr.iter().filter_map(|v| v.as_str().map(String::from)).collect())
    }

    fn sanitize_segment(s: &str) -> String { sanitize_mcp_segment(s) }

    fn fallback_tools(&self, peer_id: &str, allow: Option<&[String]>) -> Vec<Value> {
        let Some(peer) = self.peers.peer_or_cached(peer_id) else { return vec![] };
        let servers = filter_mcp_servers(&peer.mcp_servers, allow);
        let mut out = Vec::new();
        for srv in servers {
            let sid = Self::sanitize_segment(&srv.id);
            for t in srv.tools.unwrap_or_default() {
                let prefixed = format!("{}__{}", sid, t.name);
                let ro = t.read_only.unwrap_or(false);
                self.peers.set_local_mcp_read_only(peer_id, &prefixed, ro);
                let desc = match t.description {
                    Some(d) if !d.is_empty() => format!("[Local MCP: {}] {}", srv.name, d),
                    _ => format!("[Local MCP: {}]", srv.name),
                };
                let mut tool = obj! {
                    "name" => prefixed,
                    "description" => desc,
                    "inputSchema" => obj! { "type" => "object", "properties" => Value::object() }
                };
                if ro {
                    tool.set("annotations", obj! { "readOnlyHint" => true });
                }
                out.push(tool);
            }
        }
        out
    }

    fn clip(s: &str, max: usize) -> String {
        if s.chars().count() <= max { return s.to_string(); }
        let mut out: String = s.chars().take(max).collect();
        out.push('…');
        out
    }

    fn cap_value(v: &Value) -> Value {
        match v {
            Value::String(s) => {
                let total = s.chars().count();
                if total > MAX_PERMISSION_STRING {
                    let mut kept: String = s.chars().take(MAX_PERMISSION_STRING).collect();
                    kept.push_str(&format!("\n… [truncated; {} characters total]", total));
                    Value::from(kept)
                } else {
                    Value::from(s.clone())
                }
            }
            Value::Array(items) => Value::Array(items.iter().map(Self::cap_value).collect()),
            Value::Object(map) => {
                let mut out = crate::json::Map::new();
                for (k, x) in map.iter() { out.insert(k.clone(), Self::cap_value(x)); }
                Value::Object(out)
            }
            other => other.clone(),
        }
    }
}

impl Extension for LocalMcpExtension {
    fn name(&self) -> &str { LOCAL_MCP_SERVER }
    fn title(&self) -> &str { "Local MCP" }

    fn attach(&self, cx: &AttachCtx) -> Result<Value, String> {
        let Some(ws) = cx.workspace else { return Ok(Value::Null) };
        if let Some(ref allow) = ws.mcp_servers && allow.is_empty() {
            return Ok(Value::Null);
        }
        // Attach whenever a workspace is bound (even if the desktop peer is temporarily offline at creation time)
        // so local_mcp is not permanently missing from the conversation once the desktop reconnects (BR S9).
        let mut b = obj! {
            "peerId" => ws.peer_id.as_str(),
            "root" => ws.root.as_str(),
        };
        if let Some(ref servers) = ws.mcp_servers {
            b.set("servers", Value::Array(servers.iter().map(|s| Value::from(s.as_str())).collect()));
        }
        Ok(b)
    }

    fn instructions(&self, binding: &Value) -> Result<Option<String>, String> {
        let peer_id = binding.get("peerId").str_or_empty();
        if peer_id.is_empty() { return Ok(None); }
        let allow = Self::allowed_servers(binding);
        let Some(peer) = self.peers.peer_or_cached(peer_id) else { return Ok(None) };
        let servers = filter_mcp_servers(&peer.mcp_servers, allow.as_deref());
        if servers.is_empty() { return Ok(None); }
        let names: Vec<String> = servers.iter().map(|s| format!("{} (`{}__*`)", s.name, Self::sanitize_segment(&s.id))).collect();
        Ok(Some(format!(
            "Local MCP servers from \"{}\" are attached via `local_mcp`: {}.",
            peer.name,
            names.join(", ")
        )))
    }

    fn tools(&self, binding: &Value) -> Result<Vec<Value>, String> {
        let peer_id = binding.get("peerId").str_or_empty();
        if peer_id.is_empty() { return Ok(vec![]); }
        let root = binding.get("root").as_str();
        let allow = Self::allowed_servers(binding);
        let payload = match &allow {
            Some(list) => obj! { "servers" => Value::Array(list.iter().map(|s| Value::from(s.as_str())).collect()) },
            None => Value::object(),
        };
        let live = self.peers.call_peer(peer_id, WorkspaceRequestKind::McpListTools, root, payload, MCP_LIST_TIMEOUT_MS, None);
        let Ok(resp) = live else {
            return Ok(self.fallback_tools(peer_id, allow.as_deref()));
        };
        let mut out = Vec::new();
        for entry in resp.get("tools").items() {
            let server_id = entry.get("serverId").str_or_empty();
            let server_name = entry.get("serverName").as_str().unwrap_or(server_id);
            let tool = entry.get("tool");
            let Some(raw_name) = tool.get("name").as_str().filter(|s| !s.is_empty()) else { continue };
            let prefixed = if server_id.is_empty() {
                raw_name.to_string()
            } else {
                format!("{}__{}", Self::sanitize_segment(server_id), raw_name)
            };
            let ro = tool.get("annotations").get("readOnlyHint").as_bool().unwrap_or(false);
            self.peers.set_local_mcp_read_only(peer_id, &prefixed, ro);
            let mut t = tool.clone();
            t.set("name", prefixed);
            let desc = tool.get("description").as_str().unwrap_or("");
            let full_desc = if server_name.is_empty() {
                desc.to_string()
            } else if desc.is_empty() {
                format!("[Local MCP: {}]", server_name)
            } else {
                format!("[Local MCP: {}] {}", server_name, desc)
            };
            t.set("description", full_desc);
            if !t.get("inputSchema").is_object() {
                t.set("inputSchema", obj! { "type" => "object", "properties" => Value::object() });
            }
            out.push(t);
        }
        if out.is_empty() {
            return Ok(self.fallback_tools(peer_id, allow.as_deref()));
        }
        Ok(out)
    }

    fn call(&self, tool: &str, args: &Value, cx: &CallCtx, cancel: &Cancel) -> Result<Value, String> {
        let peer_id = cx.binding.get("peerId").str_or_empty();
        if peer_id.is_empty() {
            return Err("local_mcp binding is missing peerId".into());
        }
        let root = cx.binding.get("root").as_str();
        let Some((server_id, tool_name)) = tool.split_once("__") else {
            return Err(format!("invalid local MCP tool name: {}", tool));
        };
        let is_read_only = self.peers.is_local_mcp_read_only(peer_id, tool);
        if !is_read_only {
            let Some(permission) = cx.permission.clone() else {
                return Err(format!("{} was not run: no approval gate wired for this conversation", tool));
            };
            if cancel.is_cancelled() {
                return Err(format!("{} was not run: cancelled before approval", tool));
            }
            let tc = obj! {
                "toolCallId" => format!("local-mcp-{}", crate::crypto::uuid()),
                "name" => tool,
                "title" => Self::clip(&format!("MCP {} · {}", server_id, tool_name), MAX_TITLE_CHARS),
                "kind" => "execute",
                "status" => "pending",
                "rawInput" => Self::cap_value(args),
            };
            let ask = PermissionAsk {
                hub_id: cx.hub_id.to_string(),
                agent_id: cx.agent_id.to_string(),
                session_id: cx.session_id.map(String::from),
                tool_key: format!("{}:{}", LOCAL_MCP_SERVER, tool),
                tool_call: tc,
                call: None,
                reads: false,
                cancel: cancel.clone(),
            };
            match permission(ask) {
                Ok(PermissionDecision::Allow | PermissionDecision::AllowAlways) => {}
                Ok(PermissionDecision::Deny(why)) => {
                    return Err(if why.trim().is_empty() { format!("{} was denied by the user", tool) } else { format!("{} was denied: {}", tool, why) });
                }
                Err(why) => return Err(format!("{} was not approved: {}", tool, why)),
            }
        }
        let payload = obj! {
            "serverId" => server_id,
            "tool" => tool_name,
            "arguments" => args.clone(),
        };
        let res = self.peers.call_peer(peer_id, WorkspaceRequestKind::McpCallTool, root, payload, MCP_CALL_TIMEOUT_MS, Some(cancel))?;
        Ok(res)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::client::Client;
    use crate::ext::InstructionsCtx;
    use crate::json::Map;
    use crate::protocol::{WorkspaceMcpToolSummary, WorkspacePeerPlatform};
    use crate::workspace::WorkspaceExtension;

    fn fake_client(id: u64, inbox: Arc<Mutex<Vec<Value>>>) -> ClientRef {
        Client::new(
            id,
            Box::new(move |msg| {
                inbox.lock().unwrap().push(msg);
            }),
            Map::new(),
        )
    }

    fn announce_frame(peer_id: &str, name: &str, enabled: bool) -> WorkspaceAnnounceFrame {
        WorkspaceAnnounceFrame {
            enabled,
            peer_id: peer_id.into(),
            name: name.into(),
            platform: WorkspacePeerPlatform::Windows,
            home: "C:\\Users\\me".into(),
            roots: vec!["D:\\Projects".into()],
            mcp_servers: vec![WorkspaceMcpServerInfo {
                id: "db".into(),
                name: "Local DB".into(),
                transport: "stdio".into(),
                tool_count: 2,
                tools: Some(vec![
                    WorkspaceMcpToolSummary { name: "query".into(), description: Some("Run SQL".into()), read_only: Some(true) },
                    WorkspaceMcpToolSummary { name: "migrate".into(), description: Some("Run migration".into()), read_only: Some(false) },
                ]),
                error: None,
            }],
            skills: vec![WorkspaceSkillInfo {
                name: "win-build".into(),
                description: "Build Windows target with MSVC".into(),
                path: "C:\\Users\\me\\.claude\\skills\\win-build\\SKILL.md".into(),
                source: "claude".into(),
            }],
            abilities: Some(vec![WorkspaceAbility::Tools, WorkspaceAbility::BackgroundCommands, WorkspaceAbility::ProjectContext]),
        }
    }

    #[test]
    fn what_a_computer_can_do_is_remembered() {
        let peers = WorkspacePeers::new(None);
        assert!(!peers.lacks("win-1", WorkspaceAbility::Tools), "nothing is known about it yet");
        let c = fake_client(1, Arc::new(Mutex::new(Vec::new())));
        peers.announce(&c, announce_frame("win-1", "PC", true));
        assert!(!peers.lacks("win-1", WorkspaceAbility::Tools));
        peers.announce(&c, WorkspaceAnnounceFrame { abilities: None, ..announce_frame("win-1", "PC", true) });
        assert!(peers.lacks("win-1", WorkspaceAbility::Tools));
    }

    #[test]
    fn peer_announce_reconnect_takeover_and_disconnect() {
        let peers = WorkspacePeers::new(None);
        let inbox1 = Arc::new(Mutex::new(Vec::new()));
        let inbox2 = Arc::new(Mutex::new(Vec::new()));
        let c1 = fake_client(1, inbox1);
        let c2 = fake_client(2, inbox2);

        assert!(peers.announce(&c1, announce_frame("win-1", "PC-14900K", true)));
        assert_eq!(peers.peers().len(), 1);
        assert_eq!(peers.peers()[0].name, "PC-14900K");

        // Reconnect on a newer socket takes over peer_id; stale disconnect of c1 must NOT evict c2.
        assert!(peers.announce(&c2, announce_frame("win-1", "PC-14900K", true)));
        assert!(!peers.on_disconnect(1));
        assert_eq!(peers.peers().len(), 1);

        // Disconnecting c2 removes the peer.
        assert!(peers.on_disconnect(2));
        assert!(peers.peers().is_empty());
    }

    /// A desktop app that answers each tool request with `answer`, and the requests it saw.
    fn answering_app(peers: &Arc<WorkspacePeers>, answer: Result<&'static str, &'static str>) -> (ClientRef, Arc<Mutex<Vec<Value>>>) {
        let seen = Arc::new(Mutex::new(Vec::new()));
        let (s2, p2) = (seen.clone(), Arc::downgrade(peers));
        let c = Client::new(5, Box::new(move |msg| {
            if msg.get("op").as_str() != Some("workspace_request") { return; }
            s2.lock().unwrap().push(msg.clone());
            let (id, p2) = (msg.get("id").str_or_empty().to_string(), p2.clone());
            crate::rt::spawn("app-answer", move || {
                let frame = match answer {
                    Ok(j) => WorkspaceResponseFrame { id, ok: true, payload: Some(j.into()), error: None },
                    Err(e) => WorkspaceResponseFrame { id, ok: false, payload: None, error: Some(e.into()) },
                };
                if let Some(p) = p2.upgrade() { p.on_response(5, frame); }
            });
        }), Map::new());
        (c, seen)
    }

    fn call_tool(peers: &Arc<WorkspacePeers>, tool: &str, args: Value, asks: &Arc<Mutex<Vec<PermissionAsk>>>) -> Result<Value, String> {
        let ext = WorkspaceExtension::with_peers(None, None, peers.clone());
        let binding = obj! { "mode" => "peer", "agent" => "claude", "peerId" => "win-1", "root" => "D:\\Projects\\Leash" };
        let a2 = asks.clone();
        let cx = CallCtx {
            hub_id: "claude", agent_id: "claude", session_id: Some("s-1"), cwd: "/stub", binding: &binding,
            permission: Some(Arc::new(move |ask| { a2.lock().unwrap().push(ask); Ok(PermissionDecision::Allow) })),
        };
        ext.call(tool, &args, &cx, &Cancel::new())
    }

    #[test]
    fn a_tool_call_reaches_the_app_typed_and_comes_back_in_words() {
        let peers = WorkspacePeers::new(None);
        let (app, seen) = answering_app(&peers, Ok(r#"{"created":false,"replaced":1}"#));
        peers.announce(&app, announce_frame("win-1", "PC", true));
        let asks = Arc::new(Mutex::new(Vec::new()));
        let r = call_tool(&peers, "Edit", obj! { "file_path" => "a.txt", "old_string" => "x", "new_string" => "y" }, &asks).unwrap();
        assert_eq!(r.get("content").idx(0).get("text").as_str(), Some("The file a.txt has been updated successfully."));
        let sent = json::parse(seen.lock().unwrap()[0].get("payload").str_or_empty()).unwrap();
        assert_eq!(sent.to_json(), r#"{"tool":"edit","edit":{"filePath":"a.txt","oldString":"x","newString":"y","replaceAll":false},"conversation":"claude:s-1"}"#);
        let card = asks.lock().unwrap()[0].tool_call.clone();
        assert_eq!(card.get("title").as_str(), Some("Edit a.txt"));
        assert_eq!(card.get("content").to_json(), r#"[{"type":"diff","path":"a.txt","oldText":"x","newText":"y"}]"#);

        // what cannot work is refused before the user is asked about it, and never sent
        let r = call_tool(&peers, "Bash", obj! { "command" => "" }, &asks).unwrap();
        assert_eq!(r.get("isError").as_bool(), Some(true));
        assert_eq!((asks.lock().unwrap().len(), seen.lock().unwrap().len()), (1, 1));
    }

    #[test]
    fn a_background_command_is_approved_once_and_followed_without_asking() {
        let peers = WorkspacePeers::new(None);
        let (app, seen) = answering_app(&peers, Ok(r#"{"id":"ab12","outputFile":"C:\\o\\ab12.txt","running":true,"timedOut":false,"stopped":false,"runMs":10,"lines":0,"tail":"","leftOut":0}"#));
        peers.announce(&app, announce_frame("win-1", "PC", true));
        let asks = Arc::new(Mutex::new(Vec::new()));
        let r = call_tool(&peers, "Bash", obj! { "command" => "npm run build", "run_in_background" => true }, &asks).unwrap();
        assert!(r.get("content").idx(0).get("text").str_or_empty().contains("ID: ab12"), "{}", r.to_json());
        assert_eq!(asks.lock().unwrap()[0].tool_call.get("title").as_str(), Some("Run in the background: npm run build"));
        call_tool(&peers, "BashOutput", obj! { "bash_id" => "ab12", "wait" => 1000 }, &asks).unwrap();
        call_tool(&peers, "KillShell", obj! { "shell_id" => "ab12" }, &asks).unwrap();
        assert_eq!(asks.lock().unwrap().len(), 1);
        let sent = |i: usize| json::parse(seen.lock().unwrap()[i].get("payload").str_or_empty()).unwrap();
        assert_eq!((sent(0).at(&["bash", "background"]).as_bool(), sent(0).get("conversation").as_str()), (Some(true), Some("claude:s-1")));
        assert_eq!(sent(2).to_json(), r#"{"tool":"stopCommand","command":{"id":"ab12","waitMs":0,"maxBytes":8000},"conversation":"claude:s-1"}"#);
        assert_eq!(seen.lock().unwrap()[1].get("timeoutMs").as_u64(), Some(11_000));

        // a computer without them says what to do instead, before anyone is asked
        peers.announce(&app, WorkspaceAnnounceFrame { abilities: Some(vec![WorkspaceAbility::Tools]), ..announce_frame("win-1", "PC", true) });
        let r = call_tool(&peers, "Bash", obj! { "command" => "x", "run_in_background" => true }, &asks).unwrap();
        assert!(r.get("isError").as_bool() == Some(true) && r.to_json().contains("without run_in_background"), "{}", r.to_json());
        assert_eq!((asks.lock().unwrap().len(), seen.lock().unwrap().len()), (1, 3));
    }

    #[test]
    fn nothing_runs_for_a_call_that_was_given_up_before_the_user_allowed_it() {
        let peers = WorkspacePeers::new(None);
        let (app, seen) = answering_app(&peers, Ok("{}"));
        peers.announce(&app, announce_frame("win-1", "PC", true));
        let ext = WorkspaceExtension::with_peers(None, None, peers.clone());
        let binding = obj! { "mode" => "peer", "agent" => "claude", "peerId" => "win-1", "root" => "D:\\Projects\\Leash" };
        for args in [obj! { "command" => "npm test" }, obj! { "command" => "npm start", "run_in_background" => true }] {
            let cancel = Cancel::new();
            let c2 = cancel.clone();
            let cx = CallCtx {
                hub_id: "claude", agent_id: "claude", session_id: Some("s-1"), cwd: "/stub", binding: &binding,
                // the agent gives up while the user's answer is on its way
                permission: Some(Arc::new(move |_| { c2.cancel(); Ok(PermissionDecision::Allow) })),
            };
            let e = ext.call("Bash", &args, &cx, &cancel).unwrap_err();
            assert!(e.contains("was not run"), "{}", e);
        }
        crate::rt::sleep_ms(50);
        assert!(seen.lock().unwrap().is_empty(), "{:?}", seen.lock().unwrap());
    }

    #[test]
    fn an_agent_that_cannot_be_kept_waiting_gets_its_answer_before_it_gives_up() {
        let peers = WorkspacePeers::new(None);
        let (app, seen) = answering_app(&peers, Ok(r#"{"id":"ab12","outputFile":"C:\\o\\ab12.txt","running":true,"timedOut":false,"stopped":false,"runMs":10,"lines":0,"tail":"","leftOut":0}"#));
        peers.announce(&app, announce_frame("win-1", "PC", true));
        let ext = WorkspaceExtension::with_peers(None, None, peers.clone());
        for (agent, most) in [("agy", 160_000), ("codex", 280_000), ("claude", 600_000)] {
            seen.lock().unwrap().clear();
            let binding = obj! { "mode" => "peer", "agent" => agent, "peerId" => "win-1", "root" => "D:\\Projects\\Leash" };
            let cx = CallCtx { hub_id: agent, agent_id: agent, session_id: Some("s-1"), cwd: "/stub", binding: &binding, permission: None };
            let r = ext.call("BashOutput", &obj! { "bash_id" => "ab12", "wait" => 600_000 }, &cx, &Cancel::new()).unwrap();
            assert_ne!(r.get("isError").as_bool(), Some(true), "still running is no failure: {}", r.to_json());
            let waited = json::parse(seen.lock().unwrap()[0].get("payload").str_or_empty()).unwrap().at(&["command", "waitMs"]).as_u64().unwrap();
            assert!(waited <= most && waited + 5_000 > most, "{}: {}", agent, waited);
            let tools = ext.tools(&binding).unwrap();
            let wait = tools.iter().find(|t| t.get("name").as_str() == Some("BashOutput")).unwrap().at(&["inputSchema", "properties", "wait", "description"]).to_js_string();
            assert!(wait.contains(&format!("at most {}", most)), "{}: {}", agent, wait);
        }
    }

    #[test]
    fn a_background_command_ends_when_nobody_goes_on_with_its_conversation() {
        let peers = WorkspacePeers::new(None);
        let (app, seen) = answering_app(&peers, Ok(r#"{"id":"ab12","outputFile":"/o/ab12.txt","running":true,"timedOut":false,"stopped":false,"runMs":10,"lines":0,"tail":"","leftOut":0}"#));
        peers.announce(&app, announce_frame("win-1", "PC", true));
        let ext = WorkspaceExtension::with_peers(None, None, peers.clone());
        let binding = obj! { "mode" => "peer", "agent" => "claude", "peerId" => "win-1", "root" => "D:\\Projects\\Leash" };
        let start = |session: &str| {
            let cx = CallCtx {
                hub_id: "claude", agent_id: "claude", session_id: Some(session), cwd: "/stub", binding: &binding,
                permission: Some(Arc::new(|_| Ok(PermissionDecision::Allow))),
            };
            ext.call("Bash", &obj! { "command" => "npm start", "run_in_background" => true }, &cx, &Cancel::new()).unwrap();
        };
        start("s-1");
        start("s-2");
        // an undo that keeps the start of the command keeps the command
        ext.abandoned("claude", "s-1", Some(&|_: &str| false), None);
        ext.abandoned("codex", "s-1", None, None);
        ext.abandoned("claude", "s-1", Some(&|t: &str| "… running in the background with ID: ab12. Command running in background with ID: ab12. Output".contains(t)), None);
        for _ in 0..200 {
            if seen.lock().unwrap().len() > 2 { break; }
            crate::rt::sleep_ms(10);
        }
        ext.abandoned("claude", "s-1", None, None);
        crate::rt::sleep_ms(100);
        let sent: Vec<Value> = seen.lock().unwrap().iter().skip(2).map(|m| json::parse(m.get("payload").str_or_empty()).unwrap()).collect();
        assert_eq!(sent.len(), 1, "once, and only this conversation's");
        assert_eq!((sent[0].get("tool").as_str(), sent[0].at(&["command", "id"]).as_str(), sent[0].get("conversation").as_str()), (Some("stopCommand"), Some("ab12"), Some("claude:s-1")));
    }

    #[test]
    fn a_command_from_before_an_undo_belongs_to_the_new_conversation() {
        let peers = WorkspacePeers::new(None);
        let (app, seen) = answering_app(&peers, Ok(r#"{"id":"ab12","outputFile":"/o/ab12.txt","running":true,"timedOut":false,"stopped":false,"runMs":10,"lines":0,"tail":"","leftOut":0}"#));
        peers.announce(&app, announce_frame("win-1", "PC", true));
        let ext = WorkspaceExtension::with_peers(None, None, peers.clone());
        let binding = obj! { "mode" => "peer", "agent" => "claude", "peerId" => "win-1", "root" => "D:\\Projects\\Leash" };
        let call = |session: &str, tool: &str, args: Value| {
            let cx = CallCtx {
                hub_id: "claude", agent_id: "claude", session_id: Some(session), cwd: "/stub", binding: &binding,
                permission: Some(Arc::new(|_| Ok(PermissionDecision::Allow))),
            };
            let _ = ext.call(tool, &args, &cx, &Cancel::new());
            let last = seen.lock().unwrap().last().unwrap().get("payload").str_or_empty().to_string();
            json::parse(&last).unwrap().get("conversation").to_js_string()
        };
        call("s-1", "Bash", obj! { "command" => "npm start", "run_in_background" => true });
        ext.abandoned("claude", "s-1", Some(&|_: &str| false), Some("s-2"));
        // its computer knows it under the conversation that started it
        assert_eq!(call("s-2", "BashOutput", obj! { "bash_id" => "ab12" }), "claude:s-1");
        assert_eq!(call("s-2", "Read", obj! { "file_path" => "/o/ab12.txt" }), "claude:s-1");
        assert_eq!(call("s-2", "Read", obj! { "file_path" => "/o/other.txt" }), "claude:s-2");
        assert_eq!(call("s-3", "BashOutput", obj! { "bash_id" => "ab12" }), "claude:s-3", "nobody else gets at it");
        ext.abandoned("claude", "s-1", None, None);
        crate::rt::sleep_ms(100);
        assert_eq!(seen.lock().unwrap().len(), 5, "the old conversation has none left");
        ext.abandoned("claude", "s-2", None, None);
        for _ in 0..200 {
            if seen.lock().unwrap().len() > 5 { break; }
            crate::rt::sleep_ms(10);
        }
        let last = json::parse(seen.lock().unwrap()[5].get("payload").str_or_empty()).unwrap();
        assert_eq!((last.get("tool").as_str(), last.get("conversation").as_str()), (Some("stopCommand"), Some("claude:s-1")));
    }

    #[test]
    fn a_conversation_gets_the_projects_context_and_keeps_it_while_its_cache_is_alive() {
        let context = r#"{"root":"D:\\Projects\\Leash","system":"Windows 11 10.0","shell":"posix","shellProgram":"bash.exe","files":[{"path":"D:\\Projects\\Leash\\CLAUDE.md","scope":"project","text":"Use tabs.","cut":false}],"omitted":[]}"#;
        let peers = WorkspacePeers::new(None);
        let (c, seen) = answering_app(&peers, Ok(context));
        peers.announce(&c, announce_frame("win-1", "PC", true));
        let dir = std::env::temp_dir().join(format!("leash-kept-{}", crate::crypto::random_hex(6)));
        let ext = WorkspaceExtension::with_peers(None, None, peers.clone()).keeping_texts_in(dir.clone());
        let binding = obj! { "mode" => "peer", "agent" => "claude", "peerId" => "win-1", "root" => "D:\\Projects\\Leash" };
        let open = |session_id: Option<&str>, forked_from: Option<&str>, cached: bool| {
            ext.instructions_for(&binding, &InstructionsCtx { hub_id: "claude", session_id, forked_from, cached }).unwrap().unwrap()
        };
        let asked = || seen.lock().unwrap().len();

        let first = open(None, None, false);
        assert!(first.contains("Use tabs.") && first.contains("Windows 11") && first.contains("Git Bash"), "{}", first);
        assert_eq!(seen.lock().unwrap()[0].get("kind").as_str(), Some("projectContext"));
        assert!(seen.lock().unwrap()[0].get("payload").str_or_empty().contains(r#""instructions":"claude""#));
        ext.bound(&binding, "claude", "s-1", Some(&first));
        assert_eq!((open(Some("s-1"), None, true), asked()), (first.clone(), 1), "the cache is alive: the same text, unread");
        assert_eq!((open(None, Some("s-1"), true), asked()), (first.clone(), 1), "a fork goes on with it too");
        open(Some("s-1"), None, false);
        assert_eq!(asked(), 2, "the cache is gone: read again");

        peers.on_disconnect(5);
        assert_eq!(open(Some("s-1"), None, false), first, "the computer is asleep: what it said last");
        let without = open(None, None, false);
        assert!(without.contains("it is offline") && without.contains("CLAUDE.md"), "{}", without);
        ext.bound(&binding, "claude", "s-2", Some(&without));
        peers.announce(&c, announce_frame("win-1", "PC", true));
        assert!(open(Some("s-2"), None, true).contains("Use tabs."), "one that got nothing asks again");

        // an app that cannot do it is not asked, and nobody waits
        let before = asked();
        peers.announce(&c, WorkspaceAnnounceFrame { abilities: Some(vec![WorkspaceAbility::Tools]), ..announce_frame("win-1", "PC", true) });
        assert!(open(None, None, false).contains("an update may help"));
        assert_eq!(asked(), before);
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn the_shell_is_known_again_after_a_restart_while_the_cache_is_alive() {
        let context = r#"{"root":"D:\\App","system":"Windows 11 10.0","shell":"posix","shellProgram":"bash.exe","files":[],"omitted":[]}"#;
        let dir = std::env::temp_dir().join(format!("leash-kept-{}", crate::crypto::random_hex(6)));
        let binding = obj! { "mode" => "peer", "agent" => "agy", "peerId" => "win-1", "root" => "D:\\App" };
        let bridge = || {
            let peers = WorkspacePeers::new(None);
            let (app, seen) = answering_app(&peers, Ok(context));
            peers.announce(&app, announce_frame("win-1", "PC", true));
            (WorkspaceExtension::with_peers(None, None, peers).keeping_texts_in(dir.clone()), seen)
        };
        let open = |ext: &WorkspaceExtension, session_id: Option<&str>, forked_from: Option<&str>| {
            ext.instructions_for(&binding, &InstructionsCtx { hub_id: "agy", session_id, forked_from, cached: true }).unwrap().unwrap()
        };
        // PowerShell and cmd cannot read this one
        let risk = |ext: &WorkspaceExtension| {
            let asked = Arc::new(Mutex::new(None));
            let a = asked.clone();
            let cx = CallCtx {
                hub_id: "agy", agent_id: "agy", session_id: Some("s-1"), cwd: "/stub", binding: &binding,
                permission: Some(Arc::new(move |ask| { *a.lock().unwrap() = ask.call; Ok(PermissionDecision::Deny("no".into())) })),
            };
            let _ = ext.call("Bash", &obj! { "command" => "python3 - <<'E'\nprint(1)\nE" }, &cx, &Cancel::new());
            let call = asked.lock().unwrap().take().expect("it came to the gate");
            call.risk().map(|r| r.kind)
        };
        let (first, _) = bridge();
        assert_eq!(risk(&first), Some(crate::workspace::risk::RiskKind::Unclear), "no shell is known yet");
        let text = open(&first, None, None);
        first.bound(&binding, "agy", "s-1", Some(&text));
        assert_eq!(risk(&first), None);

        for (session, fork) in [(Some("s-1"), None), (None, Some("s-1"))] {
            let (again, seen) = bridge();
            assert_eq!((open(&again, session, fork), seen.lock().unwrap().len()), (text.clone(), 0), "the kept text, unread");
            assert_eq!(risk(&again), None);
        }
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn what_the_app_refuses_is_the_tools_answer() {
        let peers = WorkspacePeers::new(None);
        let (app, _seen) = answering_app(&peers, Err("path escapes the workspace"));
        peers.announce(&app, announce_frame("win-1", "PC", true));
        let r = call_tool(&peers, "Read", obj! { "file_path" => "..\\x" }, &Arc::new(Mutex::new(Vec::new()))).unwrap();
        assert_eq!((r.get("isError").as_bool(), r.get("content").idx(0).get("text").as_str()), (Some(true), Some("path escapes the workspace")));
    }

    #[test]
    fn an_app_without_the_tools_is_named_and_not_asked() {
        let peers = WorkspacePeers::new(None);
        let (app, seen) = answering_app(&peers, Ok("{}"));
        peers.announce(&app, WorkspaceAnnounceFrame { abilities: None, ..announce_frame("win-1", "MacBook", true) });
        let asks = Arc::new(Mutex::new(Vec::new()));
        let e = call_tool(&peers, "Write", obj! { "file_path" => "a", "content" => "b" }, &asks).unwrap_err();
        assert!(e.contains("MacBook") && e.contains("update Leash"), "{}", e);
        assert!(seen.lock().unwrap().is_empty() && asks.lock().unwrap().is_empty());
    }

    #[test]
    fn call_peer_roundtrip_and_cancel_sends_cancel_frame() {
        let peers = WorkspacePeers::new(None);
        let inbox = Arc::new(Mutex::new(Vec::new()));
        let peers_bg = peers.clone();
        let inbox_c = inbox.clone();
        let c = Client::new(
            7,
            Box::new(move |msg| {
                inbox_c.lock().unwrap().push(msg.clone());
                if msg.get("op").as_str() == Some("workspace_request") {
                    let id = msg.get("id").str_or_empty().to_string();
                    let payload = msg.get("payload").str_or_empty().to_string();
                    if payload.contains("fast") {
                        peers_bg.on_response(
                            7,
                            WorkspaceResponseFrame { id, ok: true, payload: Some("{\"content\":[{\"type\":\"text\",\"text\":\"ok\"}]}".into()), error: None },
                        );
                    }
                }
            }),
            Map::new(),
        );
        peers.announce(&c, announce_frame("win-1", "PC", true));

        let res = peers
            .call_peer("win-1", WorkspaceRequestKind::WorkspaceTool, Some("D:\\App"), obj! { "tool" => "fast" }, 5_000, None)
            .expect("fast call succeeds");
        assert_eq!(res.get("content").items()[0].get("text").as_str(), Some("ok"));

        // Cancelled call returns immediately and sends workspace_cancel.
        let cancel = Cancel::new();
        let cancel_bg = cancel.clone();
        crate::rt::spawn("cancel-test", move || {
            crate::rt::sleep_ms(30);
            cancel_bg.cancel();
        });
        let err = peers
            .call_peer("win-1", WorkspaceRequestKind::WorkspaceTool, Some("D:\\App"), obj! { "tool" => "slow" }, 5_000, Some(&cancel))
            .unwrap_err();
        assert!(err.contains("cancelled"), "expected cancelled, got {}", err);
        assert!(inbox.lock().unwrap().iter().any(|m| m.get("op").as_str() == Some("workspace_cancel")));
    }

    #[test]
    fn workspace_and_local_mcp_extensions_leave_cloud_sessions_untouched() {
        let peers = WorkspacePeers::new(None);
        let inbox = Arc::new(Mutex::new(Vec::new()));
        let c = fake_client(10, inbox);
        peers.announce(&c, announce_frame("win-1", "PC-14900K", true));

        let ws_ext = WorkspaceExtension::with_peers(None, None, peers.clone());
        let mcp_ext = LocalMcpExtension::new(peers.clone());

        // Cloud session (workspace: None): neither extension attaches!
        let cloud_cx = AttachCtx {
            agent_id: "claude", agent_label: "Claude Code", cwd: "/workspace/old",
            thread: false, project: None, client_id: None, forked_from: None, workspace: None,
        };
        assert!(ws_ext.attach(&cloud_cx).unwrap().is_null());
        assert!(mcp_ext.attach(&cloud_cx).unwrap().is_null());

        // Desktop peer session: both attach, WorkspaceExtension includes ReadSkill + skills prompt,
        // LocalMcpExtension exposes db__query (read-only) and db__migrate.
        let ws_ref = SessionWorkspaceRef {
            peer_id: "win-1".into(), peer_name: Some("PC-14900K".into()), root: "D:\\Projects\\Leash".into(),
            mcp_servers: None, skills: None,
        };
        let local_cx = AttachCtx {
            agent_id: "claude", agent_label: "Claude Code", cwd: "/home/claude",
            thread: false, project: None, client_id: None, forked_from: None, workspace: Some(&ws_ref),
        };
        let ws_binding = ws_ext.attach(&local_cx).unwrap();
        assert_eq!(ws_binding.get("mode").as_str(), Some("peer"));
        let instr = ws_ext.instructions(&ws_binding).unwrap().unwrap();
        assert!(instr.contains("PC-14900K"));
        assert!(instr.contains("win-build"));
        let ws_tools = ws_ext.tools(&ws_binding).unwrap();
        assert!(ws_tools.iter().any(|t| t.get("name").as_str() == Some("ReadSkill")));

        let mcp_binding = mcp_ext.attach(&local_cx).unwrap();
        assert_eq!(mcp_binding.get("peerId").as_str(), Some("win-1"));
        let mcp_tools = mcp_ext.fallback_tools("win-1", None);
        assert!(mcp_tools.iter().any(|t| t.get("name").as_str() == Some("db__query")));
        assert!(mcp_tools.iter().any(|t| t.get("name").as_str() == Some("db__migrate")));
    }

    /// An app under a peer id that answers what it is asked: the word in `private`, or `says` instead of it (None: nothing at all).
    fn app_that_shows(peers: &Arc<WorkspacePeers>, client: u64, private: &str, says: Option<Result<&'static str, &'static str>>) -> (ClientRef, Arc<Mutex<Vec<String>>>) {
        let seen = Arc::new(Mutex::new(Vec::new()));
        let (s, p, private) = (seen.clone(), Arc::downgrade(peers), private.to_string());
        let c = Client::new(client, Box::new(move |m| {
            if m.get("op").as_str() != Some("workspace_request") { return; }
            let (id, kind) = (m.get("id").to_js_string(), m.get("kind").to_js_string());
            s.lock().unwrap().push(kind.clone());
            let q = json::parse(m.get("payload").str_or_empty()).unwrap();
            let r = if kind == "sameComputer" {
                match says {
                    Some(Ok("the word")) => {
                        let asked = q.get("id").str_or_empty().to_string();
                        assert!(asked.len() == 32 && asked.bytes().all(|b| b.is_ascii_hexdigit()) && m.get("root").is_null() && !m.to_json().contains(&private), "only the file's name goes out");
                        std::fs::read_to_string(std::path::Path::new(&private).join(super::super::own::FOLDER).join(asked)).map(|w| obj! { "word" => w }.to_json()).map_err(|e| e.to_string())
                    }
                    Some(r) => r.map(String::from).map_err(String::from),
                    None => return,
                }
            } else { Ok("{}".into()) };
            let p = p.clone();
            crate::rt::spawn("app", move || {
                let (ok, payload, error) = match r { Ok(v) => (true, Some(v), None), Err(e) => (false, None, Some(e)) };
                if let Some(p) = p.upgrade() { p.on_response(client, WorkspaceResponseFrame { id, ok, payload, error }); }
            });
        }), Map::new());
        (c, seen)
    }
    fn can_show(peer_id: &str) -> WorkspaceAnnounceFrame {
        WorkspaceAnnounceFrame { platform: WorkspacePeerPlatform::Macos, abilities: Some(vec![WorkspaceAbility::Tools, WorkspaceAbility::SameComputer]), ..announce_frame(peer_id, "MacBook Pro", true) }
    }
    fn private_dir() -> String {
        let dir = std::env::temp_dir().join(format!("leash-own-word-{}", crate::crypto::random_hex(4)));
        std::fs::create_dir_all(&dir).unwrap();
        dir.to_string_lossy().into_owned()
    }
    const RIGHT: Option<Result<&str, &str>> = Some(Ok("the word"));

    #[test]
    fn an_app_is_on_this_computer_only_with_the_word_this_user_can_read_here() {
        let (here, elsewhere) = (private_dir(), private_dir());
        let peers = WorkspacePeers::new(None);
        // nowhere to put a word that only this user reads: nobody can show it, and nobody is asked
        let (c, seen) = app_that_shows(&peers, 1, &here, RIGHT);
        peers.announce(&c, can_show("mac-1"));
        assert!(!peers.can_prove() && !peers.prove("mac-1") && seen.lock().unwrap().is_empty());
        peers.keep_words_in(here.clone());
        assert!(peers.prove("mac-1") && peers.is_own("mac-1"));
        assert_eq!(std::fs::read_dir(format!("{}/{}", here, super::super::own::FOLDER)).unwrap().count(), 0, "the word is gone");
        // kept by this connection, also when it has news of itself
        peers.announce(&c, WorkspaceAnnounceFrame { roots: vec![], ..can_show("mac-1") });
        assert!(peers.is_own("mac-1") && peers.prove("mac-1"));
        assert_eq!(seen.lock().unwrap().len(), 1, "asked once");

        // the same name and platform on another computer, wrong words, errors, silence, and an app that cannot be asked
        let zeros = r#"{"word":"0000000000000000000000000000000000000000000000000000000000000000"}"#;
        for (n, (dir, says)) in [(&elsewhere, RIGHT), (&here, Some(Ok(zeros))), (&here, Some(Ok("{}"))), (&here, Some(Ok("not json"))), (&here, Some(Err("no"))), (&here, None)].into_iter().enumerate() {
            let id = format!("other-{}", n);
            let (c, _) = app_that_shows(&peers, 10 + n as u64, dir, says);
            peers.announce(&c, can_show(&id));
            assert!(!peers.prove(&id) && !peers.is_own(&id), "{}", n);
        }
        let (c, seen) = app_that_shows(&peers, 30, &here, RIGHT);
        peers.announce(&c, WorkspaceAnnounceFrame { abilities: Some(vec![WorkspaceAbility::Tools]), ..can_show("old") });
        assert!(!peers.prove("old") && seen.lock().unwrap().is_empty());
        assert!(!peers.prove("nobody"));
        for d in [here, elsewhere] { let _ = std::fs::remove_dir_all(d); }
    }

    #[cfg(unix)]
    #[test]
    fn a_word_is_only_written_where_nobody_else_has_a_hand() {
        use super::super::own::FOLDER;
        use std::os::unix::fs::{symlink, PermissionsExt};
        let base = private_dir();
        let dir = format!("{}/{}", base, FOLDER);
        {
            let w = Word::write(&base).unwrap();
            let at = |p: &str| std::fs::metadata(p).unwrap().permissions().mode() & 0o777;
            assert_eq!((at(&dir), at(&format!("{}/{}", dir, w.id))), (0o700, 0o600));
        }
        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o755)).unwrap();
        assert!(Word::write(&base).is_err());
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 0);
        std::fs::remove_dir(&dir).unwrap();
        std::fs::create_dir(format!("{}/real", base)).unwrap();
        symlink(format!("{}/real", base), &dir).unwrap();
        assert!(Word::write(&base).is_err(), "not through a link");
        let _ = std::fs::remove_dir_all(&base);
    }

    #[test]
    fn another_computer_under_the_same_id_gets_none_of_this_ones_work() {
        let (here, elsewhere, state) = (private_dir(), private_dir(), private_dir());
        let peers = WorkspacePeers::new(Some(&state));
        peers.keep_words_in(here.clone());
        let (c, _) = app_that_shows(&peers, 1, &here, RIGHT);
        peers.announce(&c, can_show("mac-1"));
        let p = peers.on_this_computer("/Users/me/Game").unwrap();
        peers.bind_session("s-1", SessionWorkspaceRef { peer_id: p.peer_id, peer_name: None, root: "/Users/me/Game".into(), mcp_servers: None, skills: None });
        let run = |peers: &Arc<WorkspacePeers>| peers.call_peer_typed("mac-1", WorkspaceRequestKind::Shell, Some("/Users/me/Game"), Value::object(), 5_000, None);
        assert!(run(&peers).is_ok());

        // after a restart a copy of that Mac is there first: it is asked to show itself, and nothing more
        let peers = WorkspacePeers::new(Some(&state));
        peers.keep_words_in(here.clone());
        let (copy, seen) = app_that_shows(&peers, 2, &elsewhere, RIGHT);
        peers.announce(&copy, can_show("mac-1"));
        assert!(matches!(run(&peers), Err(PeerCallError::Offline { .. })));
        assert_eq!(*seen.lock().unwrap(), ["sameComputer"]);
        // the right one on a new connection shows it on its own accord
        let (c, seen) = app_that_shows(&peers, 3, &here, RIGHT);
        peers.announce(&c, can_show("mac-1"));
        assert!(run(&peers).is_ok());
        assert_eq!(*seen.lock().unwrap(), ["sameComputer", "shell"]);
        // taken over by the copy again
        peers.announce(&copy, can_show("mac-1"));
        assert!(!peers.is_own("mac-1") && run(&peers).is_err());
        // a peer the user chose by hand has nothing to show
        let (other, seen) = app_that_shows(&peers, 4, &elsewhere, RIGHT);
        peers.announce(&other, can_show("win-1"));
        assert!(peers.call_peer_typed("win-1", WorkspaceRequestKind::Shell, None, Value::object(), 5_000, None).is_ok());
        assert_eq!(*seen.lock().unwrap(), ["shell"]);
        for d in [here, elsewhere, state] { let _ = std::fs::remove_dir_all(d); }
    }

    #[test]
    fn session_workspace_bindings_mark_lists_and_persist() {
        let tmp = std::env::temp_dir().join(format!("leash-ws-peers-{}", crate::crypto::uuid()));
        std::fs::create_dir_all(&tmp).unwrap();
        let dir = tmp.to_string_lossy().to_string();
        let ws_ref = SessionWorkspaceRef {
            peer_id: "win-1".into(), peer_name: Some("PC".into()), root: "D:\\App".into(),
            mcp_servers: Some(vec!["db".into()]), skills: Some(vec!["win-build".into()]),
        };
        {
            let peers = WorkspacePeers::new(Some(&dir));
            peers.bind_session("s-1", ws_ref.clone());
        }
        let reloaded = WorkspacePeers::new(Some(&dir));
        assert_eq!(reloaded.session_workspace("s-1"), Some(ws_ref));
        let mut list = arr![obj! { "sessionId" => "s-1", "_leash" => obj! { "agent" => "claude" } }];
        reloaded.mark_sessions(&mut list);
        assert_eq!(list.items()[0].at(&["_leash", "workspace", "root"]).as_str(), Some("D:\\App"));
        let _ = std::fs::remove_dir_all(&tmp);
    }

    #[test]
    fn disabling_or_taking_over_peer_fails_inflight_requests_promptly() {
        let peers = WorkspacePeers::new(None);
        let c1 = fake_client(21, Arc::new(Mutex::new(Vec::new())));
        let c2 = fake_client(22, Arc::new(Mutex::new(Vec::new())));
        peers.announce(&c1, announce_frame("win-1", "PC", true));

        // 1. Disabling hosting (enabled = false) fails in-flight calls immediately instead of timing out.
        let peers_bg = peers.clone();
        let c1_bg = c1.clone();
        crate::rt::spawn("disable-peer", move || {
            crate::rt::sleep_ms(30);
            peers_bg.announce(&c1_bg, announce_frame("win-1", "PC", false));
        });
        let t0 = std::time::Instant::now();
        let err = peers
            .call_peer("win-1", WorkspaceRequestKind::WorkspaceTool, Some("D:\\App"), obj! { "tool" => "slow" }, 10_000, None)
            .unwrap_err();
        assert!(t0.elapsed() < std::time::Duration::from_secs(2), "disable took too long: {:?}", t0.elapsed());
        assert!(err.contains("disabled"), "expected disabled error, got {}", err);

        // 2. Reconnect takeover by a new socket fails the old socket's in-flight calls immediately.
        peers.announce(&c1, announce_frame("win-1", "PC", true));
        let peers_bg2 = peers.clone();
        let c2_bg = c2.clone();
        crate::rt::spawn("takeover-peer", move || {
            crate::rt::sleep_ms(30);
            peers_bg2.announce(&c2_bg, announce_frame("win-1", "PC", true));
        });
        let t1 = std::time::Instant::now();
        let err2 = peers
            .call_peer("win-1", WorkspaceRequestKind::WorkspaceTool, Some("D:\\App"), obj! { "tool" => "slow" }, 10_000, None)
            .unwrap_err();
        assert!(t1.elapsed() < std::time::Duration::from_secs(2), "takeover took too long: {:?}", t1.elapsed());
        assert!(err2.contains("reconnected"), "expected reconnected error, got {}", err2);
    }

    #[test]
    fn call_peer_returns_typed_offline_and_timeout_rpc_problems_and_orders_cancel_after_request() {
        let peers = WorkspacePeers::new(None);
        // Offline peer returns CallFailure::WorkspaceOffline with its own error code -32060 (BR S7, R5).
        let err = peers
            .call_peer_typed("missing-pc", WorkspaceRequestKind::Browse, Some("/app"), obj! {}, 1000, None)
            .unwrap_err()
            .into_rpc_error();
        assert_eq!(err.code, -32060);
        assert_eq!(err.problem.as_ref().map(|p| p.kind), Some(CallFailure::WorkspaceOffline));

        // Connected peer that never answers returns CallFailure::TimedOut (BR S7).
        let inbox = Arc::new(Mutex::new(Vec::new()));
        let c = fake_client(31, inbox.clone());
        peers.announce(&c, announce_frame("win-1", "PC", true));
        let err = peers
            .call_peer_typed("win-1", WorkspaceRequestKind::Browse, Some("D:\\App"), obj! {}, 60, None)
            .unwrap_err()
            .into_rpc_error();
        assert_eq!(err.problem.as_ref().map(|p| p.kind), Some(CallFailure::TimedOut));

        // Pre-cancelled call sends neither workspace_request nor workspace_cancel (BR S6).
        inbox.lock().unwrap().clear();
        let pre = Cancel::new();
        pre.cancel();
        let err = peers
            .call_peer_typed("win-1", WorkspaceRequestKind::Browse, Some("D:\\App"), obj! {}, 1000, Some(&pre))
            .unwrap_err();
        assert_eq!(err, PeerCallError::Cancelled);
        assert!(inbox.lock().unwrap().is_empty(), "pre-cancelled call must not send any frame: {:?}", inbox.lock().unwrap());

        // Mid-flight cancel always sends workspace_request BEFORE workspace_cancel (BR S6).
        let cancel = Cancel::new();
        let c_bg = cancel.clone();
        crate::rt::spawn("mid-cancel", move || {
            crate::rt::sleep_ms(30);
            c_bg.cancel();
        });
        let err = peers
            .call_peer_typed("win-1", WorkspaceRequestKind::WorkspaceTool, Some("D:\\App"), obj! { "tool" => "slow" }, 5000, Some(&cancel))
            .unwrap_err();
        assert_eq!(err, PeerCallError::Cancelled);
        let ops: Vec<String> = inbox.lock().unwrap().iter().map(|m| m.get("op").str_or_empty().to_string()).collect();
        assert_eq!(ops, vec!["workspace_request".to_string(), "workspace_cancel".to_string()]);
    }

    #[test]
    fn local_mcp_attaches_when_peer_is_offline_and_retains_cached_summary_across_disconnect() {
        let peers = WorkspacePeers::new(None);
        let mcp_ext = LocalMcpExtension::new(peers.clone());
        let ws_ref = SessionWorkspaceRef {
            peer_id: "win-1".into(), peer_name: Some("PC".into()), root: "D:\\App".into(),
            mcp_servers: None, skills: None,
        };
        let cx = AttachCtx {
            agent_id: "claude", agent_label: "Claude Code", cwd: "/home/claude",
            thread: false, project: None, client_id: None, forked_from: None, workspace: Some(&ws_ref),
        };
        // Even while peer is completely offline, local_mcp still attaches (BR S9).
        let binding = mcp_ext.attach(&cx).unwrap();
        assert_eq!(binding.get("peerId").as_str(), Some("win-1"));

        // Explicit empty mcp_servers allowlist still opts out cleanly.
        let empty_ref = SessionWorkspaceRef { mcp_servers: Some(vec![]), ..ws_ref.clone() };
        let empty_cx = AttachCtx { workspace: Some(&empty_ref), ..cx };
        assert!(mcp_ext.attach(&empty_cx).unwrap().is_null());

        // After the peer announces and then disconnects, cached summary still supplies fallback tools and instructions.
        let c = fake_client(41, Arc::new(Mutex::new(Vec::new())));
        peers.announce(&c, announce_frame("win-1", "PC-14900K", true));
        assert!(peers.on_disconnect(41));
        assert!(peers.peer("win-1").is_none());
        let cached_tools = mcp_ext.tools(&binding).unwrap();
        assert!(cached_tools.iter().any(|t| t.get("name").as_str() == Some("db__query")), "cached fallback tools missing: {:?}", cached_tools);
        let instr = mcp_ext.instructions(&binding).unwrap().unwrap();
        assert!(instr.contains("PC-14900K"), "{}", instr);
    }

    #[test]
    fn unreadable_workspace_sessions_file_is_kept_aside_and_saves_are_atomic() {
        let tmp = std::env::temp_dir().join(format!("leash-ws-bad-{}", crate::crypto::uuid()));
        std::fs::create_dir_all(&tmp).unwrap();
        let file = tmp.join("workspace-sessions.json");
        std::fs::write(&file, "{not valid json").unwrap();

        let peers = WorkspacePeers::new(Some(&tmp.to_string_lossy()));
        let ws_ref = SessionWorkspaceRef {
            peer_id: "win-1".into(), peer_name: Some("PC".into()), root: "D:\\App".into(),
            mcp_servers: None, skills: None,
        };
        peers.bind_session("s-new", ws_ref.clone());

        let entries: Vec<String> = std::fs::read_dir(&tmp).unwrap()
            .filter_map(|e| e.ok().map(|e| e.file_name().to_string_lossy().into_owned()))
            .collect();
        assert!(entries.iter().any(|n| n.starts_with("workspace-sessions.json.unreadable-")), "bad file must be kept aside: {:?}", entries);
        assert!(!entries.iter().any(|n| n.ends_with(".tmp")), "no temp file left behind: {:?}", entries);
        let reloaded = WorkspacePeers::new(Some(&tmp.to_string_lossy()));
        assert_eq!(reloaded.session_workspace("s-new"), Some(ws_ref));
        let _ = std::fs::remove_dir_all(&tmp);
    }

    #[test]
    fn concurrent_bind_session_preserves_both_bindings_on_disk() {
        let tmp = std::env::temp_dir().join(format!("leash-ws-race-{}", crate::crypto::uuid()));
        std::fs::create_dir_all(&tmp).unwrap();
        let dir = tmp.to_string_lossy().into_owned();
        let peers = WorkspacePeers::new(Some(&dir));
        let mk = |root: &str| SessionWorkspaceRef {
            peer_id: "win-1".into(), peer_name: Some("PC".into()), root: root.into(),
            mcp_servers: None, skills: None,
        };
        for round in 0..20 {
            let sid_a = format!("s-a-{}", round);
            let sid_b = format!("s-b-{}", round);
            let barrier = Arc::new(std::sync::Barrier::new(2));
            let (p1, b1, sa) = (peers.clone(), barrier.clone(), sid_a.clone());
            let (p2, b2, sb) = (peers.clone(), barrier.clone(), sid_b.clone());
            let wa = mk(&format!("D:\\A\\{}", round));
            let wb = mk(&format!("D:\\B\\{}", round));
            let (wa2, wb2) = (wa.clone(), wb.clone());
            let t1 = std::thread::spawn(move || { b1.wait(); p1.bind_session(&sa, wa2); });
            let t2 = std::thread::spawn(move || { b2.wait(); p2.bind_session(&sb, wb2); });
            t1.join().unwrap();
            t2.join().unwrap();
            let reloaded = WorkspacePeers::new(Some(&dir));
            assert_eq!(reloaded.session_workspace(&sid_a), Some(wa), "round {} lost sid_a", round);
            assert_eq!(reloaded.session_workspace(&sid_b), Some(wb), "round {} lost sid_b", round);
        }
        let _ = std::fs::remove_dir_all(&tmp);
    }
}
