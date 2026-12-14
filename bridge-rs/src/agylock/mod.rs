//! "Busy on the desktop" lock for Antigravity (runs on the same computer as the desktop app). Two read-only signals,
//! shared across macOS, Linux and Windows:
//!  * <dataDir>/presence/<conversationId>.lock is held open by the desktop language_server for every conversation it
//!    has loaded (released only when the app quits; the files themselves stay).
//!  * conversation_summaries.db: status CASCADE_RUN_STATUS_RUNNING while generating, and not_fully_idle = 1 for the
//!    whole turn (incl. waiting on a terminal command) until it is really done.
//! A conversation counts as held when a process other than our own agy acp holds its presence lock AND it is busy.

use crate::acp::{RpcError, RpcResult};
use crate::hub::LocksFn;
use crate::json::Value;
use crate::platform::{self, Platform};
use crate::rt;
use std::collections::{HashMap, HashSet};
use std::sync::Arc;

#[cfg(test)]
mod tests;

const IDLE: &str = "CASCADE_RUN_STATUS_IDLE";
pub const SQL: &str = "select conversation_id, status, not_fully_idle, last_modified_time from conversation_summaries";
const PROBE: &str = include_str!("probe.ps1");

#[derive(Clone, Debug, PartialEq)]
pub struct Row { pub status: String, pub busy: bool, pub modified_at: u64 }

/// Runs a command: stdout, or why it failed. ok_codes: exit codes that are not failures (lsof exits 1 on no match).
pub type RunFn = Arc<dyn Fn(&str, &[String], &[i32], u64) -> Result<String, String> + Send + Sync>;
pub type ReadDbFn = Arc<dyn Fn(&str) -> Result<HashMap<String, Row>, String> + Send + Sync>;

pub fn run_cmd() -> RunFn {
    Arc::new(|cmd: &str, args: &[String], ok: &[i32], timeout_ms: u64| {
        let mut c = std::process::Command::new(cmd);
        #[cfg(windows)]
        { use std::os::windows::process::CommandExt; c.creation_flags(0x0800_0000); }
        c.args(args).stdin(std::process::Stdio::null()).stdout(std::process::Stdio::piped()).stderr(std::process::Stdio::piped());
        let child = c.spawn().map_err(|e| format!("{} failed: {}", cmd, crate::acp::io_code(&e)))?;
        let pid = child.id();
        let timer = rt::set_timeout(timeout_ms, move || platform::kill_pid_tree(pid, false));
        let out = child.wait_with_output();
        rt::clear_timer(timer);
        let out = out.map_err(|e| format!("{} failed: {}", cmd, e))?;
        let code = out.status.code().unwrap_or(-1);
        if !out.status.success() && !ok.contains(&code) {
            let err = String::from_utf8_lossy(&out.stderr).trim().to_string();
            let tail: String = err.chars().rev().take(200).collect::<Vec<_>>().into_iter().rev().collect();
            return Err(format!("{} failed: {}", cmd, if tail.is_empty() { format!("exit code {}", code) } else { tail }));
        }
        Ok(String::from_utf8_lossy(&out.stdout).into_owned())
    })
}

/// `Date.parse` for the database's "2026-11-23 07:57:29.1+00:00" (the fraction past milliseconds is dropped).
pub fn parse_time(s: &str) -> Option<u64> {
    let s = s.trim().replacen(' ', "T", 1);
    let (date, time) = s.split_once('T')?;
    let d: Vec<i64> = date.split('-').map(|x| x.parse().ok()).collect::<Option<_>>()?;
    if d.len() != 3 { return None; }
    let (clock, offset) = match time.find(['Z', '+', '-']) { Some(i) => (&time[..i], &time[i..]), None => (time, "") };
    let mut parts = clock.split(':');
    let (h, mi): (i64, i64) = (parts.next()?.parse().ok()?, parts.next()?.parse().ok()?);
    let (sec, frac) = parts.next().map(|x| x.split_once('.').unwrap_or((x, ""))).unwrap_or(("0", ""));
    let ms: i64 = format!("{:0<3}", &frac[..frac.len().min(3)]).parse().ok()?;
    let off_min: i64 = match offset {
        "" | "Z" => 0,
        o => { let sign = if o.starts_with('-') { -1 } else { 1 }; let (oh, om) = o[1..].split_once(':').unwrap_or((&o[1..], "0")); sign * (oh.parse::<i64>().ok()? * 60 + om.parse::<i64>().ok()?) }
    };
    let days = days_from_civil(d[0], d[1], d[2]);
    let t = ((days * 24 + h) * 60 + mi - off_min) * 60_000 + sec.parse::<i64>().ok()? * 1000 + ms;
    u64::try_from(t).ok()
}

