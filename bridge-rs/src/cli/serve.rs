//! serve: the hubs, the router and the WebSocket server; and doctor / quota, which look at the same plan.

use super::{err, log, log_fn, out, this_exe};
use crate::agents::{self, agy_data_dir, lock_support, materialize, plan_agents, quota_support, Deps, Planned};
use crate::agylock::AgyLocks;
use crate::config::{self, bind_hosts, lan_ips, tailscale_dns_name, tailscale_ips};
use crate::ext::{ExtensionHost, HostOptions, ProjectExtension, Sidecar, TeamExtension};
use crate::hub::{Hub, HubEvent, HubOptions, Locks, QuotaApi, BRIDGE_VERSION};
use crate::json::Value;
use crate::net::{no_fetch, FetchFn};
use crate::platform::{self, Env, Platform};
use crate::quota::{FnQuotaPoller, QuotaPoller};
use crate::router::{Router, RouterOptions};
use crate::rt;
use crate::server::Server;
use crate::usage::cache::{CachePolicy, GEMINI_TTL_MS};
use std::collections::HashSet;
#[cfg(unix)]
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

fn port_of(cfg: &Value) -> u16 { cfg.get("port").as_f64().filter(|p| (0.0..=65535.0).contains(p)).unwrap_or(8787.0) as u16 }

/// Some(true) free, Some(false) in use, None: could not tell.
fn port_free(port: u16) -> Option<bool> {
    match std::net::TcpListener::bind(("127.0.0.1", port)) { Ok(_) => Some(true), Err(e) if e.kind() == std::io::ErrorKind::AddrInUse => Some(false), Err(_) => None }
}

fn bark_line(cfg: &Value) -> String {
    match crate::notify::settings::bark_settings(cfg.get("bark")) {
        Ok(Some(b)) => format!("on ({}{})", if b.always { "always" } else { "while away" }, if b.encrypt.is_some() { ", encrypted" } else { "" }),
        Ok(None) if cfg.get("bark").truthy() => "config has no device key (off): leash-bridge bark <key>".into(),
        Ok(None) => "off (optional: leash-bridge bark <key>)".into(),
        Err(e) => format!("invalid config: {}", e),
    }
}

pub fn doctor(cfg: &Value, d: &Deps) -> i32 {
    let ips = tailscale_ips();
    let port = port_of(cfg);
    let net = obj! { "port" => cfg.get("port").clone(), "bind" => cfg.get("bind").clone(), "hosts" => bind_hosts(cfg), "tailscale" => ips.clone(),
        "dns" => if ips.is_empty() { Value::Null } else { tailscale_dns_name().map(Value::from).unwrap_or(Value::Null) }, "lan" => lan_ips(),
        "portFree" => port_free(port).map(Value::from).unwrap_or(Value::Null) };
    let opts = agents::DiagnoseOpts { net: Some(net), bark: Some(bark_line(cfg)), config_exists: platform::exists(&d.config_path), probe_version: None,
        extensions: cfg.get("extensions").as_object().is_some_and(|m| m.len() > 0) };
    match agents::diagnose(cfg, d, opts) {
        Ok(r) => { out(agents::format_diagnosis(&r)); if r.get("ok").truthy() { 0 } else { 1 } }
        Err(e) => { err(e); 1 }
    }
}

/// One-shot diagnosis of the Antigravity statusLine quota probe (the same code the bridge uses).
pub fn quota(cfg: &Value, d: &Deps) -> i32 {
    let plan = match plan_agents(cfg, d) { Ok(p) => p, Err(e) => { err(e); return 1; } };
    let Some(a) = plan.agents.iter().find(|x| x.def.get("quota").str_or_empty() == "statusline").or(plan.agents.first()) else { return 1 };
    if !a.ok { err(a.hint.clone().unwrap_or_default()); return 1; }
    let qs = quota_support(d);
    if !qs.ok { err(format!("quota unavailable here: {}", qs.reason.unwrap_or_default())); return 1; }
    let mut p = QuotaPoller::new(a.command.as_deref().unwrap_or(""), log_fn());
    p.timeout_ms = 40_000;
    log(format!("running {} in {}", p.agent_command, p.work_dir));
    match p.refresh(0) {
        Ok(q) => { out(q.to_json_pretty()); 0 }
        Err(e) => { err(format!("FAILED: {} \nfull TUI output: {}/tui.log", e, p.work_dir)); 1 }
    }
}

