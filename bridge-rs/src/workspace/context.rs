//! What `leash-bridge workspace` tells the bridge about its folder when a conversation is opened: the instruction files an
//! agent would find there, the state of the repository, the system and the shell (protocol/workspace_context.rs). The
//! desktop app does the same (DesktopLocalContext.kt).
//!
//! A repository decides what its instruction files say, so they may not lead anywhere: a link or an import must stay in the
//! folder of the file, the user's own files in the user's home folder. See inside.rs for how that is told.

use super::inside::{self, Place, plain};
use super::{gitstate, wait_exit_bounded};
use crate::protocol::{
    WorkspaceContext, WorkspaceContextArgs, WorkspaceInstructionFile, WorkspaceInstructionScope as Scope,
    WorkspaceInstructionSet, WorkspaceShellKind,
};
use std::collections::HashSet;
use std::fs;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

const MAX_FILES: usize = 100;
/// Files that import files, as deep as Claude Code goes.
const MAX_DEPTH: usize = 5;
const MAX_NAME: usize = 200;
/// Room for the index of a large repository.
const MAX_OUTPUT: u64 = 32 * 1024 * 1024;

pub(super) fn gather(root: &Path, home: &Path, a: &WorkspaceContextArgs) -> WorkspaceContext {
    let (files, omitted) = instruction_files(root, home, a);
    WorkspaceContext {
        root: plain(root),
        system: system(),
        shell: if cfg!(windows) { WorkspaceShellKind::Cmd } else { WorkspaceShellKind::Posix },
        shell_program: if cfg!(windows) { "cmd" } else { "sh" }.into(),
        git: gitstate::read(root, home),
        files,
        omitted,
    }
}

fn instruction_files(root: &Path, home: &Path, a: &WorkspaceContextArgs) -> (Vec<WorkspaceInstructionFile>, Vec<String>) {
    let mut f = Finder {
        home: fs::canonicalize(home).unwrap_or_else(|_| home.to_path_buf()),
        max_file: a.max_file_chars as usize, left: a.max_chars as usize, files: vec![], omitted: vec![], seen: HashSet::new(),
    };
    let mut folders: Vec<&Path> = root.ancestors().collect();
    folders.reverse();
    if a.instructions == WorkspaceInstructionSet::Claude {
        f.take(home, ".claude/CLAUDE.md", Scope::User, 0);
        f.rules(home, ".claude/rules", Scope::User, 0);
        for dir in folders {
            let found = f.take(dir, "CLAUDE.md", Scope::Project, 0) | f.take(dir, ".claude/CLAUDE.md", Scope::Project, 0);
            if !found { f.take(dir, "AGENTS.md", Scope::Project, 0); }
            f.rules(dir, ".claude/rules", Scope::Project, 0);
            f.take(dir, "CLAUDE.local.md", Scope::Local, 0);
        }
    } else {
        let codex = a.instructions == WorkspaceInstructionSet::Codex;
        if codex { f.take(home, ".codex/AGENTS.md", Scope::User, MAX_DEPTH); }
        let top = root.ancestors().find(|d| fs::symlink_metadata(d.join(".git")).is_ok()).unwrap_or(root);
        for dir in folders.into_iter().filter(|d| d.starts_with(top)) {
            if codex && f.take(dir, "AGENTS.override.md", Scope::Project, MAX_DEPTH) { continue; }
            f.take(dir, "AGENTS.md", Scope::Project, MAX_DEPTH);
        }
    }
    (f.files, f.omitted)
}

fn steps(name: &str) -> Vec<String> { name.split('/').map(String::from).collect() }

struct Finder { home: PathBuf, max_file: usize, left: usize, files: Vec<WorkspaceInstructionFile>, omitted: Vec<String>, seen: HashSet<PathBuf> }

impl Finder {
    /// Adds the file `name` of `within`, which must really be in there, and what it imports. False when there is none.
    fn take(&mut self, within: &Path, name: &str, scope: Scope, depth: usize) -> bool {
        self.take_file(within, &steps(name), scope, depth, false)
    }

