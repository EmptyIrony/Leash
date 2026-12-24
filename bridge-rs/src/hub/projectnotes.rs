//! What the bridge puts around a prompt it sends into a project's conversation: the part only the agent needs goes into
//! a wrapper in front of the words, and phones get the words alone with `_meta.leash.project` saying where they came
//! from. A live prompt is unwrapped as it is echoed (turns.rs); a conversation the agent replays is unwrapped as it is
//! recorded (log.rs), also when the agent sends the text in pieces.
//!
//!   <leash-project key="…" kind="events">
//!   [the events, one line of JSON]
//!   what the agent needs to know
//!   </leash-project>
//!
//!   the words
//!
//! The key is this bridge's own (projects.json), so text someone types that merely looks like a wrapper stays as it is.

use super::util::subagent_of;
use crate::json::{self, Value};
use crate::protocol::{self, LeashMeta, ProjectEvent, ProjectNote, ProjectNoteKind};

const CLOSE: &str = "</leash-project>";

fn opening(key: &str) -> String { format!("<leash-project key=\"{}\" kind=\"", key) }

/// Text that goes into or behind a wrapper cannot open or close one itself.
pub fn harmless(s: &str) -> String { s.replace("<leash-project", "<leash_project").replace("</leash-project", "</leash_project") }

/// The prompt's text: `machine` for the agent alone, `words` (never empty) for the user too.
pub fn wrap(key: &str, note: &ProjectNote, machine: &str, words: &str) -> String {
    let events = note.events.as_ref().map(|e| harmless(&protocol::to_value(e).to_json()) + "\n").unwrap_or_default();
    format!("{}{}\">\n{}{}\n{}\n\n{}", opening(key), protocol::to_value(&note.kind).str_or_empty(), events, harmless(machine), CLOSE, harmless(words))
}

/// Machine-only notes appended to a prompt: stripped on replay without adding a ProjectNote or changing the message.
pub fn wrap_notes(key: &str, text: &str) -> String {
    format!("{}notes\">\n{}\n{}", opening(key), harmless(text), CLOSE)
}

enum Cut<'a> {
    /// a wrapper, and what follows it
    Whole(ProjectNote, &'a str),
    /// a silent bridge-only wrapper (stripped completely), and what follows it
    Silent(&'a str),
    /// the start of one: the rest is still to come
    Open,
    Not,
}

fn cut<'a>(open: &str, s: &'a str) -> Cut<'a> {
    let Some(body) = s.strip_prefix(open) else { return if !s.is_empty() && open.starts_with(s) { Cut::Open } else { Cut::Not } };
    let Some(end) = body.find(CLOSE) else { return Cut::Open };
    let Some((kind, inner)) = body[..end].split_once("\">\n") else { return Cut::Not };
    if kind == "notes" { return Cut::Silent(&body[end + CLOSE.len()..]); }
    let Ok(kind) = protocol::from_value::<ProjectNoteKind>(&Value::from(kind)) else { return Cut::Not };
    let events = (kind == ProjectNoteKind::Events).then(|| {
        json::parse(inner.split('\n').next().unwrap_or("")).ok().and_then(|v| protocol::from_value::<Vec<ProjectEvent>>(&v).ok()).unwrap_or_default()
    });
    Cut::Whole(ProjectNote { kind, events }, &body[end + CLOSE.len()..])
}

/// The first place in `s` (its start, or a line's: an agent may join the texts of one prompt) a wrapper starts at, or
/// may, when the text ends there.
fn find(open: &str, s: &str) -> Option<usize> {
    std::iter::once(0).chain(s.match_indices('\n').map(|(i, _)| i + 1)).find(|&i| !matches!(cut(open, &s[i..]), Cut::Not))
}

/// A prompt's text as the bridge wrote it: where it came from, and its words.
pub fn unwrap(key: &str, text: &str) -> Option<(ProjectNote, String)> {
    if key.is_empty() { return None; }
    match cut(&opening(key), text) { Cut::Whole(n, rest) => Some((n, rest.trim_start_matches('\n').to_string())), _ => None }
}

