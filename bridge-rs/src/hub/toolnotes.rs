//! What the bridge works out once about each tool call, from everything the agent sent for it (its tool_call and every
//! tool_call_update, folded the way the clients fold them), so no client has to: the file it changed, the line counts of
//! its diffs, whether it wrote that file from nothing, whether it ran a git commit. Every tool event carries the notes as
//! `_meta.leash.tool` = {editedPath?, adds, dels, created, commit}, worked out on the full text before any snapshot cuts
//! it short. Numbers and kinds only; the clients word them.
//!
//! agy's command-output preamble is cleaned out of a tool's text here too, once, so every client and replay sees clean text.

use super::util::{is_tool, subagent_of};
use crate::json::Value;
use crate::protocol::{LeashMeta, ToolNote};
use std::collections::{HashMap, HashSet};

/// Above this many cells of the LCS table the middle of a diff counts as a full replace (as in the clients' LineDiff).
const MAX_CELLS: usize = 4_000_000;

/// The tool calls of one session folded so far, by subagent and tool call id.
#[derive(Clone, Default)]
pub struct ToolNotes { tools: HashMap<String, ToolFold> }

impl ToolNotes {
    /// A recorded update as phones get it: a tool event cleaned and carrying its notes, anything else as it is.
    pub fn annotate(&mut self, u: Value) -> Value {
        if !is_tool(&u) { return u; }
        let u = strip_preambles(u);
        let key = format!("{}\u{1}{}", subagent_of(&u).to_json(), u.get("toolCallId").to_json());
        let fold = self.tools.entry(key).or_default();
        fold.apply(&u);
        let note = fold.note();
        with_note(u, note)
    }
}

/// A permission request's toolCall, which phones read on its own (not folded into the conversation's tool).
pub fn annotate_tool_call(tc: &Value) -> Value {
    if !tc.is_object() { return tc.clone(); }
    let tc = strip_preambles(tc.clone());
    let mut fold = ToolFold::default();
    fold.apply(&tc);
    let note = fold.note();
    with_note(tc, note)
}

fn with_note(u: Value, note: ToolNote) -> Value {
    LeashMeta { tool: Some(note), ..Default::default() }.merged_into(u)
}

/// What the notes need of a tool, kept small: the facts, not the texts.
#[derive(Clone)]
struct ToolFold {
    kind: String,
    status: String,
    name: Option<String>,
    /// its title is still the placeholder the clients start from
    title_default: bool,
    title_commits: bool,
    has_raw_input: bool,
    /// the command its input names (the clients' commandPreview) runs a git commit; None: it names none
    command_commits: Option<bool>,
    diff_path: Option<String>,
    has_diffs: bool,
    all_old_empty: bool,
    adds: usize,
    dels: usize,
    /// its first location, written "path:line" as the clients write it
    location: Option<String>,
}

impl Default for ToolFold {
    fn default() -> Self {
        ToolFold { kind: "other".into(), status: String::new(), name: None, title_default: true, title_commits: false, has_raw_input: false,
            command_commits: None, diff_path: None, has_diffs: false, all_old_empty: true, adds: 0, dels: 0, location: None }
    }
}

const COMMAND_KEYS: [&str; 11] = ["command", "CommandLine", "cmd", "commandLine", "code", "query", "url", "path", "file_path", "AbsolutePath", "pattern"];

