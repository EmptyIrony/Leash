//! Threads: one piece of work that agents pass between them, for the app's Team board (team.mjs). A thread remembers
//! each agent's conversation in it and who holds it now; handing it over asks the holder for a handoff note and gives
//! that to the other agent. Schedules start threads on their own at a time of day. Agents pass a thread on themselves
//! with the bridge's own "team" MCP tools (hand_over, finish); after autoLimit automatic hand-overs in a row the next
//! one waits for the user. The board goes to every client as {op: 'team', board} whenever it changes.
//!
//! Standing instructions: text you write per agent in the Team settings, which goes with the work every time a thread
//! reaches that agent (the prompt that starts a thread, every hand-over to it), as your words. They are how an agent
//! learns what you allowed it once and for all (say, to merge what it approved); a reviewer that checks an agent's
//! actions against what the user asked (Codex's auto review) counts only the user's own messages, not system prompts.
//!
//! - util.rs: days and times, clipping, a turn's summary, the words agents are given
//! - view.rs: threads and schedules as the apps get them (protocol/team.rs), from what is kept
//! - calls.rs: team/* calls, start, send, done
//! - schedules.rs: schedules and their runs
//! - handover.rs: hand-overs the user asks for, giving a thread to an agent, failures, folders
//! - auto.rs: the team tools, and hand-overs the agents ask for
//! - ask.rs: prompts into a thread's conversations, a turn's end
//!
//! What hand-overs share with the projects' tasks (the handoff-note question, folders on other computers) is in handoff/.
//!
//! Threads and schedules are kept as JSON objects, as team.json has them. The state sits behind one mutex that is never
//! held across a call into a hub that can block or end a turn (those run on threads of their own).

pub mod util;
mod view;
mod calls;
mod schedules;
mod handover;
mod auto;
mod ask;
#[cfg(test)]
mod tests;

use crate::acp::{RpcError, RpcResult};
use crate::client::{Client, ClientRef};
use crate::handoff::{Asker, Places};
use crate::hub::state::OMap;
use crate::hub::{Hub, HubEvent, LogFn};
use crate::json::{self, Value};
use crate::protocol::{self, CallFailure, CallProblem, BoardMember, BoardSnapshot, BoardThread, Count, TeamPush, TeamThreadResult};
use crate::rt::{self, TimerId};
use crate::text::js_trim;
use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex, MutexGuard, Weak};
pub use crate::handoff::NOTE_TIMEOUT_MS;
pub use util::{team_hint_bare, TEAM_CLIENT, TEAM_SERVER, TEAM_HINT};
use util::*;

const MAX_ENTRIES: usize = 200;
/// how long a turn change waits before the board goes out (a turn handing straight to a queued one is one change)
const BUSY_PUSH_MS: u64 = 300;
/// Done threads count on the board for the day they were done; they are dropped after a week.
const KEEP_DONE_MS: u64 = 7 * 24 * 3600 * 1000;
pub const SCHEDULE_TICK_MS: u64 = 30 * 1000;
pub const SCHEDULE_RETRY_MS: u64 = 5 * 60 * 1000;
/// Automatic hand-overs in a row before the next one waits for your approval.
pub const AUTO_LIMIT: i64 = 6;

pub type BroadcastFn = Arc<dyn Fn(Value) + Send + Sync>;
pub type NowFn = Arc<dyn Fn() -> u64 + Send + Sync>;

pub struct TeamOptions {
    /// the hubs, in the order the board lists them
    pub hubs: Vec<Hub>,
    /// where threads are kept (None: memory only)
    pub file: Option<String>,
    pub log: LogFn,
    pub broadcast: BroadcastFn,
    pub note_timeout_ms: u64,
    /// the clock schedules go by (tests set their own)
    pub now: NowFn,
    pub schedule_tick_ms: u64,
    /// folders that are the same project on different agents' computers (kept in this file)
    pub places: Places,
}

impl TeamOptions {
    pub fn new(hubs: Vec<Hub>) -> Self {
        TeamOptions { hubs, file: None, log: Arc::new(|_| {}), broadcast: Arc::new(|_| {}), note_timeout_ms: NOTE_TIMEOUT_MS, now: Arc::new(rt::now_ms), schedule_tick_ms: SCHEDULE_TICK_MS, places: Places::default() }
    }
}

