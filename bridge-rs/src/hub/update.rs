//! Native harness self-update (`agy update`, `claude update`, `codex update`) orchestrated by each Hub.
//! State lives on the Hub and is broadcast via `{op: "agent_update"}` so every connected client sees the
//! live progress (updating -> restarting -> updated / up_to_date / failed) even across reconnects.

use super::state::State;
use super::Hub;
use crate::acp::{RpcError, RpcResult};
use crate::json::Value;
use crate::platform::{self, Env, Platform};
use crate::protocol::{self, AgentFeature, CallFailure, CallProblem, AgentUpdate, AgentUpdateFailure, AgentUpdatePush, AgentUpdateResult, AgentUpdateStage};
use crate::rt::{self, Deferred};
use std::process::Stdio;
use std::sync::Arc;

/// Max time a native CLI update command may run before we kill it and report timeout.
const UPDATE_TIMEOUT_MS: u64 = 300_000;
/// Max time to wait for an agent to restart and become ready after a successful update.
const RESTART_WATCHDOG_MS: u64 = 90_000;
/// Max time for `<cli> --version` probes before and after an update.
const VERSION_PROBE_TIMEOUT_MS: u64 = 5_000;

/// Result of running a harness's native update command.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct AgentUpdateOutcome {
    pub previous_version: Option<String>,
    pub version: Option<String>,
    pub already_latest: bool,
    /// the CLI's last output lines
    pub message: Option<String>,
}

/// Why a native update command failed (a kind the apps word; `detail` is the CLI's or the system's own text).
#[derive(Clone, Debug, PartialEq)]
pub struct AgentUpdateError {
    pub failure: AgentUpdateFailure,
    pub detail: Option<String>,
}

impl AgentUpdateError {
    pub fn new(failure: AgentUpdateFailure, detail: Option<String>) -> Self { AgentUpdateError { failure, detail } }
}

/// Anything else that went wrong (the helper could not be asked, the hub is gone): `error` with its text.
impl From<String> for AgentUpdateError {
    fn from(detail: String) -> Self { AgentUpdateError::new(AgentUpdateFailure::Error, Some(detail)) }
}
impl From<&str> for AgentUpdateError {
    fn from(detail: &str) -> Self { AgentUpdateError::from(detail.to_string()) }
}

/// Runs a harness's native update command on a background thread.
pub type UpdateAgentFn = Arc<dyn Fn() -> Result<AgentUpdateOutcome, AgentUpdateError> + Send + Sync>;

fn update(state: AgentUpdateStage, failure: Option<AgentUpdateFailure>, detail: Option<String>, version: Option<String>, previous_version: Option<String>) -> AgentUpdate {
    AgentUpdate { state, failure, detail, version, previous_version, at: rt::now_ms() }
}

impl Hub {
    pub(crate) fn set_agent_update(&self, st: &mut State, update: AgentUpdate) {
        st.agent_update = Some(update.clone());
        self.broadcast(protocol::push("agent_update", &AgentUpdatePush { agent_id: self.id.clone(), update }));
    }

    /// Called when the agent finishes starting (`ready`) or fails during a post-update restart (`failure`, with why).
    pub(crate) fn finish_update_restart(&self, st: &mut State, ok: bool, failure: Option<(AgentUpdateFailure, Option<String>)>) {
        let Some(cur) = st.agent_update.as_ref() else { return };
        if cur.state != AgentUpdateStage::Restarting {
            return;
        }
        let prev = cur.previous_version.clone();
        let ver = cur.version.clone().or_else(|| {
            st.agent_info
                .at(&["agentInfo", "version"])
                .as_str()
                .and_then(extract_version)
        });
        let next = if ok {
            update(AgentUpdateStage::Updated, None, cur.detail.clone(), ver, prev)
        } else {
            let (failure, detail) = failure.unwrap_or((AgentUpdateFailure::RestartFailed, None));
            update(AgentUpdateStage::Failed, Some(failure), detail, ver, prev)
        };
        self.set_agent_update(st, next);
    }