    fn take_file(&mut self, within: &Path, steps: &[String], scope: Scope, depth: usize, rule: bool) -> bool {
        let bounds = fs::canonicalize(within).unwrap_or_else(|_| within.to_path_buf());
        let real = match inside::find(steps, &bounds, Some(within)) {
            Place::Missing => return false,
            Place::At(real) if real.is_file() => Some(real),
            _ => None,
        };
        if real.as_ref().is_some_and(|r| self.seen.contains(r)) { return true; }
        let path = plain(&steps.iter().fold(within.to_path_buf(), |p, s| p.join(s)));
        let room = self.left > 0 && self.files.len() < MAX_FILES;
        let Some((real, text)) = real.filter(|_| room).and_then(|r| read_text(&r, self.max_file).map(|t| (r, t))) else {
            self.omitted.push(path);
            return true;
        };
        self.seen.insert(real);
        let (only_for, text) = if rule { front_matter(&text) } else { (None, text) };
        let imports = if depth < MAX_DEPTH { imports(&text) } else { vec![] };
        let (text, cut) = shortened(text.trim(), self.max_file.min(self.left));
        self.left -= text.chars().count();
        if !text.is_empty() { self.files.push(WorkspaceInstructionFile { path, scope, text, cut, only_for }); }
        for i in imports {
            match inside::below(&i, &steps[..steps.len() - 1], &bounds, Some(&self.home), Some(within)) {
                Some(target) if !target.is_empty() => { self.take_file(within, &target, scope, depth + 1, false); }
                // words with an @ are often no files: a name, a package
                _ if i.rsplit(['/', '\\']).next().unwrap_or("").contains('.') => self.omitted.push(i.chars().take(MAX_NAME).collect()),
                _ => {}
            }
        }
        true
    }

    /// Every `.md` under the rules folder `name` of `within`.
    fn rules(&mut self, within: &Path, name: &str, scope: Scope, depth: usize) {
        let bounds = fs::canonicalize(within).unwrap_or_else(|_| within.to_path_buf());
        let Place::At(dir) = inside::find(&steps(name), &bounds, Some(within)) else { return };
        let mut entries: Vec<_> = fs::read_dir(dir).into_iter().flatten().flatten().collect();
        entries.sort_by_key(|e| e.file_name());
        for e in entries.into_iter().take(MAX_FILES) {
            let entry = format!("{}/{}", name, e.file_name().to_string_lossy());
            // a linked folder is not entered: links to a parent go round in circles
            let folder = e.file_type().is_ok_and(|t| t.is_dir());
            if folder && depth < MAX_DEPTH { self.rules(within, &entry, scope, depth + 1); }
            else if !folder && entry.ends_with(".md") { self.take_file(within, &steps(&entry), scope, 0, true); }
        }
    }
}

/// The text of a file, somewhat more than `max` characters of it at most. None for what is not text.
fn read_text(path: &Path, max: usize) -> Option<String> {
    let mut bytes = Vec::new();
    fs::File::open(path).ok()?.take(max as u64 * 4 + 4).read_to_end(&mut bytes).ok()?;
    if bytes.contains(&0) { return None; }
    let text = String::from_utf8_lossy(&bytes).replace("\r\n", "\n");
    Some(text.strip_prefix('\u{feff}').map(String::from).unwrap_or(text))
}

/// At most `max` characters, whole lines where there are any.
fn shortened(text: &str, max: usize) -> (String, bool) {
    let Some((end, _)) = text.char_indices().nth(max) else { return (text.to_string(), false) };
    let part = &text[..end];
    (part[..part.rfind('\n').unwrap_or(end)].to_string(), true)
}

