//! Keeps track of each conversation's prompt cache for the hint above the composer (usage/cache.rs has the arithmetic).
//! Claude Code's usage per model request reaches ACP only as a raw SDK message, which its adapter forwards on request;
//! Antigravity's comes with the turn's result and `usage_update.used`.
//!
//! claude-agent-acp compacts a large conversation left idle shortly before its cache expires (54 min of the hour). It
//! shows as one more tool call, easily missed, so a finished compaction also gets a notice of its own in the log.

use super::state::*;
use super::{session_model_key, Hub, Locked};
use crate::json::Value;
use crate::protocol::{self, BridgeNotice, CompactionCause, ContextCompaction, LeashMeta, NoticeKind, NoticeSeverity, PromptCache, PromptCachePush};
use crate::rt;
use crate::usage::cache::{reported_ttl_ms, CacheNote, CachePolicy};
use crate::usage::TokenBreakdown;

/// The adapter's notification for the raw messages asked for in the session's `_meta`.
pub(crate) const RAW_MESSAGE: &str = "_claude/sdkMessage";
/// The list may name a turn's end a little later than we saw it.
const ELSEWHERE_SLACK_MS: u64 = 2 * 60_000;

/// `_meta` of session/new|load|resume that has claude-agent-acp forward what the cache clock needs.
pub(crate) fn raw_messages_meta() -> Value {
    obj! { "claudeCode" => obj! { "emitRawSDKMessages" => vec![
        obj! { "type" => "assistant" },
        obj! { "type" => "system", "subtype" => "compact_boundary" },
        obj! { "type" => "conversation_reset" },
    ] } }
}

/// The cache as the apps may show it: not once the conversation is set to another model.
pub(crate) fn current(s: &Session) -> Option<&PromptCache> {
    s.cache_note.as_ref().filter(|n| n.model_option == session_model_key(s))?;
    s.cache.as_ref()
}

/// The compaction a tool update of claude-agent-acp reports the end of (its `compact` call; the facts come once).
pub(crate) fn finished_compaction(u: &Value) -> Option<ContextCompaction> {
    if !u.get("sessionUpdate").str_or_empty().starts_with("tool_call") || u.at(&["_meta", "claudeCode", "toolName"]).as_str() != Some("compact") { return None; }
    let facts = u.get("rawOutput");
    let cause = match facts.get("trigger").as_str()? {
        "idle" => CompactionCause::Idle,
        "automatic" => CompactionCause::Automatic,
        _ => CompactionCause::Manual,
    };
    Some(ContextCompaction {
        cause, at: rt::now_ms(), before_tokens: facts.get("preTokens").as_u64(), after_tokens: facts.get("postTokens").as_u64(),
        tool_call_id: u.get("toolCallId").as_str()?.to_string(),
    })
}

/// ACP Session Compaction RFD (e.g. codex-acp when opted in): a compaction completed.
pub(crate) fn rfd_compaction_completed(u: &Value) -> bool {
    u.get("sessionUpdate").as_str() == Some("compaction_update") && u.get("status").as_str() == Some("completed")
}

fn compaction_notice(c: &ContextCompaction) -> Value {
    BridgeNotice { notice: NoticeKind::ContextCompacted, severity: NoticeSeverity::Info, description: None, compaction: Some(c.clone()) }.update(LeashMeta::synthetic().meta())
}

impl Hub {
    /// A compaction is through: say so in the log. One between turns is kept until the next message, for whoever opens
    /// the conversation later.
    pub(crate) fn note_compaction(&self, st: &mut Locked<'_>, sid: &str, c: ContextCompaction) {
        self.record(st, sid, compaction_notice(&c));
        st.outbox.push(super::HubEvent::Compacted { session_id: sid.to_string() });
        let Some(s) = st.sessions.get_mut(sid).filter(|s| !s.running && s.loading.is_none()) else { return };
        if let Some(store) = &self.usage { store.save_compaction(&self.id, sid, Some(&c)); }
        s.compaction = Some(c);
    }

    pub(crate) fn forget_compaction(&self, s: &mut Session) {
        if s.compaction.take().is_none() { return; }
        if let Some(store) = &self.usage { store.save_compaction(&self.id, &s.session_id, None); }
    }

