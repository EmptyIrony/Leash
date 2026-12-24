//! Clipping, a turn's summary, attachments as prompt blocks, and the words that ask for a handoff note.

use crate::json::Value;
use crate::protocol::{TeamAttachment, TeamImage};
use crate::text::{js_len, js_slice, js_trim};
use std::sync::Arc;

/// The longest text a record keeps of what was said.
pub const MAX_TEXT: usize = 8000;
/// The client ids of the bridge's own prompts (a turn's summary leaves them out of what the user said).
pub const TEAM_CLIENT: &str = "team";
pub const PROJECT_CLIENT: &str = "project";

/// String(s ?? '').trim(), cut to n (UTF-16 units) with an ellipsis.
pub fn clip(s: &Value, n: usize) -> String {
    let raw = if s.is_null() { String::new() } else { s.to_js_string() };
    clip_str(&raw, n)
}

pub fn clip_str(s: &str, n: usize) -> String {
    let t = js_trim(s);
    if js_len(t) > n { format!("{}…", js_slice(t, 0, Some(n))) } else { t.to_string() }
}

/// The first line with something on it, clipped.
pub fn first_line(s: &str, n: usize) -> String {
    let t = js_trim(s);
    clip_str(t.split('\n').find(|l| !js_trim(l).is_empty()).unwrap_or(""), n)
}

pub fn key(agent: &str, session_id: &str) -> String { format!("{} {}", agent, session_id) }

pub fn within(p: &str, root: &str) -> bool {
    p == root || p.starts_with(&if root.ends_with('/') { root.to_string() } else { format!("{}/", root) })
}

pub fn basename(uri: &str) -> String {
    let t = uri.trim_end_matches(['/', '\\']);
    t.rsplit(['/', '\\']).next().unwrap_or("").to_string()
}

/// Pictures and attached files that go with something you say in a thread (or a hand-over), as ACP prompt blocks, and
/// what the timeline keeps of them: the files' names and places and how many pictures, never the pictures.
pub struct Extra { pub blocks: Vec<Value>, pub seen: Value }

pub fn extra_blocks(images: &[TeamImage], attachments: &[TeamAttachment]) -> Extra {
    let imgs: Vec<&TeamImage> = images.iter().filter(|i| !i.data.is_empty()).collect();
    let atts: Vec<&TeamAttachment> = attachments.iter().filter(|a| !a.uri.is_empty()).collect();
    let name_of = |a: &TeamAttachment| a.name.clone().filter(|n| !n.is_empty()).unwrap_or_else(|| basename(&a.uri));
    let mut blocks: Vec<Value> = imgs.iter().map(|i| {
        let mime = i.mime_type.clone().filter(|m| !m.is_empty()).unwrap_or_else(|| "image/jpeg".into());
        obj! { "type" => "image", "mimeType" => mime, "data" => i.data.as_str() }
    }).collect();
    for a in &atts {
        let mut b = obj! { "type" => "resource_link", "uri" => a.uri.as_str(), "name" => name_of(a) };
        if let Some(m) = a.mime_type.as_deref().filter(|m| !m.is_empty()) { b.set("mimeType", m); }
        if let Some(n) = a.size { b.set("size", n as f64); }
        blocks.push(b);
    }
    let files: Vec<Value> = atts.iter().map(|a| {
        let mut f = obj! { "name" => name_of(a), "uri" => a.uri.as_str() };
        if let Some(n) = a.size { f.set("size", n as f64); }
        f
    }).collect();
    let mut seen = Value::object();
    if !files.is_empty() { seen.set("files", files); }
    if !imgs.is_empty() { seen.set("images", imgs.len()); }
    Extra { blocks, seen }
}

/// What one turn of a conversation said: what the user typed (not what the bridge sent), the agent's last answer (its
/// text after its last tool call), how many tools it ran. Subagents and thoughts are left out.
#[derive(Debug, PartialEq)]
pub struct TurnSummary { pub you: String, pub reply: String, pub tools: usize }

/// A turn read one update at a time, for that.
#[derive(Default, Clone, Debug)]
pub struct TurnReader { you: Vec<String>, reply: String, all: String, pub tools: usize }

impl TurnReader {
    pub fn take(&mut self, u: &Value) {
        if u.at(&["_meta", "leash", "subagent"]).truthy() { return; }
        let text = || u.at(&["content", "text"]).to_js_string();
        let is_text = u.at(&["content", "type"]).as_str() == Some("text");
        match u.get("sessionUpdate").as_str() {
            Some("user_message_chunk") if is_text && typed(u) => self.you.push(text()),
            Some("tool_call") => { self.tools += 1; self.reply.clear(); }
            Some("agent_message_chunk") if is_text => { let t = text(); self.reply.push_str(&t); self.all.push_str(&t); }
            _ => {}
        }
    }
    /// What the user typed since this was last asked.
    pub fn take_you(&mut self) -> String { js_trim(&std::mem::take(&mut self.you).join("\n")).to_string() }
    pub fn reply(&self) -> &str { js_trim(if self.reply.is_empty() { &self.all } else { &self.reply }) }
}

/// The echo of a prompt that came from a client, not from the bridge itself.
pub fn typed(u: &Value) -> bool {
    u.at(&["_meta", "leash", "synthetic"]).truthy() && !u.at(&["_meta", "leash", "project"]).truthy() && !matches!(u.at(&["_meta", "leash", "clientId"]).as_str(), Some(TEAM_CLIENT | PROJECT_CLIENT))
}

pub fn turn_summary(events: &[(u64, Arc<Value>)], since: u64) -> TurnSummary {
    let mut r = TurnReader::default();
    for (seq, u) in events { if *seq > since { r.take(u); } }
    TurnSummary { you: r.take_you(), reply: r.reply().to_string(), tools: r.tools }
}

/// What the agent that has a piece of work is asked when you hand it over.
pub fn note_request(to: &str, question: &str, same_computer: bool, self_: bool) -> String {
    if self_ {
        return [
            format!("[Leash] The user is moving this work to a fresh conversation of yours, to start over with a clean context.{}", if question.is_empty() { String::new() } else { format!(" What they want from it: {}", question) }),
            "Stop here and reply with a handoff note for that conversation, which will not see this one: the goal, what you did and what is left, the files and branch involved, decisions made and why, and anything open or uncertain.".into(),
            "Do not start anything else. Your reply is passed on as it is; this conversation stays as it is.".into(),
        ].join("\n");
    }
    [
        format!("[Leash] The user is handing this work over to {}.{}", to, if question.is_empty() { String::new() } else { format!(" What they want {} to do: {}", to, question) }),
        format!("Stop here and reply with a handoff note for {}: the goal, what you did and what is left, the files and branch involved, and anything open or uncertain{}.", to, if question.is_empty() { "" } else { ", including the question above" }),
        if same_computer { format!("{} works in the same folder on this computer and sees your changes as they are.", to) }
        else { format!("{} works on another computer and cannot see uncommitted changes: commit your work to a branch and push it first, and name the branch in the note.", to) },
        "Do not start anything else. Your reply is passed on as it is; your conversation rests until the work comes back to you.".into(),
    ].join("\n")
}