/// process.env plus the entry's env overrides, minus any user-configured envUnset.
fn run_env(def: &Value) -> Env {
    let mut env = platform::process_env();
    for (k, v) in def.get("env").as_object().into_iter().flat_map(|m| m.iter()) { env.insert(k.clone(), v.to_js_string()); }
    for k in def.get("envUnset").items() { env.remove(k.str_or_empty()); }
    env
}
fn env_json(env: &Env) -> Value { let mut o = Value::object(); for (k, v) in env { o.set(k.as_str(), v.as_str()); } o }

struct Shared { d: Deps, cfg: Value, log_once: Arc<dyn Fn(String) + Send + Sync>, host: Arc<ExtensionHost>, fetch: FetchFn, phone: crate::hub::PhoneFactory, usage: crate::usage::UsageStore }

fn make_hub(p: &Planned, s: &Shared) -> Hub {
    let (a, d) = (&p.def, &s.d);
    let command = p.command.clone().unwrap_or_else(|| a.get("command").to_js_string());
    let helper: Option<Vec<String>> = a.get("helper").as_array().filter(|h| !h.is_empty()).map(|h| {
        let mut v: Vec<String> = h.iter().map(|x| x.to_js_string()).collect();
        v[0] = config::resolve_command(&v[0]);
        v
    });
    let args: Vec<String> = a.get("args").items().iter().map(|x| x.to_js_string()).collect();
    if p.ok { log(format!("leash-bridge {}; agent {}: {} {}", BRIDGE_VERSION, p.id, command, args.join(" "))); }
    else { log(format!("agent {} unavailable. {}", p.id, p.hint.clone().unwrap_or_default())); }   // once; the hub then stays down and the phone shows this text
    // agy runs on this computer: lock conversations the Antigravity desktop app is busy with (agylock)
    let base = command.rsplit(['/', '\\']).next().unwrap_or("").to_lowercase();
    let is_agy = helper.is_none() && (a.get("lock").str_or_empty() == "agy" || ["agy", "agy.exe", "agy.cmd", "agy.bat"].contains(&base.as_str()));
    let hub_cell: Arc<Mutex<Option<crate::hub::WeakHub>>> = Arc::new(Mutex::new(None));
    let locks = if a.get("lock").as_bool() == Some(false) { Locks::Off }
        else if is_agy && p.ok {
            let data_dir = a.get("dataDir").as_str().filter(|s| !s.is_empty()).map(String::from).unwrap_or_else(|| agy_data_dir(d));
            let ls = lock_support(d, &data_dir);
            if ls.ok {
                let cell = hub_cell.clone();
                let mut l = AgyLocks::new(Arc::new(move || cell.lock().unwrap().as_ref().and_then(|w| w.upgrade()).and_then(|h| h.agent_pid()).into_iter().collect()));
                l.data_dir = data_dir;
                Locks::With(l.locks_fn())
            } else { (s.log_once)(format!("[{}] busy lock off: {}", p.id, ls.reason.unwrap_or_default())); Locks::Off }
        } else { Locks::Default };
    let home = a.get("home").as_str().filter(|s| !s.is_empty()).map(String::from).unwrap_or_else(platform::home_dir);
    let agy_dir = is_agy.then(|| crate::agylock::resolve_agy_data_dir(&args, &home, a.get("dataDir").as_str(), d.platform()));
    // agy acp emits no subagent completion events: poll conversation_summaries.db while synthetic subagents are running
    let subagent_status: Option<crate::hub::SubagentStatusFn> = if is_agy && p.ok {
        Some(crate::agylock::subagent_status_fn(agy_dir.clone().unwrap(), d.platform(), Arc::new(|db: &str, q| crate::agylock::read_subagents(db, q))))
    } else { None };
    // agy keeps every conversation, /btw forks too: remove them via the official `agy conversations clean` CLI when
    // using the default CLI data dir (the subcommand does not take --app-data-dir); otherwise the hub persists them as hidden.
    let cleanup_fork: Option<crate::hub::CleanupForkFn> = (is_agy && crate::agylock::uses_default_agy_data_dir(&args, &home, a.get("dataDir").as_str(), d.platform())).then(|| {
        let cmd = command.clone();
        let run = crate::agylock::run_cmd();
        Arc::new(move |id: &str| crate::agylock::clean_agy_conversation(&cmd, id, &run)) as crate::hub::CleanupForkFn
    });
    let (entry, d2) = (p.entry.clone(), d.clone());
    let default_mode = if a.has("defaultMode") { a.get("defaultMode").as_str().map(String::from) } else if is_agy { Some("auto".into()) } else { None };
    let orchestrator = is_agy.then(|| {
        if a.has("orchestrator") { a.get("orchestrator").as_bool().unwrap_or(true) }
        else { s.cfg.get("orchestrator").as_bool() != Some(false) }
    });
    let on_orchestrator_change: Option<crate::hub::OrchestratorChangeFn> = is_agy.then(|| {
        let dir = config::config_dir();
        Arc::new(move |enabled: bool| {
            let p = platform::join(platform::Platform::current(), &[&dir, "config.json"]);
            let mut disk = std::fs::read_to_string(&p).ok().and_then(|txt| crate::json::parse(&txt).ok()).filter(|v| v.is_object()).unwrap_or_else(Value::object);
            disk.set("orchestrator", enabled);
            if let Err(e) = config::save_config(&disk, &dir) { log(format!("save orchestrator setting failed: {}", e)); }
        }) as crate::hub::OrchestratorChangeFn
    });
    let local_helper = d.script(&platform::join(d.platform(), &[&d.bridge_dir, "remote", "helper.mjs"]));
    let agent_env = run_env(a);
    let is_remote = helper.is_some() && a.get("kind").str_or_empty() != "claude-local";
    let update_agent: Option<crate::hub::UpdateAgentFn> = {
        let kind = a.get("kind").str_or_empty();
        let label_lower = p.label.to_lowercase();
        let id_lower = p.id.to_lowercase();
        if is_agy {
            let cmd = command.clone();
            let env = agent_env.clone();
            let plat = d.platform();
            let find = d.find.clone();
            Some(Arc::new(move || {
                crate::hub::update::run_local_cli_update(
                    &|| (find)(&cmd).or_else(|| (!cmd.is_empty()).then(|| cmd.clone())),
                    &env,
                    plat,
                )
            }))
        } else if is_remote {
            let harness = if id_lower == "claude" || label_lower.contains("claude") || args.iter().any(|x| x.contains("run-acp")) {
                Some("claude")
            } else if id_lower == "codex" || label_lower.contains("codex") {
                Some("codex")
            } else if id_lower == "agy" || label_lower.contains("antigravity") {
                Some("agy")
            } else {
                None
            };
            harness.map(|hname| {
                let cell = hub_cell.clone();
                Arc::new(move || {
                    let h = cell.lock().unwrap().as_ref().and_then(|w| w.upgrade()).ok_or_else(|| "stopped".to_string())?;
                    // helper.mjs fails with -32040 when the CLI's update itself failed (its output as the message)
                    let res = h.run_helper(&["update".to_string(), hname.to_string()], 300_000, None, None).map_err(|e| {
                        let failure = if e.code == -32040 { crate::protocol::AgentUpdateFailure::CommandFailed } else { crate::protocol::AgentUpdateFailure::Error };
                        crate::hub::update::AgentUpdateError::new(failure, Some(e.message))
                    })?;
                    Ok(crate::hub::update::parse_helper_update_result(&res))
                }) as crate::hub::UpdateAgentFn
            })
        } else if kind == "claude-local" || id_lower == "claude" {
            let env = agent_env.clone();
            let plat = d.platform();
            let find = d.find.clone();
            let claude_cli = a.get("claudeCli").as_str().map(String::from);
            Some(Arc::new(move || {
                crate::hub::update::run_local_cli_update(
                    &|| {
                        env.get("CLAUDE_CODE_EXECUTABLE")
                            .filter(|s| !s.is_empty())
                            .and_then(|s| (find)(s))
                            .or_else(|| claude_cli.as_deref().and_then(|s| (find)(s)))
                            .or_else(|| (find)("claude"))
                    },
                    &env,
                    plat,
                )
            }))
        } else if kind == "codex-local" || id_lower == "codex" {
            let env = agent_env.clone();
            let plat = d.platform();
            let find = d.find.clone();
            let bundled = platform::join(plat, &[&d.home, ".leash", "codex-acp", "node_modules", ".bin", "codex"]);
            Some(Arc::new(move || {
                crate::hub::update::run_local_cli_update(
                    &|| {
                        env.get("CODEX_PATH")
                            .filter(|s| !s.is_empty())
                            .and_then(|s| (find)(s))
                            .or_else(|| (find)("codex"))
                            .or_else(|| (find)(&bundled))
                    },
                    &env,
                    plat,
                )
            }))
        } else {
            None
        }
    };
    // Claude Code says how long its prompt cache is kept, Gemini does not, and Codex's sources disagree
    let prompt_cache = {
        let named = |n: &str| p.id.to_lowercase() == n || p.label.to_lowercase().contains(n);
        if is_agy || named("agy") || named("antigravity") { CachePolicy::Assumed(GEMINI_TTL_MS) }
        else if a.get("kind").str_or_empty() == "claude-local" || named("claude") { CachePolicy::Reported }
        else { CachePolicy::Off }
    };
    let hub = Hub::new(HubOptions {
        id: p.id.clone(), label: p.label.clone(), agent_command: command.clone(), agent_args: args,
        agent_cwd: a.get("cwd").as_str().filter(|s| !s.is_empty()).map(String::from).unwrap_or_else(platform::home_dir), agent_env,
        log: log_fn(), home, session_meta: Some(a.get("sessionMeta").clone()).filter(|v| !v.is_null()), helper: helper.clone(),
        max_listed: a.get("maxListed").as_f64().unwrap_or(0.0) as usize,
        // Claude Code (reached through a helper) drops photo-first sessions from an unscoped list
        list_per_cwd: a.get("listPerCwd").as_bool().unwrap_or(helper.is_some()),
        idle_close_ms: (a.get("idleCloseMin").as_f64().unwrap_or(20.0) * 60000.0) as u64, locks, subagent_status,
        turbo: a.get("turbo").as_bool(), btw: a.get("btw").as_bool(), cleanup_fork,
        unavailable: if p.ok { None } else { Some(p.install.clone()) },
        // "Restart" in the app looks again (the CLI may have been installed meanwhile)
        recheck: Some(Arc::new(move || {
            let m = materialize(&entry, &d2);
            let found = m.get("command").as_str().filter(|c| !c.is_empty()).and_then(|c| (d2.find)(c))?;
            Some(obj! { "command" => found, "args" => if m.get("args").is_array() { m.get("args").clone() } else { arr![] }, "env" => env_json(&run_env(&m)) })
        })),
        state_dir: Some(config::config_dir()), extensions: Some(s.host.clone()), prompt_via: is_agy.then(|| "antigravity".into()), default_mode, orchestrator, on_orchestrator_change,
        remote: Some(is_remote), phone: Some(s.phone.clone()), usage: Some(s.usage.clone()), prompt_cache, update_agent, local_helper,
        ..Default::default()
    });
    *hub_cell.lock().unwrap() = Some(hub.downgrade());
    let id = p.id.clone();
    hub.on(Arc::new(move |e| { if let HubEvent::Attention(x) = e { log(format!("[{}] needs input: {} session={}", id, x.get("method").to_js_string(), x.get("sessionId").to_js_string())); } }));
    // quota is read only when the phone asks for it (bridge/quota), never on a timer or after turns
    let quota_on = s.cfg.get("quota").get("enabled").as_bool() != Some(false);
    match a.get("quota").str_or_empty() {
        "statusline" if quota_on => {
            let qs = quota_support(d);
            if qs.ok { hub.attach_quota(Arc::new(QuotaPoller::new(&command, log_fn())) as Arc<dyn QuotaApi>); }
            else if p.ok { (s.log_once)(format!("[{}] quota off: {}", p.id, qs.reason.unwrap_or_default())); }
        }
        "helper" if quota_on && helper.is_some() => {
            let w = hub.downgrade();
            hub.attach_quota(FnQuotaPoller::new(Arc::new(move || {
                let h = w.upgrade().ok_or("stopped")?;
                h.run_helper(&["quota".to_string()], 60_000, None, None).map_err(|e| e.message)
            }), log_fn()));
        }
        _ => {}
    }
    let _ = &s.fetch;
    hub
}