impl ToolFold {
    /// One event folded in, field by field as ToolItem.apply does on both clients.
    fn apply(&mut self, u: &Value) {
        if let Some(n) = u.get("name").as_str() { self.name = Some(n.to_string()); }
        if let Some(t) = u.get("title").as_str().filter(|t| !t.is_empty()) { self.set_title(t); }
        let ask = if u.has("args") { u.get("args") } else { u.get("rawInput") };
        let question = ask.get("questions").idx(0).get("question").as_str();
        let summary = u.get("args").get("toolSummary").as_str().filter(|s| !s.is_empty());
        let asks = self.name.as_deref() == Some("ask_question");
        match (question.filter(|_| asks), summary) {
            (Some(q), _) => self.set_title(q),
            (None, Some(s)) => self.set_title(s),
            (None, None) => {
                if let Some(n) = u.get("name").as_str().filter(|_| self.title_default) { self.set_title(&capitalized_words(&n.replace('_', " "))); }
            }
        }
        if !self.has_raw_input && u.has("args") && !u.get("args").is_null() { self.set_raw_input(u.get("args")); }
        if let Some(k) = u.get("kind").as_str() { self.kind = k.to_string(); }
        if let Some(s) = u.get("status").as_str() { self.status = s.to_string(); }
        if let Some(blocks) = u.get("content").as_array() { self.set_content(blocks); }
        if let Some(locs) = u.get("locations").as_array() {
            self.location = locs.iter().find_map(|l| {
                let p = l.get("path").as_str()?;
                Some(match l.get("line").as_f64() { Some(n) => format!("{}:{}", p, n as i64), None => p.to_string() })
            });
        }
        if u.has("rawInput") && !u.get("rawInput").is_null() { self.set_raw_input(u.get("rawInput")); }
    }

    fn set_title(&mut self, t: &str) {
        self.title_default = t == "Tool";
        self.title_commits = is_git_commit(t);
    }

    fn set_raw_input(&mut self, r: &Value) {
        self.has_raw_input = true;
        self.command_commits = COMMAND_KEYS.iter().find_map(|k| r.get(k).as_str().filter(|s| !s.is_empty())).map(is_git_commit);
    }

    /// The content replaces the last; its diff blocks are counted whole.
    fn set_content(&mut self, blocks: &[Value]) {
        self.diff_path = None;
        self.has_diffs = false;
        self.all_old_empty = true;
        self.adds = 0;
        self.dels = 0;
        for b in blocks.iter().filter(|b| b.get("type").as_str() == Some("diff")) {
            if !self.has_diffs { self.diff_path = Some(b.get("path").as_str().unwrap_or("").to_string()); }
            self.has_diffs = true;
            let old = b.get("oldText").as_str();
            if !old.unwrap_or("").is_empty() { self.all_old_empty = false; }
            let (adds, dels) = line_stats(old, b.get("newText").as_str().unwrap_or(""));
            self.adds += adds;
            self.dels += dels;
        }
    }

    /// The file an edit, delete or move changed: its diff's, else its first location without the line.
    fn edited_path(&self) -> Option<String> {
        if let Some(p) = self.diff_path.as_ref().filter(|p| !p.is_empty()) { return Some(p.clone()); }
        self.location.as_deref().map(|l| strip_line_suffix(l).to_string())
    }

    fn note(&self) -> ToolNote {
        let finished = !matches!(self.status.as_str(), "failed" | "pending" | "in_progress");
        ToolNote {
            edited_path: self.edited_path(),
            adds: self.adds as u64,
            dels: self.dels as u64,
            created: self.kind == "edit" && self.has_diffs && self.all_old_empty,
            commit: self.kind == "execute" && finished && self.command_commits.unwrap_or(self.title_commits),
        }
    }
}

/// "a:12" -> "a" (the regex `:\d+$`).
fn strip_line_suffix(l: &str) -> &str {
    let t = l.trim_end_matches(|c: char| c.is_ascii_digit());
    if t.len() < l.len() && t.ends_with(':') { &t[..t.len() - 1] } else { l }
}

/// Kotlin's capitalizedWords: each space-separated word with its first letter up and the rest down.
fn capitalized_words(s: &str) -> String {
    s.split(' ').map(|w| {
        let mut cs = w.chars();
        match cs.next() { Some(f) => f.to_uppercase().collect::<String>() + &cs.as_str().to_lowercase(), None => String::new() }
    }).collect::<Vec<_>>().join(" ")
}

// MARK: - agy's command preamble

fn strip_preambles(mut u: Value) -> Value {
    let Some(blocks) = u.get_mut("content").and_then(Value::as_array_mut) else { return u };
    for b in blocks.iter_mut() {
        if b.get("type").as_str() != Some("content") || b.get("content").get("type").as_str() != Some("text") { continue; }
        let Some(clean) = b.get("content").get("text").as_str().and_then(strip_command_preamble) else { continue };
        if let Some(c) = b.get_mut("content") { c.set("text", clean); }
    }
    u
}

