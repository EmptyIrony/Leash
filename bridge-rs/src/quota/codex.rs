//! Codex live quota through `codex app-server --stdio` (`account/rateLimits/read`):
//! spawns a one-shot app-server over plain pipes (works on Unix and Windows), completes the
//! `initialize` handshake, reads `account/rateLimits/read` with `excludeResetCreditDetails: true`,
//! normalizes the response, and always terminates and reaps the child process.

use super::{QuotaResult, Shared};
use crate::hub::{LogFn, QuotaApi, BRIDGE_VERSION};
use crate::json::{self, Value};
use crate::platform::{self, Env, Platform};
use crate::rt::{self, Deferred};
use std::io::{BufRead, BufReader, Read, Write};
use std::process::{ChildStdin, ExitStatus, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

/// Default timeout for a single one-shot Codex quota read.
pub const DEFAULT_TIMEOUT_MS: u64 = 15_000;

/// Resolve the `codex` binary in priority order: `CODEX_PATH`, `codex` on `PATH`, then the copy
/// bundled inside `~/.leash/codex-acp/node_modules/.bin/codex`.
pub fn resolve_codex_bin(
    env: &Env,
    home: &str,
    plat: Platform,
    find: &(dyn Fn(&str) -> Option<String> + Send + Sync),
) -> Option<String> {
    let bundled = platform::join(plat, &[home, ".leash", "codex-acp", "node_modules", ".bin", "codex"]);
    env.get("CODEX_PATH")
        .filter(|s| !s.is_empty())
        .and_then(|s| find(s))
        .or_else(|| find("codex"))
        .or_else(|| find(&bundled))
}

fn format_plan_type(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    let lower = trimmed.to_ascii_lowercase();
    match lower.as_str() {
        "unknown" => None,
        "free" => Some("Free".into()),
        "go" => Some("Go".into()),
        "plus" => Some("Plus".into()),
        "pro" => Some("Pro".into()),
        "prolite" => Some("Pro Lite".into()),
        "promax" => Some("Pro Max".into()),
        "team" => Some("Team".into()),
        "business" => Some("Business".into()),
        "enterprise" | "ent26" => Some("Enterprise".into()),
        "edu" => Some("Edu".into()),
        "edu_plus" => Some("Edu Plus".into()),
        "edu_pro" => Some("Edu Pro".into()),
        "sci" => Some("Sci".into()),
        "sci_plus" => Some("Sci Plus".into()),
        _ => {
            let words: Vec<String> = trimmed
                .split(['_', '-'])
                .filter(|w| !w.is_empty())
                .map(|w| {
                    let mut chars = w.chars();
                    match chars.next() {
                        Some(first) => first.to_uppercase().chain(chars).collect(),
                        None => String::new(),
                    }
                })
                .collect();
            (!words.is_empty()).then(|| words.join(" "))
        }
    }
}

/// Classify a Codex `RateLimitWindow` solely by `windowDurationMins`.
fn window_label_from_mins(mins: Option<i64>) -> &'static str {
    match mins {
        Some(300) => "5h",
        Some(1440) => "daily",
        Some(10080) => "weekly",
        Some(m) if (40320..=44640).contains(&m) => "monthly",
        _ => "other",
    }
}

fn bucket_order(window: &str) -> usize {
    match window {
        "5h" => 0,
        "daily" => 1,
        "weekly" => 2,
        "monthly" => 3,
        _ => 4,
    }
}

