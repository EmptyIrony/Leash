//! Routes phone clients across several agent hubs (Antigravity, Claude Code, Codex): each call goes to the hub that
//! owns its conversation (or the agent it names), session lists are merged, and the Team board spans them all.

use crate::acp::{RpcError, RpcResult};
use crate::client::{ClientRef, Clients};
use crate::hub::{Hub, HubEvent, LogFn};
use crate::handoff::Places;
use crate::json::{Map, Value};
use crate::projects::{Projects, ProjectsOptions, Timing};
use crate::protocol::{self, CallFailure, CallProblem, AgentsResult, BridgeHost, BridgeInfo, DeskPush, ReadParams, SessionList};
use crate::rt::{self, TimerId};
use crate::server::Front;
use crate::team::{Team, TeamOptions, NOTE_TIMEOUT_MS};
use crate::usage::UsageStore;
use reads::Reads;
use std::collections::HashMap;
use std::sync::{Arc, Mutex, Weak};

/// How often connected clients get the session list again, if it changed (conversations started on the computer).
pub const SESSION_SYNC_MS: u64 = 30000;
/// After a turn or a new conversation here: long enough for the agent to have written it down.
pub const SESSION_SYNC_SOON_MS: u64 = 1000;
/// An agent that has not answered a sync's list by then is left out of it, so the others still go out.
const SESSION_SYNC_TIMEOUT_MS: u64 = 20000;

pub struct RouterOptions {
    pub hubs: Vec<Hub>,
    pub log: LogFn,
    pub team_file: Option<String>,
    /// projects.json and the projects' own files live here (projects/state.rs); None: only in memory
    pub projects_dir: Option<String>,
    pub projects_timing: Timing,
    /// where who-read-what is kept (reads.rs); None: only in memory
    pub read_file: Option<String>,
    pub usage: Option<UsageStore>,
    pub workspace_peers: Option<Arc<crate::workspace::WorkspacePeers>>,
    pub note_timeout_ms: u64,
    pub session_sync_ms: u64,
    pub session_sync_soon_ms: u64,
}

impl RouterOptions {
    pub fn new(hubs: Vec<Hub>) -> Self {
        RouterOptions { hubs, log: Arc::new(|_| {}), team_file: None, projects_dir: None, projects_timing: Timing::default(), read_file: None, usage: None, workspace_peers: None, note_timeout_ms: NOTE_TIMEOUT_MS, session_sync_ms: SESSION_SYNC_MS, session_sync_soon_ms: SESSION_SYNC_SOON_MS }
    }
}

#[derive(Default)]
struct Sync {
    /// JSON of the list last pushed
    synced: Option<String>,
    /// moves when a list being gathered is already out of date
    version: u64,
    syncing: bool,
    soon: Option<TimerId>,
    last_desk: bool,
}

pub struct RouterCore {
    pub hubs: HashMap<String, Hub>,
    pub order: Vec<String>,
    pub clients: Clients,
    /// sessionId -> hub id
    owner: Mutex<HashMap<String, String>>,
    pub log: LogFn,
    pub team: Team,
    pub projects: Projects,
    pub usage: UsageStore,
    pub workspace_peers: Arc<crate::workspace::WorkspacePeers>,
    /// read state shared by every client (unread dots)
    pub reads: Reads,
    soon_ms: u64,
    sync: Mutex<Sync>,
    timers: Mutex<Vec<TimerId>>,
}

#[derive(Clone)]
pub struct Router(Arc<RouterCore>);

impl std::ops::Deref for Router { type Target = RouterCore; fn deref(&self) -> &RouterCore { &self.0 } }

