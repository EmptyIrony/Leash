//! Platform helpers: command lookup, spawning, killing process trees, the "!" shell, and path handling. Paths take the
//! platform as a parameter so the Windows behaviour is tested from Linux, as the Node bridge did with path.win32.

use std::collections::HashMap;
use std::path::Path;
use std::process::{Child, Command};
#[cfg(unix)]
use process_wrap::std::ChildWrapper;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Platform { Posix, Win32 }

impl Platform {
    pub fn current() -> Platform { if cfg!(windows) { Platform::Win32 } else { Platform::Posix } }
    pub fn is_win(self) -> bool { self == Platform::Win32 }
    /// Node's `process.platform` name.
    pub fn node_name() -> &'static str {
        if cfg!(windows) { "win32" } else if cfg!(target_os = "macos") { "darwin" } else if cfg!(target_os = "linux") { "linux" } else { std::env::consts::OS }
    }
    pub fn sep(self) -> char { if self.is_win() { '\\' } else { '/' } }
    pub fn delimiter(self) -> char { if self.is_win() { ';' } else { ':' } }
}

pub type Env = HashMap<String, String>;

/// `os.hostname()`
pub fn hostname() -> String {
    if let Ok(name) = hostname::get() {
        let name = name.to_string_lossy().into_owned();
        if !name.is_empty() { return name; }
    }
    std::env::var("COMPUTERNAME").or_else(|_| std::env::var("HOSTNAME")).unwrap_or_else(|_| "localhost".into())
}

pub fn process_env() -> Env { std::env::vars().collect() }

pub fn home_dir() -> String {
    if cfg!(windows) { std::env::var("USERPROFILE").unwrap_or_else(|_| "C:\\".into()) }
    else { std::env::var("HOME").unwrap_or_else(|_| "/".into()) }
}

fn env_get<'a>(env: &'a Env, k: &str) -> Option<&'a str> { env.get(k).map(|s| s.as_str()).filter(|s| !s.is_empty()) }

// ---------------------------------------------------------------- paths (node:path, posix and win32)

fn is_sep(p: Platform, c: char) -> bool { c == '/' || (p.is_win() && c == '\\') }

/// Windows: the drive or UNC root at the start of a path ("C:", "\\\\server\\share"), and whether a separator follows.
fn win_root(s: &str) -> (String, bool, &str) {
    let b: Vec<char> = s.chars().collect();
    if b.len() >= 2 && b[1] == ':' && b[0].is_ascii_alphabetic() {
        let rest = &s[2..];
        let abs = rest.starts_with(['/', '\\']);
        return (s[..2].to_string(), abs, rest);
    }
    if b.len() >= 2 && is_sep(Platform::Win32, b[0]) && is_sep(Platform::Win32, b[1]) {
        // \\server\share
        let parts: Vec<&str> = s[2..].splitn(3, ['/', '\\']).collect();
        if parts.len() >= 2 && !parts[0].is_empty() && !parts[1].is_empty() {
            let dev = format!("\\\\{}\\{}", parts[0], parts[1]);
            let used = 2 + parts[0].len() + 1 + parts[1].len();
            return (dev, true, &s[used..]);
        }
    }
    let abs = s.starts_with(['/', '\\']);
    (String::new(), abs, s)
}

fn norm_segments(p: Platform, rest: &str, absolute: bool) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for seg in rest.split(|c| is_sep(p, c)) {
        match seg {
            "" | "." => {}
            ".." => {
                if out.last().is_some_and(|l| l != "..") { out.pop(); }
                else if !absolute { out.push("..".into()); }
            }
            s => out.push(s.to_string()),
        }
    }
    out
}

pub fn is_absolute(p: Platform, s: &str) -> bool {
    if p.is_win() { let (dev, abs, _) = win_root(s); abs || (dev.starts_with("\\\\")) } else { s.starts_with('/') }
}

