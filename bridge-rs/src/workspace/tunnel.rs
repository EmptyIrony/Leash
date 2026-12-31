//! Reverse WebSocket tunnel for the remote workspace (Phase 3).
//!
//! Normally the Mac mini bridge reaches the Windows workspace's `POST /mcp` directly over Tailscale/LAN.
//! When the Windows machine should take no inbound connection at all, its workspace server dials *out* to
//! the Mac mini bridge's tunnel listener instead:
//!
//! ```text
//! Windows: leash-bridge workspace --root D:\Projects --connect ws://<mac-mini>:7346/workspace-tunnel --id windows --token <secret>
//! Mac mini config.json: "workspace": {"url": "tunnel://windows/mcp", "token": "<secret>", "tunnel": {"listen": "0.0.0.0:7346"}}
//! ```
//!
//! Wire messages (JSON text frames; the HTTP upgrade and handshake reuse `ws.rs`, frames are tungstenite's):
//! - Windows -> Mac mini: `{"type":"workspace_register","id":"windows","root":"D:\\Projects","version":"0.1.0"}`
//! - Mac mini -> Windows: `{"type":"workspace_request","id":7,"body":"<raw MCP JSON-RPC string>"}`
//! - Windows -> Mac mini: `{"type":"workspace_response","id":7,"status":200,"body":"...","contentType":"application/json"}`
//! - Mac mini -> Windows: `{"type":"ping","id":N}` / Windows -> Mac mini: `{"type":"pong","id":N}` (every 20 s)
//!
//! Auth: the WebSocket upgrade carries `Authorization: Bearer <token>` and the listener compares it in
//! constant time (`crypto::timing_safe_eq`); each request the Mac side sends through the tunnel is checked
//! against the same workspace token before it leaves the bridge. The token is never logged, never put in a
//! URL or a wire message, and every error text here is built without it.
//!
//! On the Mac mini the tunnel sits behind the same `FetchFn` seam `RemoteWorkspaceClient` already uses
//! (`TunnelRegistry::fetch_fn`), so the extension, the client and their tests stay as they are.

use super::lock;
use super::server::handle_body_cancellable;
use super::Workspace;
use crate::crypto;
use crate::hub::LogFn;
use crate::json::{Map, Value};
use crate::net::{FetchFn, HttpRequest, HttpResponse};
use crate::rt;
use crate::ws;
use std::io::{self, BufReader, Read, Write};
use std::net::{Shutdown, SocketAddr, TcpListener, TcpStream, ToSocketAddrs};
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{mpsc, Arc, Mutex};
use std::time::Duration;
use tungstenite::protocol::{Role, WebSocket, WebSocketConfig};
use tungstenite::{Error as WsError, Message};

/// Path of the tunnel endpoint on the bridge's tunnel listener.
pub const TUNNEL_PATH: &str = "/workspace-tunnel";

/// Most requests that may wait for one peer at a time (bounded pending map).
const MAX_PENDING_PER_PEER: usize = 64;
/// Most requests the Windows peer runs at once.
const MAX_CONCURRENT_REQUESTS: usize = 32;
/// Largest MCP request body carried in a tunnel message (same limit as the HTTP endpoint).
const MAX_TUNNEL_BODY: usize = 16 * 1024 * 1024;
/// Largest WebSocket message accepted (request bodies, responses and framing).
const MAX_TUNNEL_MESSAGE: usize = 24 * 1024 * 1024;
/// Heartbeat: the Mac mini pings every 20 s; a peer silent for 60 s is dropped and reconnects.
pub(crate) const PING_INTERVAL_MS: u64 = 20_000;
const DEAD_AFTER_MS: u64 = 60_000;
/// A connection must send `workspace_register` within this long after the upgrade.
const REGISTER_TIMEOUT_MS: u64 = 10_000;
const RECONNECT_MIN_MS: u64 = 1_000;
const RECONNECT_MAX_MS: u64 = 30_000;
const CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
/// Per-read/write timeout during the initial HTTP/WebSocket upgrade handshake (cleared once upgraded).
const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(10);

// ---------------------------------------------------------------- URL / id helpers

pub fn is_tunnel_url(url: &str) -> bool { url.starts_with("tunnel://") }

/// The peer id of a `tunnel://<peer-id>[/mcp]` URL; None when missing or not a valid id.
pub fn tunnel_peer_id(url: &str) -> Option<String> {
    let rest = url.strip_prefix("tunnel://")?;
    let host = rest.split(['/', '?', '#']).next().unwrap_or("");
    valid_peer_id(host).then(|| host.to_string())
}

/// 1-64 chars of letters, digits, `.`, `_`, `-` (used for peer ids on the wire and in `tunnel://` URLs).
pub fn valid_peer_id(id: &str) -> bool {
    !id.is_empty() && id.len() <= 64 && id.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-'))
}

/// Non-empty token with no CR/LF/NUL or other ASCII control characters (safe in an Authorization header).
pub fn valid_token(token: &str) -> bool {
    !token.is_empty() && !token.bytes().any(|b| b < 0x20 || b == 0x7f)
}

fn bearer_token(header_value: &str) -> &str {
    header_value.trim().split_once(' ').filter(|(scheme, _)| scheme.eq_ignore_ascii_case("Bearer")).map(|(_, value)| value.trim()).unwrap_or("")
}

/// Parses a `ws://host[:port][/path]` URL into (host:port, path). Default port 80 and path `/workspace-tunnel`.
fn parse_ws_url(url: &str) -> Result<(String, String), String> {
    let rest = url.strip_prefix("ws://").ok_or_else(|| "the tunnel URL must start with ws:// (this bridge has no TLS; run it over Tailscale/LAN)".to_string())?;
    let rest = rest.trim();
    if rest.is_empty() { return Err("the tunnel URL has no host".into()); }
    if rest.chars().any(char::is_whitespace) { return Err("the tunnel URL must not contain spaces".into()); }
    let (authority, raw_path) = match rest.find('/') { Some(i) => (&rest[..i], &rest[i..]), None => (rest, TUNNEL_PATH) };
    if authority.is_empty() || authority.contains('@') { return Err("the tunnel URL has no valid host (user@host is not supported)".into()); }
    let authority = if authority.starts_with('[') {
        if authority.ends_with(']') { format!("{}:80", authority) } else { authority.to_string() }
    } else if authority.contains(':') {
        authority.to_string()
    } else {
        format!("{}:80", authority)
    };
    let path_part = raw_path.split(['?', '#']).next().unwrap_or("");
    let path = if path_part.is_empty() { TUNNEL_PATH.to_string() } else { path_part.to_string() };
    if !path.starts_with('/') { return Err("the tunnel URL path must start with /".into()); }
    Ok((authority, path))
}

