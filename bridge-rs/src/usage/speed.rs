//! Accurate per-turn generation speed (`tok/s`) clock derived purely from standard ACP notification
//! timestamps (zero modifications to any harness or ACP adapter).
//!
//! Excludes:
//! - Initial TTFT / prompt prefill latency (before first streamed output token)
//! - Inter-step prefill silence (> `BURST_GAP_MS` between consecutive streaming bursts)
//! - Local tool execution intervals (`tool_call` -> `tool_call_update` terminal status)
//! - User permission / elicitation wait intervals (`request_permission` / `elicitation/create` -> resolved)
//!
//! Safeguards against silent/buffered tool-argument inflation: if observed text/thought stream bytes
//! account for less than 45% of `exact_output_tokens` (e.g., a model emitted large buffered `tool_call`
//! arguments without streaming thought chunks), falls back to total non-tool LLM time instead of
//! dividing all output tokens by a tiny trailing text burst.

use std::collections::HashSet;

const BURST_GAP_MS: u64 = 2_000;
const MIN_GEN_MS: u64 = 250;
use super::bytes_per_token::DEFAULT_BYTES_PER_TOKEN;

#[derive(Clone, Debug, Default)]
pub struct TurnSpeedClock {
    turn_start_ms: u64,
    first_output_ms: u64,
    first_output_was_stream: bool,
    active_burst_ms: u64,
    burst_start_ms: u64,
    burst_last_ms: u64,
    streamed_bytes: u64,
    /// A tool ran this turn, so streamed bytes don't describe all output tokens (no bytes-per-token learning).
    had_tool_call: bool,
    active_tools: HashSet<String>,
    pending_requests: HashSet<String>,
    pause_start_ms: Option<u64>,
    paused_total_ms: u64,
    paused_after_first_ms: u64,
}

impl TurnSpeedClock {
    pub fn reset(&mut self, now_ms: u64) {
        self.turn_start_ms = now_ms;
        self.first_output_ms = 0;
        self.first_output_was_stream = false;
        self.active_burst_ms = 0;
        self.burst_start_ms = 0;
        self.burst_last_ms = 0;
        self.streamed_bytes = 0;
        self.had_tool_call = false;
        self.active_tools.clear();
        self.pending_requests.clear();
        self.pause_start_ms = None;
        self.paused_total_ms = 0;
        self.paused_after_first_ms = 0;
    }

    /// Record an observed `agent_message_chunk` or `agent_thought_chunk`.
    pub fn on_stream_chunk(&mut self, now_ms: u64, utf8_bytes: u64) {
        if utf8_bytes == 0 {
            return;
        }
        // If text/thought chunks resume while a tool was still marked open (e.g. an adapter
        // omitted a terminal `tool_call_update`), close the tool wait cleanly at `now_ms`.
        if !self.active_tools.is_empty() {
            self.active_tools.clear();
            if self.pending_requests.is_empty() {
                self.close_pause(now_ms);
            }
        }
        self.streamed_bytes = self.streamed_bytes.saturating_add(utf8_bytes);
        if self.first_output_ms == 0 {
            self.first_output_ms = now_ms;
            self.first_output_was_stream = true;
        }
        if self.burst_start_ms == 0 {
            self.burst_start_ms = now_ms;
            self.burst_last_ms = now_ms;
        } else if now_ms.saturating_sub(self.burst_last_ms) <= BURST_GAP_MS {
            self.burst_last_ms = now_ms;
        } else {
            self.flush_burst();
            self.burst_start_ms = now_ms;
            self.burst_last_ms = now_ms;
        }
    }

    /// Record a `tool_call` notification. Closes the current output burst and begins excluding
    /// local tool execution time unless the tool arrived already terminal.
    pub fn on_tool_call(&mut self, now_ms: u64, tool_id: &str, status: &str) {
        self.had_tool_call = true;
        if self.first_output_ms == 0 {
            self.first_output_ms = now_ms;
            self.first_output_was_stream = false;
        }
        // Include the tail of generation right up to emitting the tool call if part of the same burst.
        if self.burst_start_ms > 0 && now_ms.saturating_sub(self.burst_last_ms) <= BURST_GAP_MS {
            self.burst_last_ms = now_ms;
        }
        self.flush_burst();
        if !Self::is_terminal_status(status) && !tool_id.is_empty() {
            self.active_tools.insert(tool_id.to_string());
            if self.pause_start_ms.is_none() {
                self.pause_start_ms = Some(now_ms);
            }
        }
    }