pub struct TeamState {
    pub auto_limit: i64,
    /// agentId -> your standing instructions for it (see the top of this file)
    pub standing: Value,
    pub threads: OMap<Value>,
    pub schedules: OMap<Value>,
    /// schedules whose run is starting right now
    pub firing: HashSet<String>,
    /// "agentId sessionId" -> threadId
    pub by_session: HashMap<String, String>,
    /// threadId -> pictures and files that go with your hand-over, given after the note
    pub carry: HashMap<String, Vec<Value>>,
    last_busy: String,
    busy_timer: Option<TimerId>,
    save_timer: Option<TimerId>,
}

pub struct TeamCore {
    pub hubs: HashMap<String, Hub>,
    pub order: Vec<String>,
    file: Option<String>,
    log_fn: LogFn,
    broadcast: BroadcastFn,
    note_timeout_ms: u64,
    now: NowFn,
    /// the stand-in client the bridge's own prompts go out as
    pub client: ClientRef,
    st: Mutex<TeamState>,
    /// conversations the bridge is asking for a handoff note
    asker: Asker,
    places: Places,
    timers: Mutex<Vec<TimerId>>,
}

#[derive(Clone)]
pub struct Team(Arc<TeamCore>);

impl std::ops::Deref for Team { type Target = TeamCore; fn deref(&self) -> &TeamCore { &self.0 } }

/// A Team that does not keep it alive (what the bridge's own "team" extension holds: the hubs hold that).
#[derive(Clone, Default)]
pub struct WeakTeam(Weak<TeamCore>);
impl WeakTeam { pub fn upgrade(&self) -> Option<Team> { self.0.upgrade().map(Team) } }
impl Team { pub fn downgrade(&self) -> WeakTeam { WeakTeam(Arc::downgrade(&self.0)) } }

pub type St<'a> = MutexGuard<'a, TeamState>;

/// A call's params as their protocol type (strict: a missing or mistyped field is -32602).
pub(crate) fn params<T: serde::de::DeserializeOwned>(p: &Value) -> RpcResult<T> { protocol::from_value(p).map_err(|e| RpcError::new(-32602, e)) }

/// A thread's string field ("" when it has none).
pub(crate) fn s<'a>(t: &'a Value, k: &str) -> &'a str { t.get(k).str_or_empty() }
fn opt(t: &Value, k: &str) -> Option<String> { t.get(k).as_str().map(String::from) }

impl Team {
    pub fn new(o: TeamOptions) -> Team {
        let order: Vec<String> = o.hubs.iter().map(|h| h.id.clone()).collect();
        let hubs: HashMap<String, Hub> = o.hubs.iter().map(|h| (h.id.clone(), h.clone())).collect();
        let client = Client::internal(TEAM_CLIENT);
        let team = Team(Arc::new(TeamCore {
            hubs, order, file: o.file, log_fn: o.log, broadcast: o.broadcast, note_timeout_ms: o.note_timeout_ms, now: o.now,
            asker: Asker::new(client.clone()), client, places: o.places,
            st: Mutex::new(TeamState {
                auto_limit: AUTO_LIMIT, standing: Value::object(), threads: OMap::default(), schedules: OMap::default(), firing: HashSet::new(),
                by_session: HashMap::new(), carry: HashMap::new(), last_busy: String::new(), busy_timer: None, save_timer: None,
            }),
            timers: Mutex::new(Vec::new()),
        }));
        team.load();
        let w = team.weak();
        team.places.kept_by(move || if let Some(t) = Team::upgrade(&w) { let mut st = t.lock(); t.save(&mut st); });
        // conversations of threads from before the team tools: they get them the next time they load
        let grants: Vec<(String, String)> = {
            let st = team.lock();
            st.threads.values().flat_map(|t| t.get("sessions").as_object().map(|m| m.iter().map(|(a, s)| (a.clone(), s.to_js_string())).collect::<Vec<_>>()).unwrap_or_default()).collect()
        };
        for (a, sid) in grants { team.grant(&a, &sid); }
        for h in o.hubs {
            let w = team.weak();
            let hub = h.clone();
            h.on(Arc::new(move |e| {
                let Some(t) = Team::upgrade(&w) else { return };
                match e {
                    HubEvent::TurnEnd(v) => t.on_turn_end(&hub, v),
                    // a turn starting or ending anywhere changes who is working
                    HubEvent::Turn(_) => t.busy_changed(),
                    _ => {}
                }
            }));
        }
        if o.schedule_tick_ms > 0 {
            let w = team.weak();
            let id = rt::set_interval(o.schedule_tick_ms, move || { if let Some(t) = Team::upgrade(&w) { t.tick(); } });
            team.timers.lock().unwrap().push(id);
        }
        team
    }