pub fn normalize(p: Platform, s: &str) -> String {
    if s.is_empty() { return ".".into(); }
    if p.is_win() {
        let (dev, abs, rest) = win_root(s);
        let segs = norm_segments(p, rest, abs);
        let mut out = dev;
        if abs { out.push('\\'); }
        out.push_str(&segs.join("\\"));
        if out.is_empty() { out.push('.'); }
        if s.ends_with(['/', '\\']) && !segs.is_empty() { out.push('\\'); }
        return out;
    }
    let abs = s.starts_with('/');
    let segs = norm_segments(p, s, abs);
    let mut out = if abs { "/".to_string() } else { String::new() };
    out.push_str(&segs.join("/"));
    if out.is_empty() { out.push('.'); }
    if s.ends_with('/') && !segs.is_empty() { out.push('/'); }
    out
}

pub fn join(p: Platform, parts: &[&str]) -> String {
    let joined: Vec<&str> = parts.iter().copied().filter(|s| !s.is_empty()).collect();
    if joined.is_empty() { return ".".into(); }
    normalize(p, &joined.join(if p.is_win() { "\\" } else { "/" }))
}

pub fn resolve(p: Platform, parts: &[&str]) -> String {
    if p.is_win() {
        let mut dev = String::new();
        let mut tail: Vec<String> = Vec::new();
        let mut abs = false;
        let cwd = std::env::current_dir().map(|d| d.to_string_lossy().into_owned()).unwrap_or_default();
        let mut all: Vec<String> = vec![cwd];
        all.extend(parts.iter().map(|s| s.to_string()));
        for s in all.iter().rev() {
            if s.is_empty() { continue; }
            let (d, a, rest) = win_root(s);
            if !d.is_empty() {
                if !dev.is_empty() && !d.eq_ignore_ascii_case(&dev) { continue; }
                if dev.is_empty() { dev = d; }
            }
            if !abs { tail.push(rest.to_string()); abs = a; }
            if abs && !dev.is_empty() { break; }
        }
        tail.reverse();
        let segs = norm_segments(p, &tail.join("\\"), true);
        return format!("{}\\{}", dev, segs.join("\\"));
    }
    let mut acc: Vec<&str> = Vec::new();
    let cwd = std::env::current_dir().map(|d| d.to_string_lossy().into_owned()).unwrap_or_else(|_| "/".into());
    let mut found_abs = false;
    for s in parts.iter().rev() {
        if s.is_empty() { continue; }
        acc.push(s);
        if s.starts_with('/') { found_abs = true; break; }
    }
    if !found_abs { acc.push(&cwd); }
    acc.reverse();
    let segs = norm_segments(p, &acc.join("/"), true);
    format!("/{}", segs.join("/"))
}

pub fn relative(p: Platform, from: &str, to: &str) -> String {
    let a = resolve(p, &[from]);
    let b = resolve(p, &[to]);
    if p.is_win() {
        let (da, _, ra) = win_root(&a);
        let (db, _, rb) = win_root(&b);
        if !da.eq_ignore_ascii_case(&db) { return b; }
        let sa: Vec<&str> = ra.split('\\').filter(|s| !s.is_empty()).collect();
        let sb: Vec<&str> = rb.split('\\').filter(|s| !s.is_empty()).collect();
        let mut i = 0;
        while i < sa.len() && i < sb.len() && sa[i].eq_ignore_ascii_case(sb[i]) { i += 1; }
        let mut out: Vec<&str> = std::iter::repeat_n("..", sa.len() - i).collect();
        out.extend(&sb[i..]);
        return out.join("\\");
    }
    let sa: Vec<&str> = a.split('/').filter(|s| !s.is_empty()).collect();
    let sb: Vec<&str> = b.split('/').filter(|s| !s.is_empty()).collect();
    let mut i = 0;
    while i < sa.len() && i < sb.len() && sa[i] == sb[i] { i += 1; }
    let mut out: Vec<&str> = std::iter::repeat_n("..", sa.len() - i).collect();
    out.extend(&sb[i..]);
    out.join("/")
}

pub fn basename(p: Platform, s: &str) -> String {
    let t = s.trim_end_matches(|c| is_sep(p, c));
    let t = if p.is_win() { let (d, _, rest) = win_root(t); if d.is_empty() { t } else { rest } } else { t };
    match t.rfind(|c| is_sep(p, c)) { Some(i) => t[i + 1..].to_string(), None => t.to_string() }
}