/// The `paths:` of a rule's front matter as written there, and the rule without its front matter.
fn front_matter(text: &str) -> (Option<String>, String) {
    let Some((front, rest)) = text.strip_prefix("---\n").and_then(|t| t.split_once("\n---")) else { return (None, text.to_string()) };
    let rest = rest.split_once('\n').map(|(_, r)| r).unwrap_or("");
    let mut paths: Vec<&str> = vec![];
    let mut inside = false;
    for line in front.lines() {
        if let Some(v) = line.strip_prefix("paths:") {
            inside = true;
            paths.push(v.trim());
        } else if inside && line.starts_with([' ', '\t', '-']) {
            paths.push(line.trim().trim_start_matches('-').trim());
        } else {
            inside = false;
        }
    }
    paths.retain(|p| !p.is_empty());
    (Some(paths.join(", ")).filter(|p| !p.is_empty()), rest.to_string())
}

/// The `@path` words of a text outside of code.
fn imports(text: &str) -> Vec<String> {
    let mut out = vec![];
    let mut fence = false;
    for line in text.lines() {
        if line.trim_start().starts_with("```") || line.trim_start().starts_with("~~~") { fence = !fence; continue; }
        if fence { continue; }
        for prose in line.split('`').step_by(2) {
            for word in prose.split_whitespace() {
                let Some(p) = word.strip_prefix('@') else { continue };
                let p = p.split('#').next().unwrap_or("").trim_end_matches([',', ';', ':', ')', '.', '!', '?']);
                if p.starts_with(|c: char| c.is_alphanumeric() || matches!(c, '.' | '/' | '~' | '_')) { out.push(p.to_string()); }
            }
        }
    }
    out.truncate(MAX_FILES);
    out
}

fn system() -> String {
    let limit = Duration::from_secs(4);
    let said = if cfg!(windows) { output("cmd", &["/C", "ver"], Path::new("."), &[], limit) } else { output("uname", &["-srm"], Path::new("/"), &[], limit) };
    said.map(|s| s.trim().to_string()).filter(|s| !s.is_empty()).unwrap_or_else(|| std::env::consts::OS.to_string())
}

/// What a program writes when it ends well and in time. `env` sets variables, or takes them away.
pub(super) fn output(program: &str, args: &[&str], dir: &Path, env: &[(&str, Option<&str>)], limit: Duration) -> Option<String> {
    answer(program, args, dir, env, None, limit)
}

