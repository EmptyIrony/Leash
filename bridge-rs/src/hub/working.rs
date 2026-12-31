//! A sign of life for the agent's harness while the bridge works on one of its MCP calls (`mcp/message`).
//!
//! claude-agent-acp hands Claude Code the bridge's servers as HTTP on 127.0.0.1 and answers the headers of a request only
//! with its first notification or its result. Claude Code gives up on a request whose headers take 60 s ("The operation
//! timed out."), and on a tool call that shows neither an answer nor progress for 5 minutes. MCP's progress
//! notifications keep it from both, and a cancel still ends the call at once. What was measured: docs/remote-workspace.md.

use crate::acp::AcpProcess;
use crate::json::Value;
use crate::rt::{self, Cancel, TimerId};
use std::sync::atomic::{AtomicU64, Ordering};

/// Several within the 60 s, in case one is late.
#[cfg(not(test))]
const EVERY_MS: u64 = 15_000;
#[cfg(test)]
const EVERY_MS: u64 = 40;

/// The signs end when this goes away.
pub(super) struct Working(TimerId);

impl Drop for Working {
    fn drop(&mut self) { rt::clear_timer(self.0); }
}

/// For the `mcp/message` request with these params. Progress belongs to a tool call that gave a token for it; any other
/// request gets none.
pub(super) fn show_working(agent: &AcpProcess, params: &Value, cancel: &Cancel) -> Working {
    let token = params.at(&["params", "_meta", "progressToken"]).clone();
    if params.get("method").as_str() != Some("tools/call") || token.is_null() { return Working(0); }
    let (server_id, request_id) = (params.get("serverId").clone(), params.get("requestId").clone());
    let (agent, cancel, sent) = (agent.clone(), cancel.clone(), AtomicU64::new(0));
    Working(rt::set_interval(EVERY_MS, move || {
        if cancel.is_cancelled() { return; }
        // MCP wants the number to grow
        let n = sent.fetch_add(1, Ordering::SeqCst) + 1;
        let _ = agent.notify("mcp/message", obj! {
            "serverId" => server_id.clone(), "requestId" => request_id.clone(), "method" => "notifications/progress",
            "params" => obj! { "progressToken" => token.clone(), "progress" => n },
        });
    }))
}