impl Router {
    pub fn new(o: RouterOptions) -> Result<Router, String> {
        if o.hubs.is_empty() { return Err("router needs at least one hub".into()); }
        let clients = Clients::new();
        let (c2, c3) = (clients.clone(), clients.clone());
        let places = Places::default();
        // threads that agents pass between them (the Team board), across every hub
        let team = Team::new(TeamOptions { file: o.team_file, log: o.log.clone(), note_timeout_ms: o.note_timeout_ms,
            broadcast: Arc::new(move |m| c2.send_all(&m)), places: places.clone(), ..TeamOptions::new(o.hubs.clone()) });
        let workspace_peers = o.workspace_peers
            .or_else(|| o.hubs.iter().find_map(|h| h.workspace_peers.clone()))
            .unwrap_or_else(|| crate::workspace::WorkspacePeers::new(None));
        // coordinators and the tasks they hand out; the Team keeps the folders both have learned
        let projects = Projects::new(ProjectsOptions { dir: o.projects_dir, log: o.log.clone(), broadcast: Arc::new(move |m| c3.send_all(&m)), places,
            timing: Timing { note_ms: o.note_timeout_ms, ..o.projects_timing }, workspace_peers: Some(workspace_peers.clone()), ..ProjectsOptions::new(o.hubs.clone()) });
        let usage = o.usage.or_else(|| o.hubs.iter().find_map(|h| h.usage.clone())).unwrap_or_else(UsageStore::memory);
        let r = Router(Arc::new(RouterCore {
            hubs: o.hubs.iter().map(|h| (h.id.clone(), h.clone())).collect(), order: o.hubs.iter().map(|h| h.id.clone()).collect(),
            clients, owner: Mutex::new(HashMap::new()), log: o.log, team, projects, usage, workspace_peers, reads: Reads::new(o.read_file), soon_ms: o.session_sync_soon_ms, sync: Mutex::new(Sync::default()),
            timers: Mutex::new(Vec::new()),
        }));
        // the session list, pushed ({op: 'sessions'}) when it changed: every session_sync_ms, and soon after something here
        if o.session_sync_ms > 0 {
            let w = r.weak();
            let t = rt::set_interval(o.session_sync_ms, move || { if let Some(r) = Router::upgrade(&w) { r.sync_sessions(); } });
            r.timers.lock().unwrap().push(t);
            for h in &o.hubs {
                let w = r.weak();
                h.on(Arc::new(move |e| {
                    if !matches!(e, HubEvent::Created(_) | HubEvent::Turn(_)) { return; }
                    if let Some(r) = Router::upgrade(&w) { r.sync.lock().unwrap().version += 1; r.sync_soon(); }
                }));
            }
        }
        Ok(r)
    }

    fn weak(&self) -> Weak<RouterCore> { Arc::downgrade(&self.0) }
    fn upgrade(w: &Weak<RouterCore>) -> Option<Router> { w.upgrade().map(Router) }

    pub fn broadcast(&self, msg: &Value) { self.clients.send_all(msg); }

    /// A Mac with someone at it is connected ({op: 'presence', desk: true}): it alerts, the phones hold back.
    pub fn desk_attended(&self) -> bool { self.clients.list().iter().any(|c| c.prop("desk").truthy()) }

    fn sync_soon(&self) {
        let mut s = self.sync.lock().unwrap();
        if s.soon.is_some() { return; }
        let w = self.weak();
        s.soon = Some(rt::set_timeout(self.soon_ms, move || {
            let Some(r) = Router::upgrade(&w) else { return };
            r.sync.lock().unwrap().soon = None;
            r.sync_sessions();
        }));
    }

    /// Gather the merged list once for everyone connected and send it if it differs from the last one sent.
    pub fn sync_sessions(&self) {
        let version = {
            let mut s = self.sync.lock().unwrap();
            if self.clients.is_empty() || s.syncing { return; }
            s.syncing = true;
            s.version
        };
        let list = self.list_all(None, &Value::object(), SESSION_SYNC_TIMEOUT_MS);
        let mut s = self.sync.lock().unwrap();
        s.syncing = false;
        // a turn or a new conversation while we were asking: this one would undo it on screen
        if version != s.version { drop(s); self.sync_soon(); return; }
        let msg = protocol::push("sessions", &list);
        let json = msg.to_json();
        if s.synced.as_deref() == Some(json.as_str()) { return; }
        s.synced = Some(json);
        drop(s);
        self.broadcast(&msg);
    }

