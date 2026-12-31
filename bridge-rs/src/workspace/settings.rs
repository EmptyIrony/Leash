//! Where a bridge learns of its remote workspace: config.json's
//! `"workspace": {"url", "token", "agents"?, "tunnel"?, "antigravityAgent"?}` or the environment
//! (`LEASH_WORKSPACE_URL` / `LEASH_WORKSPACE_TOKEN`). Without both a URL and a token the workspace stays off and
//! nothing in the bridge changes. A malformed setting is Invalid (logged once at startup), never silently widened.

use super::tunnel;
use crate::json::Value;
use crate::platform::Env;

#[derive(Clone, PartialEq)]
pub struct WorkspaceConfig {
    pub url: String,
    /// The workspace token (also the tunnel shared secret). It stays in the bridge: never in a binding, an
    /// agent's environment, a log line or an MCP response. (No Debug, on purpose.)
    pub token: String,
    /// Agent ids allowed for static remote workspace mode (always explicit and non-empty).
    pub agents: Vec<String>,
    /// Reverse tunnel listener (`"tunnel": {"listen": "host:port"}`); present only when explicitly configured.
    pub tunnel: Option<TunnelConfig>,
    /// Opt-in for the Antigravity `--agent workspace` launch wiring (json `"antigravityAgent": true`), whose
    /// `agy` frontmatter keys still need a live check. Off otherwise.
    pub antigravity_agent: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub struct TunnelConfig {
    /// Address the bridge tunnel listener binds (e.g. `127.0.0.1:7346` or the tailnet address).
    pub listen: String,
}

pub enum WorkspaceSetting {
    Off,
    Invalid(String),
    On(WorkspaceConfig),
}

/// Whether the static remote workspace is enabled for one agent id (explicit allowlist only; empty allows nobody).
pub fn agent_enabled(agents: &[String], agent_id: &str) -> bool {
    agents.iter().any(|a| a == agent_id)
}

/// Reads the workspace configuration. `cfg` is the bridge's config.json value; env vars fill in whatever the config
/// does not set. A partial or malformed setting is Invalid (logged once at startup by serve), never a crash and
/// never silently fail-open.
pub fn workspace_setting(cfg: &Value, env: &Env) -> WorkspaceSetting {
    let entry = cfg.get("workspace");
    if entry.get("enabled").as_bool() == Some(false) { return WorkspaceSetting::Off; }
    let pick = |key: &str, env_key: &str| -> Option<String> {
        entry.get(key).as_str().map(str::trim).filter(|s| !s.is_empty()).map(String::from)
            .or_else(|| env.get(env_key).map(|s| s.trim().to_string()).filter(|s| !s.is_empty()))
    };
    let (url, token) = (pick("url", "LEASH_WORKSPACE_URL"), pick("token", "LEASH_WORKSPACE_TOKEN"));
    if url.is_none() && token.is_none() { return WorkspaceSetting::Off; }
    let (Some(url), Some(token)) = (url, token) else {
        return WorkspaceSetting::Invalid("both the URL and the token are needed (config.json \"workspace\": {\"url\", \"token\"}, or LEASH_WORKSPACE_URL and LEASH_WORKSPACE_TOKEN)".into());
    };
    if !tunnel::valid_token(&token) {
        return WorkspaceSetting::Invalid("the workspace token must not contain control characters or newlines".into());
    }
    let is_tunnel_url = tunnel::is_tunnel_url(&url);
    if !is_tunnel_url && !url.starts_with("http://") && !url.starts_with("https://") {
        return WorkspaceSetting::Invalid("the workspace URL must start with http://, https:// or tunnel://".into());
    }
    if is_tunnel_url && tunnel::tunnel_peer_id(&url).is_none() {
        return WorkspaceSetting::Invalid("a tunnel:// workspace URL must name the peer id to reach, e.g. tunnel://windows/mcp (1-64 letters, digits, '.', '_' or '-')".into());
    }
    let tunnel_entry = entry.get("tunnel");
    let tunnel_cfg = if tunnel_entry.is_null() {
        None
    } else {
        let Some(listen) = tunnel_entry.get("listen").as_str().map(str::trim).filter(|s| !s.is_empty()) else {
            return WorkspaceSetting::Invalid("workspace \"tunnel\" needs a non-empty \"listen\" address (e.g. \"127.0.0.1:7346\")".into());
        };
        if !is_tunnel_url { return WorkspaceSetting::Invalid("workspace \"tunnel\" is only used with a tunnel:// workspace URL".into()); }
        Some(TunnelConfig { listen: listen.to_string() })
    };
    if is_tunnel_url && tunnel_cfg.is_none() {
        return WorkspaceSetting::Invalid("a tunnel:// workspace URL needs workspace \"tunnel\": {\"listen\": \"host:port\"} so the Windows workspace server can connect".into());
    }
    let agents = match entry.get("agents") {
        Value::Null => match env.get("LEASH_WORKSPACE_AGENTS") {
            Some(raw) => {
                let list: Vec<String> = raw.split(',').map(|s| s.trim().to_string()).filter(|s| !s.is_empty()).collect();
                if list.is_empty() {
                    return WorkspaceSetting::Invalid("workspace \"agents\" is required and must list at least one agent id (or set LEASH_WORKSPACE_AGENTS)".into());
                }
                list
            }
            None => {
                return WorkspaceSetting::Invalid("workspace \"agents\" is required so static remote workspace does not attach unexpectedly to every agent (list agent ids in config.json or LEASH_WORKSPACE_AGENTS)".into());
            }
        },
        Value::Array(items) => {
            if items.is_empty() {
                return WorkspaceSetting::Invalid("workspace \"agents\" must list at least one agent id, or set \"enabled\": false to turn the workspace off".into());
            }
            let mut list = Vec::with_capacity(items.len());
            for item in items {
                let Some(id) = item.as_str().map(str::trim).filter(|s| !s.is_empty()) else {
                    return WorkspaceSetting::Invalid("workspace \"agents\" entries must be non-empty agent id strings".into());
                };
                list.push(id.to_string());
            }
            list
        }
        _ => return WorkspaceSetting::Invalid("workspace \"agents\" must be an array of agent ids".into()),
    };
    let antigravity_agent = match entry.get("antigravityAgent") {
        Value::Null => false,
        Value::Bool(b) => *b,
        _ => return WorkspaceSetting::Invalid("workspace \"antigravityAgent\" must be true or false".into()),
    };
    WorkspaceSetting::On(WorkspaceConfig { url, token, agents, tunnel: tunnel_cfg, antigravity_agent })
}
