//! ~/.leash/config.json, and the addresses the bridge listens on.

use crate::crypto;
use crate::json::{self, Value};
use crate::platform::{self, Platform};
use std::io::Read;
use std::process::{Command, Stdio};

pub const CLAUDE_ADAPTER_PKG: &str = "@agentclientprotocol/claude-agent-acp";
pub const CODEX_ADAPTER_PKG: &str = "@agentclientprotocol/codex-acp";

pub fn config_dir() -> String {
    std::env::var("LEASH_HOME").ok().filter(|s| !s.is_empty()).unwrap_or_else(|| platform::join(Platform::current(), &[&platform::home_dir(), ".leash"]))
}

/// config.json (missing is fine). Fills in token / port / bind and, unless `persist` is false (doctor), writes them back.
/// `agents` is only ever written by add-claude / remove-claude: without it the bridge starts whatever agents it detects
/// (agents.rs), so a fresh install never pins another machine's setup.
pub fn load_config(dir: &str, persist: bool) -> Value {
    let p = platform::join(Platform::current(), &[dir, "config.json"]);
    let mut cfg = std::fs::read_to_string(&p).ok().and_then(|s| json::parse(&s).ok()).filter(|v| v.is_object()).unwrap_or_else(Value::object);
    let mut dirty = false;
    if !cfg.get("token").truthy() { cfg.set("token", crypto::base64url(&crypto::random_bytes(24))); dirty = true; }
    if !cfg.get("port").truthy() { cfg.set("port", 8787); dirty = true; }
    if !cfg.get("bind").truthy() { cfg.set("bind", "auto"); dirty = true; }
    if dirty && persist { let _ = save_config(&cfg, dir); }
    if let Ok(p) = std::env::var("LEASH_PORT") { if !p.is_empty() { cfg.set("port", p.trim().parse::<f64>().unwrap_or(f64::NAN)); } }
    if let Ok(t) = std::env::var("LEASH_TOKEN") { if !t.is_empty() { cfg.set("token", t); } }
    if let Ok(b) = std::env::var("LEASH_BIND") { if !b.is_empty() { cfg.set("bind", b); } }
    cfg
}

pub fn save_config(cfg: &Value, dir: &str) -> std::io::Result<()> {
    std::fs::create_dir_all(dir)?;
    #[cfg(unix)]
    { use std::os::unix::fs::PermissionsExt; let _ = std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700)); }
    let p = platform::join(Platform::current(), &[dir, "config.json"]);
    write_private(&p, &(cfg.to_json_pretty() + "\n"))
}

/// Replace a file only its owner can read: beside it, then over it, and on disk before this returns. Killed at any point,
/// the old file or the new one is there, never half of one.
pub fn replace_private(path: &str, data: &str) -> std::io::Result<()> {
    let tmp = format!("{}.new", path);
    write_private(&tmp, data)?;
    std::fs::OpenOptions::new().write(true).open(&tmp)?.sync_all()?;
    std::fs::rename(&tmp, path)?;
    // the rename itself is in the directory (a directory cannot be opened like this on Windows, nor needs to be)
    #[cfg(unix)]
    if let Some(dir) = std::path::Path::new(path).parent() { std::fs::File::open(dir)?.sync_all()?; }
    Ok(())
}

/// Write a file only its owner can read (mode 0600 when it is created).
pub fn write_private(path: &str, data: &str) -> std::io::Result<()> {
    let mut o = std::fs::OpenOptions::new();
    o.write(true).create(true).truncate(true);
    #[cfg(unix)]
    { use std::os::unix::fs::OpenOptionsExt; o.mode(0o600); }
    use std::io::Write;
    o.open(path)?.write_all(data.as_bytes())
}

/// Claude Code on this machine: claude-agent-acp is found when the bridge starts (agents.rs), so nothing machine-specific is saved.
pub fn local_claude_entry() -> Value { obj! { "id" => "claude", "label" => "Claude Code", "kind" => "claude-local", "quota" => "helper", "maxListed" => 200 } }

/// Codex on this machine: codex-acp is found when the bridge starts. No Turbo: Codex has its own approval modes.
pub fn local_codex_entry() -> Value { obj! { "id" => "codex", "label" => "Codex", "kind" => "codex-local", "quota" => "codex", "turbo" => false } }

