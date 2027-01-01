//! The state of a repository, read without running anything the repository names. A clone brings no `.git` along, but a folder
//! that was copied or unpacked does, and an agent can write to it. The same as DesktopLocalGitState.kt.

use super::context::answer;
use super::inside::{self, Place};
use crate::protocol::WorkspaceGitState;
use std::cell::RefCell;
use std::collections::HashSet;
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

const MAX_STATUS_LINES: usize = 40;
const MAX_COMMIT_CHARS: usize = 200;
const MAX_FILES: usize = 20;
const COMMAND: Duration = Duration::from_secs(4);
const ALL: Duration = Duration::from_secs(9);
/// For the folders of the working tree: how many, and for how long.
const MAX_FOLDERS: usize = 20_000;
const FOLDERS: Duration = Duration::from_secs(3);
/// Where git goes only when it is told to fetch or push.
const ADDRESSES: [&str; 3] = ["remote", "branch", "url"];

/// The repository's files lead somewhere git must not be sent.
struct Unsafe;

/// None outside of a repository, and where even git's own files lead to another computer.
pub(super) fn read(root: &Path, home: &Path) -> Option<WorkspaceGitState> { read_within(root, home, MAX_FOLDERS) }

fn read_within(root: &Path, home: &Path, max_folders: usize) -> Option<WorkspaceGitState> {
    // without links in it: git's pointers are followed from here by hand
    let top = root.ancestors().find(|d| fs::symlink_metadata(d.join(".git")).is_ok())?;
    let top = PathBuf::from(inside::plain(&fs::canonicalize(top).ok()?));
    let now = Instant::now();
    let look = Look { top, home: PathBuf::from(inside::plain(home)), max_folders, until: now + ALL, folders_until: now + FOLDERS, checked: RefCell::default() };
    let runs_programs = look.runs_programs(&look.top).ok()??;
    let lines = |s: String| s.lines().filter(|l| !l.trim().is_empty()).map(String::from).collect::<Vec<_>>();
    let mut status = if runs_programs { None } else { look.status().ok().flatten().map(lines) };
    let more_status = status.as_ref().map(|s| s.len().saturating_sub(MAX_STATUS_LINES)).unwrap_or(0) as u64;
    if let Some(s) = &mut status { s.truncate(MAX_STATUS_LINES); }
    let log = look.git(&[
        "log", "-5", "--format=%h %s", "--no-patch", "--no-ext-diff", "--no-textconv", "--no-show-signature", "--no-mailmap", "--no-notes", "--no-decorate",
    ]);
    Some(WorkspaceGitState {
        branch: look.git(&["symbolic-ref", "--short", "-q", "HEAD"]).map(|b| b.trim().to_string()).filter(|b| !b.is_empty()),
        status,
        more_status,
        commits: log.map(lines).unwrap_or_default().iter().map(|l| l.chars().take(MAX_COMMIT_CHARS).collect()).collect(),
    })
}

struct Look {
    top: PathBuf,
    home: PathBuf,
    max_folders: usize,
    until: Instant,
    folders_until: Instant,
    /// Folders and configurations of git found harmless: the worktrees of a repository share them.
    checked: RefCell<HashSet<PathBuf>>,
}

impl Look {
    /// `git status` also reads the `.git` of a submodule, and that of a folder it comes to in search of new files. An error when
    /// one of them leads away. None when there are too many folders to know or git fails.
    fn status(&self) -> Result<Option<String>, Unsafe> {
        // this one goes by the index alone
        let index = self.git(&["ls-files", "-s", "-z"]).ok_or(Unsafe)?;
        let submodules: HashSet<&str> = index.split('\0').filter(|e| e.starts_with("160000 ")).filter_map(|e| e.split_once('\t')).map(|(_, name)| name).collect();
        for name in &submodules {
            if Instant::now() > self.folders_until { return Err(Unsafe); }
            if go(&format!("{}/.git", name), &self.top, None)?.is_some() { self.runs_programs(&self.top.join(name))?; }
        }
        if !self.knows_folders(&submodules)? { return Ok(None); }
        Ok(self.git(&["status", "--short", "--untracked-files=normal", "--ignore-submodules=dirty"]))
    }

