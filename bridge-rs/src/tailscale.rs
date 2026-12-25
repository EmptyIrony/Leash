//! Tailscale peer path lookup for connected clients: direct vs DERP relay (with region code), or local/unknown.
//!
//! Runs `tailscale status --json` off any hub lock or socket thread, with a short timeout and one shared lookup across
//! all connected tailnet clients. Pushes `link_path` only when a client's path changes, and never polls while every
//! tailnet client is off screen (background).

use crate::client::ClientRef;
use crate::json;
use crate::protocol::{self, LinkPathKind, LinkPathPush};
use crate::rt::{self, TimerId};
use std::collections::{HashMap, HashSet};
use std::io::Read;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};
use std::process::{Command, Stdio};
use std::sync::{Arc, Mutex, OnceLock};

/// Initial follow-up check after connect: Tailscale paths often start relayed and upgrade to direct in a few seconds.
pub const SETTLE_MS: u64 = 4_000;
/// Slow steady-state refresh while at least one tailnet client is on screen.
pub const POLL_MS: u64 = 30_000;
/// Total time budget across all CLI candidates for a single probe round.
const TOTAL_TIMEOUT_MS: u64 = 4_000;
/// Per-candidate cap so one wedged binary cannot exhaust the whole budget before the next candidate runs.
const CANDIDATE_TIMEOUT_MS: u64 = 2_500;

/// How a client socket's remote IP should be handled.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RemoteClass {
    /// Loopback or non-tailnet LAN address: no Tailscale lookup needed.
    Local,
    /// Tailscale CGNAT IPv4 (100.64.0.0/10) or Tailscale IPv6 (fd7a:115c:a1e0::/48).
    Tailnet(IpAddr),
    /// Public or unparseable address outside Tailscale.
    Other,
}

/// Normalize IPv4-mapped IPv6 (`::ffff:a.b.c.d`) to IPv4 so dual-stack sockets match IPv4 peer entries.
pub fn normalize_ip(ip: IpAddr) -> IpAddr {
    match ip {
        IpAddr::V6(v6) => match v6.to_ipv4_mapped() {
            Some(v4) => IpAddr::V4(v4),
            None => IpAddr::V6(v6),
        },
        v4 => v4,
    }
}

pub fn parse_ip(raw: &str) -> Option<IpAddr> {
    let trimmed = raw.trim().trim_start_matches('[').trim_end_matches(']');
    // Strip optional IPv6 zone id (`fe80::1%en0`)
    let no_zone = trimmed.split('%').next().unwrap_or(trimmed);
    no_zone.parse::<IpAddr>().ok().map(normalize_ip)
}

fn is_tailscale_v4(ip: Ipv4Addr) -> bool {
    let o = ip.octets();
    o[0] == 100 && (64..=127).contains(&o[1])
}

fn is_tailscale_v6(ip: Ipv6Addr) -> bool {
    let s = ip.segments();
    s[0] == 0xfd7a && s[1] == 0x115c && s[2] == 0xa1e0
}

fn is_local_v4(ip: Ipv4Addr) -> bool {
    ip.is_loopback() || ip.is_private() || ip.is_link_local()
}

fn is_local_v6(ip: Ipv6Addr) -> bool {
    if ip.is_loopback() { return true; }
    let s = ip.segments();
    // fe80::/10 link-local or fc00::/7 unique local (excluding Tailscale's fd7a:115c:a1e0::/48)
    (s[0] & 0xffc0) == 0xfe80 || ((s[0] & 0xfe00) == 0xfc00 && !is_tailscale_v6(ip))
}

pub fn classify_remote(raw: &str) -> RemoteClass {
    let Some(ip) = parse_ip(raw) else { return RemoteClass::Other };
    match ip {
        IpAddr::V4(v4) => {
            if is_tailscale_v4(v4) { RemoteClass::Tailnet(IpAddr::V4(v4)) }
            else if is_local_v4(v4) { RemoteClass::Local }
            else { RemoteClass::Other }
        }
        IpAddr::V6(v6) => {
            if is_tailscale_v6(v6) { RemoteClass::Tailnet(IpAddr::V6(v6)) }
            else if is_local_v6(v6) { RemoteClass::Local }
            else { RemoteClass::Other }
        }
    }
}

