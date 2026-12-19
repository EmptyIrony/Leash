//! HTTP + WebSocket front door for the phone app: /health and /ws (token in `Authorization: Bearer` or `?token=`).

use crate::acp::{RpcError, RpcResult};
use crate::client::{self, Client, ClientRef};
use crate::json::{self, Map, Value};
use crate::protocol::{PhoneRelayFrame, PhoneResponse, PresenceFrame};
use crate::rt;
use crate::ws;
use tungstenite::protocol::frame::coding::CloseCode;
use tungstenite::protocol::{CloseFrame, Role, WebSocket, WebSocketConfig};
use tungstenite::{Error as WsError, Message};
use std::io::{BufReader, Read, Write};
use std::net::{Shutdown, TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc;
use std::sync::{Arc, Mutex};

/// The reading side of a connection's socket: writes are dropped, since only the writer thread writes.
struct ReadHalf(TcpStream);
impl Read for ReadHalf { fn read(&mut self, b: &mut [u8]) -> std::io::Result<usize> { self.0.read(b) } }
impl Write for ReadHalf {
    fn write(&mut self, b: &[u8]) -> std::io::Result<usize> { Ok(b.len()) }
    fn flush(&mut self) -> std::io::Result<()> { Ok(()) }
}

pub const MAX_PAYLOAD: usize = 48 * 1024 * 1024;
const HEARTBEAT_MS: u64 = 25000;

/// What the server talks to: one hub, or the router over several.
pub trait Front: Send + Sync {
    /// A client connected: register it and send it 'ready'.
    fn add_client(&self, c: &ClientRef);
    fn remove_client(&self, c: &ClientRef);
    fn reply(&self, c: &ClientRef, key: &str, result: Value, error: Value) -> RpcResult;
    fn handle_call(&self, c: &ClientRef, method: &str, params: Value) -> RpcResult;
    /// A Mac said whether someone is at it.
    fn desk_changed(&self) {}
    /// /health's agent fields: {agent, agents?}
    fn health(&self) -> Map;
}

impl Front for crate::hub::Hub {
    fn add_client(&self, c: &ClientRef) { crate::hub::Hub::add_client(self, c) }
    fn remove_client(&self, c: &ClientRef) { crate::hub::Hub::remove_client(self, c) }
    fn reply(&self, c: &ClientRef, key: &str, result: Value, error: Value) -> RpcResult { crate::hub::Hub::reply(self, Some(c), key, result, error) }
    fn handle_call(&self, c: &ClientRef, method: &str, params: Value) -> RpcResult { crate::hub::Hub::handle_call(self, Some(c), method, params) }
    fn health(&self) -> Map { let mut m = Map::new(); m.insert("agent", self.agent_state()); m }
}

pub type LogFn = Arc<dyn Fn(String) + Send + Sync>;

fn token_ok(given: Option<&str>, expected: &str) -> bool {
    match given { Some(g) if !g.is_empty() && !expected.is_empty() => crate::crypto::timing_safe_eq(g.as_bytes(), expected.as_bytes()), _ => false }
}

/// A client's presence message, for the log: on screen or not, and for a Mac whether someone is at it (and why not).
pub fn presence_text(m: &PresenceFrame) -> String {
    let mut s = if m.visible { "on screen".to_string() } else { "not on screen".to_string() };
    if let Some(desk) = m.desk {
        if desk { s += ", someone at the Mac"; } else {
            s += ", nobody at the Mac";
            if let Some(w) = &m.why { s += &format!(" ({})", crate::text::js_slice(w, 0, Some(40))); }
        }
    }
    s
}

pub fn err_json(e: &RpcError) -> Value { e.to_json() }

enum Out { Json(Value), Ping, Pong(tungstenite::Bytes), Close(Option<CloseFrame>), End }

static NEXT_CLIENT: AtomicU64 = AtomicU64::new(1);

pub struct Server { front: Arc<dyn Front>, token: String, log: LogFn, conns: Mutex<Vec<TcpStream>>, listeners: Mutex<Vec<(String, u16)>>, closed: AtomicBool }

impl Server {
    pub fn new(front: Arc<dyn Front>, token: impl Into<String>, log: LogFn) -> Arc<Server> {
        Arc::new(Server { front, token: token.into(), log, conns: Mutex::new(Vec::new()), listeners: Mutex::new(Vec::new()), closed: AtomicBool::new(false) })
    }

    /// Listen on host:port (0: any free port); returns the port.
    pub fn listen(self: &Arc<Self>, host: &str, port: u16) -> std::io::Result<u16> {
        if let Some((_, p)) = self.listeners.lock().unwrap().iter().find(|(h, _)| h == host) { return Ok(*p); }
        let l = TcpListener::bind((host.trim_start_matches('[').trim_end_matches(']'), port))?;
        let port = l.local_addr()?.port();
        self.listeners.lock().unwrap().push((host.to_string(), port));
        (self.log)(format!("listening on {}:{}", host, port));
        let me = self.clone();
        rt::spawn("listen", move || {
            for s in l.incoming() {
                if me.closed.load(Ordering::SeqCst) { break; }
                let Ok(s) = s else { continue };
                let _ = s.set_nodelay(true);   // as Node's http server: small frames go out at once (no 40 ms Nagle wait)
                let me = me.clone();
                rt::spawn("conn", move || me.serve(s));
            }
        });
        Ok(port)
    }

    /// The hosts it listens on.
    pub fn hosts(&self) -> Vec<String> { self.listeners.lock().unwrap().iter().map(|(h, _)| h.clone()).collect() }

    pub fn close(&self) {
        self.closed.store(true, Ordering::SeqCst);
        for c in self.conns.lock().unwrap().drain(..) { let _ = c.shutdown(Shutdown::Both); }
        // wake the accept loops
        for (h, p) in self.listeners.lock().unwrap().drain(..) { let _ = TcpStream::connect((h.trim_start_matches('[').trim_end_matches(']'), p)); }
    }

    fn serve(self: Arc<Self>, s: TcpStream) {
        let remote = s.peer_addr().map(|a| a.ip().to_string()).unwrap_or_default();
        let Ok(rs) = s.try_clone() else { return };
        let mut r = BufReader::new(rs);
        let mut w = s;
        // An answer that is not a WebSocket ends with an explicit shutdown, not just a close: on Windows a socket handle
        // can reach a child process started at that moment (an agent coming up), and a close then sends no FIN until
        // that child exits, so the client waits for the end of the answer (seen in CI with /health).
        let end = |w: &TcpStream| { let _ = w.shutdown(Shutdown::Write); };
        let req = match ws::read_request(&mut r) { Ok(Some(req)) => req, _ => { let _ = w.shutdown(Shutdown::Both); return } };
        if req.path() == "/health" {
            let mut body = obj! { "ok" => true, "name" => "leash-bridge" };
            body.obj_mut().extend(&self.front.health());
            let b = body.to_json();
            let _ = write!(w, "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{}", b.len(), b);
            end(&w);
            return;
        }
        let is_upgrade = req.header("upgrade").is_some();
        if !is_upgrade { let _ = w.write_all(b"HTTP/1.1 404 Not Found\r\ncontent-length: 0\r\nconnection: close\r\n\r\n"); end(&w); return; }
        let auth = req.header("authorization").unwrap_or("");
        let given = if let Some(t) = auth.strip_prefix("Bearer ") { Some(t.to_string()) } else { req.query("token") };
        if req.path() != "/ws" || !token_ok(given.as_deref(), &self.token) {
            (self.log)(format!("rejected upgrade from {} path={}", remote, req.path()));
            let _ = w.write_all(b"HTTP/1.1 401 Unauthorized\r\nConnection: close\r\n\r\n");
            end(&w);
            return;
        }
        let Some(answer) = ws::handshake(&req) else { let _ = w.write_all(b"HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n"); end(&w); return };
        if w.write_all(answer.as_bytes()).is_err() { return; }
        let name = req.header("x-leash-client").unwrap_or("client").to_string();
        if let Ok(c) = w.try_clone() { self.conns.lock().unwrap().push(c); }
        self.connection(r, w, remote, name);
    }

    fn connection(self: &Arc<Self>, r: BufReader<TcpStream>, w: TcpStream, remote: String, name: String) {
        // frames the phone sent right behind its request head are in the BufReader already
        let early = r.buffer().to_vec();
        let (Ok(rs), Ok(sock)) = (w.try_clone(), w.try_clone()) else { return };
        let cfg = WebSocketConfig::default().max_message_size(Some(MAX_PAYLOAD)).max_frame_size(Some(MAX_PAYLOAD));
        // two halves on one socket, no lock and no read timeouts: this thread blocks reading frames, the writer thread
        // owns everything that goes out. The read half drops what tungstenite would write (its pong and close
        // replies); those go through the writer instead, so frames never interleave.
        let mut reader = WebSocket::from_partially_read(ReadHalf(rs), early, Role::Server, Some(cfg));
        let mut ws = WebSocket::from_raw_socket(w, Role::Server, Some(cfg));
        let (tx, rx) = mpsc::channel::<Out>();
        // the writer: frames go out in order; never blocks a sender
        {
            let log = self.log.clone();
            let remote = remote.clone();
            let name = name.clone();
            let sock = sock.try_clone().ok();
            rt::spawn("ws-write", move || {
                for o in rx {
                    let ok = match o {
                        Out::Json(v) => {
                            let data = v.to_json();
                            // the phone drops the connection on a frame past 64 MB (URLSessionWebSocketTask's maximumMessageSize)
                            if data.len() > 8 * 1024 * 1024 {
                                let id = if v.get("id").is_null() { String::new() } else { format!(" #{}", v.get("id").to_js_string()) };
                                log(format!("{} ({}): {:.1} MB frame ({}{})", remote, name, data.len() as f64 / 1048576.0, v.get("op").to_js_string(), id));
                            }
                            ws.send(Message::text(data)).is_ok()
                        }
                        Out::Ping => ws.send(Message::Ping(Default::default())).is_ok(),
                        Out::Pong(d) => ws.send(Message::Pong(d)).is_ok(),
                        Out::Close(f) => { let _ = ws.close(f); let _ = ws.flush(); false }
                        Out::End => { let _ = ws.flush(); false }
                    };
                    if !ok { if let Some(s) = &sock { let _ = s.shutdown(Shutdown::Both); } break; }
                }
            });
        }
        let open = Arc::new(AtomicBool::new(true));
        let send = { let tx = Mutex::new(tx.clone()); let open = open.clone(); move |v: Value| { if open.load(Ordering::SeqCst) { let _ = tx.lock().unwrap().send(Out::Json(v)); } } };
        let mut meta = Map::new();
        meta.insert("remote", remote.as_str());
        meta.insert("name", name.as_str());
        let client = Client::new(NEXT_CLIENT.fetch_add(1, Ordering::SeqCst), Box::new(send), meta);
        self.front.add_client(&client);
        (self.log)(format!("client #{} connected from {} ({})", client.id, remote, name));
        // last time the app itself spoke while on screen (its 15 s pings or a message): notify.rs treats ~25 s of silence
        // as "away". A Leash kept running in the background says so ({op: 'presence', visible: false}) and stops counting.
        client.set_prop("lastSeen", rt::now_ms());
        client.set_prop("background", false);
        let seen = |c: &ClientRef| { if !c.prop("background").truthy() { c.set_prop("lastSeen", rt::now_ms()); } };
        let alive = Arc::new(AtomicBool::new(true));
        let hb = {
            let alive = alive.clone();
            let tx = Mutex::new(tx.clone());
            let sock = sock.try_clone().ok();
            rt::set_interval(HEARTBEAT_MS, move || {
                if !alive.swap(false, Ordering::SeqCst) { if let Some(s) = &sock { let _ = s.shutdown(Shutdown::Both); } return; }
                let _ = tx.lock().unwrap().send(Out::Ping);
            })
        };
        loop {
            let m = match reader.read() {
                Ok(m) => m,
                Err(e) => {
                    let (code, why) = match &e {
                        WsError::Capacity(_) => (Some(1009), Some("Max payload size exceeded".to_string())),
                        WsError::Utf8(_) => (Some(1007), Some("Invalid UTF-8 sequence".to_string())),
                        WsError::Protocol(tungstenite::error::ProtocolError::ResetWithoutClosingHandshake) => (None, None),
                        WsError::Protocol(p) => (Some(1002), Some(p.to_string())),
                        _ => (None, None),
                    };
                    if let Some(code) = code { let _ = tx.send(Out::Close(Some(CloseFrame { code: code.into(), reason: "".into() }))); }
                    if let Some(why) = why { (self.log)(format!("client #{} error: {}", client.id, why)); }
                    break;
                }
            };
            match m {
                Message::Ping(d) => { seen(&client); let _ = tx.send(Out::Pong(d)); }
                Message::Pong(_) => { alive.store(true, Ordering::SeqCst); }   // not "seen": a just-backgrounded app still pongs
                Message::Close(f) => {
                    // answer like ws: the same code and reason, none for an empty close, 1002 for a code not allowed
                    let reply = match f {
                        Some(f) if !f.code.is_allowed() => Some(CloseFrame { code: CloseCode::Protocol, reason: "".into() }),
                        f => f,
                    };
                    let _ = tx.send(Out::Close(reply));
                    break;
                }
                Message::Text(t) => self.on_message(&client, t.as_str(), &seen),
                Message::Binary(b) => self.on_message(&client, &String::from_utf8_lossy(&b), &seen),
                Message::Frame(_) => {}
            }
        }
        open.store(false, Ordering::SeqCst);
        rt::clear_timer(hb);
        // the writer sends what is queued (a close frame), then shuts the socket
        let _ = tx.send(Out::End);
        drop(tx);
        {
            let s = sock;
            self.conns.lock().unwrap().retain(|c| c.peer_addr().ok() != s.peer_addr().ok() || c.local_addr().ok() != s.local_addr().ok());
        }
        client::relay_closed(&client);
        self.front.remove_client(&client);
        (self.log)(format!("client #{} disconnected", client.id));
    }

    fn on_message(self: &Arc<Self>, client: &ClientRef, data: &str, seen: &dyn Fn(&ClientRef)) {
        let recv_at = rt::now_ms();
        let m = match json::parse(data) { Ok(m) => m, Err(_) => { seen(client); client.send(crate::protocol::push("error", &crate::protocol::ErrorPush { problem: crate::protocol::FrameProblem::InvalidJson, unknown_op: None })); return; } };
        match m.get("op").as_str() {
            Some("presence") => {
                let m: PresenceFrame = match crate::protocol::from_value(&m) {
                    Ok(p) => p,
                    Err(e) => { (self.log)(format!("client #{}: malformed presence frame: {}", client.id, e)); return; }
                };
                let said = presence_text(&m);
                if client.prop("presenceText").as_str() != Some(said.as_str()) {
                    (self.log)(format!("client #{} ({}): {}", client.id, client.prop("name").to_js_string(), said));
                    client.set_prop("presenceText", said.as_str());
                }
                let bg = !m.visible;
                client.set_prop("background", bg);
                client.set_prop("lastSeen", if bg { 0 } else { rt::now_ms() });
                // a Mac says whether someone is at it (unlocked, and it can alert): it takes the alerts, and the phones'
                // own Leash holds back (router.desk_changed). Bark still waits for bridge/noticed as before.
                if let Some(d) = m.desk { client.set_prop("desk", d); self.front.desk_changed(); }
                return;
            }
            // Phone Use (phone.rs): this Leash can reach Swipt on its phone, and its answers to the POSTs it was handed.
            // Neither says the app is on screen: it relays while another app is in front.
            Some("phone") => {
                match crate::protocol::from_value::<PhoneRelayFrame>(&m) {
                    Ok(p) => client.set_prop("phoneRelay", p.available),
                    Err(e) => (self.log)(format!("client #{}: malformed phone frame: {}", client.id, e)),
                }
                return;
            }
            Some("phone_response") => {
                match crate::protocol::from_value::<PhoneResponse>(&m) {
                    Ok(r) => client::relay_answer(client, r),
                    Err(e) => (self.log)(format!("client #{}: malformed phone_response: {}", client.id, e)),
                }
                return;
            }
            _ => {}
        }
        seen(client);
        let id = if m.get("id").is_null() { Value::Null } else { m.get("id").clone() };
        match m.get("op").as_str() {
            Some("ping") => client.send(obj! { "op" => "pong", "t" => m.get("t").clone() }),
            Some("reply") => {
                let key = m.get("key").to_js_string();
                match self.front.reply(client, &key, m.get("result").clone(), m.get("error").clone()) {
                    Ok(_) => client.send(obj! { "op" => "result", "id" => id, "result" => obj! { "ok" => true } }),
                    Err(e) => client.send(obj! { "op" => "result", "id" => id, "error" => err_json(&e) }),
                }
            }
            Some("call") => {
                // calls may wait (a turn runs for minutes): each on its own thread, answered when done
                let me = self.clone();
                let c = client.clone();
                let method = if m.get("method").truthy() { m.get("method").to_js_string() } else { String::new() };
                let params = if m.get("params").is_null() { Value::object() } else { m.get("params").clone() };
                let id = m.get("id").clone();
                rt::spawn("call", move || {
                    let msg = match me.front.handle_call(&c, &method, params) {
                        Ok(mut r) => {
                            if r.get("_dbg").is_object() { if let Some(d) = r.get_mut("_dbg") { d.set("recv", recv_at); d.set("sent", rt::now_ms()); } }
                            obj! { "op" => "result", "id" => id, "result" => r }
                        }
                        Err(e) => obj! { "op" => "result", "id" => id, "error" => err_json(&e) },
                    };
                    c.send(msg);
                });
            }
            _ => client.send(crate::protocol::push("error", &crate::protocol::ErrorPush { problem: crate::protocol::FrameProblem::UnknownOp, unknown_op: m.get("op").as_str().map(String::from) })),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hub::{Hub, HubOptions, Locks};
    use std::io::Read;

    type Phone = WebSocket<TcpStream>;

    fn open(port: u16, token: &str) -> Phone {
        let mut s = TcpStream::connect(("127.0.0.1", port)).unwrap();
        // a frame that never comes fails the test rather than hanging it
        s.set_read_timeout(Some(std::time::Duration::from_secs(30))).unwrap();
        write!(s, "GET /ws HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nAuthorization: Bearer {}\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\nX-Leash-Client: test\r\n\r\n", token).unwrap();
        let mut head = Vec::new();
        let mut b = [0u8; 1];
        while !head.ends_with(b"\r\n\r\n") { s.read_exact(&mut b).unwrap(); head.push(b[0]); }
        assert!(String::from_utf8_lossy(&head).starts_with("HTTP/1.1 101"), "{}", String::from_utf8_lossy(&head));
        // a phone takes frames up to 64 MB (URLSessionWebSocketTask's maximumMessageSize); tungstenite's own default is 16
        let cfg = WebSocketConfig::default().max_message_size(Some(64 << 20)).max_frame_size(Some(64 << 20));
        WebSocket::from_raw_socket(s, Role::Client, Some(cfg))
    }
    fn send(s: &mut Phone, v: Value) { s.send(Message::text(v.to_json())).unwrap(); }
    fn recv(s: &mut Phone) -> Value {
        // the server's heartbeat pings keep the read timeout from firing: give up on a text frame after 40 s ourselves
        let end = std::time::Instant::now() + std::time::Duration::from_secs(40);
        loop {
            assert!(std::time::Instant::now() < end, "no text frame in 40 s");
            if let Message::Text(t) = s.read().unwrap() { return json::parse(t.as_str()).unwrap(); }
        }
    }
    fn recv_until(s: &mut Phone, f: impl Fn(&Value) -> bool) -> Value { loop { let m = recv(s); if f(&m) { return m; } } }

    #[test]
    fn phone_over_websocket() {
        let tmp = std::env::temp_dir().to_string_lossy().into_owned();
        let node = if crate::platform::exists("/opt/node22/bin/node") { "/opt/node22/bin/node".to_string() } else { "node".into() };
        let hub = Hub::new(HubOptions { agent_command: node, agent_args: vec![format!("{}/tests/fixtures/mock-agent.mjs", env!("CARGO_MANIFEST_DIR"))],
            log: Arc::new(|_| {}), home: tmp.clone(), locks: Locks::Off, idle_close_ms: 0, ..Default::default() });
        hub.start_agent();
        let srv = Server::new(Arc::new(hub.clone()), "sekrit", Arc::new(|_| {}));
        let port = srv.listen("127.0.0.1", 0).unwrap();
        // health, 404, a wrong token
        let mut h = TcpStream::connect(("127.0.0.1", port)).unwrap();
        h.write_all(b"GET /health HTTP/1.1\r\nHost: x\r\n\r\n").unwrap();
        let mut body = String::new();
        h.read_to_string(&mut body).unwrap();
        assert!(body.ends_with(r#"{"ok":true,"name":"leash-bridge","agent":"ready"}"#), "{}", body);
        let mut bad = TcpStream::connect(("127.0.0.1", port)).unwrap();
        bad.write_all(b"GET /ws?token=nope HTTP/1.1\r\nUpgrade: websocket\r\n\r\n").unwrap();
        let mut b = String::new();
        bad.read_to_string(&mut b).unwrap();
        assert!(b.starts_with("HTTP/1.1 401"));
        // a phone: ready, a call, a prompt, an update stream
        let mut s = open(port, "sekrit");
        let ready = recv(&mut s);
        assert_eq!(ready.get("op").as_str(), Some("ready"));
        assert_eq!(ready.get("agents").idx(0).get("state").as_str(), Some("ready"));
        send(&mut s, obj! { "op" => "ping", "t" => 7 });
        assert_eq!(recv(&mut s), obj! { "op" => "pong", "t" => 7 });
        send(&mut s, obj! { "op" => "call", "id" => 1, "method" => "session/new", "params" => obj! { "cwd" => tmp.as_str() } });
        let r = recv_until(&mut s, |m| m.get("op").as_str() == Some("result"));
        let sid = r.get("result").get("sessionId").to_js_string();
        send(&mut s, obj! { "op" => "call", "id" => 2, "method" => "session/prompt", "params" => obj! { "sessionId" => sid.as_str(), "prompt" => vec![obj! { "type" => "text", "text" => "hi" }] } });
        let up = recv_until(&mut s, |m| m.get("op").as_str() == Some("update"));
        assert_eq!(up.get("agentId").as_str(), Some("agy"));
        let done = recv_until(&mut s, |m| m.get("op").as_str() == Some("result") && m.get("id").as_f64() == Some(2.0));
        assert_eq!(done.get("result").get("stopReason").as_str(), Some("end_turn"));
        send(&mut s, obj! { "op" => "call", "id" => 3, "method" => "initialize" });
        let e = recv_until(&mut s, |m| m.get("id").as_f64() == Some(3.0));
        assert_eq!(e.get("error").get("code").as_f64(), Some(-32601.0));
        send(&mut s, obj! { "op" => "nope" });
        let e = recv_until(&mut s, |m| m.get("op").as_str() == Some("error"));
        assert_eq!((e.get("problem").as_str(), e.get("unknownOp").as_str()), (Some("unknownOp"), Some("nope")));
        // a WebSocket ping gets its pong (through the writer); a close gets the same code and reason back
        s.send(Message::Ping(b"hey".to_vec().into())).unwrap();
        loop { if let Message::Pong(d) = s.read().unwrap() { assert_eq!(&d[..], b"hey"); break; } }
        s.close(Some(CloseFrame { code: CloseCode::Library(4000), reason: "bye".into() })).unwrap();
        let back = loop {
            match s.read() {
                Ok(Message::Close(f)) => break f,
                Ok(_) => {}
                Err(e) => panic!("{e}"),
            }
        };
        assert_eq!(back.map(|f| (u16::from(f.code), f.reason.to_string())), Some((4000, "bye".to_string())));
        // a frame sent in the same write as the request head; then one past the size limit
        let mut raw = TcpStream::connect(("127.0.0.1", port)).unwrap();
        let mut early = b"GET /ws?token=sekrit HTTP/1.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n".to_vec();
        let ping = br#"{"op":"ping","t":9}"#;
        early.extend([0x81, 0x80 | ping.len() as u8, 0, 0, 0, 0]);
        early.extend(ping);
        raw.write_all(&early).unwrap();
        let mut head = Vec::new();
        let mut b = [0u8; 1];
        while !head.ends_with(b"\r\n\r\n") { raw.read_exact(&mut b).unwrap(); head.push(b[0]); }
        raw.write_all(&[0x81, 0xff, 0, 0, 0, 0, 0x10, 0, 0, 0, 1, 2, 3, 4]).unwrap();
        let mut p = WebSocket::from_raw_socket(raw, Role::Client, None);
        assert_eq!(recv_until(&mut p, |m| m.get("op").as_str() == Some("pong")), obj! { "op" => "pong", "t" => 9 });
        let code = loop {
            match p.read() {
                Ok(Message::Close(f)) => break f.map(|f| u16::from(f.code)),
                Ok(_) => {}
                Err(e) => panic!("{e}"),
            }
        };
        assert_eq!(code, Some(1009));
        srv.close();
        hub.stop();
    }

    /// contract: a message of many megabytes crosses the socket whole in either direction, the updates around it
    /// stay in order, and a message split into WebSocket fragments is one message.
    /// limits pinned (see hub/transport_tests.rs for the rest): an inbound frame is read whole up to MAX_PAYLOAD
    /// (48 MB; past it 1009, in phone_over_websocket), and an outbound frame past 8 MB is only logged, never split.
    #[test]
    fn big_frames_both_ways() {
        let tmp = std::env::temp_dir().to_string_lossy().into_owned();
        let node = if crate::platform::exists("/opt/node22/bin/node") { "/opt/node22/bin/node".to_string() } else { "node".into() };
        let hub = Hub::new(HubOptions { agent_command: node, agent_args: vec![format!("{}/tests/fixtures/mock-agent.mjs", env!("CARGO_MANIFEST_DIR"))],
            log: Arc::new(|_| {}), home: tmp.clone(), locks: Locks::Off, idle_close_ms: 0, ..Default::default() });
        hub.start_agent();
        let logs = Arc::new(Mutex::new(Vec::<String>::new()));
        let l = logs.clone();
        let srv = Server::new(Arc::new(hub.clone()), "sekrit", Arc::new(move |s| l.lock().unwrap().push(s)));
        let port = srv.listen("127.0.0.1", 0).unwrap();
        let mut s = open(port, "sekrit");
        assert_eq!(recv(&mut s).get("op").as_str(), Some("ready"));
        send(&mut s, obj! { "op" => "call", "id" => 1, "method" => "session/new", "params" => obj! { "cwd" => tmp.as_str() } });
        let sid = recv_until(&mut s, |m| m.get("id").as_f64() == Some(1.0)).get("result").get("sessionId").to_js_string();

        // out: one 9 MB message in one frame, between the turn's other updates
        let n = 9 * 1024 * 1024;
        send(&mut s, obj! { "op" => "call", "id" => 2, "method" => "session/prompt", "params" => obj! { "sessionId" => sid.as_str(), "prompt" => vec![obj! { "type" => "text", "text" => format!("bigreply {}", n) }] } });
        let mut seqs = Vec::new();
        let mut big = None;
        let mut done = false;
        while !(done && big.is_some()) {
            let m = recv(&mut s);
            if m.get("op").as_str() == Some("update") {
                seqs.push(m.get("seq").as_u64().unwrap());
                if m.get("update").get("messageId").as_str() == Some("big") { big = Some(m.get("update").get("content").get("text").to_js_string()); }
            }
            if m.get("op").as_str() == Some("result") && m.get("id").as_f64() == Some(2.0) { done = true; }
        }
        let want: String = "0123456789abcdef".repeat(n / 16 + 1)[..n].to_string();
        assert!(big.as_deref() == Some(want.as_str()), "the big message arrived cut");
        assert_eq!(seqs, (1..=seqs.len() as u64).collect::<Vec<_>>(), "updates in order, none lost around the big one");
        assert!(logs.lock().unwrap().iter().any(|l| l.contains("MB frame (update)")), "a frame past 8 MB is logged");

        // in and out again: a 3 MB ping comes back whole as its pong (bridge/upload carries a file in a frame like this)
        let t = "p".repeat(3 * 1024 * 1024);
        send(&mut s, obj! { "op" => "ping", "t" => t.as_str() });
        let pong = recv_until(&mut s, |m| m.get("op").as_str() == Some("pong"));
        assert!(pong.get("t").as_str() == Some(t.as_str()), "the 3 MB pong came back cut");

        // a message in three fragments (text, continuation, final continuation; masked with a zero key)
        let msg = br#"{"op":"ping","t":42}"#;
        let mut raw = Vec::new();
        for (i, part) in [&msg[..5], &msg[5..12], &msg[12..]].iter().enumerate() {
            raw.push(match i { 0 => 0x01, 2 => 0x80, _ => 0x00 });
            raw.push(0x80 | part.len() as u8);
            raw.extend([0, 0, 0, 0]);
            raw.extend(*part);
        }
        s.flush().unwrap();
        s.get_mut().write_all(&raw).unwrap();
        assert_eq!(recv_until(&mut s, |m| m.get("op").as_str() == Some("pong")), obj! { "op" => "pong", "t" => 42 });
        srv.close();
        hub.stop();
    }
}