pub fn dirname(p: Platform, s: &str) -> String {
    if s.is_empty() { return ".".into(); }
    let (dev, abs, rest) = if p.is_win() { win_root(s) } else { (String::new(), s.starts_with('/'), s) };
    let t = rest.trim_end_matches(|c| is_sep(p, c));
    match t.rfind(|c| is_sep(p, c)) {
        Some(0) => format!("{}{}", dev, p.sep()),
        Some(i) => format!("{}{}", dev, &t[..i].trim_end_matches(|c| is_sep(p, c))).replace(if p.is_win() { '/' } else { '\0' }, "\\"),
        None => if abs { format!("{}{}", dev, p.sep()) } else if !dev.is_empty() { dev } else { ".".into() },
    }
}

/// `path.extname`: ".txt", "" for none (a leading dot is not an extension).
pub fn extname(p: Platform, s: &str) -> String {
    let b = basename(p, s);
    match b.rfind('.') { Some(0) | None => String::new(), Some(i) => b[i..].to_string() }
}

// ---------------------------------------------------------------- command lookup

pub fn path_exts(env: &Env) -> Vec<String> {
    let raw = env_get(env, "PATHEXT").or(env_get(env, "PathExt")).unwrap_or(".COM;.EXE;.BAT;.CMD");
    raw.split(';').map(|s| s.trim().to_uppercase()).filter(|s| s.starts_with('.')).collect()
}

pub fn extra_bin_dirs(p: Platform, env: &Env, home: &str) -> Vec<String> {
    let j = |parts: &[&str]| join(p, parts);
    if p.is_win() {
        let local = env_get(env, "LOCALAPPDATA").map(String::from).unwrap_or_else(|| j(&[home, "AppData", "Local"]));
        let roaming = env_get(env, "APPDATA").map(String::from).unwrap_or_else(|| j(&[home, "AppData", "Roaming"]));
        return vec![
            j(&[&local, "agy", "bin"]), j(&[&local, "Programs", "agy", "bin"]), j(&[&local, "Programs", "Antigravity", "bin"]),
            j(&[&local, "Antigravity"]), j(&[&local, "Microsoft", "WinGet", "Links"]), j(&[&roaming, "npm"]),
            j(&[home, ".local", "bin"]), j(&[home, ".antigravity", "bin"]), j(&[home, ".gemini", "bin"]),
        ];
    }
    vec![j(&[home, ".local/bin"]), j(&[home, "bin"]), "/opt/homebrew/bin".into(), "/usr/local/bin".into(), "/usr/bin".into(), "/snap/bin".into(),
        j(&[home, ".antigravity/bin"]), j(&[home, ".gemini/bin"])]
}

pub fn default_is_file(p: &str) -> bool { std::fs::metadata(p).map(|m| m.is_file()).unwrap_or(false) }

pub struct FindOpts<'a> { pub platform: Platform, pub env: &'a Env, pub home: &'a str, pub is_file: &'a dyn Fn(&str) -> bool, pub extra_dirs: Option<Vec<String>> }

/// Absolute path of an executable, or None: PATH first, then the usual install directories.
pub fn find_command_with(cmd: &str, o: &FindOpts) -> Option<String> {
    if cmd.is_empty() { return None; }
    let p = o.platform;
    let win = p.is_win();
    let exts = if win { path_exts(o.env) } else { vec![String::new()] };
    let variants = |base: &str| -> Vec<String> {
        if !win { return vec![base.to_string()]; }
        let own = exts.contains(&extname(p, base).to_uppercase());
        if own { vec![base.to_string()] } else { exts.iter().map(|e| format!("{}{}", base, e.to_lowercase())).collect() }
    };
    if cmd.contains(['/', '\\']) || is_absolute(p, cmd) { return variants(cmd).into_iter().find(|x| (o.is_file)(x)); }
    let path_var = if win { env_get(o.env, "PATH").or(env_get(o.env, "Path")) } else { env_get(o.env, "PATH") }.unwrap_or("");
    let mut dirs: Vec<String> = path_var.split(p.delimiter()).map(|d| d.strip_prefix('"').and_then(|x| x.strip_suffix('"')).unwrap_or(d).to_string()).collect();
    dirs.extend(o.extra_dirs.clone().unwrap_or_else(|| extra_bin_dirs(p, o.env, o.home)));
    for d in dirs {
        if d.is_empty() { continue; }
        for v in variants(&join(p, &[&d, cmd])) { if (o.is_file)(&v) { return Some(v); } }
    }
    None
}