/// Days since 1970-01-01 (Howard Hinnant's algorithm).
fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + d - 1;
    era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468
}

pub fn row(id: &str, status: &str, nfi: &str, modified: &str) -> Option<(String, Row)> {
    if id.is_empty() || status.is_empty() { return None; }
    let busy = status != IDLE || nfi.trim().parse::<f64>().ok() == Some(1.0);
    Some((id.to_string(), Row { status: status.into(), busy, modified_at: parse_time(modified).unwrap_or(0) }))
}

/// lsof -F pn output -> conversationId -> pids
pub fn parse_presence_lsof(out: &str) -> HashMap<String, Vec<u32>> {
    let mut held: HashMap<String, Vec<u32>> = HashMap::new();
    let mut pid = 0u32;
    for line in out.split('\n') {
        if let Some(p) = line.strip_prefix('p') { pid = p.parse().unwrap_or(0); }
        else if let Some(n) = line.strip_prefix('n').filter(|_| pid > 0) {
            let Some(name) = n.rsplit('/').next().and_then(|f| f.strip_suffix(".lock")) else { continue };
            let ok = name.len() == 36 && name.chars().enumerate().all(|(i, c)| if i == 8 { c == '-' } else if i < 8 { c.is_ascii_hexdigit() } else { c.is_ascii_hexdigit() || c == '-' });
            if !ok { continue; }
            let set = held.entry(name.to_string()).or_default();
            if !set.contains(&pid) { set.push(pid); }
        }
    }
    held
}

/// sqlite3 "id|status|nfi|time" rows
pub fn parse_summaries(out: &str) -> HashMap<String, Row> {
    out.split('\n').filter_map(|l| { let f: Vec<&str> = l.split('|').collect(); row(f[0], f.get(1).copied().unwrap_or(""), f.get(2).copied().unwrap_or(""), f.get(3).copied().unwrap_or("")) }).collect()
}

/// pid -> ppid for the whole machine (to skip our own agy acp and anything it spawned).
pub fn parse_ps(out: &str) -> HashMap<u32, u32> {
    out.split('\n').filter_map(|l| { let mut w = l.split_whitespace(); let p: u32 = w.next()?.parse().ok()?; Some((p, w.next().and_then(|x| x.parse().ok()).unwrap_or(0))) }).filter(|(p, _)| *p > 0).collect()
}

/// PowerShell Restart Manager + Win32_Process output ("P pid ppid" / "L cid pid1,pid2") -> (locks, parent).
pub fn parse_win_locks(out: &str) -> (HashMap<String, Vec<u32>>, HashMap<u32, u32>) {
    let (mut locks, mut parent) = (HashMap::new(), HashMap::new());
    for line in out.lines().map(str::trim) {
        let w: Vec<&str> = line.split_whitespace().collect();
        match w.first() {
            Some(&"P") => { if let Some(p) = w.get(1).and_then(|x| x.parse::<u32>().ok()).filter(|p| *p > 0) { parent.insert(p, w.get(2).and_then(|x| x.parse().ok()).unwrap_or(0)); } }
            Some(&"L") if w.len() >= 3 => {
                let pids: Vec<u32> = w[2].split(',').filter_map(|x| x.parse().ok()).filter(|p| *p > 0).collect();
                if !pids.is_empty() { locks.insert(w[1].to_string(), pids); }
            }
            _ => {}
        }
    }
    (locks, parent)
}

