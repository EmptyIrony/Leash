//! Projects: a long-running coordinator conversation the user talks to, and the tasks it hands out, each a conversation of
//! its own that works in parallel (in the project's folder, or in a git worktree). The bridge holds the truth: which
//! conversation is what, where each task stands, what it produced. Tasks' news goes back to the coordinator as short
//! prompts from the bridge (wakes.rs), so nobody has to sit there and ask. The board goes to every client as
//! {op: 'projects', board} whenever something visible changed.
//!
//! - state.rs: what is kept (projects.json, each project's notes and reports), and reading it back
//! - view.rs: the board and its parts as the apps get them (protocol/projects.rs), pushes, session marks
//! - calls.rs: the apps' projects/* calls
//! - coordinator.rs: the coordinator's conversation: starting it, a fresh one, what it is told
//! - tools.rs: the coordinator's MCP tools (ext/project.rs serves them)
//! - tasks.rs: starting a task, prompts into it, stopping, marks
//! - turns.rs: what the hubs report: turns, requests, an agent's exit; where that leaves a task
//! - outputs.rs: files, commits and so on, read off a turn
//! - approve.rs: the tasks follow the coordinator's approve-all (Turbo, Bypass permissions, Full access)
//! - worktree.rs: git worktrees on the agent's computer (bridge/remote/helper.mjs)
//! - handoff.rs: a task to another agent (with handoff/)
//! - own.rs: an agent in a container gets a project on this computer through the Leash app here
//! - wakes.rs: news to the coordinator, and when a round is through
//! - words.rs: what the agents are told
//!
//! The state sits behind one mutex that is never held across a call into a hub that can block or end a turn (those run on
//! threads of their own). Reading a hub (is it busy, what waits) under it is fine: hubs call listeners with nothing held.

mod approve;
mod calls;
mod coordinator;
mod handoff;
mod outputs;
mod own;
mod state;
mod tasks;
mod tools;
mod turns;
mod view;
mod wakes;
mod words;
mod worktree;
#[cfg(test)]
mod tests;

pub use tools::TOOLS;
pub use view::Place;
use crate::acp::{RpcError, RpcResult};
use crate::client::{Client, ClientRef};
use crate::handoff::words::{key, PROJECT_CLIENT};
use crate::handoff::{ready_hub, Asker, Places, NOTE_TIMEOUT_MS};
use crate::hub::{Hub, HubEvent, LogFn};
use crate::json::Value;
use crate::protocol::{self, CallFailure, ProjectReport, ProjectWaitReason, ProjectsBoard};
use crate::rt::{self, TimerId};
use state::{ProjRec, TaskRec};
use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard, Weak};

/// The bridge's own MCP server in coordinators' conversations.
pub const PROJECT_SERVER: &str = "project";
/// Tasks of one project at work at once.
pub const MAX_WORKING: usize = 8;
/// Prompts with news in a row before they wait for the user.
pub const WAKE_LIMIT: u64 = 12;

pub type BroadcastFn = Arc<dyn Fn(Value) + Send + Sync>;

/// How long things wait (tests make them short).
#[derive(Clone, Copy)]
pub struct Timing {
    /// changes this close together are one push
    pub push_ms: u64,
    pub save_ms: u64,
    /// how often running turns are read for their progress
    pub step_ms: u64,
    /// news this close together is one prompt
    pub wake_ms: u64,
    /// how long an agent may take over a handoff note
    pub note_ms: u64,
}
impl Default for Timing { fn default() -> Self { Timing { push_ms: 300, save_ms: 200, step_ms: 1500, wake_ms: 2500, note_ms: NOTE_TIMEOUT_MS } } }

/// Something the user should hear of when they are not looking (notify/ words and sends it).
#[derive(Clone, Debug, PartialEq)]
pub enum Notice {
    /// a task waits for them, other than on a request (those are the hub's Attention)
    Waiting { agent_label: String, project_id: String, project: String, task_id: String, title: String, reason: ProjectWaitReason, detail: Option<String>, at: u64 },
    /// no task is at work any more
    Through { project_id: String, project: String, ready: u64, total: u64, at: u64 },
}
pub type NoticeFn = Arc<dyn Fn(Notice) + Send + Sync>;

pub struct ProjectsOptions {
    pub hubs: Vec<Hub>,
    /// ~/.leash: projects.json and projects/<id>/ live there (None: memory only)
    pub dir: Option<String>,
    pub log: LogFn,
    pub broadcast: BroadcastFn,
    pub places: Places,
    pub timing: Timing,
    pub workspace_peers: Option<Arc<crate::workspace::WorkspacePeers>>,
}

impl ProjectsOptions {
    pub fn new(hubs: Vec<Hub>) -> Self { ProjectsOptions { hubs, dir: None, log: Arc::new(|_| {}), broadcast: Arc::new(|_| {}), places: Places::default(), timing: Timing::default(), workspace_peers: None } }
}

