use super::*;
use crate::json;
use std::sync::Mutex;

#[cfg(unix)]
fn node() -> String { std::env::var("LEASH_NODE").unwrap_or_else(|_| if crate::platform::exists("/opt/node22/bin/node") { "/opt/node22/bin/node".into() } else { "node".into() }) }
fn temp(tag: &str) -> String {
    let d = std::env::temp_dir().join(format!("agr-quota-{}-{}", tag, crate::crypto::random_hex(4))).to_string_lossy().into_owned();
    std::fs::create_dir_all(&d).unwrap();
    d
}
#[cfg(unix)]
fn script(path: &str, body: &str) {
    std::fs::write(path, body).unwrap();
    use std::os::unix::fs::PermissionsExt;
    std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o755)).unwrap();
}
fn quiet() -> LogFn { Arc::new(|_| {}) }

#[cfg(unix)]
#[test]
fn reads_agy_statusline_quota_via_a_pty_and_kills_the_tui() {
    let work = temp("pty");
    let fake = format!("{}/agy", work);
    script(&fake, &format!("#!/bin/sh\nexec '{}' '{}/tests/fixtures/fake-agy-statusline.mjs' \"$@\"\n", node(), env!("CARGO_MANIFEST_DIR")));
    let pushed = Arc::new(Mutex::new(Value::Null));
    let mut p = QuotaPoller::new(&fake, quiet());
    p.work_dir = format!("{}/w", work);
    p.timeout_ms = 8000;
    let pu = pushed.clone();
    p.set_on_update(Box::new(move |q| *pu.lock().unwrap() = q));
    let q = p.refresh(0).unwrap();
    assert_eq!(q.get("planTier").str_or_empty(), "Google AI Pro");
    let labels: Vec<String> = q.get("pools").items().iter().map(|x| x.get("label").to_js_string()).collect();
    assert_eq!(labels, ["Gemini", "Claude & GPT", "Argon"]);
    let b: Vec<(String, f64)> = q.get("pools").idx(0).get("buckets").items().iter().map(|b| (b.get("window").to_js_string(), b.get("remainingFraction").as_f64().unwrap())).collect();
    assert_eq!(b, [("5h".to_string(), 0.69), ("weekly".to_string(), 0.88)]);
    assert!(!q.to_json().contains("example.com"), "email never leaves the Mac");
    assert_eq!(*pushed.lock().unwrap(), q);
    let again = p.refresh(60_000).unwrap();
    assert_eq!(again, q, "cached");
    let _ = std::fs::remove_dir_all(&work);
}

#[cfg(unix)]
#[test]
fn failure_reports_exit_code_and_tui_text_with_email_redacted() {
    let work = temp("die");
    let fake = format!("{}/dying-agy.sh", work);
    script(&fake, "#!/bin/sh\nprintf \"\\033[31mError: not signed in as me@example.com\\033[0m\\r\\n\"\nexit 3\n");
    let mut p = QuotaPoller::new(&fake, quiet());
    p.work_dir = format!("{}/w", work);
    p.timeout_ms = 8000;
    let e = p.refresh(0).unwrap_err();
    assert!(e.contains("agy exited without statusLine output"), "{}", e);
    assert!(e.contains("Error: not signed in as <email>"), "{}", e);
    assert!(!e.contains("example.com"));
    assert_eq!(p.error().as_deref(), Some(e.as_str()));
    let _ = std::fs::remove_dir_all(&work);
}

