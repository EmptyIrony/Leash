//! One sample per protocol type in `fixtures/protocol/<Type>.json`. The Swift and Kotlin tests decode each into
//! their generated type and must encode the same JSON back, so the three copies of a type cannot drift apart.
//! `LEASH_REGEN_FIXTURES=1 cargo test protocol::` rewrites them.

use super::*;
use crate::json::{self, Value};
use std::collections::BTreeMap;
use std::fmt::Debug;
use std::path::Path;

/// Serializes, and checks that the bridge reads its own JSON back to the same value.
fn sample<T: Serialize + DeserializeOwned + PartialEq + Debug>(name: &'static str, t: T) -> (&'static str, Value) {
    let v = to_value(&t);
    let back: T = from_value(&v).unwrap_or_else(|e| panic!("{} does not read back: {}", name, e));
    assert_eq!(back, t, "{} round trip", name);
    (name, v)
}

fn quota_info() -> QuotaInfo {
    let bucket = |id: &str, window: &str, frac: Option<f64>, reset: Option<Millis>, cap: Option<f64>| QuotaBucket {
        id: id.into(), window: window.into(), remaining_fraction: frac, reset_ms: reset, baseline_cap_usd: cap,
    };
    QuotaInfo {
        plan_tier: Some("Max".into()),
        pools: vec![
            QuotaPool {
                id: "claude".into(), label: "Claude".into(), model: None, counts_in_summary: true,
                buckets: vec![
                    bucket("session", "5h", Some(0.38), Some(1797307200000), Some(40.0)),
                    bucket("weekly_all", "weekly", Some(0.11), Some(1797562800000), Some(300.0)),
                    bucket("extra", "other", None, None, None),
                ],
            },
            QuotaPool {
                id: "claude-fable".into(), label: "Claude · Fable".into(), model: Some("Fable".into()), counts_in_summary: false,
                buckets: vec![bucket("weekly:Fable", "weekly", Some(0.64), Some(1797562800000), Some(300.0))],
            },
        ],
        fetched_at: 1797300000000,
    }
}

fn usage_report() -> UsageReport {
    let live = QuotaWindowTelemetry {
        key: "claude:claude:5h".into(), agent: "claude".into(), agent_label: "Claude Code".into(),
        pool_id: "claude".into(), pool_label: "Claude".into(), window: "5h".into(),
        window_duration_ms: 18000000, window_start_ms: 1797289200000, has_live_quota: true,
        window_spend_usd: 6.25, window_tokens: 3000000000, window_turns: 12,
        estimated_cap_usd: 20.83, baseline_cap_usd: 40.0, cap_source: QuotaCapSource::Observed, counts_in_summary: true,
        plan_tier: Some("Max".into()), pool_model: None, remaining_fraction: Some(0.7), reset_ms: Some(1797307200000),
        implied_cap_usd: Some(20.83), observed_cap_usd: Some(19.5), observed_samples: Some(3), custom_cap_usd: None,
        first_turn_ms: None,
    };
    let ledger = QuotaWindowTelemetry {
        key: "codex:codex:weekly".into(), agent: "codex".into(), agent_label: "Codex".into(),
        pool_id: "codex".into(), pool_label: "Codex".into(), window: "weekly".into(),
        window_duration_ms: 604800000, window_start_ms: 1796695200000, has_live_quota: false,
        window_spend_usd: 3.0, window_tokens: 1500, window_turns: 1,
        estimated_cap_usd: 120.0, baseline_cap_usd: 100.0, cap_source: QuotaCapSource::Custom, counts_in_summary: true,
        plan_tier: None, pool_model: None, remaining_fraction: None, reset_ms: None,
        implied_cap_usd: None, observed_cap_usd: None, observed_samples: None, custom_cap_usd: Some(120.0),
        first_turn_ms: Some(1797290000000),
    };
    UsageReport {
        period: UsagePeriod::Days7,
        from_ms: 1796774400000,
        to_ms: 1797379200000,
        timezone: "Asia/Shanghai".into(),
        granularity: UsageGranularity::Day,
        generated_at: 1797300000000,
        totals: UsageTotals {
            turns: 13, cost_usd: 9.25, reported_cost_usd: 6.25, estimated_cost_usd: 3.0, external_cost_usd: 1.5,
            external_tokens: 1200, external_turns: 2, input_tokens: 4000, cached_read_tokens: 2999990000,
            cached_write_tokens: 2500, output_tokens: 1500, thought_tokens: 300, total_tokens: 3000001500,
            unpriced_models: vec!["mystery-model".into()],
        },
        previous: Some(UsagePrevious { cost_usd: 4.5, total_tokens: 1000, turns: 3 }),
        buckets: vec![UsageBucket {
            key: "2026-12-15".into(), label: "12/15".into(), start_ms: 1797264000000, end_ms: 1797350400000,
            cost_usd: 9.25, input_tokens: 4000, cached_read_tokens: 2999990000, cached_write_tokens: 2500,
            output_tokens: 1500, thought_tokens: 300, total_tokens: 3000001500, turns: 13,
            by_agent: BTreeMap::from([("claude".to_string(), 6.25), ("codex".to_string(), 3.0)]),
        }],
        by_agent: vec![UsageAgentRow {
            agent: "claude".into(), label: "Claude Code".into(), cost_usd: 6.25, reported_cost_usd: 6.25,
            estimated_cost_usd: 0.0, external_cost_usd: 1.5, external_tokens: 1200, external_turns: 2, turns: 12,
            input_tokens: 2000, cached_read_tokens: 2999990000, cached_write_tokens: 2500, output_tokens: 1000,
            thought_tokens: 300, total_tokens: 2999999800,
        }],
        by_model: vec![UsageModelRow {
            model: "claude-opus-5-5".into(), agent: "claude".into(), cost_usd: 6.25, cost_source: UsageCostSource::Mixed,
            turns: 12, external_turns: 2, input_tokens: 2000, cached_read_tokens: 2999990000, cached_write_tokens: 2500,
            output_tokens: 1000, thought_tokens: 300, total_tokens: 2999999800,
        }],
        quota_windows: vec![live, ledger],
        pricing: UsagePricingStatus { cache_synced_at: Some(1797296400000), cached_models: 42 },
    }
}

