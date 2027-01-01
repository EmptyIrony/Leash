//! Extensions: MCP servers of the user's own that the bridge serves to the conversations it creates, each with an
//! optional skill text for the agent. Their code lives outside this repository, in ~/.leash/extensions/<name>/index.mjs,
//! and runs in the sidecar on the bridge's Bun (sidecar.rs); an extension is on when config.json names it.
//!
//!   agent on this computer (agy, Codex) ── stdio ─▶ mcp-relay ── HTTP on 127.0.0.1, a key per conversation ─▶ bridge ─▶ extension
//!   agent on another computer (Claude Code over SSH) ── mcp/message (MCP over ACP) ─────────────────────▶ bridge ─▶ extension
//!
//! Either way the extension's code and secrets stay with the bridge: the agent sees tools, never a token. Whether a
//! conversation gets an extension is decided when it is created (attach), and kept for its reloads. The bridge has two
//! of its own: "team" (team.rs here), the tools that let an agent pass a thread on, and "project" (project.rs), those
//! a project's coordinator hands work out with.

use crate::json::Value;
use crate::rt::Cancel;
use std::sync::Arc;

mod host;
mod listener;
pub(crate) mod patience;
pub mod relay;
mod sidecar;
mod project;
mod team;
#[cfg(test)]
pub(crate) mod tests;

pub use host::{ExtensionHost, HostOptions};
pub use sidecar::Sidecar;
pub use project::ProjectExtension;
pub use team::TeamExtension;

/// Revision of the stateless MCP the bridge speaks over ACP.
pub const MCP_VERSION: &str = crate::phone::MCP_VERSION;
/// Revisions of the session-ful protocol a stdio client may open with initialize; another one gets the newest.
pub const STDIO_VERSIONS: [&str; 3] = ["2025-06-18", "2025-03-26", "2024-11-05"];
const META_SERVER_INFO: &str = "io.modelcontextprotocol/serverInfo";
const TOOL_KEYS: [&str; 7] = ["name", "title", "description", "inputSchema", "outputSchema", "annotations", "_meta"];
const MAX_REMEMBERED: usize = 500;
/// Names of the bridge's own servers.
pub const RESERVED: [&str; 4] = ["team", "project", crate::workspace::WORKSPACE_SERVER, crate::workspace::LOCAL_MCP_SERVER];

/// What attach() learns about a conversation about to be created.
pub struct AttachCtx<'a> { pub agent_id: &'a str, pub agent_label: &'a str, pub cwd: &'a str, pub thread: bool,
    /// it is created for the coordinator of this project
    pub project: Option<&'a str>, pub client_id: Option<&'a str>,
    /// it is forked off this conversation (an undo that needs a new conversation keeps its system prompt)
    pub forked_from: Option<&'a str>,
    /// desktop peer local workspace chosen for this conversation (None for normal cloud/bridge conversations)
    pub workspace: Option<&'a crate::protocol::SessionWorkspaceRef> }

/// The conversation that instructions are for.
pub struct InstructionsCtx<'a> {
    pub hub_id: &'a str,
    /// It is being loaded; None on create and fork.
    pub session_id: Option<&'a str>,
    pub forked_from: Option<&'a str>,
    /// The provider still has the last request of that conversation in its prompt cache, which other instructions would
    /// make useless.
    pub cached: bool,
}

/// A mutating tool call asking the conversation's hub for approval through the bridge's native permission flow
/// (the same `session/request_permission` card, session permission mode and Turbo rules an agent's own tool call uses).
#[derive(Clone, Debug)]
pub struct PermissionAsk {
    pub hub_id: String,
    pub agent_id: String,
    pub session_id: Option<String>,
    /// What `allow_always` remembers for this conversation (e.g. `leash_workspace:Write`).
    pub tool_key: String,
    /// ACP `toolCall` metadata: title, kind, status, rawInput (already redacted and bounded by the caller).
    pub tool_call: Value,
    /// The call, for a tool that may ask in a mode that would let it run unseen (workspace/risk/mod.rs). Only
    /// Antigravity's Auto looks for its risk.
    pub call: Option<crate::workspace::risk::Call>,
    /// A tool that only reads: without a risk that counts, no mode asks about it or refuses it.
    pub reads: bool,
    pub cancel: Cancel,
}

