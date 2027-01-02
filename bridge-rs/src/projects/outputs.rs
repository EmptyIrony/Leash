//! What a task produced, read off its turns: the files its tools changed (the bridge's notes on tools, hub/toolnotes.rs)
//! and its commits. The coordinator records others beside them.

use super::state::{ProjRec, TaskRec, Tree, MAX_OUTPUTS};
use super::{Projects, St};
use crate::handoff::words::{basename, clip_str};
use crate::handoff::{same_computer, Places};
use crate::hub::util::{extract_tool_text, is_tool, subagent_of};
use crate::hub::Hub;
use crate::json::Value;
use crate::platform::{self, Platform};
use crate::protocol::*;
use crate::rt;
use std::collections::HashMap;
use std::path::Path;

/// Something a turn made: a change to a file (by so many more lines), a commit.
#[derive(Clone, Debug, PartialEq)]
pub enum Made { File { path: String, adds: i64, dels: i64, created: bool }, Commit { hash: String, subject: String } }

/// Where a task's file edits count toward totals: the project's folder and the task's own worktree (on each computer
/// the task worked on), excluding other tasks' worktrees. Files outside stay in `outputs` but add nothing to stats.
#[derive(Clone, Debug, Default)]
pub struct FileScope { places: Vec<PlaceScope> }

#[derive(Clone, Debug)]
struct PlaceScope {
    plat: Platform,
    /// True only where the files are on the bridge's own computer (safe to resolve symlinks on local disk).
    local: bool,
    home: Option<String>,
    /// Folder relative paths resolve against.
    base: Option<String>,
    allowed: Vec<String>,
    excluded: Vec<String>,
}

fn looks_windows(s: &str) -> bool {
    let b = s.as_bytes();
    (b.len() >= 2 && b[0].is_ascii_alphabetic() && b[1] == b':')
        || (b.len() >= 3 && matches!(b[0], b'/' | b'\\') && b[1].is_ascii_alphabetic() && b[2] == b':')
        || s.starts_with("\\\\")
}

fn is_unc(s: &str) -> bool {
    let Some(rest) = s.strip_prefix("\\\\") else { return false };
    let mut parts = rest.split(['/', '\\']);
    matches!((parts.next(), parts.next()), (Some(a), Some(b)) if !a.is_empty() && !b.is_empty())
}

fn has_win_abs_root(s: &str) -> bool {
    let b = s.as_bytes();
    (b.len() >= 3 && b[0].is_ascii_alphabetic() && b[1] == b':' && matches!(b[2], b'/' | b'\\')) || is_unc(s)
}

fn is_abs_for(s: &str, plat: Platform) -> bool {
    if plat.is_win() { has_win_abs_root(s) } else { s.starts_with('/') && !looks_windows(s) }
}

fn normalize_input(s: &str, home: Option<&str>, plat: Platform) -> String {
    let mut s = strip_win_verbatim(&platform::path_from_file_uri(s, plat), plat);
    if plat.is_win() {
        let t = s.trim_start_matches(['/', '\\']);
        if t.len() >= 2 && t.as_bytes()[1] == b':' && t.as_bytes()[0].is_ascii_alphabetic() && t.len() != s.len() {
            s = t.to_string();
        }
    }
    if let Some(h) = home.filter(|h| !h.is_empty()) { s = platform::expand_home(&s, h, plat); }
    s
}

