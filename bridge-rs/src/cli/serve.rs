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
use crate::quota::{resolve_codex_bin, CodexQuotaPoller, FnQuotaPoller, QuotaPoller};
use crate::router::{Router, RouterOptions};
use crate::rt;
use crate::server::Server;
use crate::usage::cache::{CachePolicy, GEMINI_TTL_MS};
use std::collections::{HashMap, HashSet};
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

/// Every environment variable with this prefix belongs to the bridge's remote workspace (URL, token and any
/// tunnel secret). Agent subprocesses must never inherit them: an agent could read its own environment.
const WORKSPACE_ENV_PREFIX: &str = "LEASH_WORKSPACE";

/// process.env plus the entry's env overrides, minus any user-configured envUnset and minus the bridge's own
/// workspace settings/secrets (`LEASH_WORKSPACE_*`).
fn run_env(def: &Value) -> Env { run_env_from(platform::process_env(), def) }

fn run_env_from(mut env: Env, def: &Value) -> Env {
    for (k, v) in def.get("env").as_object().into_iter().flat_map(|m| m.iter()) { env.insert(k.clone(), v.to_js_string()); }
    for k in def.get("envUnset").items() { env.remove(k.str_or_empty()); }
    env.retain(|k, _| !k.starts_with(WORKSPACE_ENV_PREFIX));
    env
}
fn env_json(env: &Env) -> Value { let mut o = Value::object(); for (k, v) in env { o.set(k.as_str(), v.as_str()); } o }

struct Shared { d: Deps, cfg: Value, log_once: Arc<dyn Fn(String) + Send + Sync>, host: Arc<ExtensionHost>, fetch: FetchFn, phone: crate::hub::PhoneFactory, usage: crate::usage::UsageStore, workspace: Option<crate::workspace::WorkspaceConfig>, workspace_peers: Arc<crate::workspace::WorkspacePeers> }

