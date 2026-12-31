//! Commands of `leash-bridge workspace` that run in the background (`run_in_background` of Bash). A command belongs to the
//! conversation that started it and outlives the call and the turn: it runs to its end, to its time limit, until the agent
//! stops it or until this program ends. A lost connection to the bridge does not stop it.
//!
//! Its output goes to a file outside the workspace, which Read opens for that conversation alone, by exactly the path the
//! agent was told. The desktop app does the same (DesktopLocalCommands.kt).

use super::shell::Script;
use super::{lock, spawn_shell, wait_for_end};
use crate::crypto;
use crate::protocol::WorkspaceCommandState;
use crate::rt;
use std::collections::VecDeque;
use std::fs;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

const MAX_RUNNING: usize = 16;
const MAX_RUNNING_PER_CONVERSATION: usize = 8;
/// Finished commands that can still be asked about; the oldest goes first, with its file.
const MAX_FINISHED: usize = 40;
/// The output file takes this much from the start. Of what comes later it gets the end, when the command is over.
const MAX_FILE_BYTES: u64 = 8 * 1024 * 1024;
const RECENT_BYTES: usize = 64 * 1024;
/// Output files of an earlier run of this program are removed after this time.
const KEEP_FILES: Duration = Duration::from_secs(24 * 3600);

pub(super) struct Commands { dir: PathBuf, all: Mutex<Vec<Arc<Background>>> }

struct Background {
    id: String,
    conversation: String,
    file: PathBuf,
    started: Instant,
    stop: rt::Cancel,
    progress: Mutex<Progress>,
    changed: Condvar,
}

struct Progress { output: OutputFile, ended: Option<Ended> }

#[derive(Clone, Copy)]
struct Ended { exit_code: Option<i32>, timed_out: bool, stopped: bool, run_ms: u64 }

impl Commands {
    pub(super) fn new(dir: PathBuf) -> Commands { Commands { dir, all: Mutex::new(Vec::new()) } }

    /// Once the call that asks for it is cancelled nobody hears of the command, so it does not stay.
    pub(super) fn start(&self, conversation: &str, command: &str, cwd: &Path, timeout_ms: u64, cancel: &rt::Cancel) -> Result<WorkspaceCommandState, String> {
        if conversation.is_empty() { return Err("a command can only stay in the background of a conversation, and this call names none".into()); }
        let mut all = lock(&self.all);
        let running = all.iter().filter(|c| c.running()).count();
        let own = all.iter().filter(|c| c.running() && c.conversation == conversation).count();
        if own >= MAX_RUNNING_PER_CONVERSATION || running >= MAX_RUNNING {
            return Err(format!("Too many commands are running in the background ({} of this conversation, {} on this computer). Wait for one or stop one with KillShell.", own, running));
        }
        while all.iter().filter(|c| !c.running()).count() >= MAX_FINISHED {
            let Some(i) = all.iter().position(|c| !c.running()) else { break };
            let _ = fs::remove_file(&all.remove(i).file);
        }
        if all.is_empty() { self.remove_old_files(); }

        let id = crypto::random_hex(8);
        let file = self.dir.join(format!("{}.txt", id));
        let out = create_private(&self.dir, &file).map_err(|e| format!("cannot create the output file {}: {}", file.display(), e))?;
        let (reader, child, script) = match spawn_shell(command, cwd, &[]) {
            Ok(x) => x,
            Err(e) => { let _ = fs::remove_file(&file); return Err(e); }
        };
        let c = Arc::new(Background {
            id, conversation: conversation.to_string(), file, started: Instant::now(), stop: rt::Cancel::new(),
            progress: Mutex::new(Progress { output: OutputFile::new(out), ended: None }), changed: Condvar::new(),
        });
        all.push(c.clone());
        drop(all);
        let watched = c.clone();
        rt::spawn("workspace-command", move || watched.watch(reader, child, script, timeout_ms));
        if cancel.is_cancelled() { c.stop.cancel(); return Err("cancelled: true".into()); }
        Ok(c.state(0))
    }

    fn find(&self, conversation: &str, id: &str) -> Result<Arc<Background>, String> {
        lock(&self.all).iter().find(|c| c.id == id && c.conversation == conversation).cloned().ok_or_else(|| {
            format!("No command {} in the background of this conversation. Commands end when `leash-bridge workspace` ends on that computer, and old ones are forgotten.", id)
        })
    }

