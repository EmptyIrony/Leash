//! Which agents can this machine run? Detection, the plan the bridge starts from, and the data behind "doctor".
//! Explicit config ("agents" in config.json) is authoritative; without it the bridge starts whatever it detects
//! (Antigravity "agy", local Claude Code and Codex ACP adapters). Nothing here installs anything.

use crate::config::{local_claude_entry, local_codex_entry, CLAUDE_ADAPTER_PKG, CODEX_ADAPTER_PKG};
use crate::json::{self, Value};
use crate::platform::{self, Env, Platform};
use crate::protocol::{AgentInstall, MissingPiece};
use crate::runtime::Bun;
use std::sync::Arc;

mod doctor;
#[cfg(test)]
mod tests;

pub use doctor::{diagnose, format_diagnosis, DiagnoseOpts};

/// Everything environment-dependent, injectable for tests.
#[derive(Clone)]
pub struct Deps {
    /// "linux", "darwin" or "win32"
    pub os: String,
    pub env: Env,
    pub home: String,
    pub find: Arc<dyn Fn(&str) -> Option<String> + Send + Sync>,
    pub exists: Arc<dyn Fn(&str) -> bool + Send + Sync>,
    pub read_json: Arc<dyn Fn(&str) -> Option<Value> + Send + Sync>,
    /// Bun (runtime.rs: built in, $LEASH_BUN or on PATH), which runs the Claude Code / Codex adapters, the helper and
    /// the sidecar.
    pub bun: Option<Bun>,
    /// The bridge's JS folder (bridge/): remote/helper.mjs, and adapters installed next to it.
    pub bridge_dir: String,
    pub config_path: String,
}

impl Deps {
    pub fn platform(&self) -> Platform { if self.os == "win32" { Platform::Win32 } else { Platform::Posix } }
    fn join(&self, parts: &[&str]) -> String { platform::join(self.platform(), parts) }

    pub fn system(bun: Option<Bun>, bridge_dir: &str) -> Deps {
        let os = match std::env::consts::OS { "macos" => "darwin", "windows" => "win32", o => o }.to_string();
        Deps { os, env: platform::process_env(), home: platform::home_dir(), find: Arc::new(platform::find_command), exists: Arc::new(platform::exists),
            read_json: Arc::new(|p: &str| std::fs::read_to_string(p).ok().and_then(|s| json::parse(&s).ok())), bun,
            bridge_dir: bridge_dir.into(), config_path: platform::join(Platform::current(), &[&crate::config::config_dir(), "config.json"]) }
    }

    /// [bun, flags…, script]; plain "bun" when there is none (the agent then shows why it cannot start).
    pub fn script(&self, script: &str) -> Vec<String> {
        crate::runtime::script_command(self.bun.as_ref().map(|b| b.path.as_str()).unwrap_or("bun"), script)
    }
}

/// The desktop app's data dir under ~/.gemini; "--app-data-dir antigravity" points agy at it.
pub fn agy_data_dir(d: &Deps) -> String { d.join(&[&d.home, ".gemini", "antigravity"]) }

