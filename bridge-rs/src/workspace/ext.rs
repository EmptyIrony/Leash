//! The bridge's own extension "workspace": conversations on a bridge that has a remote workspace configured get that
//! machine's workspace tools (Read, Write, Edit, Glob, Grep, Bash) through ExtensionHost, the same way they get the
//! Team's or Project's tools. The bridge holds the URL and the Bearer token; the agent only sees tool definitions and
//! results, never the token.

use super::agentcfg::prompt_appendix_for;
use super::client::RemoteWorkspaceClient;
use super::WORKSPACE_SERVER;
use crate::ext::{AttachCtx, CallCtx, Extension};
use crate::json::Value;
use crate::rt::Cancel;
use std::sync::Arc;

pub struct WorkspaceExtension {
    client: Arc<RemoteWorkspaceClient>,
    /// agent ids to attach to; None: every agent that takes an MCP server from the bridge
    agents: Option<Vec<String>>,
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

    fn tools(&self, _binding: &Value) -> Result<Vec<Value>, String> { self.client.list_tools() }

    fn call(&self, tool: &str, args: &Value, _cx: &CallCtx, cancel: &Cancel) -> Result<Value, String> {
        self.client.call_tool(tool, args, cancel)
    }

    /// A resumed session only gets the workspace again when the current configuration still allows this agent
    /// (e.g. after `workspace.agents` was narrowed to exclude it).
    fn allows(&self, _hub_id: &str, agent_id: &str, _binding: &Value) -> bool { self.serves(agent_id) }
}