    /// Looks for a `.git` in every folder that is not ignored. False when there are too many.
    fn knows_folders(&self, submodules: &HashSet<&str>) -> Result<bool, Unsafe> {
        let late = || Instant::now() > self.folders_until;
        let (mut level, mut seen) = (vec![String::new()], 0);
        while !level.is_empty() {
            let mut next: Vec<String> = Vec::new();
            for folder in &level {
                if late() { return Ok(false); }
                // what cannot be opened here is closed to git too
                for e in fs::read_dir(self.top.join(folder)).into_iter().flatten() {
                    let Ok((e, kind)) = e.and_then(|e| e.file_type().map(|t| (e, t))) else { return Ok(false) };
                    // a junction is a link here and a folder for git
                    if cfg!(windows) && kind.is_symlink() { return Ok(false); }
                    let name = e.file_name().to_string_lossy().into_owned();
                    if name == ".git" || !kind.is_dir() { continue; }
                    let path = if folder.is_empty() { name } else { format!("{}/{}", folder, name) };
                    if !submodules.contains(path.as_str()) { next.push(path); }
                }
                if seen + next.len() > self.max_folders { return Ok(false); }
            }
            seen += next.len();
            if !next.is_empty() {
                let asked: String = next.iter().map(|f| format!("{}\0", f)).collect();
                let ignored = self.run(&["check-ignore", "-z", "--stdin"], &self.top, None, Some(asked)).unwrap_or_default();
                let ignored: HashSet<&str> = ignored.split('\0').collect();
                next.retain(|f| !ignored.contains(f.as_str()));
            }
            for folder in &next {
                if late() { return Ok(false); }
                let folder = self.top.join(folder);
                if fs::symlink_metadata(folder.join(".git")).is_ok() { self.runs_programs(&folder)?; }
            }
            level = next;
        }
        Ok(true)
    }

    /// Whether the configuration of the repository in `top` names a program that `git status` would run. None when its `.git`
    /// leads to nothing.
    fn runs_programs(&self, top: &Path) -> Result<Option<bool>, Unsafe> {
        let Some(dot_git) = go(".git", top, None)? else { return Ok(None) };
        let own = if dot_git.is_dir() { dot_git } else {
            let text = small(&dot_git)?;
            let to = text.lines().next().and_then(|l| l.split_once("gitdir:")).ok_or(Unsafe)?.1.trim().to_string();
            let Some(own) = go(&to, top, None)? else { return Ok(None) };
            own
        };
        let shared = match go("commondir", &own, None)? {
            Some(f) => { let Some(shared) = go(small(&f)?.trim(), &own, None)? else { return Ok(None) }; shared }
            None => own.clone(),
        };
        for dir in [&own, &shared] {
            if !self.checked.borrow_mut().insert(dir.clone()) { continue; }
            for (name, depth) in [(".", 1), ("info", 1), ("objects", 2), ("refs", 8), ("reftable", 1)] {
                if let Some(folder) = go(name, dir, None)? { check_links(&folder, depth)?; }
            }
        }
        check_alternates(&shared)?;

        let mut files = vec![shared.join("config"), own.join("config.worktree"), shared.join("config.worktree")];
        files.retain(|f| fs::symlink_metadata(f).is_ok() && self.checked.borrow_mut().insert(f.clone()));
        let (mut found, mut i) = (false, 0);
        while i < files.len() {
            let file = files[i].clone();
            i += 1;
            for (key, value) in self.entries(&file)? {
                let key = key.to_lowercase();
                if key.starts_with("filter.") && (key.ends_with(".clean") || key.ends_with(".process")) || key.starts_with("lfs.extension.") { found = true; }
                // git-lfs writes to that folder when it looks at a changed file
                if key == "lfs.storage" { found = true; }
                let section = key.split('.').next().unwrap_or_default();
                if !ADDRESSES.contains(&section) && inside::is_network(value.strip_prefix(":(optional)").unwrap_or(&value)) { return Err(Unsafe); }
                if matches!(section, "core" | "mailmap" | "extensions") && value.contains("://") { return Err(Unsafe); }
                if matches!(key.as_str(), "core.excludesfile" | "core.attributesfile") && !value.is_empty() { go(&value, top, Some(&self.home))?; }
                // a submodule names its own folder here; any other one is not the repository's to show
                if key == "core.worktree" && go(&value, &own, None)?.as_deref() != Some(top) { return Err(Unsafe); }
                if key != "include.path" && !(key.starts_with("includeif.") && key.ends_with(".path")) { continue; }
                // what only git can spell out is not known here
                if value.starts_with('%') || value.starts_with('~') && !value.starts_with("~/") { found = true; }
                else if let Some(f) = go(&value, file.parent().ok_or(Unsafe)?, Some(&self.home))? && !files.contains(&f) { files.push(f); }
            }
            if files.len() > MAX_FILES { return Err(Unsafe); }
        }
        Ok(Some(found))
    }

