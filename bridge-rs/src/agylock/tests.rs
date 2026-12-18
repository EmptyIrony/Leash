use super::*;
use std::sync::Mutex;

/// A conversation_summaries.db as the desktop app keeps it (WAL), with these rows.
fn summaries_db(dir: &std::path::Path, rows: &[(&str, &str, i64, Option<&str>)]) -> String {
    std::fs::create_dir_all(dir).unwrap();
    let db = dir.join("conversation_summaries.db").to_string_lossy().into_owned();
    let c = rusqlite::Connection::open(&db).unwrap();
    c.query_row("pragma journal_mode=wal", [], |_| Ok(())).unwrap();
    c.execute_batch("create table conversation_summaries (conversation_id text, status text, not_fully_idle integer, last_modified_time text)").unwrap();
    for (id, status, nfi, t) in rows { c.execute("insert into conversation_summaries values (?1, ?2, ?3, ?4)", rusqlite::params![id, status, nfi, t]).unwrap(); }
    db
}

const A: &str = "aaaaaaaa-1111-2222-3333-444444444444";
const B: &str = "bbbbbbbb-1111-2222-3333-444444444444";
const C: &str = "cccccccc-1111-2222-3333-444444444444";
const D: &str = "dddddddd-1111-2222-3333-444444444444";

