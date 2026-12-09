//! The real binary, end to end: `leash-bridge serve` with the Node bridge's mock agent, a phone over a raw WebSocket,
//! then SIGTERM. Also doctor and pair against the same config.

use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpStream;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

const BIN: &str = env!("CARGO_BIN_EXE_leash-bridge");
fn node() -> String { std::env::var("LEASH_NODE").unwrap_or_else(|_| if std::path::Path::new("/opt/node22/bin/node").exists() { "/opt/node22/bin/node".into() } else { "node".into() }) }
fn mock() -> String { format!("{}/../bridge/test/mock-agent.mjs", env!("CARGO_MANIFEST_DIR")) }

fn home(tag: &str) -> String {
    let h = std::env::temp_dir().join(format!("leash-cli-{}-{}", tag, std::process::id())).to_string_lossy().into_owned();
    let _ = std::fs::remove_dir_all(&h);
    std::fs::create_dir_all(format!("{}/.leash", h)).unwrap();
    let cfg = format!(r#"{{"token":"sekrit","port":8787,"bind":"127.0.0.1","agents":[{{"id":"mock","label":"Mock","command":"{}","args":["{}"]}}]}}"#, node(), mock());
    std::fs::write(format!("{}/.leash/config.json", h), cfg).unwrap();
    h
}
fn cmd(h: &str, args: &[&str]) -> Command {
    let mut c = Command::new(BIN);
    c.args(args).env("HOME", h).env("USERPROFILE", h).env("LEASH_NODE", node()).env_remove("LEASH_LOG_FILE").env_remove("LEASH_PORT").env_remove("LEASH_HOME");
    c
}
fn free_port() -> u16 { std::net::TcpListener::bind(("127.0.0.1", 0)).unwrap().local_addr().unwrap().port() }
/// kills the bridge if the test fails halfway
struct Kill(std::process::Child);
impl Drop for Kill { fn drop(&mut self) { let _ = self.0.kill(); let _ = self.0.wait(); } }

fn ws_frame(s: &mut TcpStream) -> (u8, Vec<u8>) {
    let mut h = [0u8; 2];
    s.read_exact(&mut h).unwrap();
    let mut len = (h[1] & 0x7f) as u64;
    if len == 126 { let mut b = [0u8; 2]; s.read_exact(&mut b).unwrap(); len = u16::from_be_bytes(b) as u64; }
    else if len == 127 { let mut b = [0u8; 8]; s.read_exact(&mut b).unwrap(); len = u64::from_be_bytes(b); }
    let mut d = vec![0u8; len as usize];
    s.read_exact(&mut d).unwrap();
    (h[0] & 0x0f, d)
}
fn ws_send(s: &mut TcpStream, text: &str) {
    let p = text.as_bytes();
    let mut f = vec![0x81u8];
    if p.len() < 126 { f.push(0x80 | p.len() as u8); } else { f.push(0x80 | 126); f.extend((p.len() as u16).to_be_bytes()); }
    let mask = [1u8, 2, 3, 4];
    f.extend(mask);
    f.extend(p.iter().enumerate().map(|(i, b)| b ^ mask[i % 4]));
    s.write_all(&f).unwrap();
}
fn ws_text_until(s: &mut TcpStream, needle: &str) -> String {
    loop { let (op, d) = ws_frame(s); if op == 1 { let t = String::from_utf8(d).unwrap(); if t.contains(needle) { return t; } } }
}

#[test]
fn serve_takes_a_phone_and_stops_on_sigterm() {
    let h = home("serve");
    let mut child = Kill(cmd(&h, &["serve"]).env("LEASH_PORT", free_port().to_string()).stdout(Stdio::piped()).stderr(Stdio::inherit()).spawn().unwrap());
    let mut lines = BufReader::new(child.0.stdout.take().unwrap()).lines();
    let (mut port, mut seen) = (0u16, Vec::new());
    let start = Instant::now();
    while port == 0 && start.elapsed() < Duration::from_secs(20) {
        let l = lines.next().unwrap().unwrap();
        if let Some(p) = l.split("listening on 127.0.0.1:").nth(1) { port = p.trim().parse().unwrap(); }
        seen.push(l);
    }
    assert!(port > 0, "{:?}", seen);
    assert!(seen.iter().any(|l| l.contains("agents from config: mock")), "{:?}", seen);
    // health
    let mut hs = TcpStream::connect(("127.0.0.1", port)).unwrap();
    hs.write_all(b"GET /health HTTP/1.1\r\nHost: x\r\n\r\n").unwrap();
    let mut body = String::new();
    hs.read_to_string(&mut body).unwrap();
    assert!(body.contains(r#""name":"leash-bridge""#), "{}", body);
    // a phone: ready, a new session, a prompt that streams and ends
    let mut s = TcpStream::connect(("127.0.0.1", port)).unwrap();
    s.set_read_timeout(Some(Duration::from_secs(20))).unwrap();
    s.write_all(b"GET /ws?token=sekrit HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n").unwrap();
    let mut head = Vec::new();
    let mut b = [0u8; 1];
    while !head.ends_with(b"\r\n\r\n") { s.read_exact(&mut b).unwrap(); head.push(b[0]); }
    assert!(head.starts_with(b"HTTP/1.1 101"));
    let ready = ws_text_until(&mut s, r#""op":"ready""#);
    assert!(ready.contains(r#""mock""#), "{}", ready);
    // the agent starts in the background: ask until it is up
    let mut r = String::new();
    for i in 1..100 {
        ws_send(&mut s, &format!(r#"{{"op":"call","id":{},"method":"session/new","params":{{"cwd":"/tmp","agentId":"mock"}}}}"#, 100 + i));
        r = ws_text_until(&mut s, &format!(r#""id":{}"#, 100 + i));
        if !r.contains("not ready") { break; }
        std::thread::sleep(Duration::from_millis(100));
    }
    let sid = r.split(r#""sessionId":""#).nth(1).and_then(|x| x.split('"').next()).unwrap_or_else(|| panic!("{}", r)).to_string();
    ws_send(&mut s, &format!(r#"{{"op":"call","id":2,"method":"session/prompt","params":{{"sessionId":"{}","prompt":[{{"type":"text","text":"hi"}}]}}}}"#, sid));
    ws_text_until(&mut s, r#""op":"update""#);
    assert!(ws_text_until(&mut s, r#""id":2"#).contains("end_turn"));
    // SIGTERM: a clean shutdown
    unsafe extern "C" { fn kill(pid: i32, sig: i32) -> i32; }
    unsafe { kill(child.0.id() as i32, 15); }
    let rest: Vec<String> = lines.map_while(Result::ok).collect();
    assert!(rest.iter().any(|l| l.contains("shutting down")), "{:?}", rest);
    assert!(child.0.wait().unwrap().success());
    let _ = std::fs::remove_dir_all(&h);
}

#[test]
fn doctor_pair_and_bad_commands() {
    let h = home("doctor");
    let d = cmd(&h, &["doctor"]).output().unwrap();
    let out = String::from_utf8_lossy(&d.stdout);
    assert!(out.starts_with("Leash bridge doctor"), "{}", out);
    assert!(out.contains("[ok] mock (Mock)") || out.contains("mock (Mock)"), "{}", out);
    let p = cmd(&h, &["pair"]).output().unwrap();
    let out = String::from_utf8_lossy(&p.stdout);
    assert!(p.status.success());
    assert!(out.contains("leash://pair?host=127.0.0.1&port=8787&token=sekrit"), "{}", out);
    let u = cmd(&h, &["nope"]).output().unwrap();
    assert_eq!(u.status.code(), Some(2));
    assert!(String::from_utf8_lossy(&u.stderr).starts_with("usage: leash-bridge"));
    let _ = std::fs::remove_dir_all(&h);
}
