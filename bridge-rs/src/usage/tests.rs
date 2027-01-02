//! Tests grounded in real ACP probe captures from Antigravity (`agy` 1.5.31),
//! Claude Code (`@agentclientprotocol/claude-agent-acp` 0.109.1), and
//! Codex (`@agentclientprotocol/codex-acp` 2.13.0).

use super::*;
use crate::json;
use crate::localtime;
use std::collections::HashMap;
use std::sync::Arc;

// ------------------------------------------------------------------ real probe fixtures

const AGY_SESSION_CONFIG: &str = r#"[
  {
    "id": "model", "name": "Model", "category": "model", "type": "select",
    "currentValue": "gemini-4-neon",
    "options": [
      { "value": "gemini-4-neon", "name": "Gemini 4 Neon" },
      { "value": "gemini-4-carbon", "name": "Gemini 4 Carbon" },
      { "value": "gemini-4-hydrogen", "name": "Gemini 4 Hydrogen" },
      { "value": "claude-opus-5-5", "name": "Claude Opus 5.5" }
    ]
  }
]"#;

const AGY_TURN1_RESULT: &str = r#"{
  "stopReason": "end_turn",
  "usage": {
    "inputTokens": 10977,
    "outputTokens": 35,
    "cachedReadTokens": 0,
    "cachedWriteTokens": 0,
    "thoughtTokens": 33,
    "totalTokens": 11012
  }
}"#;

const AGY_TURN2_RESULT: &str = r#"{
  "stopReason": "end_turn",
  "usage": {
    "inputTokens": 2315,
    "outputTokens": 26,
    "cachedReadTokens": 8778,
    "cachedWriteTokens": 0,
    "thoughtTokens": 24,
    "totalTokens": 11119
  }
}"#;

const CLAUDE_SESSION_CONFIG: &str = r#"[
  {
    "id": "model", "name": "Model", "category": "model", "type": "select",
    "currentValue": "default",
    "options": [
      { "value": "default", "name": "Default (recommended)", "description": "Opus 5.5" },
      { "value": "opus", "name": "Opus 5.5" },
      { "value": "sonnet", "name": "Sonnet 5.5" }
    ]
  }
]"#;

const CLAUDE_TURN1_RESULT: &str = r#"{
  "stopReason": "end_turn",
  "usage": {
    "inputTokens": 2,
    "outputTokens": 119,
    "cachedReadTokens": 0,
    "cachedWriteTokens": 24567,
    "totalTokens": 24688
  },
  "_meta": {
    "quota": {
      "token_count": {
        "totalTokens": 24688,
        "inputTokens": 2,
        "cachedInputTokens": 0,
        "cachedWriteTokens": 24567,
        "outputTokens": 119,
        "reasoningOutputTokens": 0
      },
      "model_usage": [
        {
          "model": "claude-haiku-5-5",
          "token_count": {
            "totalTokens": 1221,
            "inputTokens": 1209,
            "cachedInputTokens": 0,
            "cachedWriteTokens": 0,
            "outputTokens": 12,
            "reasoningOutputTokens": 0
          }
        },
        {
          "model": "claude-opus-5-5",
          "token_count": {
            "totalTokens": 24688,
            "inputTokens": 2,
            "cachedInputTokens": 0,
            "cachedWriteTokens": 24567,
            "outputTokens": 119,
            "reasoningOutputTokens": 0
          }
        }
      ]
    }
  }
}"#;

const CLAUDE_TURN1_USAGE_UPDATE: &str = r#"{
  "sessionUpdate": "usage_update",
  "used": 24688,
  "size": 1000000,
  "cost": { "amount": 0.1990509, "currency": "USD" },
  "_meta": { "_claude/origin": { "kind": "human" }, "_claude/model": "claude-opus-5-5" }
}"#;

const CLAUDE_TURN2_RESULT: &str = r#"{
  "stopReason": "end_turn",
  "usage": {
    "inputTokens": 2,
    "outputTokens": 3,
    "cachedReadTokens": 24567,
    "cachedWriteTokens": 1280,
    "totalTokens": 25852
  },
  "_meta": {
    "quota": {
      "token_count": {
        "totalTokens": 25852,
        "inputTokens": 2,
        "cachedInputTokens": 24567,
        "cachedWriteTokens": 1280,
        "outputTokens": 3,
        "reasoningOutputTokens": 0
      },
      "model_usage": [
        {
          "model": "claude-opus-5-5",
          "token_count": {
            "totalTokens": 25852,
            "inputTokens": 2,
            "cachedInputTokens": 24567,
            "cachedWriteTokens": 1280,
            "outputTokens": 3,
            "reasoningOutputTokens": 0
          }
        }
      ]
    }
  }
}"#;

const CLAUDE_TURN2_USAGE_UPDATE: &str = r#"{
  "sessionUpdate": "usage_update",
  "used": 25852,
  "size": 1000000,
  "cost": { "amount": 0.2142723, "currency": "USD" },
  "_meta": { "_claude/origin": { "kind": "human" }, "_claude/model": "claude-opus-5-5" }
}"#;

// Resumed in a brand-new claude-agent-acp process via session/load: cost.amount continues cumulatively!
const CLAUDE_TURN3_RESUMED_RESULT: &str = r#"{
  "stopReason": "end_turn",
  "usage": {
    "inputTokens": 2,
    "outputTokens": 3,
    "cachedReadTokens": 25847,
    "cachedWriteTokens": 12018,
    "totalTokens": 37870
  },
  "_meta": {
    "quota": {
      "token_count": {
        "totalTokens": 37870,
        "inputTokens": 2,
        "cachedInputTokens": 25847,
        "cachedWriteTokens": 12018,
        "outputTokens": 3,
        "reasoningOutputTokens": 0
      },
      "model_usage": [
        {
          "model": "claude-opus-5-5",
          "token_count": {
            "totalTokens": 37870,
            "inputTokens": 2,
            "cachedInputTokens": 25847,
            "cachedWriteTokens": 12018,
            "outputTokens": 3,
            "reasoningOutputTokens": 0
          }
        }
      ]
    }
  }
}"#;

const CLAUDE_TURN3_RESUMED_USAGE_UPDATE: &str = r#"{
  "sessionUpdate": "usage_update",
  "used": 37870,
  "size": 1000000,
  "cost": { "amount": 0.3156537, "currency": "USD" },
  "_meta": { "_claude/model": "claude-opus-5-5" }
}"#;

const CODEX_TURN1_RESULT: &str = r#"{
  "stopReason": "end_turn",
  "usage": {
    "totalTokens": 19901,
    "inputTokens": 6968,
    "cachedReadTokens": 12928,
    "cachedWriteTokens": 0,
    "outputTokens": 5,
    "thoughtTokens": 0
  },
  "_meta": {
    "quota": {
      "token_count": {
        "totalTokens": 19901,
        "inputTokens": 6968,
        "cachedInputTokens": 12928,
        "cacheWriteInputTokens": 0,
        "outputTokens": 5,
        "reasoningOutputTokens": 0
      },
      "model_usage": [
        {
          "model": "gpt-6.2-sol",
          "token_count": {
            "totalTokens": 19901,
            "inputTokens": 6968,
            "cachedInputTokens": 12928,
            "cacheWriteInputTokens": 0,
            "outputTokens": 5,
            "reasoningOutputTokens": 0
          }
        }
      ]
    }
  }
}"#;

const CODEX_TURN2_RESULT: &str = r#"{
  "stopReason": "end_turn",
  "usage": {
    "totalTokens": 19922,
    "inputTokens": 24,
    "cachedReadTokens": 19893,
    "cachedWriteTokens": 0,
    "outputTokens": 5,
    "thoughtTokens": 0
  },
  "_meta": {
    "quota": {
      "token_count": {
        "totalTokens": 19922,
        "inputTokens": 24,
        "cachedInputTokens": 19893,
        "cacheWriteInputTokens": 0,
        "outputTokens": 5,
        "reasoningOutputTokens": 0
      },
      "model_usage": [
        {
          "model": "gpt-6.2-sol",
          "token_count": {
            "totalTokens": 19922,
            "inputTokens": 24,
            "cachedInputTokens": 19893,
            "cacheWriteInputTokens": 0,
            "outputTokens": 5,
            "reasoningOutputTokens": 0
          }
        }
      ]
    }
  }
}"#;

fn approx(a: f64, b: f64, eps: f64) {
    assert!((a - b).abs() <= eps, "expected {b} (±{eps}), got {a} (diff={})", (a - b).abs());
}

#[test]
fn agy_probe_thought_tokens_not_double_counted() {
    let cfg = json::parse(AGY_SESSION_CONFIG).unwrap();
    let model = resolve_session_model(&cfg, None);
    assert_eq!(model, "gemini-4-neon");

    let t1 = extract_prompt_usage(&json::parse(AGY_TURN1_RESULT).unwrap(), None, &model);
    assert_eq!(t1.len(), 1);
    assert_eq!(t1[0].model, "gemini-4-neon");
    assert_eq!(t1[0].tokens.input_tokens, 10977);
    assert_eq!(t1[0].tokens.output_tokens, 35);
    assert_eq!(t1[0].tokens.thought_tokens, 33);
    assert!(!t1[0].tokens.thought_separate, "agy outputTokens already includes thoughtTokens (10977+35==11012)");
    assert_eq!(t1[0].tokens.billable_output_tokens(), 35);
    assert_eq!(t1[0].tokens.effective_total_tokens(), 11012);

    let t2 = extract_prompt_usage(&json::parse(AGY_TURN2_RESULT).unwrap(), None, &model);
    assert_eq!(t2.len(), 1);
    assert_eq!(t2[0].tokens.input_tokens, 2315);
    assert_eq!(t2[0].tokens.cached_read_tokens, 8778);
    assert_eq!(t2[0].tokens.output_tokens, 26);
    assert_eq!(t2[0].tokens.thought_tokens, 24);
    assert!(!t2[0].tokens.thought_separate, "2315 + 8778 + 26 == 11119");
    assert_eq!(t2[0].tokens.billable_output_tokens(), 26);

    // Pricing check: gemini-4-neon = $3/M in, $15/M out, $0.15/M cache read
    let pricing = PricingTable::default();
    let c1 = pricing.price_turn(&t1, None);
    approx(c1.total_cost_usd, (10977.0 * 3.0 + 35.0 * 15.0) / 1e6, 1e-9);
    assert_eq!(c1.source, CostSource::Estimated);

    let c2 = pricing.price_turn(&t2, None);
    approx(c2.total_cost_usd, (2315.0 * 3.0 + 8778.0 * 0.15 + 26.0 * 15.0) / 1e6, 1e-9);
}