/// A prompt's content block without its wrapper.
pub fn words_block(key: &str, b: &Value) -> Value {
    let Some((_, words)) = b.get("text").as_str().filter(|_| b.get("type").as_str() == Some("text")).and_then(|t| unwrap(key, t)) else { return b.clone() };
    let mut b = b.clone();
    b.set("text", words);
    b
}

/// The message whose wrapper was last read: what follows of it carries the note too.
#[derive(Clone)]
struct Last { id: Value, note: ProjectNote, waiting: bool }

/// One conversation's user messages as an agent replays them, read in order.
#[derive(Clone, Default)]
pub struct ProjectNotes {
    /// text held back: a wrapper started and its end has not come (with the update it began in)
    held: Option<(Value, String)>,
    last: Option<Last>,
}

fn with_text(u: &Value, text: &str) -> Value {
    let mut u = u.clone();
    let mut c = u.get("content").clone();
    c.set("text", text);
    u.set("content", c);
    u
}

fn noted(u: Value, note: &ProjectNote) -> Value { LeashMeta { project: Some(note.clone()), ..Default::default() }.merged_into(u) }

impl ProjectNotes {
    /// What is recorded for `u`: usually itself; nothing while a wrapper is incomplete; its words, once it is.
    pub fn annotate(&mut self, key: &str, u: Value) -> Vec<Value> {
        let user = u.get("sessionUpdate").as_str() == Some("user_message_chunk") && !subagent_of(&u).truthy() && !u.at(&["_meta", "leash", "synthetic"]).truthy();
        if key.is_empty() || !user {
            let mut out = self.flush();
            self.last = None;
            out.push(u);
            return out;
        }
        let id = u.get("messageId").clone();
        let mut out = Vec::new();
        if self.held.as_ref().is_some_and(|(h, _)| *h.get("messageId") != id) { out = self.flush(); }
        let Some(text) = u.at(&["content", "text"]).as_str().filter(|_| u.at(&["content", "type"]).as_str() == Some("text")).map(String::from) else {
            out.extend(self.flush());
            out.push(self.carried(u, &id));
            return out;
        };
        let (base, text) = match self.held.take() { Some((b, t)) => (b, t + &text), None => (u, text) };
        let open = opening(key);
        let mut rest = text.as_str();
        while !rest.is_empty() {
            let at = find(&open, rest);
            let Some(at) = at else {
                // Up to two trailing newlines may separate the user's text from a silent notes wrapper in the next chunk.
                let keep = rest.bytes().rev().take(2).take_while(|&b| b == b'\n').count();
                let plain = &rest[..rest.len() - keep];
                if !plain.is_empty() {
                    let lead = self.last.as_ref().is_some_and(|l| l.waiting);
                    let plain = if lead { plain.trim_start_matches('\n') } else { plain };
                    if !plain.is_empty() { let v = self.carried(with_text(&base, plain), &id); out.push(v); }
                }
                if keep > 0 { self.held = Some((base.clone(), rest[rest.len() - keep..].to_string())); }
                break;
            };
            let plain = &rest[..at];
            match cut(&open, &rest[at..]) {
                Cut::Whole(note, after) => {
                    if !plain.is_empty() {
                        let lead = self.last.as_ref().is_some_and(|l| l.waiting);
                        let plain = if lead { plain.trim_start_matches('\n') } else { plain };
                        if !plain.is_empty() { let v = self.carried(with_text(&base, plain), &id); out.push(v); }
                    }
                    let after = after.trim_start_matches('\n');
                    // the words come next, or with the next piece
                    self.last = Some(Last { id: id.clone(), note, waiting: true });
                    rest = after;
                }
                Cut::Silent(after) => {
                    let plain = plain.strip_suffix("\n\n").or_else(|| plain.strip_suffix('\n')).unwrap_or(plain);
                    if !plain.is_empty() {
                        let lead = self.last.as_ref().is_some_and(|l| l.waiting);
                        let plain = if lead { plain.trim_start_matches('\n') } else { plain };
                        if !plain.is_empty() { let v = self.carried(with_text(&base, plain), &id); out.push(v); }
                    }
                    rest = if plain.is_empty() { after.trim_start_matches('\n') } else { after };
                }
                Cut::Open | Cut::Not => {
                    let keep = plain.bytes().rev().take(2).take_while(|&b| b == b'\n').count();
                    let emit = &plain[..plain.len() - keep];
                    if !emit.is_empty() {
                        let lead = self.last.as_ref().is_some_and(|l| l.waiting);
                        let emit = if lead { emit.trim_start_matches('\n') } else { emit };
                        if !emit.is_empty() { let v = self.carried(with_text(&base, emit), &id); out.push(v); }
                    }
                    self.held = Some((base.clone(), rest[at - keep..].to_string()));
                    break;
                }
            }
        }
        out
    }