#[test]
fn foreign_lock_and_busy_is_held_own_tree_and_idle_are_not() {
    let lsof = ["p100", "f212", &format!("n/x/presence/{A}.lock"), "n/x/presence", "p100", &format!("n/x/presence/{B}.lock"), "p501", &format!("n/x/presence/{C}.lock"), "p100", &format!("n/x/presence/{D}.lock")].join("\n");
    let ps = " 100 1\n 500 1\n 501 500\n".to_string();
    let calls = Arc::new(Mutex::new(Vec::<(String, String)>::new()));
    let c2 = calls.clone();
    let run: RunFn = Arc::new(move |cmd: &str, args: &[String], _: &[i32], _| {
        c2.lock().unwrap().push((cmd.into(), args[0].clone()));
        match cmd { "lsof" => Ok(lsof.clone()), "ps" => Ok(ps.clone()), _ => Err(format!("unexpected {}", cmd)) }
    });
    let dir = std::env::temp_dir().join(format!("agr-agy-t-{}", crate::crypto::random_hex(4)));
    summaries_db(&dir, &[(A, "CASCADE_RUN_STATUS_RUNNING", 1, Some("2026-11-23 07:57:29.1+00:00")), (B, "CASCADE_RUN_STATUS_IDLE", 1, Some("2026-11-23 07:57:44.5+00:00")),
        (C, "CASCADE_RUN_STATUS_RUNNING", 1, Some("2026-11-23 07:00:00+00:00")), (D, "CASCADE_RUN_STATUS_IDLE", 0, Some("2026-11-23 05:35:14.115698+00:00"))]);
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
    assert!(calls.lock().unwrap().iter().all(|(c, _)| c == "lsof" || c == "ps"), "the database is read in process, no sqlite3");
    assert!(parse_presence_lsof("p1\nn/p/not-a-lock.txt").is_empty());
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
fn btw_fork_cleanup_uses_official_agy_conversations_clean_cli() {
    let a = |v: &[&str]| v.iter().map(|s| s.to_string()).collect::<Vec<_>>();
    let posix = Platform::Posix;
    assert_eq!(resolve_agy_data_dir(&a(&["acp"]), "/home/u", None, posix), "/home/u/.gemini/antigravity-cli");
    assert_eq!(resolve_agy_data_dir(&a(&["acp", "--app-data-dir", "antigravity"]), "/home/u", None, posix), "/home/u/.gemini/antigravity");
    assert_eq!(resolve_agy_data_dir(&a(&["acp", "--gemini-dir=.g", "--app_data_dir=custom"]), "/home/u", None, posix), "/home/u/.g/custom");
    assert_eq!(resolve_agy_data_dir(&a(&["acp", "--app-data-dir", "/abs/app"]), "/home/u", None, posix), "/abs/app");
    assert_eq!(resolve_agy_data_dir(&a(&["acp"]), "/home/u", Some("/explicit/dir"), posix), "/explicit/dir");
    assert_eq!(resolve_agy_data_dir(&a(&["acp"]), "C:\\Users\\me", None, Platform::Win32), "C:\\Users\\me\\.gemini\\antigravity-cli");

    assert!(uses_default_agy_data_dir(&a(&["acp"]), "/home/u", None, posix));
    assert!(uses_default_agy_data_dir(&a(&["acp", "--app-data-dir", "antigravity-cli"]), "/home/u", None, posix));
    assert!(!uses_default_agy_data_dir(&a(&["acp", "--app-data-dir", "antigravity"]), "/home/u", None, posix));
    assert!(!uses_default_agy_data_dir(&a(&["acp"]), "/home/u", Some("/explicit/dir"), posix));
    assert!(uses_default_agy_data_dir(&a(&["acp"]), "C:\\Users\\me", None, Platform::Win32));

    let calls = Arc::new(Mutex::new(Vec::<(String, Vec<String>)>::new()));
    let c2 = calls.clone();
    let run: RunFn = Arc::new(move |cmd: &str, args: &[String], _: &[i32], _| {
        c2.lock().unwrap().push((cmd.into(), args.to_vec()));
        Ok(String::new())
    });
    let drop_id = "22222222-2222-2222-2222-222222222222";
    clean_agy_conversation("/usr/local/bin/agy", drop_id, &run).unwrap();
    assert_eq!(*calls.lock().unwrap(), [("/usr/local/bin/agy".into(), a(&["conversations", "clean", "--yes", drop_id]))]);

    // unsafe ids or empty command are rejected without spawning anything
    assert!(clean_agy_conversation("/usr/local/bin/agy", "../brain/x", &run).is_err());
    assert!(clean_agy_conversation("/usr/local/bin/agy", "-x", &run).is_err());
    assert!(clean_agy_conversation("", drop_id, &run).is_err());
    assert_eq!(calls.lock().unwrap().len(), 1);
}

fn proto_varint(mut v: u64, out: &mut Vec<u8>) {
    loop {
        let mut b = (v & 0x7f) as u8;
        v >>= 7;
        if v != 0 { b |= 0x80; }
        out.push(b);
        if v == 0 { break; }
    }
}

fn proto_len_field(fn_num: u32, data: &[u8], out: &mut Vec<u8>) {
    proto_varint(((fn_num as u64) << 3) | 2, out);
    proto_varint(data.len() as u64, out);
    out.extend_from_slice(data);
}

fn make_raw_summary(type_name: &str, role: &str, created_secs: u64, created_nanos: u64) -> Vec<u8> {
    let mut ts = Vec::new();
    proto_varint((1 << 3) | 0, &mut ts);
    proto_varint(created_secs, &mut ts);
    proto_varint((2 << 3) | 0, &mut ts);
    proto_varint(created_nanos, &mut ts);

    let mut spec = Vec::new();
    if !type_name.is_empty() { proto_len_field(1, type_name.as_bytes(), &mut spec); }
    if !role.is_empty() { proto_len_field(2, role.as_bytes(), &mut spec); }

    let mut meta = Vec::new();
    proto_len_field(2, &ts, &mut meta);
    proto_len_field(8, &spec, &mut meta);

    let mut root = Vec::new();
    proto_len_field(7, &ts, &mut root);
    proto_len_field(17, &meta, &mut root);
    root
}

#[test]
fn subagent_status_reads_the_summaries_and_rejects_unsafe_ids() {
    assert!(is_safe_conversation_id(A));
    assert!(!is_safe_conversation_id(""));
    assert!(!is_safe_conversation_id("-bad"));
    assert!(!is_safe_conversation_id("a'; drop table x;--"));
    assert!(!is_safe_conversation_id("../etc/passwd"));

    // Legacy 4-column schema fallback (child_ids lookup still works)
    let dir = std::env::temp_dir().join(format!("agr-agy-sub-{}", crate::crypto::random_hex(6)));
    let db = summaries_db(&dir, &[(A, "CASCADE_RUN_STATUS_RUNNING", 1, Some("2026-12-14 08:24:17+00:00")), (B, "CASCADE_RUN_STATUS_IDLE", 0, None), (C, "", 0, Some("2026-12-14 08:26:08+00:00"))]);
    let rows = read_summaries(&db).unwrap();
    assert_eq!(rows[B], Row { status: "CASCADE_RUN_STATUS_IDLE".into(), busy: false, modified_at: 0 });
    assert!(read_summaries(&format!("{}/missing.db", dir.to_string_lossy())).is_err());
    let reads = Arc::new(Mutex::new(0));
    let r2 = reads.clone();
    let check = subagent_status_fn(dir.to_string_lossy().into_owned(), Platform::Posix, Arc::new(move |db: &str, q| { *r2.lock().unwrap() += 1; read_subagents(db, q) }));
    // empty input: the database is not read
    assert!(check(&SubagentQuery::default()).unwrap().is_empty());
    assert_eq!(*reads.lock().unwrap(), 0);
    let list = check(&SubagentQuery { child_ids: vec![A.into(), B.into(), C.into(), D.into()], parent_ids: vec![] }).unwrap();
    let map: HashMap<String, bool> = list.into_iter().map(|s| (s.conversation_id, s.busy)).collect();
    assert_eq!(map.get(A), Some(&true));
    assert_eq!(map.get(B), Some(&false));
    assert!(!map.contains_key(C), "empty status row is treated as unknown");
    assert!(!map.contains_key(D), "missing row is treated as unknown");
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn subagent_status_discovers_children_by_parent_and_decodes_raw_summary() {
    let dir = std::env::temp_dir().join(format!("agr-agy-sub-full-{}", crate::crypto::random_hex(6)));
    std::fs::create_dir_all(&dir).unwrap();
    let db = dir.join("conversation_summaries.db").to_string_lossy().into_owned();
    let c = rusqlite::Connection::open(&db).unwrap();
    c.query_row("pragma journal_mode=wal", [], |_| Ok(())).unwrap();
    c.execute_batch(
        "create table conversation_summaries (\
            conversation_id text primary key, parent_conversation_id text not null default '', \
            agent_name text not null default '', status text not null default '', \
            not_fully_idle numeric not null default 0, killed numeric not null default 0, \
            last_modified_time datetime not null, raw_summary blob)"
    ).unwrap();
    let parent = "44c1c803-69a5-41dc-bb8b-ef2cd3640898";
    let blob_a = make_raw_summary("self", "ParallelRace Splitter", 1_797_581_361, 160_268_000);
    let blob_b = make_raw_summary("research", "音频质检总监", 1_797_581_400, 500_000_000);
    c.execute(
        "insert into conversation_summaries values (?1,?2,?3,?4,?5,?6,?7,?8)",
        rusqlite::params![A, parent, "self", "CASCADE_RUN_STATUS_IDLE", 0, 0, "2026-12-18 08:10:53+00:00", blob_a],
    ).unwrap();
    c.execute(
        "insert into conversation_summaries values (?1,?2,?3,?4,?5,?6,?7,?8)",
        rusqlite::params![B, parent, "research", "CASCADE_RUN_STATUS_IDLE", 0, 1, "2026-12-18 08:11:00+00:00", blob_b],
    ).unwrap();
    c.execute(
        "insert into conversation_summaries values (?1,?2,?3,?4,?5,?6,?7,?8)",
        rusqlite::params![C, "other-parent", "self", "CASCADE_RUN_STATUS_RUNNING", 1, 0, "2026-12-18 08:11:05+00:00", Vec::<u8>::new()],
    ).unwrap();

    let rows = read_subagents(&db, &SubagentQuery { child_ids: vec![], parent_ids: vec![parent.into()] }).unwrap();
    assert_eq!(rows.len(), 2);
    let by_id: HashMap<String, SubagentStatus> = rows.into_iter().map(|r| (r.conversation_id.clone(), r)).collect();
    assert_eq!(by_id[A].role.as_deref(), Some("ParallelRace Splitter"));
    assert_eq!(by_id[A].type_name.as_deref(), Some("self"));
    assert_eq!(by_id[A].created_at_ms, 1_797_581_361_160);
    assert!(!by_id[A].busy);
    assert!(!by_id[A].killed);
    assert_eq!(by_id[B].role.as_deref(), Some("音频质检总监"));
    assert_eq!(by_id[B].type_name.as_deref(), Some("research"));
    assert_eq!(by_id[B].created_at_ms, 1_797_581_400_500);
    assert!(!by_id[B].busy);
    assert!(by_id[B].killed);
    assert!(!by_id.contains_key(C));

    // Malformed / truncated protobuf blobs degrade gracefully without panicking
    assert_eq!(parse_subagent_raw_summary(&[0xff, 0xff, 0x0a, 0x7f]), (None, None, 0));
    let _ = std::fs::remove_dir_all(&dir);
}