/// Parsed snapshot of `tailscale status --json`: maps peer Tailscale IPs (IPv4 & IPv6) to their current path.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct PeerTable {
    self_ips: HashSet<IpAddr>,
    peers: HashMap<IpAddr, LinkPathPush>,
}

impl PeerTable {
    pub fn lookup(&self, ip: IpAddr) -> LinkPathPush {
        let ip = normalize_ip(ip);
        if self.self_ips.contains(&ip) {
            return LinkPathPush { kind: LinkPathKind::Local, relay: None };
        }
        self.peers.get(&ip).cloned().unwrap_or(LinkPathPush { kind: LinkPathKind::Unknown, relay: None })
    }
}

/// Parse `tailscale status --json` output into a [`PeerTable`]. Returns `None` on invalid or non-object JSON.
pub fn parse_status(text: &str) -> Option<PeerTable> {
    let j = json::parse(text).ok()?;
    if !j.is_object() { return None; }
    let mut table = PeerTable::default();
    for v in j.get("TailscaleIPs").items().iter().chain(j.at(&["Self", "TailscaleIPs"]).items().iter()) {
        if let Some(ip) = v.as_str().and_then(parse_ip) {
            table.self_ips.insert(ip);
        }
    }
    if let Some(peers) = j.get("Peer").as_object() {
        for (_, peer) in peers.iter() {
            let peer_relay = peer.get("PeerRelay").as_str().map(str::trim).unwrap_or("");
            let cur_addr = peer.get("CurAddr").as_str().map(str::trim).unwrap_or("");
            let relay = peer.get("Relay").as_str().map(str::trim).unwrap_or("");
            let path = if !peer_relay.is_empty() {
                // Tailscale peer relay (non-DERP): never direct, and do not report a DERP city.
                LinkPathPush { kind: LinkPathKind::Relayed, relay: None }
            } else if !cur_addr.is_empty() {
                LinkPathPush { kind: LinkPathKind::Direct, relay: None }
            } else if !relay.is_empty() {
                LinkPathPush { kind: LinkPathKind::Relayed, relay: Some(relay.to_ascii_lowercase()) }
            } else {
                LinkPathPush { kind: LinkPathKind::Unknown, relay: None }
            };
            for v in peer.get("TailscaleIPs").items() {
                if let Some(ip) = v.as_str().and_then(parse_ip) {
                    table.peers.insert(ip, path.clone());
                }
            }
        }
    }
    Some(table)
}

fn cli_candidates() -> &'static [&'static str] {
    #[cfg(target_os = "macos")]
    {
        &[
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            "/opt/homebrew/bin/tailscale",
            "/usr/local/bin/tailscale",
            "tailscale",
            "/usr/bin/tailscale",
        ]
    }
    #[cfg(windows)]
    {
        &[
            "C:\\Program Files\\Tailscale\\tailscale.exe",
            "C:\\Program Files (x86)\\Tailscale\\tailscale.exe",
            "tailscale.exe",
            "tailscale",
        ]
    }
    #[cfg(not(any(target_os = "macos", windows)))]
    {
        &["/usr/bin/tailscale", "/usr/local/bin/tailscale", "tailscale"]
    }
}

enum CliOutcome {
    Ok(String),
    NotFound,
    Failed,
}

