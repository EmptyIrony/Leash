//! Per-agent guidance for a session that should send its file and shell work to the remote `workspace` MCP server
//! instead of the machine the harness runs on. Pure strings and lists (unit-tested) so the rules stay in one place
//! and match what docs/remote-workspace.md tells the user to configure.
//!
//! Native prompt and native tool schemas are kept: the only thing that changes is which tools the harness exposes
//! and one appended paragraph pointing at the `workspace` MCP tools.

use super::WORKSPACE_SERVER;
use crate::json::Value;

/// The paragraph every agent gets (the reference appendix in docs/remote-workspace.md).
pub const PROMPT_APPENDIX: &str = "You are connected to the user's remote workspace via the `workspace` MCP server. Your local working directory is an isolated empty stub on the server and does NOT contain the user's files. Always use the `workspace` MCP tools (`Read`, `Write`, `Edit`, `Glob`, `Grep`, `Bash`) to inspect and modify files or run commands in the user's workspace.";

/// Claude Code's built-in tools that would act on the local machine instead of the remote workspace.
pub const CLAUDE_CONFLICTING_TOOLS: [&str; 8] = ["Read", "Write", "Edit", "MultiEdit", "Glob", "Grep", "Bash", "NotebookEdit"];

/// The `disallowedTools` list for a Claude Code session attached to a remote workspace.
pub fn claude_disallowed_tools() -> Vec<String> { CLAUDE_CONFLICTING_TOOLS.iter().map(|s| s.to_string()).collect() }

/// The Claude Code settings fragment (`{"disallowedTools": [...]}`), for a session's `_meta.claudeCode.options.settings`.
pub fn claude_settings_fragment() -> Value { obj! { "disallowedTools" => claude_disallowed_tools() } }

/// The Antigravity custom agent fields for `--agent`: `excludeDefaultComponents: false` keeps Antigravity's own
/// system prompt, `tools: []` exposes no built-in file/shell tools, `inheritMcp: true` brings in the bridge's MCP
/// server (`workspace`). The exact frontmatter keys still need a live check on Jerry's `agy` version.
pub fn antigravity_agent_fields() -> Value {
    obj! { "excludeDefaultComponents" => false, "tools" => Vec::<String>::new(), "inheritMcp" => true }
}

/// The Antigravity custom agent definition as markdown (YAML frontmatter + the prompt appendix).
pub fn antigravity_agent_markdown(name: &str) -> String {
    format!(
        "---\nname: {}\ndescription: Remote workspace (files and shell on the Windows workspace machine)\nexcludeDefaultComponents: false\ntools: []\ninheritMcp: true\n---\n\n{}\n",
        name, PROMPT_APPENDIX
    )
}

/// The prompt appendix for an agent: Codex has no simple `disallowedTools` switch for its local built-ins, so it also
/// gets an explicit sentence to route file and shell work through `workspace` (with an empty stub as its local cwd).
pub fn prompt_appendix_for(agent_id: &str) -> String {
    if agent_id.to_ascii_lowercase().contains("codex") {
        format!("{} Do not use local file or shell tools for the project: run every file and shell operation through the `workspace` MCP tools instead.", PROMPT_APPENDIX)
    } else {
        PROMPT_APPENDIX.to_string()
    }
}

/// Everything documented for one agent: the appendix appended to its prompt and, where the harness has one, the
/// switch that turns its local file/shell tools off.
pub fn guidance_for(agent_id: &str) -> Value {
    let a = agent_id.to_ascii_lowercase();
    let appendix = prompt_appendix_for(agent_id);
    if a.contains("codex") {
        obj! { "agent" => agent_id, "promptAppendix" => appendix }
    } else if a.contains("agy") || a.contains("antigravity") {
        obj! {
            "agent" => agent_id,
            "promptAppendix" => appendix,
            "agentName" => WORKSPACE_SERVER,
            "agentMarkdown" => antigravity_agent_markdown(WORKSPACE_SERVER),
            "agentFields" => antigravity_agent_fields()
        }
    } else {
        obj! { "agent" => agent_id, "promptAppendix" => appendix, "disallowedTools" => claude_disallowed_tools(), "settings" => claude_settings_fragment() }
    }
}
