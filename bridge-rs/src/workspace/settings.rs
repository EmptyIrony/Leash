//! Where a bridge learns of its remote workspace: config.json's `"workspace": {"url", "token", "agents"?}` or the
//! environment (`LEASH_WORKSPACE_URL` / `LEASH_WORKSPACE_TOKEN`). Without both a URL and a token the workspace stays
//! off and nothing in the bridge changes.

use crate::json::Value;
use crate::platform::Env;

#[derive(Clone, PartialEq)]
pub struct WorkspaceConfig {
    pub url: String,
    /// The Bearer token of the remote workspace server. It stays in the bridge: never in a binding, an agent's
    /// environment, a log line or an MCP response. (No Debug, on purpose.)
    pub token: String,
    /// Agent ids to attach to; None: every agent that takes an MCP server from the bridge.
    pub agents: Option<Vec<String>>,
}

pub enum WorkspaceSetting {
    Off,
    Invalid(String),
    On(WorkspaceConfig),
}

/// Reads the workspace configuration. `cfg` is the bridge's config.json value; env vars fill in whatever the config
/// does not set. A partial or malformed setting is Invalid (logged once at startup by serve), never a crash.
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
    if !url.starts_with("http://") && !url.starts_with("https://") {
        return WorkspaceSetting::Invalid("the workspace URL must start with http:// or https://".into());
    }
    let agents = entry.get("agents").as_array()
        .map(|a| a.iter().filter_map(|x| x.as_str().map(|s| s.trim().to_string())).filter(|s| !s.is_empty()).collect::<Vec<String>>())
        .filter(|v| !v.is_empty());
    WorkspaceSetting::On(WorkspaceConfig { url, token, agents })
}