fn run_cli(cmd: &str, args: &[&str], timeout_ms: u64) -> CliOutcome {
    let mut c = Command::new(cmd);
    c.args(args).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null());
    // macOS Tailscale.app/Contents/MacOS/Tailscale is a combined GUI/CLI binary: without a tty/terminal
    // (e.g. under launchd) it attempts to launch the GUI and prints a CLIError unless TAILSCALE_BE_CLI=1 is set.
    #[cfg(target_os = "macos")]
    c.env("TAILSCALE_BE_CLI", "1");
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        c.creation_flags(0x08000000); // CREATE_NO_WINDOW
    }
    let mut child = match c.spawn() {
        Ok(ch) => ch,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return CliOutcome::NotFound,
        Err(_) => return CliOutcome::Failed,
    };
    let Some(mut so) = child.stdout.take() else { let _ = child.kill(); let _ = child.wait(); return CliOutcome::Failed; };
    let reader = rt::background("ts-out", move || {
        let mut s = String::new();
        let _ = so.read_to_string(&mut s);
        s
    });
    let start = rt::now_ms();
    loop {
        match child.try_wait() {
            Ok(Some(st)) => {
                if st.success() {
                    return match reader.wait_timeout(500) {
                        Some(out) => CliOutcome::Ok(out),
                        None => CliOutcome::Failed,
                    };
                }
                return CliOutcome::Failed;
            }
            Ok(None) if rt::now_ms().saturating_sub(start) >= timeout_ms => {
                let _ = child.kill();
                let _ = child.wait();
                return CliOutcome::Failed;
            }
            Ok(None) => rt::sleep_ms(10),
            Err(_) => return CliOutcome::Failed,
        }
    }
}

fn probe_candidates(
    candidates: &[&'static str],
    cache: &Mutex<Option<&'static str>>,
    total_budget_ms: u64,
    per_candidate_ms: u64,
    now_ms: &dyn Fn() -> u64,
    run: &dyn Fn(&str, u64) -> CliOutcome,
) -> Option<PeerTable> {
    let deadline = now_ms().saturating_add(total_budget_ms);
    let cached = *cache.lock().unwrap();

    let try_one = |cmd: &'static str| -> Option<PeerTable> {
        let remaining = deadline.saturating_sub(now_ms());
        if remaining == 0 { return None; }
        let budget = remaining.min(per_candidate_ms);
        match run(cmd, budget) {
            CliOutcome::Ok(out) => parse_status(&out),
            CliOutcome::NotFound | CliOutcome::Failed => None,
        }
    };

    if let Some(cmd) = cached {
        if let Some(tbl) = try_one(cmd) {
            return Some(tbl);
        }
        // Evict a cached candidate that fails or outputs non-JSON so a working fallback can replace it.
        let mut g = cache.lock().unwrap();
        if *g == Some(cmd) { *g = None; }
    }

    for &cmd in candidates {
        if Some(cmd) == cached { continue; }
        if now_ms() >= deadline { break; }
        if let Some(tbl) = try_one(cmd) {
            *cache.lock().unwrap() = Some(cmd);
            return Some(tbl);
        }
    }
    None
}

/// Probe the local `tailscaled` via its CLI. Returns `None` if missing, failed, timed out, or unparseable.
pub fn probe_local() -> Option<PeerTable> {
    static CACHED: OnceLock<Mutex<Option<&'static str>>> = OnceLock::new();
    let cache = CACHED.get_or_init(|| Mutex::new(None));
    probe_candidates(
        cli_candidates(),
        cache,
        TOTAL_TIMEOUT_MS,
        CANDIDATE_TIMEOUT_MS,
        &rt::now_ms,
        &|cmd, timeout_ms| run_cli(cmd, &["status", "--json"], timeout_ms),
    )
}

pub type ProbeFn = Arc<dyn Fn() -> Option<PeerTable> + Send + Sync>;

struct Tracked {
    client: ClientRef,
    ip: IpAddr,
    visible: bool,
    last_sent: Option<LinkPathPush>,
    settle_timer: Option<TimerId>,
}

struct State {
    clients: HashMap<u64, Tracked>,
    in_flight: bool,
    rerun: bool,
    poll_timer: Option<TimerId>,
    closed: bool,
}

/// Tracks connected clients' Tailscale path (direct vs DERP relay) with one shared async lookup and push-only-on-change.
pub struct LinkPathMonitor {
    probe: ProbeFn,
    poll_ms: u64,
    settle_ms: u64,
    state: Mutex<State>,
}

impl LinkPathMonitor {
    pub fn new() -> Arc<Self> {
        Self::with_probe(Arc::new(probe_local), POLL_MS, SETTLE_MS)
    }

