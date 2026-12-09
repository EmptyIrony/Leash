//! Antigravity quota through the official statusLine hook of the agy CLI: a hidden TUI session is started (script(1) on
//! Unix, a Windows ConPTY on win32) with a session-only --settings statusLine command that dumps agy's status JSON
//! (which includes "quota") to a file. No prompt is sent.

use super::{normalize_quota, tail::tui_tail, QuotaResult, Shared};
use crate::hub::{LogFn, QuotaApi};
use crate::json::{self, Value};
use crate::platform;
use crate::rt::{self, Deferred};
use std::sync::Arc;

const CONPTY: &str = include_str!("conpty.ps1");

/// What to start: the TUI's output goes to `log` (or nowhere); `detached` puts it in a process group of its own.
pub struct SpawnReq<'a> { pub cmd: &'a str, pub args: &'a [String], pub cwd: &'a str, pub env: &'a [(String, String)], pub stdin_pipe: bool, pub log: Option<&'a str>, pub detached: bool }
/// A started child: its pid, and "exit N" / "signal SIGTERM" once it is gone.
pub struct Spawned { pub pid: u32, pub exited: Deferred<String> }
pub type SpawnFn = Arc<dyn Fn(&SpawnReq) -> Result<Spawned, String> + Send + Sync>;

fn exit_info(s: std::process::ExitStatus) -> String {
    #[cfg(unix)]
    {
        use std::os::unix::process::ExitStatusExt;
        if let Some(sig) = s.signal() {
            let name = match sig { 1 => "SIGHUP".into(), 2 => "SIGINT".into(), 9 => "SIGKILL".into(), 15 => "SIGTERM".into(), n => n.to_string() };
            return format!("signal {}", name);
        }
    }
    format!("exit {}", s.code().unwrap_or(-1))
}

pub fn spawn_real() -> SpawnFn {
    Arc::new(|r: &SpawnReq| {
        let mut c = std::process::Command::new(r.cmd);
        c.args(r.args).current_dir(r.cwd).envs(r.env.iter().map(|(k, v)| (k, v)));
        #[cfg(windows)]
        { use std::os::windows::process::CommandExt; c.creation_flags(0x0800_0000); }
        let out = |log: Option<&str>| -> std::process::Stdio { log.and_then(|f| std::fs::OpenOptions::new().append(true).open(f).ok()).map(Into::into).unwrap_or(std::process::Stdio::null()) };
        c.stdin(if r.stdin_pipe { std::process::Stdio::piped() } else { std::process::Stdio::null() }).stdout(out(r.log)).stderr(out(r.log));
        if r.detached { platform::detach(&mut c); }
        let mut child = c.spawn().map_err(|e| format!("spawn {} {}", r.cmd, crate::acp::io_code(&e)))?;
        let stdin = child.stdin.take(); // kept open until it exits, as Node's 'pipe' is
        let exited = Deferred::new();
        let d = exited.clone();
        let pid = child.id();
        rt::spawn("quota-tui", move || { let s = child.wait(); drop(stdin); d.resolve(s.map(exit_info).unwrap_or_else(|e| e.to_string())); });
        Ok(Spawned { pid, exited })
    })
}

fn ps_quote(s: &str) -> String { format!("'{}'", s.replace('\'', "''")) }

/// The PowerShell script that allocates a headless ConPTY (CreatePseudoConsole) and runs `exe` with `args`.
pub fn win_conpty_script(exe: &str, args: &[String], cwd: &str, tui_log: &str, max_wait_ms: u64) -> String {
    let list = args.iter().map(|a| ps_quote(a)).collect::<Vec<_>>().join(", ");
    format!("{}$code = [LeashConPty]::Run({}, @({}), {}, {}, {})\nexit $code\n", CONPTY, ps_quote(exe), list, ps_quote(cwd), ps_quote(tui_log), max_wait_ms)
}

/// `leash-bridge quota-sink <file>`: agy's statusLine command on Windows. Its status JSON (stdin) goes to the file.
pub fn sink_main(out: &str) -> i32 {
    let mut raw = vec![];
    let _ = std::io::Read::read_to_end(&mut std::io::stdin(), &mut raw);
    let tmp = format!("{}.tmp", out);
    if std::fs::write(&tmp, &raw).is_err() { return 1; }
    if std::fs::rename(&tmp, out).is_err() { let _ = std::fs::write(out, &raw); let _ = std::fs::remove_file(&tmp); }
    println!("agr");
    0
}

