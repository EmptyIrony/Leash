use super::*;
use std::sync::Mutex;

const A: &str = "aaaaaaaa-1111-2222-3333-444444444444";
const B: &str = "bbbbbbbb-1111-2222-3333-444444444444";
const C: &str = "cccccccc-1111-2222-3333-444444444444";
const D: &str = "dddddddd-1111-2222-3333-444444444444";

#[test]
fn foreign_lock_and_busy_is_held_own_tree_and_idle_are_not() {
    let lsof = ["p100", "f212", &format!("n/x/presence/{A}.lock"), "n/x/presence", "p100", &format!("n/x/presence/{B}.lock"), "p501", &format!("n/x/presence/{C}.lock"), "p100", &format!("n/x/presence/{D}.lock")].join("\n");
    let ps = " 100 1\n 500 1\n 501 500\n".to_string();
    let sums = [format!("{A}|CASCADE_RUN_STATUS_RUNNING|1|2026-11-23 07:57:29.1+00:00"), format!("{B}|CASCADE_RUN_STATUS_IDLE|1|2026-11-23 07:57:44.5+00:00"),
        format!("{C}|CASCADE_RUN_STATUS_RUNNING|1|2026-11-23 07:00:00+00:00"), format!("{D}|CASCADE_RUN_STATUS_IDLE|0|2026-11-23 05:35:14.115698+00:00")].join("\n");
    let calls = Arc::new(Mutex::new(Vec::<(String, String)>::new()));
    let c2 = calls.clone();
    let run: RunFn = Arc::new(move |cmd: &str, args: &[String], _: &[i32], _| {
        c2.lock().unwrap().push((cmd.into(), args[0].clone()));
        match cmd { "lsof" => Ok(lsof.clone()), "ps" => Ok(ps.clone()), _ if args[0] == "-readonly" => Err("unable to open database file (14)".into()), _ => Ok(sums.clone()) }
    });
    let dir = std::env::temp_dir().join(format!("agr-agy-t-{}", crate::crypto::random_hex(4)));
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join("conversation_summaries.db"), "x").unwrap();
    let mut l = AgyLocks::new(Arc::new(|| vec![500]));
    l.data_dir = dir.to_string_lossy().into_owned();
    l.run = run;
    l.platform = Platform::Posix;
    let r = l.check().unwrap();
    let mut held: Vec<String> = r.get("held").items().iter().map(|h| h.get("sessionId").to_js_string()).collect();
    held.sort();
    assert_eq!(held, vec![A, B], "running, and idle-but-not-fully-idle; C is our own acp child; D idle");
    assert_eq!(r.get("held").idx(0).get("entrypoint").str_or_empty(), "antigravity");
    assert_eq!(r.get("touched").get(D).as_f64(), Some(1_795_412_114_115.0));
    assert_eq!(r.get("touched").get(A).as_f64(), Some(parse_time("2026-11-23T07:57:29.100Z").unwrap() as f64));
    assert!(r.get("ownWrites").truthy());
    assert!(calls.lock().unwrap().iter().any(|(c, a)| c == "sqlite3" && a == "-separator"), "fell back to a read-write copy");
    assert!(parse_presence_lsof("p1\nn/p/not-a-lock.txt").is_empty());
    assert!(parse_summaries("garbage").is_empty());
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn win32_skips_powershell_when_idle_and_parses_restart_manager() {
    let idle = Arc::new(Mutex::new(true));
    let calls = Arc::new(Mutex::new(Vec::<(String, Vec<String>)>::new()));
    let c2 = calls.clone();
    let run: RunFn = Arc::new(move |cmd: &str, args: &[String], _: &[i32], _| {
        c2.lock().unwrap().push((cmd.into(), args.to_vec()));
        Ok(["P 43820 46240", "P 46240 1", "P 500 1", "P 501 500", &format!("L {A} 43820"), &format!("L {B} 501")].join("\r\n"))
    });
    let i2 = idle.clone();
    let read_db: ReadDbFn = Arc::new(move |_: &str| {
        let idle = *i2.lock().unwrap();
        let status = if idle { "CASCADE_RUN_STATUS_IDLE" } else { "CASCADE_RUN_STATUS_RUNNING" };
        Ok([(A, 1000), (B, 2000)].into_iter().map(|(id, t)| (id.to_string(), Row { status: status.into(), busy: !idle, modified_at: t })).collect())
    });
    let mut l = AgyLocks::new(Arc::new(|| vec![500]));
    l.data_dir = "C:\\Users\\me\\.gemini\\antigravity".into();
    l.platform = Platform::Win32;
    l.exists = Arc::new(|p: &str| p.ends_with(&format!("{A}.lock")) || p.ends_with(&format!("{B}.lock")));
    l.read_db = Some(read_db);
    l.run = run;
    l.powershell = Some("powershell.exe".into());
    let r_idle = l.check().unwrap();
    assert!(r_idle.get("held").items().is_empty());
    assert_eq!(calls.lock().unwrap().len(), 0, "no PowerShell process spawned while idle");
    *idle.lock().unwrap() = false;
    let r_busy = l.check().unwrap();
    let calls = calls.lock().unwrap();
    assert_eq!(calls.len(), 1);
    assert_eq!(calls[0].0, "powershell.exe");
    assert_eq!(calls[0].1[3], "-EncodedCommand");
    let bytes = crate::crypto::base64_decode(&calls[0].1[4]);
    let script = String::from_utf16(&bytes.chunks(2).map(|c| u16::from_le_bytes([c[0], c[1]])).collect::<Vec<_>>()).unwrap();
    assert!(script.contains("rstrtmgr.dll"));
    assert!(script.contains(&format!("C:\\Users\\me\\.gemini\\antigravity\\presence\\{A}.lock")));
    assert!(script.starts_with("\n$ErrorActionPreference"));
    assert_eq!(r_busy.get("held").to_js_string(), crate::json::parse(&format!(r#"[{{"sessionId":"{A}","pid":43820,"entrypoint":"antigravity","status":"CASCADE_RUN_STATUS_RUNNING","basis":"busy"}}]"#)).unwrap().to_js_string());
    let (locks, parent) = parse_win_locks(&format!("P 10 1\nL {A} 10,20\n"));
    assert_eq!(parent.get(&10), Some(&1));
    assert_eq!(locks[A], vec![10, 20]);
}

#[test]
fn time_parse_matches_date_parse() {
    assert_eq!(parse_time("1970-01-01T00:00:00Z"), Some(0));
    assert_eq!(parse_time("2026-11-23 05:35:14.115698+00:00"), Some(1_795_412_114_115));
    assert_eq!(parse_time("2026-11-23T13:35:14.1+08:00"), Some(1_795_412_114_100));
    assert_eq!(parse_time("2024-02-29T00:00:00-01:30"), Some(1_709_170_200_000));
    assert_eq!(parse_time("nope"), None);
}

#[test]
fn btw_fork_cleanup_finds_the_data_dir_and_removes_only_that_conversation() {
    let a = |v: &[&str]| v.iter().map(|s| s.to_string()).collect::<Vec<_>>();
    let posix = Platform::Posix;
    assert_eq!(resolve_agy_data_dir(&a(&["acp"]), "/home/u", None, posix), "/home/u/.gemini/antigravity-cli");
    assert_eq!(resolve_agy_data_dir(&a(&["acp", "--app-data-dir", "antigravity"]), "/home/u", None, posix), "/home/u/.gemini/antigravity");
    assert_eq!(resolve_agy_data_dir(&a(&["acp", "--gemini-dir=.g", "--app_data_dir=custom"]), "/home/u", None, posix), "/home/u/.g/custom");
    assert_eq!(resolve_agy_data_dir(&a(&["acp", "--app-data-dir", "/abs/app"]), "/home/u", None, posix), "/abs/app");
    assert_eq!(resolve_agy_data_dir(&a(&["acp"]), "/home/u", Some("/explicit/dir"), posix), "/explicit/dir");
    assert_eq!(resolve_agy_data_dir(&a(&["acp"]), "C:\\Users\\me", None, Platform::Win32), "C:\\Users\\me\\.gemini\\antigravity-cli");

    let p = Platform::current();
    let dir = std::env::temp_dir().join(format!("agr-agy-clean-{}", crate::crypto::random_hex(6))).to_string_lossy().into_owned();
    let (keep, drop) = ("11111111-1111-1111-1111-111111111111", "22222222-2222-2222-2222-222222222222");
    let f = |parts: &[&str]| { let mut v = vec![dir.as_str()]; v.extend(parts); platform::join(p, &v) };
    for sub in ["conversations", "presence"] { std::fs::create_dir_all(f(&[sub])).unwrap(); }
    for id in [keep, drop] {
        std::fs::write(f(&["conversations", &format!("{id}.db")]), "db").unwrap();
        std::fs::write(f(&["conversations", &format!("{id}.db-wal")]), "wal").unwrap();
        std::fs::write(f(&["presence", &format!("{id}.lock")]), "lock").unwrap();
        std::fs::create_dir_all(f(&["brain", id])).unwrap();
        std::fs::write(f(&["brain", id, "note.md"]), "hi").unwrap();
    }
    std::fs::write(f(&["conversation_summaries.db"]), "").unwrap();
    let calls = Arc::new(Mutex::new(Vec::<String>::new()));
    let c2 = calls.clone();
    let run: RunFn = Arc::new(move |cmd: &str, args: &[String], _: &[i32], _| { c2.lock().unwrap().push(format!("{} {}", cmd, args[1])); Ok(String::new()) });
    // the row: Node's SQLite when it works, else the sqlite3 command
    let forgot = Arc::new(Mutex::new(Vec::<String>::new()));
    let f2 = forgot.clone();
    let forget: ForgetRowFn = Arc::new(move |_: &str, id: &str| { f2.lock().unwrap().push(id.into()); Ok(()) });
    delete_agy_conversation(&dir, drop, p, Some(&forget), &run);
    assert_eq!(*forgot.lock().unwrap(), [drop]);
    assert!(calls.lock().unwrap().is_empty());
    for gone in [f(&["conversations", &format!("{drop}.db")]), f(&["conversations", &format!("{drop}.db-wal")]), f(&["presence", &format!("{drop}.lock")]), f(&["brain", drop])] {
        assert!(!std::path::Path::new(&gone).exists(), "{gone}");
    }
    assert!(std::path::Path::new(&f(&["conversations", &format!("{keep}.db")])).exists());
    assert!(std::path::Path::new(&f(&["brain", keep, "note.md"])).exists());
    let broken: ForgetRowFn = Arc::new(|_: &str, _: &str| Err("no node:sqlite".into()));
    delete_agy_conversation(&dir, keep, p, Some(&broken), &run);
    assert_eq!(*calls.lock().unwrap(), [format!("sqlite3 PRAGMA busy_timeout=3000; DELETE FROM conversation_summaries WHERE conversation_id = '{keep}';")]);
    // an id that could reach outside the data dir is left alone
    std::fs::create_dir_all(f(&["brain", "x"])).unwrap();
    delete_agy_conversation(&dir, "../brain/x", p, None, &run);
    delete_agy_conversation(&dir, "-x", p, None, &run);
    assert!(std::path::Path::new(&f(&["brain", "x"])).exists());
    assert_eq!(calls.lock().unwrap().len(), 1);
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn subagent_status_reads_filtered_rows_and_rejects_unsafe_ids() {
    assert!(is_safe_conversation_id(A));
    assert!(!is_safe_conversation_id(""));
    assert!(!is_safe_conversation_id("-bad"));
    assert!(!is_safe_conversation_id("a'; drop table x;--"));
    assert!(!is_safe_conversation_id("../etc/passwd"));
    let sql = summaries_sql_for_ids(&[A.into(), "bad'id".into(), B.into(), A.into()]).unwrap();
    assert_eq!(sql, format!("{SQL} where conversation_id in ('{A}','{B}')"));
    assert!(summaries_sql_for_ids(&["bad'id".into()]).is_none());

    let dir = std::env::temp_dir().join(format!("agr-agy-sub-{}", crate::crypto::random_hex(6)));
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join("conversation_summaries.db"), "x").unwrap();
    let seen_sql = Arc::new(Mutex::new(Vec::<String>::new()));
    let s2 = seen_sql.clone();
    let run: RunFn = Arc::new(move |cmd: &str, args: &[String], _: &[i32], _| {
        assert_eq!(cmd, "sqlite3");
        s2.lock().unwrap().push(args.last().cloned().unwrap_or_default());
        if args.first().map(String::as_str) == Some("-readonly") {
            return Err("unable to open database file (14)".into());
        }
        Ok([
            format!("{A}|CASCADE_RUN_STATUS_RUNNING|1|2026-12-14 08:24:17+00:00"),
            format!("{B}|CASCADE_RUN_STATUS_IDLE|0|2026-12-14 08:26:08+00:00"),
            format!("{C}||0|2026-12-14 08:26:08+00:00"),
        ].join("\n"))
    });
    let check = subagent_status_fn(dir.to_string_lossy().into_owned(), Platform::Posix, None, run);
    // empty input: no sqlite3 invocation
    assert!(check(&[]).unwrap().is_empty());
    assert!(seen_sql.lock().unwrap().is_empty());
    let map = check(&[A.into(), B.into(), C.into(), D.into()]).unwrap();
    assert_eq!(map.get(A), Some(&true));
    assert_eq!(map.get(B), Some(&false));
    assert!(!map.contains_key(C), "empty status row is treated as unknown");
    assert!(!map.contains_key(D), "missing row is treated as unknown");
    assert!(seen_sql.lock().unwrap().iter().all(|q| q.contains("where conversation_id in")));
    let _ = std::fs::remove_dir_all(&dir);
}