    /// How a command stands, once it is over or `wait_ms` have passed.
    pub(super) fn look(&self, conversation: &str, id: &str, wait_ms: u64, max_bytes: usize, cancel: &rt::Cancel) -> Result<WorkspaceCommandState, String> {
        let c = self.find(conversation, id)?;
        c.wait(wait_ms, cancel);
        Ok(c.state(max_bytes))
    }

    pub(super) fn stop(&self, conversation: &str, id: &str, max_bytes: usize) -> Result<WorkspaceCommandState, String> {
        let c = self.find(conversation, id)?;
        c.stop.cancel();
        c.wait(10_000, &rt::Cancel::new());
        Ok(c.state(max_bytes))
    }

    /// The output file `path` names, when it is one of this conversation's.
    pub(super) fn file_of(&self, conversation: &str, path: &str) -> Option<PathBuf> {
        let same = |f: &Path| {
            let f = f.to_string_lossy();
            if cfg!(windows) { f.replace('\\', "/").eq_ignore_ascii_case(&path.replace('\\', "/")) } else { f == path }
        };
        let file = lock(&self.all).iter().find(|c| c.conversation == conversation && same(&c.file)).map(|c| c.file.clone())?;
        // only the file itself: a link put in its place would lead anywhere
        fs::symlink_metadata(&file).is_ok_and(|m| m.is_file()).then_some(file)
    }

    /// Stops everything and waits a moment for it: this program is about to end.
    pub(super) fn stop_all(&self) {
        let all = lock(&self.all).clone();
        for c in &all { c.stop.cancel(); }
        let until = Instant::now() + Duration::from_secs(4);
        for c in &all { c.wait(until.saturating_duration_since(Instant::now()).as_millis() as u64, &rt::Cancel::new()); }
    }

    fn remove_old_files(&self) {
        let Ok(dir) = fs::read_dir(&self.dir) else { return };
        for f in dir.flatten() {
            let ours = f.path().extension().is_some_and(|x| x == "txt");
            let old = f.metadata().is_ok_and(|m| m.is_file() && m.modified().is_ok_and(|t| t.elapsed().is_ok_and(|age| age > KEEP_FILES)));
            if ours && old { let _ = fs::remove_file(f.path()); }
        }
    }
}

impl Drop for Commands {
    fn drop(&mut self) { for c in lock(&self.all).iter() { c.stop.cancel(); } }
}

impl Background {
    fn running(&self) -> bool { lock(&self.progress).ended.is_none() }

    fn watch(self: Arc<Self>, mut reader: std::io::PipeReader, mut child: std::process::Child, script: Option<Script>, timeout_ms: u64) {
        let c = self.clone();
        let reading = std::thread::spawn(move || {
            let mut buf = [0u8; 8192];
            loop {
                match reader.read(&mut buf) {
                    Ok(0) => break,
                    Ok(n) => lock(&c.progress).output.add(&buf[..n]),
                    Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
                    Err(_) => break,
                }
            }
        });
        let end = wait_for_end(&mut child, timeout_ms, &self.stop, 50);
        drop(script);
        // something the command left running may hold the pipe open: its later output is not waited for
        let start = Instant::now();
        while !reading.is_finished() && start.elapsed() < Duration::from_secs(1) { rt::sleep_ms(10); }
        let ended = match &end {
            Ok(e) => Ended { exit_code: e.exit_code(), timed_out: e.timed_out, stopped: e.cancelled, run_ms: self.started.elapsed().as_millis() as u64 },
            Err(_) => Ended { exit_code: None, timed_out: false, stopped: true, run_ms: self.started.elapsed().as_millis() as u64 },
        };
        let mut p = lock(&self.progress);
        p.output.finish();
        p.ended = Some(ended);
        self.changed.notify_all();
    }

    fn wait(&self, ms: u64, cancel: &rt::Cancel) {
        let until = Instant::now() + Duration::from_millis(ms);
        let mut p = lock(&self.progress);
        while p.ended.is_none() && !cancel.is_cancelled() {
            let left = until.saturating_duration_since(Instant::now());
            if left.is_zero() { return; }
            p = self.changed.wait_timeout(p, left.min(Duration::from_millis(200))).unwrap_or_else(|e| e.into_inner()).0;
        }
    }