/// Agent entry for Claude Code on another host, reached through a command prefix (e.g. ssh -T me@box) or a zsh function
/// from ~/.zshrc (`shell_function`). `repo` is the Leash checkout and `home` the home directory ON THAT HOST; both are
/// required. With neither prefix nor shell function: the local entry.
pub fn claude_agent_config(prefix: Option<Vec<String>>, shell_function: Option<String>, repo: Option<String>, home: Option<String>, code_mode: bool) -> Result<Value, String> {
    if prefix.is_none() && shell_function.is_none() { return Ok(local_claude_entry()); }
    let (Some(repo), Some(home)) = (repo.filter(|s| !s.is_empty()), home.filter(|s| !s.is_empty())) else {
        return Err("a remote Claude Code needs --repo <Leash checkout on that host> and --home <its home directory>".into());
    };
    let run = format!("{}/bridge/remote/run-acp.sh", repo);
    let helper_script = format!("{}/bridge/remote/helper.mjs", repo);
    let mut out = obj! { "id" => "claude", "label" => "Claude Code" };
    match (prefix, shell_function) {
        (Some(p), _) => {
            out.set("command", p[0].as_str());
            let mut args: Vec<String> = p[1..].to_vec();
            args.push(run);
            out.set("args", args);
            let mut helper = p.clone();
            helper.push("node".into());
            helper.push(helper_script);
            out.set("helper", helper);
        }
        (None, Some(f)) => {
            out.set("command", "zsh");
            out.set("args", vec!["-ic".to_string(), format!("{} {}", f, run)]);
            out.set("helper", vec!["zsh".to_string(), "-ic".into(), format!("{} node {} \"$@\"", f, helper_script), "leash-helper".into()]);
        }
        _ => unreachable!(),
    }
    out.set("home", home);
    out.set("quota", "helper");
    out.set("maxListed", 200);
    // resume sessions that were started in Claude Code's (experimental) Code Mode: opt-in, it is a personal setting
    if code_mode { out.set("sessionMeta", obj! { "claudeCode" => obj! { "options" => obj! { "settings" => obj! { "env" => obj! { "CLAUDE_CODE_EXPERIMENTAL_CODE_MODE" => "1" } } } } }); }
    Ok(out)
}

// ------------------------------------------------------------ network interfaces

/// True for Unix loopback interface names (`lo`, `lo0`, `lo1`, …) so private aliases on loopback are not advertised as LAN IPs (BR N7).
fn is_loopback_iface(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    lower == "lo" || lower.strip_prefix("lo").is_some_and(|rest| !rest.is_empty() && rest.chars().all(|c| c.is_ascii_digit()))
}

/// (interface name, IPv4 address, internal) for every interface up.
#[cfg(unix)]
pub fn ipv4_interfaces() -> Vec<(String, [u8; 4], bool)> {
    if_addrs::get_if_addrs().map(|ifs| ifs.into_iter().filter_map(|i| {
        let if_addrs::Interface { name, addr, .. } = i;
        match addr {
            if_addrs::IfAddr::V4(a) => {
                let internal = a.ip.is_loopback() || is_loopback_iface(&name);
                Some((name, a.ip.octets(), internal))
            }
            if_addrs::IfAddr::V6(_) => None,
        }
    }).collect()).unwrap_or_default()
}

/// Windows: what `ipconfig` prints (no adapter API without a crate).
#[cfg(windows)]
pub fn ipv4_interfaces() -> Vec<(String, [u8; 4], bool)> {
    let out = Command::new("ipconfig").output().map(|o| String::from_utf8_lossy(&o.stdout).into_owned()).unwrap_or_default();
    let mut name = String::new();
    let mut v = Vec::new();
    for line in out.lines() {
        if !line.starts_with(' ') && line.trim_end().ends_with(':') { name = line.trim_end().trim_end_matches(':').to_string(); continue; }
        if line.contains("IPv4") {
            if let Some(ip) = line.rsplit(':').next().map(|s| s.trim().trim_end_matches("(Preferred)")) {
                let parts: Vec<u8> = ip.split('.').filter_map(|x| x.parse().ok()).collect();
                if parts.len() == 4 { v.push((name.clone(), [parts[0], parts[1], parts[2], parts[3]], parts[0] == 127)); }
            }
        }
    }
    v
}

fn dotted(a: [u8; 4]) -> String { format!("{}.{}.{}.{}", a[0], a[1], a[2], a[3]) }

fn dedup(v: Vec<String>) -> Vec<String> { let mut out: Vec<String> = Vec::new(); for x in v { if !out.contains(&x) { out.push(x); } } out }

/// IPv4 addresses in the Tailscale CGNAT range 100.64.0.0/10.
pub fn tailscale_ips() -> Vec<String> {
    dedup(ipv4_interfaces().into_iter().filter(|(_, a, _)| a[0] == 100 && (64..=127).contains(&a[1])).map(|(_, a, _)| dotted(a)).collect())
}

/// Private LAN IPv4 addresses (192.168/16, 10/8, 172.16/12), excluding Tailscale and loopback interfaces; en0 / en1 first.
pub fn lan_ips() -> Vec<String> { lan_ips_from(ipv4_interfaces()) }

fn lan_ips_from(ifs: Vec<(String, [u8; 4], bool)>) -> Vec<String> {
    let mut v: Vec<(String, [u8; 4])> = ifs.into_iter()
        .filter(|(n, a, internal)| !internal && !is_loopback_iface(n) && (a[0] == 10 || (a[0] == 192 && a[1] == 168) || (a[0] == 172 && (16..=31).contains(&a[1]))))
        .map(|(n, a, _)| (n, a)).collect();
    v.sort_by(|a, b| (!a.0.starts_with("en")).cmp(&!b.0.starts_with("en")).then_with(|| a.0.to_lowercase().cmp(&b.0.to_lowercase())));
    dedup(v.into_iter().map(|(_, a)| dotted(a)).collect())
}