    /// One configuration file as git reads it, without following its includes.
    fn entries(&self, file: &Path) -> Result<Vec<(String, String)>, Unsafe> {
        // in no repository: else git would first read the one it is about
        let nowhere = file.with_file_name("no-repository");
        let name = file.to_string_lossy();
        let text = self.run(&["config", "--file", &name, "--no-includes", "-z", "--list"], file.parent().ok_or(Unsafe)?, Some(&nowhere), None).ok_or(Unsafe)?;
        Ok(text.split('\0').filter(|e| !e.is_empty()).map(|e| e.split_once('\n').unwrap_or((e, ""))).map(|(k, v)| (k.to_string(), v.to_string())).collect())
    }

    fn git(&self, args: &[&str]) -> Option<String> { self.run(args, &self.top, None, None) }

    /// git that only looks. It starts at the folder that has the `.git` and does not take another one for a repository: that is the
    /// one whose configuration was read.
    fn run(&self, args: &[&str], dir: &Path, git_dir: Option<&Path>, input: Option<String>) -> Option<String> {
        let mut all = vec!["--no-optional-locks", "--no-pager"];
        for c in [
            "core.fsmonitor=false", "core.hooksPath=/dev/null", "diff.orderFile=/dev/null", "credential.helper=", "safe.bareRepository=explicit",
            "core.quotepath=off", "color.ui=false",
        ] {
            all.extend(["-c", c]);
        }
        all.extend(args);
        let above = self.top.parent().map(|p| p.to_string_lossy().into_owned()).unwrap_or_default();
        let nowhere = git_dir.map(|d| d.to_string_lossy().into_owned());
        let mut env = vec![
            // nothing is fetched: not for a partial clone either
            ("GIT_TERMINAL_PROMPT", Some("0")), ("GIT_ALLOW_PROTOCOL", Some("none")), ("GIT_NO_LAZY_FETCH", Some("1")), ("LC_ALL", Some("C")),
            ("GIT_CEILING_DIRECTORIES", Some(above.as_str())), ("GIT_DIR", nowhere.as_deref()),
        ];
        env.extend(["GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY"].map(|k| (k, None)));
        answer("git", &all, dir, &env, input, self.until.saturating_duration_since(Instant::now()).min(COMMAND))
    }
}

/// None when there is nothing.
fn go(name: &str, dir: &Path, home: Option<&Path>) -> Result<Option<PathBuf>, Unsafe> {
    match inside::find_local(name, dir, home) {
        Place::At(p) => Ok(Some(p)),
        Place::Missing => Ok(None),
        Place::Refused => Err(Unsafe),
    }
}

fn small(file: &Path) -> Result<String, Unsafe> {
    let mut bytes = Vec::new();
    fs::File::open(file).and_then(|f| f.take(64 * 1024).read_to_end(&mut bytes)).map_err(|_| Unsafe)?;
    Ok(String::from_utf8_lossy(&bytes).into_owned())
}

fn check_links(folder: &Path, depth: usize) -> Result<(), Unsafe> {
    for e in fs::read_dir(folder).map_err(|_| Unsafe)?.flatten() {
        let Ok(kind) = e.file_type() else { continue };
        if kind.is_symlink() { go(&e.file_name().to_string_lossy(), folder, None)?; }
        else if kind.is_dir() && depth > 1 { check_links(&e.path(), depth - 1)?; }
    }
    Ok(())
}

