//! The command line: serve (default), doctor, pair, rotate, quota, bark, add-/remove- agents, and the two helpers the
//! bridge runs itself (mcp-relay for agents without MCP over ACP, quota-sink for agy's statusLine on Windows).

use crate::agents::{self, detected_entries, plan_agents, Deps};
use crate::config::{self, claude_agent_config, load_config, local_codex_entry, save_config};
use crate::json::Value;
use crate::platform::{self, Platform};
use crate::rt;
use std::io::Write;
use std::sync::{Arc, OnceLock};

mod pair;
mod serve;
pub(crate) use serve::wait_until_stopped;

pub const USAGE: &str = "usage: leash-bridge [serve|doctor|pair|rotate|quota|bark [key|off|encrypt [key|off]]|add-claude [--fn f|prefix…] [--repo p --home h]|add-agy [command]|add-codex|remove-claude|remove-codex|workspace --root dir [--bind addr | --connect ws-url] [--id peer] [--token token]|version]";

// ---------------------------------------------------------------- output

static LOG_FILE: OnceLock<Option<String>> = OnceLock::new();

/// A background run with no console (the Windows scheduled task) sets LEASH_LOG_FILE: everything printed also goes there.
fn init_log_file() {
    LOG_FILE.get_or_init(|| {
        let f = std::env::var("LEASH_LOG_FILE").ok().filter(|s| !s.is_empty())?;
        if std::fs::metadata(&f).map(|m| m.len() > 5 << 20).unwrap_or(false) { let _ = std::fs::rename(&f, format!("{}.1", f)); }
        Some(f)
    });
}
fn to_file(line: &str) {
    if let Some(Some(f)) = LOG_FILE.get() {
        if let Ok(mut h) = std::fs::OpenOptions::new().create(true).append(true).open(f) { let _ = writeln!(h, "{}", line); }
    }
}
// a closed stdout (a service with no console, a pipe whose reader went away) must not stop the bridge
pub fn out(line: impl AsRef<str>) { let _ = writeln!(std::io::stdout().lock(), "{}", line.as_ref()); to_file(line.as_ref()); }
pub fn err(line: impl AsRef<str>) { let _ = writeln!(std::io::stderr().lock(), "{}", line.as_ref()); to_file(line.as_ref()); }
fn ts() -> String { rt::iso_time(rt::now_ms()).replace('T', " ").chars().take(19).collect() }
pub fn log(line: impl AsRef<str>) { out(format!("{} {}", ts(), line.as_ref())); }
pub fn log_fn() -> crate::hub::LogFn { Arc::new(|s: String| log(s)) }

// ---------------------------------------------------------------- this machine

/// Standalone release binaries carry bridge/remote/helper.mjs inside the executable and materialize it under
/// `<config_dir>/bridge/remote/helper.mjs` when no repository checkout is found alongside the binary.
pub const EMBEDDED_HELPER: &str = include_str!("../../../bridge/remote/helper.mjs");

fn materialize_embedded_helper(bridge_root: &str) -> std::io::Result<String> {
    let p = Platform::current();
    let remote_dir = platform::join(p, &[bridge_root, "remote"]);
    let helper_path = platform::join(p, &[&remote_dir, "helper.mjs"]);
    let current = std::fs::read_to_string(&helper_path).ok();
    if current.as_deref() != Some(EMBEDDED_HELPER) {
        std::fs::create_dir_all(&remote_dir)?;
        std::fs::write(&helper_path, EMBEDDED_HELPER)?;
    }
    Ok(helper_path)
}

/// The bridge's JS folder (bridge/): remote/helper.mjs, and adapters installed next to it. $LEASH_BRIDGE_DIR, or the
/// nearest folder above this binary that holds remote/helper.mjs or bridge/remote/helper.mjs, or `<config_dir>/bridge`
/// populated from the embedded helper script when running as a standalone binary.
pub fn bridge_dir() -> String { bridge_dir_for(&config::config_dir(), true) }