    /// `u` with the note of the message it belongs to: the words behind its wrapper, or a later piece of them (an agent
    /// that names no message ids: what follows without an answer between, as the clients join it).
    fn carried(&mut self, u: Value, id: &Value) -> Value {
        let Some(l) = self.last.as_mut() else { return u };
        if l.waiting || l.id == *id { l.waiting = false; return noted(u, &l.note); }
        self.last = None;
        u
    }

    /// Text held back that turned out to be no wrapper of ours.
    pub fn flush(&mut self) -> Vec<Value> {
        let Some((u, t)) = self.held.take() else { return vec![] };
        let id = u.get("messageId").clone();
        let lead = self.last.as_ref().is_some_and(|l| l.waiting);
        let t = if lead { t.trim_start_matches('\n') } else { t.as_str() };
        if t.is_empty() { return vec![]; }
        vec![self.carried(with_text(&u, t), &id)]
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::protocol::{ProjectTaskStatus, ProjectWaitReason};

    const KEY: &str = "k1";
    fn chunk(id: Option<&str>, text: &str) -> Value {
        let mut u = obj! { "sessionUpdate" => "user_message_chunk", "content" => obj! { "type" => "text", "text" => text } };
        if let Some(id) = id { u.set("messageId", id); }
        u
    }
    fn brief() -> ProjectNote { ProjectNote { kind: ProjectNoteKind::Brief, events: None } }
    /// (text, note's kind) of each update recorded
    fn seen(out: &[Value]) -> Vec<(String, String)> { out.iter().map(|u| (u.at(&["content", "text"]).to_js_string(), u.at(&["_meta", "leash", "project", "kind"]).str_or_empty().to_string())).collect() }
    fn s(a: &str, b: &str) -> (String, String) { (a.into(), b.into()) }

    #[test]
    fn a_wrapped_prompt_is_its_words_and_a_note() {
        let ev = vec![ProjectEvent { task_id: "a1".into(), title: "Try </leash-project> it".into(), status: ProjectTaskStatus::WaitingOnYou, reason: Some(ProjectWaitReason::Failed) }];
        let t = wrap(KEY, &ProjectNote { kind: ProjectNoteKind::Events, events: Some(ev) }, "ids </leash-project> and such", "News: <leash-project key=\"k1\" kind=\"brief\">");
        let (n, w) = unwrap(KEY, &t).unwrap();
        assert_eq!(w, "News: <leash_project key=\"k1\" kind=\"brief\">");
        assert_eq!(n.events.unwrap()[0].reason, Some(ProjectWaitReason::Failed));
        assert!(unwrap("other", &t).is_none(), "another bridge's, or someone's guess");
        assert!(unwrap(KEY, "<leash-project kind=\"brief\">\nx\n</leash-project>\n\nhi").is_none());
        assert!(unwrap("", &t).is_none());
    }

    #[test]
    fn a_replayed_prompt_is_unwrapped_however_it_is_cut_up() {
        let t = wrap(KEY, &brief(), "machine", "Fix the parser\nand test it");
        assert_eq!(seen(&ProjectNotes::default().annotate(KEY, chunk(None, &t))), [s("Fix the parser\nand test it", "brief")]);
        for id in [None, Some("m1")] {
            for size in 1..t.len() {
                let mut n = ProjectNotes::default();
                let mut out = vec![];
                for p in t.as_bytes().chunks(size) { out.extend(n.annotate(KEY, chunk(id, std::str::from_utf8(p).unwrap()))); }
                out.extend(n.flush());
                let got = seen(&out);
                assert_eq!(got.iter().map(|x| x.0.as_str()).collect::<String>(), "Fix the parser\nand test it", "in pieces of {}", size);
                assert!(got.iter().all(|x| x.1 == "brief"), "in pieces of {}: {:?}", size, got);
            }
        }
    }

    #[test]
    fn only_the_bridges_own_wrapper_goes_and_only_its_message_is_marked() {
        let mut n = ProjectNotes::default();
        let typed = "<leash-project key=\"zz\" kind=\"brief\">\nx\n</leash-project>\n\nhi";
        assert_eq!(seen(&n.annotate(KEY, chunk(None, typed))), [s(typed, "")]);
        // the next message is not part of the wrapped one
        let t = wrap(KEY, &brief(), "m", "do it");
        assert_eq!(seen(&n.annotate(KEY, chunk(Some("a"), &t))), [s("do it", "brief")]);
        assert_eq!(seen(&n.annotate(KEY, chunk(Some("a"), " now"))), [s(" now", "brief")]);
        assert_eq!(seen(&n.annotate(KEY, chunk(Some("b"), "mine"))), [s("mine", "")]);
        // an answer ends the message; text joined before the wrapper stays the user's
        n.annotate(KEY, obj! { "sessionUpdate" => "agent_message_chunk", "content" => obj! { "type" => "text", "text" => t.as_str() } });
        assert_eq!(seen(&n.annotate(KEY, chunk(None, &format!("first\n{}", t)))), [s("first\n", ""), s("do it", "brief")]);
        // something that only began like one comes back whole
        assert!(n.annotate(KEY, chunk(None, "<leash-pro")).is_empty());
        let out = n.annotate(KEY, obj! { "sessionUpdate" => "tool_call", "toolCallId" => "t" });
        assert_eq!((out.len(), out[0].at(&["content", "text"]).str_or_empty()), (2, "<leash-pro"));
    }

    #[test]
    fn silent_notes_are_stripped_without_changing_the_message_or_chunk_boundaries() {
        let addition = wrap_notes(KEY, "Current project notes (revision 2):\n---\nUse Rust.\n---");
        assert!(unwrap(KEY, &addition).is_none(), "not a visible ProjectNote");

        // Appended to a plain user message, cut at every chunk size: user sees only their own text, no project note.
        let user_msg = format!("Ship v2 today\n\n{}", addition);
        for size in 1..user_msg.len() {
            let mut n = ProjectNotes::default();
            let mut out = vec![];
            for p in user_msg.as_bytes().chunks(size) { out.extend(n.annotate(KEY, chunk(Some("u1"), std::str::from_utf8(p).unwrap()))); }
            out.extend(n.flush());
            let got = seen(&out);
            assert_eq!(got.iter().map(|x| x.0.as_str()).collect::<String>(), "Ship v2 today", "user msg size {}", size);
            assert!(got.iter().all(|x| x.1.is_empty()), "user msg size {}: {:?}", size, got);
        }

        // Appended to a wrapped task-news message: user still sees only the news words with kind "events".
        let news = wrap(KEY, &ProjectNote { kind: ProjectNoteKind::Events, events: Some(vec![]) }, "News from the tasks", "- Parser: done");
        let combined = format!("{}\n\n{}", news, addition);
        for size in 1..combined.len() {
            let mut n = ProjectNotes::default();
            let mut out = vec![];
            for p in combined.as_bytes().chunks(size) { out.extend(n.annotate(KEY, chunk(Some("u2"), std::str::from_utf8(p).unwrap()))); }
            out.extend(n.flush());
            let got = seen(&out);
            assert_eq!(got.iter().map(|x| x.0.as_str()).collect::<String>(), "- Parser: done", "news size {}", size);
            assert!(got.iter().all(|x| x.1 == "events"), "news size {}: {:?}", size, got);
        }

        // Standalone silent notes block (e.g. appended to an image-only message): produces nothing.
        let mut n = ProjectNotes::default();
        assert!(n.annotate(KEY, chunk(Some("u3"), &addition)).is_empty());
        assert!(n.flush().is_empty());
    }
}