/// agy prefixes command output with "Created At / Completed At / Command exited… / Command output:"; the output
/// alone, behind "[Command exited with code N]" when N isn't 0. None: no such preamble.
pub fn strip_command_preamble(t: &str) -> Option<String> {
    if !t.starts_with("Created At:") { return None; }
    const MARKER: &str = "Command output:\n";
    let at = t.find(MARKER)?;
    let body = t[at + MARKER.len()..].replace("\r\n", "\n");
    match exit_line(t) {
        Some(exit) if !exit.ends_with(" 0") => Some(format!("[{}]\n{}", exit, body)),
        _ => Some(body),
    }
}

/// The first "Command exited with code [0-9]+" in the text.
fn exit_line(t: &str) -> Option<&str> {
    const LEAD: &str = "Command exited with code ";
    for (i, _) in t.match_indices(LEAD) {
        let digits = t[i + LEAD.len()..].bytes().take_while(u8::is_ascii_digit).count();
        if digits > 0 { return Some(&t[i..i + LEAD.len() + digits]); }
    }
    None
}

// MARK: - git commit

fn is_space(c: u8) -> bool { matches!(c, b' ' | b'\t' | b'\n' | 0x0B | 0x0C | b'\r') }
fn is_word(c: u8) -> bool { c.is_ascii_alphanumeric() || c == b'_' }
fn skip(s: &[u8], mut i: usize, f: impl Fn(u8) -> bool) -> usize { while i < s.len() && f(s[i]) { i += 1; } i }

/// The command runs a git commit ("git commit", "git -C repo commit", "git -c k=v commit"; not "git commit-tree"):
/// the clients' `\bgit(\s+-[cC]\s+\S+|\s+--?[a-z][\w-]*(=\S+)?)*\s+commit(\s|$)` anywhere in it.
pub fn is_git_commit(cmd: &str) -> bool {
    let s = cmd.as_bytes();
    let mut failed = HashSet::new();
    cmd.match_indices("git").any(|(p, _)| (p == 0 || !is_word(s[p - 1])) && after_git(s, p + 3, &mut failed))
}

/// The rest of the pattern from `i`, with backtracking over its two options. Every `\s+` meets a non-space next and
/// every `\S+` / `[\w-]*` a space or "=" next, so those runs only ever match whole; only the option taken branches.
fn after_git(s: &[u8], i: usize, failed: &mut HashSet<usize>) -> bool {
    if failed.contains(&i) { return false; }
    let j = skip(s, i, is_space);
    let ok = j > i && {
        let commit = s[j..].starts_with(b"commit") && (j + 6 == s.len() || is_space(s[j + 6]));
        commit || (s.get(j) == Some(&b'-') && {
            // -[cC]\s+\S+
            let short = matches!(s.get(j + 1).copied(), Some(b'c' | b'C')) && {
                let k = skip(s, j + 2, is_space);
                let e = skip(s, k, |c| !is_space(c));
                k > j + 2 && e > k && after_git(s, e, failed)
            };
            // --?[a-z][\w-]*(=\S+)?
            short || [1, 2].into_iter().any(|dashes| {
                if dashes == 2 && s.get(j + 1) != Some(&b'-') { return false; }
                let k = j + dashes;
                if !s.get(k).is_some_and(u8::is_ascii_lowercase) { return false; }
                let mut e = skip(s, k + 1, |c| is_word(c) || c == b'-');
                if s.get(e) == Some(&b'=') { let f = skip(s, e + 1, |c| !is_space(c)); if f > e + 1 { e = f; } }
                after_git(s, e, failed)
            })
        })
    };
    if !ok { failed.insert(i); }
    ok
}

// MARK: - diff line counts