pub fn find_command(cmd: &str) -> Option<String> {
    let env = process_env();
    let home = home_dir();
    find_command_with(cmd, &FindOpts { platform: Platform::current(), env: &env, home: &home, is_file: &default_is_file, extra_dirs: None })
}

// ---------------------------------------------------------------- spawning

#[derive(Debug, Clone, PartialEq)]
pub struct SpawnSpec { pub command: String, pub args: Vec<String>, pub verbatim: bool }

/// How to start `command`: a Windows .cmd/.bat (an npm shim) goes through cmd.exe with a hand-quoted line, and
/// arguments cmd.exe would reinterpret are refused rather than guessed at.
pub fn spawn_spec(command: &str, args: &[String], p: Platform, env: &Env) -> Result<SpawnSpec, String> {
    let lower = command.to_lowercase();
    if !p.is_win() || !(lower.ends_with(".cmd") || lower.ends_with(".bat")) {
        return Ok(SpawnSpec { command: command.into(), args: args.to_vec(), verbatim: false });
    }
    for a in std::iter::once(command).chain(args.iter().map(|s| s.as_str())) {
        if a.contains(['"', '%', '\r', '\n']) {
            return Err(format!("argument cannot be passed through cmd.exe safely: {}", crate::json::Value::from(a).to_json()));
        }
    }
    let line: Vec<String> = std::iter::once(command).chain(args.iter().map(|s| s.as_str())).map(|a| {
        // the program behind it takes a backslash before the closing quote for an escape
        format!("\"{}{}\"", a, "\\".repeat(a.len() - a.trim_end_matches('\\').len()))
    }).collect();
    let comspec = env_get(env, "ComSpec").or(env_get(env, "COMSPEC")).unwrap_or("cmd.exe");
    Ok(SpawnSpec { command: comspec.into(), args: vec!["/d".into(), "/s".into(), "/c".into(), format!("\"{}\"", line.join(" "))], verbatim: true })
}

/// A Command for a spec: own process group on Unix (so the whole tree can be stopped), no window on Windows.
pub fn command_for(spec: &SpawnSpec) -> Command {
    let mut c = Command::new(&spec.command);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        c.creation_flags(0x08000000); // CREATE_NO_WINDOW
        if spec.verbatim { for a in &spec.args { c.raw_arg(a); } } else { c.args(&spec.args); }
    }
    #[cfg(not(windows))]
    { c.args(&spec.args); }
    c
}

/// A spawned child: a plain `std` child, or on Unix a `process-wrap` session child for a detached spawn.
pub enum SpawnedChild {
    Std(Child),
    #[cfg(unix)]
    Session(Box<dyn ChildWrapper>),
}

impl SpawnedChild {
    pub fn id(&self) -> u32 {
        match self {
            Self::Std(c) => c.id(),
            #[cfg(unix)]
            Self::Session(c) => c.id(),
        }
    }
    pub fn take_stdin(&mut self) -> Option<std::process::ChildStdin> {
        match self {
            Self::Std(c) => c.stdin.take(),
            #[cfg(unix)]
            Self::Session(c) => c.stdin().take(),
        }
    }
    pub fn take_stdout(&mut self) -> Option<std::process::ChildStdout> {
        match self {
            Self::Std(c) => c.stdout.take(),
            #[cfg(unix)]
            Self::Session(c) => c.stdout().take(),
        }
    }
    pub fn take_stderr(&mut self) -> Option<std::process::ChildStderr> {
        match self {
            Self::Std(c) => c.stderr.take(),
            #[cfg(unix)]
            Self::Session(c) => c.stderr().take(),
        }
    }
    pub fn try_wait(&mut self) -> std::io::Result<Option<std::process::ExitStatus>> {
        match self {
            Self::Std(c) => c.try_wait(),
            #[cfg(unix)]
            Self::Session(c) => c.try_wait(),
        }
    }
    pub fn kill(&mut self) -> std::io::Result<()> {
        match self {
            Self::Std(c) => c.kill(),
            #[cfg(unix)]
            Self::Session(c) => c.kill(),
        }
    }
    pub fn wait(&mut self) -> std::io::Result<std::process::ExitStatus> {
        match self {
            Self::Std(c) => c.wait(),
            #[cfg(unix)]
            Self::Session(c) => c.wait(),
        }
    }
    pub fn wait_with_output(self) -> std::io::Result<std::process::Output> {
        match self {
            Self::Std(c) => c.wait_with_output(),
            #[cfg(unix)]
            Self::Session(c) => c.wait_with_output(),
        }
    }
}