    /// The agent's replay of a loaded conversation has no trace of a compaction: add the one it ends on.
    pub(crate) fn restore_compaction(&self, st: &mut Locked<'_>, sid: &str) {
        let Some(store) = &self.usage else { return };
        let changed = st.listed_at.get(sid).copied();
        let Some(s) = st.sessions.get_mut(sid) else { return };
        if s.compaction.is_none() { s.compaction = store.compaction(&self.id, sid); }
        let Some(c) = s.compaction.clone() else { return };
        if changed.is_some_and(|t| t > c.at + ELSEWHERE_SLACK_MS) { self.forget_compaction(s); return; }
        self.record(st, sid, compaction_notice(&c));
        st.outbox.push(super::HubEvent::Compacted { session_id: sid.to_string() });
    }

    /// A raw SDK message of Claude Code: a model request of the main conversation starts the cache's clock over; a
    /// compaction or a reset leaves a context that is in no cache.
    pub(crate) fn on_raw_message(&self, st: &mut Locked<'_>, params: &Value) {
        if self.cache_policy != CachePolicy::Reported { return; }
        let sid = params.get("sessionId").str_or_empty().to_string();
        let msg = params.get("message");
        let Some(s) = st.sessions.get_mut(&sid) else { return };
        match msg.get("type").as_str().unwrap_or("") {
            "system" if msg.get("subtype").as_str() == Some("compact_boundary") => {
                s.last_active = rt::now_ms();
                s.speed_clock.on_context_replaced();
                self.forget_cache(st, &sid);
                st.outbox.push(super::HubEvent::Compacted { session_id: sid });
            }
            "conversation_reset" => {
                s.last_active = rt::now_ms();
                s.speed_clock.on_context_replaced();
                self.forget_cache(st, &sid);
                st.outbox.push(super::HubEvent::Compacted { session_id: sid });
            }
            "assistant" if msg.get("parent_tool_use_id").is_null() => {
                let m = msg.get("message");
                let model = m.get("model").as_str().unwrap_or("");
                if model.is_empty() || model == "<synthetic>" { return; }
                s.last_active = rt::now_ms();
                if s.running {
                    let thinking = m.get("content").items().iter().any(|b| matches!(b.get("type").as_str(), Some("thinking" | "redacted_thinking")));
                    s.speed_clock.on_request_block(m.get("id").as_str(), thinking);
                }
                let usage = TokenBreakdown::from_value(m.get("usage"));
                let known = s.cache_note.as_ref().map(|n| n.ttl_ms);
                let cached = usage.cached_read_tokens + usage.cached_write_tokens > 0;
                let Some(ttl_ms) = reported_ttl_ms(&usage).or(known).filter(|_| cached) else { return };
                // one message per content block: the request is as old as the first of them
                let id = m.get("id").as_str().map(String::from);
                let again = id.is_some() && id == s.cache_message;
                let at = s.cache_note.as_ref().filter(|_| again).map(|n| n.at).unwrap_or_else(rt::now_ms);
                s.cache_message = id;
                s.cache_note = Some(CacheNote {
                    at, ttl_ms, assumed: false, tokens: usage.prompt_tokens(), model: model.to_string(),
                    model_option: session_model_key(s), noted_at: at,
                });
                // during a turn its end says it; Claude Code also works on its own (a background command finished)
                if !s.running && !again { self.publish_cache(st, &sid); }
            }
            _ => {}
        }
    }

    /// A turn's result came: for an agent that does not say how long its cache is kept, note the cache it used.
    pub(crate) fn note_turn_cache(&self, s: &mut Session) {
        let CachePolicy::Assumed(ttl_ms) = self.cache_policy else { return };
        let read: u64 = s.accum_models.iter().map(|m| m.tokens.cached_read_tokens).sum();
        s.cache_note = match (s.accum_models.first(), s.context_used) {
            (Some(m), Some(tokens)) if read > 0 && tokens > 0 => {
                let now = rt::now_ms();
                Some(CacheNote { at: now, ttl_ms, assumed: true, tokens, model: m.model.clone(), model_option: session_model_key(s), noted_at: now })
            }
            _ => None,
        };
    }