/// Ctrl+C / SIGINT, SIGTERM (and SIGHUP on Unix), and Windows console close: stop the main loop and shut down cleanly.
///
/// Unix: `ctrlc` with the `termination` feature catches SIGINT, SIGTERM and SIGHUP and sets `STOP` from its
/// signal-handling thread (the registration error is logged, not discarded).
///
/// Windows: `ctrlc` 3.5.4 only calls `ReleaseSemaphore` from its console control handler and returns `TRUE` right away;
/// the user closure runs on a separate thread. For `CTRL_CLOSE_EVENT` Windows ends the process as soon as the handler
/// returns, so cleanup could never finish. `signal-mod`'s console handler instead delivers the event synchronously
/// inside `SetConsoleCtrlHandler` (waking `wait_for_stop`), and for `CTRL_CLOSE_EVENT`/`CTRL_SHUTDOWN_EVENT` keeps the
/// handler parked for the OS's ~5 s grace period so the main thread can finish cleanup and exit normally.
#[cfg(unix)]
static STOP: AtomicBool = AtomicBool::new(false);

#[cfg(unix)]
struct SignalWatch;

#[cfg(unix)]
fn on_signals() -> Option<SignalWatch> {
    match ctrlc::set_handler(|| STOP.store(true, Ordering::SeqCst)) {
        Ok(()) => Some(SignalWatch),
        Err(e) => {
            log(format!("cannot install SIGINT/SIGTERM/SIGHUP handler: {}; signals will not shut down the bridge cleanly", e));
            None
        }
    }
}