// ---------------------------------------------------------------- framing halves

/// The reading side of a socket: records when the peer was last heard from.
struct ReadHalf(TcpStream, Arc<AtomicU64>);
impl Read for ReadHalf {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let n = self.0.read(buf)?;
        if n > 0 { self.1.store(rt::now_ms(), Ordering::SeqCst); }
        Ok(n)
    }
}
impl Write for ReadHalf {
    // tungstenite's pongs and close replies on the read half are dropped; the writer half sends those
    // through the channel instead, so frames never interleave on the socket.
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> { Ok(buf.len()) }
    fn flush(&mut self) -> io::Result<()> { Ok(()) }
}

struct WriteHalf(TcpStream);
impl Read for WriteHalf {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> { self.0.read(buf) }
}
impl Write for WriteHalf {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> { self.0.write(buf) }
    fn flush(&mut self) -> io::Result<()> { self.0.flush() }
}

enum TunnelOut { Json(Value), Pong(tungstenite::Bytes), Close }

fn ws_config() -> WebSocketConfig {
    WebSocketConfig::default().max_message_size(Some(MAX_TUNNEL_MESSAGE)).max_frame_size(Some(MAX_TUNNEL_MESSAGE))
}

/// One writer thread per connection: everything that goes out does so in order, and a failed send shuts
/// the socket down so the reader side ends too. Exits within ~100 ms once `open` is cleared.
fn spawn_writer(mut ws: WebSocket<WriteHalf>, rx: mpsc::Receiver<TunnelOut>, open: Arc<AtomicBool>, log: LogFn, sock: Option<TcpStream>) -> Result<std::thread::JoinHandle<()>, String> {
    std::thread::Builder::new().name("workspace-tunnel-write".into()).spawn(move || {
        loop {
            let out = match rx.recv_timeout(Duration::from_millis(100)) {
                Ok(o) => Some(o),
                Err(mpsc::RecvTimeoutError::Timeout) => { if open.load(Ordering::SeqCst) { continue; } None }
                Err(mpsc::RecvTimeoutError::Disconnected) => None,
            };
            let Some(out) = out else { break; };
            let closing = matches!(&out, TunnelOut::Close);
            let res = match out {
                TunnelOut::Json(v) => ws.send(Message::text(v.to_json())).map_err(|e| format!("send failed: {}", e)),
                TunnelOut::Pong(d) => ws.send(Message::Pong(d)).map_err(|e| format!("pong failed: {}", e)),
                TunnelOut::Close => ws.close(None).map_err(|e| format!("close failed: {}", e)),
            };
            if let Err(e) = res {
                if open.load(Ordering::SeqCst) { (log)(format!("workspace tunnel: writer {}", e)); }
                break;
            }
            if closing { break; }
        }
        if let Some(s) = sock {
            if let Err(e) = s.shutdown(Shutdown::Both) {
                if !matches!(e.kind(), io::ErrorKind::NotConnected | io::ErrorKind::BrokenPipe) {
                    (log)(format!("workspace tunnel: writer shutdown failed: {}", e));
                }
            }
        }
    }).map_err(|e| format!("cannot start the tunnel writer thread: {}", e))
}

fn shutdown_logged(sock: &TcpStream, log: &LogFn, what: &str) {
    if let Err(e) = sock.shutdown(Shutdown::Both) {
        if !matches!(e.kind(), io::ErrorKind::NotConnected | io::ErrorKind::BrokenPipe) {
            (log)(format!("workspace tunnel: {} shutdown failed: {}", what, e));
        }
    }
}

fn describe_read_err(e: &WsError) -> String {
    match e {
        WsError::ConnectionClosed | WsError::AlreadyClosed => String::new(),
        WsError::Protocol(tungstenite::error::ProtocolError::ResetWithoutClosingHandshake) => String::new(),
        WsError::Io(ioe) if matches!(ioe.kind(), io::ErrorKind::ConnectionReset | io::ErrorKind::BrokenPipe | io::ErrorKind::UnexpectedEof | io::ErrorKind::NotConnected | io::ErrorKind::TimedOut | io::ErrorKind::WouldBlock) => String::new(),
        other => format!("{}", other),
    }
}

// ---------------------------------------------------------------- Mac mini side: listener + registry

struct TunnelResponse { status: u16, body: String, content_type: String }

struct PeerConn {
    id: String,
    sock: TcpStream,
    tx: mpsc::Sender<TunnelOut>,
    pending: Mutex<std::collections::HashMap<u64, mpsc::SyncSender<TunnelResponse>>>,
    next_id: AtomicU64,
    closed: AtomicBool,
    log: LogFn,
}

impl PeerConn {
    fn request(&self, body: &str, timeout_ms: u64) -> Result<TunnelResponse, String> {
        let (id, rx) = {
            let mut p = lock(&self.pending);
            if self.closed.load(Ordering::SeqCst) { return Err(format!("workspace peer \"{}\" is disconnected", self.id)); }
            if p.len() >= MAX_PENDING_PER_PEER {
                return Err(format!("too many pending workspace requests to peer \"{}\" (limit {})", self.id, MAX_PENDING_PER_PEER));
            }
            let id = self.next_id.fetch_add(1, Ordering::SeqCst);
            let (tx, rx) = mpsc::sync_channel(1);
            p.insert(id, tx);
            (id, rx)
        };
        let msg = obj! { "type" => "workspace_request", "id" => id, "body" => body };
        if let Err(e) = self.tx.send(TunnelOut::Json(msg)) {
            lock(&self.pending).remove(&id);
            return Err(format!("workspace peer \"{}\" connection closed: {}", self.id, e));
        }
        match rx.recv_timeout(Duration::from_millis(timeout_ms.max(1))) {
            Ok(resp) => Ok(resp),
            Err(mpsc::RecvTimeoutError::Timeout) => {
                lock(&self.pending).remove(&id);
                Err(format!("workspace tunnel request to peer \"{}\" timed out after {} ms", self.id, timeout_ms.max(1)))
            }
            Err(mpsc::RecvTimeoutError::Disconnected) => {
                lock(&self.pending).remove(&id);
                Err(format!("workspace peer \"{}\" disconnected before answering", self.id))
            }
        }
    }