    /// A tool call the hub consumed itself (a synthetic subagent launch): no timing, but the turn had a tool.
    pub fn note_tool_call(&mut self) { self.had_tool_call = true; }

    /// UTF-8 bytes of streamed text/thought this turn.
    pub fn streamed_bytes(&self) -> u64 { self.streamed_bytes }

    pub fn had_tool_call(&self) -> bool { self.had_tool_call }

    /// Record a `tool_call_update` notification.
    pub fn on_tool_update(&mut self, now_ms: u64, tool_id: &str, status: &str) {
        if tool_id.is_empty() {
            return;
        }
        if Self::is_terminal_status(status) {
            self.active_tools.remove(tool_id);
            if self.active_tools.is_empty() && self.pending_requests.is_empty() {
                self.close_pause(now_ms);
            }
        } else if !status.is_empty() && !self.active_tools.contains(tool_id) {
            self.flush_burst();
            self.active_tools.insert(tool_id.to_string());
            if self.pause_start_ms.is_none() {
                self.pause_start_ms = Some(now_ms);
            }
        }
    }

    /// Record a user permission / elicitation prompt waiting on human interaction.
    pub fn on_permission_request(&mut self, now_ms: u64, key: &str) {
        self.flush_burst();
        self.pending_requests.insert(key.to_string());
        if self.pause_start_ms.is_none() {
            self.pause_start_ms = Some(now_ms);
        }
    }

    /// Record resolution of a user permission / elicitation prompt.
    pub fn on_permission_resolved(&mut self, now_ms: u64, key: &str) {
        self.pending_requests.remove(key);
        if self.active_tools.is_empty() && self.pending_requests.is_empty() {
            self.close_pause(now_ms);
        }
    }

    /// Finalize the turn and compute `(effective_generation_ms, tokens_per_second)` from the
    /// exact normalized output token count (already free of `thoughtTokens` double-counting).
    pub fn finish(&mut self, end_ms: u64, exact_output_tokens: u64) -> Option<(u64, f64)> {
        self.flush_burst();
        self.close_pause(end_ms);
        if exact_output_tokens == 0 {
            return None;
        }

        let turn_llm_ms = if self.turn_start_ms > 0 {
            end_ms
                .saturating_sub(self.turn_start_ms)
                .saturating_sub(self.paused_total_ms)
        } else {
            0
        };
        let post_first_llm_ms = if self.first_output_ms > 0 {
            end_ms
                .saturating_sub(self.first_output_ms)
                .saturating_sub(self.paused_after_first_ms)
        } else {
            turn_llm_ms
        };

        let est_streamed_tokens = (self.streamed_bytes as f64) / DEFAULT_BYTES_PER_TOKEN;
        let stream_covers_output =
            self.active_burst_ms >= MIN_GEN_MS && est_streamed_tokens >= (exact_output_tokens as f64) * 0.45;

        let gen_ms = if stream_covers_output {
            self.active_burst_ms
        } else if self.first_output_was_stream && post_first_llm_ms >= MIN_GEN_MS {
            post_first_llm_ms
        } else {
            turn_llm_ms
        };

        if gen_ms < MIN_GEN_MS {
            return None;
        }
        let tps = ((exact_output_tokens as f64 / (gen_ms as f64 / 1000.0)) * 10.0).round() / 10.0;
        Some((gen_ms, tps))
    }

    fn flush_burst(&mut self) {
        if self.burst_start_ms > 0 && self.burst_last_ms > self.burst_start_ms {
            self.active_burst_ms = self
                .active_burst_ms
                .saturating_add(self.burst_last_ms - self.burst_start_ms);
        }
        self.burst_start_ms = 0;
        self.burst_last_ms = 0;
    }

