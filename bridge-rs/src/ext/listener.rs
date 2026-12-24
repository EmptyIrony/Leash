//! The relay's way in: HTTP on 127.0.0.1, one POST per MCP message, the conversation's key as a bearer token.

use super::host::ExtensionHost;
use crate::hub::LogFn;
use crate::json::{self, Value};
use crate::rt::{self, Cancel};
use crate::ws;
use std::io::{BufReader, Read, Write};
use std::net::{Shutdown, TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Weak};

const MAX_BODY: usize = 4 * 1024 * 1024;

pub struct Listener { pub url: String, port: u16, closed: Arc<AtomicBool> }

impl Listener {
    pub fn start(host: Weak<ExtensionHost>, log: LogFn) -> std::io::Result<Listener> {
        let l = TcpListener::bind("127.0.0.1:0")?;
        let port = l.local_addr()?.port();
        let closed = Arc::new(AtomicBool::new(false));
        let c2 = closed.clone();
        rt::spawn("ext-listen", move || {
            for s in l.incoming() {
                if c2.load(Ordering::SeqCst) { break; }
                let Ok(s) = s else { continue };
                let (host, log) = (host.clone(), log.clone());
                rt::spawn("ext-relay", move || { let Some(h) = host.upgrade() else { return }; serve(&h, s, &log) });
            }
        });
        Ok(Listener { url: format!("http://127.0.0.1:{}/mcp", port), port, closed })
    }

    pub fn close(&self) {
        self.closed.store(true, Ordering::SeqCst);
        let _ = TcpStream::connect(("127.0.0.1", self.port));   // wakes the accept loop
    }
}

fn reply(w: &mut TcpStream, status: u16, body: Option<&Value>) {
    let reason = match status { 200 => "OK", 202 => "Accepted", 400 => "Bad Request", 401 => "Unauthorized", 404 => "Not Found", 413 => "Payload Too Large", _ => "Internal Server Error" };
    let text = body.map(|b| b.to_json()).unwrap_or_default();
    let ctype = if body.is_some() { "content-type: application/json\r\n" } else { "" };
    let raw = format!("HTTP/1.1 {} {}\r\n{}content-length: {}\r\nconnection: close\r\n\r\n{}", status, reason, ctype, text.len(), text);
    let _ = w.write_all(raw.as_bytes());
    let _ = w.flush();
    let _ = w.shutdown(Shutdown::Write);
}

fn serve(host: &Arc<ExtensionHost>, s: TcpStream, log: &LogFn) {
    let Ok(rs) = s.try_clone() else { return };
    let mut r = BufReader::new(rs);
    let mut w = s;
    let Ok(Some(req)) = ws::read_request(&mut r) else { return };
    let len: usize = req.header("content-length").and_then(|v| v.trim().parse().ok()).unwrap_or(0);
    if len > MAX_BODY { return reply(&mut w, 413, None); }
    // Drain the request body before rejecting (401/404): closing a socket with unread bytes sends RST on Windows,
    // which wipes out the buffered HTTP response on the client as WSAECONNRESET (10054).
    let drain = |r: &mut BufReader<TcpStream>| {
        if len > 0 { let _ = std::io::copy(&mut r.by_ref().take(len as u64), &mut std::io::sink()); }
    };
    if req.method != "POST" || req.path() != "/mcp" { drain(&mut r); return reply(&mut w, 404, None); }
    let key = req.header("authorization").and_then(|a| a.strip_prefix("Bearer ")).unwrap_or("").to_string();
    let Some(e) = (if key.is_empty() { None } else { host.by_key(&key) }) else { drain(&mut r); return reply(&mut w, 401, None) };
    let mut body = vec![0u8; len];
    if r.read_exact(&mut body).is_err() { return; }
    let parse_error = obj! { "jsonrpc" => "2.0", "id" => Value::Null, "error" => obj! { "code" => -32700, "message" => "Parse error" } };
    let Ok(m) = json::parse(&String::from_utf8_lossy(&body)) else { return reply(&mut w, 400, Some(&parse_error)) };
    let Some(method) = m.get("method").as_str().filter(|_| m.is_object()).map(String::from) else { return reply(&mut w, 202, None) };   // an answer or junk
    let id = m.get("id").clone();
    if id.is_null() {
        if method == "notifications/cancelled" { host.cancel_call(&format!("{} {}", key, m.at(&["params", "requestId"]).to_json())); }
        return reply(&mut w, 202, None);
    }
    let answer = |w: &mut TcpStream, outcome: Value| {
        let mut out = obj! { "jsonrpc" => "2.0", "id" => id.clone() };
        out.obj_mut().extend(outcome.as_object().unwrap());
        reply(w, 200, Some(&out))
    };
    if method == "initialize" { return answer(&mut w, host.initialize(&e, m.at(&["params", "protocolVersion"]))); }
    let call = format!("{} {}", key, id.to_json());
    let cancel = Cancel::new();
    host.track(call.clone(), Some(cancel.clone()));
    // the relay (or its agent) went away: the tool's Stop
    let done = Arc::new(AtomicBool::new(false));
    if let Ok(mut peer) = w.try_clone() {
        let (cancel, done) = (cancel.clone(), done.clone());
        rt::spawn("ext-relay-watch", move || { let mut b = [0u8; 1]; let _ = peer.read(&mut b); if !done.load(Ordering::SeqCst) { cancel.cancel(); } });
    }
    let p = if m.get("params").is_object() { m.get("params").clone() } else { Value::object() };
    let out = host.mcp(&e, &method, &p, &cancel);
    done.store(true, Ordering::SeqCst);
    host.track(call, None);
    if cancel.is_cancelled() && w.peer_addr().is_err() { log(format!("extensions: relay went away during {}", method)); }
    answer(&mut w, out)
}