fn descends_from(pid: u32, roots: &HashSet<u32>, parent: &HashMap<u32, u32>) -> bool {
    let mut p = pid;
    for _ in 0..64 { if p == 0 { return false; } if roots.contains(&p) { return true; } p = parent.get(&p).copied().unwrap_or(0); }
    false
}

/// The database through the sqlite3 command; a read-only open fails once the app has checkpointed and dropped -wal/-shm,
/// so then a copy is read (opened read-write so SQLite can rebuild its WAL index; the original is untouched).
pub fn read_summaries_sql_cli(run: RunFn, db: &str, sql: &str) -> Result<HashMap<String, Row>, String> {
    let a = |extra: &[&str], file: &str| -> Vec<String> { extra.iter().map(|s| s.to_string()).chain(["-separator".into(), "|".into(), file.into(), sql.into()]).collect() };
    if let Ok(out) = run("sqlite3", &a(&["-readonly"], db), &[], 8000) { return Ok(parse_summaries(&out)); }
    let tmp = std::env::temp_dir().join(format!("agr-agy-{}", crate::crypto::random_hex(6)));
    std::fs::create_dir_all(&tmp).map_err(|e| e.to_string())?;
    let copy = tmp.join("s.db").to_string_lossy().into_owned();
    let r = std::fs::copy(db, &copy).map_err(|e| e.to_string()).and_then(|_| {
        for ext in ["-wal", "-shm"] { let _ = std::fs::copy(format!("{}{}", db, ext), format!("{}{}", copy, ext)); }
        run("sqlite3", &a(&[], &copy), &[], 8000).map(|o| parse_summaries(&o))
    });
    let _ = std::fs::remove_dir_all(&tmp);
    r
}

pub fn read_summaries_cli(run: RunFn) -> ReadDbFn {
    Arc::new(move |db: &str| read_summaries_sql_cli(run.clone(), db, SQL))
}

pub fn is_safe_conversation_id(id: &str) -> bool {
    !id.is_empty() && id.len() <= 128 && id.chars().next().is_some_and(|c| c.is_ascii_alphanumeric())
        && id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
}

pub fn summaries_sql_for_ids(ids: &[String]) -> Option<String> {
    let mut seen: HashSet<&str> = HashSet::new();
    let quoted: Vec<String> = ids.iter().filter(|id| is_safe_conversation_id(id) && seen.insert(id.as_str())).map(|id| format!("'{}'", id)).collect();
    if quoted.is_empty() { None } else { Some(format!("{} where conversation_id in ({})", SQL, quoted.join(","))) }
}

/// Live busy state of Antigravity subagent conversations from `conversation_summaries.db`.
pub fn subagent_status_fn(data_dir: String, p: Platform, read_db: Option<ReadDbFn>, run: RunFn) -> crate::hub::SubagentStatusFn {
    Arc::new(move |ids: &[String]| {
        if ids.is_empty() { return Ok(HashMap::new()); }
        let db = platform::join(p, &[&data_dir, "conversation_summaries.db"]);
        if !std::path::Path::new(&db).exists() { return Ok(HashMap::new()); }
        let rows = match &read_db {
            Some(read) => read(&db)?,
            None => match summaries_sql_for_ids(ids) {
                Some(sql) => read_summaries_sql_cli(run.clone(), &db, &sql)?,
                None => return Ok(HashMap::new()),
            },
        };
        let mut out = HashMap::new();
        for id in ids {
            if let Some(r) = rows.get(id) { out.insert(id.clone(), r.busy); }
        }
        Ok(out)
    })
}

fn ps_quote(s: &str) -> String { format!("'{}'", s.replace('\'', "''")) }

/// The PowerShell -EncodedCommand argument: the script as UTF-16LE, base64.
pub fn encode_ps(script: &str) -> String { crate::crypto::base64(&script.encode_utf16().flat_map(|u| u.to_le_bytes()).collect::<Vec<u8>>()) }

