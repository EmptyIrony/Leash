//! "doctor": what this machine can run, as data, then as text.

use super::{agy_data_dir, lock_support, materialize, plan_agents, quota_support, Deps};
use crate::config::{local_claude_entry, local_codex_entry};
use crate::json::Value;
use crate::platform;
use crate::rt::{self, Deferred};
use std::sync::Arc;

pub type ProbeFn = Arc<dyn Fn(&str, &[String], &Deps) -> Option<String> + Send + Sync>;

#[derive(Default)]
pub struct DiagnoseOpts { pub net: Option<Value>, pub bark: Option<String>, pub config_exists: bool, pub probe_version: Option<ProbeFn>, pub extensions: bool }

/// The first line `command --version` prints (5 s at most), or None.
pub fn probe_version(command: &str, args: &[String], d: &Deps) -> Option<String> {
    let spec = platform::spawn_spec(command, args, d.platform(), &d.env).ok()?;
    let mut c = platform::command_for(&spec);
    c.stdin(std::process::Stdio::null()).stdout(std::process::Stdio::piped()).stderr(std::process::Stdio::piped());
    let child = c.spawn().ok()?;
    let pid = child.id();
    let out: Deferred<Option<std::process::Output>> = rt::background("version", move || child.wait_with_output().ok());
    let Some(out) = out.wait_timeout(5000) else { platform::kill_pid_tree(pid, false); return None };
    let out = out?;
    if !out.status.success() { return None; }
    let text = if out.stdout.is_empty() { out.stderr } else { out.stdout };
    let line = String::from_utf8_lossy(&text).split('\n').map(str::trim).find(|s| !s.is_empty()).map(|s| s.chars().take(80).collect()).unwrap_or_default();
    Some(line)
}

/// Everything "doctor" prints, as data.
pub fn diagnose(cfg: &Value, d: &Deps, o: DiagnoseOpts) -> Result<Value, String> {
    let plan = plan_agents(cfg, d)?;
    let probe = o.probe_version.clone().unwrap_or_else(|| Arc::new(probe_version));
    let mut agents = vec![];
    // an adapter that runs on Bun, also one left out because there is none
    let js = |def: &Value| def.get("adapter").get("kind").str_or_empty() == "js";
    let mut needs_bun = o.extensions || plan.absent.iter().any(|a| js(&a.def))
        || (!plan.explicit && [local_claude_entry(), local_codex_entry()].iter().any(|e| js(&materialize(e, d))));
    for a in &plan.agents {
        let kind = a.def.get("kind").str_or_empty();
        let local = kind == "claude-local" || kind == "codex-local";
        if local && a.def.get("adapter").get("kind").str_or_empty() == "js" { needs_bun = true; }
        let version = if a.ok && local { a.def.get("adapter").get("version").clone() }
            else if a.ok && a.def.get("helper").is_null() { probe(a.command.as_deref().unwrap_or(""), &["--version".to_string()], d).map(Value::from).unwrap_or(Value::Null) }
            else { Value::Null };
        let note = if kind == "claude-local" && a.ok && a.def.get("claudeCli").is_null() { Value::from("claude CLI not found: the adapter needs it (install Claude Code and log in)") } else { Value::Null };
        agents.push(obj! { "id" => a.id.as_str(), "label" => a.label.as_str(), "ok" => a.ok, "command" => a.command.clone().map(Value::from).unwrap_or(Value::Null),
            "args" => if a.def.get("args").is_array() { a.def.get("args").clone() } else { arr![] }, "version" => version, "source" => a.source,
            "hint" => a.hint.clone().map(Value::from).unwrap_or(Value::Null), "fallback" => a.source == "default",
            "remote" => a.def.get("helper").truthy() && kind != "claude-local", "note" => note });
    }
    // Bun: the built-in one, or the one this build found ($LEASH_BUN, PATH); the adapters, the helper, extensions and
    // HTTPS run on it
    let bun_version = d.bun.as_ref().and_then(|b| if b.builtin { Some(crate::runtime::BUN_VERSION.to_string()).filter(|v| !v.is_empty()) } else { probe(&b.path, &["--version".to_string()], d) });
    let bun_ok = d.bun.as_ref().is_some_and(|b| b.builtin) || bun_version.is_some();
    let data_dir = agy_data_dir(d);
    let (shell, _, _) = platform::shell_spec("x", d.platform(), &d.env, &*d.find);
    let usable = agents.iter().filter(|a| a.get("ok").truthy()).count();
    let mut problems: Vec<String> = vec![];
    if needs_bun && !bun_ok {
        problems.push("No JavaScript runtime: Claude Code, Codex and extensions run on Bun, which release builds carry; this build has none, so install Bun (https://bun.sh) or set LEASH_BUN".into());
    }
    if usable == 0 { problems.push(format!("No agent can run on this machine. {}", agents.first().map(|a| a.get("hint").to_js_string()).filter(|h| h != "null").unwrap_or_default())); }
    for a in &agents { if !a.get("ok").truthy() && !a.get("fallback").truthy() { problems.push(format!("{}: {}", a.get("id").to_js_string(), a.get("hint").to_js_string())); } }
    for a in &plan.absent { problems.push(format!("Not detected (optional): {} - {}", a.id, a.hint.clone().unwrap_or_default())); }
    for a in &agents { if !a.get("note").is_null() { problems.push(format!("{}: {}", a.get("id").to_js_string(), a.get("note").to_js_string())); } }
    let support = |s: super::Support| obj! { "ok" => s.ok, "reason" => s.reason.map(Value::from).unwrap_or(Value::Null) };
    let arch = match std::env::consts::ARCH { "x86_64" => "x64", "aarch64" => "arm64", "x86" => "ia32", a => a };
    Ok(obj! {
        "bun" => obj! { "path" => d.bun.as_ref().map(|b| Value::from(b.path.as_str())).unwrap_or(Value::Null), "builtin" => d.bun.as_ref().is_some_and(|b| b.builtin),
            "version" => bun_version.clone().map(|v| Value::from(v.trim_start_matches('v'))).unwrap_or(Value::Null), "ok" => bun_ok, "needed" => needs_bun },
        "platform" => format!("{} {}", d.os, arch), "configPath" => d.config_path.as_str(), "configExists" => o.config_exists, "explicit" => plan.explicit, "agents" => Value::Array(agents),
        "agyDataDir" => obj! { "path" => data_dir.as_str(), "exists" => (d.exists)(&data_dir) },
        "quota" => support(quota_support(d)), "lock" => support(lock_support(d, &data_dir)), "shell" => obj! { "command" => shell },
        "net" => o.net.unwrap_or(Value::Null), "bark" => o.bark.map(Value::from).unwrap_or(Value::Null), "problems" => problems,
        "ok" => usable > 0 && (!needs_bun || bun_ok),
    })
}