pub struct St {
    /// oldest first
    projects: Vec<ProjRec>,
    /// projects.json's entries that could not be read, written back as they were
    unread: Vec<Value>,
    /// marks the prompts this bridge writes (hub/projectnotes.rs)
    key: String,
    /// "agent sessionId" -> its project, and its task (None: the coordinator's), earlier conversations too
    by_session: HashMap<String, (String, Option<String>)>,
    /// reports, when there is no folder to keep them in
    reports: HashMap<String, ProjectReport>,
    /// the board as last sent
    sent: Option<ProjectsBoard>,
    push_timer: Option<TimerId>,
    save_timer: Option<TimerId>,
    step_timer: Option<TimerId>,
}

impl St {
    fn project(&self, id: &str) -> Option<&ProjRec> { self.projects.iter().find(|p| p.id == id) }
    fn project_mut(&mut self, id: &str) -> Option<&mut ProjRec> { self.projects.iter_mut().find(|p| p.id == id) }
    fn task_mut(&mut self, pid: &str, tid: &str) -> Option<&mut TaskRec> { self.project_mut(pid)?.task_mut(tid) }
}

pub struct ProjectsCore {
    hubs: HashMap<String, Hub>,
    order: Vec<String>,
    dir: Option<String>,
    log_fn: LogFn,
    broadcast: BroadcastFn,
    places: Places,
    timing: Timing,
    workspace_peers: Option<Arc<crate::workspace::WorkspacePeers>>,
    /// the stand-in client the bridge's own prompts go out as
    client: ClientRef,
    asker: Asker,
    notices: Mutex<Option<NoticeFn>>,
    st: Mutex<St>,
    /// one projects.json write at a time; one git command at a time per computer (`None` = local bridge, `Some(peer_id)` = desktop peer)
    saving: Mutex<()>,
    git_locks: Mutex<HashMap<Option<String>, Arc<Mutex<()>>>>,
    #[cfg(test)]
    before_prompt: Mutex<Option<Arc<dyn Fn(&str) -> Box<dyn Send> + Send + Sync>>>,
}

#[derive(Clone)]
pub struct Projects(Arc<ProjectsCore>);
impl std::ops::Deref for Projects { type Target = ProjectsCore; fn deref(&self) -> &ProjectsCore { &self.0 } }

/// Projects that it does not keep alive (what the "project" extension holds: the hubs hold that).
#[derive(Clone, Default)]
pub struct WeakProjects(Weak<ProjectsCore>);
impl WeakProjects { pub fn upgrade(&self) -> Option<Projects> { self.0.upgrade().map(Projects) } }

type Guard<'a> = MutexGuard<'a, St>;

/// A call's params as their protocol type (strict: a missing or mistyped field is -32602).
fn params<T: serde::de::DeserializeOwned>(p: &Value) -> RpcResult<T> { protocol::from_value(p).map_err(|e| RpcError::new(-32602, e)) }

fn no_project(id: &str) -> RpcError { RpcError::of(-32052, CallFailure::NoProject, format!("no project {}", id)) }
fn no_task(id: &str) -> RpcError { RpcError::of(-32054, CallFailure::NoTask, format!("no task {}", id)) }
fn busy(why: &str) -> RpcError { RpcError::of(-32057, CallFailure::TaskBusy, why) }
fn moving() -> RpcError { busy("the task is being started, handed on or merged; wait for that") }

impl Projects {
    pub fn new(o: ProjectsOptions) -> Projects {
        let client = Client::internal(PROJECT_CLIENT);
        let workspace_peers = o.workspace_peers.or_else(|| o.hubs.iter().find_map(|h| h.workspace_peers.clone()));
        let p = Projects(Arc::new(ProjectsCore {
            hubs: o.hubs.iter().map(|h| (h.id.clone(), h.clone())).collect(), order: o.hubs.iter().map(|h| h.id.clone()).collect(),
            dir: o.dir, log_fn: o.log, broadcast: o.broadcast, places: o.places, timing: o.timing, workspace_peers, asker: Asker::new(client.clone()), client,
            notices: Mutex::new(None),
            st: Mutex::new(St { projects: vec![], unread: vec![], key: crate::crypto::random_hex(6), by_session: HashMap::new(), reports: HashMap::new(), sent: None, push_timer: None, save_timer: None, step_timer: None }),
            saving: Mutex::new(()), git_locks: Mutex::new(HashMap::new()),
            #[cfg(test)]
            before_prompt: Mutex::new(None),
        }));
        p.load();
        p.introduce();
        for h in o.hubs {
            let (w, hub) = (p.downgrade(), h.clone());
            h.on(Arc::new(move |e: &HubEvent| if let Some(p) = w.upgrade() { p.on_event(&hub, e); }));
            let (w, agent) = (p.downgrade(), h.id.clone());
            h.set_project_prompt(Arc::new(move |sid: &str| w.upgrade()?.prompt_addition(&agent, sid)));
            // the hub holds this: no strong hub in it
            let (w, agent) = (p.downgrade(), h.id.clone());
            h.set_project_loaded(Arc::new(move |sid: &str| {
                let Some(p) = w.upgrade() else { return };
                if let Some(h) = p.hubs.get(&agent) { p.conversation_up(h, sid); }
            }));
        }
        let ids: Vec<String> = p.lock().projects.iter().map(|x| x.id.clone()).collect();
        for id in ids { p.wake_soon(&mut p.lock(), &id); }
        p
    }