#[test]
fn claude_probe_multi_model_and_calibrated_cost_match_sdk_exactly() {
    let cfg = json::parse(CLAUDE_SESSION_CONFIG).unwrap();
    // Fallback model resolves "default" via option description or usage_update _claude/model
    assert_eq!(resolve_session_model(&cfg, None), "Opus 5.5");
    assert_eq!(resolve_session_model(&cfg, Some("claude-opus-5-5")), "claude-opus-5-5");

    // Turn 1: Opus 5.5 + auxiliary Haiku 5.5 (title gen)
    let r1 = json::parse(CLAUDE_TURN1_RESULT).unwrap();
    let u1 = json::parse(CLAUDE_TURN1_USAGE_UPDATE).unwrap();
    let entries1 = extract_prompt_usage(&r1, None, "Opus 5.5");
    assert_eq!(entries1.len(), 2);
    assert_eq!(entries1[0].model, "claude-haiku-5-5");
    assert_eq!(entries1[0].tokens.input_tokens, 1209);
    assert_eq!(entries1[0].tokens.output_tokens, 12);
    assert_eq!(entries1[1].model, "claude-opus-5-5");
    assert_eq!(entries1[1].tokens.cached_write_tokens, 24567);
    assert_eq!(entries1[1].tokens.output_tokens, 119);

    let (delta1, base1) = compute_session_cost_delta(Some(0.0), usage_update_cost_usd(&u1));
    approx(delta1.unwrap(), 0.1990509, 1e-9);
    approx(base1.unwrap(), 0.1990509, 1e-9);

    // Pricing table estimate matches the live Claude SDK wire cost to the microdollar!
    let pricing = PricingTable::default();
    let est1 = pricing.price_turn(&entries1, None);
    approx(est1.total_cost_usd, 0.1990509, 1e-7);

    // Reported cost allocates across Haiku + Opus and sums strictly to wire delta
    let rep1 = pricing.price_turn(&entries1, delta1);
    assert_eq!(rep1.source, CostSource::Reported);
    approx(rep1.total_cost_usd, 0.1990509, 1e-9);
    approx(rep1.per_model[0].1 + rep1.per_model[1].1, 0.1990509, 1e-9);

    // Turn 2: cumulative 0.2142723 -> delta 0.0152214
    let r2 = json::parse(CLAUDE_TURN2_RESULT).unwrap();
    let u2 = json::parse(CLAUDE_TURN2_USAGE_UPDATE).unwrap();
    let entries2 = extract_prompt_usage(&r2, None, "claude-opus-5-5");
    assert_eq!(entries2.len(), 1);
    assert_eq!(entries2[0].tokens.cached_read_tokens, 24567);
    assert_eq!(entries2[0].tokens.cached_write_tokens, 1280);

    let (delta2, base2) = compute_session_cost_delta(base1, usage_update_cost_usd(&u2));
    approx(delta2.unwrap(), 0.0152214, 1e-9);
    let est2 = pricing.price_turn(&entries2, None);
    approx(est2.total_cost_usd, 0.0152214, 1e-7);

    // Turn 3 (after process restart / session/load):
    // Case A: bridge persisted base2 -> exact delta 0.1013814
    let r3 = json::parse(CLAUDE_TURN3_RESUMED_RESULT).unwrap();
    let u3 = json::parse(CLAUDE_TURN3_RESUMED_USAGE_UPDATE).unwrap();
    let entries3 = extract_prompt_usage(&r3, None, "claude-opus-5-5");
    let (delta3, base3) = compute_session_cost_delta(base2, usage_update_cost_usd(&u3));
    approx(delta3.unwrap(), 0.1013814, 1e-9);
    approx(base3.unwrap(), 0.3156537, 1e-9);
    let est3 = pricing.price_turn(&entries3, None);
    approx(est3.total_cost_usd, 0.1013814, 1e-7);

    // Case B: resumed foreign session with NO prior baseline (None):
    // MUST NOT book full cumulative $0.3156537! Must fall back to pricing table ($0.1013814) and seed baseline!
    let (foreign_delta, seeded_base) = compute_session_cost_delta(None, usage_update_cost_usd(&u3));
    assert!(foreign_delta.is_none(), "foreign resumed session must not subtract from 0.0");
    approx(seeded_base.unwrap(), 0.3156537, 1e-9);
    let foreign_priced = pricing.price_turn(&entries3, foreign_delta);
    assert_eq!(foreign_priced.source, CostSource::Estimated);
    approx(foreign_priced.total_cost_usd, 0.1013814, 1e-7);
}

#[test]
fn codex_probe_uses_model_usage_and_cache_write_key() {
    let r1 = json::parse(CODEX_TURN1_RESULT).unwrap();
    let e1 = extract_prompt_usage(&r1, None, "unknown");
    assert_eq!(e1.len(), 1);
    assert_eq!(e1[0].model, "gpt-6.2-sol");
    assert_eq!(e1[0].tokens.input_tokens, 6968);
    assert_eq!(e1[0].tokens.cached_read_tokens, 12928);
    assert_eq!(e1[0].tokens.output_tokens, 5);
    assert_eq!(e1[0].tokens.effective_total_tokens(), 19901);

    let r2 = json::parse(CODEX_TURN2_RESULT).unwrap();
    let e2 = extract_prompt_usage(&r2, None, "unknown");
    assert_eq!(e2.len(), 1);
    assert_eq!(e2[0].tokens.input_tokens, 24);
    assert_eq!(e2[0].tokens.cached_read_tokens, 19893);
    assert_eq!(e2[0].tokens.output_tokens, 5);
    assert_eq!(e2[0].tokens.effective_total_tokens(), 19922);

    // Verify codex-acp's `cacheWriteInputTokens` key name is parsed when non-zero
    let custom_codex = json::parse(r#"{
      "_meta": { "quota": { "model_usage": [{
        "model": "gpt-6.2-sol[ultra]",
        "token_count": { "totalTokens": 1500, "inputTokens": 200, "cachedInputTokens": 800, "cacheWriteInputTokens": 400, "outputTokens": 100, "reasoningOutputTokens": 60 }
      }] } }
    }"#).unwrap();
    let ec = extract_prompt_usage(&custom_codex, None, "unknown");
    assert_eq!(ec[0].tokens.cached_write_tokens, 400);
    assert_eq!(ec[0].tokens.thought_tokens, 60);
    assert!(!ec[0].tokens.thought_separate, "200+800+400+100 == 1500");

    // Pricing check: gpt-6.2-sol = $2/M in, $10/M out, $0.10/M cache read
    let pricing = PricingTable::default();
    let c1 = pricing.price_turn(&e1, None);
    approx(c1.total_cost_usd, (6968.0 * 2.0 + 12928.0 * 0.10 + 5.0 * 10.0) / 1e6, 1e-9);
    let c2 = pricing.price_turn(&e2, None);
    approx(c2.total_cost_usd, (24.0 * 2.0 + 19893.0 * 0.10 + 5.0 * 10.0) / 1e6, 1e-9);
    // Bracketed effort suffix normalizes to the same model price
    assert_eq!(pricing.lookup("gpt-6.2-sol[ultra]"), pricing.lookup("gpt-6.2-sol"));
}

#[test]
fn detects_disjoint_thought_tokens_when_adapter_reports_them_separately() {
    let raw = json::parse(r#"{
      "usage": {
        "inputTokens": 1000,
        "cachedReadTokens": 500,
        "outputTokens": 200,
        "thoughtTokens": 300,
        "totalTokens": 2000
      }
    }"#).unwrap();
    let e = extract_prompt_usage(&raw, None, "gemini-4-neon");
    assert!(e[0].tokens.thought_separate, "1000+500+200+300 == 2000");
    assert_eq!(e[0].tokens.billable_output_tokens(), 500);
    let pricing = PricingTable::default();
    let c = pricing.price_turn(&e, None);
    approx(c.total_cost_usd, (1000.0 * 3.0 + 500.0 * 0.15 + 500.0 * 15.0) / 1e6, 1e-9);
}

#[test]
fn btw_helper_usage_and_cost_extracted() {
    let resp = json::parse(r#"{
      "text": "answer",
      "durationMs": 1200,
      "model": "claude-opus-5-5",
      "costUsd": 0.0123,
      "modelUsage": {
        "claude-opus-5-5": {
          "inputTokens": 10,
          "outputTokens": 50,
          "cacheReadInputTokens": 20000,
          "cacheCreationInputTokens": 0
        }
      }
    }"#).unwrap();
    let (models, cost) = extract_btw_helper_usage(&resp, "default");
    assert_eq!(models.len(), 1);
    assert_eq!(models[0].model, "claude-opus-5-5");
    assert_eq!(models[0].tokens.cached_read_tokens, 20000);
    assert_eq!(models[0].tokens.output_tokens, 50);
    approx(cost.unwrap(), 0.0123, 1e-9);
}

