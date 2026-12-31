//! The bridge's own extension "workspace": provides remote workspace tools (`Read`, `Write`, `Edit`, `Glob`, `Grep`,
//! `Bash`, plus `ReadSkill` when local Skills are enabled) through `ExtensionHost`.
//!
//! Two backing modes are supported cleanly without conflicting with cloud/bridge sessions:
//! 1. **Per-session desktop peer (`mode: "peer"`)**: chosen explicitly when a conversation is created on a connected
//!    desktop client (`session/new` with `workspace: { peerId, root, ... }`). Calls are forwarded over that desktop's
//!    existing authenticated WebSocket via [`WorkspacePeers`]. Cloud conversations have no `workspace` binding and
//!    never attach this extension.
//! 2. **Static bridge workspace (`mode: "static"`)**: legacy/headless PR #6 mode configured via `config.json`
//!    `"workspace": {"url", "token", ...}` backed by [`RemoteWorkspaceClient`].
//!
//! Mutating workspace tools (`Write`, `Edit`, `Bash`) ask the hub's native approval gate before reaching the remote
//! machine; read-only tools (`Read`, `Glob`, `Grep`, `ReadSkill`) run directly.

use super::agentcfg::prompt_appendix_for;
use super::client::RemoteWorkspaceClient;
use super::peer::{filter_skills, peer_workspace_instructions, read_skill_tool_schema, WorkspacePeers};
use super::WORKSPACE_SERVER;
use crate::ext::{AttachCtx, CallCtx, Extension, PermissionAsk, PermissionDecision};
use crate::json::Value;
use crate::protocol::WorkspaceRequestKind;
use crate::rt::Cancel;
use std::sync::Arc;

/// Longest non-command string kept in a permission request's `rawInput` (the full arguments still go to the remote machine).
const MAX_PERMISSION_STRING: usize = 2000;
/// Maximum Bash command length accepted for an approval card: commands are never clipped in the card so a tail
/// action cannot be hidden, and oversized commands are refused before asking.
const MAX_BASH_APPROVAL_CHARS: usize = 65_536;
/// Longest command/path preview in a permission request's `title`.
const MAX_TITLE_CHARS: usize = 120;
const PEER_TOOL_TIMEOUT_MS: u64 = 120_000;
const PEER_BASH_MAX_TIMEOUT_MS: u64 = 610_000;

pub struct WorkspaceExtension {
    client: Option<Arc<RemoteWorkspaceClient>>,
    /// Agent ids allowed for the static `client`; None allows every agent.
    agents: Option<Vec<String>>,
    /// Dynamic WebSocket desktop peers (always available on a running bridge).
    peers: Option<Arc<WorkspacePeers>>,
}

/// Read-only tools run without an approval card. Everything else (mutating Write/Edit/Bash, and any unknown tool)
/// is gated, so a new tool cannot slip through ungated by default.
pub(crate) fn is_read_only_tool(tool: &str) -> bool { matches!(tool, "Read" | "Glob" | "Grep" | "ReadSkill") }

