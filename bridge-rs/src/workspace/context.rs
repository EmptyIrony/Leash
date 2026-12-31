//! What `leash-bridge workspace` tells the bridge about its folder when a conversation is opened: the instruction files an
//! agent would find there, the state of the repository, the system and the shell (protocol/workspace_context.rs). The
//! desktop app does the same (DesktopLocalContext.kt).
//!
//! A repository decides what its instruction files say, so they may not lead anywhere: a link or an import must stay in the
//! folder of the file, the user's own files in the user's home folder.

use super::wait_exit_bounded;
use crate::protocol::{
    WorkspaceContext, WorkspaceContextArgs, WorkspaceGitState, WorkspaceInstructionFile, WorkspaceInstructionScope as Scope,
    WorkspaceInstructionSet, WorkspaceShellKind,
};
use std::collections::HashSet;
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

const MAX_FILES: usize = 100;
/// Files that import files, as deep as Claude Code goes.
const MAX_DEPTH: usize = 5;
const MAX_STATUS_LINES: usize = 40;
const COMMITS: &str = "-5";
const GIT_TIMEOUT_MS: u64 = 4_000;

pub(super) fn gather(root: &Path, home: &Path, a: &WorkspaceContextArgs) -> WorkspaceContext {
    let (files, omitted) = instruction_files(root, home, a);
    WorkspaceContext {
        root: plain(root),
        system: system(),
        shell: if cfg!(windows) { WorkspaceShellKind::Cmd } else { WorkspaceShellKind::Posix },
        shell_program: if cfg!(windows) { "cmd" } else { "sh" }.into(),
        git: git_state(root),
        files,
        omitted,
    }
}