    pub fn with_probe(probe: ProbeFn, poll_ms: u64, settle_ms: u64) -> Arc<Self> {
        Arc::new(LinkPathMonitor {
            probe,
            poll_ms,
            settle_ms,
            state: Mutex::new(State {
                clients: HashMap::new(),
                in_flight: false,
                rerun: false,
                poll_timer: None,
                closed: false,
            }),
        })
    }

    /// Called right after a client connects and receives `ready`. Never blocks the caller.
    pub fn on_connect(self: &Arc<Self>, client: &ClientRef, remote: &str) {
        match classify_remote(remote) {
            RemoteClass::Local => {
                client.send(protocol::push("link_path", &LinkPathPush { kind: LinkPathKind::Local, relay: None }));
            }
            RemoteClass::Other => {
                client.send(protocol::push("link_path", &LinkPathPush { kind: LinkPathKind::Unknown, relay: None }));
            }
            RemoteClass::Tailnet(ip) => {
                let cid = client.id;
                let should_poll_timer;
                {
                    let mut g = self.state.lock().unwrap();
                    if g.closed { return; }
                    let settle_timer = if self.settle_ms > 0 {
                        let me = self.clone();
                        Some(rt::set_timeout(self.settle_ms, move || {
                            let visible = {
                                let mut g = me.state.lock().unwrap();
                                match g.clients.get_mut(&cid) {
                                    Some(t) => { t.settle_timer = None; t.visible }
                                    None => false,
                                }
                            };
                            if visible { me.refresh(); }
                        }))
                    } else {
                        None
                    };
                    g.clients.insert(cid, Tracked {
                        client: client.clone(),
                        ip,
                        visible: true,
                        last_sent: None,
                        settle_timer,
                    });
                    should_poll_timer = g.poll_timer.is_none() && self.poll_ms > 0;
                    if should_poll_timer {
                        let me = self.clone();
                        g.poll_timer = Some(rt::set_interval(self.poll_ms, move || me.refresh()));
                    }
                }
                self.refresh();
            }
        }
    }

    /// Client reported presence (`visible: true` on screen, `false` in background).
    pub fn on_presence(self: &Arc<Self>, client_id: u64, visible: bool) {
        let became_visible = {
            let mut g = self.state.lock().unwrap();
            let Some(t) = g.clients.get_mut(&client_id) else { return };
            let was = t.visible;
            t.visible = visible;
            if !visible {
                if let Some(tid) = t.settle_timer.take() { rt::clear_timer(tid); }
            }
            !was && visible
        };
        if became_visible {
            self.refresh();
        }
    }

    pub fn on_disconnect(&self, client_id: u64) {
        let mut g = self.state.lock().unwrap();
        if let Some(t) = g.clients.remove(&client_id) {
            if let Some(tid) = t.settle_timer { rt::clear_timer(tid); }
        }
        if g.clients.is_empty() {
            if let Some(tid) = g.poll_timer.take() { rt::clear_timer(tid); }
        }
    }

    pub fn close(&self) {
        let mut g = self.state.lock().unwrap();
        g.closed = true;
        if let Some(tid) = g.poll_timer.take() { rt::clear_timer(tid); }
        for (_, t) in g.clients.drain() {
            if let Some(tid) = t.settle_timer { rt::clear_timer(tid); }
        }
    }

