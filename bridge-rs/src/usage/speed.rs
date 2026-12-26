//! Per-turn generation speed: output tokens over the time the model spent producing those same tokens.
//!
//! When text arrives is not when it was generated. Anthropic's API often holds the text that follows thinking back and
//! releases it in one go: of 346 replies recorded in December 2026, 146 got their text within 0.1 s of the end of the
//! thinking (some 45,000 tok/s), while all their tokens over the time the thinking block was open give a steady 118 tok/s
//! (5th to 95th percentile 99 to 144). So arrival times are only the second choice:
//!
//! 1. The agent marks each model request (claude-agent-acp sends a `usage_update` at the API's `message_start` and at its
//!    `message_delta`): the request's tokens over the time between the two. Silent thinking and tool arguments fall in it,
//!    waiting for the first token does not.
//! 2. Else the text streamed as it was written, and covers the tokens it is divided into: those tokens over the time it
//!    streamed. Thinking the agent only counts is left out of both.
//! 3. Else every token over the time the model had, tools and permission waits left out. That holds the wait for the first
//!    token too, so the speed is a lower bound.
//!
//! A reply too short to time gets no speed.

use std::collections::HashSet;

const BURST_GAP_MS: u64 = 2_000;
const MIN_GEN_MS: u64 = 250;
const MIN_TOKENS: u64 = 20;
/// Below this the wait for the first token outweighs the generation, and tokens over both say nothing.
const MIN_TOKENS_WITH_WAIT: u64 = 100;
/// Text that arrives faster than this was written before it was sent. It only sorts deliveries, it does not limit the
/// result: in the replies above, text came either at up to some 300 tok/s or, all but a few, at more than 10,000. The apps'
/// live speed draws the same line (`HELD_TOKENS_PER_SECOND`).
const HELD_TOKENS_PER_SECOND: f64 = 500.0;
const HELD_MIN_TOKENS: f64 = 100.0;

#[derive(Clone, Debug, Default, PartialEq)]
pub struct TurnSpeed {
    pub generation_ms: u64,
    pub tokens_per_second: f64,
}

/// A model request that the agent said has begun to answer.
#[derive(Clone, Debug, Default)]
struct OpenRequest {
    start_ms: u64,
    /// Since when the model was due: the turn's start, or the end of the last request, tool or permission wait.
    due_ms: u64,
    /// Context tokens at the start; what they grow by until the end is the request's output.
    used: u64,
    message: Option<String>,
    text_bytes: u64,
    /// Its tokens are not all text the clients got (thinking, a tool's arguments).
    more_than_text: bool,
}

#[derive(Clone, Debug, Default)]
struct DoneRequest {
    end_ms: u64,
    used: u64,
    message: Option<String>,
    tokens: u64,
    generation_ms: u64,
    /// The start came with the text, so nothing says when the first token was there.
    held: bool,
    /// Bytes and tokens to learn bytes-per-token from.
    text: (u64, u64),
}

#[derive(Clone, Debug)]
pub struct TurnSpeedClock {
    turn_start_ms: u64,
    bytes_per_token: f64,

    // what the agent says about its requests
    open: Option<OpenRequest>,
    done: Vec<DoneRequest>,
    first_request_ms: Option<u64>,
    due_ms: u64,
    last_used: Option<u64>,

    // what arrives
    text_bytes: u64,
    thought_bytes: u64,
    /// Time in which text, thoughts and the start of a tool call's arguments kept arriving.
    text_ms: u64,
    thought_ms: u64,
    burst_last_ms: Option<u64>,
    /// Arrivals since the last held-back lot, or the burst's start.
    anchor_ms: u64,
    anchor_bytes: u64,
    anchor_chunks: u32,
    held_bytes: u64,
    thought_unseen: bool,
    thought_first: bool,
    had_tool_call: bool,

    active_tools: HashSet<String>,
    pending_requests: HashSet<String>,
    pause_start_ms: Option<u64>,
    paused_total_ms: u64,
}