/// A path without the `\\?\` that canonical paths have on Windows.
fn plain(p: &Path) -> String {
    let s = p.to_string_lossy();
    s.strip_prefix(r"\\?\").filter(|r| !r.starts_with("UNC")).unwrap_or(&s).to_string()
}

fn instruction_files(root: &Path, home: &Path, a: &WorkspaceContextArgs) -> (Vec<WorkspaceInstructionFile>, Vec<String>) {
    let mut f = Finder {
        home: fs::canonicalize(home).unwrap_or_else(|_| home.to_path_buf()),
        max_file: a.max_file_chars as usize, left: a.max_chars as usize, files: vec![], omitted: vec![], seen: HashSet::new(),
    };
    let mut folders: Vec<&Path> = root.ancestors().collect();
    folders.reverse();
    if a.instructions == WorkspaceInstructionSet::Claude {
        let own = home.join(".claude");
        f.take(&own.join("CLAUDE.md"), Scope::User, home, 0);
        f.rules(&own.join("rules"), Scope::User, home, 0);
        for dir in folders {
            let found = f.take(&dir.join("CLAUDE.md"), Scope::Project, dir, 0) | f.take(&dir.join(".claude/CLAUDE.md"), Scope::Project, dir, 0);
            if !found { f.take(&dir.join("AGENTS.md"), Scope::Project, dir, 0); }
            f.rules(&dir.join(".claude/rules"), Scope::Project, dir, 0);
            f.take(&dir.join("CLAUDE.local.md"), Scope::Local, dir, 0);
        }
    } else {
        let codex = a.instructions == WorkspaceInstructionSet::Codex;
        if codex { f.take(&home.join(".codex/AGENTS.md"), Scope::User, home, MAX_DEPTH); }
        let top = root.ancestors().find(|d| d.join(".git").exists()).unwrap_or(root);
        for dir in folders.into_iter().filter(|d| d.starts_with(top)) {
            if codex && f.take(&dir.join("AGENTS.override.md"), Scope::Project, dir, MAX_DEPTH) { continue; }
            f.take(&dir.join("AGENTS.md"), Scope::Project, dir, MAX_DEPTH);
        }
    }
    (f.files, f.omitted)
}

struct Finder { home: PathBuf, max_file: usize, left: usize, files: Vec<WorkspaceInstructionFile>, omitted: Vec<String>, seen: HashSet<PathBuf> }

impl Finder {
    /// Adds the file at `path`, which must really be inside `within`, and what it imports. False when there is none.
    fn take(&mut self, path: &Path, scope: Scope, within: &Path, depth: usize) -> bool {
        self.take_file(path, scope, within, depth, false)
    }

    fn take_file(&mut self, path: &Path, scope: Scope, within: &Path, depth: usize, rule: bool) -> bool {
        // a broken link counts as found: someone meant it to be there
        if fs::symlink_metadata(path).is_err() { return false; }
        let within = fs::canonicalize(within).unwrap_or_else(|_| within.to_path_buf());
        let Some(real) = fs::canonicalize(path).ok().filter(|r| r.starts_with(&within) && r.is_file()) else {
            self.omitted.push(plain(path));
            return true;
        };
        if self.seen.contains(&real) { return true; }
        let Some(text) = read_text(&real, self.max_file).filter(|_| self.left > 0 && self.files.len() < MAX_FILES) else {
            self.omitted.push(plain(path));
            return true;
        };
        self.seen.insert(real);
        let (only_for, text) = if rule { front_matter(&text) } else { (None, text) };
        let imports = if depth < MAX_DEPTH { imports(&text) } else { vec![] };
        let (text, cut) = shortened(text.trim(), self.max_file.min(self.left));
        self.left -= text.chars().count();
        if !text.is_empty() { self.files.push(WorkspaceInstructionFile { path: plain(path), scope, text, cut, only_for }); }
        let dir = path.parent().unwrap_or(path).to_path_buf();
        for i in imports {
            let target = match i.strip_prefix("~/") { Some(rest) => self.home.join(rest), None => dir.join(&i) };
            self.take_file(&target, scope, &within, depth + 1, false);
        }
        true
    }

    /// Every `.md` under a rules folder.
    fn rules(&mut self, dir: &Path, scope: Scope, within: &Path, depth: usize) {
        let Ok(entries) = fs::read_dir(dir) else { return };
        let mut paths: Vec<PathBuf> = entries.flatten().map(|e| e.path()).collect();
        paths.sort();
        for p in paths.into_iter().take(MAX_FILES) {
            // a linked folder is not entered: links to a parent go round in circles
            let folder = fs::symlink_metadata(&p).is_ok_and(|m| m.is_dir());
            if folder && depth < MAX_DEPTH { self.rules(&p, scope, within, depth + 1); }
            else if !folder && p.extension().is_some_and(|x| x == "md") { self.take_file(&p, scope, within, 0, true); }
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
    let said = if cfg!(windows) { output("cmd", &["/C", "ver"], Path::new(".")) } else { output("uname", &["-srm"], Path::new("/")) };
    said.map(|s| s.trim().to_string()).filter(|s| !s.is_empty()).unwrap_or_else(|| std::env::consts::OS.to_string())
}

fn git_state(root: &Path) -> Option<WorkspaceGitState> {
    if !root.ancestors().any(|d| d.join(".git").exists()) { return None; }
    let lines = |s: String| s.lines().map(String::from).collect::<Vec<_>>();
    let mut status = git(root, &["status", "--short", "--untracked-files=normal"]).map(lines);
    let more_status = status.as_ref().map(|s| s.len().saturating_sub(MAX_STATUS_LINES)).unwrap_or(0) as u64;
    if let Some(s) = &mut status { s.truncate(MAX_STATUS_LINES); }
    Some(WorkspaceGitState {
        branch: git(root, &["symbolic-ref", "--short", "-q", "HEAD"]).map(|b| b.trim().to_string()).filter(|b| !b.is_empty()),
        status,
        more_status,
        commits: git(root, &["log", COMMITS, "--no-show-signature", "--format=%h %s"]).map(lines).unwrap_or_default().iter().map(|l| shortened(l, 200).0).collect(),
    })
}

/// git that only looks: it takes no lock, starts no file watcher and asks nothing.
fn git(root: &Path, args: &[&str]) -> Option<String> {
    let mut all = vec!["--no-optional-locks", "--no-pager", "-c", "core.fsmonitor=false", "-c", "core.quotepath=off", "-c", "color.ui=false"];
    all.extend(args);
    output("git", &all, root)
}

/// What a program writes when it ends well and in time.
fn output(program: &str, args: &[&str], dir: &Path) -> Option<String> {
    let mut c = Command::new(program);
    c.args(args).current_dir(dir).env("GIT_TERMINAL_PROMPT", "0").stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null());
    #[cfg(windows)]
    { use std::os::windows::process::CommandExt; c.creation_flags(0x0800_0000); }
    let mut child = c.spawn().ok()?;
    let out = child.stdout.take()?;
    let reading = std::thread::spawn(move || {
        let mut bytes = Vec::new();
        let _ = out.take(1024 * 1024).read_to_end(&mut bytes);
        String::from_utf8_lossy(&bytes).into_owned()
    });
    let status = wait_exit_bounded(&mut child, GIT_TIMEOUT_MS).ok().flatten();
    if status.is_none() { let _ = child.kill(); let _ = child.wait(); }
    let said = reading.join().ok()?;
    status?.success().then_some(said)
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
            files.iter().map(|f| Path::new(&f.path).strip_prefix(&self.0).unwrap().to_string_lossy().replace('\\', "/")).collect()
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
    fn the_state_of_the_repository() {
        let t = Tree::new(&[("up/proj/a.txt", "a")]);
        let dir = t.0.join("up/proj");
        assert!(git_state(&dir).is_none());
        let run = |args: &[&str]| assert!(Command::new("git").args(["-c", "user.name=t", "-c", "user.email=t@example.invalid"]).args(args).current_dir(&dir).output().unwrap().status.success());
        run(&["init", "-q", "-b", "trunk"]);
        run(&["add", "."]);
        run(&["commit", "-q", "-m", "first"]);
        for i in 0..45 { fs::write(dir.join(format!("n{:02}.txt", i)), "").unwrap(); }
        let g = git_state(&dir).unwrap();
        assert_eq!((g.branch.as_deref(), g.more_status, g.commits.len()), (Some("trunk"), 5, 1));
        assert_eq!((g.status.as_ref().map(|s| s.len()), g.status.as_ref().map(|s| s[0].as_str())), (Some(MAX_STATUS_LINES), Some("?? n00.txt")));
        assert!(g.commits[0].ends_with(" first"));
        assert!(!system().is_empty());
    }
}