/// Spawn `c`; on Unix with `detached`, start it in a new session (`setsid(2)`: new session and process group, no
/// controlling terminal) through `process-wrap`'s safe `ProcessSession` wrapper (`pre_exec` itself is unsafe, which
/// this crate forbids), so killing the group stops everything it started.
pub fn spawn(mut c: Command, detached: bool) -> std::io::Result<SpawnedChild> {
    #[cfg(unix)]
    if detached {
        use process_wrap::std::{CommandWrap, ProcessSession};
        let mut wrapped = CommandWrap::from(c);
        wrapped.wrap(ProcessSession);
        return wrapped.spawn().map(SpawnedChild::Session);
    }
    #[cfg(not(unix))]
    let _ = detached;
    c.spawn().map(SpawnedChild::Std)
}

pub fn own_pid() -> u32 {
    std::process::id()
}

/// Send a signal to a pid (Unix) or a process group when `group`. `sig == 0` performs a POSIX existence/permission
/// probe without delivering a signal. `pid == 0` and values outside `1..=i32::MAX` are rejected so a caller can
/// never accidentally signal our own process group (`0`) or every process (`-1`).
pub fn signal(pid: u32, sig: i32, group: bool) -> bool {
    #[cfg(unix)]
    {
        use nix::sys::signal::{kill, killpg, Signal};
        use nix::unistd::Pid;
        let Some(raw_pid) = i32::try_from(pid).ok().filter(|&p| p > 0) else { return false };
        let sig: Option<Signal> = if sig == 0 {
            None
        } else {
            let Ok(s) = Signal::try_from(sig) else { return false };
            Some(s)
        };
        let pid = Pid::from_raw(raw_pid);
        if group { killpg(pid, sig).is_ok() } else { kill(pid, sig).is_ok() }
    }
    #[cfg(not(unix))]
    { let _ = (pid, sig, group); false }
}

pub const SIGTERM: i32 = 15;
pub const SIGKILL: i32 = 9;

/// Stop a child and what it started: taskkill /T on Windows; SIGTERM to the child (and its group when detached).
pub fn kill_tree(child: &mut Child, detached: bool) {
    let pid = child.id();
    if cfg!(windows) {
        let _ = Command::new("taskkill").args(["/pid", &pid.to_string(), "/T", "/F"]).stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null()).spawn();
        return;
    }
    if detached { signal(pid, SIGTERM, true); }
    signal(pid, SIGTERM, false);
}

pub fn kill_pid_tree(pid: u32, detached: bool) {
    if cfg!(windows) {
        let _ = Command::new("taskkill").args(["/pid", &pid.to_string(), "/T", "/F"]).stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null()).spawn();
        return;
    }
    if detached { signal(pid, SIGTERM, true); }
    signal(pid, SIGTERM, false);
}

/// Force-stop a child and its process group (`SIGKILL` on Unix, `taskkill /T /F` on Windows).
pub fn force_kill_pid_tree(pid: u32, detached: bool) {
    if cfg!(windows) {
        let _ = Command::new("taskkill").args(["/pid", &pid.to_string(), "/T", "/F"]).stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null()).spawn();
        return;
    }
    if detached { signal(pid, SIGKILL, true); }
    signal(pid, SIGKILL, false);
}

/// The user's shell for "!" commands: login shell on Unix, PowerShell on Windows.
pub fn shell_spec(command: &str, p: Platform, env: &Env, find: &dyn Fn(&str) -> Option<String>) -> (String, Vec<String>, bool) {
    if !p.is_win() {
        return (env_get(env, "SHELL").unwrap_or("/bin/bash").to_string(), vec!["-lc".into(), command.into()], true);
    }
    let ps = find("pwsh").or_else(|| find("powershell")).unwrap_or_else(|| "powershell.exe".into());
    let script = format!("[Console]::OutputEncoding=[Text.Encoding]::UTF8; $OutputEncoding=[Text.Encoding]::UTF8\n{}\nif ($null -ne $LASTEXITCODE -and $LASTEXITCODE -ne 0) {{ exit $LASTEXITCODE }}", command);
    (ps, vec!["-NoLogo".into(), "-NoProfile".into(), "-NonInteractive".into(), "-Command".into(), script], false)
}