    /// Run one shared lookup across all visible tailnet clients. Coalesces concurrent triggers.
    pub fn refresh(self: &Arc<Self>) {
        {
            let mut g = self.state.lock().unwrap();
            if g.closed || !g.clients.values().any(|c| c.visible) { return; }
            if g.in_flight {
                g.rerun = true;
                return;
            }
            g.in_flight = true;
            g.rerun = false;
        }
        let me = self.clone();
        rt::spawn("ts-path", move || {
            loop {
                let table = (me.probe)();
                let (to_send, again) = {
                    let mut g = me.state.lock().unwrap();
                    let mut sends = Vec::new();
                    if !g.closed {
                        for t in g.clients.values_mut() {
                            if !t.visible { continue; }
                            let path = table
                                .as_ref()
                                .map(|tbl| tbl.lookup(t.ip))
                                .unwrap_or(LinkPathPush { kind: LinkPathKind::Unknown, relay: None });
                            if t.last_sent.as_ref() != Some(&path) {
                                t.last_sent = Some(path.clone());
                                sends.push((t.client.clone(), path));
                            }
                        }
                    }
                    let again = !g.closed && g.rerun && g.clients.values().any(|c| c.visible);
                    if again { g.rerun = false; } else { g.in_flight = false; }
                    (sends, again)
                };
                for (c, path) in to_send {
                    c.send(protocol::push("link_path", &path));
                }
                if !again { break; }
            }
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::client::Client;
    use crate::json::{Map, Value};
    use std::sync::atomic::{AtomicUsize, Ordering};

    fn fake_client(id: u64) -> (ClientRef, Arc<Mutex<Vec<Value>>>) {
        let sent = Arc::new(Mutex::new(Vec::new()));
        let s2 = sent.clone();
        let c = Client::new(id, Box::new(move |v| s2.lock().unwrap().push(v)), Map::new());
        (c, sent)
    }

    fn wait_len(sent: &Arc<Mutex<Vec<Value>>>, want: usize) {
        let start = rt::now_ms();
        while sent.lock().unwrap().len() < want {
            assert!(rt::now_ms().saturating_sub(start) < 2000, "timed out waiting for {want} frames, got {}", sent.lock().unwrap().len());
            rt::sleep_ms(10);
        }
    }

    #[test]
    fn classifies_local_tailnet_and_other_addresses() {
        assert_eq!(classify_remote("127.0.0.1"), RemoteClass::Local);
        assert_eq!(classify_remote("::1"), RemoteClass::Local);
        assert_eq!(classify_remote("::ffff:127.0.0.1"), RemoteClass::Local);
        assert_eq!(classify_remote("192.168.1.42"), RemoteClass::Local);
        assert_eq!(classify_remote("10.0.0.5"), RemoteClass::Local);
        assert_eq!(classify_remote("172.20.1.9"), RemoteClass::Local);
        assert_eq!(classify_remote("fe80::1%en0"), RemoteClass::Local);
        assert_eq!(classify_remote("fd12:3456::1"), RemoteClass::Local);

        assert_eq!(classify_remote("100.64.0.1"), RemoteClass::Tailnet("100.64.0.1".parse().unwrap()));
        assert_eq!(classify_remote("100.127.255.254"), RemoteClass::Tailnet("100.127.255.254".parse().unwrap()));
        assert_eq!(classify_remote("::ffff:100.100.1.2"), RemoteClass::Tailnet("100.100.1.2".parse().unwrap()));
        assert_eq!(classify_remote("fd7a:115c:a1e0::1234:5678"), RemoteClass::Tailnet("fd7a:115c:a1e0::1234:5678".parse().unwrap()));

        assert_eq!(classify_remote("100.63.255.255"), RemoteClass::Other);
        assert_eq!(classify_remote("100.128.0.1"), RemoteClass::Other);
        assert_eq!(classify_remote("8.8.8.8"), RemoteClass::Other);
        assert_eq!(classify_remote(""), RemoteClass::Other);
        assert_eq!(classify_remote("not-an-ip"), RemoteClass::Other);
    }

    #[test]
    fn parses_tailscale_status_json_direct_relayed_missing_ipv6_and_garbage() {
        let sample = r#"{
            "TailscaleIPs": ["100.64.0.10", "fd7a:115c:a1e0::10"],
            "Self": { "TailscaleIPs": ["100.64.0.10", "fd7a:115c:a1e0::10"] },
            "Peer": {
                "nodekey:direct": {
                    "TailscaleIPs": ["100.64.1.2", "fd7a:115c:a1e0:0:0:0:1:2"],
                    "CurAddr": "203.0.113.5:41641",
                    "Relay": "hkg"
                },
                "nodekey:relayed": {
                    "TailscaleIPs": ["100.64.1.3", "fd7a:115c:a1e0::1:3"],
                    "CurAddr": "",
                    "Relay": "TOK"
                },
                "nodekey:empty": {
                    "TailscaleIPs": ["100.64.1.4"],
                    "CurAddr": "",
                    "Relay": ""
                },
                "nodekey:peerrelay": {
                    "TailscaleIPs": ["100.64.1.5"],
                    "CurAddr": "",
                    "Relay": "hkg",
                    "PeerRelay": "198.51.100.10:40000:vni:1"
                },
                "nodekey:peerrelay_with_curaddr": {
                    "TailscaleIPs": ["100.64.1.6"],
                    "CurAddr": "203.0.113.8:41641",
                    "Relay": "tok",
                    "PeerRelay": "198.51.100.11:40000:vni:2"
                }
            }
        }"#;
        let tbl = parse_status(sample).expect("valid status");
        assert_eq!(tbl.lookup("100.64.0.10".parse().unwrap()), LinkPathPush { kind: LinkPathKind::Local, relay: None });
        assert_eq!(tbl.lookup("fd7a:115c:a1e0::10".parse().unwrap()), LinkPathPush { kind: LinkPathKind::Local, relay: None });
        assert_eq!(tbl.lookup("100.64.1.2".parse().unwrap()), LinkPathPush { kind: LinkPathKind::Direct, relay: None });
        assert_eq!(tbl.lookup("fd7a:115c:a1e0::1:2".parse().unwrap()), LinkPathPush { kind: LinkPathKind::Direct, relay: None });
        assert_eq!(tbl.lookup("100.64.1.3".parse().unwrap()), LinkPathPush { kind: LinkPathKind::Relayed, relay: Some("tok".into()) });
        assert_eq!(tbl.lookup("fd7a:115c:a1e0::1:3".parse().unwrap()), LinkPathPush { kind: LinkPathKind::Relayed, relay: Some("tok".into()) });
        assert_eq!(tbl.lookup("100.64.1.4".parse().unwrap()), LinkPathPush { kind: LinkPathKind::Unknown, relay: None });
        assert_eq!(tbl.lookup("100.64.1.5".parse().unwrap()), LinkPathPush { kind: LinkPathKind::Relayed, relay: None });
        assert_eq!(tbl.lookup("100.64.1.6".parse().unwrap()), LinkPathPush { kind: LinkPathKind::Relayed, relay: None });
        assert_eq!(tbl.lookup("100.64.9.9".parse().unwrap()), LinkPathPush { kind: LinkPathKind::Unknown, relay: None });

        assert_eq!(parse_status("not json at all"), None);
        assert_eq!(parse_status("[]"), None);
        assert_eq!(parse_status(""), None);
    }

    #[test]
    fn cli_missing_and_timeout_are_handled_quietly() {
        assert!(matches!(run_cli("__nonexistent_tailscale_bin_xyz__", &["status", "--json"], 200), CliOutcome::NotFound));
        #[cfg(unix)]
        assert!(matches!(run_cli("/bin/sleep", &["5"], 60), CliOutcome::Failed));
        #[cfg(target_os = "macos")]
        assert!(matches!(run_cli("/usr/bin/printenv", &["TAILSCALE_BE_CLI"], 500), CliOutcome::Ok(ref s) if s.trim() == "1"));
    }

    #[test]
    fn probe_candidates_falls_back_on_failure_evicts_stale_cache_and_bounds_total_time() {
        use std::sync::atomic::AtomicU64;

        let ok_json = r#"{"Peer":{"a":{"TailscaleIPs":["100.64.5.1"],"CurAddr":"203.0.113.5:41641","Relay":"hkg"}}}"#;
        let candidates: &[&'static str] = &["bad_exit", "gui_text", "good_bin", "backup_bin"];
        let cache: Mutex<Option<&'static str>> = Mutex::new(None);
        let clock = AtomicU64::new(1_000);
        let tried = Mutex::new(Vec::<(String, u64)>::new());

        // First candidate fails, second exits 0 with GUI error text (non-JSON); third succeeds and is cached.
        let res = probe_candidates(
            candidates,
            &cache,
            4_000,
            2_500,
            &|| clock.load(Ordering::SeqCst),
            &|cmd, budget| {
                tried.lock().unwrap().push((cmd.to_string(), budget));
                clock.fetch_add(100, Ordering::SeqCst);
                match cmd {
                    "bad_exit" => CliOutcome::Failed,
                    "gui_text" => CliOutcome::Ok("The Tailscale GUI failed to start".into()),
                    "good_bin" => CliOutcome::Ok(ok_json.into()),
                    _ => CliOutcome::NotFound,
                }
            },
        );
        assert_eq!(res.unwrap().lookup("100.64.5.1".parse().unwrap()), LinkPathPush { kind: LinkPathKind::Direct, relay: None });
        assert_eq!(*cache.lock().unwrap(), Some("good_bin"));
        assert_eq!(tried.lock().unwrap().iter().map(|(c, _)| c.as_str()).collect::<Vec<_>>(), vec!["bad_exit", "gui_text", "good_bin"]);

        // Now cached `good_bin` starts failing: cache is dropped and `backup_bin` takes over without re-trying `good_bin`.
        tried.lock().unwrap().clear();
        let res2 = probe_candidates(
            candidates,
            &cache,
            4_000,
            2_500,
            &|| clock.load(Ordering::SeqCst),
            &|cmd, budget| {
                tried.lock().unwrap().push((cmd.to_string(), budget));
                clock.fetch_add(50, Ordering::SeqCst);
                match cmd {
                    "good_bin" => CliOutcome::Failed,
                    "backup_bin" => CliOutcome::Ok(ok_json.into()),
                    _ => CliOutcome::Failed,
                }
            },
        );
        assert!(res2.is_some());
        assert_eq!(*cache.lock().unwrap(), Some("backup_bin"));
        let order: Vec<String> = tried.lock().unwrap().iter().map(|(c, _)| c.clone()).collect();
        assert_eq!(order, vec!["good_bin", "bad_exit", "gui_text", "backup_bin"]);

        // Total time budget caps each candidate and stops once exhausted; failing cached entry is cleared.
        tried.lock().unwrap().clear();
        let res3 = probe_candidates(
            candidates,
            &cache,
            4_000,
            2_500,
            &|| clock.load(Ordering::SeqCst),
            &|cmd, budget| {
                tried.lock().unwrap().push((cmd.to_string(), budget));
                clock.fetch_add(budget, Ordering::SeqCst);
                CliOutcome::Failed
            },
        );
        assert!(res3.is_none());
        assert_eq!(*cache.lock().unwrap(), None, "failing cached binary must be evicted");
        assert_eq!(
            *tried.lock().unwrap(),
            vec![("backup_bin".to_string(), 2_500), ("bad_exit".to_string(), 1_500)],
            "second candidate gets remaining budget and loop stops once 4000 ms budget is spent"
        );
    }

    #[test]
    fn pushes_only_on_change_and_skips_lookups_when_off_screen() {
        let calls = Arc::new(AtomicUsize::new(0));
        let relayed = parse_status(r#"{"Peer":{"a":{"TailscaleIPs":["100.64.2.1"],"CurAddr":"","Relay":"hkg"}}}"#).unwrap();
        let direct = parse_status(r#"{"Peer":{"a":{"TailscaleIPs":["100.64.2.1"],"CurAddr":"198.51.100.2:1234","Relay":"hkg"}}}"#).unwrap();
        let current = Arc::new(Mutex::new(Some(relayed)));
        let calls_c = calls.clone();
        let current_c = current.clone();
        let mon = LinkPathMonitor::with_probe(
            Arc::new(move || {
                calls_c.fetch_add(1, Ordering::SeqCst);
                current_c.lock().unwrap().clone()
            }),
            50, // fast poll for test
            0,
        );

        let (c1, sent1) = fake_client(1);
        mon.on_connect(&c1, "100.64.2.1");
        wait_len(&sent1, 1);
        assert_eq!(sent1.lock().unwrap()[0], obj! { "op" => "link_path", "kind" => "relayed", "relay" => "hkg" });

        // Multiple polls with unchanged result push nothing more.
        rt::sleep_ms(140);
        assert!(calls.load(Ordering::SeqCst) >= 2, "periodic poll ran while on screen");
        assert_eq!(sent1.lock().unwrap().len(), 1, "no duplicate push when path unchanged");

        // Move off screen: polls must stop calling the probe.
        mon.on_presence(1, false);
        rt::sleep_ms(30);
        let calls_when_bg = calls.load(Ordering::SeqCst);
        rt::sleep_ms(140);
        assert_eq!(calls.load(Ordering::SeqCst), calls_when_bg, "no lookups while client is off screen");

        // Upgrade to direct and return to screen: triggers lookup and pushes the new path once.
        *current.lock().unwrap() = Some(direct);
        mon.on_presence(1, true);
        wait_len(&sent1, 2);
        assert_eq!(sent1.lock().unwrap()[1], obj! { "op" => "link_path", "kind" => "direct" });

        // Probe failure (None) transitions cleanly to unknown without panicking.
        *current.lock().unwrap() = None;
        wait_len(&sent1, 3);
        assert_eq!(sent1.lock().unwrap()[2], obj! { "op" => "link_path", "kind" => "unknown" });

        mon.on_disconnect(1);
        mon.close();
    }

    #[test]
    fn settle_check_catches_derp_to_direct_and_shares_one_lookup() {
        let calls = Arc::new(AtomicUsize::new(0));
        let calls_c = calls.clone();
        let mon = LinkPathMonitor::with_probe(
            Arc::new(move || {
                let n = calls_c.fetch_add(1, Ordering::SeqCst);
                if n == 0 {
                    parse_status(r#"{"Peer":{"a":{"TailscaleIPs":["100.64.3.1"],"CurAddr":"","Relay":"sfo"},"b":{"TailscaleIPs":["100.64.3.2"],"CurAddr":"","Relay":"tok"}}}"#)
                } else {
                    parse_status(r#"{"Peer":{"a":{"TailscaleIPs":["100.64.3.1"],"CurAddr":"203.0.113.9:9999","Relay":"sfo"},"b":{"TailscaleIPs":["100.64.3.2"],"CurAddr":"","Relay":"tok"}}}"#)
                }
            }),
            0,  // disable periodic poll; test settle timer only
            60, // settle after 60 ms
        );

        let (c1, sent1) = fake_client(1);
        let (c2, sent2) = fake_client(2);
        mon.on_connect(&c1, "100.64.3.1");
        mon.on_connect(&c2, "100.64.3.2");
        wait_len(&sent1, 2); // relayed -> direct after settle
        wait_len(&sent2, 1); // relayed only (unchanged on settle)
        assert_eq!(sent1.lock().unwrap()[0], obj! { "op" => "link_path", "kind" => "relayed", "relay" => "sfo" });
        assert_eq!(sent1.lock().unwrap()[1], obj! { "op" => "link_path", "kind" => "direct" });
        assert_eq!(sent2.lock().unwrap().len(), 1);
        assert_eq!(sent2.lock().unwrap()[0], obj! { "op" => "link_path", "kind" => "relayed", "relay" => "tok" });
        mon.close();
    }

    #[test]
    fn local_clients_never_trigger_tailscale_probe() {
        let calls = Arc::new(AtomicUsize::new(0));
        let calls_c = calls.clone();
        let mon = LinkPathMonitor::with_probe(
            Arc::new(move || { calls_c.fetch_add(1, Ordering::SeqCst); None }),
            30,
            30,
        );
        let (c, sent) = fake_client(1);
        mon.on_connect(&c, "127.0.0.1");
        assert_eq!(sent.lock().unwrap().len(), 1);
        assert_eq!(sent.lock().unwrap()[0], obj! { "op" => "link_path", "kind" => "local" });
        rt::sleep_ms(80);
        assert_eq!(calls.load(Ordering::SeqCst), 0);
        mon.close();
    }
}