fn strip_win_verbatim(s: &str, plat: Platform) -> String {
    if !plat.is_win() { return s.to_string(); }
    if s.get(..8).is_some_and(|h| h.eq_ignore_ascii_case(r"\\?\unc\")) { format!(r"\\{}", &s[8..]) }
    else if let Some(rest) = s.strip_prefix(r"\\?\") { rest.to_string() }
    else { s.to_string() }
}

/// Resolves symlinks on the local machine; if the leaf (or removed worktree) does not exist, resolves its longest
/// existing ancestor so symlinks like /tmp -> /private/tmp still match.
fn canonicalize_local(abs: &str, plat: Platform) -> String {
    if let Ok(c) = std::fs::canonicalize(abs) { return strip_win_verbatim(&c.to_string_lossy(), plat); }
    let norm = platform::resolve(plat, &[abs]);
    if norm != abs {
        if let Ok(c) = std::fs::canonicalize(&norm) { return strip_win_verbatim(&c.to_string_lossy(), plat); }
    }
    let mut cur = Path::new(&norm);
    let mut tail = Vec::new();
    while let Some(name) = cur.file_name() {
        let Some(parent) = cur.parent() else { break };
        tail.push(name);
        cur = parent;
        if let Ok(mut base) = std::fs::canonicalize(cur) {
            for part in tail.into_iter().rev() { base.push(part); }
            return strip_win_verbatim(&base.to_string_lossy(), plat);
        }
    }
    norm
}

fn resolve_abs(abs: &str, plat: Platform, local: bool) -> String {
    if local && plat == Platform::current() { canonicalize_local(abs, plat) } else { platform::resolve(plat, &[abs]) }
}

fn resolve_root(raw: &str, home: Option<&str>, plat: Platform, local: bool) -> Option<String> {
    if raw.is_empty() { return None; }
    let s = normalize_input(raw, home, plat);
    if !is_abs_for(&s, plat) { return None; }
    Some(resolve_abs(&s, plat, local))
}

fn is_within(root: &str, candidate: &str, plat: Platform) -> bool {
    if !is_abs_for(root, plat) || !is_abs_for(candidate, plat) { return false; }
    let rel = platform::relative(plat, root, candidate);
    let up = if plat.is_win() { "..\\" } else { "../" };
    rel != ".." && !rel.starts_with(up) && !platform::is_absolute(plat, &rel)
}

fn project_dir_from_tree(tr: &Tree, w: Option<&ProjectWorktree>, plat: Platform) -> String {
    if let Some(w) = w {
        if is_abs_for(&w.path, plat) && is_abs_for(&tr.cwd, plat) && is_within(&w.path, &tr.cwd, plat) {
            let rel = platform::relative(plat, &w.path, &tr.cwd);
            if !rel.is_empty() { return platform::join(plat, &[&tr.root, &rel]); }
        }
    }
    tr.root.clone()
}

fn push_unique(list: &mut Vec<String>, item: String) {
    if !list.contains(&item) { list.push(item); }
}

impl PlaceScope {
    fn for_agent(
        hubs: &HashMap<String, Hub>, places: &Places, all_projects: &[ProjRec], p: &ProjRec, t: &TaskRec, agent: &str,
    ) -> PlaceScope {
        let hub = hubs.get(agent);
        let peer_ws = p.workspace.is_some();
        let my_peer = p.workspace.as_ref().map(|w| w.peer_id.as_str());
        // a task with a binding of its own works on this computer, whichever agent has it (own.rs)
        let bound = !peer_ws && t.workspace.is_some() && t.task.agent == agent;
        let local = !peer_ws && (bound || hub.is_some_and(|h| !h.remote));
        // such a project's own agent is one of this computer's
        let home_of = if bound { hubs.get(&p.agent) } else { hub };
        let home = if peer_ws { None } else { home_of.map(|h| h.home.clone()).filter(|h| !h.is_empty()) };
        let same_host = |other: &str| peer_ws || other == agent || (local && hubs.get(other).is_some_and(|h| !h.remote));
        // the app's worktrees are on its computer, whichever agent they were made for
        let tree_here = |tr: &Tree| peer_ws || if tr.peer_id.is_some() { local } else { same_host(&tr.agent) };

        let mut raw_allowed = Vec::new();
        let mut raw_base: Option<String> = None;
        if same_host(&t.task.agent) && !t.cwd.is_empty() {
            raw_base = Some(t.cwd.clone());
            raw_allowed.push(t.cwd.clone());
        }
        let proj_dir = if same_host(&p.agent) {
            Some(p.cwd.clone()).filter(|s| !s.is_empty())
        } else {
            places.find(hubs, &p.agent, &p.cwd, agent).filter(|s| !s.is_empty())
        };
        if let Some(d) = &proj_dir {
            if raw_base.is_none() { raw_base = Some(d.clone()); }
            raw_allowed.push(d.clone());
        }
        let own_tree_here = match &t.tree { Some(tr) => tree_here(tr), None => t.task.worktree.is_some() && same_host(&t.task.agent) };
        if own_tree_here {
            if let Some(w) = &t.task.worktree {
                if !w.path.is_empty() {
                    if raw_base.is_none() { raw_base = Some(w.path.clone()); }
                    raw_allowed.push(w.path.clone());
                }
            }
            if let Some(tr) = &t.tree {
                if !tr.cwd.is_empty() {
                    if raw_base.is_none() { raw_base = Some(tr.cwd.clone()); }
                    raw_allowed.push(tr.cwd.clone());
                }
            }
        }

        let has_win = raw_allowed.iter().any(|s| looks_windows(s)) || home.as_deref().is_some_and(looks_windows);
        let has_posix = raw_allowed.iter().any(|s| s.starts_with('/') && !looks_windows(s))
            || home.as_deref().is_some_and(|h| h.starts_with('/') && !looks_windows(h));
        let plat = if has_win {
            Platform::Win32
        } else if has_posix {
            Platform::Posix
        } else if local {
            Platform::current()
        } else {
            Platform::Posix
        };

        if own_tree_here {
            if let Some(tr) = &t.tree {
                let d = project_dir_from_tree(tr, t.task.worktree.as_ref(), plat);
                if !d.is_empty() { raw_allowed.push(d); }
            }
        }

        let mut allowed = Vec::new();
        for r in &raw_allowed {
            if let Some(a) = resolve_root(r, home.as_deref(), plat, local) { push_unique(&mut allowed, a); }
        }
        let base = raw_base.as_deref().and_then(|b| resolve_root(b, home.as_deref(), plat, local));

        let mut excluded = Vec::new();
        for proj in all_projects {
            if proj.workspace.as_ref().map(|w| w.peer_id.as_str()) != my_peer { continue; }
            for other in &proj.tasks {
                if proj.id == p.id && other.id() == t.id() { continue; }
                let here = match &other.tree { Some(tr) => tree_here(tr), None => same_host(&other.task.agent) || (local && other.workspace.is_some()) };
                if !here { continue; }
                if let Some(w) = &other.task.worktree {
                    if let Some(a) = resolve_root(&w.path, home.as_deref(), plat, local) { push_unique(&mut excluded, a); }
                }
                if let Some(tr) = &other.tree {
                    if let Some(a) = resolve_root(&tr.cwd, home.as_deref(), plat, local) { push_unique(&mut excluded, a); }
                }
            }
        }
        // Any Leash worktree under <home>/.leash/worktrees that is not this task's own worktree does not count.
        if let Some(h) = &home {
            let wt_root = platform::join(plat, &[h, ".leash", "worktrees"]);
            if let Some(a) = resolve_root(&wt_root, home.as_deref(), plat, local) { push_unique(&mut excluded, a); }
        }

        PlaceScope { plat, local, home, base, allowed, excluded }
    }

    fn contains(&self, raw: &str, allow_relative: bool) -> bool {
        let Some(candidate) = self.resolve_candidate(raw, allow_relative) else { return false };
        let matched: Vec<&str> = self.allowed.iter().map(String::as_str).filter(|r| is_within(r, &candidate, self.plat)).collect();
        if matched.is_empty() { return false; }
        for excl in &self.excluded {
            if is_within(excl, &candidate, self.plat) && !matched.iter().any(|allow| is_within(excl, allow, self.plat)) {
                return false;
            }
        }
        true
    }

    fn resolve_candidate(&self, raw: &str, allow_relative: bool) -> Option<String> {
        if raw.is_empty() { return None; }
        let p = normalize_input(raw, self.home.as_deref(), self.plat);
        let abs = if is_abs_for(&p, self.plat) {
            p
        } else {
            if looks_windows(&p) || p.starts_with('/') || (self.plat.is_win() && p.starts_with('\\')) { return None; }
            if !allow_relative { return None; }
            let base = self.base.as_deref()?;
            format!("{}{}{}", base.trim_end_matches(['/', '\\']), self.plat.sep(), p)
        };
        Some(resolve_abs(&abs, self.plat, self.local))
    }
}

impl FileScope {
    /// `all_agents`: false for a live turn (only the active agent's computer); true when reconciling saved tasks across
    /// all agents the task has ever worked on.
    pub fn for_task(
        hubs: &HashMap<String, Hub>, places: &Places, all_projects: &[ProjRec], p: &ProjRec, t: &TaskRec, all_agents: bool,
    ) -> FileScope {
        let mut agents = vec![t.task.agent.clone()];
        if all_agents {
            for e in &t.task.earlier {
                if !agents.iter().any(|a| a == &e.agent || same_computer(hubs, a, &e.agent)) { agents.push(e.agent.clone()); }
            }
            if let Some(tr) = &t.tree {
                if !agents.iter().any(|a| a == &tr.agent || same_computer(hubs, a, &tr.agent)) { agents.push(tr.agent.clone()); }
            }
        }
        FileScope { places: agents.iter().map(|a| PlaceScope::for_agent(hubs, places, all_projects, p, t, a)).collect() }
    }

    pub fn contains(&self, raw: &str) -> bool {
        if raw.is_empty() { return false; }
        let is_rel = !raw.starts_with('/')
            && !raw.starts_with('\\')
            && !looks_windows(raw)
            && !raw.starts_with('~')
            && !raw.get(..7).is_some_and(|h| h.eq_ignore_ascii_case("file://"));
        if is_rel {
            return self.places.iter().find(|p| p.base.is_some()).is_some_and(|p| p.contains(raw, true));
        }
        self.places.iter().filter(|p| !p.local).any(|p| p.contains(raw, false))
            || self.places.iter().filter(|p| p.local).any(|p| p.contains(raw, false))
    }
}

#[derive(Clone, Debug, Default)]
struct Tool { kind: String, status: String, counted: Option<(i64, i64)>, committed: bool, text: String }

/// A turn's tool calls as far as they are needed for that.
#[derive(Clone, Debug, Default)]
pub struct Tools { calls: HashMap<String, Tool>, made: Vec<Made>, unseen: bool }

impl Tools {
    pub fn take(&mut self, u: &Value) {
        if !is_tool(u) { return; }
        let t = self.calls.entry(format!("{}\u{1}{}", subagent_of(u).to_json(), u.get("toolCallId").to_json())).or_default();
        if let Some(k) = u.get("kind").as_str() { t.kind = k.to_string(); }
        if let Some(s) = u.get("status").as_str() { t.status = s.to_string(); }
        let note = u.at(&["_meta", "leash", "tool"]);
        if t.kind == "execute" { if let Some(x) = extract_tool_text(u) { t.text = x; } }
        if matches!(t.status.as_str(), "failed" | "pending" | "in_progress") { return; }
        if matches!(t.kind.as_str(), "edit" | "delete" | "move") {
            if let Some(path) = note.get("editedPath").as_str().filter(|p| !p.is_empty()) {
                let n = |k: &str| note.get(k).as_u64().unwrap_or(0) as i64;
                let (adds, dels) = (n("adds"), n("dels"));
                // later updates of the same call may add to it
                let had = t.counted.replace((adds, dels));
                if had != Some((adds, dels)) {
                    let (a, d) = had.unwrap_or((0, 0));
                    self.made.push(Made::File { path: path.to_string(), adds: adds - a, dels: dels - d, created: had.is_none() && note.get("created").truthy() });
                }
            }
        }
        if note.get("commit").truthy() && !t.committed {
            let found = commits_in(&t.text);
            if !found.is_empty() {
                t.committed = true;
                self.made.extend(found.into_iter().map(|(hash, subject)| Made::Commit { hash, subject }));
            } else { self.unseen = true; }
        }
    }
    pub fn drain(&mut self) -> Vec<Made> { std::mem::take(&mut self.made) }
    /// It committed without saying what (git has to be asked).
    pub fn commit_unseen(&self) -> bool { self.unseen }
}

/// The commits git's own answer names: "[main 1a2b3c4] Subject", "[main (root-commit) 1a2b3c4] Subject".
pub fn commits_in(text: &str) -> Vec<(String, String)> {
    text.lines().filter_map(|l| {
        let (head, subject) = l.trim().strip_prefix('[')?.split_once("] ")?;
        let (before, hash) = head.rsplit_once(' ')?;
        let hex = hash.len() >= 7 && hash.len() <= 40 && hash.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b));
        (hex && !before.is_empty()).then(|| (hash.to_string(), clip_str(subject, 200)))
    }).collect()
}

fn output(kind: ProjectOutputKind, label: String, target: String) -> ProjectOutput {
    ProjectOutput { id: crate::crypto::random_hex(4), kind, label, target, at: rt::now_ms(), adds: None, dels: None, passed: None }
}

impl TaskRec {
    /// Newest first; the oldest go when there are too many.
    fn put_output(&mut self, o: ProjectOutput) {
        self.task.outputs.insert(0, o);
        self.task.outputs.truncate(MAX_OUTPUTS);
    }

    pub fn produced(&mut self, m: Made) { self.produced_with(m, true); }

    pub fn produced_in(&mut self, m: Made, scope: &FileScope) {
        let count = match &m { Made::File { path, .. } => scope.contains(path), Made::Commit { .. } => true };
        self.produced_with(m, count);
    }

    fn produced_with(&mut self, m: Made, count: bool) {
        match m {
            Made::File { path, adds, dels, created } => {
                let plus = |n: u64, by: i64| (n as i64 + by).max(0) as u64;
                if count {
                    let s = &mut self.task.stats;
                    s.adds = plus(s.adds, adds);
                    s.dels = plus(s.dels, dels);
                    if !self.paths.contains(&path) { s.files += 1; if self.paths.len() < 1000 { self.paths.push(path.clone()); } }
                }
                let known = self.task.outputs.iter().position(|o| matches!(o.kind, ProjectOutputKind::File | ProjectOutputKind::Doc) && o.target == path);
                let mut o = match known {
                    Some(i) => self.task.outputs.remove(i),
                    None => output(if created && path.to_lowercase().ends_with(".md") { ProjectOutputKind::Doc } else { ProjectOutputKind::File }, basename(&path), path),
                };
                o.at = rt::now_ms();
                o.adds = Some(plus(o.adds.unwrap_or(0), adds));
                o.dels = Some(plus(o.dels.unwrap_or(0), dels));
                self.put_output(o);
            }
            Made::Commit { hash, subject } => {
                // git's answer has it short, git itself in full: one commit
                let same = |a: &str| a.starts_with(&hash) || hash.starts_with(a);
                if let Some(o) = self.task.outputs.iter_mut().find(|o| o.kind == ProjectOutputKind::Commit && same(&o.target)) {
                    if hash.len() > o.target.len() { o.target = hash; }
                    return;
                }
                self.task.stats.commits += 1;
                self.put_output(output(ProjectOutputKind::Commit, if subject.is_empty() { hash.clone() } else { subject }, hash));
            }
        }
    }

    /// Recomputes file/line totals from recorded outputs so tasks persisted before project-scope filtering show right
    /// totals after a bridge restart. Outputs themselves are left untouched.
    pub fn reconcile_file_stats(&mut self, scope: &FileScope) -> bool {
        let is_edited = |o: &ProjectOutput| matches!(o.kind, ProjectOutputKind::File | ProjectOutputKind::Doc) && (o.adds.is_some() || o.dels.is_some());
        let all_tracked_in_outputs = self.paths.len() < 1000
            && self.paths.iter().all(|p| self.task.outputs.iter().any(|o| is_edited(o) && o.target == *p));
        let complete = (self.task.outputs.len() < MAX_OUTPUTS && self.paths.len() < 1000) || all_tracked_in_outputs;
        if complete {
            let (mut files, mut adds, mut dels) = (0u64, 0u64, 0u64);
            let mut paths = Vec::new();
            for o in &self.task.outputs {
                if is_edited(o) && scope.contains(&o.target) {
                    adds += o.adds.unwrap_or(0);
                    dels += o.dels.unwrap_or(0);
                    if !paths.contains(&o.target) { files += 1; paths.push(o.target.clone()); }
                }
            }
            let s = &mut self.task.stats;
            if s.files == files && s.adds == adds && s.dels == dels && self.paths.len() == paths.len() && self.paths.iter().all(|p| paths.contains(p)) {
                return false;
            }
            (s.files, s.adds, s.dels) = (files, adds, dels);
            self.paths = paths;
            return true;
        }
        // Outputs hit MAX_OUTPUTS and evicted older files: drop any out-of-project paths still in `paths` and
        // subtract the out-of-project outputs still present.
        let before = self.paths.len();
        self.paths.retain(|p| scope.contains(p));
        let dropped = (before - self.paths.len()) as u64;
        if dropped == 0 { return false; }
        let (mut drop_adds, mut drop_dels) = (0u64, 0u64);
        for o in &self.task.outputs {
            if is_edited(o) && !scope.contains(&o.target) {
                drop_adds += o.adds.unwrap_or(0);
                drop_dels += o.dels.unwrap_or(0);
            }
        }
        let s = &mut self.task.stats;
        s.files = s.files.saturating_sub(dropped);
        s.adds = s.adds.saturating_sub(drop_adds);
        s.dels = s.dels.saturating_sub(drop_dels);
        true
    }

    /// Something the coordinator (or the bridge itself) wants found again; the same one again is brought up to date.
    pub fn record(&mut self, kind: ProjectOutputKind, label: &str, target: &str, passed: Option<bool>) {
        match passed { Some(true) => self.task.stats.checks_passed += 1, Some(false) => self.task.stats.checks_failed += 1, None => {} }
        let known = self.task.outputs.iter().position(|o| o.kind == kind && o.target == target);
        let mut o = match known { Some(i) => self.task.outputs.remove(i), None => output(kind, String::new(), target.to_string()) };
        o.label = label.to_string();
        o.at = rt::now_ms();
        o.passed = passed;
        self.put_output(o);
    }
}

impl Projects {
    pub(super) fn reconcile_stats(&self, st: &mut St) -> bool {
        let scopes: Vec<Vec<FileScope>> = st.projects.iter().map(|p| {
            p.tasks.iter().map(|t| FileScope::for_task(&self.hubs, &self.places, &st.projects, p, t, true)).collect()
        }).collect();
        let mut changed = false;
        for (p, p_scopes) in st.projects.iter_mut().zip(scopes.into_iter()) {
            for (t, scope) in p.tasks.iter_mut().zip(p_scopes.into_iter()) {
                if t.reconcile_file_stats(&scope) { changed = true; }
            }
        }
        changed
    }
}