/// The same for a program that is told something.
pub(super) fn answer(program: &str, args: &[&str], dir: &Path, env: &[(&str, Option<&str>)], input: Option<String>, limit: Duration) -> Option<String> {
    let mut c = Command::new(program);
    c.args(args).current_dir(dir).stdin(if input.is_some() { Stdio::piped() } else { Stdio::null() }).stdout(Stdio::piped()).stderr(Stdio::null());
    for (name, value) in env {
        match value { Some(v) => c.env(name, v), None => c.env_remove(name) };
    }
    #[cfg(windows)]
    { use std::os::windows::process::CommandExt; c.creation_flags(0x0800_0000); }
    let mut child = c.spawn().ok()?;
    if let (Some(mut to), Some(text)) = (child.stdin.take(), input) {
        // beside the reading: a program that is not read from stops reading
        std::thread::spawn(move || { let _ = to.write_all(text.as_bytes()); });
    }
    let out = child.stdout.take()?;
    let reading = std::thread::spawn(move || {
        let mut bytes = Vec::new();
        let _ = out.take(MAX_OUTPUT + 1).read_to_end(&mut bytes);
        bytes
    });
    let status = wait_exit_bounded(&mut child, limit.as_millis() as u64).ok().flatten();
    if status.is_none() { let _ = child.kill(); let _ = child.wait(); }
    if !status?.success() { return None; }
    // a program it left behind can hold the pipe open for ever: then the thread stays, and nobody waits for it
    let until = Instant::now() + Duration::from_secs(1);
    while !reading.is_finished() {
        if Instant::now() > until { return None; }
        std::thread::sleep(Duration::from_millis(5));
    }
    let said = reading.join().ok()?;
    (said.len() as u64 <= MAX_OUTPUT).then(|| String::from_utf8_lossy(&said).into_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Tree(PathBuf);
    impl Tree {
        fn new(files: &[(&str, &str)]) -> Tree {
            let d = std::env::temp_dir().join(format!("leash-context-{}", crate::crypto::random_hex(6)));
            for (p, text) in files {
                let f = d.join(p);
                fs::create_dir_all(f.parent().unwrap()).unwrap();
                fs::write(f, text).unwrap();
            }
            Tree(fs::canonicalize(d).unwrap())
        }
        fn read(&self, set: WorkspaceInstructionSet, max: u64) -> (Vec<WorkspaceInstructionFile>, Vec<String>) {
            let a = WorkspaceContextArgs { instructions: set, max_file_chars: 40, max_chars: max };
            instruction_files(&self.0.join("up/proj"), &self.0.join("home"), &a)
        }
        fn names(&self, files: &[WorkspaceInstructionFile]) -> Vec<String> {
            let root = PathBuf::from(plain(&self.0));
            files.iter().map(|f| Path::new(&f.path).strip_prefix(&root).unwrap().to_string_lossy().replace('\\', "/")).collect()
        }
    }
    impl Drop for Tree { fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); } }

    #[test]
    fn claude_files_come_in_claude_codes_order() {
        let t = Tree::new(&[
            ("home/.claude/CLAUDE.md", "me @~/more.md"), ("home/more.md", "more"), ("home/.claude/rules/a.md", "my rule"),
            ("up/CLAUDE.md", "above"), ("up/CLAUDE.local.md", "above, mine"), ("outside.md", "no"),
            ("up/proj/CLAUDE.md", "see @docs/x.md and @../../outside.md but not `@docs/y.md`\n```\n@docs/y.md\n```\nmail a@docs/y.md"),
            ("up/proj/docs/x.md", "x @x.md"), ("up/proj/docs/y.md", "y"), ("up/proj/AGENTS.md", "for others"),
            ("up/proj/.claude/rules/sub/r.md", "r"), ("up/proj/.claude/rules/p.md", "---\npaths:\n  - \"src/**\"\n---\nonly there"),
        ]);
        let (files, omitted) = t.read(WorkspaceInstructionSet::Claude, 1000);
        assert_eq!(t.names(&files), [
            "home/.claude/CLAUDE.md", "home/more.md", "home/.claude/rules/a.md", "up/CLAUDE.md", "up/CLAUDE.local.md",
            "up/proj/CLAUDE.md", "up/proj/docs/x.md", "up/proj/.claude/rules/p.md", "up/proj/.claude/rules/sub/r.md",
        ]);
        assert_eq!((files[0].scope, files[4].scope, files[5].scope), (Scope::User, Scope::Local, Scope::Project));
        assert_eq!((files[7].only_for.as_deref(), files[7].text.as_str()), (Some("\"src/**\""), "only there"));
        assert!(omitted.len() == 1 && omitted[0].ends_with("outside.md"), "{:?}", omitted);
        assert!(files[5].cut && files[5].text.chars().count() <= 40);
    }

    #[test]
    fn agents_files_start_at_the_top_of_the_repository() {
        let t = Tree::new(&[
            ("AGENTS.md", "not in the repository"), ("up/.git/HEAD", "ref: refs/heads/main"), ("up/AGENTS.md", "top"), ("up/proj/AGENTS.md", "here"),
            ("up/proj/AGENTS.override.md", "instead"), ("home/.codex/AGENTS.md", "mine"), ("up/proj/CLAUDE.md", "for claude"),
        ]);
        assert_eq!(t.names(&t.read(WorkspaceInstructionSet::Agents, 1000).0), ["up/AGENTS.md", "up/proj/AGENTS.md"]);
        assert_eq!(t.names(&t.read(WorkspaceInstructionSet::Codex, 1000).0), ["home/.codex/AGENTS.md", "up/AGENTS.md", "up/proj/AGENTS.override.md"]);
        let (files, omitted) = t.read(WorkspaceInstructionSet::Agents, 3);
        assert_eq!((files.len(), omitted.len()), (1, 1), "what does not fit is named");
    }

    #[test]
    fn a_folder_without_claude_md_gives_its_agents_md() {
        let t = Tree::new(&[("up/proj/AGENTS.md", "for all"), ("up/CLAUDE.md", "above"), ("up/AGENTS.md", "not this")]);
        assert_eq!(t.names(&t.read(WorkspaceInstructionSet::Claude, 1000).0), ["up/CLAUDE.md", "up/proj/AGENTS.md"]);
    }

    #[cfg(unix)]
    #[test]
    fn a_claude_folder_that_is_a_link_hides_no_agents_md() {
        let t = Tree::new(&[("up/proj/AGENTS.md", "agents"), ("up/proj/shared/settings.json", "{}")]);
        std::os::unix::fs::symlink("shared", t.0.join("up/proj/.claude")).unwrap();
        assert_eq!(t.names(&t.read(WorkspaceInstructionSet::Claude, 1000).0), ["up/proj/AGENTS.md"]);
        fs::write(t.0.join("up/proj/shared/CLAUDE.md"), "claude").unwrap();
        assert_eq!(t.names(&t.read(WorkspaceInstructionSet::Claude, 1000).0), ["up/proj/.claude/CLAUDE.md"]);
    }

    #[cfg(unix)]
    #[test]
    fn links_do_not_lead_out_of_the_folder() {
        let t = Tree::new(&[("home/.ssh/id", "secret"), ("up/proj/README.md", "read me"), ("up/proj/.claude/rules/x.txt", "")]);
        std::os::unix::fs::symlink(t.0.join("home/.ssh/id"), t.0.join("up/proj/CLAUDE.md")).unwrap();
        std::os::unix::fs::symlink("README.md", t.0.join("up/proj/CLAUDE.local.md")).unwrap();
        std::os::unix::fs::symlink(t.0.join("home"), t.0.join("up/proj/.claude/rules/h")).unwrap();
        let (files, omitted) = t.read(WorkspaceInstructionSet::Claude, 1000);
        assert_eq!(t.names(&files), ["up/proj/CLAUDE.local.md"]);
        assert!(omitted.iter().any(|o| o.ends_with("CLAUDE.md")) && !format!("{:?}", files).contains("secret"));
    }

    #[test]
    fn an_import_to_another_computer_is_not_looked_at() {
        let named = ["//host.invalid/share/x.md", "~//host.invalid/x.md", "C:/other/x.md"];
        let text = format!("@{}\n@docs/x.md @someone", named.join("\n@"));
        let t = Tree::new(&[("up/proj/CLAUDE.md", &text), ("up/proj/docs/x.md", "x")]);
        let (files, omitted) = t.read(WorkspaceInstructionSet::Claude, 1000);
        assert_eq!(t.names(&files), ["up/proj/CLAUDE.md", "up/proj/docs/x.md"]);
        assert_eq!(omitted, named);
    }

    #[cfg(unix)]
    #[test]
    fn a_link_to_another_computer_is_not_followed() {
        let t = Tree::new(&[("up/proj/.claude/x", "")]);
        std::os::unix::fs::symlink("//host.invalid/share/x.md", t.0.join("up/proj/CLAUDE.md")).unwrap();
        std::os::unix::fs::symlink("//host.invalid/share", t.0.join("up/proj/.claude/rules")).unwrap();
        let (files, omitted) = t.read(WorkspaceInstructionSet::Claude, 1000);
        assert_eq!((files.len(), omitted), (0, vec![plain(&t.0.join("up/proj/CLAUDE.md"))]));
    }

    #[test]
    fn it_names_the_system() { assert!(!system().is_empty()); }

    #[cfg(unix)]
    #[test]
    fn a_program_left_behind_holds_nobody_up() {
        let start = Instant::now();
        assert_eq!(output("sh", &["-c", "sleep 20 & echo x"], Path::new("/"), &[], Duration::from_secs(5)), None);
        assert!(start.elapsed() < Duration::from_secs(10));
        assert_eq!(output("sh", &["-c", "echo $A$HOME"], Path::new("/"), &[("A", Some("a")), ("HOME", None)], Duration::from_secs(5)).as_deref(), Some("a\n"));
    }
}