    pub fn update_agent_rpc(&self) -> RpcResult {
        let Some(updater) = self.update_agent.clone() else {
            return Err(RpcError::of(-32601, CallProblem::unsupported(&self.id, AgentFeature::NativeUpdate), format!("{} does not support native update", self.label)));
        };
        let started = {
            let mut st = self.lock();
            if st.stopping {
                return Err(RpcError::of(-32001, CallFailure::BridgeStopping, "bridge is stopping"));
            }
            if let Some(cur) = st.agent_update.as_ref() {
                if cur.state == AgentUpdateStage::Updating || cur.state == AgentUpdateStage::Restarting {
                    return Ok(protocol::to_value(&AgentUpdateResult { update: cur.clone(), already_updating: true }));
                }
            }
            if st.sessions.values().any(|s| super::busy(&st, s)) {
                return Err(RpcError::of(
                    -32009,
                    CallProblem::new(CallFailure::AgentWorking).agent(&self.id),
                    format!("{} has an active conversation; wait for it to finish before updating", self.label),
                ));
            }
            let started = update(AgentUpdateStage::Updating, None, None, None, None);
            self.set_agent_update(&mut st, started.clone());
            started
        };

        let hub = self.clone();
        rt::spawn("agent-update", move || {
            hub.log("starting native update");
            let res = updater();
            let restart_at = {
                let mut st = hub.lock();
                if st.stopping {
                    return;
                }
                match res {
                    Err(e) => {
                        hub.log(format!("native update failed: {:?} {}", e.failure, e.detail.as_deref().unwrap_or("")));
                        hub.set_agent_update(&mut st, update(AgentUpdateStage::Failed, Some(e.failure), e.detail, None, None));
                        return;
                    }
                    Ok(out) if out.already_latest => {
                        let ver = out.version.or(out.previous_version);
                        hub.log(format!("native update: already up to date ({})", ver.as_deref().unwrap_or("unknown")));
                        hub.set_agent_update(&mut st, update(AgentUpdateStage::UpToDate, None, out.message, ver, None));
                        return;
                    }
                    Ok(out) => {
                        hub.log(format!(
                            "native update installed ({} -> {}); restarting agent",
                            out.previous_version.as_deref().unwrap_or("?"),
                            out.version.as_deref().unwrap_or("?"),
                        ));
                        let restarting = update(AgentUpdateStage::Restarting, None, out.message, out.version, out.previous_version);
                        let at = restarting.at;
                        hub.set_agent_update(&mut st, restarting);
                        at
                    }
                }
            };

            let w = hub.weak();
            let _ = rt::set_timeout(RESTART_WATCHDOG_MS, move || {
                let Some(h) = Hub::from_weak(&w) else { return };
                let mut st = h.lock();
                if st.agent_update.as_ref().is_some_and(|u| u.state == AgentUpdateStage::Restarting && u.at == restart_at) {
                    h.finish_update_restart(&mut st, false, Some((AgentUpdateFailure::RestartTimedOut, None)));
                }
            });

            if let Err(e) = hub.restart_agent() {
                let mut st = hub.lock();
                hub.finish_update_restart(&mut st, false, Some((AgentUpdateFailure::RestartFailed, Some(e.message))));
            }
        });

        Ok(protocol::to_value(&AgentUpdateResult { update: started, already_updating: false }))
    }
}

/// Run a local harness's native `<bin> update` command, probing `--version` before and after.
pub fn run_local_cli_update(
    resolve_bin: &(dyn Fn() -> Option<String> + Send + Sync),
    env: &Env,
    platform: Platform,
) -> Result<AgentUpdateOutcome, AgentUpdateError> {
    let bin = resolve_bin().ok_or_else(|| AgentUpdateError::new(AgentUpdateFailure::CliNotFound, None))?;
    let previous_version = probe_cli_version(&bin, env, platform);
    let (ok, combined) = run_command_captured(&bin, &["update".to_string()], env, platform, UPDATE_TIMEOUT_MS)?;
    if !ok {
        return Err(AgentUpdateError::new(AgentUpdateFailure::CommandFailed, summarize_output(&combined)));
    }
    let version = probe_cli_version(&bin, env, platform);
    let already_latest = is_already_latest(&previous_version, &version, &combined);
    let message = summarize_output(&combined);
    Ok(AgentUpdateOutcome { previous_version, version, already_latest, message })
}

