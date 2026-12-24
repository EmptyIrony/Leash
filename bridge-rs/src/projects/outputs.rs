//! What a task produced, read off its turns: the files its tools changed (the bridge's notes on tools, hub/toolnotes.rs)
//! and its commits. The coordinator records others beside them.

use super::state::{TaskRec, MAX_OUTPUTS};
use crate::handoff::words::{basename, clip_str};
use crate::hub::util::{extract_tool_text, is_tool, subagent_of};
use crate::json::Value;
use crate::protocol::*;
use crate::rt;
use std::collections::HashMap;

/// Something a turn made: a change to a file (by so many more lines), a commit.
#[derive(Clone, Debug, PartialEq)]
pub enum Made { File { path: String, adds: i64, dels: i64, created: bool }, Commit { hash: String, subject: String } }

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

    pub fn produced(&mut self, m: Made) {
        match m {
            Made::File { path, adds, dels, created } => {
                let plus = |n: u64, by: i64| (n as i64 + by).max(0) as u64;
                let s = &mut self.task.stats;
                s.adds = plus(s.adds, adds);
                s.dels = plus(s.dels, dels);
                if !self.paths.contains(&path) { s.files += 1; if self.paths.len() < 1000 { self.paths.push(path.clone()); } }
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