#[cfg(unix)]
fn wait_for_stop(_watch: &Option<SignalWatch>) {
    while !STOP.load(Ordering::SeqCst) { rt::sleep_ms(200); }
}

/// Windows console control events: Ctrl+C (`Interrupt`), Ctrl+Break (`Quit`), console close / shutdown (`Terminate`).
#[cfg(windows)]
struct SignalWatch {
    token: signal_mod::ShutdownToken,
    _coord: signal_mod::Coordinator, // dropping it removes the console handler; keep it alive while serving
}

#[cfg(windows)]
fn on_signals() -> Option<SignalWatch> {
    use signal_mod::{Coordinator, Signal, SignalSet};
    let signals = SignalSet::empty().with(Signal::Interrupt).with(Signal::Quit).with(Signal::Terminate);
    let coord = Coordinator::builder().signals(signals).build();
    match coord.install() {
        Ok(()) => Some(SignalWatch { token: coord.token(), _coord: coord }),
        Err(e) => {
            log(format!("cannot install Windows console control handler: {}; Ctrl+C or console close will not shut down cleanly", e));
            None
        }
    }
}

#[cfg(windows)]
fn wait_for_stop(watch: &Option<SignalWatch>) {
    match watch {
        Some(w) => w.token.wait_blocking(),
        None => loop { rt::sleep_ms(60_000); },
    }
}