fn bridge_dir_for(cfg_dir: &str, persist: bool) -> String {
    if let Ok(d) = std::env::var("LEASH_BRIDGE_DIR") { if !d.is_empty() { return d; } }
    let p = Platform::current();
    let exe = std::env::current_exe().ok();
    let mut dir = exe.as_ref().and_then(|e| e.parent()).map(|d| d.to_path_buf());
    while let Some(d) = dir {
        let s = d.to_string_lossy().into_owned();
        for cand in [platform::join(p, &[&s, "bridge"]), s.clone()] {
            if platform::exists(&platform::join(p, &[&cand, "remote", "helper.mjs"])) { return cand; }
        }
        dir = d.parent().map(|x| x.to_path_buf());
    }
    let fallback = platform::join(p, &[cfg_dir, "bridge"]);
    if persist {
        if let Err(e) = materialize_embedded_helper(&fallback) {
            err(format!("cannot write embedded helper.mjs under {}: {}", fallback, e));
        }
    }
    fallback
}

pub fn system_deps() -> Deps { system_deps_for(&config::config_dir(), true) }

fn system_deps_for(cfg_dir: &str, persist: bool) -> Deps {
    // doctor (persist false) never writes: it reports the built-in Bun without unpacking it
    let bun = crate::runtime::locate(cfg_dir, persist, &|m| err(m));
    Deps::system(bun, &bridge_dir_for(cfg_dir, persist))
}

/// Windows: a double-click in Explorer gives the bridge a console of its own, which closes when it exits. On a failure
/// keep it open so the reason can be read (not for the background task, which logs to LEASH_LOG_FILE).
#[cfg(windows)]
pub fn hold_console_on_failure(code: i32) {
    use std::io::IsTerminal;
    if code == 0 || std::env::var_os("LEASH_LOG_FILE").is_some() || !std::io::stdin().is_terminal() || !std::io::stdout().is_terminal() { return; }
    // A console created for this process alone (a double-click in Explorer) closes when the bridge exits; a console
    // shared with a terminal the user started us from stays open. The wrapper hands back a fixed four-slot buffer
    // with the unused slots zero, so count the pids it filled in.
    let alone = win32console::console::WinConsole::get_process_list()
        .map(|pids| pids.iter().filter(|&&pid| pid != 0).count() == 1)
        .unwrap_or(false);
    if alone {
        err("Press Enter to close this window.");
        let _ = std::io::stdin().read_line(&mut String::new());
    }
}
#[cfg(not(windows))]
pub fn hold_console_on_failure(_: i32) {}

fn this_exe() -> String { std::env::current_exe().map(|p| p.to_string_lossy().into_owned()).unwrap_or_else(|_| "leash-bridge".into()) }

// ---------------------------------------------------------------- entry

pub fn run(args: Vec<String>) -> i32 {
    let cmd = args.first().cloned().unwrap_or_else(|| "serve".into());
    // the two the bridge starts itself: no config, no log file
    if cmd == "mcp-relay" { return crate::ext::relay::main(); }
    if cmd == "quota-sink" { return args.get(1).map(|f| crate::quota::sink_main(f)).unwrap_or(2); }
    if cmd == "workspace" { return crate::workspace::cli_main(&args[1..]); }
    if matches!(cmd.as_str(), "version" | "--version" | "-V") {
        out(format!("leash-bridge {}", crate::hub::BRIDGE_VERSION));
        return 0;
    }
    init_log_file();
    let dir = config::config_dir();
    let persist = cmd != "doctor";
    let cfg = load_config(&dir, persist);   // doctor never writes anything
    let d = system_deps_for(&dir, persist);
    let rest = &args[1.min(args.len())..];
    match cmd.as_str() {
        "doctor" => serve::doctor(&cfg, &d),
        "pair" => { pair::print_pairing(&cfg, &d); 0 }
        "rotate" => {
            let mut cfg = cfg;
            cfg.set("token", crate::crypto::base64url(&crate::crypto::random_bytes(24)));
            if let Err(e) = save_config(&cfg, &dir) { err(e.to_string()); return 1; }
            out(format!("new token written to {}", d.config_path));
            pair::print_pairing(&cfg, &d);
            0
        }
        "add-claude" => add_claude(cfg, &d, rest),
        "add-agy" => {
            let mut entry = agents::default_agy_entry(&d);
            if let Some(c) = rest.first() { entry.set("command", c.as_str()); }
            let mut list = vec![entry.clone()];
            list.extend(agent_list(&cfg, &d).into_iter().filter(|a| a.get("id").str_or_empty() != "agy"));
            write_agents(cfg, list, &d);
            out(format!("agy agent written to {} \n{}", d.config_path, entry.to_json_pretty()));
            0
        }
        "add-codex" => {
            let entry = local_codex_entry();
            let mut list: Vec<Value> = agent_list(&cfg, &d).into_iter().filter(|a| a.get("id").str_or_empty() != "codex").collect();
            list.push(entry.clone());
            let cfg = write_agents(cfg, list, &d);
            out(format!("codex agent written to {} \n{}", d.config_path, entry.to_json_pretty()));
            if let Some(p) = plan_agents(&cfg, &d).ok().and_then(|p| p.agents.into_iter().find(|a| a.id == "codex")).filter(|p| !p.ok) { out(format!("\nNot usable yet: {}", p.hint.unwrap_or_default())); }
            out("Restart the bridge to pick it up.");
            0
        }
        "remove-claude" | "remove-codex" => {
            let id = &cmd["remove-".len()..];
            let list = agent_list(&cfg, &d).into_iter().filter(|a| a.get("id").str_or_empty() != id).collect();
            write_agents(cfg, list, &d);
            out("removed");
            0
        }
        "quota" => serve::quota(&cfg, &d),
        "bark" => bark(cfg, &d, rest),
        "serve" => serve::serve(cfg, d),
        _ => { err(USAGE); 2 }
    }
}