/// Normalize a `GetAccountRateLimitsResponse` (`account/rateLimits/read` `result`) into the loose
/// feed shape consumed by `quota::read_feed`.
///
/// Never copies `accountId`, `credits`, `individualLimit`, or other non-QuotaInfo fields.
pub fn normalize_codex_rate_limits(result: &Value) -> Option<Value> {
    if !result.is_object() {
        return None;
    }

    let mut entries: Vec<(String, &Value)> = Vec::new();
    if let Some(by_id) = result.get("rateLimitsByLimitId").as_object() {
        for (key, snap) in by_id.iter() {
            if snap.is_object() {
                let id = snap
                    .get("limitId")
                    .as_str()
                    .filter(|s| !s.is_empty())
                    .unwrap_or(key.as_str());
                entries.push((if id.is_empty() { "codex" } else { id }.to_string(), snap));
            }
        }
    }
    if entries.is_empty() {
        let fallback = result.get("rateLimits");
        if fallback.is_object() {
            let id = fallback
                .get("limitId")
                .as_str()
                .filter(|s| !s.is_empty())
                .unwrap_or("codex");
            entries.push((id.to_string(), fallback));
        }
    }
    if entries.is_empty() {
        return None;
    }

    // Prefer the primary "codex" snapshot's planType, then top-level rateLimits, then any snapshot.
    let plan_tier = entries
        .iter()
        .find(|(id, _)| id == "codex")
        .and_then(|(_, s)| s.get("planType").as_str())
        .or_else(|| result.get("rateLimits").get("planType").as_str())
        .or_else(|| entries.iter().find_map(|(_, s)| s.get("planType").as_str()))
        .and_then(format_plan_type);

    let mut pools: Vec<(String, Value)> = Vec::new();
    for (limit_id, snap) in entries {
        let mut buckets: Vec<Value> = Vec::new();
        for slot in ["primary", "secondary"] {
            let w = snap.get(slot);
            if !w.is_object() {
                continue;
            }
            let mins = w.get("windowDurationMins").as_f64().and_then(|v| {
                if v.is_finite() && v >= 0.0 && v.fract() == 0.0 {
                    Some(v as i64)
                } else {
                    None
                }
            });
            let window = window_label_from_mins(mins);
            // Missing or non-numeric usedPercent yields null (never fabricated 0% or 100%).
            let remaining_fraction = w
                .get("usedPercent")
                .as_f64()
                .filter(|p| p.is_finite())
                .map(|used| Value::from(((100.0 - used) / 100.0).clamp(0.0, 1.0)))
                .unwrap_or(Value::Null);
            let reset_ms = w
                .get("resetsAt")
                .as_f64()
                .filter(|v| v.is_finite() && *v > 0.0)
                .map(|secs| Value::from((secs as u64).saturating_mul(1000)))
                .unwrap_or(Value::Null);

            let base_id = format!("{}-{}", limit_id, window);
            let bucket_id = if buckets.iter().any(|b| b.get("id").str_or_empty() == base_id) {
                format!("{}-{}", base_id, slot)
            } else {
                base_id
            };

            buckets.push(obj! {
                "id" => bucket_id.as_str(),
                "window" => window,
                "remainingFraction" => remaining_fraction,
                "resetMs" => reset_ms,
            });
        }
        if buckets.is_empty() {
            continue;
        }
        buckets.sort_by_key(|b| bucket_order(b.get("window").str_or_empty()));

        let limit_name = snap.get("limitName").as_str().filter(|s| !s.is_empty());
        let normal_model = snap.get("normalModelSlug").as_str().filter(|s| !s.is_empty());
        let (label, model): (String, Option<&str>) = if limit_id == "codex" {
            (limit_name.unwrap_or("Codex").to_string(), None)
        } else {
            (
                limit_name.unwrap_or(&limit_id).to_string(),
                normal_model.or(limit_name),
            )
        };

        let mut pool = obj! {
            "id" => limit_id.as_str(),
            "label" => label.as_str(),
            "buckets" => Value::Array(buckets),
        };
        if let Some(m) = model {
            pool.set("model", m);
        }
        pools.push((limit_id, pool));
    }

    if pools.is_empty() {
        return None;
    }

    // "codex" general pool first, then additional pools alphabetically.
    pools.sort_by(|(a, _), (b, _)| {
        let ra = if a == "codex" { 0 } else { 1 };
        let rb = if b == "codex" { 0 } else { 1 };
        ra.cmp(&rb).then_with(|| crate::text::locale_cmp(a, b))
    });
    let list: Vec<Value> = pools.into_iter().map(|(_, p)| p).collect();

    Some(obj! {
        "planTier" => plan_tier.map(Value::from).unwrap_or(Value::Null),
        "pools" => Value::Array(list),
        "fetchedAt" => rt::now_ms(),
    })
}