/// Known mutating tools served by `WORKSPACE_SERVER` (used to validate unattributed `mcp_<server>_<tool>` names).
pub(crate) fn is_known_mutating_tool(tool: &str) -> bool { matches!(tool, "Write" | "Edit" | "Bash") }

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
    /// Static remote workspace (PR #6 CLI/config mode).
    pub fn new(client: Arc<RemoteWorkspaceClient>, agents: Option<Vec<String>>) -> WorkspaceExtension {
        WorkspaceExtension { client: Some(client), agents, peers: None }
    }

    /// Full workspace extension: supports per-session desktop peers over WebSocket, plus an optional static fallback.
    pub fn with_peers(
        client: Option<Arc<RemoteWorkspaceClient>>,
        agents: Option<Vec<String>>,
        peers: Arc<WorkspacePeers>,
    ) -> WorkspaceExtension {
        WorkspaceExtension { client, agents, peers: Some(peers) }
    }

    pub fn client(&self) -> Option<&Arc<RemoteWorkspaceClient>> { self.client.as_ref() }

    fn serves_static(&self, agent_id: &str) -> bool {
        if self.client.is_none() { return false; }
        match &self.agents {
            None => false,
            Some(list) => list.iter().any(|a| a == agent_id),
        }
    }

    fn redact(&self, s: &str) -> String {
        match &self.client {
            Some(c) => c.redact(s),
            None => s.to_string(),
        }
    }

    fn allowed_skills(binding: &Value) -> Option<Vec<String>> {
        let arr = binding.get("skills").as_array()?;
        Some(arr.iter().filter_map(|v| v.as_str().map(String::from)).collect())
    }

    /// The `toolCall` a native approval card shows: a descriptive title, the ACP kind (`edit` or `execute`), and the
    /// arguments redacted of any static workspace token and bounded in size.
    fn permission_tool_call(&self, tool: &str, args: &Value) -> Value {
        let kind = if matches!(tool, "Write" | "Edit") { "edit" } else { "execute" };
        let path = args.get("path").as_str().map(str::trim).filter(|p| !p.is_empty())
            .map(|p| clip_chars(&self.redact(p), MAX_TITLE_CHARS));
        let title = match tool {
            "Write" | "Edit" => format!("{} {}", tool, path.as_deref().unwrap_or("(unknown path)")),
            "Bash" => format!("Run {}", command_preview(&self.redact(args.get("command").as_str().unwrap_or("")))),
            _ => format!("Run {}", tool),
        };
        let raw_input = if tool == "Bash" {
            self.redact_bash_input(args)
        } else {
            self.redact_capped(args)
        };
        let mut tc = obj! {
            "toolCallId" => format!("workspace-{}", crate::crypto::uuid()),
            "name" => tool,
            "title" => title,
            "kind" => kind,
            "status" => "pending",
            "rawInput" => raw_input,
        };
        if let (Some(p), true) = (path, matches!(tool, "Write" | "Edit")) {
            tc.set("locations", arr![obj! { "path" => p }]);
        }
        tc
    }

    /// Redacts Bash `rawInput` without clipping `"command"` so the user always sees the full shell command they approve.
    fn redact_bash_input(&self, args: &Value) -> Value {
        let Value::Object(map) = args else { return self.redact_capped(args); };
        let mut out = crate::json::Map::new();
        for (k, x) in map.iter() {
            let rk = self.redact(k);
            let rv = if k == "command" {
                match x {
                    Value::String(s) => Value::from(self.redact(s)),
                    other => self.redact_capped(other),
                }
            } else {
                self.redact_capped(x)
            };
            out.insert(rk, rv);
        }
        Value::Object(out)
    }

    fn redact_capped(&self, v: &Value) -> Value {
        match v {
            Value::Null => Value::Null,
            Value::Bool(b) => Value::Bool(*b),
            Value::Number(n) => Value::Number(*n),
            Value::String(s) => {
                let redacted = self.redact(s);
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
                for (k, x) in map.iter() { out.insert(self.redact(k), self.redact_capped(x)); }
                Value::Object(out)
            }
        }
    }

    /// Gate a mutating tool through the hub's native approval flow. Every non-allow answer fails closed with a clear
    /// tool error, so the remote workspace is never called without approval.
    fn approve(&self, tool: &str, args: &Value, cx: &CallCtx, cancel: &Cancel) -> Result<(), String> {
        if is_read_only_tool(tool) { return Ok(()); }
        if tool == "Bash" {
            if let Some(cmd) = args.get("command").as_str() && cmd.chars().count() > MAX_BASH_APPROVAL_CHARS {
                return Err(format!(
                    "Bash was not run: command is {} characters, exceeding the {} character limit for approval review",
                    cmd.chars().count(), MAX_BASH_APPROVAL_CHARS
                ));
            }
        }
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

    fn is_peer_binding(binding: &Value) -> bool {
        binding.get("mode").as_str() == Some("peer")
    }
}

