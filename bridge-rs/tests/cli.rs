//! The real binary, end to end: `leash-bridge serve` with the Node bridge's mock agent, a phone over a WebSocket,
//! then SIGTERM (on Unix). Also doctor and pair against the same config.

use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpStream;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

const BIN: &str = env!("CARGO_BIN_EXE_leash-bridge");
fn node() -> String { std::env::var("LEASH_NODE").unwrap_or_else(|_| if std::path::Path::new("/opt/node22/bin/node").exists() { "/opt/node22/bin/node".into() } else { "node".into() }) }
fn mock() -> String { format!("{}/tests/fixtures/mock-agent.mjs", env!("CARGO_MANIFEST_DIR")) }

fn home(tag: &str) -> String {
    let h = std::env::temp_dir().join(format!("leash-cli-{}-{}", tag, std::process::id())).to_string_lossy().into_owned();
    let _ = std::fs::remove_dir_all(&h);
    std::fs::create_dir_all(format!("{}/.leash", h)).unwrap();
    // serde_json escapes the paths: on Windows they hold backslashes
    let cfg = serde_json::json!({"token": "sekrit", "port": 8787, "bind": "127.0.0.1",
        "agents": [{"id": "mock", "label": "Mock", "command": node(), "args": [mock()]}]});
    std::fs::write(format!("{}/.leash/config.json", h), cfg.to_string()).unwrap();
    h
}
fn cmd(h: &str, args: &[&str]) -> Command {
    let mut c = Command::new(BIN);
    c.args(args).env("HOME", h).env("USERPROFILE", h).env_remove("LEASH_LOG_FILE").env_remove("LEASH_PORT").env_remove("LEASH_HOME");
    c
}
fn free_port() -> u16 { std::net::TcpListener::bind(("127.0.0.1", 0)).unwrap().local_addr().unwrap().port() }
/// kills the bridge if the test fails halfway
struct Kill(std::process::Child);
impl Drop for Kill { fn drop(&mut self) { let _ = self.0.kill(); let _ = self.0.wait(); } }

type Phone = tungstenite::WebSocket<TcpStream>;
fn ws_send(s: &mut Phone, text: &str) { s.send(tungstenite::Message::text(text)).unwrap(); }
fn ws_text_until(s: &mut Phone, needle: &str) -> String {
    loop { if let tungstenite::Message::Text(t) = s.read().unwrap() { if t.as_str().contains(needle) { return t.as_str().to_string(); } } }
}