    /// New conversations without an agent go to the first agent that can run here (a missing one is skipped).
    pub fn default_id(&self) -> &str { self.order.iter().find(|id| !self.hubs[*id].is_unavailable()).unwrap_or(&self.order[0]) }
    fn default_hub(&self) -> &Hub { &self.hubs[self.default_id()] }

    pub fn info(&self) -> BridgeInfo {
        let hubs: Vec<&Hub> = self.order.iter().map(|id| &self.hubs[id]).collect();
        let peers = self.workspace_peers.peers();
        BridgeInfo {
            bridge: BridgeHost { multi_agent: true, team: true, usage: true, ..self.default_hub().bridge_host() },
            agents: hubs.iter().map(|h| h.agent_summary()).collect(),
            // a turn waiting on its subagents counts
            running: hubs.iter().flat_map(|h| h.running_ids()).collect(),
            team: Some(self.team.board_wire()),
            projects: Some(self.projects.board()),
            workspaces: if peers.is_empty() { None } else { Some(peers) },
            desk: self.desk_attended(),
        }
    }

    /// The requests still waiting, every agent's (`ready`'s `pending`).
    fn pending_items(&self) -> Vec<Value> { self.order.iter().flat_map(|id| self.hubs[id].pending_items()).collect() }

    pub fn hub_for(&self, params: &Value) -> RpcResult<Hub> {
        // the hub that already knows a session wins over a client's guess
        if let Some(sid) = params.get("sessionId").as_str().filter(|s| !s.is_empty()) {
            if let Some(h) = self.owner.lock().unwrap().get(sid).and_then(|id| self.hubs.get(id)) { return Ok(h.clone()); }
            if let Some(h) = self.order.iter().map(|id| &self.hubs[id]).find(|h| h.owns_session(sid)) { return Ok(h.clone()); }
        }
        let agent = params.get("agent");
        if agent.truthy() {
            return self.hubs.get(&agent.to_js_string()).cloned().ok_or_else(|| RpcError::of(-32010, CallProblem::new(CallFailure::UnknownAgent).agent(&agent.to_js_string()), format!("unknown agent {}", agent.to_js_string())));
        }
        Ok(self.default_hub().clone())
    }