/// Parse the JSON returned by `helper.mjs update <harness>`.
pub fn parse_helper_update_result(j: &Value) -> AgentUpdateOutcome {
    let previous_version = j.get("previousVersion").as_str().map(String::from).filter(|s| !s.is_empty());
    let version = j.get("version").as_str().map(String::from).filter(|s| !s.is_empty());
    let already_latest = j.get("alreadyLatest").truthy();
    let message = j.get("message").as_str().map(String::from).filter(|s| !s.is_empty());
    AgentUpdateOutcome { previous_version, version, already_latest, message }
}

fn probe_cli_version(bin: &str, env: &Env, platform: Platform) -> Option<String> {
    let (ok, combined) = run_command_captured(bin, &["--version".to_string()], env, platform, VERSION_PROBE_TIMEOUT_MS).ok()?;
    if !ok {
        return None;
    }
    extract_version(&combined)
}

fn run_command_captured(
    command: &str,
    args: &[String],
    env: &Env,
    platform: Platform,
    timeout_ms: u64,
) -> Result<(bool, String), AgentUpdateError> {
    let spec = platform::spawn_spec(command, args, platform, env).map_err(|e| format!("{}: {}", command, e))?;
    let mut cmd = platform::command_for(&spec);
    platform::detach(&mut cmd);
    cmd.env_clear()
        .envs(env.iter())
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    let child = cmd.spawn().map_err(|e| format!("{}: {}", command, e))?;
    let pid = child.id();
    let out: Deferred<Result<std::process::Output, String>> =
        rt::background("cli-update", move || child.wait_with_output().map_err(|e| e.to_string()));
    let Some(res) = out.wait_timeout(timeout_ms) else {
        platform::force_kill_pid_tree(pid, true);
        return Err(AgentUpdateError::new(AgentUpdateFailure::TimedOut, None));
    };
    let output = res.map_err(|e| format!("{}: {}", command, e))?;
    let stdout = String::from_utf8_lossy(&output.stdout);
    let stderr = String::from_utf8_lossy(&output.stderr);
    let mut combined = String::new();
    if !stdout.trim().is_empty() {
        combined.push_str(&stdout);
    }
    if !stderr.trim().is_empty() {
        if !combined.is_empty() {
            combined.push('\n');
        }
        combined.push_str(&stderr);
    }
    Ok((output.status.success(), strip_ansi(&combined)))
}

/// Remove ANSI CSI and OSC escape sequences so CLI output renders cleanly in UI labels.
pub fn strip_ansi(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let bytes = input.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == 0x1b {
            if i + 1 < bytes.len() && bytes[i + 1] == b'[' {
                i += 2;
                while i < bytes.len() && !(0x40..=0x7e).contains(&bytes[i]) {
                    i += 1;
                }
                if i < bytes.len() {
                    i += 1;
                }
                continue;
            }
            if i + 1 < bytes.len() && bytes[i + 1] == b']' {
                i += 2;
                while i < bytes.len() {
                    if bytes[i] == 0x07 {
                        i += 1;
                        break;
                    }
                    if bytes[i] == 0x1b && i + 1 < bytes.len() && bytes[i + 1] == b'\\' {
                        i += 2;
                        break;
                    }
                    i += 1;
                }
                continue;
            }
        }
        let ch = input[i..].chars().next().unwrap();
        out.push(ch);
        i += ch.len_utf8();
    }
    out
}

/// Extract a semver-like version string (e.g. "1.6.0", "2.1.283", "0.177.3") from `--version` output.
pub fn extract_version(raw: &str) -> Option<String> {
    let clean = strip_ansi(raw);
    for token in clean.split(|c: char| c.is_whitespace() || matches!(c, '(' | ')' | ',' | ';' | '[' | ']')) {
        let trimmed = token.trim_start_matches('v').trim_end_matches('.');
        let mut parts = trimmed.split('.');
        let (Some(major), Some(minor)) = (parts.next(), parts.next()) else { continue };
        if !major.is_empty()
            && major.chars().all(|c| c.is_ascii_digit())
            && !minor.is_empty()
            && minor.chars().all(|c| c.is_ascii_digit())
        {
            return Some(trimmed.to_string());
        }
    }
    let first = clean.lines().map(str::trim).find(|l| !l.is_empty())?;
    Some(first.chars().take(48).collect())
}