/// This machine's Tailscale DNS name (`tailscale status --json`), or None.
pub fn tailscale_dns_name() -> Option<String> {
    let candidates = ["tailscale", "/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/usr/local/bin/tailscale", "/opt/homebrew/bin/tailscale", "C:\\Program Files\\Tailscale\\tailscale.exe"];
    for c in candidates {
        let Some(out) = run_with_timeout(c, &["status", "--json"], 4000) else { continue };
        let Ok(j) = json::parse(&out) else { continue };
        let n = j.at(&["Self", "DNSName"]).as_str().map(|s| s.trim_end_matches('.').to_string()).filter(|s| !s.is_empty());
        return n;
    }
    None
}

/// A command's stdout, if it ran and exited 0 within `ms`.
pub fn run_with_timeout(cmd: &str, args: &[&str], ms: u64) -> Option<String> {
    let mut child = Command::new(cmd).args(args).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn().ok()?;
    let mut so = child.stdout.take()?;
    let reader = crate::rt::background("cmd-out", move || { let mut s = String::new(); let _ = so.read_to_string(&mut s); s });
    let start = crate::rt::now_ms();
    loop {
        match child.try_wait() {
            Ok(Some(st)) => { let out = reader.wait(); return if st.success() { Some(out) } else { None }; }
            Ok(None) if crate::rt::now_ms() - start > ms => { let _ = child.kill(); let _ = child.wait(); return None; }
            Ok(None) => crate::rt::sleep_ms(10),
            Err(_) => return None,
        }
    }
}

/// Resolve a bare command name against PATH plus common install locations; unresolved names come back as given.
pub fn resolve_command(cmd: &str) -> String { platform::find_command(cmd).unwrap_or_else(|| cmd.to_string()) }

/// Addresses the bridge listens on: `bind` as configured, or (auto) loopback + Tailscale + the 192.168 LAN.
pub fn bind_hosts(cfg: &Value) -> Vec<String> {
    let bind = cfg.get("bind");
    if bind.as_str() != Some("auto") {
        return bind.to_js_string().split(',').map(|s| s.trim().to_string()).filter(|s| !s.is_empty()).collect();
    }
    // Tailscale (100.64/10) and the home LAN (192.168/16) only, so other interfaces (VPNs, Docker, …) stay closed.
    let mut hosts = tailscale_ips();
    hosts.extend(lan_ips().into_iter().filter(|ip| ip.starts_with("192.168.")));
    // Neither is up yet: fall back to all interfaces so the phone can reach us at all.
    if hosts.is_empty() { return vec!["0.0.0.0".into()]; }
    let mut v = vec!["127.0.0.1".to_string()];
    v.extend(hosts);
    v
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fills_in_and_keeps() {
        let dir = std::env::temp_dir().join(format!("leash-cfg-{}", crypto::random_hex(4)));
        let d = dir.to_string_lossy().into_owned();
        let c = load_config(&d, true);
        assert_eq!(c.get("port").as_f64(), Some(8787.0));
        assert_eq!(c.get("token").as_str().unwrap().len(), 32);
        let again = load_config(&d, true);
        assert_eq!(again.get("token"), c.get("token"));
        let text = std::fs::read_to_string(dir.join("config.json")).unwrap();
        assert!(text.starts_with("{\n  \"token\": "));
        std::fs::remove_dir_all(&dir).unwrap();
        assert_eq!(bind_hosts(&obj! { "bind" => "127.0.0.1, ::1" }), vec!["127.0.0.1", "::1"]);
        assert!(!ipv4_interfaces().is_empty());
        let e = claude_agent_config(Some(vec!["ssh".into(), "-T".into(), "box".into()]), None, Some("/r".into()), Some("/h".into()), false).unwrap();
        assert_eq!(e.to_json(), r#"{"id":"claude","label":"Claude Code","command":"ssh","args":["-T","box","/r/bridge/remote/run-acp.sh"],"helper":["ssh","-T","box","node","/r/bridge/remote/helper.mjs"],"home":"/h","quota":"helper","maxListed":200}"#);
    }

    #[test]
    fn lan_ips_skips_private_aliases_on_loopback_interfaces() {
        let ifs = vec![
            ("lo0".into(), [127, 0, 0, 1], true),
            ("lo0".into(), [10, 200, 10, 1], false),
            ("lo".into(), [10, 0, 0, 1], false),
            ("en0".into(), [192, 168, 1, 20], false),
            ("eth0".into(), [10, 0, 1, 5], false),
        ];
        assert_eq!(lan_ips_from(ifs), vec!["192.168.1.20", "10.0.1.5"]);
    }
}