// ---------------------------------------------------------------- paths from the phone

pub fn expand_home(s: &str, home: &str, p: Platform) -> String {
    if let Some(rest) = s.strip_prefix('~') {
        if rest.is_empty() || rest.starts_with('/') || (p.is_win() && rest.starts_with('\\')) { return format!("{}{}", home, rest); }
    }
    s.to_string()
}

/// `decodeURIComponent`: None where it would throw (a `%` without two hex digits after it, or bytes that are not UTF-8).
pub fn decode_uri_component(s: &str) -> Option<String> {
    // percent-encoding leaves a stray `%` as it is; decodeURIComponent refuses it
    let b = s.as_bytes();
    let stray = b.iter().enumerate().any(|(i, c)| *c == b'%' && !(b.get(i + 1..i + 3).is_some_and(|h| h.iter().all(u8::is_ascii_hexdigit))));
    if stray { return None; }
    percent_encoding::percent_decode_str(s).decode_utf8().ok().map(|c| c.into_owned())
}

pub fn path_from_file_uri(uri: &str, p: Platform) -> String {
    if !uri.get(..7).is_some_and(|h| h.eq_ignore_ascii_case("file://")) { return uri.to_string(); }
    let raw = &uri[7..];
    let d = decode_uri_component(raw).unwrap_or_else(|| raw.to_string());
    if p.is_win() {
        let t = if d.len() > 2 && d.starts_with('/') && d.as_bytes()[2] == b':' && d.as_bytes()[1].is_ascii_alphabetic() { &d[1..] } else { &d[..] };
        return normalize(p, t);
    }
    d
}

pub fn file_uri(path: &str, p: Platform) -> String {
    let mut s = path.to_string();
    if p.is_win() { s = s.replace('\\', "/"); if !s.starts_with('/') { s = format!("/{}", s); } }
    format!("file://{}", percent_encoding::utf8_percent_encode(&s, FILE_URI_ESCAPES))
}

/// What a file URI escapes in a path.
const FILE_URI_ESCAPES: &percent_encoding::AsciiSet = &percent_encoding::AsciiSet::EMPTY.add(b'%').add(b'#').add(b'?').add(b' ').add(b'\t').add(b'\r').add(b'\n');

pub fn norm_input(s: &str, home: &str, p: Platform) -> String {
    let mut s = path_from_file_uri(s, p);
    if p.is_win() {
        let t = s.trim_start_matches(['/', '\\']);
        if t.len() >= 2 && t.as_bytes()[1] == b':' && t.as_bytes()[0].is_ascii_alphabetic() && t.len() != s.len() { s = t.to_string(); }
    }
    expand_home(&s, home, p)
}

/// A phone-supplied path resolved under `home`, or None when it escapes it.
pub fn safe_path(path: &str, cwd: &str, home: &str, p: Platform) -> Option<String> {
    let abs = if path.is_empty() { home.to_string() } else {
        let base = if cwd.is_empty() { home.to_string() } else { norm_input(cwd, home, p) };
        resolve(p, &[&base, &norm_input(path, home, p)])
    };
    let rel = relative(p, home, &abs);
    let sep = p.sep();
    if rel == ".." || rel.starts_with(&format!("..{}", sep)) || is_absolute(p, &rel) { return None; }
    Some(abs)
}

pub fn is_same_path(a: &str, b: &str, p: Platform) -> bool { relative(p, a, b).is_empty() }