    fn deliver(&self, msg: &Value) {
        let Some(id) = msg.get("id").as_u64() else {
            (self.log)(format!("workspace tunnel: peer \"{}\" sent a workspace_response without a numeric id; ignoring", self.id));
            return;
        };
        let status = msg.get("status").as_u64().unwrap_or(0).min(65535) as u16;
        let body = msg.get("body").as_str().unwrap_or("").to_string();
        if body.len() > MAX_TUNNEL_MESSAGE {
            (self.log)(format!("workspace tunnel: peer \"{}\" answered request #{} with an oversized body; dropping it", self.id, id));
            return;
        }
        let content_type = msg.get("contentType").as_str().unwrap_or("").chars().take(128).collect::<String>();
        let waiter = lock(&self.pending).remove(&id);
        match waiter {
            Some(tx) => {
                if tx.send(TunnelResponse { status, body, content_type }).is_err() {
                    // the caller already gave up (timed out); not an error worth failing the connection for
                    (self.log)(format!("workspace tunnel: answer to request #{} arrived after its caller stopped waiting", id));
                }
            }
            None => (self.log)(format!("workspace tunnel: peer \"{}\" answered unknown or late request #{}", self.id, id)),
        }
    }

    fn fail_pending(&self, why: &str) {
        let drained: Vec<(u64, mpsc::SyncSender<TunnelResponse>)> = lock(&self.pending).drain().collect();
        if !drained.is_empty() {
            (self.log)(format!("workspace tunnel: peer \"{}\" {} with {} pending request(s)", self.id, why, drained.len()));
        }
        drop(drained); // dropping the senders wakes the waiting callers with Disconnected
    }

    fn close(&self, why: &str) {
        if self.closed.swap(true, Ordering::SeqCst) { return; }
        self.fail_pending(why);
        shutdown_logged(&self.sock, &self.log, &format!("peer \"{}\"", self.id));
    }
}

/// The Mac mini's connected workspace peers and the `FetchFn` seam over them.
pub struct TunnelRegistry {
    token: String,
    log: LogFn,
    peers: Mutex<std::collections::HashMap<String, Arc<PeerConn>>>,
    conns: Mutex<std::collections::HashMap<u64, TcpStream>>,
    next_conn_id: AtomicU64,
    closed: AtomicBool,
    completed: AtomicU64,
}

impl TunnelRegistry {
    fn new(token: String, log: LogFn) -> Arc<TunnelRegistry> {
        Arc::new(TunnelRegistry {
            token, log, peers: Mutex::new(std::collections::HashMap::new()),
            conns: Mutex::new(std::collections::HashMap::new()), next_conn_id: AtomicU64::new(1),
            closed: AtomicBool::new(false), completed: AtomicU64::new(0),
        })
    }

    pub fn is_connected(&self, peer_id: &str) -> bool {
        lock(&self.peers).get(peer_id).is_some_and(|p| !p.closed.load(Ordering::SeqCst))
    }

    pub fn peer_ids(&self) -> Vec<String> {
        let mut v: Vec<String> = lock(&self.peers).keys().cloned().collect();
        v.sort();
        v
    }

    pub fn pending_count(&self, peer_id: &str) -> usize {
        lock(&self.peers).get(peer_id).map(|p| lock(&p.pending).len()).unwrap_or(0)
    }

    /// Number of tracked raw sockets (for tests / leak checks).
    #[cfg(test)]
    pub(crate) fn tracked_conns(&self) -> usize { lock(&self.conns).len() }

    /// Number of requests the tunnel carried end to end (for tests / diagnostics).
    pub fn completed_requests(&self) -> u64 { self.completed.load(Ordering::SeqCst) }

    fn track_conn(&self, s: &TcpStream) -> Option<u64> {
        let clone = s.try_clone().ok()?;
        let id = self.next_conn_id.fetch_add(1, Ordering::SeqCst);
        lock(&self.conns).insert(id, clone);
        Some(id)
    }

    fn untrack_conn(&self, id: Option<u64>) {
        if let Some(id) = id { lock(&self.conns).remove(&id); }
    }

    fn register(&self, id: &str, root: &str, version: &str, tx: mpsc::Sender<TunnelOut>, sock: TcpStream, peer_addr: &str) -> Result<Arc<PeerConn>, String> {
        if self.closed.load(Ordering::SeqCst) { return Err("the bridge tunnel is closing".into()); }
        let pc = Arc::new(PeerConn {
            id: id.to_string(), sock, tx, pending: Mutex::new(std::collections::HashMap::new()),
            next_id: AtomicU64::new(1), closed: AtomicBool::new(false), log: self.log.clone(),
        });
        let old = lock(&self.peers).insert(id.to_string(), pc.clone());
        if let Some(old) = old {
            if !Arc::ptr_eq(&old, &pc) {
                (self.log)(format!("workspace tunnel: peer \"{}\" reconnected from {}; replacing the older connection", id, peer_addr));
                old.close("was replaced by a newer connection");
            }
        }
        (self.log)(format!("workspace tunnel: peer \"{}\" connected from {} (root {}, bridge {})", id, peer_addr, root, version));
        Ok(pc)
    }

    fn unregister(&self, pc: &Arc<PeerConn>) {
        let removed = {
            let mut g = lock(&self.peers);
            if g.get(&pc.id).is_some_and(|cur| Arc::ptr_eq(cur, pc)) { g.remove(&pc.id); true } else { false }
        };
        if removed { (self.log)(format!("workspace tunnel: peer \"{}\" disconnected", pc.id)); }
    }

    /// The `FetchFn` seam for `RemoteWorkspaceClient`: a `tunnel://<peer-id>...` URL goes over the tunnel.
    pub fn fetch_fn(self: &Arc<Self>) -> FetchFn {
        let reg = self.clone();
        Arc::new(move |req: HttpRequest| reg.fetch(req))
    }