pub fn default_agy_entry(d: &Deps) -> Value {
    // desktop conversations replay over ACP only when agy shares the desktop app's data dir; without the app there is none
    let args = if (d.exists)(&agy_data_dir(d)) { arr!["acp", "--app-data-dir", "antigravity"] } else { arr!["acp"] };
    obj! { "id" => "agy", "label" => "Antigravity", "command" => "agy", "args" => args, "quota" => "statusline" }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Adapter { /** an npm package's JS entry, run on Bun (else an executable) */ pub js: bool, pub path: String, pub version: Option<String> }

/// An npm-installed ACP adapter: under $<env_dir>, ~/.leash/<dir>, next to the bridge, or its global command. Never npx.
fn find_adapter(d: &Deps, pkg: &str, env_dir: &str, dir: &str, bin: &str) -> Option<Adapter> {
    let leash = d.join(&[&d.home, ".leash", dir]);
    let roots: Vec<&str> = [d.env.get(env_dir).map(String::as_str), Some(leash.as_str()), Some(d.bridge_dir.as_str())].into_iter().flatten().filter(|r| !r.is_empty()).collect();
    let pkg_parts: Vec<&str> = pkg.split('/').collect();
    for r in roots {
        let js = d.join(&[&[r, "node_modules"][..], &pkg_parts, &["dist", "index.js"]].concat());
        if (d.exists)(&js) {
            let version = (d.read_json)(&d.join(&[&[r, "node_modules"][..], &pkg_parts, &["package.json"]].concat())).and_then(|j| j.get("version").as_str().map(String::from));
            return Some(Adapter { js: true, path: js, version });
        }
    }
    (d.find)(bin).map(|path| Adapter { js: false, path, version: None })
}

pub fn find_claude_adapter(d: &Deps) -> Option<Adapter> { find_adapter(d, CLAUDE_ADAPTER_PKG, "LEASH_CLAUDE_ACP_DIR", "claude-acp", "claude-agent-acp") }
pub fn find_codex_adapter(d: &Deps) -> Option<Adapter> { find_adapter(d, CODEX_ADAPTER_PKG, "LEASH_CODEX_ACP_DIR", "codex-acp", "codex-acp") }

fn adapter_json(a: &Option<Adapter>) -> Value {
    a.as_ref().map(|a| obj! { "kind" => if a.js { "js" } else { "bin" }, "path" => a.path.as_str(), "version" => a.version.clone().map(Value::from).unwrap_or(Value::Null) }).unwrap_or(Value::Null)
}

/// {command, args} for an adapter: a JS file runs on Bun.
fn adapter_run(a: &Option<Adapter>, d: &Deps) -> (Value, Value) {
    match a {
        None => (Value::Null, arr![]),
        Some(a) if a.js => match &d.bun {
            Some(_) => { let mut c = d.script(&a.path); let bun = c.remove(0); (bun.into(), Value::Array(c.into_iter().map(Value::from).collect())) }
            None => (Value::Null, arr![]),
        },
        Some(a) => (a.path.as_str().into(), arr![]),
    }
}

/// `{...base, ...entry}`
fn spread(base: Value, entry: &Value) -> Value { let mut o = base; for (k, v) in entry.as_object().into_iter().flat_map(|m| m.iter()) { o.set(k.as_str(), v.clone()); } o }

/// Fill in what a "claude-local" / "codex-local" entry leaves out (adapter location, local helper, env); others pass through.
pub fn materialize(entry: &Value, d: &Deps) -> Value {
    match entry.get("kind").str_or_empty() {
        "codex-local" => {
            let adapter = find_codex_adapter(d);
            let (command, args) = adapter_run(&adapter, d);
            // no browser sign-in from a phone; default quota="codex" so saved configs without "quota" inherit it
            let mut o = spread(obj! { "home" => d.home.as_str(), "quota" => "codex", "env" => obj! { "NO_BROWSER" => "1" }, "command" => command, "args" => args }, entry);
            o.set("adapter", adapter_json(&adapter));
            o
        }
        "claude-local" => {
            let adapter = find_claude_adapter(d);
            let claude = (d.find)("claude");
            let (command, args) = adapter_run(&adapter, d);
            let helper = Value::Array(d.script(&d.join(&[&d.bridge_dir, "remote", "helper.mjs"])).into_iter().map(Value::from).collect());
            let env = claude.as_ref().map(|c| obj! { "CLAUDE_CODE_EXECUTABLE" => c.as_str() }).unwrap_or_else(Value::object);
            let mut o = spread(obj! { "home" => d.home.as_str(), "helper" => helper, "env" => env, "command" => command, "args" => args }, entry);
            o.set("adapter", adapter_json(&adapter));
            o.set("claudeCli", claude.map(Value::from).unwrap_or(Value::Null));
            o
        }
        _ => entry.clone(),
    }
}

/// What a missing agent needs, as data: the apps word it (protocol::MissingPiece); `install_text` is the CLI's and
/// the log's English.
pub fn install_need(entry: &Value, d: &Deps) -> AgentInstall {
    let need = |missing, run: Option<String>| AgentInstall { missing, run, command: None, config_path: None };
    let kind = entry.get("kind").str_or_empty();
    if (kind == "claude-local" || kind == "codex-local") && d.bun.is_none() && materialize(entry, d).get("adapter").get("kind").str_or_empty() == "js" { return need(MissingPiece::JsRuntime, None); }
    if kind == "claude-local" {
        return need(MissingPiece::ClaudeAdapter, Some(format!("npm install --prefix \"{}\" {}", d.join(&[&d.home, ".leash", "claude-acp"]), CLAUDE_ADAPTER_PKG)));
    }
    if kind == "codex-local" {
        return need(MissingPiece::CodexAdapter, Some(format!("npm install --prefix \"{}\" {}", d.join(&[&d.home, ".leash", "codex-acp"]), CODEX_ADAPTER_PKG)));
    }
    let command = entry.get("command").to_js_string();
    let base = command.rsplit(['/', '\\']).next().unwrap_or("").to_lowercase();
    if entry.get("id").str_or_empty() == "agy" || base == "agy" || base.starts_with("agy.") { return need(MissingPiece::AgyCli, None); }
    AgentInstall { missing: MissingPiece::Command, run: None, command: Some(command), config_path: Some(d.config_path.clone()) }
}

/// `install_need` in English, for `leash doctor`, the CLI and the log (`agent`: whose `command`, when known).
pub fn install_text(i: &AgentInstall, agent: Option<&str>) -> String {
    let run = i.run.as_deref().unwrap_or_default();
    match i.missing {
        MissingPiece::AgyCli => "agy not found: install the Antigravity CLI and open a new terminal so PATH is refreshed, or set \"command\" to its full path".into(),
        MissingPiece::JsRuntime => "no JavaScript runtime: this adapter runs on Bun, which release builds carry; this build has none, so install Bun (https://bun.sh) or set LEASH_BUN".into(),
        MissingPiece::ClaudeAdapter => format!("Claude Code adapter not found: {} (needs the claude CLI, logged in); the bridge finds it on its next start", run),
        MissingPiece::CodexAdapter => format!("Codex adapter not found: {} (uses your Codex sign-in in ~/.codex: if there is none, run codex login, or the bundled node_modules/.bin/codex login in that folder); the bridge finds it on its next start", run),
        MissingPiece::Command => format!(
            "command \"{}\" not found: fix \"command\"{} in {}",
            i.command.as_deref().unwrap_or_default(),
            agent.map(|a| format!(" of agent \"{}\"", a)).unwrap_or_default(),
            i.config_path.as_deref().unwrap_or_default()
        ),
    }
}

/// Every way in `install`, in English (the first, then "or" the others).
pub fn install_hint(install: &[AgentInstall], agent: Option<&str>) -> String {
    let mut parts = install.iter().map(|i| install_text(i, agent));
    let first = parts.next().unwrap_or_default();
    parts.fold(first, |s, p| format!("{} (or set up Claude Code: {})", s, p))
}

#[derive(Clone, Debug)]
pub struct Planned {
    pub id: String, pub label: String, pub entry: Value, pub def: Value, pub command: Option<String>, pub ok: bool,
    /// Not ok: what would fix it (sent to the apps), and that in English (`install_hint`: doctor, the CLI, the log).
    pub install: Vec<AgentInstall>, pub hint: Option<String>, pub source: &'static str,
}
pub struct Plan { pub explicit: bool, pub agents: Vec<Planned>, pub absent: Vec<Planned> }

fn probe(entry: &Value, source: &'static str, d: &Deps) -> Planned {
    let def = materialize(entry, d);
    // the built-in Bun counts as there before it is unpacked (doctor only looks)
    let builtin = |c: &str| d.bun.as_ref().is_some_and(|b| b.builtin && b.path == c);
    let command = def.get("command").as_str().filter(|c| !c.is_empty()).and_then(|c| if builtin(c) { Some(c.to_string()) } else { (d.find)(c) });
    let id = def.get("id").to_js_string();
    let label = def.get("label").as_str().map(String::from).unwrap_or_else(|| id.clone());
    let install = if command.is_some() { vec![] } else { vec![install_need(entry, d)] };
    let hint = (!install.is_empty()).then(|| install_hint(&install, Some(&id)));
    Planned { id, label, entry: entry.clone(), ok: command.is_some(), install, hint, def, command, source }
}

/// What the bridge starts. Agents in config: all of them, in order (a missing command is reported, never dropped). No agents
/// in config: only what is detected; none found -> one unavailable agy so the bridge still runs and the phone shows why.
/// LEASH_AGENT_CMD / LEASH_AGENT_ARGS replace the first agent's command (tests, single-agent debugging).
pub fn plan_agents(cfg: &Value, d: &Deps) -> Result<Plan, String> {
    let mut explicit = cfg.get("agents").items().len() > 0;
    let mut defs: Option<Vec<Value>> = explicit.then(|| cfg.get("agents").items().to_vec());
    if let Some(over) = d.env.get("LEASH_AGENT_CMD").filter(|s| !s.is_empty()) {
        let args = match d.env.get("LEASH_AGENT_ARGS").filter(|s| !s.is_empty()) { Some(a) => Some(json::parse(a).map_err(|e| format!("LEASH_AGENT_ARGS: {}", e))?), None => None };
        let mut list = defs.unwrap_or_else(|| vec![default_agy_entry(d)]);
        list[0].set("command", over.as_str());
        if let Some(a) = args { list[0].set("args", a); }
        defs = Some(list);
        explicit = true;
    }
    if let Some(defs) = defs { return Ok(Plan { explicit, agents: defs.iter().map(|a| probe(a, "config", d)).collect(), absent: vec![] }); }
    let found = [probe(&default_agy_entry(d), "detected", d), probe(&local_claude_entry(), "detected", d), probe(&local_codex_entry(), "detected", d)];
    let (ok, absent): (Vec<Planned>, Vec<Planned>) = found.iter().cloned().partition(|a| a.ok);
    if !ok.is_empty() { return Ok(Plan { explicit, agents: ok, absent }); }
    let mut agy = found[0].clone();
    agy.source = "default";
    agy.install.extend(found[1].install.iter().cloned());
    agy.hint = Some(install_hint(&agy.install, Some(&agy.id)));
    Ok(Plan { explicit, agents: vec![agy], absent: vec![] })
}

/// Entries to write to config.json when the config had no explicit list yet (add-claude, remove-claude): what is detected now.
pub fn detected_entries(plan: &Plan) -> Vec<Value> { plan.agents.iter().filter(|a| a.ok).map(|a| a.entry.clone()).collect() }

pub struct Support { pub ok: bool, pub reason: Option<String> }
fn no(reason: String) -> Support { Support { ok: false, reason: Some(reason) } }
const YES: Support = Support { ok: true, reason: None };

/// Antigravity quota needs a pty for agy's TUI: script(1) on Unix, PowerShell + ConPTY on Windows.
pub fn quota_support(d: &Deps) -> Support {
    if d.os == "win32" || (d.find)("script").is_some() { YES } else { no("`script` (util-linux / bsdutils) not found".into()) }
}

/// The Antigravity "busy on the desktop" lock: presence locks (lsof) and ps on Unix, Restart Manager (PowerShell) on
/// Windows; the database is read by the bridge's own SQLite everywhere.
pub fn lock_support(d: &Deps, data_dir: &str) -> Support {
    if !(d.exists)(data_dir) { return no(format!("{} does not exist (no desktop app data)", data_dir)); }
    if d.os == "win32" { return YES; }
    let missing: Vec<&str> = ["lsof", "ps"].into_iter().filter(|c| (d.find)(c).is_none()).collect();
    if missing.is_empty() { YES } else { no(format!("{} not found", missing.join(", "))) }
}