impl Default for TurnSpeedClock {
    fn default() -> Self { Self::new(0, super::bytes_per_token::DEFAULT_BYTES_PER_TOKEN, None) }
}

fn outruns_writing(tokens: f64, ms: u64) -> bool {
    tokens >= HELD_MIN_TOKENS && tokens * 1000.0 > HELD_TOKENS_PER_SECOND * ms as f64
}

impl TurnSpeedClock {
    fn new(now_ms: u64, bytes_per_token: f64, last_used: Option<u64>) -> Self {
        Self {
            turn_start_ms: now_ms, bytes_per_token,
            open: None, done: Vec::new(), first_request_ms: None, due_ms: now_ms, last_used,
            text_bytes: 0, thought_bytes: 0, text_ms: 0, thought_ms: 0, burst_last_ms: None,
            anchor_ms: 0, anchor_bytes: 0, anchor_chunks: 0, held_bytes: 0,
            thought_unseen: false, thought_first: false, had_tool_call: false,
            active_tools: HashSet::new(), pending_requests: HashSet::new(), pause_start_ms: None, paused_total_ms: 0,
        }
    }

    /// A turn starts; `bytes_per_token` is what its model is known to write, `used` the context's size as last reported.
    pub fn reset(&mut self, now_ms: u64, bytes_per_token: f64, used: Option<u64>) { *self = Self::new(now_ms, bytes_per_token, used); }

    /// The context's size as claude-agent-acp reports it: once when a request's answer starts, once when it is complete.
    /// Reports that repeat the last size (a turn's cost, a rate limit) are neither.
    pub fn on_request_usage(&mut self, now_ms: u64, used: u64) {
        if self.last_used.replace(used) == Some(used) { return; }
        let Some(open) = self.open.take() else {
            self.first_request_ms.get_or_insert(now_ms);
            self.open = Some(OpenRequest { start_ms: now_ms, due_ms: self.due_ms, used, ..Default::default() });
            return;
        };
        // the context shrank: another one took its place (compacted), and this is how it starts
        if used < open.used {
            self.open = Some(OpenRequest { start_ms: now_ms, due_ms: self.due_ms, used, ..Default::default() });
            return;
        }
        let tokens = used - open.used;
        let seen_ms = now_ms.saturating_sub(open.start_ms);
        let held = outruns_writing(tokens as f64, seen_ms);
        let generation_ms = if held { now_ms.saturating_sub(open.due_ms) } else { seen_ms };
        let text = if open.more_than_text { (0, 0) } else { (open.text_bytes, tokens) };
        self.done.push(DoneRequest { end_ms: now_ms, used, message: open.message, tokens, generation_ms, held, text });
        self.due_ms = now_ms;
    }

    /// A content block of the model's message `id` is complete, which happens only inside a request. When none is open, a
    /// start was taken for an end (a request that broke off leaves none), and the last one is still running.
    pub fn on_request_block(&mut self, id: Option<&str>, thinking: bool) {
        if self.open.is_none() {
            let Some(last) = self.done.last() else { return };
            if last.message.as_deref() == id { return; }
            let last = self.done.pop().unwrap_or_default();
            if self.done.is_empty() { self.first_request_ms = Some(last.end_ms); }
            self.open = Some(OpenRequest { start_ms: last.end_ms, due_ms: last.end_ms, used: last.used, ..Default::default() });
        }
        if let Some(open) = &mut self.open {
            open.message = id.map(String::from);
            open.more_than_text |= thinking;
        }
    }

    /// The context was replaced (compacted, reset): no request goes on across that.
    pub fn on_context_replaced(&mut self) { self.open = None; }