    /// One tunneled request. Auth is checked here in constant time before anything leaves the bridge; the
    /// returned response (or error) never contains the token.
    pub fn fetch(&self, req: HttpRequest) -> Result<HttpResponse, String> {
        if self.closed.load(Ordering::SeqCst) { return Err("the workspace tunnel is closed".into()); }
        let Some(peer_id) = tunnel_peer_id(&req.url) else {
            return Err(format!("not a workspace tunnel URL: {}", req.url.chars().take(80).collect::<String>()));
        };
        if !req.method.eq_ignore_ascii_case("POST") {
            let mut headers = Map::new();
            headers.insert("allow", "POST");
            return Ok(HttpResponse { status: 405, headers, body: String::new() });
        }
        let auth = req.headers.iter().find(|(k, _)| k.eq_ignore_ascii_case("authorization")).map(|(_, v)| v.as_str()).unwrap_or("");
        let given = bearer_token(auth);
        if given.is_empty() || !crypto::timing_safe_eq(given.as_bytes(), self.token.as_bytes()) {
            let mut headers = Map::new();
            headers.insert("www-authenticate", "Bearer");
            return Ok(HttpResponse { status: 401, headers, body: String::new() });
        }
        let Some(body) = req.body else {
            let err = obj! { "jsonrpc" => "2.0", "id" => Value::Null, "error" => obj! { "code" => -32700, "message" => "Parse error" } };
            let mut headers = Map::new();
            headers.insert("content-type", "application/json");
            return Ok(HttpResponse { status: 400, headers, body: err.to_json() });
        };
        if body.len() > MAX_TUNNEL_BODY {
            let err = obj! { "jsonrpc" => "2.0", "id" => Value::Null, "error" => obj! { "code" => -32600, "message" => "Payload Too Large" } };
            let mut headers = Map::new();
            headers.insert("content-type", "application/json");
            return Ok(HttpResponse { status: 413, headers, body: err.to_json() });
        }
        let conn = { lock(&self.peers).get(&peer_id).cloned() };
        let Some(conn) = conn else {
            return Err(format!("no workspace peer \"{}\" is connected to the bridge tunnel", peer_id));
        };
        let resp = conn.request(&body, req.timeout_ms.max(1))?;
        self.completed.fetch_add(1, Ordering::SeqCst);
        let mut headers = Map::new();
        if !resp.content_type.is_empty() { headers.insert("content-type", resp.content_type); }
        Ok(HttpResponse { status: resp.status, headers, body: resp.body })
    }

    fn close(&self) {
        if self.closed.swap(true, Ordering::SeqCst) { return; }
        let peers: Vec<Arc<PeerConn>> = lock(&self.peers).drain().map(|(_, p)| p).collect();
        for p in &peers { p.close("the bridge tunnel is closing"); }
        let conns: Vec<TcpStream> = lock(&self.conns).drain().map(|(_, c)| c).collect();
        for c in &conns { shutdown_logged(c, &self.log, "tunnel connection"); }
    }
}

/// Maps `0.0.0.0:p` -> `127.0.0.1:p` and `[::]:p` -> `[::1]:p` so a close wake-up connect works on
/// IPv4, IPv6-only listeners, and Windows (where connecting to `0.0.0.0` fails with WSAEADDRNOTAVAIL).
pub(super) fn loopback_wake_addr(addr: SocketAddr) -> SocketAddr {
    match addr.ip() {
        std::net::IpAddr::V4(ip) if ip.is_unspecified() => SocketAddr::new(std::net::IpAddr::V4(std::net::Ipv4Addr::LOCALHOST), addr.port()),
        std::net::IpAddr::V6(ip) if ip.is_unspecified() => SocketAddr::new(std::net::IpAddr::V6(std::net::Ipv6Addr::LOCALHOST), addr.port()),
        _ => addr,
    }
}

/// The Mac mini's reverse tunnel listener (opt-in: started only when `workspace.tunnel.listen` is configured).
pub struct TunnelServer {
    addr: SocketAddr,
    registry: Arc<TunnelRegistry>,
    closed: Arc<AtomicBool>,
    log: LogFn,
}

impl TunnelServer {
    pub fn start(listen: &str, token: String, log: LogFn) -> Result<TunnelServer, String> {
        Self::start_with_timeouts(listen, token, REGISTER_TIMEOUT_MS, HANDSHAKE_TIMEOUT, log)
    }

    pub(crate) fn start_with_timeouts(listen: &str, token: String, register_timeout_ms: u64, handshake_timeout: Duration, log: LogFn) -> Result<TunnelServer, String> {
        if !valid_token(&token) { return Err("the tunnel token must be non-empty and must not contain control characters or newlines".into()); }
        let listener = TcpListener::bind(listen).map_err(|e| format!("cannot bind the tunnel listener {}: {}", listen, e))?;
        let addr = listener.local_addr().map_err(|e| format!("cannot read the tunnel listener address: {}", e))?;
        let registry = TunnelRegistry::new(token, log.clone());
        let closed = Arc::new(AtomicBool::new(false));
        let (reg_loop, closed_loop, log_loop) = (registry.clone(), closed.clone(), log.clone());
        rt::spawn("workspace-tunnel", move || {
            for stream in listener.incoming() {
                if closed_loop.load(Ordering::SeqCst) { break; }
                match stream {
                    Ok(stream) => {
                        let reg = reg_loop.clone();
                        rt::spawn("workspace-tunnel-conn", move || serve_conn(reg, stream, register_timeout_ms, handshake_timeout));
                    }
                    Err(e) => (log_loop)(format!("workspace tunnel: accept failed: {}", e)),
                }
            }
        });
        Ok(TunnelServer { addr, registry, closed, log })
    }

    pub fn addr(&self) -> SocketAddr { self.addr }
    pub fn registry(&self) -> Arc<TunnelRegistry> { self.registry.clone() }

    pub fn close(&self) {
        if self.closed.swap(true, Ordering::SeqCst) { return; }
        self.registry.close();
        let wake = loopback_wake_addr(self.addr);
        if let Err(e) = TcpStream::connect(wake) {
            if e.kind() != io::ErrorKind::ConnectionRefused {
                (self.log)(format!("workspace tunnel: could not wake the listener to stop it: {}", e));
            }
        }
    }
}

impl Drop for TunnelServer {
    fn drop(&mut self) { self.close(); }
}

fn reply_http(reg: &TunnelRegistry, w: &mut TcpStream, text: &str) {
    if let Err(e) = w.write_all(text.as_bytes()) {
        (reg.log)(format!("workspace tunnel: could not write an HTTP reply: {}", e));
    }
    if let Err(e) = w.shutdown(Shutdown::Write) {
        if !matches!(e.kind(), io::ErrorKind::NotConnected | io::ErrorKind::BrokenPipe) {
            (reg.log)(format!("workspace tunnel: could not finish an HTTP reply: {}", e));
        }
    }
}