/// Redact emails, bearer/JWT/API tokens, and accountId fragments from any error string before it
/// can reach a log or an app.
pub fn sanitize_codex_error(raw: &str) -> String {
    let cleaned = super::tail::tui_text(raw, None, 220);
    let cleaned = cleaned.strip_prefix(": ").unwrap_or(&cleaned);
    let mut out = String::with_capacity(cleaned.len());
    let mut redact_next = false;
    for tok in cleaned.split_whitespace() {
        if !out.is_empty() {
            out.push(' ');
        }
        let lower = tok.to_ascii_lowercase();
        if redact_next {
            out.push_str("<redacted>");
            redact_next = false;
            continue;
        }
        if lower == "bearer" {
            out.push_str("Bearer");
            redact_next = true;
            continue;
        }
        if is_secret_token(tok, &lower) {
            out.push_str("<redacted>");
            continue;
        }
        if let Some(redacted) = redact_key_value(tok) {
            out.push_str(&redacted);
            continue;
        }
        out.push_str(tok);
    }
    let count = out.chars().count();
    if count > 160 {
        format!("{}…", out.chars().take(159).collect::<String>())
    } else {
        out
    }
}

fn is_secret_token(tok: &str, lower: &str) -> bool {
    let trimmed = tok.trim_matches(|c: char| matches!(c, '"' | '\'' | ',' | ';' | ')' | '(' | '}' | '{'));
    let tl = lower.trim_matches(|c: char| matches!(c, '"' | '\'' | ',' | ';' | ')' | '(' | '}' | '{'));
    // JWTs (`eyJ... . ...`), OpenAI API / session keys (`sk-...`, `sess-...`), or very long opaque tokens
    if trimmed.starts_with("eyJ") && trimmed.matches('.').count() >= 2 {
        return true;
    }
    if (tl.starts_with("sk-") || tl.starts_with("sess-")) && trimmed.len() >= 12 {
        return true;
    }
    false
}

fn redact_key_value(tok: &str) -> Option<String> {
    let (sep_idx, sep) = tok
        .find('=')
        .map(|i| (i, '='))
        .or_else(|| tok.find(':').map(|i| (i, ':')))?;
    let key = tok[..sep_idx]
        .trim_matches(|c: char| matches!(c, '"' | '\'' | '{' | '(' | '['))
        .to_ascii_lowercase();
    let sensitive = matches!(
        key.as_str(),
        "accountid"
            | "account_id"
            | "chatgpt_account_id"
            | "email"
            | "token"
            | "access_token"
            | "accesstoken"
            | "refresh_token"
            | "refreshtoken"
            | "id_token"
            | "idtoken"
            | "authorization"
            | "api_key"
            | "apikey"
    );
    sensitive.then(|| format!("{}{}<redacted>", &tok[..sep_idx], sep))
}

fn map_rpc_error(err: &Value) -> String {
    let raw = err.get("message").as_str().unwrap_or("");
    let lower = raw.to_ascii_lowercase();
    if lower.contains("chatgpt authentication required") {
        return "Codex quota requires a ChatGPT login".into();
    }
    if lower.contains("codex account authentication required")
        || lower.contains("authentication required")
        || lower.contains("not logged in")
    {
        return "Codex is not signed in".into();
    }
    if lower.contains("unauthorized") || lower.contains("401") || lower.contains("token_expired") || lower.contains("token_revoked") {
        return "Codex sign-in expired".into();
    }
    let clean = sanitize_codex_error(raw);
    if clean.is_empty() {
        "codex rate limits unavailable".into()
    } else {
        clean
    }
}

fn write_line(stdin: &Arc<Mutex<Option<ChildStdin>>>, msg: &Value) -> Result<(), String> {
    let mut guard = stdin.lock().unwrap();
    let Some(s) = guard.as_mut() else {
        return Err("codex stdin closed".into());
    };
    let line = format!("{}\n", msg.to_json());
    s.write_all(line.as_bytes()).map_err(|e| format!("write to codex failed: {}", crate::acp::io_code(&e)))?;
    s.flush().map_err(|e| format!("flush to codex failed: {}", crate::acp::io_code(&e)))
}

fn id_is(msg: &Value, expected: i64) -> bool {
    msg.get("id")
        .as_f64()
        .is_some_and(|v| v.is_finite() && v.fract() == 0.0 && (v as i64) == expected)
}