/// The agents to write to config.json: its explicit list, or what is detected now (an explicit list is authoritative from then on).
fn agent_list(cfg: &Value, d: &Deps) -> Vec<Value> {
    let list = cfg.get("agents").items();
    if !list.is_empty() { return list.to_vec(); }
    plan_agents(cfg, d).map(|p| detected_entries(&p)).unwrap_or_default()
}

fn write_agents(mut cfg: Value, list: Vec<Value>, d: &Deps) -> Value {
    cfg.set("agents", Value::Array(list));
    if let Err(e) = save_config(&cfg, &platform::dirname(Platform::current(), &d.config_path)) { err(format!("cannot write {}: {}", d.config_path, e)); }
    cfg
}

/// add-claude                                          Claude Code on THIS computer (claude-agent-acp)
/// add-claude --fn <zsh function> --repo <Leash checkout there> --home <its home> [--code-mode]
/// add-claude --repo <path> --home <home> [--code-mode] ssh -T me@box     (a plain command prefix)
fn add_claude(cfg: Value, d: &Deps, args: &[String]) -> i32 {
    let mut rest: Vec<String> = args.to_vec();
    let (mut fun, mut repo, mut home, mut code_mode) = (None, None, None, false);
    while rest.first().is_some_and(|a| a.starts_with("--")) {
        let f = rest.remove(0);
        match f.as_str() {
            "--code-mode" => code_mode = true,
            "--fn" | "--repo" | "--home" if !rest.is_empty() => { let v = Some(rest.remove(0)); match f.as_str() { "--fn" => fun = v, "--repo" => repo = v, _ => home = v } }
            _ => { err(format!("unknown or incomplete option {}", f)); return 2; }
        }
    }
    let entry = match claude_agent_config((!rest.is_empty()).then_some(rest), fun, repo, home, code_mode) { Ok(e) => e, Err(e) => { err(e); return 2; } };
    let before: Vec<Value> = agent_list(&cfg, d).into_iter().filter(|a| a.get("id").str_or_empty() != "claude").collect();
    let had_agy = before.iter().any(|a| a.get("id").str_or_empty() == "agy");
    let mut list = before;
    list.push(entry.clone());
    let cfg = write_agents(cfg, list, d);
    out(format!("claude agent written to {}", d.config_path));
    out(entry.to_json_pretty());
    if let Some(p) = plan_agents(&cfg, d).ok().and_then(|p| p.agents.into_iter().find(|a| a.id == "claude")).filter(|p| !p.ok) { out(format!("\nNot usable yet: {}", p.hint.unwrap_or_default())); }
    if !had_agy { out("\nNote: agy was not found on this computer, so it is not in the list. After installing it: leash-bridge add-agy"); }
    out("Restart the bridge to pick it up.");
    0
}