fn make_hub(p: &Planned, s: &Shared) -> Hub {
    let (a, d) = (&p.def, &s.d);
    let command = p.command.clone().unwrap_or_else(|| a.get("command").to_js_string());
    let helper: Option<Vec<String>> = a.get("helper").as_array().filter(|h| !h.is_empty()).map(|h| {
        let mut v: Vec<String> = h.iter().map(|x| x.to_js_string()).collect();
        v[0] = config::resolve_command(&v[0]);
        v
    });
    let mut args: Vec<String> = a.get("args").items().iter().map(|x| x.to_js_string()).collect();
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
    // Remote workspace per-agent wiring (Phase 3): launch args / agent_file apply only when static workspace is on;
    // workspace_session_meta (Claude disallowedTools + permissions.allow) is always prepared so dynamic per-session
    // desktop workspaces also disable host-local file tools cleanly while cloud sessions stay untouched.
    let ws_enabled = s.workspace.as_ref().is_some_and(|w| crate::workspace::agent_enabled(&w.agents, &p.id));
    let antigravity_opt_in = s.workspace.as_ref().is_some_and(|w| w.antigravity_agent);
    let family = crate::workspace::agentcfg::family_of(&p.id, &p.label, a.get("kind").str_or_empty(), is_agy);
    let existing_meta = a.get("sessionMeta").clone();
    let existing_meta = if existing_meta.is_null() { None } else { Some(existing_meta) };
    let mut launch = crate::workspace::agentcfg::launch_plan(family, &args, existing_meta.as_ref(), agy_dir.as_deref(), ws_enabled, antigravity_opt_in);
    if let Some((path, markdown)) = &launch.agent_file {
        let written = std::path::Path::new(path).parent().map(std::fs::create_dir_all).transpose().and_then(|_| config::write_private(path, markdown));
        if let Err(e) = written {
            log(format!("remote workspace [{}]: could not write the Antigravity agent definition {}: {}; keeping the original args", p.id, path, e));
            launch.args = args.clone();
        }
    }
    for note in &launch.notes { log(format!("remote workspace [{}]: {}", p.id, note)); }
    args = launch.args;
    let session_meta = existing_meta.clone();
    let workspace_session_meta = if ws_enabled {
        launch.session_meta
    } else {
        crate::workspace::agentcfg::launch_plan(family, &args, existing_meta.as_ref(), None, true, false).session_meta
    };
    let agy_dir_recheck = agy_dir.clone();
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
            let home_dir = d.home.clone();
            Some(Arc::new(move || {
                crate::hub::update::run_local_cli_update(
                    &|| resolve_codex_bin(&env, &home_dir, plat, find.as_ref()),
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
    let codex_quota_env = agent_env.clone();
    let hub = Hub::new(HubOptions {
        id: p.id.clone(), label: p.label.clone(), agent_command: command.clone(), agent_args: args,
        agent_cwd: a.get("cwd").as_str().filter(|s| !s.is_empty()).map(String::from).unwrap_or_else(platform::home_dir), agent_env,
        log: log_fn(), home, session_meta, workspace_session_meta, workspace_peers: Some(s.workspace_peers.clone()), helper: helper.clone(),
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
            let raw_args: Vec<String> = m.get("args").items().iter().map(|x| x.to_js_string()).collect();
            let mut plan = crate::workspace::agentcfg::launch_plan(family, &raw_args, None, agy_dir_recheck.as_deref(), ws_enabled, antigravity_opt_in);
            if let Some((path, markdown)) = &plan.agent_file {
                if std::path::Path::new(path).parent().map(std::fs::create_dir_all).transpose().and_then(|_| config::write_private(path, markdown)).is_err() {
                    plan.args = raw_args;
                }
            }
            Some(obj! { "command" => found, "args" => plan.args, "env" => env_json(&run_env(&m)) })
        })),
        state_dir: Some(config::config_dir()), extensions: Some(s.host.clone()), prompt_via: is_agy.then(|| "antigravity".into()), default_mode, orchestrator, on_orchestrator_change,
        remote: Some(is_remote), container: a.get("container").as_bool(), phone: Some(s.phone.clone()), usage: Some(s.usage.clone()), prompt_cache, update_agent, local_helper,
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
        "codex" if should_attach_codex_quota(a, quota_on, is_remote, helper.is_some()) => {
            let env = codex_quota_env;
            let plat = d.platform();
            let find = d.find.clone();
            let home_dir = d.home.clone();
            let resolve_env = env.clone();
            let resolve = Arc::new(move || resolve_codex_bin(&resolve_env, &home_dir, plat, find.as_ref()));
            hub.attach_quota(Arc::new(CodexQuotaPoller::new(resolve, env, plat, log_fn())) as Arc<dyn QuotaApi>);
        }
        _ => {}
    }
    let _ = &s.fetch;
    hub
}

/// Only a local `codex-local` entry (never a remote command or another agent kind) may poll this machine's Codex account.
pub(crate) fn should_attach_codex_quota(def: &Value, quota_on: bool, is_remote: bool, has_helper: bool) -> bool {
    quota_on
        && !is_remote
        && !has_helper
        && def.get("kind").str_or_empty() == "codex-local"
        && def.get("quota").str_or_empty() == "codex"
}

/// Ctrl+C / SIGINT, SIGTERM (Unix), and Windows console control events: stop the main loop and shut down cleanly.
///
/// Unix catches only `SIGINT` and `SIGTERM` (`SIGHUP` is intentionally left untouched so `nohup leash-bridge serve &`
/// and background shells stay alive when the controlling terminal closes).
///
/// Windows catches `CTRL_C_EVENT` (`Interrupt`), `CTRL_BREAK_EVENT` (`Quit`), and `CTRL_CLOSE_EVENT` /
/// `CTRL_SHUTDOWN_EVENT` (`Terminate`). `signal-mod`'s console handler delivers the event synchronously inside
/// `SetConsoleCtrlHandler` (waking `wait_for_stop`) and keeps the handler parked for the OS's ~5 s grace period on
/// close/shutdown so the main thread can finish cleanup and exit normally.
struct SignalWatch {
    token: signal_mod::ShutdownToken,
    _coord: signal_mod::Coordinator, // dropping it removes the handler; keep it alive while serving
}

fn on_signals() -> Option<SignalWatch> {
    use signal_mod::{Coordinator, Signal, SignalSet};
    #[cfg(windows)]
    let signals = SignalSet::empty().with(Signal::Interrupt).with(Signal::Quit).with(Signal::Terminate);
    #[cfg(not(windows))]
    let signals = SignalSet::empty().with(Signal::Interrupt).with(Signal::Terminate);
    let coord = Coordinator::builder().signals(signals).build();
    match coord.install() {
        Ok(()) => Some(SignalWatch { token: coord.token(), _coord: coord }),
        Err(e) => {
            log(format!("cannot install shutdown signal handler: {}; signals will not shut down the bridge cleanly", e));
            None
        }
    }
}

fn wait_for_stop(watch: &Option<SignalWatch>) {
    match watch {
        Some(w) => w.token.wait_blocking(),
        None => loop { rt::sleep_ms(60_000); },
    }
}

/// Returns when this program is asked to end, for a command that serves until then.
pub(crate) fn wait_until_stopped() { wait_for_stop(&on_signals()); }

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
    // Remote workspace (opt-in): conversations get the workspace machine's tools through the bridge, which keeps the
    // URL and the token. Inert unless config.json "workspace" or LEASH_WORKSPACE_URL / LEASH_WORKSPACE_TOKEN
    // names both a URL and a token. A `tunnel://` URL additionally starts the reverse tunnel listener (only when
    // `workspace.tunnel.listen` is configured) and routes requests over it instead of the HTTP fetch.
    let workspace_peers = crate::workspace::WorkspacePeers::new(Some(&dir));
    if let Some(folder) = crate::workspace::own::private_folder() { workspace_peers.keep_words_in(folder); }
    let ws_setting = crate::workspace::workspace_setting(&cfg, &platform::process_env());
    let mut workspace_run: Option<crate::workspace::WorkspaceConfig> = None;
    let mut static_ws_client: Option<Arc<crate::workspace::RemoteWorkspaceClient>> = None;
    let mut static_ws_agents: Option<Vec<String>> = None;
    let mut tunnel_keep: Option<crate::workspace::tunnel::TunnelServer> = None;
    match &ws_setting {
        crate::workspace::WorkspaceSetting::On(ws) => {
            log(format!("remote workspace: {} (token kept by the bridge)", ws.url));
            log(format!("remote workspace: agents {}", ws.agents.join(", ")));
            let ws_fetch: Result<FetchFn, String> = if crate::workspace::tunnel::is_tunnel_url(&ws.url) {
                match &ws.tunnel {
                    Some(t) => match crate::workspace::tunnel::TunnelServer::start(&t.listen, ws.token.clone(), log_fn()) {
                        Ok(srv) => {
                            log(format!("remote workspace tunnel: listening on ws://{}{} (Bearer token required; peers dial in)", srv.addr(), crate::workspace::tunnel::TUNNEL_PATH));
                            let registry = srv.registry();
                            tunnel_keep = Some(srv);
                            Ok(registry.fetch_fn())
                        }
                        Err(e) => Err(e),
                    },
                    None => Err("a tunnel:// URL needs workspace.tunnel.listen".into()),
                }
            } else {
                Ok(fetch.clone())
            };
            match ws_fetch {
                Ok(ws_fetch) => {
                    static_ws_client = Some(Arc::new(crate::workspace::RemoteWorkspaceClient::new(ws.url.clone(), ws.token.clone(), ws_fetch)));
                    static_ws_agents = Some(ws.agents.clone());
                    workspace_run = Some(ws.clone());
                }
                Err(e) => log(format!("remote workspace off: {}", e)),
            }
        }
        crate::workspace::WorkspaceSetting::Invalid(why) => log(format!("remote workspace off: {}", why)),
        crate::workspace::WorkspaceSetting::Off => {}
    }
    exts.push(Arc::new(crate::workspace::WorkspaceExtension::with_peers(static_ws_client, static_ws_agents, workspace_peers.clone()).keeping_texts_in(std::path::Path::new(&dir).join("workspace-context"))));
    exts.push(Arc::new(crate::workspace::LocalMcpExtension::new(workspace_peers.clone())));
    if let Some(sc) = &sidecar { exts.extend(sc.load(cfg.get("extensions"), &platform::join(Platform::current(), &[&dir, "extensions"]), BRIDGE_VERSION)); }
    let host = ExtensionHost::new(HostOptions { extensions: exts, state_dir: Some(dir.clone()), version: BRIDGE_VERSION.into(), log: log_fn(), relay_command: vec![this_exe(), "mcp-relay".into()] });
    // Phone Use's operate tool: config.json "typesafe": {"key", "model"}, else TYPESAFE_API_KEY
    let jev = crate::jev::jev_settings(&cfg, &platform::process_env());
    let usage = crate::usage::UsageStore::open_with_jsonl(Some(&dir), crate::usage::JsonlScanConfig::default_local(), log_fn());
    let shared = Shared { phone: crate::phone::PhoneUse::factory(jev.clone(), Some(fetch.clone())), d, cfg: cfg.clone(), log_once, host: host.clone(), fetch: fetch.clone(), usage: usage.clone(), workspace: workspace_run, workspace_peers: workspace_peers.clone() };
    let hubs: Vec<Hub> = plan.agents.iter().map(|p| make_hub(p, &shared)).collect();

    // Workspace & local MCP approval gate: mutating tools ask through the hub's native session/request_permission path
    // (same card, permission-mode and Turbo rules as a harness tool call).
    {
        let registry: Arc<Mutex<HashMap<String, crate::hub::WeakHub>>> = Arc::new(Mutex::new(HashMap::new()));
        match registry.lock() {
            Ok(mut m) => { for h in &hubs { m.insert(h.id.clone(), h.downgrade()); } }
            Err(_) => log("remote workspace approval gate: the hub registry lock is poisoned"),
        }
        host.set_permission(Arc::new(move |ask: crate::ext::PermissionAsk| -> Result<crate::ext::PermissionDecision, String> {
            let hub = {
                let m = registry.lock().map_err(|_| "the bridge's hub registry is unavailable".to_string())?;
                m.get(&ask.hub_id).and_then(|w| w.upgrade())
                    .ok_or_else(|| format!("no running hub \"{}\" to ask approval for", ask.hub_id))?
            };
            hub.permit(ask)
        }));
    }

    let router = match Router::new(RouterOptions { log: log_fn(), team_file: Some(platform::join(Platform::current(), &[&dir, "team.json"])), projects_dir: Some(dir.clone()), read_file: Some(platform::join(Platform::current(), &[&dir, "reads.json"])), usage: Some(usage.clone()), workspace_peers: Some(workspace_peers.clone()), ..RouterOptions::new(hubs.clone()) }) {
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
    if let Some(t) = &tunnel_keep { t.close(); }
    if let Some(sc) = &sidecar { sc.stop(); }
    // Wait until every stopped agent has exited (up to 2.5 s so AcpProcess::stop()'s 2 s SIGKILL escalation fires
    // and reaps a stuck child/group before the bridge exits — BR S5).
    let deadline = std::time::Instant::now() + std::time::Duration::from_millis(2_500);
    while router.any_agent_alive() && std::time::Instant::now() < deadline {
        rt::sleep_ms(20);
    }
    0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn run_env_strips_workspace_secrets_and_keeps_other_vars() {
        let mut base = Env::new();
        base.insert("PATH".into(), "/usr/bin".into());
        base.insert("LEASH_WORKSPACE_TOKEN".into(), "secret-workspace-token".into());
        base.insert("LEASH_WORKSPACE_URL".into(), "http://100.64.0.2:7345/mcp".into());
        base.insert("LEASH_WORKSPACE_TUNNEL_TOKEN".into(), "tunnel-secret".into());
        base.insert("DROP_ME".into(), "x".into());
        let def = obj! { "env" => obj! { "AGENT_FLAG" => "1", "LEASH_WORKSPACE_URL" => "http://injected" }, "envUnset" => arr!["DROP_ME"] };
        let env = run_env_from(base, &def);
        assert_eq!(env.get("PATH").map(String::as_str), Some("/usr/bin"));
        assert_eq!(env.get("AGENT_FLAG").map(String::as_str), Some("1"));
        assert!(env.get("DROP_ME").is_none(), "envUnset is still honored");
        for k in ["LEASH_WORKSPACE_TOKEN", "LEASH_WORKSPACE_URL", "LEASH_WORKSPACE_TUNNEL_TOKEN"] {
            assert!(!env.contains_key(k), "an agent subprocess must not inherit {}", k);
        }
        assert!(!env.keys().any(|k| k.starts_with("LEASH_WORKSPACE")));
    }

    #[test]
    fn codex_quota_attaches_only_for_enabled_local_codex_entries() {
        let local_default = obj! { "id" => "codex", "kind" => "codex-local", "quota" => "codex" };
        assert!(should_attach_codex_quota(&local_default, true, false, false));
        // Global quota.enabled = false turns it off.
        assert!(!should_attach_codex_quota(&local_default, false, false, false));
        // Explicit off in agent config wins.
        let explicit_bool_off = obj! { "id" => "codex", "kind" => "codex-local", "quota" => false };
        assert!(!should_attach_codex_quota(&explicit_bool_off, true, false, false));
        let explicit_str_off = obj! { "id" => "codex", "kind" => "codex-local", "quota" => "off" };
        assert!(!should_attach_codex_quota(&explicit_str_off, true, false, false));
        // Remote Codex or another kind never reads this Mac's account.
        assert!(!should_attach_codex_quota(&local_default, true, true, true));
        assert!(!should_attach_codex_quota(&local_default, true, false, true));
        let other_kind = obj! { "id" => "codex", "command" => "ssh", "quota" => "codex" };
        assert!(!should_attach_codex_quota(&other_kind, true, false, false));
    }
}