    pub(crate) fn weak(&self) -> Weak<TeamCore> { Arc::downgrade(&self.0) }
    pub(crate) fn upgrade(w: &Weak<TeamCore>) -> Option<Team> { w.upgrade().map(Team) }

    pub fn stop(&self) {
        for id in self.timers.lock().unwrap().drain(..) { rt::clear_timer(id); }
        if let Some(id) = self.lock().busy_timer.take() { rt::clear_timer(id); }
        self.save_now();
    }

    pub fn lock(&self) -> St<'_> { self.st.lock().unwrap() }
    pub fn log(&self, s: impl Into<String>) { (self.log_fn)(s.into()) }
    pub fn now(&self) -> u64 { (self.now)() }
    pub fn auto_limit(&self) -> i64 { self.lock().auto_limit }

    // ------------------------------------------------------------------ state

    fn load(&self) {
        let Some(file) = &self.file else { return };
        let Ok(text) = std::fs::read_to_string(file) else { return };
        let Ok(data) = json::parse(&text) else { return };
        let mut st = self.lock();
        self.places.set(data.get("places").items().to_vec());
        if let Some(l) = data.at(&["settings", "autoLimit"]).as_f64() { if l >= 0.0 && l.fract() == 0.0 { st.auto_limit = l as i64; } }
        if let Some(m) = data.at(&["settings", "standing"]).as_object() {
            for (id, text) in m.iter() { if let Some(text) = text.as_str().filter(|t| !js_trim(t).is_empty()) { st.standing.set(id.clone(), clip_str(text, MAX_STANDING)); } }
        }
        for s in data.get("schedules").items() { if s.get("id").truthy() { st.schedules.insert(s.get("id").to_js_string(), s.clone()); } }
        for t in data.get("threads").items() {
            let mut t = t.clone();
            let id = t.get("id").to_js_string();
            // a hand-over the last run was in the middle of did not finish: the thread stays with the agent it came from
            if t.get("handoff").truthy() {
                let why = format!("The bridge restarted while {} was writing its handoff note.", self.label(t.at(&["handoff", "from"]).str_or_empty()));
                st.carry.remove(&id);
                self.fail_thread(&mut t, &why, true);
            }
            // a hand-over asked for in a turn the restart cut off: that turn never ended
            t.remove("next");
            Self::index(&mut st, &t);
            st.threads.insert(id, t);
        }
    }

    fn save(&self, st: &mut TeamState) {
        if self.file.is_none() { return; }
        if let Some(id) = st.save_timer.take() { rt::clear_timer(id); }
        let w = self.weak();
        st.save_timer = Some(rt::set_timeout(200, move || { if let Some(t) = Team::upgrade(&w) { t.save_now(); } }));
    }

    pub fn save_now(&self) {
        let Some(file) = &self.file else { return };
        let mut st = self.lock();
        if let Some(id) = st.save_timer.take() { rt::clear_timer(id); }
        let now = rt::now_ms();
        let old: Vec<String> = st.threads.iter().filter(|(_, t)| t.get("doneAt").as_u64().is_some_and(|d| t.get("doneAt").truthy() && now.saturating_sub(d) > KEEP_DONE_MS)).map(|(k, _)| k.clone()).collect();
        for id in old {
            let Some(t) = st.threads.remove(&id) else { continue };
            for k in Self::keys_of(&t) { st.by_session.remove(&k); }
        }
        let data = obj! {
            "version" => 1, "settings" => obj! { "autoLimit" => st.auto_limit, "standing" => st.standing.clone() }, "places" => self.places.all(),
            "schedules" => st.schedules.values().cloned().collect::<Vec<_>>(), "threads" => st.threads.values().cloned().collect::<Vec<_>>(),
        };
        drop(st);
        let r = (|| -> std::io::Result<()> {
            if let Some(dir) = std::path::Path::new(file).parent() { std::fs::create_dir_all(dir)?; }
            let tmp = format!("{}.tmp", file);
            std::fs::write(&tmp, data.to_json())?;
            std::fs::rename(&tmp, file)
        })();
        if let Err(e) = r { self.log(format!("team: cannot save threads: {}", e)); }
    }

