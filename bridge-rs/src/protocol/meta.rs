//! What the bridge adds to the agents' ACP content: `_meta.leash` on the updates it records (and on a permission
//! request's `toolCall`). The update around it stays loose ACP JSON; this object is the bridge's own and typed.
//!
//! Every update a phone gets passes through here (the streaming hot path), so the bridge writes these straight into the
//! update's JSON ([`LeashMeta::write_into`], held to serde by a test) instead of printing and reparsing them, and the apps
//! read one only when an update has `_meta.leash`.

use super::{Count, ProjectNote};
use crate::json::{Map, Value};
use serde::{Deserialize, Serialize};
use typeshare_annotation::typeshare;

/// `_meta.leash` on an ACP update: what the bridge knows about it that the agent did not say. Every field is absent
/// unless it applies (flags are never `false`).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct LeashMeta {
    /// The bridge made this update, not the agent: its echo of a prompt, a "!" shell command, a notice, a subagent's start.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub synthetic: Option<bool>,
    /// A "!" shell command (with `synthetic`): not the user's message to the agent.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub shell: Option<bool>,
    /// The notice that the start of the conversation (or of a subagent's, with `subagent`) is not in this snapshot.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub history_truncated: Option<bool>,
    /// The subagent (child session) whose conversation this belongs to; the update is filed under its root conversation.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub subagent: Option<String>,
    /// The connection that sent the prompt this echoes (`team` for the Team board).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub client_id: Option<String>,
    /// The id its app gave the prompt this echoes (`PromptParams.id`, `ShellParams.id`).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub prompt_id: Option<String>,
    /// A tool event's notes, over everything the agent sent for that tool call.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tool: Option<ToolNote>,
    /// A prompt in a project's conversation that the user did not type there.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub project: Option<ProjectNote>,
}

/// What the bridge works out once about a tool call (hub/toolnotes.rs), so the apps need not: numbers and kinds.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct ToolNote {
    /// The file it changed.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub edited_path: Option<String>,
    /// Its diffs' added and removed lines.
    pub adds: Count,
    pub dels: Count,
    /// It wrote that file from nothing.
    pub created: bool,
    /// It ran a git commit (and finished).
    pub commit: bool,
}

impl LeashMeta {
    /// Made by the bridge.
    pub fn synthetic() -> Self { LeashMeta { synthetic: Some(true), ..Default::default() } }

    /// `{leash: ...}`: an update's whole `_meta` when the bridge makes the update.
    pub fn meta(&self) -> Value {
        let mut m = Map::new();
        m.insert("leash", self.to_value());
        Value::Object(m)
    }

    /// As `protocol::to_value` would write it, built directly (a test holds them equal).
    pub fn to_value(&self) -> Value {
        let mut m = Map::new();
        self.write_into(&mut m);
        Value::Object(m)
    }

    /// Sets this object's fields on an existing `_meta.leash`, keeping the keys it has (`{...leash, ...self}`).
    pub fn write_into(&self, m: &mut Map) {
        if let Some(b) = self.synthetic { m.insert("synthetic", b); }
        if let Some(b) = self.shell { m.insert("shell", b); }
        if let Some(b) = self.history_truncated { m.insert("historyTruncated", b); }
        if let Some(s) = &self.subagent { m.insert("subagent", s.as_str()); }
        if let Some(s) = &self.client_id { m.insert("clientId", s.as_str()); }
        if let Some(s) = &self.prompt_id { m.insert("promptId", s.as_str()); }
        if let Some(t) = &self.tool { m.insert("tool", t.to_value()); }
        // rare (one per prompt from a project), so serde writes it
        if let Some(p) = &self.project { m.insert("project", super::to_value(p)); }
    }

    /// `u` with these fields merged into its `_meta.leash` (`{...u, _meta: {...meta, leash: {...meta.leash, ...self}}}`),
    /// in place: a `_meta` or `leash` that is not an object becomes one.
    pub fn merged_into(&self, mut u: Value) -> Value {
        let o = u.obj_mut();
        if !o.contains_key("_meta") { o.insert("_meta", Value::object()); }
        let meta = o.get_mut("_meta").expect("set above").obj_mut();
        if !meta.contains_key("leash") { meta.insert("leash", Value::object()); }
        self.write_into(meta.get_mut("leash").expect("set above").obj_mut());
        u
    }
}

impl ToolNote {
    /// As `protocol::to_value` would write it, built directly.
    pub fn to_value(&self) -> Value {
        let mut n = Map::new();
        if let Some(p) = &self.edited_path { n.insert("editedPath", p.as_str()); }
        n.insert("adds", self.adds);
        n.insert("dels", self.dels);
        n.insert("created", self.created);
        n.insert("commit", self.commit);
        Value::Object(n)
    }
}
