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
        Self::tagged(tag, Box::new(|_| {}))
    }
    /// A bridge-side client (e.g. an extension) identified by `tag` rather than a socket id, with its own frame sink.
    pub fn tagged(tag: &str, send: Box<dyn Fn(Value) + Send + Sync>) -> ClientRef {
        Arc::new(Client { id: 0, tag: Some(tag.to_string()), send, subs: Mutex::new(HashSet::new()), props: Mutex::new(Map::new()), relay_waits: Mutex::new(HashMap::new()) })
    }
    /// The id its messages carry (clientId in the log).
    pub fn wire_id(&self) -> String { match &self.tag { Some(t) => t.clone(), None => self.id.to_string() } }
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
pub fn relay_post(client: Option<&ClientRef>, body: String, headers: Value, timeout_ms: u64) -> RelayResult {
    let Some(client) = client else { return Err(relay_err("no-phone", "")) };
    let id = crate::crypto::uuid();
    let d: Deferred<RelayResult> = Deferred::new();
    client.relay_waits.lock().unwrap().insert(id.clone(), d.clone());
    let headers = headers.as_object().map(|h| h.iter().map(|(k, v)| (k.clone(), v.to_js_string())).collect()).unwrap_or_default();
    client.send(crate::protocol::push("phone_request", &crate::protocol::PhoneRequestPush { id: id.clone(), body, headers, timeout_ms }));
    match d.wait_timeout(timeout_ms) {
        Some(r) => r,
        None => {
            client.relay_waits.lock().unwrap().remove(&id);
            Err(relay_err("timeout", format!("{} s", (timeout_ms as f64 / 1000.0).round())))
        }
    }
}

/// A phone_response frame (`PhoneResponse`): {id, status, headers, body} or {id, error}. A malformed one is logged by the
/// caller and left to time out.
pub fn relay_answer(client: &ClientRef, r: crate::protocol::PhoneResponse) {
    let Some(d) = client.relay_waits.lock().unwrap().remove(&r.id) else { return };
    if let Some(e) = r.error {
        d.resolve(Err(relay_err("unreachable", e.chars().take(300).collect::<String>())));
        return;
    }
    let mut headers = Map::new();
    for (k, v) in r.headers.unwrap_or_default() { headers.insert(k.to_lowercase(), v); }
    d.resolve(Ok(obj! { "status" => r.status.unwrap_or(0) as f64, "headers" => headers, "body" => r.body.unwrap_or_default() }));
}

/// The socket closed: what the phone still owed will not come.
pub fn relay_closed(client: &ClientRef) {
    client.set_prop("phoneRelay", false);
    for (_, d) in client.relay_waits.lock().unwrap().drain() { d.resolve(Err(relay_err("gone", ""))); }
}