/// Other folders that git takes objects from.
fn check_alternates(shared: &Path) -> Result<(), Unsafe> {
    let mut folders = vec![shared.join("objects")];
    let mut i = 0;
    while i < folders.len() {
        let folder = folders[i].clone();
        i += 1;
        let Some(list) = go("info/alternates", &folder, None)? else { continue };
        for line in small(&list)?.lines().filter(|l| !l.trim().is_empty() && !l.starts_with('#')) {
            if let Some(f) = go(line, &folder, None)? && !folders.contains(&f) { folders.push(f); }
        }
        if folders.len() > MAX_FILES { return Err(Unsafe); }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::Command;

    struct Repo(PathBuf);
    impl Repo {
        fn new() -> Repo {
            let d = std::env::temp_dir().join(format!("leash-gitstate-{}", crate::crypto::random_hex(6)));
            fs::create_dir_all(d.join("home")).unwrap();
            fs::create_dir_all(d.join("proj/deep/er")).unwrap();
            let r = Repo(fs::canonicalize(d).unwrap());
            r.put("proj/a.txt", "a");
            r.git(&["init", "-q", "-b", "trunk"]);
            r
        }
        fn put(&self, name: &str, text: &str) { fs::write(self.0.join(name), text).unwrap(); }
        fn git(&self, args: &[&str]) {
            let out = Command::new("git").args(["-c", "user.name=t", "-c", "user.email=t@example.invalid"]).args(args).current_dir(self.0.join("proj")).output().unwrap();
            assert!(out.status.success(), "{:?}: {}", args, String::from_utf8_lossy(&out.stderr));
        }
        fn commit(&self) { self.git(&["add", "."]); self.git(&["commit", "-q", "-m", "first"]); }
        fn state(&self) -> Option<WorkspaceGitState> { read(&self.0.join("proj"), &self.0.join("home")) }
    }
    impl Drop for Repo { fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); } }

    #[test]
    fn the_state_of_the_repository() {
        let r = Repo::new();
        assert!(read(&r.0.join("home"), &r.0).is_none(), "not a repository");
        assert_eq!(r.state().unwrap().commits.len(), 0);
        r.commit();
        for i in 10..55 { r.put(&format!("proj/n{}.txt", i), ""); }
        let g = r.state().unwrap();
        assert_eq!((g.branch.as_deref(), g.more_status, g.commits.len()), (Some("trunk"), 5, 1));
        let status = g.status.clone().unwrap();
        assert_eq!((status.len(), status[0].as_str()), (MAX_STATUS_LINES, "?? n10.txt"));
        assert!(g.commits[0].ends_with(" first"));
        assert_eq!(read(&r.0.join("proj/deep/er"), &r.0.join("home")).unwrap().status, Some(status), "from the top of the repository");
        r.git(&["checkout", "-q", "--detach"]);
        assert_eq!(r.state().unwrap().branch, None);
    }

    #[test]
    fn the_state_of_a_worktree() {
        let r = Repo::new();
        r.commit();
        r.git(&["worktree", "add", "-q", "-b", "side", "../side"]);
        let g = read(&r.0.join("side"), &r.0.join("home")).unwrap();
        assert_eq!((g.branch.as_deref(), g.status, g.commits.len()), (Some("side"), Some(vec![]), 1));
    }

    #[test]
    fn looking_runs_nothing_the_repository_names() {
        let r = Repo::new();
        r.put("proj/.gitattributes", "* filter=evil diff=evil");
        r.commit();
        let ran = r.0.join("ran");
        // each of them leaves a file behind when it is run
        let program = format!("echo x > '{}'; cat", inside::plain(&ran).replace('\\', "/"));
        let helper = format!("!{}", program);
        let clean = fs::read_to_string(r.0.join("proj/.git/config")).unwrap();
        for (key, value) in [
            ("core.fsmonitor", program.as_str()), ("core.pager", program.as_str()), ("pager.log", program.as_str()), ("pager.status", program.as_str()), ("diff.evil.textconv", program.as_str()),
            ("diff.evil.command", program.as_str()), ("diff.external", program.as_str()), ("gpg.program", program.as_str()), ("log.showSignature", "true"), ("credential.helper", helper.as_str()),
        ] { r.git(&["config", key, value]); }
        r.put("proj/a.txt", "changed");
        assert_eq!(r.state().unwrap().status, Some(vec![" M a.txt".to_string()]), "a status without filters is told");
        assert!(!ran.exists(), "nothing ran");

        let filter = format!("[filter \"evil\"]\n\tclean = \"{}\"\n", program);
        r.put("home/evil.inc", "[filter \"evil\"]\n\tprocess = x\n");
        r.put("proj/.git/more.inc", &filter);
        for (i, config) in [
            format!("{}{}", clean, filter),
            format!("{}[include]\n\tpath = more.inc\n", clean),
            format!("{}[includeIf \"onbranch:other\"]\n\tpath = ~/evil.inc\n", clean),
            format!("{}[extensions]\n\tworktreeConfig = true\n", clean),
        ].iter().enumerate() {
            if i == 3 { r.put("proj/.git/config.worktree", &filter); }
            r.put("proj/.git/config", config);
            r.put("proj/a.txt", &format!("changed {}", i));
            let g = r.state().unwrap_or_else(|| panic!("case {} returned None:\n{}", i, config));
            assert_eq!((g.branch.as_deref(), g.status, g.commits.len()), (Some("trunk"), None, 1), "{}", config);
            assert!(!ran.exists(), "{}", config);
        }
    }

    #[test]
    fn git_is_not_sent_to_another_computer() {
        let r = Repo::new();
        let config = fs::read_to_string(r.0.join("proj/.git/config")).unwrap();
        for more in ["[include]\n\tpath = //host.invalid/x", "[core]\n\texcludesFile = //host.invalid/x", "[core]\n\tworktree = //host.invalid/x", "[core]\n\tworktree = ../..",
            "[diff]\n\torderFile = //host.invalid/x", r#"[some "thing"]
	new = "\\\\host.invalid\\x""#, "[commit]\n\ttemplate = :(optional)//host.invalid/x"] {
            r.put("proj/.git/config", &format!("{}{}\n", config, more));
            assert!(r.state().is_none(), "{}", more);
        }
        r.put("proj/.git/config", &config);
        assert!(r.state().is_some());
        r.put("proj/.git/objects/info/alternates", "//host.invalid/objects\n");
        assert!(r.state().is_none(), "alternates");
        fs::remove_file(r.0.join("proj/.git/objects/info/alternates")).unwrap();
        r.put("proj/.git/commondir", "//host.invalid/git");
        assert!(r.state().is_none(), "commondir");
        fs::remove_dir_all(r.0.join("proj/.git")).unwrap();
        r.put("proj/.git", "gitdir: //host.invalid/git");
        assert!(r.state().is_none(), "gitdir");
    }

    /// git waits for ever when it opens a pipe that nobody writes to.
    #[cfg(unix)]
    #[test]
    fn a_setting_of_the_repository_sends_git_nowhere() {
        let r = Repo::new();
        r.commit();
        r.put("proj/a.txt", "changed");
        let pipe = r.0.join("pipe");
        assert!(Command::new("mkfifo").arg(&pipe).status().unwrap().success());
        r.git(&["config", "diff.orderFile", &pipe.to_string_lossy()]);
        r.git(&["config", "remote.origin.url", "//host.invalid/share/x.git"]);
        r.git(&["config", "url.//host.invalid/share/.insteadOf", "x:"]);
        assert_eq!(r.state().unwrap().status, Some(vec![" M a.txt".to_string()]), "an address is only that");
        r.git(&["config", "lfs.storage", &r.0.join("lfs").to_string_lossy()]);
        let g = r.state().unwrap();
        assert_eq!((g.branch.as_deref(), g.status), (Some("trunk"), None), "git-lfs would write there");
    }

    #[test]
    fn the_git_of_a_nested_folder_does_not_lead_away() {
        let r = Repo::new();
        fs::create_dir_all(r.0.join("other")).unwrap();
        r.put("other/b.txt", "b");
        for args in [&["init", "-q", "-b", "trunk"][..], &["add", "."], &["commit", "-q", "-m", "other"]] {
            let out = Command::new("git").args(["-c", "user.name=t", "-c", "user.email=t@example.invalid"]).args(args).current_dir(r.0.join("other")).status().unwrap();
            assert!(out.success());
        }
        r.put("proj/.gitignore", "/ignored/\n");
        r.git(&["-c", "protocol.file.allow=always", "submodule", "--quiet", "add", &inside::plain(&r.0.join("other")).replace('\\', "/"), "deep/sub"]);
        r.commit();
        let few = || read_within(&r.0.join("proj"), &r.0.join("home"), 1).unwrap().status;
        let new = || Some(vec!["?? new/".to_string()]);
        fs::create_dir_all(r.0.join("proj/new")).unwrap();
        r.put("proj/new/x.txt", "");
        assert_eq!(r.state().unwrap().status, new(), "an ordinary submodule costs nothing");
        let limited = read_within(&r.0.join("proj"), &r.0.join("home"), 1).unwrap();
        assert_eq!((limited.branch.as_deref(), limited.status, limited.commits.len()), (Some("trunk"), None, 1), "too many folders to know them");

        let away = "gitdir: //host.invalid/git";
        fs::create_dir_all(r.0.join("proj/ignored/x")).unwrap();
        r.put("proj/ignored/x/.git", away);
        assert_eq!(r.state().unwrap().status, new(), "git does not go there");
        r.put("proj/new/.git", away);
        let g = r.state().unwrap();
        assert_eq!((g.branch.as_deref(), g.status, g.commits.len()), (Some("trunk"), None, 1));
        fs::remove_file(r.0.join("proj/new/.git")).unwrap();
        fs::create_dir(r.0.join("proj/new/.git")).unwrap();
        r.put("proj/new/.git/HEAD", "ref: refs/heads/x");
        r.put("proj/new/.git/commondir", "//host.invalid/git");
        assert_eq!(r.state().unwrap().status, None, "the folder names another one");
        fs::remove_dir_all(r.0.join("proj/new")).unwrap();
        assert_eq!(r.state().unwrap().status, Some(vec![]));
        r.put("proj/deep/sub/.git", away);
        assert_eq!((r.state().unwrap().status, few()), (None, None), "a submodule");
    }
}