    pub fn call(&self, client: Option<&ClientRef>, method: &str, params: Value) -> RpcResult {
        if method == "bridge/info" { return Ok(protocol::to_value(&self.info())); }
        if method == "bridge/agents" { return Ok(protocol::to_value(&AgentsResult { agents: self.order.iter().map(|id| self.hubs[id].agent_summary()).collect() })); }
        if method == "bridge/usage" {
            let p: crate::protocol::UsageQueryParams = crate::protocol::from_value(&params).map_err(|e| RpcError::new(-32602, e))?;
            let agents: Vec<crate::usage::AgentQuotaInput> = self
                .order
                .iter()
                .map(|id| {
                    let h = &self.hubs[id];
                    crate::usage::AgentQuotaInput { id: id.clone(), label: h.label.clone(), quota: h.quota().and_then(|q| q.latest()) }
                })
                .collect();
            let mut query = obj! { "period" => p.period.as_str() };
            if let Some(a) = p.agent { query.set("agent", a); }
            return Ok(self.usage.query_with_quotas(&query, &agents));
        }
        if method == "bridge/usageBudget" {
            let p: crate::protocol::UsageBudgetParams = crate::protocol::from_value(&params).map_err(|e| RpcError::new(-32602, e))?;
            let res = self
                .usage
                .set_quota_budget(&p.key, p.mode, p.usd, rt::now_ms())
                .map_err(|e| RpcError::new(-32602, e))?;
            self.broadcast(&crate::protocol::push("usage_changed", &crate::protocol::UsageChangedPush {}));
            return Ok(crate::protocol::to_value(&res));
        }
        if method.starts_with("team/") { return self.team.handle(method, &params); }
        if method.starts_with("projects/") { return self.projects.handle(method, &params); }
        // a conversation read (on screen, or marked read) or marked unread on one device: the others follow at once
        if method == "bridge/read" {
            let p: ReadParams = protocol::from_value(&params).map_err(|e| RpcError::new(-32602, e))?;
            if p.session_id.is_empty() { return Err(RpcError::new(-32602, "sessionId required")); }
            let read = Reads::wire(&p.session_id, self.reads.set(&p.session_id, p.unread == Some(true)));
            self.broadcast(&protocol::push("read", &read));
            return Ok(protocol::to_value(&read));
        }
        let agent = params.get("agent").clone();
        let mut rest = if params.is_object() { params.clone() } else { Value::object() };
        rest.remove("agent");
        if method == "session/list" && !agent.truthy() { return Ok(protocol::to_value(&self.list_all(client, &rest, 0))); }
        // request keys carry their hub ("claude:r3"), like replies
        if method == "bridge/noticed" {
            let key = if rest.get("key").is_null() { String::new() } else { rest.get("key").to_js_string() };
            let hub = self.hubs.get(key.split(':').next().unwrap_or(""))
                .or_else(|| if agent.truthy() { self.hubs.get(&agent.to_js_string()) } else { None })
                .unwrap_or_else(|| self.default_hub()).clone();
            return hub.handle_call(client, method, rest);
        }
        let hub = self.hub_for(&params)?;
        let mut r = hub.handle_call(client, method, rest.clone())?;
        let mut owner = self.owner.lock().unwrap();
        if (method == "session/new" || method == "bridge/fork") && r.get("sessionId").truthy() { owner.insert(r.get("sessionId").to_js_string(), hub.id.clone()); }
        if method == "bridge/undo" && r.get("newSessionId").truthy() { owner.insert(r.get("newSessionId").to_js_string(), hub.id.clone()); }
        if method == "session/list" {
            for s in r.get("sessions").items() { owner.insert(s.get("sessionId").to_js_string(), hub.id.clone()); }
            drop(owner);
            if let Some(list) = r.get_mut("sessions") { self.team.mark(list); self.projects.mark(list); self.reads.mark(list); self.workspace_peers.mark_sessions(list); }
            return Ok(r);
        }
        if (method == "bridge/attach" || method == "session/load") && rest.get("sessionId").truthy() { owner.insert(rest.get("sessionId").to_js_string(), hub.id.clone()); }
        Ok(r)
    }

    /// Merged session list across agents (newest first); an agent that is down just reports an error. timeout_ms: an
    /// agent that has not answered by then is left out (0: however long it takes).
    pub fn list_all(&self, client: Option<&ClientRef>, params: &Value, timeout_ms: u64) -> SessionList {
        let asks: Vec<(String, Result<rt::Deferred<RpcResult>, String>)> = self.order.iter().map(|id| {
            let h = self.hubs[id].clone();
            if h.agent_state() != "ready" {
                return (id.clone(), Err(h.agent_state().to_string()));
            }
            let (c, p) = (client.cloned(), params.clone());
            (id.clone(), Ok(rt::background("list", move || h.handle_call(c.as_ref(), "session/list", p))))
        }).collect();
        let mut sessions: Vec<Value> = Vec::new();
        let mut failed: Vec<String> = Vec::new();
        for (id, ask) in asks {
            let r = match ask {
                Err(e) => Err(e),
                Ok(d) => {
                    let got = if timeout_ms > 0 { d.wait_timeout(timeout_ms) } else { Some(d.wait()) };
                    match got { None => Err("timed out".to_string()), Some(r) => r.map_err(|e| e.message) }
                }
            };
            match r {
                Err(e) => { (self.log)(format!("session/list: {} left out ({})", id, e)); failed.push(id); }
                Ok(r) => {
                    let mut owner = self.owner.lock().unwrap();
                    for s in r.get("sessions").items() { owner.insert(s.get("sessionId").to_js_string(), id.clone()); sessions.push(s.clone()); }
                }
            }
        }
        let at = |s: &Value| if s.get("updatedAt").is_null() { String::new() } else { s.get("updatedAt").to_js_string() };
        sessions.sort_by(|a, b| at(b).cmp(&at(a)));
        let mut list = Value::Array(sessions);
        self.team.mark(&mut list);
        self.projects.mark(&mut list);
        self.reads.mark(&mut list);
        self.workspace_peers.mark_sessions(&mut list);
        let sessions = list.items().iter().filter_map(|s| {
            let e = list::session_entry(s);
            if e.is_none() { (self.log)(format!("session/list: an item without a sessionId left out: {}", s.to_json())); }
            e
        }).collect();
        SessionList { sessions, failed }
    }