pub struct AgyLocks {
    pub data_dir: String,
    pub own_pids: Arc<dyn Fn() -> Vec<u32> + Send + Sync>,
    pub run: RunFn,
    pub platform: Platform,
    pub exists: Arc<dyn Fn(&str) -> bool + Send + Sync>,
    pub read_db: Option<ReadDbFn>,
    pub powershell: Option<String>,
}

impl AgyLocks {
    pub fn new(own_pids: Arc<dyn Fn() -> Vec<u32> + Send + Sync>) -> Self {
        let p = Platform::current();
        AgyLocks { data_dir: platform::join(p, &[&platform::home_dir(), ".gemini", "antigravity"]), own_pids, run: run_cmd(), platform: p,
            exists: Arc::new(|f: &str| std::path::Path::new(f).exists()), read_db: None, powershell: None }
    }

    /// {now, held, touched, ownWrites}. touched includes our own agy acp's writes (shared DB), hence ownWrites: the hub
    /// moves its baseline after own turns.
    pub fn check(&self) -> Result<Value, String> {
        let now = rt::now_ms();
        let p = self.platform;
        let db = platform::join(p, &[&self.data_dir, "conversation_summaries.db"]);
        let presence = platform::join(p, &[&self.data_dir, "presence"]);
        let read = self.read_db.clone().unwrap_or_else(|| read_summaries_cli(self.run.clone()));
        let touched = |rows: &HashMap<String, Row>| { let mut t = Value::object(); for (id, r) in rows { if r.modified_at > 0 { t.set(id.as_str(), r.modified_at); } } t };
        let (locks, parent, rows);
        if p.is_win() {
            rows = read(&db)?;
            let targets: Vec<(String, String)> = rows.iter().filter(|(_, r)| r.busy)
                .map(|(id, _)| (id.clone(), platform::join(p, &[&presence, &format!("{}.lock", id)]))).filter(|(_, f)| (self.exists)(f)).collect();
            if targets.is_empty() { return Ok(obj! { "now" => now, "held" => arr![], "touched" => touched(&rows), "ownWrites" => true }); }
            let entries = targets.iter().map(|(id, f)| format!("@({}, {})", ps_quote(id), ps_quote(f))).collect::<Vec<_>>().join(", ");
            let ps = self.powershell.clone().or_else(|| platform::find_command("pwsh")).or_else(|| platform::find_command("powershell")).unwrap_or_else(|| "powershell.exe".into());
            let args: Vec<String> = ["-NoLogo", "-NoProfile", "-NonInteractive", "-EncodedCommand"].iter().map(|s| s.to_string()).chain([encode_ps(&PROBE.replace("{ENTRIES}", &entries))]).collect();
            (locks, parent) = parse_win_locks(&(self.run)(&ps, &args, &[], 10_000)?);
        } else {
            let (run, run2, dir) = (self.run.clone(), self.run.clone(), presence.clone());
            let lsof = rt::background("agy-lsof", move || run("lsof", &["-nP", "-F", "pn", "+d", &dir].map(String::from), &[1], 8000));
            let ps = rt::background("agy-ps", move || run2("ps", &["-axo".to_string(), "pid=,ppid=".to_string()], &[], 8000));
            rows = read(&db)?;
            locks = parse_presence_lsof(&lsof.wait()?);
            parent = parse_ps(&ps.wait()?);
        }
        let own: HashSet<u32> = (self.own_pids)().into_iter().filter(|p| *p > 0).collect();
        let mut held = vec![];
        let mut ids: Vec<&String> = locks.keys().collect();
        ids.sort();
        for sid in ids {
            let foreign: Vec<u32> = locks[sid].iter().copied().filter(|p| !descends_from(*p, &own, &parent)).collect();
            if let (Some(pid), Some(r)) = (foreign.first(), rows.get(sid).filter(|r| r.busy)) {
                held.push(obj! { "sessionId" => sid.as_str(), "pid" => *pid, "entrypoint" => "antigravity", "status" => r.status.as_str(), "basis" => "busy" });
            }
        }
        Ok(obj! { "now" => now, "held" => held, "touched" => touched(&rows), "ownWrites" => true })
    }