fn serve_conn(reg: Arc<TunnelRegistry>, stream: TcpStream, register_timeout_ms: u64, handshake_timeout: Duration) {
    let peer_addr = stream.peer_addr().map(|a| a.to_string()).unwrap_or_else(|_| "unknown".into());
    if let Err(e) = stream.set_nodelay(true) { (reg.log)(format!("workspace tunnel: could not set no-delay for {}: {}", peer_addr, e)); }
    let conn_id = reg.track_conn(&stream);
    // Bound the HTTP upgrade handshake so a half-open TCP connection cannot hold a thread forever.
    let _ = stream.set_read_timeout(Some(handshake_timeout));
    let _ = stream.set_write_timeout(Some(handshake_timeout));
    let Ok(rs) = stream.try_clone() else {
        (reg.log)(format!("workspace tunnel: could not clone the socket for {}", peer_addr));
        reg.untrack_conn(conn_id);
        return;
    };
    let mut r = BufReader::new(rs);
    let mut w = stream;
    let req = match ws::read_request(&mut r) {
        Ok(Some(req)) => req,
        Ok(None) => { reg.untrack_conn(conn_id); return; }
        Err(e) => {
            (reg.log)(format!("workspace tunnel: bad request from {}: {}", peer_addr, e));
            reg.untrack_conn(conn_id);
            return;
        }
    };
    if req.path() != TUNNEL_PATH {
        reply_http(&reg, &mut w, "HTTP/1.1 404 Not Found\r\ncontent-length: 0\r\nconnection: close\r\n\r\n");
        reg.untrack_conn(conn_id);
        return;
    }
    let auth = req.header("authorization").unwrap_or("").trim();
    let given = bearer_token(auth);
    if given.is_empty() || !crypto::timing_safe_eq(given.as_bytes(), reg.token.as_bytes()) {
        (reg.log)(format!("workspace tunnel: rejected upgrade from {} (bad or missing token)", peer_addr));
        reply_http(&reg, &mut w, "HTTP/1.1 401 Unauthorized\r\nwww-authenticate: Bearer\r\ncontent-length: 0\r\nconnection: close\r\n\r\n");
        reg.untrack_conn(conn_id);
        return;
    }
    let Some(answer) = ws::handshake(&req) else {
        (reg.log)(format!("workspace tunnel: invalid WebSocket upgrade from {}", peer_addr));
        reply_http(&reg, &mut w, "HTTP/1.1 400 Bad Request\r\ncontent-length: 0\r\nconnection: close\r\n\r\n");
        reg.untrack_conn(conn_id);
        return;
    };
    if let Err(e) = w.write_all(answer.as_bytes()) {
        (reg.log)(format!("workspace tunnel: could not answer the upgrade from {}: {}", peer_addr, e));
        reg.untrack_conn(conn_id);
        return;
    }
    let early = r.buffer().to_vec();
    let read_stream = r.into_inner();
    // Clear handshake timeouts once upgraded: liveness is governed by register_timeout_ms and the heartbeat timer.
    let _ = read_stream.set_read_timeout(None);
    let _ = w.set_read_timeout(None);
    let _ = w.set_write_timeout(None);
    let Ok(sock) = w.try_clone() else {
        (reg.log)(format!("workspace tunnel: could not split the socket for {}", peer_addr));
        reg.untrack_conn(conn_id);
        return;
    };
    let last_heard = Arc::new(AtomicU64::new(rt::now_ms()));
    let mut reader = WebSocket::from_partially_read(ReadHalf(read_stream, last_heard.clone()), early, Role::Server, Some(ws_config()));
    let ws = WebSocket::from_raw_socket(WriteHalf(w), Role::Server, Some(ws_config()));
    let (tx, rx) = mpsc::channel::<TunnelOut>();
    let open = Arc::new(AtomicBool::new(true));
    let writer_sock = sock.try_clone().ok();
    let writer = match spawn_writer(ws, rx, open.clone(), reg.log.clone(), writer_sock) {
        Ok(h) => h,
        Err(e) => {
            (reg.log)(format!("workspace tunnel: {}: {}", peer_addr, e));
            shutdown_logged(&sock, &reg.log, &peer_addr);
            reg.untrack_conn(conn_id);
            return;
        }
    };

    let registered = Arc::new(AtomicBool::new(false));
    let reg_timer = {
        let (reg, registered, sock, peer_addr) = (reg.clone(), registered.clone(), sock.try_clone().ok(), peer_addr.clone());
        rt::set_timeout(register_timeout_ms, move || {
            if !registered.load(Ordering::SeqCst) {
                (reg.log)(format!("workspace tunnel: {} did not send workspace_register within {} ms; closing", peer_addr, register_timeout_ms));
                if let Some(s) = &sock { shutdown_logged(s, &reg.log, &peer_addr); }
            }
        })
    };
    let ping_seq = Arc::new(AtomicU64::new(1));
    let hb = {
        let (reg, last_heard, tx, sock, open, peer_addr) = (reg.clone(), last_heard.clone(), tx.clone(), sock.try_clone().ok(), open.clone(), peer_addr.clone());
        rt::set_interval(PING_INTERVAL_MS, move || {
            if !open.load(Ordering::SeqCst) { return; }
            if rt::now_ms().saturating_sub(last_heard.load(Ordering::SeqCst)) > DEAD_AFTER_MS {
                (reg.log)(format!("workspace tunnel: {} stopped answering for {} ms; closing", peer_addr, DEAD_AFTER_MS));
                if let Some(s) = &sock { shutdown_logged(s, &reg.log, &peer_addr); }
                return;
            }
            let id = ping_seq.fetch_add(1, Ordering::SeqCst);
            let msg = obj! { "type" => "ping", "id" => id };
            if let Err(e) = tx.send(TunnelOut::Json(msg)) {
                if open.load(Ordering::SeqCst) { (reg.log)(format!("workspace tunnel: could not queue a ping for {}: {}", peer_addr, e)); }
            }
        })
    };

    let mut peer: Option<Arc<PeerConn>> = None;
    let mut end_reason = String::new();
    loop {
        let msg = match reader.read() {
            Ok(m) => m,
            Err(e) => { end_reason = describe_read_err(&e); break; }
        };
        match msg {
            Message::Text(t) => process_peer_text(&reg, &mut peer, &registered, reg_timer, &peer_addr, t.as_str(), &tx, &sock),
            Message::Binary(b) => process_peer_text(&reg, &mut peer, &registered, reg_timer, &peer_addr, &String::from_utf8_lossy(&b), &tx, &sock),
            Message::Ping(d) => {
                if let Err(e) = tx.send(TunnelOut::Pong(d)) {
                    end_reason = format!("writer closed: {}", e);
                    break;
                }
            }
            Message::Pong(_) => {}
            Message::Close(_) => {
                if let Err(e) = tx.send(TunnelOut::Close) { end_reason = format!("writer closed: {}", e); }
                break;
            }
            Message::Frame(_) => {}
        }
    }
    open.store(false, Ordering::SeqCst);
    rt::clear_timer(hb);
    rt::clear_timer(reg_timer);
    if let Some(p) = peer.take() {
        reg.unregister(&p);
        p.close("connection closed");
    }
    shutdown_logged(&sock, &reg.log, &peer_addr);
    drop(tx);
    if writer.join().is_err() { (reg.log)(format!("workspace tunnel: writer thread for {} panicked", peer_addr)); }
    reg.untrack_conn(conn_id);
    if !end_reason.is_empty() && !reg.closed.load(Ordering::SeqCst) {
        (reg.log)(format!("workspace tunnel: {} closed: {}", peer_addr, end_reason));
    }
}