    pub fn stop(&self) {
        for t in self.timers.lock().unwrap().drain(..) { rt::clear_timer(t); }
        if let Some(t) = self.sync.lock().unwrap().soon.take() { rt::clear_timer(t); }
        self.team.stop();
        self.projects.stop();
        for id in &self.order { self.hubs[id].stop(); }
    }

    /// Whether any hub still has an agent child running (used during shutdown to let SIGKILL escalation finish).
    pub fn any_agent_alive(&self) -> bool {
        self.order.iter().any(|id| self.hubs[id].has_live_agent())
    }
}

impl Front for Router {
    fn add_client(&self, c: &ClientRef) {
        self.clients.add(c);
        for id in &self.order { self.hubs[id].attach_client(c); }
        c.send(crate::hub::ready_msg(&self.info(), self.pending_items()));
    }

    fn remove_client(&self, c: &ClientRef) {
        self.clients.remove(c);
        if self.clients.is_empty() { self.sync.lock().unwrap().synced = None; }
        for id in &self.order { self.hubs[id].remove_client(c); }
        if self.workspace_peers.on_disconnect(c.id) {
            self.broadcast(&self.workspace_peers.push_frame());
        }
        // the Mac went away (closed, asleep, its socket timed out)
        self.desk_changed();
    }

    fn reply(&self, c: &ClientRef, key: &str, result: Value, error: Value) -> RpcResult {
        let hub = self.hubs.get(key.split(':').next().unwrap_or("")).unwrap_or_else(|| self.default_hub());
        hub.reply(Some(c), key, result, error)
    }

    fn handle_call(&self, c: &ClientRef, method: &str, params: Value) -> RpcResult { self.call(Some(c), method, params) }

    /// Tell every client when that changes ({op: 'desk', attended}); `ready` carries it as `desk`.
    fn desk_changed(&self) {
        let now = self.desk_attended();
        {
            let mut s = self.sync.lock().unwrap();
            if now == s.last_desk { return; }
            s.last_desk = now;
        }
        self.broadcast(&protocol::push("desk", &DeskPush { attended: now }));
    }

    fn workspace_announce(&self, c: &ClientRef, frame: crate::protocol::WorkspaceAnnounceFrame) {
        let peer_id = frame.peer_id.clone();
        let enabled = frame.enabled;
        if self.workspace_peers.announce(c, frame) {
            (self.log)(format!("workspace peer '{}' {}", peer_id, if enabled { "online" } else { "offline" }));
            self.broadcast(&self.workspace_peers.push_frame());
        }
        if enabled && self.workspace_peers.can_prove() && !self.workspace_peers.is_own(peer_id.trim()) {
            let (peers, log, id) = (self.workspace_peers.clone(), self.log.clone(), peer_id.trim().to_string());
            rt::spawn("same-computer", move || if peers.prove(&id) { log(format!("workspace peer '{}' is on this computer", id)); });
        }
    }

    fn workspace_response(&self, c: &ClientRef, frame: crate::protocol::WorkspaceResponseFrame) {
        self.workspace_peers.on_response(c.id, frame);
    }

    fn health(&self) -> Map {
        let mut m = Map::new();
        m.insert("agent", self.default_hub().agent_state());
        m.insert("agents", self.order.iter().map(|id| obj! { "id" => id.as_str(), "state" => self.hubs[id].agent_state() }).collect::<Vec<_>>());
        m
    }
}

pub mod list;
pub mod reads;

#[cfg(test)]
mod tests;