/// A stored upload name: readable, with no separators, spaces or brackets; Windows device names avoided.
pub fn upload_name(name: &str, p: Platform) -> String {
    let base = basename(p, name);
    let mut n = String::new();
    let mut in_bad = false;
    for c in base.chars() {
        let bad = (c as u32) < 0x20 || c as u32 == 0x7f || "/\\:*?\"<>|[]()".contains(c) || c.is_whitespace();
        if bad { if !in_bad { n.push('_'); } in_bad = true; } else { n.push(c); in_bad = false; }
    }
    let mut n = n.trim_start_matches(['.', '_']).to_string();
    if p.is_win() { n = n.trim_end_matches(['.', '_', ' ']).to_string(); }
    if n.is_empty() { n = "file".into(); }
    if n.chars().count() > 120 {
        let ext: String = extname(p, &n).chars().take(16).collect();
        let keep = 120 - ext.chars().count();
        n = n.chars().take(keep).collect::<String>() + &ext;
    }
    if p.is_win() {
        let stem = n.split('.').next().unwrap_or("").to_lowercase();
        let reserved = ["con", "prn", "aux", "nul"].contains(&stem.as_str())
            || ((stem.starts_with("com") || stem.starts_with("lpt")) && stem.len() == 4 && matches!(stem.as_bytes()[3], b'1'..=b'9'));
        if reserved { n = format!("_{}", n); }
    }
    n
}

pub fn exists(p: &str) -> bool { Path::new(p).exists() }

#[cfg(test)]
mod tests {
    use super::*;
    const W: Platform = Platform::Win32;
    const P: Platform = Platform::Posix;
    #[cfg(target_os = "linux")]
    #[test]
    fn detached_child_leads_its_own_session() {
        let mut c = Command::new("/bin/sh");
        c.args(["-c", "sleep 30"]);
        let mut child = spawn(c, true).unwrap();
        // /proc/<pid>/stat: "pid (comm) state ppid pgrp session ..."; comm can hold ')' so split after the last one
        let stat = std::fs::read_to_string(format!("/proc/{}/stat", child.id())).unwrap();
        let rest = stat.rsplit_once(')').unwrap().1.to_string();
        let f: Vec<&str> = rest.split_whitespace().collect();
        let (pgrp, session): (u32, u32) = (f[2].parse().unwrap(), f[3].parse().unwrap());
        assert_eq!(pgrp, child.id(), "detached child must lead its own process group");
        assert_eq!(session, child.id(), "detached child must lead its own session (setsid)");
        assert!(signal(child.id(), SIGKILL, true));
        let _ = child.wait();
        // a non-detached child stays in the test process's session
        let mut plain = Command::new("/bin/sh");
        plain.args(["-c", "sleep 30"]);
        let mut p = spawn(plain, false).unwrap();
        let stat = std::fs::read_to_string(format!("/proc/{}/stat", p.id())).unwrap();
        let rest = stat.rsplit_once(')').unwrap().1.to_string();
        let pf: Vec<&str> = rest.split_whitespace().collect();
        assert_ne!(pf[3].parse::<u32>().unwrap(), p.id(), "plain child shares our session");
        assert!(signal(p.id(), SIGKILL, false));
        let _ = p.wait();
    }
    #[cfg(unix)]
    #[test]
    fn signal_rejects_invalid_pids_and_supports_liveness_probe() {
        assert!(!signal(0, SIGTERM, false), "pid 0 must never signal our own process group");
        assert!(!signal(0, SIGKILL, true), "pid 0 must never signal our own process group");
        assert!(!signal(u32::MAX, SIGTERM, false), "pid > i32::MAX must never wrap to -1");
        assert!(!signal((i32::MAX as u32) + 1, SIGTERM, false));
        assert!(signal(own_pid(), 0, false), "sig == 0 probes process existence without delivering a signal");
    }
    #[test]
    fn posix_paths() {
        assert_eq!(resolve(P, &["/home/u", "a/../b"]), "/home/u/b");
        assert_eq!(relative(P, "/home/u", "/home/u/x/y"), "x/y");
        assert_eq!(relative(P, "/home/u", "/etc"), "../../etc");
        assert_eq!(relative(P, "/home/u", "/home/u"), "");
        assert_eq!(basename(P, "/a/b.txt"), "b.txt");
        assert_eq!(dirname(P, "/a/b.txt"), "/a");
        assert_eq!(dirname(P, "/a"), "/");
        assert_eq!(extname(P, "x.tar.gz"), ".gz");
        assert_eq!(extname(P, ".bashrc"), "");
        assert_eq!(safe_path("~/x", "", "/home/u", P).as_deref(), Some("/home/u/x"));
        assert_eq!(safe_path("../../etc/passwd", "", "/home/u", P), None);
        assert_eq!(safe_path("README.md", "/home/u/proj", "/home/u", P).as_deref(), Some("/home/u/proj/README.md"));
        assert_eq!(safe_path("file:///home/u/a%20b", "", "/home/u", P).as_deref(), Some("/home/u/a b"));
        assert_eq!(file_uri("/a b/#c", P), "file:///a%20b/%23c");
        // decodeURIComponent: these decode, these throw
        assert_eq!(decode_uri_component("a%20b%2F%e4%b8%ad").as_deref(), Some("a b/中"));
        for bad in ["%zz", "%E4%B8", "%2", "100%"] { assert_eq!(decode_uri_component(bad), None, "{bad}"); }
    }
    #[test]
    fn win_paths() {
        assert_eq!(resolve(W, &["C:\\Users\\u", "a\\..\\b"]), "C:\\Users\\u\\b");
        assert_eq!(relative(W, "C:\\Users\\u", "c:\\users\\U\\x"), "x");
        assert_eq!(relative(W, "C:\\Users\\u", "D:\\x"), "D:\\x");
        assert_eq!(safe_path("/C:/Users/u/x", "", "C:\\Users\\u", W).as_deref(), Some("C:\\Users\\u\\x"));
        assert_eq!(safe_path("D:\\x", "", "C:\\Users\\u", W), None);
        assert_eq!(path_from_file_uri("file:///C:/a%20b", W), "C:\\a b");
        assert_eq!(path_from_file_uri(r"C:\项目\a.kt", W), r"C:\项目\a.kt");
        assert_eq!(path_from_file_uri("文档/笔记.md", P), "文档/笔记.md");
        assert_eq!(path_from_file_uri("a文档/笔记.md", P), "a文档/笔记.md");
        assert_eq!(path_from_file_uri("🚀📁/a.rs", P), "🚀📁/a.rs");
        assert_eq!(file_uri("C:\\a b", W), "file:///C:/a%20b");
        assert_eq!(upload_name("con.txt", W), "_con.txt");
        assert_eq!(upload_name("my file (1).png", P), "my_file_1_.png");
        let env: Env = [("ComSpec".to_string(), "C:\\cmd.exe".to_string())].into_iter().collect();
        let s = spawn_spec("C:\\npm\\agy.cmd", &["acp".into()], W, &env).unwrap();
        assert_eq!(s.args, vec!["/d", "/s", "/c", "\"\"C:\\npm\\agy.cmd\" \"acp\"\""]);
        assert!(spawn_spec("a.cmd", &["50%".into()], W, &env).is_err());
        assert_eq!(spawn_spec("a.cmd", &["C:\\a b\\".into()], W, &env).unwrap().args[3], "\"\"a.cmd\" \"C:\\a b\\\\\"\"");
    }