    fn state(&self, max_bytes: usize) -> WorkspaceCommandState {
        let p = lock(&self.progress);
        let e = p.ended;
        WorkspaceCommandState {
            id: self.id.clone(),
            output_file: self.file.to_string_lossy().into_owned(),
            running: e.is_none(),
            exit_code: e.and_then(|e| e.exit_code),
            timed_out: e.is_some_and(|e| e.timed_out),
            stopped: e.is_some_and(|e| e.stopped),
            run_ms: e.map(|e| e.run_ms).unwrap_or_else(|| self.started.elapsed().as_millis() as u64),
            lines: p.output.lines,
            tail: p.output.end(max_bytes),
            left_out: p.output.left_out,
        }
    }
}

pub(super) fn create_private(dir: &Path, file: &Path) -> std::io::Result<fs::File> {
    let mut b = fs::DirBuilder::new();
    b.recursive(true);
    let mut o = fs::OpenOptions::new();
    o.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
        b.mode(0o700);
        o.mode(0o600);
    }
    b.create(dir)?;
    o.open(file)
}

/// The output file while it grows: whole lines of text, from the start up to a limit, and at the end what came last.
struct OutputFile {
    file: fs::File,
    written: u64,
    lines: u64,
    /// The line that is not complete yet.
    pending: Vec<u8>,
    recent: VecDeque<u8>,
    /// Bytes that came after the file was full.
    skipped: u64,
    left_out: u64,
}

impl OutputFile {
    fn new(file: fs::File) -> OutputFile {
        OutputFile { file, written: 0, lines: 0, pending: Vec::new(), recent: VecDeque::new(), skipped: 0, left_out: 0 }
    }

    fn add(&mut self, bytes: &[u8]) {
        self.pending.extend_from_slice(bytes);
        let whole = match self.pending.iter().rposition(|b| *b == b'\n') {
            Some(i) => i + 1,
            // a line without an end: whole characters of it
            None if self.pending.len() > 8192 => match std::str::from_utf8(&self.pending) {
                Err(e) if e.error_len().is_none() => e.valid_up_to(),
                _ => self.pending.len(),
            },
            None => return,
        };
        let part: Vec<u8> = self.pending.drain(..whole).collect();
        self.put(&part);
    }

    fn put(&mut self, bytes: &[u8]) {
        // Read takes UTF-8 without NUL
        let text = String::from_utf8_lossy(bytes).replace('\0', "");
        self.recent.extend(text.as_bytes());
        let over = self.recent.len().saturating_sub(RECENT_BYTES);
        if over > 0 {
            self.recent.drain(..over);
            while self.recent.front().is_some_and(|b| *b & 0xC0 == 0x80) { self.recent.pop_front(); }
        }
        if self.skipped > 0 || self.written + text.len() as u64 > MAX_FILE_BYTES { self.skipped += text.len() as u64; return; }
        self.write(&text);
    }

    fn write(&mut self, text: &str) {
        // a full disk must not stop the command
        if self.file.write_all(text.as_bytes()).is_err() { return; }
        self.written += text.len() as u64;
        self.lines += text.bytes().filter(|b| *b == b'\n').count() as u64;
    }

    fn finish(&mut self) {
        let rest = std::mem::take(&mut self.pending);
        if !rest.is_empty() { self.put(&rest); }
        if self.skipped > 0 {
            let end = self.end((self.skipped as usize).min(RECENT_BYTES));
            self.left_out = self.skipped.saturating_sub(end.len() as u64);
            self.write(&format!("\n... [{} bytes left out] ...\n\n{}", self.left_out, end));
        }
        let _ = self.file.flush();
    }

    /// The last lines, at most `max` bytes.
    fn end(&self, max: usize) -> String {
        let mut all: Vec<u8> = self.recent.iter().copied().collect();
        all.extend_from_slice(&self.pending);
        let from = all.len().saturating_sub(max);
        let cut = if from == 0 { 0 } else {
            // from the start of a line, or else of a character
            match all[from..].iter().position(|b| *b == b'\n') {
                Some(i) if from + i + 1 < all.len() => from + i + 1,
                _ => from + all[from..].iter().take(3).take_while(|b| **b & 0xC0 == 0x80).count(),
            }
        };
        String::from_utf8_lossy(&all[cut..]).replace('\0', "")
    }
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;