    /// The hubs learn which conversations are projects', and coordinators' get their tools when they load.
    fn introduce(&self) {
        let st = self.lock();
        for h in self.hubs.values() { h.set_project_key(&st.key); }
        for (k, (pid, tid)) in &st.by_session {
            let Some((h, sid)) = k.split_once(' ').and_then(|(a, sid)| Some((self.hubs.get(a)?, sid))) else { continue };
            let proj = st.project(pid);
            let current = tid.is_none() && proj.is_some_and(|p| p.coordinator.session_id.as_deref() == Some(sid));
            let active = current && proj.is_some_and(|p| !p.archived());
            h.mark_project(sid, active.then_some(pid.as_str()));
            if current {
                if let Some(p) = proj { self.grant_coordinator(h, p, sid); }
            }
        }
    }

    pub(super) fn grant_coordinator(&self, h: &Hub, p: &ProjRec, sid: &str) {
        let Some(e) = h.extensions.as_ref() else { return };
        let mut b = obj! { "project" => p.id.as_str() };
        if let Some(n) = &p.coordinator.prompt_notes { b.set("notes", n.as_str()); }
        if let Some(r) = p.coordinator.prompt_notes_revision { b.set("notesRevision", r); }
        e.grant(&h.id, sid, PROJECT_SERVER, b);
    }

    pub fn downgrade(&self) -> WeakProjects { WeakProjects(Arc::downgrade(&self.0)) }
    pub fn on_notice(&self, f: NoticeFn) { *self.notices.lock().unwrap() = Some(f); }
    #[cfg(test)]
    pub(super) fn set_before_prompt(&self, f: Option<Arc<dyn Fn(&str) -> Box<dyn Send> + Send + Sync>>) { *self.before_prompt.lock().unwrap() = f; }
    #[cfg(test)]
    pub(super) fn run_before_prompt(&self, sid: &str) -> Option<Box<dyn Send>> {
        let f = self.before_prompt.lock().unwrap().clone();
        f.map(|f| f(sid))
    }
    fn lock(&self) -> Guard<'_> { self.st.lock().unwrap() }
    fn log(&self, s: impl Into<String>) { (self.log_fn)(s.into()) }
    fn label(&self, agent: &str) -> String { self.hubs.get(agent).map(|h| h.label.clone()).unwrap_or_else(|| agent.to_string()) }
    fn hub(&self, id: &str) -> RpcResult<Hub> { ready_hub(&self.hubs, id) }

    fn notice(&self, n: Notice) {
        let f = self.notices.lock().unwrap().clone();
        // it may look things up here: not under the caller's lock
        if let Some(f) = f { rt::spawn("project-notice", move || f(n)); }
    }

    pub fn stop(&self) {
        {
            let mut st = self.lock();
            let timers = [st.push_timer.take(), st.step_timer.take()];
            for t in timers.into_iter().flatten().chain(st.projects.iter_mut().filter_map(|p| p.wake_timer.take())) { rt::clear_timer(t); }
        }
        self.save_now();
    }

    fn index(st: &mut St, p: &ProjRec) {
        let c = &p.coordinator;
        let mut add = |agent: &str, sid: &str, tid: Option<&str>| { st.by_session.insert(key(agent, sid), (p.id.clone(), tid.map(String::from))); };
        for e in &c.earlier { add(&e.agent, &e.session_id, None); }
        if let Some(sid) = &c.session_id { add(&p.agent, sid, None); }
        for t in &p.tasks {
            for e in &t.task.earlier { add(&e.agent, &e.session_id, Some(t.id())); }
            if let Some(sid) = &t.task.session_id { add(&t.task.agent, sid, Some(t.id())); }
        }
    }

    /// A conversation just made: from here on it is this project's.
    fn adopt(&self, st: &mut St, h: &Hub, sid: &str, pid: &str, tid: Option<&str>) {
        st.by_session.insert(key(&h.id, sid), (pid.to_string(), tid.map(String::from)));
        let active = tid.is_none() && st.project(pid).is_some_and(|p| !p.archived());
        h.mark_project(sid, active.then_some(pid));
        h.unwatch(sid, &self.client);
    }

    // ------------------------------------------------------------------ lookups

    /// A project that is not archived.
    fn open<'a>(&self, st: &'a mut St, pid: &str) -> RpcResult<&'a mut ProjRec> {
        let p = st.project_mut(pid).ok_or_else(|| no_project(pid))?;
        if p.archived() { return Err(RpcError::of(-32053, CallFailure::ProjectArchived, format!("project {} is archived", pid))); }
        Ok(p)
    }
}