    /// Real programs on a real Windows.
    #[cfg(windows)]
    #[test]
    fn commands_and_arguments_reach_programs_to_the_letter() {
        let env = process_env();
        let dir = std::env::temp_dir().join(format!("leash args & more-{}", crate::crypto::random_hex(6)));
        std::fs::create_dir_all(&dir).unwrap();
        let shim = dir.join("agent.cmd");
        std::fs::write(&shim, "@echo off\r\necho %*\r\n").unwrap();
        let args = ["a  b", "x & y | z", "C:\\dir name\\", "^ < > !"].map(String::from);
        let out = command_for(&spawn_spec(&shim.to_string_lossy(), &args, W, &env).unwrap()).output().unwrap();
        assert_eq!(String::from_utf8_lossy(&out.stdout), "\"a  b\" \"x & y | z\" \"C:\\dir name\\\\\" \"^ < > !\"\r\n");

        let script = "Write-Output \"a  b\" 'c \"d\" \\' 'C:\\x\\' '% ^ & | < > ! `n 中文 😀'\nif ($true) {\n  \"two $(1 + 1)\"\n}\ncmd /c exit 3";
        let (ps, args, _) = shell_spec(script, W, &env, &find_command);
        let out = Command::new(ps).args(args).output().unwrap();
        assert_eq!(String::from_utf8_lossy(&out.stdout), "a  b\r\nc \"d\" \\\r\nC:\\x\\\r\n% ^ & | < > ! `n 中文 😀\r\ntwo 2\r\n");
        assert_eq!(out.status.code(), Some(3));
        let _ = std::fs::remove_dir_all(&dir);
    }
}