fn parse_register(msg: &Value) -> Result<(String, String, String), String> {
    let id = msg.get("id").as_str().map(str::trim).unwrap_or("");
    if !valid_peer_id(id) { return Err("id must be 1-64 letters, digits, '.', '_' or '-'".into()); }
    let root = msg.get("root").as_str().unwrap_or("").chars().take(512).collect::<String>();
    let version = msg.get("version").as_str().unwrap_or("").chars().take(64).collect::<String>();
    Ok((id.to_string(), root, version))
}

#[allow(clippy::too_many_arguments)]
fn process_peer_text(reg: &Arc<TunnelRegistry>, peer: &mut Option<Arc<PeerConn>>, registered: &AtomicBool, reg_timer: rt::TimerId, peer_addr: &str, text: &str, tx: &mpsc::Sender<TunnelOut>, sock: &TcpStream) {
    let Ok(msg) = crate::json::parse(text) else {
        (reg.log)(format!("workspace tunnel: {} sent malformed JSON; ignoring", peer_addr));
        return;
    };
    match msg.get("type").as_str().unwrap_or("") {
        "workspace_register" => {
            if peer.is_some() {
                (reg.log)(format!("workspace tunnel: {} sent a second workspace_register; ignoring", peer_addr));
                return;
            }
            match parse_register(&msg) {
                Ok((id, root, version)) => match sock.try_clone() {
                    Ok(cloned) => match reg.register(&id, &root, &version, tx.clone(), cloned, peer_addr) {
                        Ok(pc) => {
                            *peer = Some(pc);
                            registered.store(true, Ordering::SeqCst);
                            rt::clear_timer(reg_timer);
                        }
                        Err(e) => (reg.log)(format!("workspace tunnel: could not register peer \"{}\": {}", id, e)),
                    },
                    Err(e) => (reg.log)(format!("workspace tunnel: could not keep a socket handle for peer \"{}\": {}", id, e)),
                },
                Err(e) => (reg.log)(format!("workspace tunnel: {} sent an invalid workspace_register: {}", peer_addr, e)),
            }
        }
        "workspace_response" => match peer.as_ref() {
            Some(p) => p.deliver(&msg),
            None => (reg.log)(format!("workspace tunnel: {} sent workspace_response before registering; ignoring", peer_addr)),
        },
        "pong" => {}
        other => (reg.log)(format!("workspace tunnel: {} sent unknown message type \"{}\"; ignoring", peer_addr, other)),
    }
}

// ---------------------------------------------------------------- Windows side: outbound client

struct TunnelClientShared {
    closed: AtomicBool,
    sock: Mutex<Option<TcpStream>>,
}

impl TunnelClientShared {
    fn shutdown_socket(&self, log: &LogFn) {
        let sock = lock(&self.sock).take();
        if let Some(s) = sock { shutdown_logged(&s, log, "workspace tunnel client"); }
    }
}

/// The Windows side's outbound tunnel client: connects to the bridge's tunnel listener, registers this
/// workspace root, serves `workspace_request`s through the same MCP code as `POST /mcp`, and reconnects with
/// backoff when the link drops. Dropping or `close()` shuts the socket down and stops the thread.
pub struct TunnelClient {
    root: std::path::PathBuf,
    shared: Arc<TunnelClientShared>,
    log: LogFn,
    supervisor: Mutex<Option<std::thread::JoinHandle<()>>>,
    workspace: Arc<Workspace>,
}

impl TunnelClient {
    pub fn start(root: impl AsRef<Path>, connect_url: &str, token: String, peer_id: String, log: LogFn) -> Result<TunnelClient, String> {
        let workspace = Workspace::new(root)?;
        if !valid_token(&token) { return Err("the tunnel token must be non-empty and must not contain control characters or newlines".into()); }
        if !valid_peer_id(&peer_id) { return Err("the peer id must be 1-64 letters, digits, '.', '_' or '-'".into()); }
        let (authority, path) = parse_ws_url(connect_url)?;
        let root_path = workspace.root().to_path_buf();
        let root_text = workspace.root().to_string_lossy().into_owned();
        let shared = Arc::new(TunnelClientShared { closed: AtomicBool::new(false), sock: Mutex::new(None) });
        let (sup_shared, sup_log) = (shared.clone(), log.clone());
        let workspace = Arc::new(workspace);
        let served = workspace.clone();
        let handle = std::thread::Builder::new().name("workspace-tunnel-client".into()).spawn(move || {
            supervisor_loop(workspace, sup_shared, &authority, &path, &token, &peer_id, &root_text, sup_log);
        }).map_err(|e| format!("cannot start the tunnel client thread: {}", e))?;
        Ok(TunnelClient { root: root_path, shared, log, supervisor: Mutex::new(Some(handle)), workspace: served })
    }