#[test]
fn serve_takes_a_phone_and_stops_on_sigterm() {
    let h = home("serve");
    let mut child = Kill(cmd(&h, &["serve"]).env("LEASH_PORT", free_port().to_string()).stdout(Stdio::piped()).stderr(Stdio::inherit()).spawn().unwrap());
    // the bridge's output, read on a thread of its own so a bridge that goes quiet fails the test instead of hanging it
    let (tx, lines) = std::sync::mpsc::channel::<String>();
    let stdout = child.0.stdout.take().unwrap();
    std::thread::spawn(move || { for l in BufReader::new(stdout).lines().map_while(Result::ok) { eprintln!("bridge: {}", l); if tx.send(l).is_err() { break; } } });
    let (mut port, mut seen) = (0u16, Vec::new());
    let start = Instant::now();
    while port == 0 {
        let left = Duration::from_secs(30).saturating_sub(start.elapsed());
        let Ok(l) = lines.recv_timeout(left) else { panic!("no \"listening on\" within 30 s (or the bridge exited): {:?}", seen) };
        if let Some(p) = l.split("listening on 127.0.0.1:").nth(1) { port = p.trim().parse().unwrap(); }
        seen.push(l);
    }
    assert!(seen.iter().any(|l| l.contains("agents from config: mock")), "{:?}", seen);
    // health
    let mut hs = TcpStream::connect(("127.0.0.1", port)).unwrap();
    hs.set_read_timeout(Some(Duration::from_secs(10))).unwrap();
    hs.write_all(b"GET /health HTTP/1.1\r\nHost: x\r\n\r\n").unwrap();
    // read by hand: what came before a read failed says whether the answer or only the close went missing
    let mut got = Vec::new();
    let mut buf = [0u8; 512];
    let health_err = loop {
        match hs.read(&mut buf) { Ok(0) => break None, Ok(n) => got.extend_from_slice(&buf[..n]), Err(e) => break Some(e) }
    };
    let body = String::from_utf8_lossy(&got).into_owned();
    assert!(health_err.is_none() && body.contains(r#""name":"leash-bridge""#), "/health: {:?} after {:?}; bridge said {:?}", health_err, body, std::iter::from_fn(|| lines.try_recv().ok()).collect::<Vec<_>>());
    // a phone: ready, a new session, a prompt that streams and ends
    let mut s = TcpStream::connect(("127.0.0.1", port)).unwrap();
    s.set_read_timeout(Some(Duration::from_secs(20))).unwrap();
    s.write_all(b"GET /ws?token=sekrit HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n").unwrap();
    let mut head = Vec::new();
    let mut b = [0u8; 1];
    while !head.ends_with(b"\r\n\r\n") { s.read_exact(&mut b).unwrap(); head.push(b[0]); }
    assert!(head.starts_with(b"HTTP/1.1 101"));
    let mut s = tungstenite::WebSocket::from_raw_socket(s, tungstenite::protocol::Role::Client, None);
    let ready = ws_text_until(&mut s, r#""op":"ready""#);
    assert!(ready.contains(r#""mock""#), "{}", ready);
    // the agent starts in the background: ask until it is up
    let mut r = String::new();
    for i in 1..100 {
        ws_send(&mut s, &serde_json::json!({"op": "call", "id": 100 + i, "method": "session/new", "params": {"cwd": h, "agentId": "mock"}}).to_string());
        r = ws_text_until(&mut s, &format!(r#""id":{}"#, 100 + i));
        if !r.contains("not ready") { break; }
        std::thread::sleep(Duration::from_millis(100));
    }
    let sid = r.split(r#""sessionId":""#).nth(1).and_then(|x| x.split('"').next()).unwrap_or_else(|| panic!("{}", r)).to_string();
    ws_send(&mut s, &format!(r#"{{"op":"call","id":2,"method":"session/prompt","params":{{"id":"p1","sessionId":"{}","prompt":[{{"type":"text","text":"hi"}}]}}}}"#, sid));
    ws_text_until(&mut s, r#""op":"update""#);
    assert!(ws_text_until(&mut s, r#""id":2"#).contains("end_turn"));
    // SIGTERM: a clean shutdown
    #[cfg(unix)]
    {
        use nix::sys::signal::{kill, Signal};
        use nix::unistd::Pid;
        kill(Pid::from_raw(child.0.id() as i32), Signal::SIGTERM).unwrap();
        let rest: Vec<String> = std::iter::from_fn(|| lines.recv_timeout(Duration::from_secs(20)).ok()).collect();
        assert!(rest.iter().any(|l| l.contains("shutting down")), "{:?}", rest);
        assert!(child.0.wait().unwrap().success());
    }
    // Windows has no SIGTERM to send another process (Ctrl+C reaches only a shared console), so the clean
    // shutdown is checked on Unix alone; here the bridge is stopped with its tree: killing it alone would leave
    // its agent running, holding the console the test runs in
    #[cfg(not(unix))]
    {
        drop(lines);
        let _ = Command::new("taskkill").args(["/pid", &child.0.id().to_string(), "/T", "/F"]).stdout(Stdio::null()).stderr(Stdio::null()).status();
        let _ = child.0.wait();
    }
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
    // the host is whatever this machine's tailscale or LAN address is (127.0.0.1 when it has none)
    let url = out.lines().find_map(|l| l.split("url  : ").nth(1)).unwrap_or_else(|| panic!("{}", out));
    assert!(url.starts_with("leash://pair?host=") && url.contains("&port=8787&token=sekrit"), "{}", out);
    let v = cmd(&h, &["--version"]).output().unwrap();
    assert!(v.status.success());
    assert!(String::from_utf8_lossy(&v.stdout).starts_with("leash-bridge "));
    let u = cmd(&h, &["nope"]).output().unwrap();
    assert_eq!(u.status.code(), Some(2));
    assert!(String::from_utf8_lossy(&u.stderr).starts_with("usage: leash-bridge"));
    let _ = std::fs::remove_dir_all(&h);
}

#[cfg(unix)]
#[test]
fn sigterm_shutdown_waits_for_sigkill_escalation_on_stuck_agent() {
    use nix::sys::signal::{kill, Signal};
    use nix::unistd::Pid;
    use std::os::unix::fs::PermissionsExt;

    let h = std::env::temp_dir().join(format!("leash-cli-stuck-{}", std::process::id())).to_string_lossy().into_owned();
    let _ = std::fs::remove_dir_all(&h);
    std::fs::create_dir_all(format!("{}/.leash", h)).unwrap();
    let pid_file = format!("{}/pids.txt", h);
    let script = format!("{}/stuck-agent.sh", h);
    // Ignores SIGTERM (and ignores stdin EOF) while holding a grandchild sleep so only the 2 s SIGKILL escalation kills it.
    std::fs::write(&script, format!(
        "#!/bin/sh\ntrap '' TERM\nsleep 60 &\nGC=$!\necho \"$$ $GC\" > \"{}\"\nwhile true; do sleep 1; done\n",
        pid_file
    )).unwrap();
    std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o755)).unwrap();
    let cfg = serde_json::json!({"token": "sekrit", "port": 8787, "bind": "127.0.0.1",
        "agents": [{"id": "stuck", "label": "Stuck", "command": "/bin/sh", "args": [script]}]});
    std::fs::write(format!("{}/.leash/config.json", h), cfg.to_string()).unwrap();

    let mut child = Kill(cmd(&h, &["serve"]).env("LEASH_PORT", free_port().to_string()).stdout(Stdio::piped()).stderr(Stdio::inherit()).spawn().unwrap());
    let (tx, lines) = std::sync::mpsc::channel::<String>();
    let stdout = child.0.stdout.take().unwrap();
    std::thread::spawn(move || { for l in BufReader::new(stdout).lines().map_while(Result::ok) { if tx.send(l).is_err() { break; } } });
    let start = Instant::now();
    let mut ready = false;
    while !ready && start.elapsed() < Duration::from_secs(15) {
        if let Ok(l) = lines.recv_timeout(Duration::from_millis(200)) && l.contains("listening on") { ready = true; }
    }
    assert!(ready, "bridge did not start listening");
    let wait_pids = Instant::now();
    while !std::path::Path::new(&pid_file).exists() && wait_pids.elapsed() < Duration::from_secs(10) {
        std::thread::sleep(Duration::from_millis(20));
    }
    let raw = std::fs::read_to_string(&pid_file).expect("stuck agent wrote pids");
    let parts: Vec<i32> = raw.split_whitespace().map(|s| s.parse().unwrap()).collect();
    let (agent_pid, gc_pid) = (parts[0], parts[1]);
    assert!(kill(Pid::from_raw(agent_pid), None).is_ok());
    assert!(kill(Pid::from_raw(gc_pid), None).is_ok());

    // SIGTERM the bridge: serve() must wait for SIGKILL escalation (~2 s) so neither child nor grandchild outlives it.
    kill(Pid::from_raw(child.0.id() as i32), Signal::SIGTERM).unwrap();
    assert!(child.0.wait().unwrap().success());
    std::thread::sleep(Duration::from_millis(100));
    let agent_alive = kill(Pid::from_raw(agent_pid), None).is_ok();
    let gc_alive = kill(Pid::from_raw(gc_pid), None).is_ok();
    if agent_alive { let _ = kill(Pid::from_raw(agent_pid), Signal::SIGKILL); }
    if gc_alive { let _ = kill(Pid::from_raw(gc_pid), Signal::SIGKILL); }
    let _ = std::fs::remove_dir_all(&h);
    assert!(!agent_alive, "stuck agent pid {} survived bridge shutdown", agent_pid);
    assert!(!gc_alive, "grandchild pid {} survived bridge shutdown", gc_pid);
}
