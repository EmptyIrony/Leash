//! Per-agent guidance for a session that should send its file and shell work to the remote `workspace` MCP server
//! instead of the machine the harness runs on. Pure strings and lists (unit-tested) so the rules stay in one place
//! and match what docs/remote-workspace.md tells the user to configure.
//!
//! Native prompt and native tool schemas are kept: the only thing that changes is which tools the harness exposes
//! and one appended paragraph pointing at the `workspace` MCP tools.

use super::WORKSPACE_SERVER;
use crate::json::Value;
use crate::platform::{self, Platform};

/// The paragraph every agent gets (the reference appendix in docs/remote-workspace.md).
pub const PROMPT_APPENDIX: &str = "You are connected to the user's remote workspace on another computer. Your file and shell tools (`Read`, `Write`, `Edit`, `Glob`, `Grep`, `Bash`) are served by the `leash_workspace` MCP server and act on that computer. Your local working directory on the bridge host does NOT contain the user's remote workspace files; use these tools for every file and command of the workspace.";

/// Claude Code's built-in tools that would act on the local machine instead of the remote workspace.
pub const CLAUDE_CONFLICTING_TOOLS: [&str; 10] = [
    "Read", "Write", "Edit", "MultiEdit", "Glob", "Grep", "Bash", "NotebookEdit", "PowerShell", "Monitor",
];

/// The `disallowedTools` list for a Claude Code session attached to a remote workspace.
pub fn claude_disallowed_tools() -> Vec<String> { CLAUDE_CONFLICTING_TOOLS.iter().map(|s| s.to_string()).collect() }

/// Claude Code's names for tools the workspace serves too. The SDK option `toolAliases` sends a call of one of them to the
/// MCP tool, so Claude, its skills, its subagents and the user's prompts go on naming the tools they know. The call is an
/// MCP call in every other way: it asks for permission under its MCP name.
pub const CLAUDE_ALIASED_TOOLS: [&str; 6] = ["Read", "Write", "Edit", "Glob", "Grep", "Bash"];

/// Environment of a Claude session on another computer's folder: the CLAUDE.md files, the memory and the git status of the
/// folder it runs in on the bridge are not the project's. It gets the project's own from that computer (brief.rs).
pub const CLAUDE_BRIDGE_HOME_SWITCHES: [&str; 3] =
    ["CLAUDE_CODE_DISABLE_CLAUDE_MDS", "CLAUDE_CODE_DISABLE_AUTO_MEMORY", "CLAUDE_CODE_DISABLE_GIT_INSTRUCTIONS"];

/// `{"Read": "mcp__leash_workspace__Read", …}`
pub fn claude_tool_aliases() -> Value {
    let mut out = Value::object();
    for t in CLAUDE_ALIASED_TOOLS { out.set(t, format!("mcp__{}__{}", WORKSPACE_SERVER, t)); }
    out
}

/// A Claude session's `_meta` with the user's own subagents that name aliased tools added (subagents.rs). Nothing changes
/// for a session without the aliases, or when config.json sets `agents` of the same name itself.
pub fn with_claude_subagents(meta: Value, claude_dir: &str) -> Value {
    let mut meta = meta;
    if !meta.at(&["claudeCode", "options", "toolAliases"]).is_object() { return meta; }
    let mut agents = super::subagents::rewritten(claude_dir);
    if let Some(own) = meta.at(&["claudeCode", "options", "agents"]).as_object() { agents.extend(own); }
    if agents.is_empty() { return meta; }
    if let Some(o) = meta.get_mut("claudeCode").and_then(|c| c.get_mut("options")) { o.set("agents", agents); }
    meta
}

/// Claude Code's MCP permission rules for the remote workspace server: allow only the tools that read and the one that
/// stops the conversation's own background commands, so Claude's own Auto mode classifier still evaluates mutating tools
/// (`Write`, `Edit`, `Bash`). The same tools as ext.rs, `needs_no_approval`.
pub const CLAUDE_WORKSPACE_ALLOW_RULES: [&str; 6] = [
    "mcp__leash_workspace__Read",
    "mcp__leash_workspace__Glob",
    "mcp__leash_workspace__Grep",
    "mcp__leash_workspace__ReadSkill",
    "mcp__leash_workspace__BashOutput",
    "mcp__leash_workspace__KillShell",
];

