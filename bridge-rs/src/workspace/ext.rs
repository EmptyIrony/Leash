//! The bridge's own extension "workspace": conversations on a bridge that has a remote workspace configured get that
//! machine's workspace tools (Read, Write, Edit, Glob, Grep, Bash) through ExtensionHost, the same way they get the
//! Team's or Project's tools. The bridge holds the URL and the Bearer token; the agent only sees tool definitions and
//! results, never the token.
//!
//! Mutating workspace tools (`Write`, `Edit`, `Bash`) ask the hub's native approval gate before they reach the remote
//! machine; `Read`, `Glob` and `Grep` do not. The gate is the same `session/request_permission` pending card (and the
//! same session permission mode / Turbo / allow-always rules) used for an agent's own tool calls. If approval is
//! denied, cancelled, unavailable or fails, the remote machine is never called.

use super::agentcfg::prompt_appendix_for;
use super::client::RemoteWorkspaceClient;
use super::WORKSPACE_SERVER;
use crate::ext::{AttachCtx, CallCtx, Extension, PermissionAsk, PermissionDecision};
use crate::json::Value;
use crate::rt::Cancel;
use std::sync::Arc;

/// Longest string kept in a permission request's `rawInput` (the full arguments still go to the remote machine).
const MAX_PERMISSION_STRING: usize = 2000;
/// Longest command/path preview in a permission request's `title`.
const MAX_TITLE_CHARS: usize = 120;

pub struct WorkspaceExtension {
    client: Arc<RemoteWorkspaceClient>,
    /// agent ids to attach to; None: every agent that takes an MCP server from the bridge
    agents: Option<Vec<String>>,
}

/// Read-only tools run without an approval card. Everything else (the mutating Write/Edit/Bash, and any unknown tool)
/// is gated, so a new tool cannot slip through ungated by default.
fn is_read_only_tool(tool: &str) -> bool { matches!(tool, "Read" | "Glob" | "Grep") }

fn clip_chars(s: &str, max: usize) -> String {
    if s.chars().count() <= max { return s.to_string(); }
    let mut out: String = s.chars().take(max).collect();
    out.push('…');
    out
}

fn command_preview(command: &str) -> String {
    let one_line = command.split_whitespace().collect::<Vec<_>>().join(" ");
    if one_line.is_empty() { "(empty command)".into() } else { clip_chars(&one_line, MAX_TITLE_CHARS) }
}

impl WorkspaceExtension {
    pub fn new(client: Arc<RemoteWorkspaceClient>, agents: Option<Vec<String>>) -> WorkspaceExtension {
        WorkspaceExtension { client, agents }
    }

    pub fn client(&self) -> &Arc<RemoteWorkspaceClient> { &self.client }

    fn serves(&self, agent_id: &str) -> bool {
        match &self.agents {
            None => true,
            Some(list) => list.iter().any(|a| a == agent_id),
        }
    }

    /// The `toolCall` a native approval card shows: a descriptive title, the ACP kind (`edit` or `execute`), and the
    /// arguments redacted of the workspace token and bounded in size.
    fn permission_tool_call(&self, tool: &str, args: &Value) -> Value {
        let kind = if tool == "Bash" { "execute" } else { "edit" };
        let path = args.get("path").as_str().map(str::trim).filter(|p| !p.is_empty())
            .map(|p| clip_chars(&self.client.redact(p), MAX_TITLE_CHARS));
        let title = match tool {
            "Write" | "Edit" => format!("{} {}", tool, path.as_deref().unwrap_or("(unknown path)")),
            "Bash" => format!("Run {}", command_preview(&self.client.redact(args.get("command").as_str().unwrap_or("")))),
            _ => format!("Run {}", tool),
        };
        let mut tc = obj! {
            "toolCallId" => format!("workspace-{}", crate::crypto::uuid()),
            "name" => tool,
            "title" => title,
            "kind" => kind,
            "status" => "pending",
            "rawInput" => self.redact_capped(args),
        };
        if let (Some(p), true) = (path, matches!(tool, "Write" | "Edit")) {
            tc.set("locations", arr![obj! { "path" => p }]);
        }
        tc
    }

