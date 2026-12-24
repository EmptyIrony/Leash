//! What the Team's threads (team/) and the projects' tasks (projects/) share when a piece of work passes from one agent
//! to another: the question for a handoff note (ask.rs), which folder the other agent works in, and the words (words.rs).

mod ask;
pub mod words;

pub use ask::{Asked, Asker};

use crate::acp::{RpcError, RpcResult};
use crate::hub::Hub;
use crate::json::Value;
use crate::protocol::{CallFailure, CallProblem};
use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use words::within;

/// How long an agent may take over its handoff note before the hand-over fails (it stays with that agent).
pub const NOTE_TIMEOUT_MS: u64 = 20 * 60 * 1000;

/// Folders that are the same project on different agents' computers: [{agentId: dir}], learned from the folders the user
/// named. One list for the whole bridge; the Team keeps it in team.json.
#[derive(Clone, Default)]
pub struct Places { list: Arc<Mutex<Vec<Value>>>, keep: Arc<Mutex<Option<Box<dyn Fn() + Send + Sync>>>> }

impl Places {
    pub fn all(&self) -> Vec<Value> { self.list.lock().unwrap().clone() }
    pub fn set(&self, l: Vec<Value>) { *self.list.lock().unwrap() = l; }
    /// What `keep` runs: who keeps the list saves it.
    pub fn kept_by(&self, f: impl Fn() + Send + Sync + 'static) { *self.keep.lock().unwrap() = Some(Box::new(f)); }
    /// Someone other than its keeper learned something.
    pub fn keep(&self) { if let Some(f) = &*self.keep.lock().unwrap() { f(); } }

    /// Where `to` works when `from` works in `dir`: the same folder on the same computer, or one learned from an earlier
    /// hand-over between these computers (None: ask).
    pub fn find(&self, hubs: &HashMap<String, Hub>, from: &str, dir: &str, to: &str) -> Option<String> {
        if from == to || same_computer(hubs, from, to) { return Some(dir.to_string()); }
        self.list.lock().unwrap().iter().find_map(|p| {
            let (pf, pt) = (p.get(from).as_str().filter(|x| !x.is_empty())?, p.get(to).as_str().filter(|x| !x.is_empty())?);
            within(dir, pf).then(|| format!("{}{}", pt, &dir[pf.len()..]))
        })
    }

    pub fn learn(&self, hubs: &HashMap<String, Hub>, a: &str, dir_a: &str, b: &str, dir_b: &str) {
        if a == b || same_computer(hubs, a, b) { return; }
        let mut l = self.list.lock().unwrap();
        let i = l.iter().position(|x| x.get(a).as_str() == Some(dir_a) || x.get(b).as_str() == Some(dir_b));
        let i = match i { Some(i) => i, None => { l.push(Value::object()); l.len() - 1 } };
        l[i].set(a, dir_a);
        l[i].set(b, dir_b);
    }
}

/// The hub of a running agent.
pub fn ready_hub(hubs: &HashMap<String, Hub>, id: &str) -> RpcResult<Hub> {
    let Some(h) = hubs.get(id) else { return Err(RpcError::of(-32010, CallProblem::new(CallFailure::UnknownAgent).agent(id), format!("unknown agent {}", id))) };
    if h.agent_state() != "ready" {
        let e = h.agent_error();
        let text = e.as_ref().map(|e| format!(": {}", crate::hub::problem_text(e))).unwrap_or_default();
        let problem = CallProblem { agent_problem: e, ..CallProblem::new(CallFailure::AgentNotReady).agent(id) };
        return Err(RpcError::of(-32041, problem, format!("{} is not running{}", h.label, text)));
    }
    Ok(h.clone())
}

pub fn needs_folder(h: &Hub) -> RpcError {
    RpcError::of(-32047, CallProblem::new(CallFailure::NeedsFolder).agent(&h.id), format!("{} works on another computer: say which folder there has this project", h.label))
}

/// Both agents run on this computer, and see each other's files.
pub fn same_computer(hubs: &HashMap<String, Hub>, a: &str, b: &str) -> bool {
    hubs.get(a).is_some_and(|h| !h.remote) && hubs.get(b).is_some_and(|h| !h.remote)
}