    /// Price the noted cache, keep it and tell the phones.
    pub(crate) fn publish_cache(&self, st: &mut Locked<'_>, sid: &str) {
        let Some(store) = self.usage.as_ref().filter(|_| self.cache_policy != CachePolicy::Off) else { return };
        let Some(s) = st.sessions.get_mut(sid) else { return };
        if let Some(n) = &mut s.cache_note { n.noted_at = rt::now_ms(); }
        if s.cache_note.is_some() || s.cache.is_some() { store.save_cache_note(&self.id, sid, s.cache_note.as_ref()); }
        let before = s.cache.take();
        s.cache = s.cache_note.as_ref().and_then(|n| store.price_cache(&self.id, sid, n));
        if s.cache != before { self.broadcast_cache(s); }
    }

    pub(crate) fn broadcast_cache(&self, s: &Session) {
        if self.cache_policy == CachePolicy::Off { return; }
        self.broadcast(protocol::push("prompt_cache", &PromptCachePush {
            agent_id: self.id.clone(), session_id: s.session_id.clone(), cache: current(s).cloned(),
        }));
    }

    /// The context is not what was cached any more (compacted, rewound, or it went on elsewhere).
    pub(crate) fn forget_cache(&self, st: &mut Locked<'_>, sid: &str) {
        let Some(s) = st.sessions.get_mut(sid) else { return };
        s.cache_message = None;
        if s.cache_note.take().is_none() && s.cache.is_none() { return; }
        if let Some(store) = &self.usage { store.save_cache_note(&self.id, sid, None); }
        if s.cache.take().is_some() { self.broadcast_cache(s); }
    }

    /// Whether the last request of a conversation is still in the provider's cache, as far as anyone told.
    pub(crate) fn is_cached(&self, sid: &str) -> bool {
        let noted = self.lock().sessions.get(sid).and_then(|s| s.cache_note.clone());
        noted.or_else(|| self.usage.as_ref()?.cache_note(&self.id, sid)).is_some_and(|n| n.at + n.ttl_ms > rt::now_ms())
    }