    pub fn root(&self) -> &Path { &self.root }
    /// Stops every command that still runs, in the background too: this program is about to end.
    pub fn stop_commands(&self) { self.workspace.stop_commands(); }

    pub fn close(&self) {
        self.shared.closed.store(true, Ordering::SeqCst);
        self.shared.shutdown_socket(&self.log);
        let handle = lock(&self.supervisor).take();
        if let Some(h) = handle {
            if h.thread().id() != std::thread::current().id() {
                if h.join().is_err() { (self.log)("workspace tunnel: client thread panicked".to_string()); }
            }
        }
    }
}

impl Drop for TunnelClient {
    fn drop(&mut self) { self.close(); }
}

fn supervisor_loop(workspace: Arc<Workspace>, shared: Arc<TunnelClientShared>, authority: &str, path: &str, token: &str, peer_id: &str, root: &str, log: LogFn) {
    let mut backoff = RECONNECT_MIN_MS;
    while !shared.closed.load(Ordering::SeqCst) {
        let started = rt::now_ms();
        let outcome = run_session(&workspace, &shared, authority, path, token, peer_id, root, &log);
        if shared.closed.load(Ordering::SeqCst) { break; }
        match &outcome {
            Ok(()) => (log)("workspace tunnel: disconnected".to_string()),
            Err(e) => (log)(format!("workspace tunnel: {}", e)),
        }
        if rt::now_ms().saturating_sub(started) > 30_000 { backoff = RECONNECT_MIN_MS; }
        // a refused token will not start working by retrying fast
        let refused = matches!(&outcome, Err(e) if e.contains("refused the workspace token"));
        let wait_ms = if refused { RECONNECT_MAX_MS } else { backoff };
        (log)(format!("workspace tunnel: reconnecting in {} ms", wait_ms));
        let until = rt::now_ms().saturating_add(wait_ms);
        while !shared.closed.load(Ordering::SeqCst) && rt::now_ms() < until { rt::sleep_ms(50); }
        backoff = backoff.saturating_mul(2).min(RECONNECT_MAX_MS);
    }
}

fn connect_tcp(authority: &str) -> Result<TcpStream, String> {
    let addrs: Vec<SocketAddr> = authority.to_socket_addrs().map_err(|e| format!("cannot resolve {}: {}", authority, e))?.collect();
    let mut last: Option<io::Error> = None;
    for a in &addrs {
        match TcpStream::connect_timeout(a, CONNECT_TIMEOUT) {
            Ok(s) => return Ok(s),
            Err(e) => last = Some(e),
        }
    }
    Err(match last {
        Some(e) => format!("cannot connect to {}: {}", authority, e),
        None => format!("cannot connect to {}: no address", authority),
    })
}

fn run_session(workspace: &Arc<Workspace>, shared: &Arc<TunnelClientShared>, authority: &str, path: &str, token: &str, peer_id: &str, root: &str, log: &LogFn) -> Result<(), String> {
    let stream = connect_tcp(authority)?;
    if let Err(e) = stream.set_nodelay(true) { (log)(format!("workspace tunnel: could not set no-delay: {}", e)); }
    if shared.closed.load(Ordering::SeqCst) { return Ok(()); }
    let handle = match stream.try_clone() {
        Ok(s) => s,
        Err(e) => return Err(format!("cannot clone the tunnel socket: {}", e)),
    };
    *lock(&shared.sock) = Some(handle);
    let result = session_with_stream(workspace, shared, stream, authority, path, token, peer_id, root, log);
    *lock(&shared.sock) = None;
    result
}

#[allow(clippy::too_many_arguments)]
fn session_with_stream(workspace: &Arc<Workspace>, shared: &Arc<TunnelClientShared>, stream: TcpStream, authority: &str, path: &str, token: &str, peer_id: &str, root: &str, log: &LogFn) -> Result<(), String> {
    // Bound the initial HTTP upgrade exchange so a stalled middlebox/server cannot wedge reconnects forever.
    let _ = stream.set_read_timeout(Some(HANDSHAKE_TIMEOUT));
    let _ = stream.set_write_timeout(Some(HANDSHAKE_TIMEOUT));
    let key = crypto::base64(&crypto::random_bytes(16));
    let request = format!(
        "GET {} HTTP/1.1\r\nHost: {}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {}\r\nSec-WebSocket-Version: 13\r\nAuthorization: Bearer {}\r\n\r\n",
        path, authority, key, token
    );
    let Ok(rs) = stream.try_clone() else { return Err("cannot clone the tunnel socket".into()) };
    let mut r = BufReader::new(rs);
    {
        let mut w = &stream;
        if let Err(e) = w.write_all(request.as_bytes()).and_then(|_| w.flush()) {
            return Err(format!("cannot send the WebSocket upgrade to {}: {}", authority, e));
        }
    }
    let (status, headers) = match ws::read_response(&mut r) {
        Ok(h) => h,
        Err(e) => return Err(format!("no WebSocket answer from {}: {}", authority, e)),
    };
    if status != 101 {
        if status == 401 || status == 403 { return Err(format!("the bridge tunnel refused the workspace token (HTTP {})", status)); }
        return Err(format!("the bridge tunnel answered HTTP {}", status));
    }
    let accept = headers.iter().find(|(k, _)| k.eq_ignore_ascii_case("sec-websocket-accept")).map(|(_, v)| v.as_str()).unwrap_or("");
    if accept != ws::accept_key(&key) { return Err("the bridge tunnel answered with a wrong Sec-WebSocket-Accept".into()); }
    let early = r.buffer().to_vec();
    let read_stream = r.into_inner();
    let _ = read_stream.set_read_timeout(None);
    let _ = stream.set_read_timeout(None);
    let _ = stream.set_write_timeout(None);
    let Ok(w_stream) = stream.try_clone() else { return Err("cannot clone the tunnel socket".into()) };
    let last_heard = Arc::new(AtomicU64::new(rt::now_ms()));
    let mut reader = WebSocket::from_partially_read(ReadHalf(read_stream, last_heard.clone()), early, Role::Client, Some(ws_config()));
    let ws = WebSocket::from_raw_socket(WriteHalf(w_stream), Role::Client, Some(ws_config()));
    let (tx, rx) = mpsc::channel::<TunnelOut>();
    let open = Arc::new(AtomicBool::new(true));
    let writer_sock = stream.try_clone().ok();
    let writer = match spawn_writer(ws, rx, open.clone(), log.clone(), writer_sock) {
        Ok(h) => h,
        Err(e) => {
            shutdown_logged(&stream, log, "workspace tunnel client");
            return Err(e);
        }
    };
    let register = obj! { "type" => "workspace_register", "id" => peer_id, "root" => root, "version" => env!("CARGO_PKG_VERSION") };
    if let Err(e) = tx.send(TunnelOut::Json(register)) {
        open.store(false, Ordering::SeqCst);
        shutdown_logged(&stream, log, "workspace tunnel client");
        drop(tx);
        if writer.join().is_err() { (log)("workspace tunnel: writer thread panicked".to_string()); }
        return Err(format!("cannot send workspace_register: {}", e));
    }
    (log)(format!("workspace tunnel: connected to ws://{}{} as \"{}\" (root {})", authority, path, peer_id, root));

    let hb = {
        let (last_heard, shared, log) = (last_heard.clone(), shared.clone(), log.clone());
        rt::set_interval(PING_INTERVAL_MS, move || {
            if shared.closed.load(Ordering::SeqCst) { return; }
            if rt::now_ms().saturating_sub(last_heard.load(Ordering::SeqCst)) > DEAD_AFTER_MS {
                (log)(format!("workspace tunnel: no message from the bridge for {} ms; reconnecting", DEAD_AFTER_MS));
                shared.shutdown_socket(&log);
            }
        })
    };

    let in_flight = Arc::new(AtomicUsize::new(0));
    let session_cancel = rt::Cancel::new();
    let result: Result<(), String>;
    loop {
        let msg = match reader.read() {
            Ok(m) => m,
            Err(e) => { result = Err(format!("connection lost: {}", e)); break; }
        };
        match msg {
            Message::Text(t) => handle_client_message(workspace, &tx, t.as_str(), &in_flight, &open, &session_cancel, log),
            Message::Binary(b) => handle_client_message(workspace, &tx, &String::from_utf8_lossy(&b), &in_flight, &open, &session_cancel, log),
            Message::Ping(d) => {
                if tx.send(TunnelOut::Pong(d)).is_err() { result = Err("connection lost".into()); break; }
            }
            Message::Pong(_) => {}
            Message::Close(_) => { result = Ok(()); break; }
            Message::Frame(_) => {}
        }
        if shared.closed.load(Ordering::SeqCst) { result = Ok(()); break; }
    }
    open.store(false, Ordering::SeqCst);
    // Cancel every in-flight tool call (e.g. Bash) from this disconnected tunnel session so it does not keep running orphaned.
    session_cancel.cancel();
    rt::clear_timer(hb);
    shutdown_logged(&stream, log, "workspace tunnel client");
    drop(tx);
    if writer.join().is_err() { (log)("workspace tunnel: writer thread panicked".to_string()); }
    result
}