/// One-shot Codex quota poller backed by `codex app-server --stdio`.
pub struct CodexQuotaPoller {
    pub resolve_bin: Arc<dyn Fn() -> Option<String> + Send + Sync>,
    pub args: Vec<String>,
    pub env: Env,
    pub platform: Platform,
    pub timeout_ms: u64,
    active_pid: Arc<Mutex<Option<u32>>>,
    stopped: Arc<AtomicBool>,
    stop_signal: Deferred<()>,
    s: Shared,
}

impl CodexQuotaPoller {
    pub fn new(
        resolve_bin: Arc<dyn Fn() -> Option<String> + Send + Sync>,
        env: Env,
        platform: Platform,
        log: LogFn,
    ) -> Self {
        CodexQuotaPoller {
            resolve_bin,
            args: vec!["app-server".into(), "--stdio".into()],
            env,
            platform,
            timeout_ms: DEFAULT_TIMEOUT_MS,
            active_pid: Arc::new(Mutex::new(None)),
            stopped: Arc::new(AtomicBool::new(false)),
            stop_signal: Deferred::new(),
            s: Shared::new(log),
        }
    }

    pub fn error(&self) -> Option<String> {
        self.s.error.lock().unwrap().clone()
    }

    fn stop_active(&self) {
        self.stopped.store(true, Ordering::SeqCst);
        self.stop_signal.resolve(());
        if let Some(pid) = *self.active_pid.lock().unwrap() {
            platform::force_kill_pid_tree(pid, true);
        }
    }

    fn run(&self) -> QuotaResult {
        if self.stopped.load(Ordering::SeqCst) {
            return Err("stopped".into());
        }
        let Some(bin) = (self.resolve_bin)() else {
            return Err("codex CLI not found".into());
        };
        let spec = platform::spawn_spec(&bin, &self.args, self.platform, &self.env)
            .map_err(|e| sanitize_codex_error(&e))?;
        let mut cmd = platform::command_for(&spec);
        cmd.env_clear()
            .envs(self.env.iter())
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());

        let mut child = platform::spawn(cmd, true)
            .map_err(|e| format!("failed to start codex: {}", crate::acp::io_code(&e)))?;
        let pid = child.id();
        {
            let mut g = self.active_pid.lock().unwrap();
            *g = Some(pid);
        }
        if self.stopped.load(Ordering::SeqCst) {
            platform::force_kill_pid_tree(pid, true);
            let _ = child.wait();
            *self.active_pid.lock().unwrap() = None;
            return Err("stopped".into());
        }

        let stdin = Arc::new(Mutex::new(child.take_stdin()));
        let stdout = child.take_stdout();
        let stderr = child.take_stderr();

        let exited: Deferred<Option<ExitStatus>> = Deferred::new();
        let exited_reaper = exited.clone();
        rt::spawn("codex-quota-reap", move || {
            let status = child.wait().ok();
            exited_reaper.resolve(status);
        });

        let stderr_buf: Deferred<String> = Deferred::new();
        let stderr_done = stderr_buf.clone();
        rt::spawn("codex-quota-stderr", move || {
            let mut buf = Vec::new();
            if let Some(mut se) = stderr {
                let mut limited = se.by_ref().take(4096);
                let _ = limited.read_to_end(&mut buf);
                // Drain remaining bytes so the child never blocks on a full stderr pipe.
                let mut sink = [0u8; 1024];
                while se.read(&mut sink).unwrap_or(0) > 0 {}
            }
            stderr_done.resolve(String::from_utf8_lossy(&buf).into_owned());
        });

        let outcome: Deferred<QuotaResult> = Deferred::new();
        let outcome_worker = outcome.clone();
        let stdin_worker = stdin.clone();
        rt::spawn("codex-quota-io", move || {
            let res = run_protocol(&stdin_worker, stdout);
            outcome_worker.resolve(res);
        });

        let start = rt::now_ms();
        let deadline = start.saturating_add(self.timeout_ms);
        let mut result = loop {
            if self.stopped.load(Ordering::SeqCst) {
                break Err("stopped".into());
            }
            let now = rt::now_ms();
            if now >= deadline {
                break Err("timed out waiting for codex rate limits".into());
            }
            let wait = (deadline - now).min(50);
            if let Some(r) = outcome.wait_timeout(wait) {
                break if self.stopped.load(Ordering::SeqCst) {
                    Err("stopped".into())
                } else {
                    r
                };
            }
        };