    /// Record an observed `agent_message_chunk` or `agent_thought_chunk`.
    pub fn on_stream_chunk(&mut self, now_ms: u64, utf8_bytes: u64, thought: bool) {
        if thought {
            if let Some(open) = &mut self.open { open.more_than_text = true; }
            self.thought_unseen |= utf8_bytes == 0;
        }
        if utf8_bytes == 0 { return; }
        // Output goes on while a tool is still marked open: the adapter left out its end.
        if !self.active_tools.is_empty() {
            self.active_tools.clear();
            if self.pending_requests.is_empty() { self.close_pause(now_ms); }
        }
        if self.text_bytes == 0 && thought { self.thought_first = true; }
        if thought { self.thought_bytes += utf8_bytes; } else {
            self.text_bytes += utf8_bytes;
            if let Some(open) = &mut self.open { open.text_bytes += utf8_bytes; }
        }
        match self.burst_last_ms.filter(|last| now_ms.saturating_sub(*last) <= BURST_GAP_MS) {
            Some(last) => {
                let ms = now_ms.saturating_sub(last);
                if thought { self.thought_ms += ms; } else { self.text_ms += ms; }
            }
            None => self.anchor(now_ms),
        }
        self.burst_last_ms = Some(now_ms);
        self.anchor_bytes += utf8_bytes;
        self.anchor_chunks += 1;
        // one chunk alone has no speed: however large, it is what was written since the one before
        if self.anchor_chunks > 1 && outruns_writing(self.tokens_in(self.anchor_bytes), now_ms.saturating_sub(self.anchor_ms)) {
            self.held_bytes += self.anchor_bytes;
            self.anchor(now_ms);
        }
    }

    fn anchor(&mut self, now_ms: u64) {
        self.anchor_ms = now_ms;
        self.anchor_bytes = 0;
        self.anchor_chunks = 0;
    }

    /// Record a `tool_call` notification. Closes the current output burst and begins excluding
    /// local tool execution time unless the tool arrived already terminal.
    pub fn on_tool_call(&mut self, now_ms: u64, tool_id: &str, status: &str) {
        self.note_tool_call();
        // the end of the same burst: the model was writing the call
        if let Some(last) = self.burst_last_ms.take() {
            let ms = now_ms.saturating_sub(last);
            if ms <= BURST_GAP_MS { self.text_ms += ms; }
        }
        if !Self::is_terminal_status(status) && !tool_id.is_empty() {
            self.active_tools.insert(tool_id.to_string());
            self.pause_start_ms.get_or_insert(now_ms);
        }
    }

    /// A tool call the hub consumed itself (a synthetic subagent launch): no timing, but the turn had a tool.
    pub fn note_tool_call(&mut self) {
        self.had_tool_call = true;
        if let Some(open) = &mut self.open { open.more_than_text = true; }
    }

    /// Record a `tool_call_update` notification.
    pub fn on_tool_update(&mut self, now_ms: u64, tool_id: &str, status: &str) {
        if tool_id.is_empty() { return; }
        if Self::is_terminal_status(status) {
            self.active_tools.remove(tool_id);
            self.close_pause_if_idle(now_ms);
        } else if !status.is_empty() && !self.active_tools.contains(tool_id) {
            self.burst_last_ms = None;
            self.active_tools.insert(tool_id.to_string());
            self.pause_start_ms.get_or_insert(now_ms);
        }
    }

    /// Record a user permission / elicitation prompt waiting on human interaction.
    pub fn on_permission_request(&mut self, now_ms: u64, key: &str) {
        self.burst_last_ms = None;
        self.pending_requests.insert(key.to_string());
        self.pause_start_ms.get_or_insert(now_ms);
    }

    /// Record resolution of a user permission / elicitation prompt.
    pub fn on_permission_resolved(&mut self, now_ms: u64, key: &str) {
        self.pending_requests.remove(key);
        self.close_pause_if_idle(now_ms);
    }

    /// The turn is over: its speed, from its exact output tokens (thinking included) and how many of them were thinking.
    pub fn finish(&mut self, end_ms: u64, output_tokens: u64, thought_tokens: u64) -> Option<TurnSpeed> {
        self.burst_last_ms = None;
        self.close_pause(end_ms);
        if output_tokens < MIN_TOKENS { return None; }
        self.request_speed(output_tokens)
            .or_else(|| self.stream_speed(output_tokens, thought_tokens.min(output_tokens)))
            .or_else(|| {
                let ms = end_ms.saturating_sub(self.turn_start_ms).saturating_sub(self.paused_total_ms);
                (self.turn_start_ms > 0 && output_tokens >= MIN_TOKENS_WITH_WAIT).then(|| speed(output_tokens, ms)).flatten()
            })
    }

