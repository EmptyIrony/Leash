//! `leash-bridge mcp-relay`: the stdio MCP server the bridge hands to an agent that cannot take MCP servers over ACP
//! (agy, Codex). Each message it reads goes to the bridge (POST LEASH_MCP_URL with LEASH_MCP_KEY, listener.rs) and
//! each answer comes back on stdout. It keeps no state and holds no secret but the key of its one conversation.

use crate::json::{self, Value};
use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpStream;
use std::sync::{Arc, Mutex};
use std::time::Duration;

pub type Out = Arc<Mutex<dyn Write + Send>>;

/// A loopback POST; (status, body). Only what listener.rs answers: http://127.0.0.1:port/path, connection: close.
pub fn post(url: &str, key: &str, body: &str) -> std::io::Result<(u16, String)> {
    let rest = url.strip_prefix("http://").ok_or_else(|| std::io::Error::other("not an http:// URL"))?;
    let (addr, path) = rest.split_once('/').map(|(a, p)| (a, format!("/{}", p))).unwrap_or((rest, "/".into()));
    let mut s = TcpStream::connect(addr)?;
    s.set_read_timeout(Some(Duration::from_secs(24 * 3600)))?;
    write!(s, "POST {} HTTP/1.1\r\nhost: {}\r\ncontent-type: application/json\r\nauthorization: Bearer {}\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{}", path, addr, key, body.len(), body)?;
    s.flush()?;
    let mut r = BufReader::new(s);
    let mut line = String::new();
    r.read_line(&mut line)?;
    let status = line.split(' ').nth(1).and_then(|c| c.parse().ok()).ok_or_else(|| std::io::Error::other("bad status line"))?;
    let mut len: Option<usize> = None;
    loop {
        line.clear();
        if r.read_line(&mut line)? == 0 { break; }
        let l = line.trim_end();
        if l.is_empty() { break; }
        if let Some((k, v)) = l.split_once(':') { if k.eq_ignore_ascii_case("content-length") { len = v.trim().parse().ok(); } }
    }
    let mut buf = Vec::new();
    match len { Some(n) => { buf.resize(n, 0); r.read_exact(&mut buf)?; } None => { r.read_to_end(&mut buf)?; } }
    Ok((status, String::from_utf8_lossy(&buf).into_owned()))
}

fn emit(out: &Out, m: &Value) { let mut w = out.lock().unwrap(); let _ = writeln!(w, "{}", m.to_json()); let _ = w.flush(); }
fn fail(out: &Out, id: &Value, message: String) { emit(out, &obj! { "jsonrpc" => "2.0", "id" => id.clone(), "error" => obj! { "code" => -32603, "message" => message } }); }

fn forward(url: &str, key: &str, line: &str, out: &Out) {
    let Ok(m) = json::parse(line) else {
        return emit(out, &obj! { "jsonrpc" => "2.0", "id" => Value::Null, "error" => obj! { "code" => -32700, "message" => "Parse error" } });
    };
    let request = m.get("method").is_string() && m.has_val("id");
    let (status, body) = match post(url, key, line) {
        Ok(r) => r,
        Err(e) => {
            let code = if e.kind() == std::io::ErrorKind::ConnectionRefused { "ECONNREFUSED".to_string() } else { e.to_string() };
            if request { fail(out, m.get("id"), format!("the Leash bridge could not be reached ({})", code)); }
            return;
        }
    };
    if !request { return; }
    let answer = json::parse(&body).ok();
    if let Some(a) = answer.filter(|a| a.get("id") == m.get("id")) { emit(out, &a); }
    else if status == 401 { fail(out, m.get("id"), "the Leash bridge no longer knows this conversation's key (it restarted): reload the conversation".into()); }
    else {
        let tail: String = if body.is_empty() { String::new() } else { format!(": {}", body.chars().take(200).collect::<String>()) };
        fail(out, m.get("id"), format!("the Leash bridge answered HTTP {}{}", status, tail));
    }
}

/// Relays every line of `input` until it ends, then waits for the answers still on their way.
pub fn run(url: &str, key: &str, input: impl BufRead, out: Out) {
    let mut inflight = vec![];
    for line in input.lines() {
        let Ok(line) = line else { break };
        if line.trim().is_empty() { continue; }
        let (url, key, out) = (url.to_string(), key.to_string(), out.clone());
        inflight.push(std::thread::Builder::new().name("mcp-relay".into()).spawn(move || forward(&url, &key, &line, &out)).unwrap());
        inflight.retain(|h| !h.is_finished());
    }
    for h in inflight { let _ = h.join(); }
}

/// The command: LEASH_MCP_URL and LEASH_MCP_KEY from the environment; exit code.
pub fn main() -> i32 {
    let (Ok(url), Ok(key)) = (std::env::var("LEASH_MCP_URL"), std::env::var("LEASH_MCP_KEY")) else {
        eprintln!("leash mcp relay: LEASH_MCP_URL and LEASH_MCP_KEY are required");
        return 2;
    };
    run(&url, &key, std::io::stdin().lock(), Arc::new(Mutex::new(std::io::stdout())));
    0
}
