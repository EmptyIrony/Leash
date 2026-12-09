//! A connected phone (or Mac) as the hubs, the router and Phone Use see it.

use crate::json::{Map, Value};
use crate::rt::Deferred;
use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex};

pub type RelayResult = Result<Value, (String, String)>;

pub struct Client {
    pub id: u64,
    send: Box<dyn Fn(Value) + Send + Sync>,
    /// sessions it is attached to
    pub subs: Mutex<HashSet<String>>,
    /// what it said about itself: the connection's meta, then presence ({visible, desk, why}) and phoneRelay
    pub props: Mutex<Map>,
    /// Phone Use posts the app still owes an answer to (phone.rs)
    pub relay_waits: Mutex<HashMap<String, Deferred<RelayResult>>>,
}

pub type ClientRef = Arc<Client>;

impl Client {
    pub fn new(id: u64, send: Box<dyn Fn(Value) + Send + Sync>, meta: Map) -> ClientRef {
        Arc::new(Client { id, send, subs: Mutex::new(HashSet::new()), props: Mutex::new(meta), relay_waits: Mutex::new(HashMap::new()) })
    }
    /// Never blocks: the connection queues the frame.
    pub fn send(&self, msg: Value) { (self.send)(msg) }
    pub fn prop(&self, k: &str) -> Value { self.props.lock().unwrap().get(k).cloned().unwrap_or(Value::Null) }
    pub fn set_prop(&self, k: &str, v: impl Into<Value>) { self.props.lock().unwrap().insert(k, v); }
}

/// An insertion-ordered set of clients (a JS Set of client objects).
#[derive(Clone, Default)]
pub struct Clients(Arc<Mutex<Vec<ClientRef>>>);

impl Clients {
    pub fn new() -> Self { Self::default() }
    pub fn add(&self, c: &ClientRef) { let mut g = self.0.lock().unwrap(); if !g.iter().any(|x| Arc::ptr_eq(x, c)) { g.push(c.clone()); } }
    pub fn remove(&self, c: &ClientRef) { self.0.lock().unwrap().retain(|x| !Arc::ptr_eq(x, c)); }
    pub fn list(&self) -> Vec<ClientRef> { self.0.lock().unwrap().clone() }
    pub fn len(&self) -> usize { self.0.lock().unwrap().len() }
    pub fn is_empty(&self) -> bool { self.len() == 0 }
    pub fn send_all(&self, msg: &Value) { for c in self.list() { c.send(msg.clone()); } }
}