    /// From the requests the agent marked, when they are (nearly) the whole turn.
    fn request_speed(&self, output_tokens: u64) -> Option<TurnSpeed> {
        let tokens: u64 = self.done.iter().map(|d| d.tokens).sum();
        if tokens * 10 < output_tokens * 8 { return None; }
        // the start's count holds the first few tokens already, so the turn's own count is the better one
        let tokens = if tokens * 10 < output_tokens * 9 { tokens } else { output_tokens };
        speed(tokens, self.done.iter().map(|d| d.generation_ms).sum())
    }

    /// From what streamed, when it streamed as it was written and is (nearly) all of the tokens it stands for.
    fn stream_speed(&self, output_tokens: u64, thought_tokens: u64) -> Option<TurnSpeed> {
        if self.held_bytes * 10 > self.text_bytes + self.thought_bytes { return None; }
        let thoughts_streamed = thought_tokens == 0 || self.tokens_in(self.thought_bytes) >= thought_tokens as f64 * 0.6;
        let (tokens, bytes, ms) = if thoughts_streamed {
            (output_tokens, self.text_bytes + self.thought_bytes, self.text_ms + self.thought_ms)
        } else {
            (output_tokens - thought_tokens, self.text_bytes, self.text_ms)
        };
        // a tool call's arguments are tokens too, and most agents write them in silence
        let share = if self.had_tool_call { 0.8 } else { 0.45 };
        if tokens < MIN_TOKENS || self.tokens_in(bytes) < tokens as f64 * share { return None; }
        speed(tokens, ms)
    }

    /// From the turn's start to the model's first token; `first_output_ms` is when the first output arrived. None when that
    /// is known to be later than the first token: held-back text, or text after thinking that never showed.
    pub fn first_token_ms(&self, first_output_ms: u64, thought_tokens: u64) -> Option<u64> {
        if self.turn_start_ms == 0 { return None; }
        let at = match self.first_request_ms {
            Some(_) if self.done.first().is_some_and(|d| d.held) => return None,
            Some(ms) => ms,
            None if self.held_bytes > 0 || self.thought_unseen || (thought_tokens > 0 && !self.thought_first) => return None,
            None => first_output_ms,
        };
        (at > 0).then(|| at.saturating_sub(self.turn_start_ms))
    }

    /// UTF-8 bytes of text and the tokens they were, to learn bytes-per-token from: only text whose tokens are known apart
    /// from thinking and tool arguments.
    pub fn text_sample(&self, output_tokens: u64, thought_tokens: u64) -> (u64, u64) {
        if !self.done.is_empty() {
            return self.done.iter().fold((0, 0), |(b, t), d| (b + d.text.0, t + d.text.1));
        }
        let uncounted_thoughts = thought_tokens == 0 && (self.thought_bytes > 0 || self.thought_unseen);
        if self.had_tool_call || uncounted_thoughts { return (0, 0); }
        (self.text_bytes, output_tokens.saturating_sub(thought_tokens))
    }

    fn tokens_in(&self, bytes: u64) -> f64 { bytes as f64 / self.bytes_per_token }

    fn close_pause_if_idle(&mut self, now_ms: u64) {
        if self.active_tools.is_empty() && self.pending_requests.is_empty() { self.close_pause(now_ms); }
    }

    fn close_pause(&mut self, now_ms: u64) {
        if let Some(start) = self.pause_start_ms.take() {
            self.paused_total_ms += now_ms.saturating_sub(start);
            self.due_ms = now_ms;
        }
    }

    fn is_terminal_status(status: &str) -> bool {
        matches!(status, "completed" | "failed" | "cancelled" | "error")
    }
}