pub fn format_diagnosis(r: &Value) -> String {
    let mut l: Vec<String> = vec!["Leash bridge doctor".into()];
    let row = |l: &mut Vec<String>, k: &str, v: String| l.push(format!("  {:<12}{}", k, v));
    let s = |v: &Value| v.to_js_string();
    let bun = r.get("bun");
    let version = bun.get("version").as_str().map(|v| format!("Bun {}", v)).unwrap_or_else(|| "Bun".into());
    row(&mut l, "JS runtime", match (bun.get("ok").truthy(), bun.get("builtin").truthy(), bun.get("needed").truthy()) {
        (true, true, _) => format!("{} (built in)", version),
        (true, false, _) => format!("{} ({})", version, s(bun.get("path"))),
        (false, _, true) => "MISSING (this build carries no Bun; Claude Code, Codex and extensions need one)".into(),
        (false, _, false) => "none in this build (only Claude Code, Codex, extensions and HTTPS need it)".into(),
    });
    row(&mut l, "Platform", s(r.get("platform")));
    row(&mut l, "Config", format!("{}{}", s(r.get("configPath")), if r.get("configExists").truthy() { "" } else { " (not created yet)" }));
    row(&mut l, "Agents", if r.get("explicit").truthy() { "from config".into() } else { "detected automatically (no \"agents\" in config)".into() });
    for a in r.get("agents").items() {
        let ok = a.get("ok").truthy();
        let tail = if ok {
            format!("  {}{}{}", a.get("command").as_str().unwrap_or(""), a.get("version").as_str().map(|v| format!("  {}", v)).unwrap_or_default(), if a.get("remote").truthy() { "  (remote host, not probed)" } else { "" })
        } else { format!("  {}", s(a.get("hint"))) };
        l.push(format!("    {} {} ({}){}", if ok { "[ok]     " } else { "[missing]" }, s(a.get("id")), s(a.get("label")), tail));
        if ok && !a.get("args").items().is_empty() { l.push(format!("               args: {}", a.get("args").items().iter().map(|x| x.to_js_string()).collect::<Vec<_>>().join(" "))); }
    }
    let dd = r.get("agyDataDir");
    row(&mut l, "agy data", format!("{}{}", s(dd.get("path")), if dd.get("exists").truthy() { " (found: desktop conversations replay)" } else { " (not found: plain \"agy acp\")" }));
    row(&mut l, "Quota", if r.get("quota").get("ok").truthy() { "on, read from the agy status line when the app asks".into() } else { format!("off: {}", s(r.get("quota").get("reason"))) });
    row(&mut l, "Busy lock", if r.get("lock").get("ok").truthy() { "on (Antigravity desktop)".into() } else { format!("off: {}", s(r.get("lock").get("reason"))) });
    row(&mut l, "\"!\" shell", s(r.get("shell").get("command")));
    let net = r.get("net");
    if !net.is_null() {
        let free = net.get("portFree");
        row(&mut l, "Port", format!("{}{}", s(net.get("port")), if free.as_bool() == Some(false) { " (in use: is the bridge already running?)" } else if free.truthy() { " (free)" } else { "" }));
        let list = |v: &Value| v.items().iter().map(|x| x.to_js_string()).collect::<Vec<_>>().join(", ");
        row(&mut l, "Bind", format!("{} -> {}", s(net.get("bind")), list(net.get("hosts"))));
        let ts = net.get("tailscale");
        row(&mut l, "Tailscale", if ts.items().is_empty() { "not detected (the phone can only reach this machine over the LAN)".into() } else { format!("{}{}", list(ts), net.get("dns").as_str().filter(|d| !d.is_empty()).map(|d| format!(" ({})", d)).unwrap_or_default()) });
        row(&mut l, "LAN", if net.get("lan").items().is_empty() { "none".into() } else { list(net.get("lan")) });
        if s(r.get("platform")).starts_with("win32") { l.push("               Windows Firewall asks about the bridge the first time it listens: allow it on Private networks.".into()); }
    }
    if !r.get("bark").is_null() { row(&mut l, "Bark", s(r.get("bark"))); }
    let problems = r.get("problems").items();
    if !problems.is_empty() { l.push(String::new()); l.push("To fix:".into()); for p in problems { l.push(format!("  - {}", p.to_js_string())); } }
    l.push(String::new());
    l.push(if r.get("ok").truthy() { "Ready: run  leash-bridge pair  to show the QR code.".into() } else { "Not ready yet: fix the items above, then run doctor again.".into() });
    l.join("\n")
}