pub struct QuotaPoller {
    pub agent_command: String,
    pub timeout_ms: u64,
    pub work_dir: String,
    /// "linux", "darwin" or "win32"
    pub os: String,
    pub use_pty: bool,
    pub find: Arc<dyn Fn(&str) -> Option<String> + Send + Sync>,
    pub spawn: SpawnFn,
    /// The statusLine command on Windows (statusline.cmd runs it with the status file): [this bridge, "quota-sink"].
    pub sink_command: Vec<String>,
    s: Shared,
}

impl QuotaPoller {
    pub fn new(agent_command: &str, log: LogFn) -> QuotaPoller {
        let os = match std::env::consts::OS { "macos" => "darwin", "windows" => "win32", o => o }.to_string();
        let exe = std::env::current_exe().map(|p| p.to_string_lossy().into_owned()).unwrap_or_else(|_| "leash-bridge".into());
        QuotaPoller { agent_command: agent_command.into(), timeout_ms: 30_000, work_dir: platform::join(platform::Platform::current(), &[&crate::config::config_dir(), "quota"]),
            os, use_pty: true, find: Arc::new(platform::find_command), spawn: spawn_real(), sink_command: vec![exe, "quota-sink".into()], s: Shared::new(log) }
    }
    pub fn error(&self) -> Option<String> { self.s.error.lock().unwrap().clone() }