/// (added, removed) lines of one diff block, exactly as the clients' LineDiff counts them: the common head and tail
/// trimmed, the middle diffed by LCS, or counted as a full replace when its table would pass MAX_CELLS.
pub fn line_stats(old: Option<&str>, new: &str) -> (usize, usize) {
    let a: Vec<&str> = match old { Some(o) if !o.is_empty() => o.split('\n').collect(), _ => Vec::new() };
    let b: Vec<&str> = new.split('\n').collect();
    if a.is_empty() { return (b.len(), 0); }
    let min = a.len().min(b.len());
    let mut head = 0;
    while head < min && a[head] == b[head] { head += 1; }
    let mut tail = 0;
    while tail < min - head && a[a.len() - 1 - tail] == b[b.len() - 1 - tail] { tail += 1; }
    let (am, bm) = (&a[head..a.len() - tail], &b[head..b.len() - tail]);
    let (n, m) = (am.len(), bm.len());
    if n == 0 || m == 0 || n.saturating_mul(m) > MAX_CELLS { return (m, n); }
    let common = lcs_len(am, bm);
    (m - common, n - common)
}

/// Length of the longest common subsequence: lines interned to ids, two rows of the table.
fn lcs_len(a: &[&str], b: &[&str]) -> usize {
    let mut ids: HashMap<&str, u32> = HashMap::new();
    let mut ai: Vec<u32> = Vec::with_capacity(a.len());
    let mut bi: Vec<u32> = Vec::with_capacity(b.len());
    for (lines, out) in [(a, &mut ai), (b, &mut bi)] {
        for &s in lines {
            let next = ids.len() as u32;
            out.push(*ids.entry(s).or_insert(next));
        }
    }
    let mut prev = vec![0u32; bi.len() + 1];
    let mut cur = vec![0u32; bi.len() + 1];
    for &x in &ai {
        for (j, &y) in bi.iter().enumerate() {
            cur[j + 1] = if x == y { prev[j] + 1 } else { prev[j + 1].max(cur[j]) };
        }
        std::mem::swap(&mut prev, &mut cur);
    }
    prev[bi.len()] as usize
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::json;
    use std::path::Path;

    fn note(u: &Value) -> &Value { u.at(&["_meta", "leash", "tool"]) }
    fn lines(head: &str, n: usize, tail: &str) -> String {
        let mut v = vec![head.to_string()];
        v.extend(std::iter::repeat("a".to_string()).take(n));
        v.push(tail.to_string());
        v.join("\n")
    }

    #[test]
    fn line_counts_match_the_clients_line_diff() {
        assert_eq!(line_stats(None, "a\nb"), (2, 0));
        assert_eq!(line_stats(Some(""), ""), (1, 0), "an empty new text is one line");
        assert_eq!(line_stats(Some("a\nb\n"), "a\nb\n"), (0, 0));
        assert_eq!(line_stats(Some("a\nb\n"), "a\nc\n"), (1, 1));
        assert_eq!(line_stats(Some("x"), ""), (1, 1));
        let old = (1..=20).map(|i| i.to_string()).collect::<Vec<_>>().join("\n");
        assert_eq!(line_stats(Some(&old), &old.replace("\n10\n", "\nten\n")), (1, 1));
        assert_eq!(line_stats(Some("a\nb\nc\nd"), "a\nc\nb\nd"), (1, 1), "a swap keeps one of the two");
        assert_eq!(line_stats(Some("a\nb\nc"), "b\nc\na\nb"), (2, 1));
        // the middle past MAX_CELLS counts as a full replace, though it shares every line but the ends
        assert_eq!(line_stats(Some(&lines("x", 2000, "y")), &lines("p", 2000, "q")), (2002, 2002));
        assert_eq!(line_stats(Some(&lines("x", 1999, "y")), &lines("p", 1999, "q")), (2001, 2001));
        // 2000 × 2000 is not past it: diffed
        assert_eq!(line_stats(Some(&lines("x", 1998, "y")), &lines("p", 1998, "q")), (2, 2));
        // the head and tail trim keep a small edit in a big file off the table
        let big = lines("x", 5000, "y");
        assert_eq!(line_stats(Some(&big), &big.replacen("\na\n", "\nb\n", 1)), (1, 1));
    }

    #[test]
    fn agy_command_preamble_is_cut() {
        let body = "Created At: x\nCompleted At: y\nCommand exited with code 2\nCommand output:\nboom\r\nbang\n";
        assert_eq!(strip_command_preamble(body).as_deref(), Some("[Command exited with code 2]\nboom\nbang\n"));
        assert_eq!(strip_command_preamble("Created At: x\nCommand exited with code 0\nCommand output:\nok\n").as_deref(), Some("ok\n"));
        assert_eq!(strip_command_preamble("Created At: x\nCommand output:\nok").as_deref(), Some("ok"));
        assert_eq!(strip_command_preamble("Created At: x\nno output marker"), None);
        assert_eq!(strip_command_preamble("plain"), None);
        let u = obj! { "sessionUpdate" => "tool_call_update", "toolCallId" => "t", "content" => vec![
            obj! { "type" => "content", "content" => obj! { "type" => "text", "text" => body } },
            obj! { "type" => "content", "content" => obj! { "type" => "text", "text" => "plain" } },
        ] };
        let out = ToolNotes::default().annotate(u);
        assert_eq!(out.get("content").idx(0).at(&["content", "text"]).as_str(), Some("[Command exited with code 2]\nboom\nbang\n"));
        assert_eq!(out.get("content").idx(1).at(&["content", "text"]).as_str(), Some("plain"));
    }

    #[test]
    fn git_commit_is_found_like_the_clients_regex() {
        for c in ["git commit -m hi", "git -c user.name=x commit -m hi", "git -C /p commit -m x", "echo git commit", "git commit",
            "git --no-pager commit", "git --git-dir=/x/.git commit -am y", "cd a && /usr/bin/git commit\n", "git -c commit", "git\tcommit\t-m x"] {
            assert!(is_git_commit(c), "{}", c);
        }
        for c in ["git commit-tree abc", "legit commit", "git log commit", "git log --grep=commit", "git status", "gitcommit", "git -C", "git -c a commits",
            "git = commit", "git -c= commit", "git --A commit"] {
            assert!(!is_git_commit(c), "{}", c);
        }
        assert!(!is_git_commit(&"git -c ".repeat(500)), "no blow-up on a long run of options");
    }

    #[test]
    fn notes_fold_every_update_of_a_tool() {
        let mut n = ToolNotes::default();
        let a = n.annotate(obj! { "sessionUpdate" => "tool_call", "toolCallId" => "e", "title" => "Edit a.txt", "kind" => "edit", "status" => "pending",
            "locations" => vec![obj! { "path" => "/p/a.txt", "line" => 3 }],
            "content" => vec![obj! { "type" => "diff", "path" => "/p/a.txt", "oldText" => "x\ny", "newText" => "x\nz\nw" }] });
        assert_eq!(note(&a).to_json(), r#"{"editedPath":"/p/a.txt","adds":2,"dels":1,"created":false,"commit":false}"#);
        // a status-only update keeps what the content said
        let b = n.annotate(obj! { "sessionUpdate" => "tool_call_update", "toolCallId" => "e", "status" => "completed" });
        assert_eq!(note(&b).to_json(), note(&a).to_json());
        // new content replaces the last: no diff left, the path from the location without its line
        let c = n.annotate(obj! { "sessionUpdate" => "tool_call_update", "toolCallId" => "e",
            "content" => vec![obj! { "type" => "content", "content" => obj! { "type" => "text", "text" => "No diff" } }] });
        assert_eq!(note(&c).to_json(), r#"{"editedPath":"/p/a.txt","adds":0,"dels":0,"created":false,"commit":false}"#);
        // a file written from nothing; a location whose path ends in ":7"
        let w = n.annotate(obj! { "sessionUpdate" => "tool_call", "toolCallId" => "w", "kind" => "edit", "status" => "completed",
            "content" => vec![obj! { "type" => "diff", "path" => "/p/new.txt", "oldText" => "", "newText" => "one\ntwo" }, obj! { "type" => "diff", "path" => "/p/new.txt", "newText" => "3" }] });
        assert_eq!(note(&w).to_json(), r#"{"editedPath":"/p/new.txt","adds":3,"dels":0,"created":true,"commit":false}"#);
        let m = n.annotate(obj! { "sessionUpdate" => "tool_call", "toolCallId" => "m", "kind" => "move", "locations" => vec![obj! { "path" => "/p/c.txt:7" }] });
        assert_eq!(note(&m).get("editedPath").as_str(), Some("/p/c.txt"));
        let none = n.annotate(obj! { "sessionUpdate" => "tool_call", "toolCallId" => "r", "kind" => "read", "content" => vec![obj! { "type" => "diff", "path" => "", "newText" => "a" }] });
        assert!(!note(&none).has("editedPath"), "an empty diff path and no location: no file");
    }

    #[test]
    fn a_commit_is_a_finished_execute_whose_command_commits() {
        let mut n = ToolNotes::default();
        let run = n.annotate(obj! { "sessionUpdate" => "tool_call", "toolCallId" => "g", "kind" => "execute", "status" => "in_progress",
            "rawInput" => obj! { "command" => "git -C /p commit -m x" } });
        assert_eq!(note(&run).get("commit").as_bool(), Some(false), "not finished yet");
        let done = n.annotate(obj! { "sessionUpdate" => "tool_call_update", "toolCallId" => "g", "status" => "completed" });
        assert_eq!(note(&done).get("commit").as_bool(), Some(true));
        let failed = n.annotate(obj! { "sessionUpdate" => "tool_call_update", "toolCallId" => "g", "status" => "failed" });
        assert_eq!(note(&failed).get("commit").as_bool(), Some(false));
        // no status at all counts as finished; agy's args stand in for rawInput; the title when no input names a command
        let agy = n.annotate(obj! { "sessionUpdate" => "tool_call", "toolCallId" => "a", "kind" => "execute", "args" => obj! { "CommandLine" => "git commit -am y" } });
        assert_eq!(note(&agy).get("commit").as_bool(), Some(true));
        let titled = n.annotate(obj! { "sessionUpdate" => "tool_call", "toolCallId" => "t", "kind" => "execute", "status" => "completed", "title" => "git commit -m z" });
        assert_eq!(note(&titled).get("commit").as_bool(), Some(true));
        let tree = n.annotate(obj! { "sessionUpdate" => "tool_call", "toolCallId" => "tr", "kind" => "execute", "status" => "completed", "title" => "git commit",
            "rawInput" => obj! { "command" => "git commit-tree abc" } });
        assert_eq!(note(&tree).get("commit").as_bool(), Some(false), "the command wins over the title");
        let read = n.annotate(obj! { "sessionUpdate" => "tool_call", "toolCallId" => "rd", "kind" => "read", "status" => "completed", "rawInput" => obj! { "command" => "git commit" } });
        assert_eq!(note(&read).get("commit").as_bool(), Some(false), "only an execute tool");
    }

    #[test]
    fn subagent_tools_fold_apart_and_keep_their_tag() {
        let mut n = ToolNotes::default();
        let tag = |c: &str| obj! { "leash" => obj! { "subagent" => c } };
        n.annotate(obj! { "sessionUpdate" => "tool_call", "toolCallId" => "t", "kind" => "edit", "_meta" => tag("c1"),
            "content" => vec![obj! { "type" => "diff", "path" => "/a", "oldText" => "1", "newText" => "2" }] });
        let other = n.annotate(obj! { "sessionUpdate" => "tool_call_update", "toolCallId" => "t", "status" => "completed", "_meta" => tag("c2") });
        assert_eq!(note(&other).get("adds").as_u64(), Some(0), "another child's tool of the same id");
        let same = n.annotate(obj! { "sessionUpdate" => "tool_call_update", "toolCallId" => "t", "status" => "completed", "_meta" => tag("c1") });
        assert_eq!(note(&same).get("adds").as_u64(), Some(1));
        assert_eq!(subagent_of(&same).as_str(), Some("c1"));
        let plain = n.annotate(obj! { "sessionUpdate" => "agent_message_chunk", "content" => obj! { "type" => "text", "text" => "x" } });
        assert!(!plain.has("_meta"), "not a tool: left alone");
    }

    // MARK: shared chat fixtures (fixtures/chat): the streams are what the bridge sends, made from fixtures/chat/raw

    /// What the recorded wrappers carry (raw/project-notes.json).
    const PROJECT_KEY: &str = "fixture-key";

    /// Each top-level list of a recorded fixture is one stream a client gets; its tool events and its project prompts are
    /// annotated in order.
    fn annotate_fixture(raw: &Value) -> Value {
        /// A list of {seq, update}: an update held back leaves its place, one that goes out takes the seq it came with.
        fn unwrap_prompts(list: &mut Value) {
            if !list.items().iter().any(|e| e.at(&["update", "sessionUpdate"]).as_str() == Some("user_message_chunk")) { return; }
            let mut notes = crate::hub::projectnotes::ProjectNotes::default();
            let out: Vec<Value> = list.items().iter().flat_map(|e| {
                notes.annotate(PROJECT_KEY, e.get("update").clone()).into_iter().map(|u| { let mut e = e.clone(); e.set("update", u); e }).collect::<Vec<_>>()
            }).collect();
            assert!(notes.flush().is_empty(), "a recording that ends inside a wrapper");
            *list = Value::Array(out);
        }
        fn walk(v: &mut Value, notes: &mut ToolNotes) {
            if is_tool(v) {
                *v = notes.annotate(std::mem::replace(v, Value::Null));
                return;
            }
            if v.get("op").as_str() == Some("request") && v.get("method").as_str() == Some("session/request_permission") && v.at(&["params", "toolCall"]).is_object() {
                let tc = annotate_tool_call(v.at(&["params", "toolCall"]));
                if let Some(p) = v.get_mut("params") { p.set("toolCall", tc); }
            }
            match v {
                Value::Array(a) => for x in a.iter_mut() { walk(x, notes) },
                Value::Object(m) => for (_, x) in m.iter_mut() { walk(x, notes) },
                _ => {}
            }
        }
        let mut out = raw.clone();
        if let Some(m) = out.as_object_mut() {
            for (_, v) in m.iter_mut() {
                walk(v, &mut ToolNotes::default());
                if v.items().iter().all(|e| e.get("update").is_object()) { unwrap_prompts(v); }
            }
        }
        out
    }

    fn has_tool_event(v: &Value) -> bool {
        is_tool(v) || v.at(&["_meta", "leash", "project"]).is_object() || match v {
            Value::Array(a) => a.iter().any(has_tool_event),
            Value::Object(m) => m.values().any(has_tool_event),
            _ => false,
        }
    }

    /// `LEASH_REGEN_FIXTURES=1 cargo test shared_chat_fixtures` rewrites the streams from their raw recordings.
    #[test]
    fn shared_chat_fixtures_are_the_raw_streams_annotated() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../fixtures/chat");
        let regen = std::env::var("LEASH_REGEN_FIXTURES").as_deref() == Ok("1");
        let read = |p: &Path| json::parse(&std::fs::read_to_string(p).unwrap_or_else(|e| panic!("{}: {}", p.display(), e))).expect("fixture json");
        let mut raws: Vec<_> = std::fs::read_dir(dir.join("raw")).expect("fixtures/chat/raw").map(|e| e.unwrap().path()).collect();
        raws.sort();
        assert!(!raws.is_empty());
        for raw in &raws {
            let name = raw.file_name().unwrap().to_string_lossy().to_string();
            let want = annotate_fixture(&read(raw));
            let stream = dir.join(&name);
            if regen {
                std::fs::write(&stream, want.to_json_pretty() + "\n").unwrap();
            } else {
                crate::golden::same(&read(&stream), &want, &format!("fixtures/chat/{} (LEASH_REGEN_FIXTURES=1 cargo test shared_chat_fixtures)", name));
            }
        }
        // a stream with no raw recording must have nothing to annotate
        for e in std::fs::read_dir(&dir).unwrap() {
            let p = e.unwrap().path();
            let name = p.file_name().unwrap().to_string_lossy().to_string();
            if !name.ends_with(".json") || name.ends_with(".expected.json") || dir.join("raw").join(&name).exists() { continue; }
            assert!(!has_tool_event(&read(&p)), "fixtures/chat/{} has tool events or project notes: record it in fixtures/chat/raw", name);
        }
    }
}