    /// Every string in the permission payload with the workspace token replaced by `[redacted]`, and over-long strings
    /// clipped with a marker so a giant `Write` never becomes a giant card. Redaction happens before clipping so a
    /// token split at the clipping point cannot leak a fragment of it.
    fn redact_capped(&self, v: &Value) -> Value {
        match v {
            Value::Null => Value::Null,
            Value::Bool(b) => Value::Bool(*b),
            Value::Number(n) => Value::Number(*n),
            Value::String(s) => {
                let redacted = self.client.redact(s);
                let total = redacted.chars().count();
                if total > MAX_PERMISSION_STRING {
                    let mut kept: String = redacted.chars().take(MAX_PERMISSION_STRING).collect();
                    kept.push_str(&format!("\n… [truncated; {} characters total]", total));
                    Value::from(kept)
                } else {
                    Value::from(redacted)
                }
            }
            Value::Array(items) => Value::Array(items.iter().map(|x| self.redact_capped(x)).collect()),
            Value::Object(map) => {
                let mut out = crate::json::Map::new();
                for (k, x) in map.iter() { out.insert(self.client.redact(k), self.redact_capped(x)); }
                Value::Object(out)
            }
        }
    }

    /// Gate a mutating tool through the hub's native approval flow. Every non-allow answer fails closed with a clear
    /// tool error, so the remote workspace is never called without approval.
    fn approve(&self, tool: &str, args: &Value, cx: &CallCtx, cancel: &Cancel) -> Result<(), String> {
        if is_read_only_tool(tool) { return Ok(()); }
        let Some(permission) = cx.permission.clone() else {
            return Err(format!("{} was not run: the bridge has no approval gate wired for this conversation", tool));
        };
        if cancel.is_cancelled() { return Err(format!("{} was not run: the call was cancelled before approval", tool)); }
        let ask = PermissionAsk {
            hub_id: cx.hub_id.to_string(),
            agent_id: cx.agent_id.to_string(),
            session_id: cx.session_id.map(String::from),
            tool_key: format!("{}:{}", WORKSPACE_SERVER, tool),
            tool_call: self.permission_tool_call(tool, args),
            cancel: cancel.clone(),
        };
        match permission(ask) {
            Ok(PermissionDecision::Allow) | Ok(PermissionDecision::AllowAlways) => Ok(()),
            Ok(PermissionDecision::Deny(reason)) => Err(format!("{} was not run: {}", tool, reason)),
            Err(e) => Err(format!("{} was not run: {}", tool, e)),
        }
    }
}

impl Extension for WorkspaceExtension {
    fn name(&self) -> &str { WORKSPACE_SERVER }
    fn title(&self) -> &str { "Leash Remote Workspace" }

    /// Opt-in is the bridge configuration itself: the extension only exists when serve.rs found a workspace configured,
    /// and an optional `agents` list narrows it further. The binding carries the agent id, never the URL or token.
    fn attach(&self, cx: &AttachCtx) -> Result<Value, String> {
        if !self.serves(cx.agent_id) { return Ok(Value::Null); }
        Ok(obj! { "agent" => cx.agent_id })
    }

    fn instructions(&self, binding: &Value) -> Result<Option<String>, String> {
        Ok(Some(prompt_appendix_for(binding.get("agent").str_or_empty())))
    }

    fn tools(&self, _binding: &Value) -> Result<Vec<Value>, String> {
        match self.client.list_tools() {
            Ok(tools) if !tools.is_empty() => Ok(tools),
            // Auth rejections fail closed so ExtensionHost logs the misconfiguration and exposes no tools.
            Err(e) if e.contains("refused the bridge's token") || e.contains("HTTP 401") || e.contains("HTTP 403") => Err(e),
            // Transient cold-start unreachability (Windows asleep / tunnel peer not yet connected) falls back
            // to the built-in schemas so the agent does not cache an empty tool list; tools/call still reports
            // the live error until the peer connects.
            Ok(_) | Err(_) => Ok(super::default_tool_definitions()),
        }
    }

    fn call(&self, tool: &str, args: &Value, cx: &CallCtx, cancel: &Cancel) -> Result<Value, String> {
        self.approve(tool, args, cx, cancel)?;
        self.client.call_tool(tool, args, cancel)
    }

    /// A resumed session only gets the workspace again when the current configuration still allows this agent
    /// (e.g. after `workspace.agents` was narrowed to exclude it).
    fn allows(&self, _hub_id: &str, agent_id: &str, _binding: &Value) -> bool { self.serves(agent_id) }
}