    struct Folder(PathBuf);
    impl Folder {
        fn new() -> Folder {
            let d = std::env::temp_dir().join(format!("leash-commands-{}", crypto::random_hex(6)));
            fs::create_dir_all(&d).unwrap();
            Folder(d)
        }
        fn commands(&self) -> Arc<Commands> { Arc::new(Commands::new(self.0.join("out"))) }
    }
    impl Drop for Folder { fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); } }

    fn never() -> rt::Cancel { rt::Cancel::new() }

    #[test]
    fn a_command_goes_on_after_the_call_and_can_be_waited_for() {
        let f = Folder::new();
        let c = f.commands();
        let s = c.start("a", "echo one; sleep 0.4; echo two; exit 3", &f.0, 10_000, &never()).unwrap();
        assert!(s.running);
        let end = c.look("a", &s.id, 10_000, 1000, &never()).unwrap();
        assert_eq!((end.running, end.exit_code, end.tail.as_str(), end.lines), (false, Some(3), "one\ntwo\n", 2));
        let file = c.file_of("a", &s.output_file).expect("its conversation can read it");
        assert_eq!(fs::read_to_string(&file).unwrap(), "one\ntwo\n");
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(fs::metadata(&file).unwrap().permissions().mode() & 0o777, 0o600);
    }

    #[test]
    fn it_belongs_to_one_conversation() {
        let f = Folder::new();
        let c = f.commands();
        let s = c.start("a", "true", &f.0, 10_000, &never()).unwrap();
        assert!(c.file_of("b", &s.output_file).is_none());
        assert!(c.look("b", &s.id, 0, 10, &never()).is_err() && c.stop("b", &s.id, 10).is_err());
        assert!(c.start("", "true", &f.0, 10_000, &never()).is_err());
        c.look("a", &s.id, 5000, 10, &never()).unwrap();
        fs::remove_file(&s.output_file).unwrap();
        std::os::unix::fs::symlink("/etc/passwd", &s.output_file).unwrap();
        assert!(c.file_of("a", &s.output_file).is_none(), "a link in its place is not followed");
    }

    #[test]
    fn stopping_ends_what_it_started_too() {
        let f = Folder::new();
        let c = f.commands();
        let marker = f.0.join("late");
        let s = c.start("a", &format!("(sleep 1; touch {}) & sleep 30", marker.display()), &f.0, 60_000, &never()).unwrap();
        rt::sleep_ms(150);
        let end = c.stop("a", &s.id, 10).unwrap();
        assert!(!end.running && end.stopped && end.exit_code.is_none());
        rt::sleep_ms(1300);
        assert!(!marker.exists());

        let slow = c.start("a", "sleep 30", &f.0, 200, &never()).unwrap();
        let end = c.look("a", &slow.id, 10_000, 10, &never()).unwrap();
        assert!(end.timed_out && !end.stopped);
        c.start("a", "sleep 30", &f.0, 60_000, &never()).unwrap();
        c.stop_all();
        assert!(lock(&c.all).iter().all(|x| !x.running()));
    }

    #[test]
    fn a_call_that_was_cancelled_leaves_no_command_behind() {
        let f = Folder::new();
        let c = f.commands();
        let gone = never();
        gone.cancel();
        assert!(c.start("a", "sleep 30", &f.0, 60_000, &gone).is_err());
        let id = lock(&c.all)[0].id.clone();
        assert!(c.look("a", &id, 5000, 10, &never()).unwrap().stopped);
    }

    #[test]
    fn there_is_a_limit_for_each_conversation() {
        let f = Folder::new();
        let c = f.commands();
        for _ in 0..MAX_RUNNING_PER_CONVERSATION { c.start("a", "sleep 30", &f.0, 60_000, &never()).unwrap(); }
        assert!(c.start("a", "true", &f.0, 1000, &never()).unwrap_err().contains("KillShell"));
        c.start("b", "true", &f.0, 1000, &never()).unwrap();
        c.stop_all();
    }

    #[test]
    fn a_very_long_output_keeps_its_start_and_its_end() {
        let f = Folder::new();
        let path = f.0.join("o.txt");
        let mut o = OutputFile::new(fs::File::create(&path).unwrap());
        let line = format!("{}\n", "中".repeat(33));
        let count = MAX_FILE_BYTES / line.len() as u64 + 5000;
        for _ in 0..count { o.add(line.as_bytes()); }
        o.add(b"the end\0");
        o.finish();
        let text = fs::read_to_string(&path).unwrap();
        assert!(text.len() as u64 <= MAX_FILE_BYTES + RECENT_BYTES as u64 + 100);
        assert!(text.starts_with(&line) && text.ends_with("the end") && text.contains(&format!("[{} bytes left out]", o.left_out)));
        assert_eq!(o.end(9), "the end");
    }
}
