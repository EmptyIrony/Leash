//! The state of a repository, read without running anything the repository names. A clone brings no `.git` along, but a folder
//! that was copied or unpacked does, and an agent can write to it. The same as DesktopLocalGitState.kt.

use super::context::output;
use super::inside::{self, Place};
use crate::protocol::WorkspaceGitState;
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

const MAX_STATUS_LINES: usize = 40;
const MAX_COMMIT_CHARS: usize = 200;
const MAX_FILES: usize = 20;
const COMMAND: Duration = Duration::from_secs(4);
const ALL: Duration = Duration::from_secs(9);

/// The repository's files lead somewhere git must not be sent.
struct Unsafe;

/// None outside of a repository, and where even git's own files lead to another computer.
pub(super) fn read(root: &Path, home: &Path) -> Option<WorkspaceGitState> {
    // without links in it: git's pointers are followed from here by hand
    let top = root.ancestors().find(|d| fs::symlink_metadata(d.join(".git")).is_ok())?;
    let top = PathBuf::from(inside::plain(&fs::canonicalize(top).ok()?));
    let look = Look { top, home: PathBuf::from(inside::plain(home)), until: Instant::now() + ALL };
    let runs_programs = look.runs_programs().ok()?;
    let lines = |s: String| s.lines().filter(|l| !l.trim().is_empty()).map(String::from).collect::<Vec<_>>();
    let mut status = if runs_programs { None } else { look.git(&["status", "--short", "--untracked-files=normal", "--ignore-submodules=dirty"]).map(lines) };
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

struct Look { top: PathBuf, home: PathBuf, until: Instant }

impl Look {
    /// Whether the repository's own configuration names a program that `git status` would run.
    fn runs_programs(&self) -> Result<bool, Unsafe> {
        let dot_git = go(".git", &self.top, None)?.ok_or(Unsafe)?;
        let own = if dot_git.is_dir() { dot_git } else {
            let text = small(&dot_git)?;
            let to = text.lines().next().and_then(|l| l.split_once("gitdir:")).ok_or(Unsafe)?.1.trim().to_string();
            go(&to, &self.top, None)?.ok_or(Unsafe)?
        };
        let shared = match go("commondir", &own, None)? {
            Some(f) => go(small(&f)?.trim(), &own, None)?.ok_or(Unsafe)?,
            None => own.clone(),
        };
        for dir in [&own, &shared] {
            for (name, depth) in [(".", 1), ("info", 1), ("objects", 2), ("refs", 8), ("reftable", 1)] {
                if let Some(folder) = go(name, dir, None)? { check_links(&folder, depth)?; }
            }
        }
        check_alternates(&shared)?;

        let mut files = vec![shared.join("config"), own.join("config.worktree"), shared.join("config.worktree")];
        files.retain(|f| fs::symlink_metadata(f).is_ok());
        let (mut found, mut i) = (false, 0);
        while i < files.len() {
            let file = files[i].clone();
            i += 1;
            for (key, value) in self.entries(&file)? {
                let key = key.to_lowercase();
                if key.starts_with("filter.") && (key.ends_with(".clean") || key.ends_with(".process")) || key.starts_with("lfs.extension.") { found = true; }
                if ["core.", "mailmap.", "extensions."].iter().any(|s| key.starts_with(s)) && (inside::is_network(&value) || value.contains("://")) { return Err(Unsafe); }
                if matches!(key.as_str(), "core.excludesfile" | "core.attributesfile") && !value.is_empty() { go(&value, &self.top, Some(&self.home))?; }
                // a submodule names its own folder here; any other one is not the repository's to show
                if key == "core.worktree" && go(&value, &own, None)?.as_deref() != Some(&*self.top) { return Err(Unsafe); }
                if key != "include.path" && !(key.starts_with("includeif.") && key.ends_with(".path")) { continue; }
                // what only git can spell out is not known here
                if value.starts_with('%') || value.starts_with('~') && !value.starts_with("~/") { found = true; }
                else if let Some(f) = go(&value, file.parent().ok_or(Unsafe)?, Some(&self.home))? && !files.contains(&f) { files.push(f); }
            }
            if files.len() > MAX_FILES { return Err(Unsafe); }
        }
        Ok(found)
    }

    /// One configuration file as git reads it, without following its includes.
    fn entries(&self, file: &Path) -> Result<Vec<(String, String)>, Unsafe> {
        // in no repository: else git would first read the one it is about
        let nowhere = file.with_file_name("no-repository");
        let name = file.to_string_lossy();
        let text = self.run(&["config", "--file", &name, "--no-includes", "-z", "--list"], file.parent().ok_or(Unsafe)?, Some(&nowhere)).ok_or(Unsafe)?;
        Ok(text.split('\0').filter(|e| !e.is_empty()).map(|e| e.split_once('\n').unwrap_or((e, ""))).map(|(k, v)| (k.to_string(), v.to_string())).collect())
    }

    fn git(&self, args: &[&str]) -> Option<String> { self.run(args, &self.top, None) }

    /// git that only looks. It starts at the folder that has the `.git` and does not take another one for a repository: that is the
    /// one whose configuration was read.
    fn run(&self, args: &[&str], dir: &Path, git_dir: Option<&Path>) -> Option<String> {
        let mut all = vec!["--no-optional-locks", "--no-pager"];
        for c in ["core.fsmonitor=false", "core.hooksPath=/dev/null", "credential.helper=", "safe.bareRepository=explicit", "core.quotepath=off", "color.ui=false"] {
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
        output("git", &all, dir, &env, self.until.saturating_duration_since(Instant::now()).min(COMMAND))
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
        for more in ["[include]\n\tpath = //host.invalid/x", "[core]\n\texcludesFile = //host.invalid/x", "[core]\n\tworktree = //host.invalid/x", "[core]\n\tworktree = ../.."] {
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
}