#[test]
fn pricing_overrides_and_model_normalization() {
    assert_eq!(pricing::normalize_model_key("claude-haiku-4-5-20251001"), "claude-haiku-4-5");
    assert_eq!(pricing::normalize_model_key("gemini-4-neon-xhigh"), "gemini-4-neon");
    assert_eq!(pricing::normalize_model_key("gpt-6.3-astra[persistent]"), "gpt-6.3-astra");
    assert_eq!(pricing::normalize_model_key("anthropic/claude-sonnet-5-5-high"), "claude-sonnet-5-5");

    let custom = PricingTable::from_overrides_json(&json::parse(r#"{
      "my-private-model": { "input": 10.0, "output": 40.0, "cacheRead": 1.0, "cacheWrite": 12.5 },
      "gpt-6.2-sol": { "input": 2.0, "output": 16.0, "cacheRead": 0.2, "cacheWrite": 0.0 }
    }"#).unwrap());
    assert_eq!(custom.lookup("my-private-model-high"), Some(ModelPrice::new(10.0, 40.0, 1.0, 12.5)));
    assert_eq!(custom.lookup("gpt-6.2-sol"), Some(ModelPrice::new(2.0, 16.0, 0.2, 0.0)));
    assert_eq!(custom.lookup("totally-unknown-model"), None);
}

#[test]
fn sqlite_persistence_baseline_and_periodic_aggregation() {
    let dir = std::env::temp_dir()
        .join(format!("leash-usage-test-{}", crate::crypto::random_hex(6)))
        .to_string_lossy()
        .into_owned();
    let _ = std::fs::create_dir_all(&dir);

    let now = 1797310000000u64; // arbitrary fixed timestamp
    let today_noon = localtime::at_local(now, 0, 12, 0);
    let yesterday_noon = localtime::at_local(now, -1, 12, 0);
    let ten_days_ago = localtime::at_local(now, -10, 12, 0);

    {
        let store = UsageStore::open(Some(&dir), Arc::new(|_| {}));
        // Record Claude Turn 1 (today) with session cost baseline
        let claude_t1 = extract_prompt_usage(&json::parse(CLAUDE_TURN1_RESULT).unwrap(), None, "claude-opus-5-5");
        store.record(UsageRecord {
            ts: today_noon,
            agent: "claude".into(),
            session_id: "s-claude-1".into(),
            cwd: Some("/repo".into()),
            kind: "turn".into(),
            models: claude_t1,
            reported_cost_usd: Some(0.1990509),
            session_cost_usd: Some(0.1990509),
            duration_ms: Some(2500),
        }).unwrap();

        // Record Antigravity Turn 2 (yesterday)
        let agy_t2 = extract_prompt_usage(&json::parse(AGY_TURN2_RESULT).unwrap(), None, "gemini-4-neon");
        store.record(UsageRecord {
            ts: yesterday_noon,
            agent: "agy".into(),
            session_id: "s-agy-1".into(),
            cwd: Some("/repo".into()),
            kind: "turn".into(),
            models: agy_t2,
            reported_cost_usd: None,
            session_cost_usd: None,
            duration_ms: Some(1800),
        }).unwrap();

        // Record Codex Turn 1 (10 days ago -> in previous 7d window, and in current 30d window!)
        let codex_t1 = extract_prompt_usage(&json::parse(CODEX_TURN1_RESULT).unwrap(), None, "gpt-6.2-sol");
        store.record(UsageRecord {
            ts: ten_days_ago,
            agent: "codex".into(),
            session_id: "s-codex-1".into(),
            cwd: Some("/repo".into()),
            kind: "turn".into(),
            models: codex_t1,
            reported_cost_usd: None,
            session_cost_usd: None,
            duration_ms: Some(1100),
        }).unwrap();
        assert_eq!(store.len(), 3);
    }

    // Reopen fresh UsageStore from the SQLite database on disk (simulates bridge restart)
    let reopened = UsageStore::open(Some(&dir), Arc::new(|_| {}));
    assert_eq!(reopened.len(), 3);
    approx(reopened.session_cost_baseline("claude", "s-claude-1").unwrap(), 0.1990509, 1e-9);
    assert!(reopened.session_cost_baseline("claude", "never-seen").is_none());

    let labels: HashMap<String, String> = [
        ("agy".into(), "Antigravity".into()),
        ("claude".into(), "Claude Code".into()),
        ("codex".into(), "Codex".into()),
    ].into_iter().collect();

    // 1. Today query: 24 hourly buckets, 1 turn (Claude), previous period (yesterday) has 1 turn (agy)
    let q_today = reopened.query(&obj! { "period" => "today", "nowMs" => today_noon + 3600_000 }, &labels);
    assert_eq!(q_today.get("granularity").as_str(), Some("hour"));
    assert_eq!(q_today.get("buckets").items().len(), 24);
    assert_eq!(q_today.at(&["totals", "turns"]).as_u64(), Some(1));
    approx(q_today.at(&["totals", "costUsd"]).as_f64().unwrap(), 0.199051, 1e-5);
    approx(q_today.at(&["totals", "reportedCostUsd"]).as_f64().unwrap(), 0.199051, 1e-5);
    assert_eq!(q_today.at(&["previous", "turns"]).as_u64(), Some(1));
    assert!(q_today.at(&["previous", "costUsd"]).as_f64().unwrap() > 0.0);

    // 2. 7d query: 7 daily buckets, 2 turns (Claude + agy), previous 7d has 1 turn (Codex)
    let q_7d = reopened.query(&obj! { "period" => "7d", "nowMs" => today_noon + 3600_000 }, &labels);
    assert_eq!(q_7d.get("granularity").as_str(), Some("day"));
    assert_eq!(q_7d.get("buckets").items().len(), 7);
    assert_eq!(q_7d.at(&["totals", "turns"]).as_u64(), Some(2));
    assert_eq!(q_7d.get("byAgent").items().len(), 2);
    assert_eq!(q_7d.get("byModel").items().len(), 3); // opus 5.5 + haiku 5.5 + gemini-4-neon
    assert_eq!(q_7d.at(&["previous", "turns"]).as_u64(), Some(1));

    // 3. 30d query: all 3 turns included across all 3 agents
    let q_30d = reopened.query(&obj! { "period" => "30d", "nowMs" => today_noon + 3600_000 }, &labels);
    assert_eq!(q_30d.get("buckets").items().len(), 30);
    assert_eq!(q_30d.at(&["totals", "turns"]).as_u64(), Some(3));
    assert_eq!(q_30d.get("byAgent").items().len(), 3);

    // 4. Agent filter
    let q_codex = reopened.query(&obj! { "period" => "30d", "agent" => "codex", "nowMs" => today_noon + 3600_000 }, &labels);
    assert_eq!(q_codex.at(&["totals", "turns"]).as_u64(), Some(1));
    assert_eq!(q_codex.get("byAgent").items()[0].get("agent").as_str(), Some("codex"));

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn router_and_hub_record_live_turn_into_sqlite_and_serve_bridge_usage() {
    use crate::client::Client;
    use crate::hub::{Hub, HubOptions, Locks};
    use crate::json::Map;
    use crate::router::{Router, RouterOptions};
    use crate::server::Front;
    use std::sync::Mutex;

    let node = std::env::var("LEASH_NODE").unwrap_or_else(|_| {
        if crate::platform::exists("/opt/node22/bin/node") { "/opt/node22/bin/node".into() } else { "node".into() }
    });
    let mock = format!("{}/tests/fixtures/mock-agent.mjs", env!("CARGO_MANIFEST_DIR"));
    let store = UsageStore::memory();
    let h = Hub::new(HubOptions {
        id: "agy".into(),
        label: "Antigravity".into(),
        agent_command: node,
        agent_args: vec![mock],
        agent_env: crate::platform::process_env(),
        log: Arc::new(|_| {}),
        home: std::env::temp_dir().to_string_lossy().into_owned(),
        locks: Locks::Off,
        idle_close_ms: 0,
        usage: Some(store.clone()),
        ..Default::default()
    });
    h.start_agent();
    let r = Router::new(RouterOptions {
        usage: Some(store.clone()),
        session_sync_ms: 0,
        ..RouterOptions::new(vec![h.clone()])
    }).unwrap();

    let got = Arc::new(Mutex::new(Vec::<Value>::new()));
    let g = got.clone();
    let client = Client::new(1, Box::new(move |v| g.lock().unwrap().push(v)), Map::new());
    r.add_client(&client);

    let info = r.call(Some(&client), "bridge/info", Value::object()).unwrap();
    assert_eq!(info.at(&["bridge", "usage"]).as_bool(), Some(true));

    let created = r.call(Some(&client), "session/new", obj! { "cwd" => "/tmp" }).unwrap();
    let sid = created.get("sessionId").to_js_string();
    let res = r.call(
        Some(&client),
        "session/prompt",
        obj! { "id" => crate::crypto::uuid(), "sessionId" => sid.as_str(), "prompt" => vec![obj! { "type" => "text", "text" => "hello usage" }] },
    ).unwrap();
    assert_eq!(res.get("stopReason").as_str(), Some("end_turn"));

    assert_eq!(store.len(), 1);
    let msgs = got.lock().unwrap().clone();
    assert!(msgs.iter().any(|m| m.get("op").as_str() == Some("usage_changed")));
    let stats = msgs
        .iter()
        .find(|m| m.at(&["update", "sessionUpdate"]).as_str() == Some("leash_turn_stats"))
        .expect("leash_turn_stats emitted");
    assert!(stats.at(&["update", "costUsd"]).as_f64().is_some_and(|c| c > 0.0));

    let report = r.call(Some(&client), "bridge/usage", obj! { "period" => "today" }).unwrap();
    assert_eq!(report.at(&["totals", "turns"]).as_u64(), Some(1));
    assert!(report.at(&["totals", "totalTokens"]).as_u64().unwrap_or(0) > 0);
    assert!(report.at(&["totals", "costUsd"]).as_f64().unwrap_or(0.0) > 0.0);
    assert_eq!(report.get("byAgent").items().len(), 1);
    assert_eq!(report.get("byAgent").items()[0].get("label").as_str(), Some("Antigravity"));
    assert_eq!(report.get("quotaWindows").items().len(), 2);

    // Dynamic budget adjustment via bridge/usageBudget broadcasts usage_changed and persists in store
    let adj = r
        .call(
            Some(&client),
            "bridge/usageBudget",
            obj! { "key" => "agy:agy:5h", "mode" => "custom", "usd" => 42.5 },
        )
        .unwrap();
    assert_eq!(adj.get("key").as_str(), Some("agy:agy:5h"));
    assert_eq!(adj.get("mode").as_str(), Some("custom"));
    assert_eq!(adj.get("usd").as_f64(), Some(42.5));

    let report2 = r.call(Some(&client), "bridge/usage", obj! { "period" => "today" }).unwrap();
    let w5h = report2
        .get("quotaWindows")
        .items()
        .iter()
        .find(|w| w.get("key").as_str() == Some("agy:agy:5h"))
        .expect("5h window");
    assert_eq!(w5h.get("estimatedCapUsd").as_f64(), Some(42.5));
    assert_eq!(w5h.get("capSource").as_str(), Some("custom"));

    r.stop();
}

#[test]
fn quota_budget_iso_parsing_and_pool_matching() {
    use super::budget::{model_belongs_to_pool, parse_iso_ms};

    // 2026-12-15T10:30:00Z
    let utc = parse_iso_ms("2026-12-15T10:30:00Z").expect("valid Z");
    let offset = parse_iso_ms("2026-12-15T18:30:00+08:00").expect("valid +08:00");
    let frac = parse_iso_ms("2026-12-15T10:30:00.500Z").expect("valid frac");
    assert_eq!(utc, offset);
    assert_eq!(frac, utc + 500);
    assert!(parse_iso_ms("not-a-date").is_none());

    // Antigravity pool attribution separates Gemini vs 3p (Claude/GPT) vs Argon
    assert!(model_belongs_to_pool("agy", "gemini", None, "gemini-4-neon"));
    assert!(!model_belongs_to_pool("agy", "gemini", None, "claude-opus-5-5"));
    assert!(!model_belongs_to_pool("agy", "gemini", None, "gemini-pro-orchestrator-argon"));
    assert!(model_belongs_to_pool("agy", "3p", None, "claude-opus-5-5"));
    assert!(model_belongs_to_pool("agy", "3p", None, "gpt-6.2-sol"));
    assert!(!model_belongs_to_pool("agy", "3p", None, "gemini-4-neon"));
    assert!(model_belongs_to_pool("agy", "gemini-argon", None, "gemini-pro-orchestrator-argon"));

    // Claude general vs model-scoped pool
    assert!(model_belongs_to_pool("claude", "claude", None, "claude-opus-5-5"));
    assert!(model_belongs_to_pool("claude", "claude-fable", Some("Fable"), "claude-fable-1"));
    assert!(!model_belongs_to_pool("claude", "claude-fable", Some("Fable"), "claude-opus-5-5"));

    // Codex general vs model-scoped pool
    assert!(model_belongs_to_pool("codex", "codex", None, "gpt-5.4"));
    assert!(model_belongs_to_pool("codex", "codex_spark", Some("gpt-5.3-codex-spark"), "gpt-5.3-codex-spark"));
    assert!(!model_belongs_to_pool("codex", "codex_spark", Some("gpt-5.3-codex-spark"), "gpt-5.4"));

    // Codex model-scoped sub-pool does not double-count in summary when general "codex" has a forecast window
    use crate::protocol::{QuotaBucket, QuotaPool};
    let codex_pools = vec![
        QuotaPool {
            id: "codex".into(),
            label: "Codex".into(),
            model: None,
            counts_in_summary: true,
            buckets: vec![QuotaBucket { id: "codex-weekly".into(), window: "weekly".into(), remaining_fraction: Some(0.94), reset_ms: Some(1_799_376_274_000), baseline_cap_usd: Some(100.0) }],
        },
        QuotaPool {
            id: "codex_spark".into(),
            label: "GPT-5.3-Codex-Spark".into(),
            model: Some("gpt-5.3-codex-spark".into()),
            counts_in_summary: true,
            buckets: vec![QuotaBucket { id: "codex_spark-5h".into(), window: "5h".into(), remaining_fraction: Some(0.5), reset_ms: None, baseline_cap_usd: Some(15.0) }],
        },
    ];
    assert!(super::budget::counts_in_summary("codex", "codex", &codex_pools));
    assert!(!super::budget::counts_in_summary("codex", "codex_spark", &codex_pools));
}

#[test]
fn codex_live_weekly_only_quota_uses_matching_key_and_no_extra_5h_window() {
    let store = UsageStore::memory();
    let now_ms = super::budget::parse_iso_ms("2026-12-15T12:00:00Z").unwrap();
    let inside_wk = super::budget::parse_iso_ms("2026-12-14T10:30:00Z").unwrap();
    store.record(UsageRecord {
        ts: inside_wk,
        agent: "codex".into(),
        session_id: "c1".into(),
        cwd: None,
        kind: "turn".into(),
        models: vec![ModelUsageEntry {
            model: "gpt-5.4".into(),
            tokens: TokenBreakdown { input_tokens: 1000, output_tokens: 500, total_tokens: 1500, ..Default::default() },
        }],
        reported_cost_usd: Some(10.0),
        session_cost_usd: None,
        duration_ms: None,
    });
    let feed = obj! {
        "planTier" => "Pro",
        "pools" => arr![obj! {
            "id" => "codex",
            "label" => "Codex",
            "buckets" => arr![obj! {
                "id" => "codex-weekly",
                "window" => "weekly",
                "remainingFraction" => 0.90,
                "resetMs" => now_ms + 3 * 86_400_000,
            }],
        }],
        "fetchedAt" => now_ms,
    };
    let live = super::budget::live_quota("codex", &feed).unwrap();
    let report = store.query_with_quotas(
        &obj! { "period" => "7d" },
        &[super::budget::AgentQuotaInput { id: "codex".into(), label: "Codex".into(), quota: Some(live) }],
    );
    let windows = report.get("quotaWindows").items();
    assert_eq!(windows.len(), 1, "weekly-only live Codex quota must not emit a duplicate or phantom 5h window");
    assert_eq!(windows[0].get("key").str_or_empty(), "codex:codex:weekly");
    assert_eq!(windows[0].get("hasLiveQuota").as_bool(), Some(true));
    assert_eq!(windows[0].get("baselineCapUsd").as_f64(), Some(100.0));
}

#[test]
fn quota_windows_window_spend_implied_calibration_and_override() {
    let store = UsageStore::memory();
    // Anchor: 2026-12-15T12:00:00Z
    let now_ms = super::budget::parse_iso_ms("2026-12-15T12:00:00Z").unwrap();
    // 5h window resets at 14:00:00Z => active window is [09:00:00Z, 12:00:00Z] (3h elapsed)
    let inside_5h = super::budget::parse_iso_ms("2026-12-15T10:30:00Z").unwrap();
    let before_5h_inside_wk = super::budget::parse_iso_ms("2026-12-14T10:30:00Z").unwrap();

    // Claude turn inside 5h window: $6.00 reported
    store.record(UsageRecord {
        ts: inside_5h,
        agent: "claude".into(),
        session_id: "s1".into(),
        cwd: None,
        kind: "turn".into(),
        models: vec![ModelUsageEntry {
            model: "claude-opus-5-5".into(),
            tokens: TokenBreakdown { input_tokens: 1000, output_tokens: 500, total_tokens: 1500, ..Default::default() },
        }],
        reported_cost_usd: Some(6.00),
        session_cost_usd: None,
        duration_ms: None,
    });
    // Older Claude turn outside 5h window, inside weekly window: $14.00 reported
    store.record(UsageRecord {
        ts: before_5h_inside_wk,
        agent: "claude".into(),
        session_id: "s0".into(),
        cwd: None,
        kind: "turn".into(),
        models: vec![ModelUsageEntry {
            model: "claude-opus-5-5".into(),
            tokens: TokenBreakdown { input_tokens: 2000, output_tokens: 1000, total_tokens: 3000, ..Default::default() },
        }],
        reported_cost_usd: Some(14.00),
        session_cost_usd: None,
        duration_ms: None,
    });
    // Codex turn inside rolling 5h window: $3.00 reported
    store.record(UsageRecord {
        ts: inside_5h,
        agent: "codex".into(),
        session_id: "s2".into(),
        cwd: None,
        kind: "turn".into(),
        models: vec![ModelUsageEntry {
            model: "gpt-6.2-sol".into(),
            tokens: TokenBreakdown { input_tokens: 1000, output_tokens: 500, total_tokens: 1500, ..Default::default() },
        }],
        reported_cost_usd: Some(3.00),
        session_cost_usd: None,
        duration_ms: None,
    });

    let claude_quota = obj! {
        "planTier" => "Max",
        "pools" => arr![
            obj! {
                "id" => "claude",
                "label" => "Claude",
                "buckets" => arr![
                    obj! { "id" => "session", "window" => "5h", "remainingFraction" => 0.70, "resetTime" => "2026-12-15T14:00:00Z" },
                    obj! { "id" => "weekly", "window" => "weekly", "remainingFraction" => 0.80, "resetTime" => "2026-12-18T12:00:00Z" }
                ]
            }
        ],
        "fetchedAt" => now_ms,
    };

    let agents = vec![
        AgentQuotaInput { id: "claude".into(), label: "Claude Code".into(), quota: super::budget::live_quota("claude", &claude_quota) },
        AgentQuotaInput { id: "codex".into(), label: "Codex".into(), quota: None },
    ];

    let report = store.query_with_quotas(&obj! { "period" => "7d", "nowMs" => now_ms }, &agents);
    let windows = report.get("quotaWindows").items();
    assert_eq!(windows.len(), 4);

    // Claude 5h: $6.00 spent across 30% used => implied full cap = $20.00!
    let c5 = windows.iter().find(|w| w.get("key").as_str() == Some("claude:claude:5h")).unwrap();
    assert_eq!(c5.get("hasLiveQuota").as_bool(), Some(true));
    assert!((c5.get("windowSpendUsd").as_f64().unwrap() - 6.0).abs() < 1e-6);
    assert_eq!(c5.get("windowTurns").as_u64(), Some(1));
    assert!((c5.get("impliedCapUsd").as_f64().unwrap() - 20.0).abs() < 0.01);
    assert!((c5.get("estimatedCapUsd").as_f64().unwrap() - 20.0).abs() < 0.01);
    assert_eq!(c5.get("capSource").as_str(), Some("observed"));
    assert_eq!(c5.get("countsInSummary").as_bool(), Some(true));

    // Claude weekly: $6 + $14 = $20 across 20% used => implied full cap = $100.00!
    let cw = windows.iter().find(|w| w.get("key").as_str() == Some("claude:claude:weekly")).unwrap();
    assert!((cw.get("windowSpendUsd").as_f64().unwrap() - 20.0).abs() < 1e-6);
    assert_eq!(cw.get("windowTurns").as_u64(), Some(2));
    assert!((cw.get("impliedCapUsd").as_f64().unwrap() - 100.0).abs() < 0.01);
    assert!((cw.get("estimatedCapUsd").as_f64().unwrap() - 100.0).abs() < 0.01);

    // Codex has no live quota -> rolling 5h & weekly ledger windows
    let x5 = windows.iter().find(|w| w.get("key").as_str() == Some("codex:codex:5h")).unwrap();
    assert_eq!(x5.get("hasLiveQuota").as_bool(), Some(false));
    assert!((x5.get("windowSpendUsd").as_f64().unwrap() - 3.0).abs() < 1e-6);
    assert_eq!(x5.get("capSource").as_str(), Some("baseline"));
    assert_eq!(x5.get("baselineCapUsd").as_f64(), Some(15.0));
    assert_eq!(x5.get("countsInSummary").as_bool(), Some(true));

    // After 5h window resets to 100% remaining, learned EMA ($20.00) is preserved in Auto mode!
    let fresh_claude_quota = obj! {
        "planTier" => "Max",
        "pools" => arr![
            obj! {
                "id" => "claude",
                "label" => "Claude",
                "buckets" => arr![
                    obj! { "id" => "session", "window" => "5h", "remainingFraction" => 1.0, "resetTime" => "2026-12-15T19:00:00Z" }
                ]
            }
        ],
        "fetchedAt" => now_ms + 3 * 3_600_000,
    };
    let agents_fresh = vec![AgentQuotaInput { id: "claude".into(), label: "Claude Code".into(), quota: super::budget::live_quota("claude", &fresh_claude_quota) }];
    let after_reset = store.query_with_quotas(&obj! { "period" => "7d", "nowMs" => now_ms + 3 * 3_600_000 }, &agents_fresh);
    let c5_fresh = after_reset.get("quotaWindows").items().first().unwrap();
    assert_eq!(c5_fresh.get("capSource").as_str(), Some("observed"));
    assert!((c5_fresh.get("estimatedCapUsd").as_f64().unwrap() - 20.0).abs() < 0.01);

    // Custom override takes priority over observed, and reset-to-auto restores observed!
    store.set_quota_budget("claude:claude:5h", crate::protocol::QuotaBudgetMode::Custom, Some(35.0), now_ms).unwrap();
    let custom_rep = store.query_with_quotas(&obj! { "period" => "7d", "nowMs" => now_ms }, &agents);
    let c5_custom = custom_rep.get("quotaWindows").items().iter().find(|w| w.get("key").as_str() == Some("claude:claude:5h")).unwrap();
    assert_eq!(c5_custom.get("capSource").as_str(), Some("custom"));
    assert_eq!(c5_custom.get("estimatedCapUsd").as_f64(), Some(35.0));

    store.set_quota_budget("claude:claude:5h", crate::protocol::QuotaBudgetMode::Auto, None, now_ms).unwrap();
    let auto_rep = store.query_with_quotas(&obj! { "period" => "7d", "nowMs" => now_ms }, &agents);
    let c5_auto = auto_rep.get("quotaWindows").items().iter().find(|w| w.get("key").as_str() == Some("claude:claude:5h")).unwrap();
    assert_eq!(c5_auto.get("capSource").as_str(), Some("observed"));
    assert!((c5_auto.get("estimatedCapUsd").as_f64().unwrap() - 20.0).abs() < 0.01);
}

#[test]
fn live_quota_carries_bridge_baselines_and_summary_flags() {
    use super::budget::decorate_live_quota;
    let claude = json::parse(r#"{"planTier":null,"fetchedAt":1,"pools":[
        {"id":"claude","label":"Claude","buckets":[{"id":"session","window":"5h","remainingFraction":0.5},{"id":"weekly_all","window":"weekly","remainingFraction":0.8},{"id":"x","window":"other","remainingFraction":0.9}]},
        {"id":"claude-fable","label":"Claude · Fable","model":"Fable","buckets":[{"id":"weekly:Fable","window":"weekly","remainingFraction":0.6}]}
    ]}"#).unwrap();
    let d = decorate_live_quota("claude", &claude);
    let main = d.get("pools").idx(0);
    assert_eq!(main.get("countsInSummary").as_bool(), Some(true));
    assert_eq!(main.get("buckets").idx(0).get("baselineCapUsd").as_f64(), Some(20.0));
    assert_eq!(main.get("buckets").idx(1).get("baselineCapUsd").as_f64(), Some(150.0));
    assert!(main.get("buckets").idx(2).get("baselineCapUsd").is_null(), "only forecast windows are priced");
    assert_eq!(main.get("buckets").idx(0).get("remainingFraction").as_f64(), Some(0.5), "reading untouched");
    let fable = d.get("pools").idx(1);
    assert_eq!(fable.get("countsInSummary").as_bool(), Some(false), "inside the general claude pool");
    assert_eq!(fable.get("buckets").idx(0).get("baselineCapUsd").as_f64(), Some(150.0));

    // without a forecastable general pool the model-scoped one counts
    let only_fable = json::parse(r#"{"pools":[{"id":"claude-fable","model":"Fable","buckets":[{"id":"w","window":"weekly"}]}]}"#).unwrap();
    assert_eq!(decorate_live_quota("claude", &only_fable).get("pools").idx(0).get("countsInSummary").as_bool(), Some(true));

    let agy = json::parse(r#"{"planTier":"Google AI Ultra","pools":[
        {"id":"gemini","buckets":[{"id":"g5","window":"5h"},{"id":"gw","window":"weekly"}]},
        {"id":"3p","buckets":[{"id":"t5","window":"5h"},{"id":"tm","window":"monthly"}]}
    ]}"#).unwrap();
    let d = decorate_live_quota("agy", &agy);
    let b = |p: usize, i: usize| d.get("pools").idx(p).get("buckets").idx(i).get("baselineCapUsd").as_f64();
    assert_eq!((b(0, 0), b(0, 1), b(1, 0), b(1, 1)), (Some(30.0), Some(220.0), Some(25.0), Some(800.0)));
    assert!(d.get("pools").items().iter().all(|p| p.get("countsInSummary").as_bool() == Some(true)));

    assert!(decorate_live_quota("claude", &Value::Null).is_null());

    // the feed's ISO resetTime goes out as resetMs; fields the apps do not read are not passed on
    let feed = json::parse(r#"{"planTier":null,"pools":[{"id":"gemini","buckets":[{"id":"g5","window":"5h","remainingFraction":1.5,"remainingAmount":3,"resetTime":"2026-12-15T14:00:00Z","active":true}]},{"label":"no id","buckets":[]}],"fetchedAt":7}"#).unwrap();
    assert_eq!(decorate_live_quota("agy", &feed).to_json(), r#"{"pools":[{"id":"gemini","label":"gemini","buckets":[{"id":"g5","window":"5h","remainingFraction":1,"resetMs":1797343200000,"baselineCapUsd":20}],"countsInSummary":true}],"fetchedAt":7}"#);
}

#[test]
fn tiered_long_context_and_cache_ttl_pricing() {
    let table = PricingTable::default();
    let opus = table.lookup("claude-opus-5-5").unwrap();
    let sonnet = table.lookup("claude-sonnet-4").unwrap();
    let fable = table.lookup("claude-fable-5-2").unwrap();

    // 1. 5m vs 1h cache write billing on Opus 5.5 ($5/1M vs $8/1M)
    let split_usage = json::parse(r#"{
        "input_tokens": 1000,
        "cache_read_input_tokens": 50000,
        "cache_creation_input_tokens": 30000,
        "cache_creation": {
            "ephemeral_5m_input_tokens": 20000,
            "ephemeral_1h_input_tokens": 10000
        },
        "output_tokens": 1000,
        "output_tokens_details": { "thinking_tokens": 200 }
    }"#).unwrap();
    let mut tb = TokenBreakdown::from_value(&split_usage);
    tb.is_single_call = true;
    assert_eq!(tb.cached_write_5m_tokens, 20_000);
    assert_eq!(tb.cached_write_1h_tokens, 10_000);
    assert_eq!(tb.thought_tokens, 200);
    assert!(!tb.thought_separate);
    // 1000*4 + 50000*0.20 + 20000*5 + 10000*8 + 1000*20 = 214000 / 1e6 = $0.214
    approx(opus.cost_usd(&tb), 0.214, 1e-9);

    // 2. Opus 5.5 stays flat-rated across >200K context (live-verified against Claude Code SDK)
    let long_single = TokenBreakdown {
        input_tokens: 100_000,
        cached_read_tokens: 150_000, // prompt = 250K > 200K
        cached_write_tokens: 0,
        output_tokens: 10_000,
        total_tokens: 260_000,
        is_single_call: true,
        ..Default::default()
    };
    approx(opus.cost_usd(&long_single), 0.63, 1e-9);

    // 3. Fable 5.2 (advisor model) calibrated at $8 in / $40 out
    let fable_tb = TokenBreakdown {
        input_tokens: 139_302,
        output_tokens: 12_253,
        total_tokens: 151_555,
        is_single_call: true,
        ..Default::default()
    };
    approx(fable.cost_usd(&fable_tb), (139_302.0 * 8.0 + 12_253.0 * 40.0) / 1e6, 1e-9);

    // 4. Single-call >200K prompt triggers long-context tier on Sonnet 4 (2x input / 1.5x output / 2x cache)
    // Long rates for Sonnet 4: $6 in, $0.60 cache read, $22.50 out
    // (100K*6 + 150K*0.60 + 10K*22.50) / 1e6 = 0.60 + 0.09 + 0.225 = $0.915
    approx(sonnet.cost_usd(&long_single), 0.915, 1e-9);

    // 5. Aggregated multi-step ACP turn (`is_single_call = false`) with >200K total input stays at flat rates
    let mut multi_step_acp = long_single.clone();
    multi_step_acp.is_single_call = false;
    // Standard Sonnet 4 rates: (100K*3 + 150K*0.30 + 10K*15) / 1e6 = 0.30 + 0.045 + 0.15 = $0.495
    approx(sonnet.cost_usd(&multi_step_acp), 0.495, 1e-9);

    // 6. Claude 5.6 models: Opus 5.6 ($4/$20 flat) and Sonnet 5.6 ($2/$10 flat)
    let opus56 = table.lookup("claude-opus-5-6").unwrap();
    assert_eq!(opus56, opus);
    assert_eq!(table.lookup("Opus 5.6"), Some(opus));
    approx(opus56.cost_usd(&long_single), 0.63, 1e-9);

    let sonnet56 = table.lookup("claude-sonnet-5-6").unwrap();
    assert_eq!(table.lookup("Sonnet 5.6"), Some(sonnet56));
    assert_eq!(table.lookup("claude-sonnet-5-5"), Some(sonnet56));
    // (100K*2 + 150K*0.10 + 10K*10) / 1e6 = 0.20 + 0.015 + 0.10 = $0.315 (flat across >200K)
    approx(sonnet56.cost_usd(&long_single), 0.315, 1e-9);
}

#[test]
fn litellm_remote_pricing_sync_cache_and_priority() {
    use crate::net::{FetchFn, HttpResponse};
    use std::sync::atomic::{AtomicUsize, Ordering};

    let tmp = std::env::temp_dir().join(format!("leash-pricing-sync-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&tmp);
    std::fs::create_dir_all(&tmp).unwrap();
    let cache_path = tmp.join("pricing-cache.json").to_string_lossy().to_string();
    let override_path = tmp.join("pricing.json").to_string_lossy().to_string();

    let hits = Arc::new(AtomicUsize::new(0));
    let hits_c = hits.clone();
    let body = r#"{
        "claude-sonnet-4-20250514": {
            "mode": "chat",
            "input_cost_per_token": 0.0000035,
            "output_cost_per_token": 0.0000175,
            "cache_read_input_token_cost": 0.00000035,
            "cache_creation_input_token_cost": 0.000004375,
            "cache_creation_input_token_cost_above_1hr": 0.000007,
            "input_cost_per_token_above_200k_tokens": 0.000007,
            "output_cost_per_token_above_200k_tokens": 0.00002625
        },
        "gpt-7-frontier": {
            "mode": "responses",
            "input_cost_per_token": 0.000004,
            "output_cost_per_token": 0.000016,
            "cache_read_input_token_cost": 0.0000004,
            "input_cost_per_token_above_272k_tokens": 0.000008,
            "output_cost_per_token_above_272k_tokens": 0.000024
        },
        "bedrock/anthropic.claude-sonnet-4": {
            "mode": "chat",
            "input_cost_per_token": 0.000099,
            "output_cost_per_token": 0.000099
        },
        "text-embedding-3-large": {
            "mode": "embedding",
            "input_cost_per_token": 0.00000013,
            "output_cost_per_token": 0.00000013
        }
    }"#;
    let fetch: FetchFn = Arc::new(move |_| {
        hits_c.fetch_add(1, Ordering::SeqCst);
        Ok(HttpResponse { status: 200, headers: Default::default(), body: body.into() })
    });

    let t0 = 1_800_000_000_000u64;
    let r1 = super::pricing_sync::sync_remote_pricing(&fetch, &cache_path, None, t0, false).unwrap();
    assert!(r1.synced);
    assert_eq!(r1.model_count, 2); // bedrock & embedding filtered out
    assert_eq!(hits.load(Ordering::SeqCst), 1);

    // Second call inside 24h TTL uses fresh cache without HTTP call
    let r2 = super::pricing_sync::sync_remote_pricing(&fetch, &cache_path, None, t0 + 3_600_000, false).unwrap();
    assert!(!r2.synced);
    assert_eq!(r2.model_count, 2);
    assert_eq!(hits.load(Ordering::SeqCst), 1);

    // Force refresh refetches
    let r3 = super::pricing_sync::sync_remote_pricing(&fetch, &cache_path, None, t0 + 3_600_000, true).unwrap();
    assert!(r3.synced);
    assert_eq!(hits.load(Ordering::SeqCst), 2);

    // Verify lookup priority: remote exact > builtin; user override > remote
    let table = PricingTable::load_with_cache(None, Some(&cache_path));
    assert_eq!(table.cache_info().model_count, 2);
    assert_eq!(table.cache_info().synced_at, Some(t0 + 3_600_000));
    let frontier = table.lookup("gpt-7-frontier").unwrap();
    approx(frontier.input, 4.0, 1e-6);
    approx(frontier.output, 16.0, 1e-6);
    assert_eq!(frontier.long_context_threshold, Some(272_000));
    approx(frontier.input_long.unwrap(), 8.0, 1e-6);
    approx(frontier.output_long.unwrap(), 24.0, 1e-6);
    let sonnet4 = table.lookup("claude-sonnet-4-20250514").unwrap();
    approx(sonnet4.input, 3.5, 1e-6);
    assert_eq!(sonnet4.long_context_threshold, Some(200_000));
    approx(sonnet4.cache_write_1h.unwrap(), 7.0, 1e-6);

    // Built-in still serves models not in remote cache
    assert!(table.lookup("claude-opus-5-5").is_some());

    // User override beats remote cache
    std::fs::write(&override_path, r#"{ "gpt-7-frontier": { "input": 1.0, "output": 2.0 } }"#).unwrap();
    let table2 = PricingTable::load_with_cache(Some(&override_path), Some(&cache_path));
    let overridden = table2.lookup("gpt-7-frontier").unwrap();
    approx(overridden.input, 1.0, 1e-6);
    approx(overridden.output, 2.0, 1e-6);

    let _ = std::fs::remove_dir_all(&tmp);
}

#[test]
fn claude_and_codex_jsonl_incremental_scan_dedup_and_reconciliation() {
    let tmp = std::env::temp_dir().join(format!("leash-jsonl-test-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&tmp);
    let claude_proj = tmp.join("claude-projects").join("proj-a");
    let codex_sess = tmp.join("codex-sessions").join("2026").join("12").join("18");
    std::fs::create_dir_all(&claude_proj).unwrap();
    std::fs::create_dir_all(&codex_sess).unwrap();

    // Anchor: 2026-12-18T10:00:00Z
    let t_base = super::budget::parse_iso_ms("2026-12-18T10:00:00Z").unwrap();

    // 1. Claude JSONL for a Leash-run session (s-shared):
    //    - Two streaming chunks for the same (msg_1, req_1) -> must deduplicate to final output_tokens=200!
    //    - One <synthetic> row -> skipped
    //    - One incomplete trailing line without newline -> deferred until completed
    let claude_shared_file = claude_proj.join("s-shared.jsonl");
    let shared_lines = concat!(
        r#"{"type":"assistant","timestamp":"2026-12-18T10:00:05Z","sessionId":"s-shared","cwd":"/repo","requestId":"req_1","message":{"id":"msg_1","model":"claude-opus-5-5","usage":{"input_tokens":100,"cache_read_input_tokens":10000,"cache_creation_input_tokens":20000,"cache_creation":{"ephemeral_5m_input_tokens":20000,"ephemeral_1h_input_tokens":0},"output_tokens":10}}}"#, "\n",
        r#"{"type":"assistant","timestamp":"2026-12-18T10:00:08Z","sessionId":"s-shared","cwd":"/repo","requestId":"req_1","message":{"id":"msg_1","model":"claude-opus-5-5","usage":{"input_tokens":100,"cache_read_input_tokens":10000,"cache_creation_input_tokens":20000,"cache_creation":{"ephemeral_5m_input_tokens":20000,"ephemeral_1h_input_tokens":0},"output_tokens":200}}}"#, "\n",
        r#"{"type":"assistant","timestamp":"2026-12-18T10:00:09Z","sessionId":"s-shared","cwd":"/repo","requestId":"req_syn","message":{"id":"msg_syn","model":"<synthetic>","usage":{"input_tokens":500,"output_tokens":50}}}"#, "\n",
        r#"{"type":"assistant","timestamp":"2026-12-18T10:05:00Z","sessionId":"s-shared","cwd":"/repo","requestId":"req_2","message":{"id":"msg_2""#,
    );
    std::fs::write(&claude_shared_file, shared_lines).unwrap();

    // 2. Claude JSONL for an external terminal-only session (s-cli-only)
    let claude_ext_file = claude_proj.join("s-cli-only.jsonl");
    let ext_line = concat!(
        r#"{"type":"assistant","timestamp":"2026-12-18T09:30:00Z","sessionId":"s-cli-only","cwd":"/cli","requestId":"req_ext","message":{"id":"msg_ext","model":"claude-sonnet-5-5","usage":{"input_tokens":1000,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":500}}}"#, "\n",
    );
    std::fs::write(&claude_ext_file, ext_line).unwrap();

    // 3. Codex rollout JSONL (external VSCode session):
    //    - input_tokens (38559) includes cached_input_tokens (25860) -> uncached must be 12699!
    //    - consecutive duplicate total_token_usage snapshot must be skipped!
    let codex_file = codex_sess.join("rollout-2026-12-18T09-40-00-01a2868e-980b-73a2-a680-65a40494767e.jsonl");
    let codex_lines = concat!(
        r#"{"type":"session_meta","payload":{"id":"01a2868e-980b-73a2-a680-65a40494767e","cwd":"/codex","source":"vscode"}}"#, "\n",
        r#"{"type":"turn_context","payload":{"model":"gpt-6.2-sol","cwd":"/codex"}}"#, "\n",
        r#"{"type":"event_msg","timestamp":"2026-12-18T09:40:10Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":38559,"cached_input_tokens":25860,"cache_write_input_tokens":0,"output_tokens":304,"reasoning_output_tokens":100,"total_tokens":38863},"last_token_usage":{"input_tokens":38559,"cached_input_tokens":25860,"cache_write_input_tokens":0,"output_tokens":304,"reasoning_output_tokens":100,"total_tokens":38863}}}}"#, "\n",
        r#"{"type":"event_msg","timestamp":"2026-12-18T09:40:11Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":38559,"cached_input_tokens":25860,"cache_write_input_tokens":0,"output_tokens":304,"reasoning_output_tokens":100,"total_tokens":38863},"last_token_usage":{"input_tokens":38559,"cached_input_tokens":25860,"cache_write_input_tokens":0,"output_tokens":304,"reasoning_output_tokens":100,"total_tokens":38863}}}}"#, "\n",
    );
    std::fs::write(&codex_file, codex_lines).unwrap();

    let cfg = JsonlScanConfig {
        claude_projects_dirs: vec![tmp.join("claude-projects").to_string_lossy().to_string()],
        codex_sessions_dirs: vec![tmp.join("codex-sessions").to_string_lossy().to_string()],
    };
    let store = UsageStore::memory_with_jsonl(cfg);

    // Record an overlapping Leash ACP turn for s-shared (finishing at 10:00:10Z, duration 10s)
    // -> must be superseded by the JSONL row for msg_1:req_1 (NO double count!), and msg_1:req_1 must be is_external=false!
    store.record(UsageRecord {
        ts: t_base + 10_000,
        agent: "claude".into(),
        session_id: "s-shared".into(),
        cwd: Some("/repo".into()),
        kind: "turn".into(),
        models: vec![ModelUsageEntry {
            model: "claude-opus-5-5".into(),
            tokens: TokenBreakdown {
                input_tokens: 100,
                cached_read_tokens: 10_000,
                cached_write_tokens: 20_000,
                output_tokens: 200,
                total_tokens: 30_300,
                ..Default::default()
            },
        }],
        reported_cost_usd: Some(0.1064),
        session_cost_usd: Some(0.1064),
        duration_ms: Some(10_000),
    });

    // Record a /btw ACP turn on s-shared -> must NEVER be dropped by reconciliation!
    store.record(UsageRecord {
        ts: t_base + 12_000,
        agent: "claude".into(),
        session_id: "s-shared".into(),
        cwd: Some("/repo".into()),
        kind: "btw".into(),
        models: vec![ModelUsageEntry {
            model: "claude-haiku-5-5".into(),
            tokens: TokenBreakdown { input_tokens: 500, output_tokens: 100, total_tokens: 600, ..Default::default() },
        }],
        reported_cost_usd: Some(0.0001),
        session_cost_usd: None,
        duration_ms: Some(400),
    });

    let scan1 = store.sync_jsonl();
    assert_eq!(scan1.files_scanned, 3);
    assert_eq!(scan1.rows_upserted, 4); // msg_1 initial + msg_1 update + msg_ext + codex token_count

    let labels: HashMap<String, String> = [
        ("claude".into(), "Claude Code".into()),
        ("codex".into(), "Codex".into()),
    ].into_iter().collect();
    let rep = store.query(&obj! { "period" => "today", "nowMs" => t_base + 600_000 }, &labels);

    // Effective turns: msg_1 (Leash JSONL) + btw (Leash ACP) + msg_ext (External Claude) + codex (External Codex) = 4
    assert_eq!(rep.at(&["totals", "turns"]).as_u64(), Some(4));
    // External turns: msg_ext + codex = 2
    assert_eq!(rep.at(&["totals", "externalTurns"]).as_u64(), Some(2));

    // Verify Codex uncached input normalization (38559 - 25860 = 12699) and exact total (38863)
    let codex_row = rep.get("byAgent").items().iter().find(|a| a.get("agent").as_str() == Some("codex")).unwrap();
    assert_eq!(codex_row.get("inputTokens").as_u64(), Some(12_699));
    assert_eq!(codex_row.get("cachedReadTokens").as_u64(), Some(25_860));
    assert_eq!(codex_row.get("outputTokens").as_u64(), Some(304));
    assert_eq!(codex_row.get("totalTokens").as_u64(), Some(38_863));
    assert_eq!(codex_row.get("externalTurns").as_u64(), Some(1));

    // Verify Claude msg_1 used 5m cache write rate ($5/1M -> 20000*5/1e6 = $0.10) instead of 1h ($8/1M -> $0.16)!
    // msg_1: (100*4 + 10000*0.2 + 20000*5 + 200*20)/1e6 = $0.1064
    let opus_model = rep.get("byModel").items().iter().find(|m| m.get("model").as_str() == Some("claude-opus-5-5")).unwrap();
    assert_eq!(opus_model.get("outputTokens").as_u64(), Some(200));
    approx(opus_model.get("costUsd").as_f64().unwrap(), 0.1064, 1e-6);

    // Complete the previously partial trailing line in s-shared.jsonl (at 10:05:00Z, outside any Leash turn -> external!)
    {
        use std::io::Write;
        let mut f = std::fs::OpenOptions::new().append(true).open(&claude_shared_file).unwrap();
        writeln!(f, r#","model":"claude-opus-5-5","usage":{{"input_tokens":50,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":25}}}}}}"#).unwrap();
    }
    let scan2 = store.sync_jsonl();
    assert_eq!(scan2.files_scanned, 1); // Only the changed file scanned!
    assert_eq!(scan2.rows_upserted, 1);

    let rep2 = store.query(&obj! { "period" => "today", "nowMs" => t_base + 600_000 }, &labels);
    assert_eq!(rep2.at(&["totals", "turns"]).as_u64(), Some(5));
    assert_eq!(rep2.at(&["totals", "externalTurns"]).as_u64(), Some(3));

    let _ = std::fs::remove_dir_all(&tmp);
}

#[test]
fn v1_sqlite_database_migrates_cleanly_to_v2() {
    let tmp = std::env::temp_dir().join(format!("leash-v1-migrate-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&tmp);
    std::fs::create_dir_all(&tmp).unwrap();
    let db_path = tmp.join("usage.db");

    // Seed a legacy v1 schema database with 1 turn
    {
        let conn = rusqlite::Connection::open(&db_path).unwrap();
        conn.execute_batch(
            "CREATE TABLE usage_turns (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                ts INTEGER NOT NULL,
                agent TEXT NOT NULL,
                session_id TEXT NOT NULL,
                cwd TEXT,
                kind TEXT NOT NULL DEFAULT 'turn',
                reported_cost_usd REAL,
                session_cost_usd REAL,
                duration_ms INTEGER
            );
            CREATE TABLE usage_models (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                turn_id INTEGER NOT NULL REFERENCES usage_turns(id) ON DELETE CASCADE,
                model TEXT NOT NULL,
                input_tokens INTEGER NOT NULL,
                cached_read_tokens INTEGER NOT NULL,
                cached_write_tokens INTEGER NOT NULL,
                output_tokens INTEGER NOT NULL,
                thought_tokens INTEGER NOT NULL,
                total_tokens INTEGER NOT NULL,
                thought_separate INTEGER NOT NULL DEFAULT 0
            );
            PRAGMA user_version = 1;
            INSERT INTO usage_turns (ts, agent, session_id, cwd, kind, reported_cost_usd, session_cost_usd, duration_ms)
            VALUES (1797310000000, 'agy', 's-old', '/repo', 'turn', NULL, NULL, 1500);
            INSERT INTO usage_models (turn_id, model, input_tokens, cached_read_tokens, cached_write_tokens, output_tokens, thought_tokens, total_tokens, thought_separate)
            VALUES (1, 'gemini-4-neon', 1000, 0, 0, 500, 0, 1500, 0);",
        ).unwrap();
    }

    let store = UsageStore::open(Some(tmp.to_string_lossy().as_ref()), Arc::new(|_| {}));
    assert_eq!(store.len(), 1);
    let labels: HashMap<String, String> = [("agy".into(), "Antigravity".into())].into_iter().collect();
    let rep = store.query(&obj! { "period" => "all", "nowMs" => 1797310005000u64 }, &labels);
    assert_eq!(rep.at(&["totals", "turns"]).as_u64(), Some(1));
    assert_eq!(rep.at(&["totals", "totalTokens"]).as_u64(), Some(1500));
    assert_eq!(rep.at(&["totals", "externalTurns"]).as_u64(), Some(0));

    let _ = std::fs::remove_dir_all(&tmp);
}

#[test]
fn failed_turn_err_records_partial_usage_fallback() {
    use crate::client::Client;
    use crate::hub::{Hub, HubOptions, Locks};
    use crate::json::Map;
    use crate::router::{Router, RouterOptions};
    use crate::server::Front;
    use std::sync::Mutex;

    let node = std::env::var("LEASH_NODE").unwrap_or_else(|_| {
        if crate::platform::exists("/opt/node22/bin/node") { "/opt/node22/bin/node".into() } else { "node".into() }
    });
    let mock = format!("{}/tests/fixtures/mock-agent.mjs", env!("CARGO_MANIFEST_DIR"));
    let store = UsageStore::memory();
    let h = Hub::new(HubOptions {
        id: "agy".into(),
        label: "Antigravity".into(),
        agent_command: node,
        agent_args: vec![mock],
        agent_env: crate::platform::process_env(),
        log: Arc::new(|_| {}),
        home: std::env::temp_dir().to_string_lossy().into_owned(),
        locks: Locks::Off,
        idle_close_ms: 0,
        usage: Some(store.clone()),
        ..Default::default()
    });
    h.start_agent();
    let r = Router::new(RouterOptions {
        usage: Some(store.clone()),
        session_sync_ms: 0,
        ..RouterOptions::new(vec![h.clone()])
    }).unwrap();

    let got = Arc::new(Mutex::new(Vec::<Value>::new()));
    let g = got.clone();
    let client = Client::new(1, Box::new(move |v| g.lock().unwrap().push(v)), Map::new());
    r.add_client(&client);

    let created = r.call(Some(&client), "session/new", obj! { "cwd" => "/tmp" }).unwrap();
    let sid = created.get("sessionId").to_js_string();
    let err = r.call(
        Some(&client),
        "session/prompt",
        obj! { "id" => crate::crypto::uuid(), "sessionId" => sid.as_str(), "prompt" => vec![obj! { "type" => "text", "text" => "fail-with-usage" }] },
    );
    assert!(err.is_err());

    // Partial usage captured from mid-turn usage_update before failure must be persisted!
    assert_eq!(store.len(), 1);
    let rep = r.call(Some(&client), "bridge/usage", obj! { "period" => "today" }).unwrap();
    assert_eq!(rep.at(&["totals", "turns"]).as_u64(), Some(1));
    assert_eq!(rep.at(&["totals", "inputTokens"]).as_u64(), Some(2400));
    assert_eq!(rep.at(&["totals", "cachedReadTokens"]).as_u64(), Some(800));
    assert_eq!(rep.at(&["totals", "outputTokens"]).as_u64(), Some(120));
    assert_eq!(rep.at(&["totals", "totalTokens"]).as_u64(), Some(3320));
    assert!(rep.at(&["totals", "costUsd"]).as_f64().unwrap_or(0.0) > 0.0);

    r.stop();
}

#[test]
fn remote_helper_usage_scan_incremental_dedup_and_unsupported_fallback() {
    use std::io::Write;
    use std::process::{Command, Stdio};
    use std::sync::atomic::{AtomicUsize, Ordering};

    let tmp = std::env::temp_dir().join(format!("leash-remote-scan-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&tmp);
    let proj_dir = tmp.join("projects").join("remote-proj");
    std::fs::create_dir_all(&proj_dir).unwrap();

    let jsonl_path = proj_dir.join("s-remote-1.jsonl");
    let initial = concat!(
        r#"{"type":"assistant","timestamp":"2026-12-18T11:00:05Z","sessionId":"s-remote-1","cwd":"/srv/app","requestId":"rq_1","message":{"id":"m_1","model":"claude-opus-5-5","usage":{"input_tokens":50,"cache_read_input_tokens":5000,"cache_creation_input_tokens":10000,"cache_creation":{"ephemeral_5m_input_tokens":10000,"ephemeral_1h_input_tokens":0},"output_tokens":15}}}"#, "\n",
        r#"{"type":"assistant","timestamp":"2026-12-18T11:00:07Z","sessionId":"s-remote-1","cwd":"/srv/app","requestId":"rq_1","message":{"id":"m_1","model":"claude-opus-5-5","usage":{"input_tokens":50,"cache_read_input_tokens":5000,"cache_creation_input_tokens":10000,"cache_creation":{"ephemeral_5m_input_tokens":10000,"ephemeral_1h_input_tokens":0},"output_tokens":150}}}"#, "\n",
        r#"{"type":"assistant","timestamp":"2026-12-18T11:00:08Z","sessionId":"s-remote-1","cwd":"/srv/app","requestId":"rq_syn","message":{"id":"m_syn","model":"<synthetic>","usage":{"input_tokens":999,"output_tokens":99}}}"#, "\n",
        r#"{"type":"assistant","timestamp":"2026-12-18T11:05:00Z","sessionId":"s-remote-1","cwd":"/srv/app","requestId":"rq_2","message":{"id":"m_2""#,
    );
    std::fs::write(&jsonl_path, initial).unwrap();

    let node = std::env::var("LEASH_NODE").unwrap_or_else(|_| {
        if crate::platform::exists("/opt/node22/bin/node") { "/opt/node22/bin/node".into() } else { "node".into() }
    });
    let helper = format!("{}/../bridge/remote/helper.mjs", env!("CARGO_MANIFEST_DIR"));
    let cfg_dir = tmp.to_string_lossy().to_string();

    let runner: RemoteScanFn = Arc::new(move |req: Value| {
        let mut child = Command::new(&node)
            .args([&helper, "usage-scan"])
            .env("CLAUDE_CONFIG_DIR", &cfg_dir)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|e| format!("spawn helper: {}", e))?;
        {
            let mut stdin = child.stdin.take().unwrap();
            stdin.write_all(req.to_json().as_bytes()).map_err(|e| e.to_string())?;
        }
        let out = child.wait_with_output().map_err(|e| e.to_string())?;
        let text = String::from_utf8_lossy(&out.stdout);
        let parsed = json::parse(text.trim()).map_err(|e| format!("parse helper stdout ({}): {}", e, text))?;
        if parsed.get("error").is_object() {
            return Err(parsed.at(&["error", "message"]).str_or("helper failed").to_string());
        }
        Ok(parsed)
    });

    let store = UsageStore::memory();
    store.register_remote_scanner("claude".into(), "claude".into(), runner.clone());

    let s1 = store.sync_remote_jsonl("claude", "claude", &runner).unwrap();
    assert_eq!(s1.files_scanned, 1);
    assert_eq!(s1.rows_upserted, 1); // m_1 deduplicated inside helper.mjs to final output=150

    // Unchanged file is skipped in O(1) on second scan
    let s2 = store.sync_remote_jsonl("claude", "claude", &runner).unwrap();
    assert_eq!(s2.files_scanned, 0);
    assert_eq!(s2.rows_upserted, 0);

    let now_ms = super::budget::parse_iso_ms("2026-12-18T11:10:00Z").unwrap();
    let labels: HashMap<String, String> = [("claude".into(), "Claude Code".into())].into_iter().collect();
    let rep = store.query(&obj! { "period" => "today", "nowMs" => now_ms }, &labels);
    assert_eq!(rep.at(&["totals", "turns"]).as_u64(), Some(1));
    assert_eq!(rep.at(&["totals", "externalTurns"]).as_u64(), Some(1));
    assert_eq!(rep.at(&["totals", "outputTokens"]).as_u64(), Some(150));
    // Opus 5.5 5m cache rate ($5/1M): (50*4 + 5000*0.2 + 10000*5 + 150*20)/1e6 = $0.0542
    approx(rep.at(&["totals", "costUsd"]).as_f64().unwrap(), 0.0542, 1e-6);

    // Finish the previously partial line -> incremental resume picks up only m_2!
    {
        let mut f = std::fs::OpenOptions::new().append(true).open(&jsonl_path).unwrap();
        writeln!(f, r#","model":"claude-opus-5-5","usage":{{"input_tokens":20,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":30}}}}}}"#).unwrap();
    }
    let added = store.sync_all_remotes();
    assert_eq!(added, 1);
    let rep2 = store.query(&obj! { "period" => "today", "nowMs" => now_ms }, &labels);
    assert_eq!(rep2.at(&["totals", "turns"]).as_u64(), Some(2));
    assert_eq!(rep2.at(&["totals", "outputTokens"]).as_u64(), Some(180));

    // Legacy remote helper returning -32601 marks scanner unsupported and stops retrying
    let calls = Arc::new(AtomicUsize::new(0));
    let calls_c = calls.clone();
    let old_runner: RemoteScanFn = Arc::new(move |_| {
        calls_c.fetch_add(1, Ordering::SeqCst);
        Err("unknown helper command usage-scan (-32601)".into())
    });
    store.register_remote_scanner("legacy".into(), "claude".into(), old_runner);
    assert_eq!(store.sync_all_remotes(), 0);
    assert_eq!(calls.load(Ordering::SeqCst), 1);
    assert_eq!(store.sync_all_remotes(), 0);
    assert_eq!(calls.load(Ordering::SeqCst), 1); // Did NOT retry after -32601!

    let _ = std::fs::remove_dir_all(&tmp);
}

#[test]
fn claude_iterations_extracts_advisor_model_and_per_iteration_cache_ttls() {
    let tmp = std::env::temp_dir().join(format!("leash-iterations-test-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&tmp);
    let proj_dir = tmp.join("projects").join("p1");
    std::fs::create_dir_all(&proj_dir).unwrap();

    // Real Anthropic multi-iteration payload: primary Opus 5.5 (1h write) -> advisor Fable 5.2 -> primary Opus 5.5 (5m write)
    let line = concat!(
        r#"{"type":"assistant","timestamp":"2026-12-18T12:00:00Z","sessionId":"s-adv","cwd":"/repo","requestId":"req_adv","advisorModel":"claude-fable-5-2","message":{"id":"msg_adv","model":"claude-opus-5-5","usage":{"input_tokens":4,"cache_creation_input_tokens":9024,"cache_read_input_tokens":273774,"output_tokens":2986,"output_tokens_details":{"thinking_tokens":2222},"cache_creation":{"ephemeral_1h_input_tokens":5172,"ephemeral_5m_input_tokens":0},"iterations":[{"input_tokens":2,"output_tokens":2249,"cache_read_input_tokens":134301,"cache_creation_input_tokens":5172,"cache_creation":{"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":5172},"type":"message"},{"input_tokens":139302,"output_tokens":12253,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"cache_creation":{"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":0},"type":"advisor_message","model":"claude-fable-5-2"},{"input_tokens":2,"output_tokens":737,"cache_read_input_tokens":139473,"cache_creation_input_tokens":3852,"cache_creation":{"ephemeral_5m_input_tokens":3852,"ephemeral_1h_input_tokens":0},"type":"message"}]}}}"#,
        "\n"
    );
    std::fs::write(proj_dir.join("s-adv.jsonl"), line).unwrap();

    let cfg = JsonlScanConfig {
        claude_projects_dirs: vec![tmp.join("projects").to_string_lossy().to_string()],
        codex_sessions_dirs: vec![],
    };
    let store = UsageStore::memory_with_jsonl(cfg);
    let summary = store.sync_jsonl();
    assert_eq!(summary.rows_upserted, 3);

    let now_ms = super::budget::parse_iso_ms("2026-12-18T12:05:00Z").unwrap();
    let labels: HashMap<String, String> = [("claude".into(), "Claude Code".into())].into_iter().collect();
    let rep = store.query(&obj! { "period" => "today", "nowMs" => now_ms }, &labels);
    assert_eq!(rep.at(&["totals", "turns"]).as_u64(), Some(3));
    assert_eq!(rep.at(&["totals", "thoughtTokens"]).as_u64(), Some(2222));

    let opus_row = rep.get("byModel").items().iter().find(|m| m.get("model").as_str() == Some("claude-opus-5-5")).unwrap();
    let fable_row = rep.get("byModel").items().iter().find(|m| m.get("model").as_str() == Some("claude-fable-5-2")).unwrap();
    assert_eq!(opus_row.get("cachedWriteTokens").as_u64(), Some(9024));
    assert_eq!(fable_row.get("inputTokens").as_u64(), Some(139_302));
    assert_eq!(fable_row.get("outputTokens").as_u64(), Some(12_253));

    // Exact sum:
    // iter0 (opus 1h): (2*4 + 134301*0.2 + 5172*8 + 2249*20)/1e6 = 0.1132242
    // iter2 (opus 5m): (2*4 + 139473*0.2 + 3852*5 + 737*20)/1e6  = 0.0619026
    // iter1 (fable):   (139302*8 + 12253*40)/1e6                 = 1.6045360
    approx(opus_row.get("costUsd").as_f64().unwrap(), 0.1132242 + 0.0619026, 1e-6);
    approx(fable_row.get("costUsd").as_f64().unwrap(), 1.6045360, 1e-6);

    let _ = std::fs::remove_dir_all(&tmp);
}