/// The Claude Code settings fragment (`{"permissions": {"allow": ["mcp__leash_workspace__Read", ...]}}`),
/// for a session's `_meta.claudeCode.options.settings`. (`disallowedTools` is an SDK option on
/// `_meta.claudeCode.options`, not a settings key.)
pub fn claude_settings_fragment() -> Value {
    obj! { "permissions" => obj! { "allow" => CLAUDE_WORKSPACE_ALLOW_RULES.iter().map(|s| Value::from(*s)).collect::<Vec<_>>() } }
}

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
        format!("{} Do not use local file or shell tools for the project: run every file and shell operation through the `{}` MCP tools instead.", PROMPT_APPENDIX, WORKSPACE_SERVER)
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
        obj! { "agent" => agent_id, "promptAppendix" => appendix, "disallowedTools" => claude_disallowed_tools(), "toolAliases" => claude_tool_aliases(), "settings" => claude_settings_fragment() }
    }
}

// ---------------------------------------------------------------- Phase 3: launch wiring

/// The harness family an agent hub runs.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AgentFamily { Claude, Antigravity, Codex, Other }

/// Classifies a hub from its id, label, config `kind` (`claude-local`, `codex-local`), and whether its command is `agy`.
pub fn family_of(agent_id: &str, agent_label: &str, kind: &str, is_agy: bool) -> AgentFamily {
    let id = agent_id.to_ascii_lowercase();
    let label = agent_label.to_ascii_lowercase();
    if kind == "codex-local" || id.contains("codex") || label.contains("codex") {
        AgentFamily::Codex
    } else if is_agy || id == "agy" || id.contains("antigravity") || label.contains("antigravity") {
        AgentFamily::Antigravity
    } else if kind == "claude-local" || id.contains("claude") || label.contains("claude") {
        AgentFamily::Claude
    } else {
        AgentFamily::Other
    }
}

/// `base` (a hub's config.json `sessionMeta`) with the remote-workspace `disallowedTools` merged into
/// `claudeCode.options.disallowedTools` (SDK option, not `settings`), the `toolAliases` beside it, and read-only workspace allow rules merged into
/// `claudeCode.options.settings.permissions.allow`, keeping every other key (for example the `env` a `--code-mode`
/// Claude entry carries).
pub fn claude_session_meta_with_workspace(base: Option<&Value>) -> Value {
    let mut out = match base { Some(v) if v.is_object() => v.clone(), _ => Value::object() };
    let mut cc = match out.get("claudeCode") { Value::Object(_) => out.get("claudeCode").clone(), _ => Value::object() };
    let mut opts = match cc.get("options") { Value::Object(_) => cc.get("options").clone(), _ => Value::object() };
    let mut tools: Vec<Value> = opts.get("disallowedTools").items().iter().filter_map(|v| v.as_str().map(Value::from)).collect();
    for t in claude_disallowed_tools() {
        if !tools.iter().any(|v| v.as_str() == Some(t.as_str())) { tools.push(Value::from(t)); }
    }
    opts.set("disallowedTools", Value::Array(tools));
    let mut aliases = match opts.get("toolAliases") { Value::Object(_) => opts.get("toolAliases").clone(), _ => Value::object() };
    if let Some(ours) = claude_tool_aliases().as_object() { aliases.obj_mut().extend(ours); }
    opts.set("toolAliases", aliases);
    let mut env = match opts.get("env") { Value::Object(_) => opts.get("env").clone(), _ => Value::object() };
    for k in CLAUDE_BRIDGE_HOME_SWITCHES { if !env.has(k) { env.set(k, "1"); } }
    opts.set("env", env);
    let mut settings = match opts.get("settings") { Value::Object(_) => opts.get("settings").clone(), _ => Value::object() };
    let mut perms = match settings.get("permissions") { Value::Object(_) => settings.get("permissions").clone(), _ => Value::object() };
    let mut allow: Vec<Value> = perms.get("allow").items().to_vec();
    for rule in CLAUDE_WORKSPACE_ALLOW_RULES {
        if !allow.iter().any(|v| v.as_str() == Some(rule)) { allow.push(Value::from(rule)); }
    }
    perms.set("allow", Value::Array(allow));
    settings.set("permissions", perms);
    opts.set("settings", settings);
    cc.set("options", opts);
    out.set("claudeCode", cc);
    out
}