    /// "agent sessionId" keys of a thread's conversations, current and earlier.
    fn keys_of(t: &Value) -> Vec<String> {
        let mut ks: Vec<String> = t.get("sessions").as_object().map(|m| m.iter().map(|(a, s)| key(a, &s.to_js_string())).collect()).unwrap_or_default();
        ks.extend(t.get("retired").items().iter().map(|r| key(r.get("agent").str_or_empty(), &r.get("sessionId").to_js_string())));
        ks
    }

    fn index(st: &mut TeamState, t: &Value) {
        let id = t.get("id").to_js_string();
        for k in Self::keys_of(t) { st.by_session.insert(k, id.clone()); }
    }

    /// A thread changed (or only the board did): it is saved, and the board goes out.
    pub(crate) fn changed(&self, st: &mut TeamState, tid: Option<&str>) {
        if let Some(t) = tid.and_then(|id| st.threads.get_mut(id)) { t.set("updatedAt", rt::now_ms()); }
        self.save(st);
        let b = self.board_of(st);
        st.last_busy = busy_of(&b);
        (self.broadcast)(protocol::push("team", &TeamPush { board: b }));
    }

    /// Pushes the board when an agent starts or stops working (a short wait folds the burst of a turn handing straight
    /// to a queued one).
    fn busy_changed(&self) {
        let mut st = self.lock();
        if st.busy_timer.is_some() { return; }
        let w = self.weak();
        st.busy_timer = Some(rt::set_timeout(BUSY_PUSH_MS, move || {
            let Some(t) = Team::upgrade(&w) else { return };
            let mut st = t.lock();
            st.busy_timer = None;
            let b = t.board_of(&st);
            let busy = busy_of(&b);
            if busy == st.last_busy { return; }
            st.last_busy = busy;
            (t.broadcast)(protocol::push("team", &TeamPush { board: b }));
        }));
    }

    pub(crate) fn label(&self, agent: &str) -> String { self.hubs.get(agent).map(|h| h.label.clone()).unwrap_or_else(|| agent.to_string()) }
    pub(crate) fn remote(&self, agent: &str) -> bool { self.hubs.get(agent).is_some_and(|h| h.remote) }

    pub(crate) fn entry(t: &mut Value, kind: &str, fields: Value) {
        let mut e = obj! { "id" => crate::crypto::random_hex(5), "at" => rt::now_ms(), "kind" => kind };
        if let Some(m) = fields.as_object() { e.obj_mut().extend(m); }
        let Some(es) = t.get_mut("entries").and_then(Value::as_array_mut) else { t.set("entries", vec![e]); return };
        es.push(e);
        if es.len() > MAX_ENTRIES { let n = es.len() - MAX_ENTRIES; es.drain(..n); }
    }

    // ------------------------------------------------------------------ board

    /// Everything a client draws the board from (`ready`'s `team`, `team/board`).
    pub fn board(&self) -> Value { protocol::to_value(&self.board_wire()) }
    pub fn board_wire(&self) -> BoardSnapshot { let st = self.lock(); self.board_of(&st) }