fn speed(tokens: u64, ms: u64) -> Option<TurnSpeed> {
    (ms >= MIN_GEN_MS).then(|| TurnSpeed {
        generation_ms: ms,
        tokens_per_second: (tokens as f64 / (ms as f64 / 1000.0) * 10.0).round() / 10.0,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn clock() -> TurnSpeedClock {
        let mut c = TurnSpeedClock::default();
        c.reset(1_000, 4.0, Some(9_000));
        c
    }

    fn assert_speed(got: Option<TurnSpeed>, ms: u64, tps: f64) {
        let got = got.expect("a speed");
        assert_eq!(got.generation_ms, ms);
        assert!((got.tokens_per_second - tps).abs() < 0.15, "got {}", got.tokens_per_second);
    }

    /// Text of `bytes` in `n` chunks spread over `ms` from `from`.
    fn stream(c: &mut TurnSpeedClock, from: u64, ms: u64, n: u64, bytes: u64) {
        for i in 0..n { c.on_stream_chunk(from + ms * i / (n - 1), bytes / n, false); }
    }

    // --- arrival times only ---

    #[test]
    fn a_smoothly_streamed_reply_is_timed_from_its_first_chunk_to_its_last() {
        let mut c = clock();
        c.on_stream_chunk(2_500, 400, false);
        c.on_stream_chunk(3_500, 400, false);
        c.on_stream_chunk(4_500, 400, false);
        c.on_stream_chunk(5_500, 400, false);
        assert_speed(c.finish(5_700, 400, 0), 3_000, 133.3);
        assert_eq!(c.first_token_ms(2_500, 0), Some(1_500));
        let mut c = clock();
        stream(&mut c, 2_000, 10_000, 100, 4_000);
        assert_speed(c.finish(12_100, 1_000, 0), 10_000, 100.0);
    }

    #[test]
    fn tools_and_permission_waits_are_left_out() {
        let mut c = clock();
        c.on_stream_chunk(2_000, 320, false);
        c.on_stream_chunk(3_000, 320, false);
        c.on_tool_call(4_000, "tc-1", "in_progress");
        c.on_permission_request(4_100, "agy:r1");
        c.on_permission_resolved(29_100, "agy:r1");
        c.on_tool_update(64_000, "tc-1", "completed");
        c.on_stream_chunk(66_000, 480, false);
        c.on_stream_chunk(67_500, 480, false);
        c.on_stream_chunk(69_000, 480, false);
        assert_speed(c.finish(69_200, 400, 0), 5_000, 80.0);
    }

    #[test]
    fn a_reply_delivered_in_one_burst_is_not_timed_by_the_burst() {
        // the "Last Turn" that read 2688.2 tok/s: first token 21 s, duration 22 s, 1.5k tokens
        let mut c = clock();
        stream(&mut c, 22_000, 560, 60, 6_000);
        assert_speed(c.finish(23_000, 1_500, 0), 22_000, 68.2);
        assert_eq!(c.first_token_ms(22_000, 0), None);
        // also when it comes in a few large pieces, or as one
        let mut c = clock();
        stream(&mut c, 22_000, 560, 3, 6_000);
        assert_speed(c.finish(23_000, 1_500, 0), 22_000, 68.2);
        let mut c = clock();
        c.on_stream_chunk(22_000, 6_000, false);
        assert_speed(c.finish(23_000, 1_500, 0), 22_000, 68.2);
    }

    #[test]
    fn silent_thinking_counts_on_neither_side() {
        let mut c = clock();
        // 1,000 tokens of thinking the agent only counts, then 500 of text over 5 s
        stream(&mut c, 11_000, 5_000, 50, 2_000);
        assert_speed(c.finish(16_100, 1_500, 1_000), 5_000, 100.0);
        assert_eq!(c.first_token_ms(11_000, 1_000), None);
        // thinking that streams counts on both
        let mut c = clock();
        for i in 0..=40 { c.on_stream_chunk(2_000 + i * 250, 100, true); }
        stream(&mut c, 12_100, 4_900, 50, 2_000);
        assert_speed(c.finish(17_100, 1_500, 1_000), 15_000, 100.0);
        assert_eq!(c.first_token_ms(2_000, 1_000), Some(1_000));
    }

    #[test]
    fn silent_tool_arguments_are_not_timed_by_the_text_after_them() {
        let mut c = clock();
        c.on_tool_call(11_000, "tc-write", "in_progress");
        c.on_tool_update(12_000, "tc-write", "completed");
        c.on_stream_chunk(12_500, 8, false);
        c.on_stream_chunk(12_800, 8, false);
        assert_speed(c.finish(13_000, 1_510, 0), 11_000, 137.3);
    }

    #[test]
    fn a_missing_tool_end_ends_when_text_goes_on() {
        let mut c = clock();
        c.on_tool_call(2_000, "tc-orphan", "in_progress");
        c.on_stream_chunk(10_000, 400, false);
        c.on_stream_chunk(12_000, 400, false);
        assert_speed(c.finish(12_100, 200, 0), 2_000, 100.0);
    }

    #[test]
    fn a_very_short_reply_has_no_speed() {
        let mut c = clock();
        c.on_stream_chunk(3_000, 2, false);
        assert_eq!(c.finish(3_050, 1, 0), None);
        let mut c = clock();
        c.on_stream_chunk(3_000, 160, false);
        c.on_stream_chunk(3_100, 40, false);
        assert_eq!(c.finish(3_150, 50, 0), None);
    }

    // --- requests the agent marks ---

    #[test]
    fn a_marked_request_is_timed_whatever_way_its_text_arrives() {
        // the same turn: the answer starts after 2 s, the text is held back until 21 s
        let mut c = clock();
        c.on_request_usage(3_000, 966_035);
        c.on_request_block(Some("m1"), true);
        stream(&mut c, 22_000, 560, 60, 3_400);
        c.on_request_block(Some("m1"), false);
        c.on_request_usage(22_600, 967_532);
        c.on_request_usage(22_900, 967_532);   // the turn's cost, with the same size
        assert_speed(c.finish(23_000, 1_500, 0), 19_600, 76.5);
        assert_eq!(c.first_token_ms(22_000, 0), Some(2_000));
        // thinking makes the ratio of bytes to tokens meaningless
        assert_eq!(c.text_sample(1_500, 0), (0, 0));
    }

    #[test]
    fn a_marked_reply_that_streams_smoothly_keeps_its_speed() {
        let mut c = clock();
        c.on_request_usage(2_000, 50_001);
        stream(&mut c, 2_000, 10_000, 100, 4_000);
        c.on_request_usage(12_000, 51_000);
        assert_speed(c.finish(12_200, 1_000, 0), 10_000, 100.0);
        assert_eq!(c.text_sample(1_000, 0), (4_000, 999));
    }

    #[test]
    fn marked_requests_leave_out_tools_waits_and_prefill_between_them() {
        let mut c = clock();
        c.on_request_usage(2_500, 10_000);
        // the call is announced while its arguments are still being written
        c.on_tool_call(3_000, "t1", "pending");
        c.on_request_block(Some("m1"), false);
        c.on_request_usage(7_500, 10_500);
        c.on_permission_request(7_600, "r1");
        c.on_permission_resolved(60_000, "r1");
        c.on_tool_update(90_000, "t1", "completed");
        c.on_request_usage(93_000, 14_000);
        stream(&mut c, 93_000, 3_000, 30, 1_200);
        c.on_request_block(Some("m2"), false);
        c.on_request_usage(96_000, 14_300);
        assert_speed(c.finish(96_100, 800, 0), 8_000, 100.0);
        assert_eq!(c.text_sample(800, 0), (1_200, 300));
    }

    #[test]
    fn a_marked_request_whose_start_was_held_back_too_gets_all_its_time() {
        let mut c = clock();
        c.on_request_usage(22_000, 966_035);
        stream(&mut c, 22_000, 560, 60, 6_000);
        c.on_request_usage(22_560, 967_535);
        assert_speed(c.finish(23_000, 1_500, 0), 21_560, 69.6);
        assert_eq!(c.first_token_ms(22_000, 0), None);
    }

    #[test]
    fn a_request_that_broke_off_does_not_turn_the_pauses_into_requests() {
        let mut c = clock();
        c.on_request_usage(2_000, 10_000);      // breaks off without an end
        c.on_request_usage(5_000, 10_400);      // tried again with a slightly longer prompt: looks like the end
        c.on_request_block(Some("m2"), false);
        c.on_request_usage(9_000, 10_800);
        assert_speed(c.finish(9_100, 400, 0), 4_000, 100.0);
        // a block that comes after its request's end changes nothing
        c.on_request_block(Some("m2"), false);
        assert_speed(c.finish(9_100, 400, 0), 4_000, 100.0);
    }

    #[test]
    fn a_report_before_the_first_answer_is_not_its_start() {
        // a rate limit comes with the size the last turn ended on
        let mut c = clock();
        c.on_request_usage(1_100, 9_000);
        c.on_request_usage(3_000, 9_100);
        c.on_request_block(Some("m1"), false);
        c.on_request_usage(6_000, 9_400);
        assert_speed(c.finish(6_100, 300, 0), 3_000, 100.0);
        assert_eq!(c.first_token_ms(5_000, 0), Some(2_000));
        // or with one not seen before
        let mut c = clock();
        c.on_request_usage(1_100, 9_050);
        c.on_request_usage(3_000, 9_100);
        c.on_request_block(Some("m1"), false);
        c.on_request_usage(6_000, 9_400);
        assert_speed(c.finish(6_100, 300, 0), 3_000, 100.0);
        assert_eq!(c.first_token_ms(5_000, 0), Some(2_000));
    }

    #[test]
    fn a_compaction_does_not_count_as_a_request() {
        let mut c = clock();
        c.on_request_usage(2_000, 900_000);
        c.on_request_usage(6_000, 900_400);
        c.on_context_replaced();
        c.on_request_usage(40_000, 30_000);     // the size after it
        c.on_request_usage(43_000, 32_000);     // the next answer starts
        c.on_request_block(Some("m2"), false);
        c.on_request_usage(46_000, 32_300);
        assert_speed(c.finish(46_100, 700, 0), 7_000, 100.0);
    }

    #[test]
    fn requests_that_are_only_part_of_the_turn_are_not_used() {
        let mut c = clock();
        c.on_request_usage(2_000, 10_000);
        c.on_request_usage(4_000, 10_200);
        assert_speed(c.finish(21_000, 2_000, 0), 20_000, 100.0);
    }

    #[test]
    fn a_very_short_marked_reply_has_no_speed() {
        let mut c = clock();
        c.on_request_usage(3_000, 10_000);
        c.on_stream_chunk(3_010, 2, false);
        c.on_request_usage(3_040, 10_004);
        assert_eq!(c.finish(3_050, 5, 0), None);
        assert_eq!(c.first_token_ms(3_010, 0), Some(2_000));
    }

    // --- learning bytes per token ---

    #[test]
    fn only_text_with_known_tokens_teaches_bytes_per_token() {
        let mut c = clock();
        stream(&mut c, 2_000, 5_000, 50, 2_000);
        assert_eq!(c.text_sample(1_500, 1_000), (2_000, 500));
        assert_eq!(c.text_sample(500, 0), (2_000, 500));
        // thinking showed, but the agent does not count it
        c.on_stream_chunk(7_100, 40, true);
        assert_eq!(c.text_sample(500, 0), (0, 0));
        let mut c = clock();
        stream(&mut c, 2_000, 5_000, 50, 2_000);
        c.on_tool_call(7_000, "t", "completed");
        assert_eq!(c.text_sample(500, 0), (0, 0));
    }
}