impl Extension for WorkspaceExtension {
    fn name(&self) -> &str { WORKSPACE_SERVER }
    fn title(&self) -> &str { "Leash Remote Workspace" }

    fn attach(&self, cx: &AttachCtx) -> Result<Value, String> {
        if let (Some(ws), Some(_)) = (cx.workspace, &self.peers) {
            let mut b = obj! {
                "mode" => "peer",
                "agent" => cx.agent_id,
                "peerId" => ws.peer_id.as_str(),
                "root" => ws.root.as_str(),
            };
            if let Some(ref name) = ws.peer_name {
                b.set("peerName", name.as_str());
            }
            if let Some(ref skills) = ws.skills {
                b.set("skills", Value::Array(skills.iter().map(|s| Value::from(s.as_str())).collect()));
            }
            return Ok(b);
        }
        if !self.serves_static(cx.agent_id) { return Ok(Value::Null); }
        Ok(obj! { "agent" => cx.agent_id })
    }

    fn instructions(&self, binding: &Value) -> Result<Option<String>, String> {
        if Self::is_peer_binding(binding) {
            let peer_id = binding.get("peerId").str_or_empty();
            let root = binding.get("root").str_or_empty();
            let peer = self.peers.as_ref().and_then(|p| p.peer_or_cached(peer_id));
            let peer_name = peer.as_ref().map(|p| p.name.as_str())
                .or_else(|| binding.get("peerName").as_str())
                .unwrap_or(peer_id);
            let platform = peer.as_ref().map(|p| p.platform.as_str()).unwrap_or("desktop");
            let skills = peer.as_ref()
                .map(|p| filter_skills(&p.skills, Self::allowed_skills(binding).as_deref()))
                .unwrap_or_default();
            return Ok(Some(peer_workspace_instructions(peer_name, platform, root, &skills)));
        }
        Ok(Some(prompt_appendix_for(binding.get("agent").str_or_empty())))
    }

    fn tools(&self, binding: &Value) -> Result<Vec<Value>, String> {
        if Self::is_peer_binding(binding) {
            let mut tools = super::default_tool_definitions();
            let peer_id = binding.get("peerId").str_or_empty();
            let has_skills = self.peers.as_ref()
                .and_then(|p| p.peer_or_cached(peer_id))
                .map(|p| !filter_skills(&p.skills, Self::allowed_skills(binding).as_deref()).is_empty())
                .unwrap_or(false);
            if has_skills {
                tools.push(read_skill_tool_schema());
            }
            return Ok(tools);
        }
        let Some(ref client) = self.client else { return Ok(vec![]); };
        match client.list_tools() {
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
        if Self::is_peer_binding(cx.binding) {
            let Some(ref peers) = self.peers else {
                return Err("workspace peer relay is not wired on this bridge".into());
            };
            let peer_id = cx.binding.get("peerId").str_or_empty();
            let root = cx.binding.get("root").as_str();
            if tool == "ReadSkill" {
                return peers.call_peer(peer_id, WorkspaceRequestKind::ReadSkill, root, args.clone(), 30_000, Some(cancel));
            }
            let timeout_ms = if tool == "Bash" {
                args.get("timeout_ms").as_u64()
                    .map(|t| t.saturating_add(10_000).clamp(15_000, PEER_BASH_MAX_TIMEOUT_MS))
                    .unwrap_or(130_000)
            } else {
                PEER_TOOL_TIMEOUT_MS
            };
            let payload = obj! { "tool" => tool, "arguments" => args.clone() };
            return peers.call_peer(peer_id, WorkspaceRequestKind::WorkspaceTool, root, payload, timeout_ms, Some(cancel));
        }
        let Some(ref client) = self.client else {
            return Err("static remote workspace is not configured".into());
        };
        client.call_tool(tool, args, cancel)
    }

    fn allows(&self, _hub_id: &str, agent_id: &str, binding: &Value) -> bool {
        if Self::is_peer_binding(binding) {
            return self.peers.is_some();
        }
        self.serves_static(agent_id)
    }
}