pub fn serve(cfg: Value, d: Deps) -> i32 {
    let plan = match plan_agents(&cfg, &d) { Ok(p) => p, Err(e) => { err(e); return 2; } };
    let logged = Arc::new(Mutex::new(HashSet::<String>::new()));
    let log_once: Arc<dyn Fn(String) + Send + Sync> = Arc::new(move |m: String| { if logged.lock().unwrap().insert(m.clone()) { log(m); } });
    for a in &plan.absent { log(format!("not detected: {} ({}). {}", a.id, a.label, a.hint.clone().unwrap_or_default())); }
    log(if plan.explicit { format!("agents from config: {}", plan.agents.iter().map(|a| a.id.as_str()).collect::<Vec<_>>().join(", ")) }
        else { format!("no \"agents\" in config; detected: {}", plan.agents.iter().map(|a| format!("{}{}", a.id, if a.ok { "" } else { " (not found)" })).collect::<Vec<_>>().join(", ")) });

    // Bun: the user's extensions and outbound HTTPS (Bark, TypeSafe) go through the sidecar
    let sidecar = d.bun.as_ref().map(|b| Sidecar::start(&b.path, &platform::process_env(), log_fn()));
    if sidecar.is_none() { log("no Bun (this build carries none, and none is on PATH): extensions, Bark and Phone Use's operate are off"); }
    let fetch: FetchFn = sidecar.as_ref().map(|s| s.fetch_fn()).unwrap_or_else(|| no_fetch("HTTPS needs Bun, which this build does not carry"));
    let dir = config::config_dir();
    // the user's own MCP servers and skill texts (only what config.json names, from ~/.leash/extensions), plus the
    // bridge's own "team" tools, which let an agent in a thread pass it on, and "project" tools, a project's coordinator's
    // (the router is made below)
    let (team_ext, project_ext) = (Arc::new(TeamExtension::new()), Arc::new(ProjectExtension::new()));
    let mut exts: Vec<Arc<dyn crate::ext::Extension>> = vec![team_ext.clone(), project_ext.clone()];
    if let Some(sc) = &sidecar { exts.extend(sc.load(cfg.get("extensions"), &platform::join(Platform::current(), &[&dir, "extensions"]), BRIDGE_VERSION)); }
    let host = ExtensionHost::new(HostOptions { extensions: exts, state_dir: Some(dir.clone()), version: BRIDGE_VERSION.into(), log: log_fn(), relay_command: vec![this_exe(), "mcp-relay".into()] });
    // Phone Use's operate tool: config.json "typesafe": {"key", "model"}, else TYPESAFE_API_KEY
    let jev = crate::jev::jev_settings(&cfg, &platform::process_env());
    let usage = crate::usage::UsageStore::open_with_jsonl(Some(&dir), crate::usage::JsonlScanConfig::default_local(), log_fn());
    let shared = Shared { phone: crate::phone::PhoneUse::factory(jev.clone(), Some(fetch.clone())), d, cfg: cfg.clone(), log_once, host: host.clone(), fetch: fetch.clone(), usage: usage.clone() };
    let hubs: Vec<Hub> = plan.agents.iter().map(|p| make_hub(p, &shared)).collect();

    let router = match Router::new(RouterOptions { log: log_fn(), team_file: Some(platform::join(Platform::current(), &[&dir, "team.json"])), projects_dir: Some(dir.clone()), read_file: Some(platform::join(Platform::current(), &[&dir, "reads.json"])), usage: Some(usage.clone()), ..RouterOptions::new(hubs.clone()) }) {
        Ok(r) => r, Err(e) => { err(e); return 1; }
    };
    team_ext.set_team(&router.team);
    project_ext.set_projects(&router.projects);
    let server = Server::new(Arc::new(router.clone()), cfg.get("token").to_js_string(), log_fn());

    // optional Bark notifications; a bad config must never stop the bridge
    if let Some(j) = &jev { log(format!("phone use: operate on (TypeSafe {})", j.model)); }
    match crate::notify::settings::bark_settings(cfg.get("bark")) {
        Ok(Some(bs)) => {
            let line = format!("bark notifications on ({}{}{})", if bs.always { "always" } else { "while away" }, if bs.encrypt.is_some() { ", encrypted" } else { "" }, if bs.detail { ", with titles" } else { "" });
            let r = router.clone();
            let notifier = crate::notify::BarkNotifier::new(bs, Arc::new(move || r.clients.list()), fetch.clone(), log_fn());
            for h in &hubs { notifier.watch(h); }
            notifier.watch_projects(&router.projects);
            log(line);
        }
        Ok(None) if cfg.get("bark").truthy() => log("bark: config has no device key; notifications off"),
        Ok(None) => {}
        Err(e) => log(format!("bark disabled: {}", e)),
    }

    let port = port_of(&cfg);
    let bind_all = { let (server, cfg) = (server.clone(), cfg.clone()); move || {
        let have = server.hosts();
        if have.iter().any(|h| h == "0.0.0.0") { return; }   // already listening everywhere
        for h in bind_hosts(&cfg) {
            if have.contains(&h) { continue; }
            if let Err(e) = server.listen(&h, port) { log(format!("cannot listen on {}:{}: {}", h, port, e)); }
        }
    } };
    bind_all();
    if server.hosts().is_empty() { log("no listener could be started; exiting"); return 1; }
    if cfg.get("bind").str_or_empty() == "auto" { rt::set_interval(30_000, bind_all); }   // pick up Tailscale coming up later

    if let Some(sc) = &sidecar {
        sc.attach_bridge(Arc::new(router.clone()));
        let sc = sc.clone();
        rt::spawn("ext-start", move || sc.start_extensions());
    }
    for h in &hubs { let h = h.clone(); rt::spawn("agent-start", move || h.start_agent()); }
    // Sweep stale temporary uploads (~/.leash/uploads/, >72h or >256 MiB) once per unique host at startup and every 6 h.
    let prune_hubs: Vec<Hub> = {
        let mut seen = HashSet::<Vec<String>>::new();
        hubs.iter().filter(|h| seen.insert(h.helper_key())).cloned().collect()
    };
    let sweep_uploads = move || {
        for h in &prune_hubs {
            let h = h.clone();
            rt::spawn("prune-uploads", move || {
                if let Ok(r) = h.prune_uploads() {
                    let n = r.get("removedFiles").as_f64().unwrap_or(0.0) as u64;
                    if n > 0 { h.log(format!("pruned {} expired uploaded attachment(s)", n)); }
                }
            });
        }
    };
    sweep_uploads();
    rt::set_interval(6 * 60 * 60 * 1000, sweep_uploads);

    // Register remote CLI JSONL scanners (e.g. SSH Claude Code / Codex hosts via helper.mjs usage-scan).
    {
        let r_cb = router.clone();
        usage.set_on_change(Arc::new(move || {
            r_cb.broadcast(&crate::protocol::push("usage_changed", &crate::protocol::UsageChangedPush {}));
        }));
        for h in &hubs {
            if !h.remote || h.helper.is_none() {
                continue;
            }
            let lower = h.id.to_lowercase();
            let agent_kind = if lower.contains("codex") {
                "codex"
            } else if lower.contains("claude") {
                "claude"
            } else {
                continue;
            };
            let hub_ref = h.clone();
            let runner: crate::usage::RemoteScanFn = Arc::new(move |req: Value| {
                hub_ref
                    .run_helper(&["usage-scan".into()], 60_000, None, Some(req.to_json()))
                    .map_err(|e| format!("{} ({})", e.message, e.code))
            });
            usage.register_remote_scanner(h.id.clone(), agent_kind.into(), runner);
        }
    }

    // Background local + remote CLI JSONL ingestion (startup + every 5 min) so external Claude/Codex sessions stay in sync.
    let sync_jsonl_task = {
        let (usage, router) = (usage.clone(), router.clone());
        move || {
            let (usage, router) = (usage.clone(), router.clone());
            rt::spawn("usage-jsonl-sync", move || {
                let local = usage.sync_jsonl();
                let remote_rows = usage.sync_all_remotes();
                if local.rows_upserted > 0 || remote_rows > 0 {
                    router.broadcast(&crate::protocol::push("usage_changed", &crate::protocol::UsageChangedPush {}));
                }
            });
        }
    };
    sync_jsonl_task();
    rt::set_interval(5 * 60 * 1000, sync_jsonl_task);

    // Background remote LiteLLM pricing cache refresh (startup + every 24 h; respects 24 h TTL & offline fallback).
    let pricing_url: Option<String> = cfg
        .get("pricingUrl")
        .as_str()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(String::from)
        .or_else(|| std::env::var("LEASH_PRICING_URL").ok().filter(|s| !s.trim().is_empty()));
    let sync_pricing_task = {
        let (usage, fetch, router, pricing_url) = (usage.clone(), fetch.clone(), router.clone(), pricing_url);
        move || {
            let (usage, fetch, router, pricing_url) = (usage.clone(), fetch.clone(), router.clone(), pricing_url.clone());
            rt::spawn("usage-pricing-sync", move || {
                match usage.sync_pricing(&fetch, pricing_url.as_deref(), false) {
                    Ok(res) if res.synced => {
                        log(format!("usage: synced {} model prices to cache", res.model_count));
                        router.broadcast(&crate::protocol::push("usage_changed", &crate::protocol::UsageChangedPush {}));
                    }
                    Ok(_) => {}
                    Err(e) => log(format!("usage: remote pricing sync skipped ({})", e)),
                }
            });
        }
    };
    sync_pricing_task();
    rt::set_interval(24 * 60 * 60 * 1000, sync_pricing_task);
    if std::io::IsTerminal::is_terminal(&std::io::stdout()) { super::pair::print_pairing(&cfg, &shared.d); }

    let watch = on_signals();
    wait_for_stop(&watch);
    log("shutting down");
    if let Some(sc) = &sidecar { sc.close_extensions(); }
    router.stop();
    server.close();
    host.close();
    if let Some(sc) = &sidecar { sc.stop(); }
    rt::sleep_ms(500);
    0
}