#[test]
fn normalize_ignores_disabled_buckets_and_orders_pools() {
    let q = normalize_quota(&json::parse(r#"{"quota":{"x-5h":{"remaining_fraction":0.5,"disabled":true},"x-weekly":{"remaining_fraction":0.2}}}"#).unwrap()).unwrap();
    assert_eq!(q.get("pools").items().len(), 1);
    assert_eq!(q.get("pools").idx(0).get("buckets").items().len(), 1);
    assert_eq!(q.get("pools").idx(0).get("buckets").idx(0).get("window").str_or_empty(), "weekly");
    let q = normalize_quota(&json::parse(r#"{"plan_tier":"P","quota":{"zz__top-monthly":{"remaining_fraction":7,"remaining_amount":3},"zz__top-DAILY":{},"3p":{"remaining_fraction":-1},"gemini-5h":{"reset_time":"t"},"Alpha":null}}"#).unwrap()).unwrap();
    let ids: Vec<String> = q.get("pools").items().iter().map(|p| p.get("id").to_js_string()).collect();
    assert_eq!(ids, ["gemini", "3p", "zz__top"]);
    let top = q.get("pools").idx(2);
    assert_eq!(top.get("label").str_or_empty(), "Zz top");
    assert_eq!(top.get("buckets").to_json(), r#"[{"id":"zz__top-DAILY","window":"daily","remainingFraction":null,"remainingAmount":null,"resetTime":null},{"id":"zz__top-monthly","window":"monthly","remainingFraction":1,"remainingAmount":3,"resetTime":null}]"#);
    assert_eq!(q.get("pools").idx(1).get("buckets").idx(0).get("window").str_or_empty(), "other");
    assert_eq!(q.get("pools").idx(1).get("buckets").idx(0).get("remainingFraction").as_f64(), Some(0.0));
    assert_eq!(q.get("planTier").str_or_empty(), "P");
    assert!(normalize_quota(&json::parse(r#"{"quota":3}"#).unwrap()).is_none());
}

#[test]
fn win32_writes_statusline_cmd_and_spawns_powershell_conpty() {
    let work = temp("win");
    let spawned = Arc::new(Mutex::new(Vec::<(String, Vec<String>)>::new()));
    let (sp, w2) = (spawned.clone(), work.clone());
    let spawn: SpawnFn = Arc::new(move |r: &SpawnReq| {
        sp.lock().unwrap().push((r.cmd.to_string(), r.args.to_vec()));
        let w = w2.clone();
        rt::set_timeout(50, move || { let _ = std::fs::write(format!("{}/status.json", w), r#"{"plan_tier":"Google AI Pro","quota":{"gemini-5h":{"remaining_fraction":0.75,"reset_time":"2026-11-28T12:00:00Z"}}}"#); });
        Ok(Spawned { pid: 0, exited: rt::Deferred::new() })
    });
    let mut p = QuotaPoller::new("C:\\Users\\me\\AppData\\Local\\agy\\bin\\agy.exe", quiet());
    p.work_dir = work.clone();
    p.timeout_ms = 5000;
    p.os = "win32".into();
    p.find = Arc::new(|c: &str| if c == "pwsh" { Some("C:\\Program Files\\PowerShell\\7\\pwsh.exe".into()) } else { None });
    p.spawn = spawn;
    p.sink_command = vec!["C:\\leash\\leash-bridge.exe".into(), "quota-sink".into()];
    let q = p.refresh(0).unwrap();
    assert_eq!(q.get("planTier").str_or_empty(), "Google AI Pro");
    assert_eq!(q.get("pools").idx(0).get("buckets").idx(0).get("remainingFraction").as_f64(), Some(0.75));
    let s = spawned.lock().unwrap();
    assert_eq!(s[0].0, "C:\\Program Files\\PowerShell\\7\\pwsh.exe");
    assert_eq!(s[0].1[3], "-EncodedCommand");
    let bytes = crate::crypto::base64_decode(&s[0].1[4]);
    let ps = String::from_utf16(&bytes.chunks(2).map(|c| u16::from_le_bytes([c[0], c[1]])).collect::<Vec<_>>()).unwrap();
    assert!(ps.contains("LeashConPty") && ps.contains("CreatePseudoConsole"));
    assert!(ps.contains("$code = [LeashConPty]::Run('C:\\Users\\me\\AppData\\Local\\agy\\bin\\agy.exe', @('--settings', '{\"statusLine\":{\"type\":\"command\",\"command\":\""), "{}", &ps[ps.len() - 300..]);
    assert!(ps.ends_with("', 7000)\nexit $code\n"));
    let cmd = std::fs::read_to_string(format!("{}/statusline.cmd", work)).unwrap();
    assert!(cmd.starts_with("@echo off\r\n\"C:\\leash\\leash-bridge.exe\" \"quota-sink\" \""));
    assert!(cmd.contains("status.json\"\r\n"));
    let _ = std::fs::remove_dir_all(&work);
}

#[test]
fn concurrent_refreshes_share_one_run_and_fn_poller_checks_pools() {
    let runs = Arc::new(Mutex::new(0));
    let entered = rt::Deferred::new();
    let release = rt::Deferred::new();
    let r2 = runs.clone();
    let entered2 = entered.clone();
    let release2 = release.clone();
    let p = FnQuotaPoller::new(
        Arc::new(move || {
            *r2.lock().unwrap() += 1;
            entered2.resolve(());
            release2.wait_timeout(2000);
            Ok(obj! { "pools" => arr![] })
        }),
        quiet(),
    );
    let p2 = p.clone();
    let t = std::thread::spawn(move || p2.refresh(0));
    assert_eq!(entered.wait_timeout(2000), Some(()));
    let release3 = release.clone();
    rt::set_timeout(40, move || { release3.resolve(()); });
    let a = p.refresh(0).unwrap();
    assert_eq!(t.join().unwrap().unwrap(), a);
    assert_eq!(*runs.lock().unwrap(), 1);
    assert!(a.get("fetchedAt").as_f64().unwrap() > 0.0);
    let logs = Arc::new(Mutex::new(vec![]));
    let l2 = logs.clone();
    let bad = FnQuotaPoller::new(Arc::new(|| Ok(obj! { "x" => 1 })), Arc::new(move |s| l2.lock().unwrap().push(s)));
    assert_eq!(bad.refresh(0).unwrap_err(), "no quota");
    assert_eq!(*logs.lock().unwrap(), ["quota: no quota"]);
    assert!(bad.latest().is_null());
}

#[test]
fn tui_text_strips_escapes_and_redacts_emails() {
    let raw = "\x1b]0;title\x07\x1b[1;31mHi\x1b[0m a.b+c@mail.example.co.uk.\r\nnext\tline  x@y\r\x1b(Bz@q.r\n\n";
    assert_eq!(tail::tui_text(raw, Some("exit 2"), 240), " (exit 2): Hi <email>. | next line x@y | (<email>", "as quota.mjs: ESC ( is not a two-byte escape there");
    assert_eq!(tail::tui_text("abcdef", None, 3), ": …def");
    assert_eq!(tail::tui_text("", Some("signal SIGTERM"), 3), " (signal SIGTERM)");
}

#[test]
fn normalize_codex_maps_pro_plus_multi_limit_and_missing_used_percent() {
    // Pro account: single weekly window in `primary`, `secondary: null`, accountId/credits omitted.
    let pro = json::parse(r#"{
        "accountId": "acct-secret-123",
        "ordinaryUsageAllowed": true,
        "rateLimits": {
            "limitId": "codex",
            "limitName": null,
            "primary": { "usedPercent": 6, "windowDurationMins": 10080, "resetsAt": 1799376274 },
            "secondary": null,
            "credits": { "hasCredits": false, "unlimited": false, "balance": "0" },
            "planType": "pro"
        },
        "rateLimitsByLimitId": {
            "codex": {
                "limitId": "codex",
                "limitName": null,
                "primary": { "usedPercent": 6, "windowDurationMins": 10080, "resetsAt": 1799376274 },
                "secondary": null,
                "planType": "pro"
            }
        }
    }"#).unwrap();
    let q = normalize_codex_rate_limits(&pro).unwrap();
    assert_eq!(q.get("planTier").str_or_empty(), "Pro");
    assert!(!q.to_json().contains("acct-secret-123"));
    assert!(!q.to_json().contains("credits"));
    let pools = q.get("pools").items();
    assert_eq!(pools.len(), 1);
    assert_eq!(pools[0].get("id").str_or_empty(), "codex");
    assert_eq!(pools[0].get("label").str_or_empty(), "Codex");
    assert!(pools[0].get("model").is_null());
    let buckets = pools[0].get("buckets").items();
    assert_eq!(buckets.len(), 1, "missing secondary window must not be invented");
    assert_eq!(buckets[0].get("window").str_or_empty(), "weekly");
    assert!((buckets[0].get("remainingFraction").as_f64().unwrap() - 0.94).abs() < 1e-9);
    assert_eq!(buckets[0].get("resetMs").as_u64(), Some(1_799_376_274_000));

    // Plus + model-scoped pool + non-numeric usedPercent + unknown windowDurationMins.
    let multi = json::parse(r#"{
        "rateLimits": { "limitId": "codex", "planType": "plus" },
        "rateLimitsByLimitId": {
            "codex_spark": {
                "limitId": "codex_spark",
                "limitName": "GPT-5.3-Codex-Spark",
                "normalModelSlug": "gpt-5.3-codex-spark",
                "primary": { "usedPercent": "bad", "windowDurationMins": 300, "resetsAt": 1798142337 },
                "secondary": { "windowDurationMins": 90, "resetsAt": null },
                "planType": "plus"
            },
            "codex": {
                "limitId": "codex",
                "limitName": null,
                "primary": { "usedPercent": 10, "windowDurationMins": 10080, "resetsAt": 1798331407 },
                "secondary": { "usedPercent": 25, "windowDurationMins": 300, "resetsAt": 1798142337 },
                "planType": "plus"
            }
        }
    }"#).unwrap();
    let q2 = normalize_codex_rate_limits(&multi).unwrap();
    assert_eq!(q2.get("planTier").str_or_empty(), "Plus");
    let p2 = q2.get("pools").items();
    assert_eq!(p2.len(), 2);
    assert_eq!(p2[0].get("id").str_or_empty(), "codex", "general codex pool sorts first");
    let b0 = p2[0].get("buckets").items();
    assert_eq!(b0[0].get("window").str_or_empty(), "5h", "sorted 5h before weekly regardless of primary/secondary slot");
    assert!((b0[0].get("remainingFraction").as_f64().unwrap() - 0.75).abs() < 1e-9);
    assert_eq!(b0[1].get("window").str_or_empty(), "weekly");
    assert!((b0[1].get("remainingFraction").as_f64().unwrap() - 0.90).abs() < 1e-9);

    assert_eq!(p2[1].get("id").str_or_empty(), "codex_spark");
    assert_eq!(p2[1].get("label").str_or_empty(), "GPT-5.3-Codex-Spark");
    assert_eq!(p2[1].get("model").str_or_empty(), "gpt-5.3-codex-spark");
    let b1 = p2[1].get("buckets").items();
    assert_eq!(b1[0].get("window").str_or_empty(), "5h");
    assert!(b1[0].get("remainingFraction").is_null(), "non-numeric usedPercent must stay null");
    assert_eq!(b1[1].get("window").str_or_empty(), "other");
    assert!(b1[1].get("remainingFraction").is_null(), "missing usedPercent must stay null");

    // Typed round-trip through read_feed keeps everything intact.
    let typed = read_feed(&q).unwrap();
    assert_eq!(typed.plan_tier.as_deref(), Some("Pro"));
    assert_eq!(typed.pools[0].buckets[0].reset_ms, Some(1_799_376_274_000));
}

#[test]
fn resolve_codex_bin_prefers_env_then_path_then_bundled() {
    use crate::platform::{Env, Platform};
    let mut env = Env::new();
    env.insert("CODEX_PATH".into(), "/custom/codex".into());
    let find = |c: &str| match c {
        "/custom/codex" => Some("/custom/codex".into()),
        "codex" => Some("/opt/homebrew/bin/codex".into()),
        "/home/u/.leash/codex-acp/node_modules/.bin/codex" => Some(c.into()),
        _ => None,
    };
    assert_eq!(resolve_codex_bin(&env, "/home/u", Platform::Posix, &find).as_deref(), Some("/custom/codex"));

    let empty = Env::new();
    assert_eq!(resolve_codex_bin(&empty, "/home/u", Platform::Posix, &find).as_deref(), Some("/opt/homebrew/bin/codex"));

    let bundled_only = |c: &str| (c == "/home/u/.leash/codex-acp/node_modules/.bin/codex").then(|| c.into());
    assert_eq!(
        resolve_codex_bin(&empty, "/home/u", Platform::Posix, &bundled_only).as_deref(),
        Some("/home/u/.leash/codex-acp/node_modules/.bin/codex")
    );

    let win_bundled = |c: &str| (c == "C:\\Users\\u\\.leash\\codex-acp\\node_modules\\.bin\\codex").then(|| format!("{}.cmd", c));
    assert_eq!(
        resolve_codex_bin(&empty, "C:\\Users\\u", Platform::Win32, &win_bundled).as_deref(),
        Some("C:\\Users\\u\\.leash\\codex-acp\\node_modules\\.bin\\codex.cmd")
    );
}

#[cfg(unix)]
#[test]
fn codex_poller_handles_notifications_cache_errors_malformed_timeout_and_stop() {
    use crate::platform::Platform;
    let work = temp("codex");
    let fake_js = format!("{}/fake-codex.mjs", work);
    std::fs::write(&fake_js, r#"
import fs from 'node:fs';
import readline from 'node:readline';

const modeFile = process.env.FAKE_MODE_FILE || '';
const mode = (modeFile && fs.existsSync(modeFile)) ? fs.readFileSync(modeFile, 'utf8').trim() : (process.env.FAKE_MODE || 'ok');
const pidFile = process.env.FAKE_PID_FILE || '';
const countFile = process.env.FAKE_COUNT_FILE || '';
if (pidFile) fs.writeFileSync(pidFile, String(process.pid));
if (countFile) {
  const prev = fs.existsSync(countFile) ? Number(fs.readFileSync(countFile, 'utf8') || '0') : 0;
  fs.writeFileSync(countFile, String(prev + 1));
}
if (mode === 'hang') {
  process.on('SIGTERM', () => {}); // ignore SIGTERM so SIGKILL escalation is exercised
  setInterval(() => {}, 10000);
} else if (mode === 'early_exit') {
  process.stderr.write('fatal for user@example.com accountId: abc123 {"accountId": "acct_json"} Bearer eyJhbGciOiJIUzI1NiJ9.a.b sk-secret1234567890\n');
  process.exit(3);
} else {
const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
rl.on('line', (line) => {
  const msg = JSON.parse(line);
  if (msg.method === 'initialize') {
    process.stdout.write(JSON.stringify({ jsonrpc: '2.0', method: 'remoteControl/status/changed', params: {} }) + '\n');
    process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: 999, result: { unrelated: true } }) + '\n');
    process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: msg.id, result: { userAgent: 'fake' } }) + '\n');
  } else if (msg.method === 'account/rateLimits/read') {
    if (mode === 'malformed') {
      process.stdout.write('not valid json {{{\n');
      return;
    }
    if (mode === 'signed_out') {
      process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: msg.id, error: { code: -32600, message: 'codex account authentication required to read rate limits' } }) + '\n');
      return;
    }
    if (mode === 'api_key') {
      process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: msg.id, error: { code: -32600, message: 'chatgpt authentication required to read rate limits' } }) + '\n');
      return;
    }
    if (mode === 'unknown_rpc_error') {
      process.stdout.write(JSON.stringify({
        jsonrpc: '2.0',
        id: msg.id,
        error: {
          code: -32603,
          message: 'failed for user@example.com accountId: abc123 {"accountId": "acct_json"} Bearer eyJhbGciOiJIUzI1NiJ9.a.b sk-secret1234567890'
        }
      }) + '\n');
      return;
    }
    if (mode === 'hang_after_init') {
      setInterval(() => {}, 10000);
      return;
    }
    if (!msg.params || msg.params.excludeResetCreditDetails !== true) {
      process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: msg.id, error: { code: -32602, message: 'missing excludeResetCreditDetails' } }) + '\n');
      return;
    }
    process.stdout.write(JSON.stringify({ jsonrpc: '2.0', method: 'account/rateLimits/updated', params: {} }) + '\n');
    process.stdout.write(JSON.stringify({
      jsonrpc: '2.0',
      id: msg.id,
      result: {
        accountId: 'acct-never-leak',
        rateLimits: {
          limitId: 'codex',
          primary: { usedPercent: 6, windowDurationMins: 10080, resetsAt: 1799376274 },
          secondary: null,
          planType: 'pro'
        },
        rateLimitsByLimitId: {
          codex: {
            limitId: 'codex',
            primary: { usedPercent: 6, windowDurationMins: 10080, resetsAt: 1799376274 },
            secondary: null,
            planType: 'pro'
          }
        }
      }
    }) + '\n');
  }
});
}
"#).unwrap();

    let fake_bin = format!("{}/codex", work);
    script(&fake_bin, &format!("#!/bin/sh\nexec '{}' '{}' \"$@\"\n", node(), fake_js));

    let make_poller = |mode: &str, pid_file: &str, count_file: &str, timeout_ms: u64| {
        let mut env = crate::platform::process_env();
        env.insert("FAKE_MODE".into(), mode.into());
        env.insert("FAKE_PID_FILE".into(), pid_file.into());
        env.insert("FAKE_COUNT_FILE".into(), count_file.into());
        let b = fake_bin.clone();
        let mut p = CodexQuotaPoller::new(Arc::new(move || Some(b.clone())), env, Platform::Posix, quiet());
        p.timeout_ms = timeout_ms;
        p
    };

    // 1. Happy path with notifications/unrelated messages before answers + caching + force.
    let pid_ok = format!("{}/ok.pid", work);
    let cnt_ok = format!("{}/ok.cnt", work);
    let p_ok = make_poller("ok", &pid_ok, &cnt_ok, 5000);
    let q = p_ok.refresh(0).unwrap();
    assert_eq!(q.get("planTier").str_or_empty(), "Pro");
    assert_eq!(q.get("pools").idx(0).get("buckets").idx(0).get("window").str_or_empty(), "weekly");
    assert!(!q.to_json().contains("acct-never-leak"));
    let pid: u32 = std::fs::read_to_string(&pid_ok).unwrap().trim().parse().unwrap();
    assert!(!crate::platform::signal(pid, 0, false), "child must be gone after read");
    // Cached within 120s -> does not respawn.
    assert_eq!(p_ok.refresh(120_000).unwrap(), q);
    assert_eq!(std::fs::read_to_string(&cnt_ok).unwrap().trim(), "1");
    // Force -> respawns.
    let _ = p_ok.refresh(0).unwrap();
    assert_eq!(std::fs::read_to_string(&cnt_ok).unwrap().trim(), "2");

    // 2. Signed out & API-key errors map cleanly; last good reading stays in latest().
    let p_out = make_poller("signed_out", "", "", 5000);
    assert_eq!(p_out.refresh(0).unwrap_err(), "Codex is not signed in");
    let p_api = make_poller("api_key", "", "", 5000);
    assert_eq!(p_api.refresh(0).unwrap_err(), "Codex quota requires a ChatGPT login");
    let mode_file = format!("{}/mode.txt", work);
    std::fs::write(&mode_file, "ok").unwrap();
    let mut env_keep = crate::platform::process_env();
    env_keep.insert("FAKE_MODE_FILE".into(), mode_file.clone());
    let b_keep = fake_bin.clone();
    let mut p_keep = CodexQuotaPoller::new(Arc::new(move || Some(b_keep.clone())), env_keep, Platform::Posix, quiet());
    p_keep.timeout_ms = 5000;
    let first_good = p_keep.refresh(0).unwrap();
    std::fs::write(&mode_file, "api_key").unwrap();
    assert_eq!(p_keep.refresh(0).unwrap_err(), "Codex quota requires a ChatGPT login");
    assert_eq!(p_keep.latest(), first_good, "last good reading must be preserved on error");

    // 3. Malformed output kills child and returns error.
    let pid_mal = format!("{}/mal.pid", work);
    let p_mal = make_poller("malformed", &pid_mal, "", 5000);
    let e_mal = p_mal.refresh(0).unwrap_err();
    assert!(e_mal.contains("malformed"), "{}", e_mal);
    let pid_m: u32 = std::fs::read_to_string(&pid_mal).unwrap().trim().parse().unwrap();
    assert!(!crate::platform::signal(pid_m, 0, false), "child must be killed on malformed output");

    // 4. Unknown RPC error and early exit never forward codex text (email, accountId, JSON, tokens).
    let p_rpc = make_poller("unknown_rpc_error", "", "", 5000);
    assert_eq!(p_rpc.refresh(0).unwrap_err(), "codex rate limits unavailable (code -32603)");
    let p_die = make_poller("early_exit", "", "", 5000);
    assert_eq!(p_die.refresh(0).unwrap_err(), "codex app-server exited early (exit 3)");

    // 5. Timeout kills hung child (even ignoring SIGTERM) before refresh() returns.
    let pid_to = format!("{}/to.pid", work);
    let p_to = make_poller("hang", &pid_to, "", 350);
    let e_to = p_to.refresh(0).unwrap_err();
    assert!(e_to.contains("timed out"), "{}", e_to);
    let pid_t: u32 = std::fs::read_to_string(&pid_to).unwrap().trim().parse().unwrap();
    assert!(!crate::platform::signal(pid_t, 0, false), "child must be killed and reaped after timeout");

    // 6. Bridge/hub stop() cancels an in-flight read and kills the child.
    let pid_st = format!("{}/st.pid", work);
    let p_st = Arc::new(make_poller("hang_after_init", &pid_st, "", 10_000));
    let p_st2 = p_st.clone();
    let handle = std::thread::spawn(move || p_st2.refresh(0));
    let mut waited = 0;
    while !std::path::Path::new(&pid_st).exists() && waited < 3000 {
        rt::sleep_ms(20);
        waited += 20;
    }
    p_st.stop();
    let e_st = handle.join().unwrap().unwrap_err();
    assert_eq!(e_st, "stopped");
    let pid_s: u32 = std::fs::read_to_string(&pid_st).unwrap().trim().parse().unwrap();
    assert!(!crate::platform::signal(pid_s, 0, false), "child must be killed on stop()");

    let _ = std::fs::remove_dir_all(&work);
}