    fn board_of(&self, st: &TeamState) -> BoardSnapshot {
        let day = crate::localtime::day_start(rt::now_ms());
        let members: Vec<BoardMember> = self.order.iter().map(|id| {
            let h = &self.hubs[id];
            BoardMember { id: id.clone(), label: h.label.clone(), ready: h.agent_state() == "ready", remote: h.remote, home: h.home.clone(), working: h.any_running() }
        }).collect();
        let done_at = |t: &Value| t.get("doneAt").as_u64().filter(|_| t.get("doneAt").truthy());
        let threads: Vec<BoardThread> = st.threads.values().filter(|t| done_at(t).is_none()).map(|t| self.view(t)).collect();
        // done today: counted, and listed so a thread marked done by mistake can be reopened
        let done: Vec<BoardThread> = st.threads.values().filter(|t| done_at(t).is_some_and(|d| d >= day)).map(|t| self.view(t)).collect();
        let now = self.now();
        BoardSnapshot {
            members, threads, done_today: done.len() as Count, done,
            schedules: st.schedules.values().map(|s| self.schedule_view(st, s, now)).collect(),
            auto_limit: st.auto_limit.max(0) as Count, standing: view::strings(&st.standing), updated_at: rt::now_ms(),
        }
    }

    /// A thread as the board shows it (view.rs): running (its holder's conversation is in a turn) and waiting (its
    /// holder stopped while nobody drives it, and has not started again).
    pub(crate) fn view(&self, t: &Value) -> BoardThread {
        let running = opt(t, "holder").and_then(|h| {
            let sid = t.at(&["sessions", &h]).as_str()?.to_string();
            self.hubs.get(&h)?.session_view(&sid)
        }).is_some_and(|v| v.running);
        let waiting = t.get("waiting").truthy() && !running && !t.get("handoff").truthy() && !t.get("approval").truthy();
        view::thread(t, running, waiting)
    }

    /// A call's result: the thread as it is now.
    pub(crate) fn thread_result(&self, st: &TeamState, tid: &str) -> RpcResult {
        let Some(t) = st.threads.get(tid) else { return Err(RpcError::of(-32040, CallFailure::NoThread, format!("no thread {}", tid))) };
        Ok(protocol::to_value(&TeamThreadResult { thread: self.view(t) }))
    }

    /// Marks a conversation list's sessions that belong to a thread (session._leash.thread).
    pub fn mark(&self, sessions: &mut Value) {
        let st = self.lock();
        let Some(list) = sessions.as_array_mut() else { return };
        for s in list.iter_mut() {
            let agent = s.at(&["_leash", "agent"]).to_js_string();
            let sid = s.get("sessionId").to_js_string();
            let Some(t) = st.by_session.get(&key(&agent, &sid)).and_then(|id| st.threads.get(id)) else { continue };
            let current = t.at(&["sessions", &agent]).as_str() == Some(sid.as_str());
            let mut th = obj! { "id" => t.get("id").clone(), "title" => t.get("title").clone(), "done" => t.get("doneAt").truthy() };
            if !current { th.set("earlier", true); }
            let mut l = if s.get("_leash").is_object() { s.get("_leash").clone() } else { Value::object() };
            l.set("thread", th);
            s.set("_leash", l);
        }
    }

    // ------------------------------------------------------------------ lookups

    pub(crate) fn thread_id(st: &TeamState, id: &str) -> RpcResult<String> {
        if st.threads.has(id) { Ok(id.to_string()) } else { Err(RpcError::of(-32040, CallFailure::NoThread, format!("no thread {}", id))) }
    }

    /// The hub of a running agent.
    pub(crate) fn hub(&self, id: &str) -> RpcResult<Hub> {
        let Some(h) = self.hubs.get(id) else { return Err(RpcError::of(-32010, CallProblem::new(CallFailure::UnknownAgent).agent(id), format!("unknown agent {}", id))) };
        if h.agent_state() != "ready" {
            let e = h.agent_error();
            let text = e.as_ref().map(|e| format!(": {}", crate::hub::problem_text(e))).unwrap_or_default();
            let problem = CallProblem { agent_problem: e, ..CallProblem::new(CallFailure::AgentNotReady).agent(id) };
            return Err(RpcError::of(-32041, problem, format!("{} is not running{}", h.label, text)));
        }
        Ok(h.clone())
    }

    /// The team tools for an existing conversation of the thread (it gets them when it loads next).
    pub(crate) fn grant(&self, agent: &str, sid: &str) {
        let Some(h) = self.hubs.get(agent) else { return };
        if let Some(e) = &h.extensions { e.grant(&h.id, sid, TEAM_SERVER, obj! { "agent" => agent }); }
    }
}