pub fn is_already_latest(previous: &Option<String>, current: &Option<String>, output: &str) -> bool {
    if let (Some(p), Some(c)) = (previous, current) {
        if p != c {
            return false;
        }
    }
    let lower = output.to_lowercase();
    let up_to_date_phrases = [
        "already up to date",
        "already up-to-date",
        "is up to date",
        "is up-to-date",
        "up to date",
        "already on the latest",
        "already the latest",
        "already latest",
        "already at the latest",
        "no update available",
        "no updates available",
        "newest version",
    ];
    if up_to_date_phrases.iter().any(|p| lower.contains(p)) {
        return true;
    }
    matches!((previous, current), (Some(p), Some(c)) if p == c)
}

/// Distill CLI output into a single concise line (up to 220 chars) suitable for UI status/error display.
pub fn summarize_output(raw: &str) -> Option<String> {
    let clean = strip_ansi(raw);
    let lines: Vec<&str> = clean
        .lines()
        .map(|l| l.trim().trim_matches('\r'))
        .filter(|l| !l.is_empty())
        .collect();
    if lines.is_empty() {
        return None;
    }
    let tail = if lines.len() <= 2 {
        lines.join(" · ")
    } else {
        lines[lines.len() - 2..].join(" · ")
    };
    let clipped: String = tail.chars().take(220).collect();
    Some(clipped)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::client::Client;
    use crate::hub::{HubOptions, Locks};
    use crate::json::Map;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Mutex;

    fn node() -> String {
        std::env::var("LEASH_NODE").unwrap_or_else(|_| {
            if platform::exists("/opt/node22/bin/node") { "/opt/node22/bin/node".into() } else { "node".into() }
        })
    }
    fn mock() -> String { format!("{}/tests/fixtures/mock-agent.mjs", env!("CARGO_MANIFEST_DIR")) }

    fn make_hub(updater: Option<UpdateAgentFn>) -> Hub {
        let h = Hub::new(HubOptions {
            id: "agy".into(),
            agent_command: node(),
            agent_args: vec![mock()],
            agent_env: platform::process_env(),
            log: Arc::new(|_| {}),
            home: std::env::temp_dir().to_string_lossy().into_owned(),
            locks: Locks::Off,
            idle_close_ms: 0,
            update_agent: updater,
            ..Default::default()
        });
        h.start_agent();
        assert_eq!(h.agent_state(), "ready");
        h
    }

    fn wait_update_state(msgs: &Arc<Mutex<Vec<Value>>>, target: &str) -> Value {
        for _ in 0..500 {
            if let Some(m) = msgs.lock().unwrap().iter().find(|m| {
                m.get("op").as_str() == Some("agent_update") && m.at(&["update", "state"]).as_str() == Some(target)
            }) {
                return m.clone();
            }
            rt::sleep_ms(10);
        }
        panic!("timed out waiting for agent_update state={}", target);
    }

    #[test]
    fn helpers_parse_versions_and_ansi() {
        assert_eq!(strip_ansi("\x1b[32mUpdated\x1b[0m ok"), "Updated ok");
        assert_eq!(extract_version("1.6.0\n"), Some("1.6.0".into()));
        assert_eq!(extract_version("2.1.283 (Claude Code)"), Some("2.1.283".into()));
        assert_eq!(extract_version("codex-cli 0.177.3"), Some("0.177.3".into()));
        assert_eq!(extract_version("\x1b[1mv1.2.3\x1b[0m"), Some("1.2.3".into()));
        assert!(!is_already_latest(&Some("1.6.0".into()), &Some("1.6.1".into()), "Already up to date"));
        assert!(is_already_latest(&Some("1.6.0".into()), &Some("1.6.0".into()), "done"));
        assert!(is_already_latest(&None, &None, "Claude Code is already up to date."));
        assert!(!is_already_latest(&None, &None, "Successfully installed update"));
    }

    #[test]
    fn an_agent_that_exits_at_its_start_did_not_start() {
        let h = Hub::new(HubOptions {
            id: "agy".into(), agent_command: node(), agent_args: vec!["-e".into(), "console.error('no config'); process.exitCode = 3".into()], agent_env: platform::process_env(),
            log: Arc::new(|_| {}), home: std::env::temp_dir().to_string_lossy().into_owned(), locks: Locks::Off, idle_close_ms: 0, ..Default::default()
        });
        { let mut st = h.lock(); h.set_agent_update(&mut st, update(AgentUpdateStage::Restarting, None, None, None, None)); }
        h.start_agent();
        let s = h.agent_summary();
        assert_eq!(h.agent_state(), "down");
        assert_eq!(s.error.unwrap().kind, protocol::AgentProblemKind::StartFailed);
        let u = s.update.unwrap();
        assert_eq!((u.state, u.failure), (AgentUpdateStage::Failed, Some(AgentUpdateFailure::RestartFailed)));
        h.stop();
    }

    #[test]
    fn update_agent_restarts_and_finishes_as_updated() {
        let calls = Arc::new(AtomicUsize::new(0));
        let c = calls.clone();
        let h = make_hub(Some(Arc::new(move || {
            c.fetch_add(1, Ordering::SeqCst);
            rt::sleep_ms(30);
            Ok(AgentUpdateOutcome {
                previous_version: Some("1.6.0".into()),
                version: Some("1.6.1".into()),
                already_latest: false,
                message: Some("Updated to 1.6.1".into()),
            })
        })));
        let got = Arc::new(Mutex::new(Vec::new()));
        let g = got.clone();
        let client = Client::new(1, Box::new(move |v| g.lock().unwrap().push(v)), Map::new());
        h.add_client(&client);

        assert!(h.agent_summary().can_update);
        let r1 = h.handle_call(Some(&client), "bridge/updateAgent", Value::object()).unwrap();
        assert_eq!(r1.at(&["update", "state"]).as_str(), Some("updating"));
        // Second call while updating is deduplicated.
        let r2 = h.handle_call(Some(&client), "bridge/updateAgent", Value::object()).unwrap();
        assert!(r2.get("alreadyUpdating").truthy());

        wait_update_state(&got, "restarting");
        let done = wait_update_state(&got, "updated");
        assert_eq!(done.at(&["update", "version"]).as_str(), Some("1.6.1"));
        assert_eq!(done.at(&["update", "previousVersion"]).as_str(), Some("1.6.0"));
        assert_eq!(calls.load(Ordering::SeqCst), 1);
        assert_eq!(h.agent_state(), "ready");
        assert_eq!(h.agent_summary().update.map(|u| u.state), Some(AgentUpdateStage::Updated));
        h.stop();
    }

    #[test]
    fn update_agent_up_to_date_skips_restart() {
        let h = make_hub(Some(Arc::new(|| {
            Ok(AgentUpdateOutcome {
                previous_version: Some("2.1.283".into()),
                version: Some("2.1.283".into()),
                already_latest: true,
                message: Some("Already up to date".into()),
            })
        })));
        let gen_before = h.lock().agent_gen;
        let got = Arc::new(Mutex::new(Vec::new()));
        let g = got.clone();
        let client = Client::new(2, Box::new(move |v| g.lock().unwrap().push(v)), Map::new());
        h.add_client(&client);

        h.handle_call(Some(&client), "bridge/updateAgent", Value::object()).unwrap();
        let done = wait_update_state(&got, "up_to_date");
        assert_eq!(done.at(&["update", "version"]).as_str(), Some("2.1.283"));
        assert_eq!(h.lock().agent_gen, gen_before, "should not restart when already up to date");
        h.stop();
    }

    #[test]
    fn update_agent_failure_reports_error_without_restart() {
        let h = make_hub(Some(Arc::new(|| Err(AgentUpdateError::new(AgentUpdateFailure::CommandFailed, Some("network unreachable".into()))))));
        let gen_before = h.lock().agent_gen;
        let got = Arc::new(Mutex::new(Vec::new()));
        let g = got.clone();
        let client = Client::new(3, Box::new(move |v| g.lock().unwrap().push(v)), Map::new());
        h.add_client(&client);

        h.handle_call(Some(&client), "bridge/updateAgent", Value::object()).unwrap();
        let failed = wait_update_state(&got, "failed");
        assert_eq!(failed.at(&["update", "failure"]).as_str(), Some("commandFailed"));
        assert_eq!(failed.at(&["update", "detail"]).as_str(), Some("network unreachable"));
        assert_eq!(failed.get("agentId").as_str(), Some("agy"));
        assert_eq!(h.lock().agent_gen, gen_before);
        h.stop();
    }

    #[test]
    fn update_agent_unsupported_returns_error() {
        let h = make_hub(None);
        assert!(!h.agent_summary().can_update);
        let err = h.handle_call(None, "bridge/updateAgent", Value::object()).unwrap_err();
        assert_eq!(err.code, -32601);
        h.stop();
    }
}