    /// As the hub takes it (Locks::With).
    pub fn locks_fn(self) -> LocksFn {
        let me = Arc::new(self);
        Arc::new(move || me.check().map_err(RpcError::internal)) as Arc<dyn Fn() -> RpcResult<Value> + Send + Sync>
    }
}

// ------------------------------------------------------------ /btw forks

/// The data dir `agy acp` keeps its conversations in, from its flags (--gemini-dir, --app-data-dir; default
/// ~/.gemini/antigravity-cli). `explicit`: config.json's dataDir, which wins.
pub fn resolve_agy_data_dir(args: &[String], home: &str, explicit: Option<&str>, p: Platform) -> String {
    if let Some(d) = explicit.filter(|d| !d.is_empty()) { return d.to_string(); }
    let flag = |names: &[&str]| -> Option<String> {
        for (i, a) in args.iter().enumerate() {
            for n in names {
                if a == n && i + 1 < args.len() { return Some(args[i + 1].clone()); }
                if let Some(v) = a.strip_prefix(&format!("{}=", n)) { return Some(v.to_string()); }
            }
        }
        None
    };
    let gemini = flag(&["--gemini-dir", "--gemini_dir"]).filter(|s| !s.is_empty()).unwrap_or_else(|| ".gemini".into());
    let app = flag(&["--app-data-dir", "--app_data_dir"]).filter(|s| !s.is_empty()).unwrap_or_else(|| "antigravity-cli".into());
    if platform::is_absolute(p, &app) { return app; }
    let base = if platform::is_absolute(p, &gemini) { gemini } else { platform::join(p, &[home, &gemini]) };
    platform::join(p, &[&base, &app])
}

/// Deletes a conversation's row from conversation_summaries.db: (db, id).
pub type ForgetRowFn = Arc<dyn Fn(&str, &str) -> Result<(), String> + Send + Sync>;

/// Remove a closed /btw fork from agy's data dir (its files and its conversation_summaries.db row), so side questions
/// don't pile up in the desktop app's or the CLI's history. The row goes through `forget_row` (Node's SQLite) when
/// given and it works, else the sqlite3 command. Nothing here fails the side question.
pub fn delete_agy_conversation(data_dir: &str, sid: &str, p: Platform, forget_row: Option<&ForgetRowFn>, run: &RunFn) {
    let ok_id = sid.chars().next().is_some_and(|c| c.is_ascii_alphanumeric()) && sid.chars().all(|c| c.is_ascii_alphanumeric() || c == '-');
    if data_dir.is_empty() || !ok_id { return; }
    let conv = platform::join(p, &[data_dir, "conversations"]);
    let paths = [
        platform::join(p, &[&conv, &format!("{}.db", sid)]),
        platform::join(p, &[&conv, &format!("{}.db-wal", sid)]),
        platform::join(p, &[&conv, &format!("{}.db-shm", sid)]),
        platform::join(p, &[&conv, &format!("{}.pb", sid)]),
        platform::join(p, &[data_dir, "annotations", &format!("{}.pbtxt", sid)]),
        platform::join(p, &[data_dir, "presence", &format!("{}.lock", sid)]),
        platform::join(p, &[data_dir, "brain", sid]),
    ];
    for f in &paths {
        let _ = match std::fs::symlink_metadata(f) { Ok(m) if m.is_dir() => std::fs::remove_dir_all(f), Ok(_) => std::fs::remove_file(f), Err(_) => Ok(()) };
    }
    let db = platform::join(p, &[data_dir, "conversation_summaries.db"]);
    if !std::path::Path::new(&db).exists() { return; }
    if let Some(f) = forget_row { if f(&db, sid).is_ok() { return; } }
    let sql = format!("PRAGMA busy_timeout=3000; DELETE FROM conversation_summaries WHERE conversation_id = '{}';", sid);
    let _ = run("sqlite3", &[db, sql], &[], 5000);
}