    /// A conversation is being loaded: what an earlier run of the bridge noted about it still holds, unless it was
    /// changed after that by another client.
    pub(crate) fn restore_cache(&self, st: &mut Locked<'_>, sid: &str) {
        let Some(store) = self.usage.as_ref().filter(|_| self.cache_policy != CachePolicy::Off) else { return };
        let changed = st.listed_at.get(sid).copied();
        let Some(s) = st.sessions.get_mut(sid) else { return };
        if s.cache_note.is_none() { s.cache_note = store.cache_note(&self.id, sid); }
        let Some(n) = &s.cache_note else { return };
        if changed.is_some_and(|c| c > n.noted_at + ELSEWHERE_SLACK_MS) { self.forget_cache(st, sid); return; }
        if s.cache.is_none() { s.cache = store.price_cache(&self.id, sid, n); }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::client::Client;
    use crate::hub::{HubOptions, Locks};
    use crate::json::Map;
    use crate::usage::cache::{GEMINI_TTL_MS, HOUR_MS, MINUTE_MS};
    use crate::usage::{ModelUsageEntry, UsageRecord, UsageStore};
    use std::sync::{Arc, Mutex};

    type Got = Arc<Mutex<Vec<Value>>>;

    fn hub(id: &str, policy: CachePolicy, store: &UsageStore) -> (Hub, Got) {
        let h = Hub::new(HubOptions {
            id: id.into(), log: Arc::new(|_| {}), locks: Locks::Off, idle_close_ms: 0, usage: Some(store.clone()), prompt_cache: policy, ..Default::default()
        });
        let got: Got = Arc::new(Mutex::new(Vec::new()));
        let g = got.clone();
        h.add_client(&Client::new(1, Box::new(move |v| g.lock().unwrap().push(v)), Map::new()));
        { let mut st = h.lock(); h.session_mut(&mut st, "s1", Some("/tmp")); }
        got.lock().unwrap().clear();
        (h, got)
    }

    fn pushes(got: &Got) -> Vec<Value> { got.lock().unwrap().iter().filter(|m| m.get("op").as_str() == Some("prompt_cache")).cloned().collect() }

    fn request(h: &Hub, id: &str, parent: Value, usage: Value) {
        h.on_agent_notification(RAW_MESSAGE, obj! { "sessionId" => "s1", "message" => obj! {
            "type" => "assistant", "parent_tool_use_id" => parent, "message" => obj! { "id" => id, "model" => "claude-opus-5-6", "usage" => usage },
        } });
    }

    fn usage(read: u64, w5m: u64, w1h: u64) -> Value {
        obj! { "input_tokens" => 0, "output_tokens" => 10, "cache_read_input_tokens" => read, "cache_creation_input_tokens" => w5m + w1h,
            "cache_creation" => obj! { "ephemeral_5m_input_tokens" => w5m, "ephemeral_1h_input_tokens" => w1h } }
    }

    #[test]
    fn a_turns_speed_is_timed_by_the_requests_claude_reports() {
        let store = UsageStore::memory();
        let (h, _) = hub("claude", CachePolicy::Reported, &store);
        { let mut st = h.lock(); let s = st.sessions.get_mut("s1").unwrap(); s.running = true; s.speed_clock.reset(rt::now_ms(), 4.0, None); }
        let context = |used: u64| h.on_agent_notification("session/update", obj! { "sessionId" => "s1", "update" => obj! {
            "sessionUpdate" => "usage_update", "used" => used, "size" => 1_000_000, "_meta" => obj! { "_claude/model" => "claude-opus-5-6" },
        } });
        let block = |kind: &str| h.on_agent_notification(RAW_MESSAGE, obj! { "sessionId" => "s1", "message" => obj! {
            "type" => "assistant", "parent_tool_use_id" => Value::Null,
            "message" => obj! { "id" => "m1", "model" => "claude-opus-5-6", "content" => vec![obj! { "type" => kind }] },
        } });
        context(10_000);
        rt::sleep_ms(400);
        // held back until the thinking is done, then all at once
        block("thinking");
        for _ in 0..20 {
            h.on_agent_notification("session/update", obj! { "sessionId" => "s1", "update" => obj! {
                "sessionUpdate" => "agent_message_chunk", "content" => obj! { "type" => "text", "text" => "word ".repeat(4) },
            } });
        }
        block("text");
        context(10_150);
        let mut st = h.lock();
        let clock = &mut st.sessions.get_mut("s1").unwrap().speed_clock;
        let speed = clock.finish(rt::now_ms(), 150, 0).expect("a speed");
        assert!((400..2_000).contains(&speed.generation_ms), "{speed:?}");
        assert!(speed.tokens_per_second <= 375.0, "{speed:?}");
        assert_eq!(clock.text_sample(150, 0), (0, 0));
    }

    #[test]
    fn claude_requests_start_the_clock_with_the_time_they_report() {
        let store = UsageStore::memory();
        let (h, got) = hub("claude", CachePolicy::Reported, &store);
        let before = rt::now_ms();
        request(&h, "m1", Value::Null, usage(190_000, 0, 10_000));
        let c = pushes(&got).pop().expect("pushed").get("cache").clone();
        assert_eq!(c.get("ttlMs").as_u64(), Some(HOUR_MS));
        assert!(c.get("expiresAt").as_u64().unwrap() >= before + HOUR_MS);
        assert_eq!(c.get("contextTokens").as_u64(), Some(200_000));
        assert_eq!(c.get("hitUsd").as_f64(), Some(0.04));
        assert_eq!(c.get("missUsd").as_f64(), Some(1.6));
        assert_eq!((c.get("notable").as_bool(), c.get("assumed").as_bool()), (Some(true), Some(false)));
        // nothing of it reaches the phones raw
        assert!(!got.lock().unwrap().iter().any(|m| m.get("op").as_str() == Some("notification")));

        // the message's next content block, a subagent's request and a synthetic banner change nothing
        let n = pushes(&got).len();
        request(&h, "m1", Value::Null, usage(190_000, 0, 10_000));
        request(&h, "m2", Value::from("toolu_1"), usage(0, 5_000, 0));
        assert_eq!(pushes(&got).len(), n);
        // a pure hit keeps the time the cache had
        request(&h, "m3", Value::Null, usage(200_000, 0, 0));
        assert_eq!(pushes(&got).pop().unwrap().at(&["cache", "ttlMs"]).as_u64(), Some(HOUR_MS));
        // paid by usage credits: five minutes, and a cheaper write
        request(&h, "m4", Value::Null, usage(0, 200_000, 0));
        let c = pushes(&got).pop().unwrap().get("cache").clone();
        assert_eq!((c.get("ttlMs").as_u64(), c.get("missUsd").as_f64()), (Some(5 * MINUTE_MS), Some(1.0)));
    }

    #[test]
    fn during_a_turn_its_end_tells_and_a_compaction_forgets() {
        let store = UsageStore::memory();
        let (h, got) = hub("claude", CachePolicy::Reported, &store);
        h.lock().sessions.get_mut("s1").unwrap().running = true;
        request(&h, "m1", Value::Null, usage(0, 0, 60_000));
        assert!(pushes(&got).is_empty());
        { let mut st = h.lock(); st.sessions.get_mut("s1").unwrap().running = false; h.publish_cache(&mut st, "s1"); }
        assert_eq!(pushes(&got).len(), 1);
        assert!(store.cache_note("claude", "s1").is_some());
        h.on_agent_notification(RAW_MESSAGE, obj! { "sessionId" => "s1", "message" => obj! { "type" => "system", "subtype" => "compact_boundary" } });
        let all = pushes(&got);
        assert_eq!(all.len(), 2);
        assert!(all[1].get("cache").is_null());
        assert!(store.cache_note("claude", "s1").is_none());
    }

    #[test]
    fn a_restarted_bridge_remembers_unless_the_conversation_went_on_elsewhere() {
        let store = UsageStore::memory();
        let (h, _) = hub("claude", CachePolicy::Reported, &store);
        request(&h, "m1", Value::Null, usage(0, 0, 60_000));
        let cache = h.lock().sessions.get("s1").unwrap().cache.clone();
        assert!(cache.is_some());

        let (again, _) = hub("claude", CachePolicy::Reported, &store);
        { let mut st = again.lock(); again.restore_cache(&mut st, "s1"); assert_eq!(st.sessions.get("s1").unwrap().cache, cache); }

        let (later, _) = hub("claude", CachePolicy::Reported, &store);
        let mut st = later.lock();
        st.listed_at.insert("s1".into(), rt::now_ms() + 10 * MINUTE_MS);
        later.restore_cache(&mut st, "s1");
        assert!(st.sessions.get("s1").unwrap().cache.is_none());
        assert!(store.cache_note("claude", "s1").is_none());
    }

    #[test]
    fn another_model_has_no_cache_until_it_is_set_back() {
        let store = UsageStore::memory();
        let (h, got) = hub("claude", CachePolicy::Reported, &store);
        let set = |model: &str| h.on_agent_notification("session/update", obj! { "sessionId" => "s1", "update" => obj! {
            "sessionUpdate" => "config_option_update", "configOptions" => vec![obj! { "id" => "model", "category" => "model", "currentValue" => model }],
        } });
        set("claude-opus-5-6");
        request(&h, "m1", Value::Null, usage(0, 0, 60_000));
        set("claude-sonnet-5-6");
        assert!(pushes(&got).pop().unwrap().get("cache").is_null());
        set("claude-opus-5-6");
        assert!(pushes(&got).pop().unwrap().get("cache").is_object());
    }

    #[test]
    fn antigravity_is_assumed_and_only_after_a_hit() {
        let store = UsageStore::memory();
        let (h, got) = hub("agy", CachePolicy::Assumed(GEMINI_TTL_MS), &store);
        let turn = |read: u64| {
            let mut st = h.lock();
            let s = st.sessions.get_mut("s1").unwrap();
            s.context_used = Some(300_000);
            let tokens = TokenBreakdown { input_tokens: 20_000, cached_read_tokens: read, output_tokens: 500, ..Default::default() };
            s.accum_models = vec![ModelUsageEntry { model: "gemini-4-carbon".into(), tokens }];
            h.note_turn_cache(s);
            h.publish_cache(&mut st, "s1");
        };
        turn(0);
        assert!(pushes(&got).is_empty());
        turn(280_000);
        let c = pushes(&got).pop().unwrap().get("cache").clone();
        assert_eq!((c.get("ttlMs").as_u64(), c.get("assumed").as_bool()), (Some(6 * HOUR_MS), Some(true)));
        assert!(c.get("missUsd").as_f64().unwrap() > c.get("hitUsd").as_f64().unwrap());
        turn(0);
        assert!(pushes(&got).pop().unwrap().get("cache").is_null());
    }

    #[test]
    fn savings_count_what_was_read_less_what_writing_cost() {
        let store = UsageStore::memory();
        let tokens = TokenBreakdown { cached_read_tokens: 1_000_000, cached_write_tokens: 100_000, ..Default::default() };
        store.record(UsageRecord {
            ts: 1, agent: "claude".into(), session_id: "s1".into(), cwd: None, kind: "turn".into(),
            models: vec![ModelUsageEntry { model: "claude-opus-5-6".into(), tokens }], reported_cost_usd: None, session_cost_usd: None, duration_ms: None,
        });
        let note = CacheNote { at: 1, ttl_ms: HOUR_MS, assumed: false, tokens: 10_000, model: "claude-opus-5-6".into(), model_option: String::new(), noted_at: 1 };
        // 1M read at $0.20 instead of $4, 100K written at $8 instead of $4
        let c = store.price_cache("claude", "s1", &note).unwrap();
        assert_eq!(c.saved_usd, Some(3.4));
        assert!(!c.notable);
        assert!(store.price_cache("claude", "s1", &CacheNote { model: "no-such-model".into(), ..note }).is_none());
    }

    #[test]
    fn an_idle_compaction_is_told_once_and_again_after_a_reload_until_the_next_message() {
        let store = UsageStore::memory();
        let (h, got) = hub("claude", CachePolicy::Reported, &store);
        let update = |u: Value| h.on_agent_notification("session/update", obj! { "sessionId" => "s1", "update" => u });
        let meta = || obj! { "claudeCode" => obj! { "toolName" => "compact" } };
        let subscribed = Client::new(2, { let g = got.clone(); Box::new(move |v| g.lock().unwrap().push(v)) }, Map::new());
        h.lock().sessions.get_mut("s1").unwrap().subscribe(&subscribed);
        update(obj! { "sessionUpdate" => "tool_call", "toolCallId" => "c1", "title" => "Compact conversation", "kind" => "think", "status" => "in_progress", "_meta" => meta() });
        update(obj! { "sessionUpdate" => "tool_call_update", "toolCallId" => "c1", "status" => "completed", "_meta" => meta() });
        update(obj! { "sessionUpdate" => "tool_call_update", "toolCallId" => "c1", "_meta" => meta(),
            "rawOutput" => obj! { "trigger" => "idle", "preTokens" => 372_000, "postTokens" => 19_000, "durationMs" => 60_000 } });
        let notices = |h: &Hub| h.lock().sessions.get("s1").unwrap().events.iter().filter(|e| e.update.get("sessionUpdate").as_str() == Some("notice")).map(|e| (*e.update).clone()).collect::<Vec<_>>();
        let told = notices(&h);
        assert_eq!(told.len(), 1);
        let c = told[0].get("compaction");
        assert_eq!((c.get("cause").as_str(), c.get("beforeTokens").as_u64(), c.get("afterTokens").as_u64()), (Some("idle"), Some(372_000), Some(19_000)));
        assert!(got.lock().unwrap().iter().any(|m| m.at(&["update", "notice"]).as_str() == Some("contextCompacted")));

        // the bridge restarted: the replay does not have it
        let (again, _) = hub("claude", CachePolicy::Reported, &store);
        { let mut st = again.lock(); again.restore_compaction(&mut st, "s1"); }
        assert_eq!(notices(&again).len(), 1);
        { let mut st = again.lock(); let s = st.sessions.get_mut("s1").unwrap(); again.forget_compaction(s); }
        let (later, _) = hub("claude", CachePolicy::Reported, &store);
        { let mut st = later.lock(); later.restore_compaction(&mut st, "s1"); }
        assert!(notices(&later).is_empty());
    }

    #[test]
    fn only_claude_is_asked_for_raw_messages() {
        let store = UsageStore::memory();
        let (claude, _) = hub("claude", CachePolicy::Reported, &store);
        let meta = claude.with_session_meta(obj! { "cwd" => "/tmp" });
        assert_eq!(meta.at(&["_meta", "claudeCode", "emitRawSDKMessages"]).items().len(), 3);
        let (codex, _) = hub("codex", CachePolicy::Off, &store);
        assert!(codex.with_session_meta(obj! { "cwd" => "/tmp" }).get("_meta").is_null());
        request(&codex, "m1", Value::Null, usage(0, 0, 60_000));
        assert!(codex.lock().sessions.get("s1").unwrap().cache.is_none());
    }
}