        // Always close stdin and guarantee the child process tree is dead and reaped before returning.
        drop(stdin.lock().unwrap().take());
        let grace = if result.is_ok() && !self.stopped.load(Ordering::SeqCst) { 200 } else { 0 };
        let status = if let Some(st) = exited.wait_timeout(grace) {
            st
        } else {
            platform::kill_pid_tree(pid, true);
            if let Some(st) = exited.wait_timeout(300) {
                st
            } else {
                platform::force_kill_pid_tree(pid, true);
                exited.wait_timeout(2000).flatten()
            }
        };
        *self.active_pid.lock().unwrap() = None;

        if let Err(ref mut msg) = result {
            if msg == "codex app-server exited early" {
                let code_part = status
                    .and_then(|s| s.code())
                    .map(|c| format!(" (exit {})", c))
                    .unwrap_or_default();
                let tail = stderr_buf
                    .wait_timeout(200)
                    .map(|s| sanitize_codex_error(&s))
                    .unwrap_or_default();
                if tail.is_empty() {
                    *msg = format!("codex app-server exited early{}", code_part);
                } else {
                    *msg = format!("codex app-server exited early{}: {}", code_part, tail);
                }
            }
        }

        result
    }
}

fn run_protocol(stdin: &Arc<Mutex<Option<ChildStdin>>>, stdout: Option<std::process::ChildStdout>) -> QuotaResult {
    let Some(stdout) = stdout else {
        return Err("codex stdout unavailable".into());
    };
    let init = obj! {
        "jsonrpc" => "2.0",
        "id" => 1,
        "method" => "initialize",
        "params" => obj! {
            "clientInfo" => obj! {
                "name" => "leash-bridge",
                "title" => "Leash Bridge",
                "version" => BRIDGE_VERSION,
            }
        }
    };
    write_line(stdin, &init)?;

    let mut reader = BufReader::new(stdout);
    let mut line = String::new();
    let mut initialized = false;
    loop {
        line.clear();
        let n = reader
            .read_line(&mut line)
            .map_err(|e| format!("read from codex failed: {}", crate::acp::io_code(&e)))?;
        if n == 0 {
            return Err("codex app-server exited early".into());
        }
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        let msg = json::parse(trimmed).map_err(|_| "malformed response from codex app-server".to_string())?;
        if !msg.is_object() {
            return Err("malformed response from codex app-server".into());
        }
        if !initialized {
            if !id_is(&msg, 1) {
                // Server notifications or unrelated messages before the initialize answer.
                continue;
            }
            if msg.get("error").is_object() {
                return Err(map_rpc_error(msg.get("error")));
            }
            initialized = true;
            write_line(stdin, &obj! { "jsonrpc" => "2.0", "method" => "initialized" })?;
            let req = obj! {
                "jsonrpc" => "2.0",
                "id" => 2,
                "method" => "account/rateLimits/read",
                "params" => obj! { "excludeResetCreditDetails" => true }
            };
            write_line(stdin, &req)?;
            continue;
        }

        if !id_is(&msg, 2) {
            // Server notifications (e.g. remoteControl/status/changed) or unrelated messages.
            continue;
        }
        if msg.get("error").is_object() {
            return Err(map_rpc_error(msg.get("error")));
        }
        return normalize_codex_rate_limits(msg.get("result"))
            .ok_or_else(|| "codex returned no rate limits".to_string());
    }
}

impl Drop for CodexQuotaPoller {
    fn drop(&mut self) {
        self.stop_active();
    }
}

impl QuotaApi for CodexQuotaPoller {
    fn latest(&self) -> Value {
        self.s.latest.lock().unwrap().clone()
    }
    fn refresh(&self, max_age_ms: u64) -> QuotaResult {
        self.s.refresh(max_age_ms, || self.run())
    }
    fn set_on_update(&self, f: Box<dyn Fn(Value) + Send + Sync>) {
        *self.s.on_update.lock().unwrap() = Some(Arc::from(f));
    }
    fn stop(&self) {
        self.stop_active();
    }
}
