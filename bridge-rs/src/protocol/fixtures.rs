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

fn board_entry(id: &str, at: Millis, kind: BoardEntryKind) -> BoardEntry {
    BoardEntry {
        id: id.into(), at, kind, agent: None, text: None, event: None, detail: None, error: None, note: None, work: None,
        from: None, to: None, question: None, fresh: None, auto: None, files: None, images: None,
    }
}

fn board_thread() -> BoardThread {
    let e = board_entry;
    BoardThread {
        id: "a1b2c3".into(), title: "Fix the save migration".into(), created_at: 1797290000000, updated_at: 1797299000000,
        holder: Some("codex".into()), usual: Some("claude".into()), from: Some("claude".into()), held_since: 1797298000000,
        borrowed_from: Some("claude".into()), handoff: None,
        error: Some(BoardProblem { text: "Codex: the agent exited".into(), at: 1797298500000 }),
        sessions: BTreeMap::from([("claude".to_string(), "s-claude-1".to_string()), ("codex".to_string(), "s-codex-2".to_string())]),
        participants: vec!["claude".into(), "codex".into()],
        retired: vec![BoardRetired { agent: "codex".into(), session_id: "s-codex-1".into(), until: 1797297000000 }],
        step: "Reviewing the migration".into(), done_at: None,
        entries: vec![
            BoardEntry { text: Some("Old saves crash on load".into()), files: Some(vec![BoardFile { name: "save.json".into(), uri: "file:///Users/me/game/save.json".into(), size: Some(2048) }]), images: Some(1), ..e("e1", 1797290000000, BoardEntryKind::You) },
            BoardEntry { agent: Some("claude".into()), text: Some("Fixed: empty saves get a default slot.".into()), work: Some(BoardWork { ms: 240000, tools: 6 }), ..e("e2", 1797291000000, BoardEntryKind::Agent) },
            BoardEntry { from: Some("claude".into()), to: Some("codex".into()), question: Some("Review it".into()), ..e("e3", 1797292000000, BoardEntryKind::Handoff) },
            BoardEntry { agent: Some("claude".into()), text: Some("Branch fix/save-migration, one commit.".into()), note: Some(true), ..e("e4", 1797293000000, BoardEntryKind::Agent) },
            BoardEntry { from: Some("codex".into()), to: Some("codex".into()), question: Some("Start over".into()), fresh: Some(true), auto: Some(true), ..e("e5", 1797294000000, BoardEntryKind::Handoff) },
            BoardEntry { agent: Some("codex".into()), event: Some(BoardEvent::Stopped), ..e("e6", 1797295000000, BoardEntryKind::Event) },
            BoardEntry { event: Some(BoardEvent::Declined), detail: Some("Antigravity".into()), ..e("e7", 1797296000000, BoardEntryKind::Event) },
            BoardEntry { agent: Some("codex".into()), text: Some("the agent exited".into()), error: Some(true), ..e("e8", 1797298500000, BoardEntryKind::Event) },
        ],
        auto: 2,
        approval: Some(BoardApproval {
            from: "codex".into(), to: "agy".into(), note: "Reviewed; needs a UI pass.".into(), question: "Check the load screen".into(),
            fresh: false, reason: ApprovalReason::Offline, at: 1797298800000,
        }),
        next: Some(BoardNext { kind: BoardNextKind::HandOver, to: Some("claude".into()), at: 1797298900000 }),
        schedule: Some(BoardRun { id: "sch1".into(), at: 1797289200000, manual: false }),
        running: true, waiting: false,
    }
}

fn board_schedule() -> BoardSchedule {
    BoardSchedule {
        id: "sch1".into(), agent: "codex".into(), title: "Nightly triage".into(), text: "Check CI and file issues".into(), cwd: "/Users/me/game".into(),
        time: "08:30".into(), days: Some(vec![1, 2, 3, 4, 5]), enabled: true, next: Some(1797384600000), last_run_at: Some(1797289200000),
        last_thread_id: Some("a1b2c3".into()), error: Some(BoardProblem { text: "Codex is not running".into(), at: 1797289200000 }), starting: false,
    }
}