/// The answer to a `PermissionAsk`. `Deny` means the tool must not run; an `Err` from the function means approval
/// could not be asked or was cancelled (both fail closed).
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum PermissionDecision {
    /// Allowed: once, by the session's permission mode / Turbo, or by an earlier `allow_always`.
    Allow,
    /// Allowed and remembered as `allow_always` for this conversation and `tool_key`.
    AllowAlways,
    /// Explicitly refused; the text is shown to the model.
    Deny(String),
}

/// The hub's native approval gate, wired by serve.rs; `None` means no gate is available and mutating tools fail closed.
pub type PermissionFn = Arc<dyn Fn(PermissionAsk) -> Result<PermissionDecision, String> + Send + Sync>;

/// Who calls a tool.
pub struct CallCtx<'a> {
    pub binding: &'a Value,
    pub agent_id: &'a str,
    pub session_id: Option<&'a str>,
    pub cwd: &'a str,
    pub hub_id: &'a str,
    /// Set when the bridge has a hub approval gate; extensions that run mutating tools on the bridge's behalf ask it.
    pub permission: Option<PermissionFn>,
}

/// One extension. Errors are text the log (or, for call, the agent) reads.
pub trait Extension: Send + Sync {
    fn name(&self) -> &str;
    fn title(&self) -> &str;
    /// A binding (plain JSON, kept with the conversation), or null: not this one. true means {}.
    fn attach(&self, cx: &AttachCtx) -> Result<Value, String>;
    /// The skill text, for the agent's system prompt where it takes one.
    fn instructions(&self, _binding: &Value) -> Result<Option<String>, String> { Ok(None) }
    /// The same, when the extension also needs to know which conversation it is for.
    fn instructions_for(&self, binding: &Value, _cx: &InstructionsCtx) -> Result<Option<String>, String> { self.instructions(binding) }
    /// The conversation opened with `binding` and `instructions` got its id.
    fn bound(&self, _binding: &Value, _hub_id: &str, _session_id: &str, _instructions: Option<&str>) {}
    /// MCP tool definitions; only these can be called.
    fn tools(&self, binding: &Value) -> Result<Vec<Value>, String>;
    /// A string is the tool's text; {content, isError} is passed on; anything else is shown as JSON.
    fn call(&self, tool: &str, args: &Value, cx: &CallCtx, cancel: &Cancel) -> Result<Value, String>;
    /// Whether a saved binding may still be served to a conversation of this hub/agent when it is resumed
    /// (`declarations`). The default keeps every existing extension unchanged; an extension whose policy can
    /// narrow after a session was bound (the workspace allowlist) overrides it so resuming never re-attaches
    /// something the current configuration no longer allows.
    fn allows(&self, _hub_id: &str, _agent_id: &str, _binding: &Value) -> bool { true }
    /// Nobody goes on with this conversation any more: its project was archived, or all of it was undone. With `gone` only
    /// its end was undone, and `gone` tells whether a text was in there; the rest goes on, in the conversation `heir` if
    /// there is one.
    fn abandoned(&self, _hub_id: &str, _session_id: &str, _gone: Option<&dyn Fn(&str) -> bool>, _heir: Option<&str>) {}
    fn close(&self) {}
}

pub(crate) fn text_result(t: &str, is_error: bool) -> Value {
    obj! { "resultType" => "complete", "content" => arr![obj! { "type" => "text", "text" => t }], "isError" => is_error }
}

/// A tool's answer as an MCP result.
pub(crate) fn to_result(r: &Value) -> Value {
    if let Some(t) = r.as_str() { return text_result(t, false); }
    if r.is_object() && r.get("content").is_array() {
        let mut out = obj! { "resultType" => "complete", "content" => r.get("content").clone() };
        if r.has("structuredContent") { out.set("structuredContent", r.get("structuredContent").clone()); }
        out.set("isError", r.get("isError").as_bool() == Some(true));
        return out;
    }
    text_result(&r.to_json_pretty_indent(1), false)
}

/// Only MCP's keys of a tool, with an empty input schema where it has none (first, as `{inputSchema, ...t}` puts it).
pub(crate) fn clean_tool(t: &Value) -> Option<Value> {
    t.get("name").as_str()?;
    let mut out = obj! { "inputSchema" => obj! { "type" => "object", "properties" => Value::object() } };
    for k in TOOL_KEYS { if t.has(k) { out.set(k, t.get(k).clone()); } }
    Some(out)
}