/// bark                         send a test notification with the current config
/// bark <key|bark URL> [server] set the device key (the URL the Bark app shows works too), then test
/// bark off                     turn notifications off
/// bark encrypt [key|off]       end-to-end encryption (no key: generate one), then test
fn bark(mut cfg: Value, d: &Deps, args: &[String]) -> i32 {
    use crate::notify::settings::{bark_settings, new_cipher_key, parse_bark_arg, valid_cipher_key};
    let dir = platform::dirname(Platform::current(), &d.config_path);
    let save = |cfg: &Value| { if let Err(e) = save_config(cfg, &dir) { err(e.to_string()); } };
    let arg = args.first().map(String::as_str);
    match arg {
        Some("off") => { cfg.obj_mut().remove("bark"); save(&cfg); out("bark notifications off"); return 0; }
        Some("encrypt") => {
            let given = args.get(1).cloned();
            if !cfg.get("bark").get("key").truthy() { err("set the device key first: leash-bridge bark <key>"); return 2; }
            if given.as_deref() == Some("off") { cfg.get_mut("bark").unwrap().obj_mut().remove("encrypt"); save(&cfg); out("bark encryption off"); return 0; }
            let key = given.clone().unwrap_or_else(new_cipher_key);
            if !valid_cipher_key(&Value::from(key.as_str())) { err("key must be 16, 24 or 32 ASCII characters (AES-128/192/256)"); return 2; }
            cfg.get_mut("bark").unwrap().set("encrypt", key.as_str());
            save(&cfg);
            out(format!("bark encryption key written to {}", d.config_path));
            out(format!("In Bark: 推送加密 / Push Encryption → AES{}, CBC, pkcs7, IV: any 16 characters (each push sends its own)", key.len() * 8));
            if given.is_none() { out(format!("Key: {}", key)); }
        }
        Some(a) => {
            let (key, server) = match parse_bark_arg(a, args.get(1).map(String::as_str)) { Ok(x) => x, Err(e) => { err(e); return 2; } };
            let mut b = if cfg.get("bark").is_object() { cfg.get("bark").clone() } else { Value::object() };
            b.set("key", key);
            if let Some(s) = server { b.set("server", s); }
            cfg.set("bark", b);
            save(&cfg);
            out(format!("bark key written to {}", d.config_path));
        }
        None => {}
    }
    let bs = match bark_settings(cfg.get("bark")) { Ok(Some(b)) => b, Ok(None) => { err("no bark key configured: leash-bridge bark <key>"); return 2; } Err(e) => { err(e); return 2; } };
    let Some(sc) = d.bun.as_ref().map(|b| crate::ext::Sidecar::start(&b.path, &platform::process_env(), Arc::new(|_| {}))) else { err("test notification FAILED: Bark is reached over HTTPS, which needs Bun (this build carries none and there is none on PATH)"); return 1; };
    let encrypted = bs.encrypt.is_some();
    let ok = crate::notify::BarkNotifier::new(bs, Arc::new(Vec::new), sc.fetch_fn(), Arc::new(|m: String| err(m))).test();
    sc.stop();
    out(if ok { format!("test notification sent{}", if encrypted { " (encrypted: \"Decryption Failed\" on the phone means the key in Bark does not match)" } else { "" }) } else { "test notification FAILED".into() });
    if ok { 0 } else { 1 }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn embedded_helper_materializes_and_refreshes_stale_copy() {
        let root = std::env::temp_dir().join(format!("leash-helper-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let root_str = root.to_string_lossy().into_owned();

        let written = materialize_embedded_helper(&root_str).unwrap();
        assert_eq!(std::fs::read_to_string(&written).unwrap(), EMBEDDED_HELPER);

        std::fs::write(&written, "// stale").unwrap();
        materialize_embedded_helper(&root_str).unwrap();
        assert_eq!(std::fs::read_to_string(&written).unwrap(), EMBEDDED_HELPER);

        let _ = std::fs::remove_dir_all(&root);
    }
}