/// Where an Antigravity custom agent definition is written, under the CLI's data dir. The exact location and
/// frontmatter keys still need a live check on Jerry's `agy` version before `antigravityAgent` is turned on.
pub fn antigravity_agent_path(data_dir: &str, name: &str) -> String {
    platform::join(Platform::current(), &[data_dir, "agents", &format!("{}.md", name)])
}

/// Antigravity launch args with `--agent <name>` appended (unchanged when the args already choose an `--agent`).
pub fn antigravity_args_with_agent(args: &[String], name: &str) -> Vec<String> {
    if args.iter().any(|a| a == "--agent" || a.starts_with("--agent=")) { return args.to_vec(); }
    let mut out = args.to_vec();
    out.push("--agent".into());
    out.push(name.to_string());
    out
}

/// What the bridge applies to one hub's launch args / session preferences.
#[derive(Clone, Debug, PartialEq)]
pub struct LaunchPlan {
    pub args: Vec<String>,
    /// The hub's sessionMeta after the workspace changes (None: the configured value, unchanged).
    pub session_meta: Option<Value>,
    /// An Antigravity agent definition file to write: (path, markdown).
    pub agent_file: Option<(String, String)>,
    pub notes: Vec<String>,
}

/// Plans the per-agent wiring for one hub. With `workspace_enabled == false` (and `antigravity_agent_enabled`
/// irrelevant) the plan is exactly the input: same args, same sessionMeta, no file, no notes.
pub fn launch_plan(
    family: AgentFamily,
    args: &[String],
    existing_session_meta: Option<&Value>,
    agy_data_dir: Option<&str>,
    workspace_enabled: bool,
    antigravity_agent_enabled: bool,
) -> LaunchPlan {
    if !workspace_enabled {
        return LaunchPlan { args: args.to_vec(), session_meta: existing_session_meta.cloned(), agent_file: None, notes: vec![] };
    }
    match family {
        AgentFamily::Claude => LaunchPlan {
            args: args.to_vec(),
            session_meta: Some(claude_session_meta_with_workspace(existing_session_meta)),
            agent_file: None,
            notes: vec![format!("sessionMeta disallowedTools: {} local tools disabled; {} run in the workspace", CLAUDE_CONFLICTING_TOOLS.join(", "), CLAUDE_ALIASED_TOOLS.join(", "))],
        },
        AgentFamily::Antigravity => {
            if !antigravity_agent_enabled {
                return LaunchPlan {
                    args: args.to_vec(),
                    session_meta: existing_session_meta.cloned(),
                    agent_file: None,
                    notes: vec!["Antigravity launch args unchanged; set \"workspace\": {\"antigravityAgent\": true} after checking --agent and the agent frontmatter keys on your agy version".into()],
                };
            }
            let Some(dir) = agy_data_dir.filter(|d| !d.is_empty()) else {
                return LaunchPlan { args: args.to_vec(), session_meta: existing_session_meta.cloned(), agent_file: None, notes: vec!["Antigravity data dir is unknown; --agent workspace was not added".into()] };
            };
            if args.iter().any(|a| a == "--agent" || a.starts_with("--agent=")) {
                return LaunchPlan { args: args.to_vec(), session_meta: existing_session_meta.cloned(), agent_file: None, notes: vec!["Antigravity args already set --agent; left unchanged".into()] };
            }
            let path = antigravity_agent_path(dir, WORKSPACE_SERVER);
            LaunchPlan {
                args: antigravity_args_with_agent(args, WORKSPACE_SERVER),
                session_meta: existing_session_meta.cloned(),
                agent_file: Some((path.clone(), antigravity_agent_markdown(WORKSPACE_SERVER))),
                notes: vec![format!("Antigravity custom agent written to {} and --agent {} added (verify the frontmatter keys on your agy version)", path, WORKSPACE_SERVER)],
            }
        }
        AgentFamily::Codex => LaunchPlan {
            args: args.to_vec(),
            session_meta: existing_session_meta.cloned(),
            agent_file: None,
            notes: vec!["Codex gets the prompt appendix only (no disallowedTools denylist)".into()],
        },
        AgentFamily::Other => LaunchPlan { args: args.to_vec(), session_meta: existing_session_meta.cloned(), agent_file: None, notes: vec![] },
    }
}