/// Counts a request as in flight while its worker thread runs.
struct InFlight(Arc<AtomicUsize>);
impl Drop for InFlight {
    fn drop(&mut self) { self.0.fetch_sub(1, Ordering::SeqCst); }
}

fn send_response(tx: &mpsc::Sender<TunnelOut>, id: u64, status: u16, body: &str, content_type: &str, open: &AtomicBool, log: &LogFn) {
    let mut msg = obj! { "type" => "workspace_response", "id" => id, "status" => status, "body" => body };
    if !content_type.is_empty() { msg.set("contentType", content_type); }
    if tx.send(TunnelOut::Json(msg)).is_err() {
        if open.load(Ordering::SeqCst) { (log)(format!("workspace tunnel: could not send the answer to request #{}: the connection closed", id)); }
    }
}

fn handle_client_message(workspace: &Arc<Workspace>, tx: &mpsc::Sender<TunnelOut>, text: &str, in_flight: &Arc<AtomicUsize>, open: &Arc<AtomicBool>, session_cancel: &rt::Cancel, log: &LogFn) {
    let Ok(msg) = crate::json::parse(text) else {
        (log)("workspace tunnel: ignoring a malformed message from the bridge".to_string());
        return;
    };
    match msg.get("type").as_str().unwrap_or("") {
        "workspace_request" => {
            let Some(id) = msg.get("id").as_u64() else {
                (log)("workspace tunnel: ignoring a workspace_request without a numeric id".to_string());
                return;
            };
            let Some(body) = msg.get("body").as_str() else {
                (log)(format!("workspace tunnel: request #{} has no string body; answering 400", id));
                send_response(tx, id, 400, "", "", open, log);
                return;
            };
            if body.len() > MAX_TUNNEL_BODY {
                (log)(format!("workspace tunnel: request #{} is too large ({} bytes); answering 413", id, body.len()));
                send_response(tx, id, 413, "", "", open, log);
                return;
            }
            let running = in_flight.fetch_add(1, Ordering::SeqCst) + 1;
            if running > MAX_CONCURRENT_REQUESTS {
                in_flight.fetch_sub(1, Ordering::SeqCst);
                (log)(format!("workspace tunnel: request #{} refused: {} requests are already running", id, MAX_CONCURRENT_REQUESTS));
                send_response(tx, id, 429, "", "", open, log);
                return;
            }
            let (ws, body, tx2, in_flight2, open2, sc2, log2) = (workspace.clone(), body.to_string(), tx.clone(), in_flight.clone(), open.clone(), session_cancel.clone(), log.clone());
            let spawned = std::thread::Builder::new().name(format!("workspace-tunnel-req-{}", id)).spawn(move || {
                let _guard = InFlight(in_flight2);
                let (status, answer, ctype) = handle_body_cancellable(&ws, &body, Some(&sc2));
                send_response(&tx2, id, status, &answer, ctype, &open2, &log2);
            });
            if let Err(e) = spawned {
                in_flight.fetch_sub(1, Ordering::SeqCst);
                (log)(format!("workspace tunnel: could not start a thread for request #{}: {}", id, e));
                send_response(tx, id, 503, "", "", open, log);
            }
        }
        "ping" => {
            let pong = obj! { "type" => "pong", "id" => msg.get("id").clone() };
            if tx.send(TunnelOut::Json(pong)).is_err() {
                if open.load(Ordering::SeqCst) { (log)("workspace tunnel: could not answer a ping: the connection closed".to_string()); }
            }
        }
        "pong" => {}
        other => (log)(format!("workspace tunnel: ignoring unknown message type \"{}\" from the bridge", other)),
    }
}
