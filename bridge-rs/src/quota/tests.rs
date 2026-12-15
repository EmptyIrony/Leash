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