    fn run(&self) -> QuotaResult {
        let win = self.os == "win32";
        let p = platform::Platform::current();
        let _ = std::fs::create_dir_all(&self.work_dir);
        #[cfg(unix)]
        { use std::os::unix::fs::PermissionsExt; let _ = std::fs::set_permissions(&self.work_dir, std::fs::Permissions::from_mode(0o700)); }
        let file = |n: &str| platform::join(p, &[&self.work_dir, n]);
        let (out, tui_log) = (file("status.json"), file("tui.log"));
        let _ = std::fs::remove_file(&out);
        let sink = if win {
            let sink = file("statusline.cmd");
            let line = self.sink_command.iter().chain([&out]).map(|a| format!("\"{}\"", a)).collect::<Vec<_>>().join(" ");
            std::fs::write(&sink, format!("@echo off\r\n{}\r\n", line)).map_err(|e| e.to_string())?;
            sink
        } else {
            let sink = file("statusline.sh");
            std::fs::write(&sink, format!("#!/bin/sh\ncat > \"{0}.tmp\" && mv \"{0}.tmp\" \"{0}\"\necho agr\n", out)).map_err(|e| e.to_string())?;
            #[cfg(unix)]
            { use std::os::unix::fs::PermissionsExt; let _ = std::fs::set_permissions(&sink, std::fs::Permissions::from_mode(0o700)); }
            sink
        };
        let settings = obj! { "statusLine" => obj! { "type" => "command", "command" => sink.as_str() } }.to_json();
        let agy_args = vec!["--settings".to_string(), settings.clone()];
        let penv = platform::process_env();
        let env = vec![("TERM".to_string(), penv.get("TERM").filter(|t| !t.is_empty()).cloned().unwrap_or_else(|| "xterm-256color".into())), ("COLUMNS".into(), "120".into()), ("LINES".into(), "40".into())];

        let (cmd, args, stdin_pipe, log, detached);
        if win && self.use_pty {
            cmd = (self.find)("pwsh").or_else(|| (self.find)("powershell")).unwrap_or_else(|| "powershell.exe".into());
            let lower = self.agent_command.to_lowercase();
            let is_cmd = lower.ends_with(".cmd") || lower.ends_with(".bat");
            let (exe, exe_args) = if is_cmd {
                let comspec = penv.get("ComSpec").or(penv.get("COMSPEC")).cloned().unwrap_or_else(|| "cmd.exe".into());
                (comspec, vec!["/d".into(), "/c".into(), format!("\"{}\" --settings \"{}\"", self.agent_command, settings.replace('"', "\\\""))])
            } else { (self.agent_command.clone(), agy_args.clone()) };
            let script = win_conpty_script(&exe, &exe_args, &self.work_dir, &tui_log, self.timeout_ms + 2000);
            args = ["-NoLogo", "-NoProfile", "-NonInteractive", "-EncodedCommand"].iter().map(|s| s.to_string()).chain([crate::agylock::encode_ps(&script)]).collect::<Vec<_>>();
            let _ = std::fs::write(&tui_log, "");
            (stdin_pipe, log, detached) = (false, None, false);
        } else {
            // keep what the hidden TUI printed, so a failure can say why
            let _ = std::fs::write(&tui_log, "");
            #[cfg(unix)]
            { use std::os::unix::fs::PermissionsExt; let _ = std::fs::set_permissions(&tui_log, std::fs::Permissions::from_mode(0o600)); }
            if !self.use_pty { cmd = self.agent_command.clone(); args = agy_args; }
            else if self.os == "darwin" {
                // macOS script(1) calls tcgetattr on stdin and dies with ENOTSUP when stdin is a socket: feed it a real
                // pipe from sleep and kill sleep as soon as script exits.
                let secs = (self.timeout_ms.div_ceil(1000) + 5).to_string();
                cmd = "/bin/sh".into();
                args = ["-c", "s=$1; pf=$2; shift 2; sh -c 'echo $$ > \"$1\"; exec sleep \"$2\"' _ \"$pf\" \"$s\" | { script -q /dev/null \"$@\"; r=$?; [ -f \"$pf\" ] || sleep 0.05; read sp < \"$pf\" 2>/dev/null && kill \"$sp\" 2>/dev/null; rm -f \"$pf\"; exit $r; }", "agr-quota"]
                    .iter().map(|s| s.to_string()).chain([secs, file("sleep.pid"), self.agent_command.clone()]).chain(agy_args).collect();
            } else {
                cmd = "script".into();
                let line = std::iter::once(&self.agent_command).chain(&agy_args).map(|a| format!("'{}'", a.replace('\'', "'\\''"))).collect::<Vec<_>>().join(" ");
                args = vec!["-qfc".into(), line, "/dev/null".into()];
            }
            (stdin_pipe, log, detached) = (self.os != "darwin", Some(tui_log.as_str()), !win);
        }

        let child = (self.spawn)(&SpawnReq { cmd: &cmd, args: &args, cwd: &self.work_dir, env: &env, stdin_pipe, log, detached })
            .map_err(|e| format!("{}{}", e, tui_tail(&tui_log, None)))?;
        let kill = |pid: u32| {
            if win { if pid > 0 { platform::kill_pid_tree(pid, false); } return; }
            platform::signal(pid, platform::SIGTERM, true);
            rt::set_timeout(1500, move || { platform::signal(pid, platform::SIGKILL, true); });
        };
        let start = rt::now_ms();
        let (mut exit, mut first_quota_at): (Option<String>, Option<u64>) = (None, None);
        let r = loop {
            if exit.is_none() {
                let left = (start + self.timeout_ms).saturating_sub(rt::now_ms());
                if let Some(e) = child.exited.wait_timeout(left.min(400)) { exit = Some(e); rt::sleep_ms(200); }
            }
            let fin = exit.is_some();
            match std::fs::read_to_string(&out).ok().map(|raw| json::parse(&raw)) {
                None if fin => break Err("agy exited without statusLine output".to_string()),
                Some(Ok(j)) => match normalize_quota(&j) {
                    // agy's first statusLine call can come before plan_tier is loaded; give it a few seconds for a fuller one
                    Some(q) if q.get("planTier").truthy() || fin || first_quota_at.is_some_and(|t| rt::now_ms() - t > 5000) => break Ok(q),
                    Some(_) => { first_quota_at.get_or_insert(rt::now_ms()); }
                    None if fin => break Err("statusLine had no quota".to_string()),
                    None => {}
                },
                _ => {}
            }
            if rt::now_ms() >= start + self.timeout_ms { break Err("timed out waiting for agy statusLine".to_string()); }
            if fin { rt::sleep_ms(400); }
        };
        kill(child.pid);
        r.map_err(|e| format!("{}{}", e, tui_tail(&tui_log, exit.as_deref())))
    }
}

impl QuotaApi for QuotaPoller {
    fn latest(&self) -> Value { self.s.latest.lock().unwrap().clone() }
    fn refresh(&self, max_age_ms: u64) -> QuotaResult { self.s.refresh(max_age_ms, || self.run()) }
    fn set_on_update(&self, f: Box<dyn Fn(Value) + Send + Sync>) { *self.s.on_update.lock().unwrap() = Some(Arc::from(f)); }
}
