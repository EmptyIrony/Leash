//! Agents that give up on an MCP call after a fixed time, whatever the bridge tells them meanwhile. Claude Code on another
//! computer is none of them: progress keeps it waiting (hub/working.rs). What was measured: docs/remote-workspace.md.

use crate::rt::{self, Cancel, TimerId};
use crate::workspace::agentcfg::{family_of, AgentFamily};

/// The bridge answers this long before the agent gives up, so that the answer still arrives.
const TO_ANSWER_MS: u64 = 10_000;
/// And a command or a wait ends this long before that: the way to the workspace's computer and back.
const TO_COME_BACK_MS: u64 = 10_000;

/// Claude Code gives up on a stdio server that shows nothing for 30 minutes (read), and does not tell it (measured with a
/// shorter time). The relay passes no progress on, so this is a limit too.
const SILENT_STDIO_MS: u64 = 1_800_000;

/// When the agent gives up. The time the user takes to approve the call counts.
/// - Codex: `DEFAULT_TOOL_TIMEOUT` in codex-rs/codex-mcp/src/rmcp_client.rs (0.172.0); measured, progress does not extend it; it sends a
///   cancel.
/// - Antigravity: `timeoutSeconds` in https://antigravity.google/docs/mcp (agy 1.6.7); measured at 180.0 s, progress every
///   15 s does not extend it, and it sends `notifications/cancelled` (`context deadline exceeded`).
fn gives_up_after_ms(agent_id: &str) -> Option<u64> {
    let is_agy = agent_id.to_ascii_lowercase().contains("agy");
    match family_of(agent_id, "", "", is_agy) {
        AgentFamily::Codex => Some(300_000),
        AgentFamily::Antigravity => Some(180_000),
        AgentFamily::Claude | AgentFamily::Other => None,
    }
}

/// When the bridge ends a call of this agent by itself; None when it may take as long as its tool allows.
pub(crate) fn ends_after_ms(agent_id: &str) -> Option<u64> { gives_up_after_ms(agent_id).map(|ms| ms - TO_ANSWER_MS) }

/// The same for the host, which knows whether the agent reaches it through the relay.
pub(crate) fn deadline_ms(agent_id: &str, relayed: bool) -> Option<u64> {
    ends_after_ms(agent_id).or(relayed.then_some(SILENT_STDIO_MS - TO_ANSWER_MS))
}

/// The most a command or a wait on another computer may take in one call of this agent.
pub(crate) fn longest_wait_ms(agent_id: &str) -> Option<u64> { ends_after_ms(agent_id).map(|ms| ms - TO_COME_BACK_MS) }

/// Cancels a call when its time is up, unless it is dropped before. An agent that has given up may not say so, and nothing
/// may start or go on for a call that nobody waits for: an approval card is withdrawn, a command is stopped.
pub(crate) struct Deadline(TimerId);

impl Deadline {
    pub(crate) fn after(ms: u64, cancel: &Cancel) -> Deadline {
        let c = cancel.clone();
        Deadline(rt::set_timeout(ms, move || c.cancel()))
    }
}

impl Drop for Deadline {
    fn drop(&mut self) { rt::clear_timer(self.0); }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_agents_that_cannot_be_kept_waiting_have_a_limit() {
        assert_eq!((ends_after_ms("codex"), longest_wait_ms("codex")), (Some(290_000), Some(280_000)));
        assert_eq!((ends_after_ms("agy"), longest_wait_ms("agy")), (Some(170_000), Some(160_000)));
        assert_eq!((deadline_ms("claude", false), deadline_ms("claude", true), deadline_ms("codex", true)), (None, Some(1_790_000), Some(290_000)));
        for id in ["claude", "claude-box", "mock"] { assert_eq!((ends_after_ms(id), longest_wait_ms(id)), (None, None), "{}", id); }
    }

    #[test]
    fn a_call_ends_at_its_deadline_and_not_after_it_was_answered() {
        let (late, answered) = (Cancel::new(), Cancel::new());
        let _open = Deadline::after(20, &late);
        drop(Deadline::after(20, &answered));
        for _ in 0..500 {
            if late.is_cancelled() { break; }
            rt::sleep_ms(10);
        }
        assert!(late.is_cancelled());
        rt::sleep_ms(50);
        assert!(!answered.is_cancelled());
    }
}
