//! A connected phone (or Mac) as the hubs, the router and Phone Use see it.

use crate::json::{Map, Value};
use crate::rt::Deferred;
use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex};

pub type RelayResult = Result<Value, (String, String)>;

pub struct Client {
    pub id: u64,
    /// the bridge's own stand-in clients (the Team's): the id its messages carry, in place of the number
    pub tag: Option<String>,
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
        Arc::new(Client { id, tag: None, send, subs: Mutex::new(HashSet::new()), props: Mutex::new(meta), relay_waits: Mutex::new(HashMap::new()) })
    }
    /// A client that is the bridge itself: sends nowhere.
    pub fn internal(tag: &str) -> ClientRef {
        Arc::new(Client { id: 0, tag: Some(tag.to_string()), send: Box::new(|_| {}), subs: Mutex::new(HashSet::new()), props: Mutex::new(Map::new()), relay_waits: Mutex::new(HashMap::new()) })
    }
    /// The id its messages carry (clientId in the log).
    pub fn wire_id(&self) -> Value { match &self.tag { Some(t) => Value::from(t.as_str()), None => Value::from(self.id) } }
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

// ------------------------------------------------------------ the phone as an HTTP relay (Phone Use)

/// Why a relayed POST got no answer: (kind, detail), as phone.rs's PhoneError takes them.
pub fn relay_err(kind: &str, detail: impl Into<String>) -> (String, String) { (kind.to_string(), detail.into()) }

/// The Leash that reaches Swipt: the newest connected client that said it can ({op: 'phone', available: true}).
pub fn relay_client(clients: &[ClientRef]) -> Option<ClientRef> { clients.iter().rev().find(|c| c.prop("phoneRelay").truthy()).cloned() }

/// Has the Leash app behind a client POST a body to its Swipt endpoint: {status, headers, body} whatever the status, or
/// why no answer came (no phone, socket closed, time ran out, the POST failed).
pub fn relay_post(client: Option<&ClientRef>, body: Value, headers: Value, timeout_ms: u64) -> RelayResult {
    let Some(client) = client else { return Err(relay_err("no-phone", "")) };
    let id = crate::crypto::uuid();
    let d: Deferred<RelayResult> = Deferred::new();
    client.relay_waits.lock().unwrap().insert(id.clone(), d.clone());
    let headers = if headers.is_null() { Value::object() } else { headers };
    client.send(obj! { "op" => "phone_request", "id" => id.as_str(), "body" => body, "headers" => headers, "timeoutMs" => timeout_ms });
    match d.wait_timeout(timeout_ms) {
        Some(r) => r,
        None => {
            client.relay_waits.lock().unwrap().remove(&id);
            Err(relay_err("timeout", format!("{} s", (timeout_ms as f64 / 1000.0).round())))
        }
    }
}

/// A phone_response frame: {id, status, headers, body} or {id, error}.
pub fn relay_answer(client: &ClientRef, m: &Value) {
    let Some(d) = m.get("id").as_str().and_then(|id| client.relay_waits.lock().unwrap().remove(id)) else { return };
    if !m.get("error").is_null() {
        let e: String = m.get("error").to_js_string().chars().take(300).collect();
        d.resolve(Err(relay_err("unreachable", e)));
        return;
    }
    let mut headers = Map::new();
    if let Some(h) = m.get("headers").as_object() { for (k, v) in h.iter() { headers.insert(k.to_lowercase(), v.to_js_string()); } }
    let status = m.get("status").as_f64().or_else(|| m.get("status").as_str().and_then(|s| s.trim().parse().ok())).filter(|n| n.is_finite()).unwrap_or(0.0);
    d.resolve(Ok(obj! { "status" => status, "headers" => headers, "body" => m.get("body").as_str().unwrap_or("") }));
}

/// The socket closed: what the phone still owed will not come.
pub fn relay_closed(client: &ClientRef) {
    client.set_prop("phoneRelay", false);
    for (_, d) in client.relay_waits.lock().unwrap().drain() { d.resolve(Err(relay_err("gone", ""))); }
}