    fn close_pause(&mut self, now_ms: u64) {
        if let Some(start) = self.pause_start_ms.take() {
            let dur = now_ms.saturating_sub(start);
            self.paused_total_ms = self.paused_total_ms.saturating_add(dur);
            if self.first_output_ms > 0 {
                let eff_start = start.max(self.first_output_ms);
                self.paused_after_first_ms = self
                    .paused_after_first_ms
                    .saturating_add(now_ms.saturating_sub(eff_start));
            }
        }
    }

    fn is_terminal_status(status: &str) -> bool {
        matches!(status, "completed" | "failed" | "cancelled" | "error")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pure_streaming_turn_excludes_ttft_and_post_rpc_tail() {
        let mut c = TurnSpeedClock::default();
        c.reset(1_000);
        // 1.5s TTFT before first chunk
        c.on_stream_chunk(2_500, 400);
        c.on_stream_chunk(3_500, 400);
        c.on_stream_chunk(4_500, 400);
        c.on_stream_chunk(5_500, 400);
        // 200ms RPC close overhead after final chunk
        let (gen_ms, tps) = c.finish(5_700, 400).unwrap();
        assert_eq!(gen_ms, 3_000);
        assert!((tps - 133.3).abs() < 0.15, "got {tps}");
    }

    #[test]
    fn multi_step_tool_turn_excludes_tool_execution_and_approval_wait() {
        let mut c = TurnSpeedClock::default();
        c.reset(1_000);
        // Burst 1: 2.0s of thinking (160 tokens ~ 640 bytes)
        c.on_stream_chunk(2_000, 320);
        c.on_stream_chunk(3_000, 320);
        // Tool call at 4.0s (extends burst 1 by 1.0s to 2.0s, then pauses for tool)
        c.on_tool_call(4_000, "tc-1", "in_progress");
        // User approval waits 25s
        c.on_permission_request(4_100, "agy:r1");
        c.on_permission_resolved(29_100, "agy:r1");
        // Tool executes another 35s (finishes at 64.0s)
        c.on_tool_update(64_000, "tc-1", "completed");
        // 2.0s inter-step prefill latency
        // Burst 2: 3.0s of final answer (240 tokens ~ 960 bytes)
        c.on_stream_chunk(66_000, 480);
        c.on_stream_chunk(67_500, 480);
        c.on_stream_chunk(69_000, 480);
        let (gen_ms, tps) = c.finish(69_200, 400).unwrap();
        // Burst 1 (2000ms) + Burst 2 (3000ms) = 5000ms; 60s of tool/approval & 3s prefill excluded!
        assert_eq!(gen_ms, 5_000);
        assert!((tps - 80.0).abs() < 0.1, "got {tps}");
    }

    #[test]
    fn silent_buffered_tool_args_never_explodes_tps() {
        let mut c = TurnSpeedClock::default();
        c.reset(1_000);
        // Model silently generates 1,500 tokens of write_file tool args over 10s, then tool runs 1s
        c.on_tool_call(11_000, "tc-write", "in_progress");
        c.on_tool_update(12_000, "tc-write", "completed");
        // Short 2-chunk reply "Done." over 300ms
        c.on_stream_chunk(12_500, 8);
        c.on_stream_chunk(12_800, 8);
        let (gen_ms, tps) = c.finish(13_000, 1_510).unwrap();
        // Should NOT divide 1510 by 300ms (5033 tok/s)! Must use turn_llm_ms (12000 - 1000 = 11000ms).
        assert_eq!(gen_ms, 11_000);
        assert!((tps - 137.3).abs() < 0.2, "got {tps}");
    }

    #[test]
    fn missing_tool_completion_closes_pause_when_streaming_resumes() {
        let mut c = TurnSpeedClock::default();
        c.reset(1_000);
        c.on_tool_call(2_000, "tc-orphan", "in_progress");
        // Adapter forgot tool_call_update(completed) and directly resumed streaming at 10s
        c.on_stream_chunk(10_000, 400);
        c.on_stream_chunk(12_000, 400);
        let (gen_ms, tps) = c.finish(12_100, 200).unwrap();
        assert_eq!(gen_ms, 2_000);
        assert!((tps - 100.0).abs() < 0.1, "got {tps}");
    }
}