pub fn samples() -> Vec<(&'static str, Value)> {
    vec![
        sample("UsageReport", usage_report()),
        sample("UsageQueryParams", UsageQueryParams { period: UsagePeriod::Today, agent: Some("claude".into()) }),
        sample("UsageBudgetParams", UsageBudgetParams { key: "claude:claude:5h".into(), mode: QuotaBudgetMode::Custom, usd: Some(35.5) }),
        sample("UsageBudgetResult", UsageBudgetResult { key: "claude:claude:5h".into(), mode: QuotaBudgetMode::Auto, usd: None }),
        sample("QuotaInfo", quota_info()),
        sample("QuotaPush", QuotaPush { agent_id: "claude".into(), quota: quota_info() }),
        sample("QuotaResult", QuotaResult { quota: Some(quota_info()), error: Some("claude /usage timed out".into()) }),
    ]
}

#[test]
fn shared_protocol_fixtures_match_the_types() {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../fixtures/protocol");
    let regen = std::env::var("LEASH_REGEN_FIXTURES").as_deref() == Ok("1");
    let samples = samples();
    if regen { std::fs::create_dir_all(&dir).unwrap(); }
    for (name, want) in &samples {
        let path = dir.join(format!("{}.json", name));
        if regen {
            std::fs::write(&path, want.to_json_pretty() + "\n").unwrap();
        } else {
            let text = std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("{}: {} (LEASH_REGEN_FIXTURES=1 cargo test protocol::)", path.display(), e));
            crate::golden::same(&json::parse(&text).expect("fixture json"), want, &format!("fixtures/protocol/{}.json (LEASH_REGEN_FIXTURES=1 cargo test protocol::)", name));
        }
    }
    // every fixture is a type's sample: the apps' tests decode each file by its name
    for e in std::fs::read_dir(&dir).unwrap() {
        let name = e.unwrap().file_name().to_string_lossy().to_string();
        let Some(ty) = name.strip_suffix(".json") else { continue };
        assert!(samples.iter().any(|(n, _)| *n == ty), "fixtures/protocol/{} is no protocol type's sample", name);
    }
}

#[test]
fn absent_options_are_left_out_not_null() {
    let v = to_value(&QuotaResult { quota: None, error: None });
    assert_eq!(v.to_json(), "{}");
    let p = push("quota", &QuotaPush { agent_id: "agy".into(), quota: QuotaInfo { plan_tier: None, pools: vec![], fetched_at: 5 } });
    assert_eq!(p.to_json(), r#"{"op":"quota","agentId":"agy","quota":{"pools":[],"fetchedAt":5}}"#);
}

#[test]
fn params_are_read_strictly() {
    let ok: UsageBudgetParams = from_value(&json::parse(r#"{"key":"k","mode":"custom","usd":20,"extra":1}"#).unwrap()).unwrap();
    assert_eq!(ok.usd, Some(20.0));
    assert!(from_value::<UsageBudgetParams>(&json::parse(r#"{"key":"k"}"#).unwrap()).is_err(), "mode is required");
    assert!(from_value::<UsageBudgetParams>(&json::parse(r#"{"key":"k","mode":"reset"}"#).unwrap()).is_err(), "unknown mode");
    assert!(from_value::<UsageQueryParams>(&json::parse(r#"{"period":"week"}"#).unwrap()).is_err(), "unknown period");
}