fn board() -> BoardSnapshot {
    let mut done = board_thread();
    done.id = "d4e5f6".into();
    done.title = "Ship 1.2".into();
    done.holder = None;
    done.from = None;
    done.borrowed_from = None;
    done.error = None;
    done.handoff = None;
    done.approval = None;
    done.next = Some(BoardNext { kind: BoardNextKind::Finish, to: None, at: 1797299500000 });
    done.done_at = Some(1797299600000);
    done.retired = vec![];
    done.schedule = Some(BoardRun { id: "sch1".into(), at: 1797299000000, manual: true });
    done.entries = vec![BoardEntry { agent: Some("claude".into()), event: Some(BoardEvent::Finished), detail: Some("Merged #12".into()), ..board_entry("f1", 1797299600000, BoardEntryKind::Event) }];
    done.running = false;
    let mut writing = board_thread();
    writing.id = "g7h8i9".into();
    writing.handoff = Some(BoardHandoff { from: "codex".into(), to: "claude".into(), question: "".into(), started_at: 1797299700000, fresh: true });
    writing.error = None;
    writing.approval = None;
    writing.next = None;
    writing.schedule = None;
    writing.running = false;
    writing.waiting = true;
    BoardSnapshot {
        members: vec![
            BoardMember { id: "claude".into(), label: "Claude Code".into(), ready: true, remote: false, home: "/Users/me".into(), working: true },
            BoardMember { id: "codex".into(), label: "Codex".into(), ready: false, remote: true, home: "/home/me".into(), working: false },
        ],
        threads: vec![board_thread(), writing],
        done: vec![done],
        done_today: 1,
        schedules: vec![board_schedule(), BoardSchedule { id: "sch2".into(), days: None, enabled: false, next: None, last_run_at: None, last_thread_id: None, error: None, starting: true, ..board_schedule() }],
        auto_limit: 6,
        standing: BTreeMap::from([("codex".to_string(), "You may merge pull requests you approved.".to_string())]),
        updated_at: 1797300000000,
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
        sample("BoardSnapshot", board()),
        sample("TeamPush", TeamPush { board: BoardSnapshot { threads: vec![], done: vec![], done_today: 0, schedules: vec![], standing: BTreeMap::new(), ..board() } }),
        sample("TeamThreadResult", TeamThreadResult { thread: board_thread() }),
        sample("TeamScheduleResult", TeamScheduleResult { schedule: board_schedule() }),
        sample("TeamSettingsResult", TeamSettingsResult { auto_limit: 4, standing: BTreeMap::from([("agy".to_string(), "Push branches, never main.".to_string())]) }),
        sample("TeamStartParams", TeamStartParams { agent: "claude".into(), text: Some("Fix the save migration".into()), title: None, cwd: Some("/Users/me/game".into()), session_id: None }),
        sample("TeamSendParams", TeamSendParams {
            thread_id: "a1b2c3".into(), text: Some("Use the softer curve".into()),
            images: Some(vec![TeamImage { mime_type: Some("image/jpeg".into()), data: "/9j/4AAQ".into() }]),
            attachments: Some(vec![TeamAttachment { uri: "file:///Users/me/.leash/uploads/a.png".into(), name: Some("a.png".into()), mime_type: Some("image/png".into()), size: Some(5120) }]),
        }),
        sample("TeamHandOverParams", TeamHandOverParams {
            thread_id: "a1b2c3".into(), to: "codex".into(), question: Some("Review it".into()), cwd: Some("/home/me/game".into()), fresh: Some(true),
            images: None, attachments: Some(vec![TeamAttachment { uri: "file:///Users/me/notes.md".into(), name: None, mime_type: None, size: None }]),
        }),
        sample("TeamThreadParams", TeamThreadParams { thread_id: "a1b2c3".into() }),
        sample("TeamApproveParams", TeamApproveParams { thread_id: "a1b2c3".into(), to: Some("claude".into()), cwd: None }),
        sample("TeamRenameParams", TeamRenameParams { thread_id: "a1b2c3".into(), title: "Fix old saves".into() }),
        sample("TeamSettingsParams", TeamSettingsParams { auto_limit: Some(3), standing: Some(std::collections::HashMap::from([("codex".to_string(), "".to_string())])) }),
        sample("TeamScheduleParams", TeamScheduleParams {
            id: Some("sch1".into()), agent: Some("codex".into()), text: Some("Check CI".into()), time: Some("08:30".into()),
            days: Some(vec![0, 1, 2, 3, 4, 5, 6]), cwd: Some("/Users/me/game".into()), title: Some("".into()), enabled: Some(true),
        }),
        sample("TeamScheduleIdParams", TeamScheduleIdParams { id: "sch1".into() }),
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
    assert!(from_value::<TeamSettingsParams>(&json::parse(r#"{"autoLimit":2.5}"#).unwrap()).is_err(), "a whole number");
    assert!(from_value::<TeamSettingsParams>(&json::parse(r#"{"standing":{"agy":7}}"#).unwrap()).is_err(), "standing instructions are text");
    assert!(from_value::<TeamHandOverParams>(&json::parse(r#"{"threadId":"t"}"#).unwrap()).is_err(), "to is required");
}
