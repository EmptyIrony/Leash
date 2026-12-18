//! Periodic aggregation of usage records into local-time buckets, per-agent summaries, and per-model breakdowns.

use super::extract::TokenBreakdown;
use super::pricing::{CostSource, PricingTable};
use super::StoredRecord;
use crate::json::Value;
use crate::localtime;
use std::collections::{BTreeMap, HashMap, HashSet};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Period {
    Today,
    Days7,
    Days30,
    Month,
    All,
}

impl Period {
    pub fn parse(s: &str) -> Self {
        match s.trim().to_lowercase().as_str() {
            "today" | "1d" | "24h" => Period::Today,
            "30d" => Period::Days30,
            "month" | "mtd" => Period::Month,
            "all" => Period::All,
            _ => Period::Days7,
        }
    }

    pub fn as_str(&self) -> &'static str {
        match self {
            Period::Today => "today",
            Period::Days7 => "7d",
            Period::Days30 => "30d",
            Period::Month => "month",
            Period::All => "all",
        }
    }
}

#[derive(Clone, Debug)]
struct BucketSpec {
    key: String,
    label: String,
    start_ms: u64,
    end_ms: u64,
}

#[derive(Default)]
struct BucketAcc {
    cost_usd: f64,
    tokens: TokenBreakdown,
    turns: u64,
    by_agent: BTreeMap<String, f64>,
}

#[derive(Default)]
struct AgentAcc {
    cost_usd: f64,
    reported_cost_usd: f64,
    estimated_cost_usd: f64,
    external_cost_usd: f64,
    external_tokens: u64,
    external_turns: u64,
    tokens: TokenBreakdown,
    turns: u64,
}

#[derive(Default)]
struct ModelAcc {
    agent: String,
    model: String,
    cost_usd: f64,
    has_reported: bool,
    has_estimated: bool,
    has_unpriced: bool,
    external_turns: u64,
    tokens: TokenBreakdown,
    turns: u64,
}

fn round_usd(v: f64) -> f64 {
    (v * 1_000_000.0).round() / 1_000_000.0
}

fn day_key(ms: u64) -> String {
    let l = localtime::local(ms);
    format!("{:04}-{:02}-{:02}", l.year, l.month + 1, l.day)
}

fn day_label(ms: u64) -> String {
    let l = localtime::local(ms);
    format!("{:02}/{:02}", l.month + 1, l.day)
}

fn build_buckets(
    period: Period,
    now_ms: u64,
    records: &[StoredRecord],
    agent_filter: Option<&str>,
) -> (&'static str, u64, u64, Option<(u64, u64)>, Vec<BucketSpec>) {
    let today_start = localtime::day_start(now_ms);
    let tomorrow_start = localtime::at_local(now_ms, 1, 0, 0);

    match period {
        Period::Today => {
            let mut specs = Vec::with_capacity(24);
            for h in 0..24u32 {
                let start_ms = localtime::at_local(now_ms, 0, h, 0);
                let end_ms = if h < 23 { localtime::at_local(now_ms, 0, h + 1, 0) } else { tomorrow_start };
                specs.push(BucketSpec {
                    key: format!("{:02}:00", h),
                    label: format!("{:02}", h),
                    start_ms,
                    end_ms,
                });
            }
            let prev_start = localtime::at_local(now_ms, -1, 0, 0);
            ("hour", today_start, tomorrow_start, Some((prev_start, today_start)), specs)
        }
        Period::Days7 => {
            let specs = daily_specs(now_ms, 7);
            let from = specs.first().map(|b| b.start_ms).unwrap_or(today_start);
            let prev_from = localtime::at_local(now_ms, -13, 0, 0);
            ("day", from, tomorrow_start, Some((prev_from, from)), specs)
        }
        Period::Days30 => {
            let specs = daily_specs(now_ms, 30);
            let from = specs.first().map(|b| b.start_ms).unwrap_or(today_start);
            let prev_from = localtime::at_local(now_ms, -59, 0, 0);
            ("day", from, tomorrow_start, Some((prev_from, from)), specs)
        }
        Period::Month => {
            let l = localtime::local(now_ms);
            let days_elapsed = l.day.max(1) as i32;
            let specs = daily_specs(now_ms, days_elapsed);
            let from = specs.first().map(|b| b.start_ms).unwrap_or(today_start);
            let prev_from = localtime::at_local(now_ms, -(days_elapsed * 2 - 1), 0, 0);
            ("day", from, tomorrow_start, Some((prev_from, from)), specs)
        }
        Period::All => {
            let earliest = records
                .iter()
                .filter(|r| agent_filter.is_none_or(|a| r.agent == a))
                .map(|r| r.ts)
                .min();
            let Some(first_ts) = earliest else {
                let specs = daily_specs(now_ms, 7);
                let from = specs.first().map(|b| b.start_ms).unwrap_or(today_start);
                return ("day", from, tomorrow_start, None, specs);
            };
            let first_day = localtime::day_start(first_ts);
            let span_days = ((tomorrow_start.saturating_sub(first_day)) / 86_400_000).max(1) as i32;
            if span_days <= 90 {
                let specs = daily_specs(now_ms, span_days.min(90));
                let from = specs.first().map(|b| b.start_ms).unwrap_or(first_day);
                ("day", from, tomorrow_start, None, specs)
            } else {
                // Monthly buckets when history spans > 90 days
                let specs = monthly_specs(first_ts, now_ms);
                let from = specs.first().map(|b| b.start_ms).unwrap_or(first_day);
                ("month", from, tomorrow_start, None, specs)
            }
        }
    }
}

fn daily_specs(now_ms: u64, count: i32) -> Vec<BucketSpec> {
    let mut specs = Vec::with_capacity(count as usize);
    for offset in -(count - 1)..=0 {
        let start_ms = localtime::at_local(now_ms, offset, 0, 0);
        let end_ms = localtime::at_local(now_ms, offset + 1, 0, 0);
        specs.push(BucketSpec {
            key: day_key(start_ms),
            label: day_label(start_ms),
            start_ms,
            end_ms,
        });
    }
    specs
}

fn monthly_specs(first_ts: u64, now_ms: u64) -> Vec<BucketSpec> {
    let start_l = localtime::local(first_ts);
    let end_l = localtime::local(now_ms);
    let mut specs = Vec::new();
    let mut y = start_l.year;
    let mut m = start_l.month; // 0..11
    let mut guard = 0;
    while (y < end_l.year || (y == end_l.year && m <= end_l.month)) && guard < 120 {
        guard += 1;
        // Walk from day 1 of (y, m) to day 1 of next month using rough day offset around first_ts/now_ms
        let start_ms = month_start_ms(y, m, now_ms);
        let (ny, nm) = if m == 11 { (y + 1, 0) } else { (y, m + 1) };
        let end_ms = month_start_ms(ny, nm, now_ms);
        specs.push(BucketSpec {
            key: format!("{:04}-{:02}", y, m + 1),
            label: format!("{:04}/{:02}", y, m + 1),
            start_ms,
            end_ms,
        });
        y = ny;
        m = nm;
    }
    specs
}

fn month_start_ms(year: i32, month0: u32, ref_ms: u64) -> u64 {
    let rl = localtime::local(ref_ms);
    let approx_days = (year - rl.year) * 365 + (month0 as i32 - rl.month as i32) * 30 - (rl.day as i32 - 1);
    let mut cur = localtime::at_local(ref_ms, approx_days, 0, 0);
    // Converge to exact local (year, month0, day=1) in a few steps
    for _ in 0..8 {
        let l = localtime::local(cur);
        if l.year == year && l.month == month0 && l.day == 1 {
            return cur;
        }
        let target_ord = year * 12 + month0 as i32;
        let cur_ord = l.year * 12 + l.month as i32;
        let delta = if cur_ord < target_ord {
            32 - l.day as i32
        } else if cur_ord > target_ord {
            -(l.day as i32)
        } else {
            1 - l.day as i32
        };
        cur = localtime::at_local(cur, delta, 0, 0);
    }
    cur
}

pub fn query_window(
    period: Period,
    now_ms: u64,
    earliest_ts: Option<u64>,
) -> (u64, u64) {
    let today_start = localtime::day_start(now_ms);
    let tomorrow_start = localtime::at_local(now_ms, 1, 0, 0);
    match period {
        Period::Today => (localtime::at_local(now_ms, -1, 0, 0), tomorrow_start),
        Period::Days7 => (localtime::at_local(now_ms, -13, 0, 0), tomorrow_start),
        Period::Days30 => (localtime::at_local(now_ms, -59, 0, 0), tomorrow_start),
        Period::Month => {
            let days_elapsed = localtime::local(now_ms).day.max(1) as i32;
            (localtime::at_local(now_ms, -(days_elapsed * 2 - 1), 0, 0), tomorrow_start)
        }
        Period::All => {
            let from = earliest_ts.map(localtime::day_start).unwrap_or(today_start);
            (from, tomorrow_start)
        }
    }
}

pub fn aggregate(
    records: &[StoredRecord],
    pricing: &PricingTable,
    agent_labels: &HashMap<String, String>,
    period: Period,
    agent_filter: Option<&str>,
    now_ms: u64,
) -> Value {
    let (granularity, from_ms, to_ms, prev_range, specs) = build_buckets(period, now_ms, records, agent_filter);
    let mut buckets: Vec<BucketAcc> = (0..specs.len()).map(|_| BucketAcc::default()).collect();
    let mut by_agent: HashMap<String, AgentAcc> = HashMap::new();
    let mut by_model: HashMap<(String, String), ModelAcc> = HashMap::new();
    let mut total_tokens = TokenBreakdown::default();
    let mut total_cost = 0.0;
    let mut reported_cost = 0.0;
    let mut estimated_cost = 0.0;
    let mut external_cost = 0.0;
    let mut external_tokens: u64 = 0;
    let mut external_turns: u64 = 0;
    let mut total_turns: u64 = 0;
    let mut unpriced_models: HashSet<String> = HashSet::new();

    let mut prev_cost = 0.0;
    let mut prev_tokens: u64 = 0;
    let mut prev_turns: u64 = 0;

    for rec in records {
        if let Some(af) = agent_filter {
            if rec.agent != af {
                continue;
            }
        }
        let in_current = rec.ts >= from_ms && rec.ts < to_ms;
        let in_prev = prev_range.is_some_and(|(pf, pt)| rec.ts >= pf && rec.ts < pt);
        if !in_current && !in_prev {
            continue;
        }

        let priced = pricing.price_turn(&rec.models, rec.reported_cost_usd);
        let mut rec_tokens = TokenBreakdown::default();
        for m in &rec.models {
            rec_tokens.add_assign(&m.tokens);
        }

        if in_prev {
            prev_cost += priced.total_cost_usd;
            prev_tokens = prev_tokens.saturating_add(rec_tokens.effective_total_tokens());
            prev_turns += 1;
            continue;
        }

        // Current period
        total_turns += 1;
        total_tokens.add_assign(&rec_tokens);
        total_cost += priced.total_cost_usd;
        if rec.is_external {
            external_cost += priced.total_cost_usd;
            external_tokens = external_tokens.saturating_add(rec_tokens.effective_total_tokens());
            external_turns += 1;
        }
        match priced.source {
            CostSource::Reported => reported_cost += priced.total_cost_usd,
            CostSource::Estimated => estimated_cost += priced.total_cost_usd,
            CostSource::Unpriced => {}
        }

        // Bucket assignment
        if let Some(idx) = specs.iter().position(|b| rec.ts >= b.start_ms && rec.ts < b.end_ms) {
            let b = &mut buckets[idx];
            b.cost_usd += priced.total_cost_usd;
            b.tokens.add_assign(&rec_tokens);
            b.turns += 1;
            *b.by_agent.entry(rec.agent.clone()).or_insert(0.0) += priced.total_cost_usd;
        }

        // Per-agent accumulation
        let ag = by_agent.entry(rec.agent.clone()).or_default();
        ag.cost_usd += priced.total_cost_usd;
        if rec.is_external {
            ag.external_cost_usd += priced.total_cost_usd;
            ag.external_tokens = ag.external_tokens.saturating_add(rec_tokens.effective_total_tokens());
            ag.external_turns += 1;
        }
        match priced.source {
            CostSource::Reported => ag.reported_cost_usd += priced.total_cost_usd,
            CostSource::Estimated => ag.estimated_cost_usd += priced.total_cost_usd,
            CostSource::Unpriced => {}
        }
        ag.tokens.add_assign(&rec_tokens);
        ag.turns += 1;

        // Per-model accumulation
        for (idx, m) in rec.models.iter().enumerate() {
            let (m_cost, m_src) = priced
                .per_model
                .get(idx)
                .map(|(_, c, s)| (*c, *s))
                .unwrap_or((0.0, CostSource::Unpriced));
            if m_src == CostSource::Unpriced {
                unpriced_models.insert(m.model.clone());
            }
            let key = (rec.agent.clone(), m.model.clone());
            let ma = by_model.entry(key).or_insert_with(|| ModelAcc {
                agent: rec.agent.clone(),
                model: m.model.clone(),
                ..Default::default()
            });
            ma.cost_usd += m_cost;
            ma.tokens.add_assign(&m.tokens);
            ma.turns += 1;
            if rec.is_external {
                ma.external_turns += 1;
            }
            match m_src {
                CostSource::Reported => ma.has_reported = true,
                CostSource::Estimated => ma.has_estimated = true,
                CostSource::Unpriced => ma.has_unpriced = true,
            }
        }
    }

    let bucket_vals: Vec<Value> = specs
        .into_iter()
        .zip(buckets)
        .map(|(s, b)| {
            let mut agent_map = Value::object();
            for (aid, c) in b.by_agent {
                agent_map.set(aid, round_usd(c));
            }
            obj! {
                "key" => s.key,
                "label" => s.label,
                "startMs" => s.start_ms,
                "endMs" => s.end_ms,
                "costUsd" => round_usd(b.cost_usd),
                "inputTokens" => b.tokens.input_tokens,
                "cachedReadTokens" => b.tokens.cached_read_tokens,
                "cachedWriteTokens" => b.tokens.cached_write_tokens,
                "outputTokens" => b.tokens.output_tokens,
                "thoughtTokens" => b.tokens.thought_tokens,
                "totalTokens" => b.tokens.effective_total_tokens(),
                "turns" => b.turns,
                "byAgent" => agent_map,
            }
        })
        .collect();

    let mut agent_list: Vec<(String, AgentAcc)> = by_agent.into_iter().collect();
    agent_list.sort_by(|a, b| b.1.cost_usd.total_cmp(&a.1.cost_usd).then_with(|| a.0.cmp(&b.0)));
    let agent_vals: Vec<Value> = agent_list
        .into_iter()
        .map(|(aid, a)| {
            let label = agent_labels.get(&aid).cloned().unwrap_or_else(|| aid.clone());
            obj! {
                "agent" => aid,
                "label" => label,
                "costUsd" => round_usd(a.cost_usd),
                "reportedCostUsd" => round_usd(a.reported_cost_usd),
                "estimatedCostUsd" => round_usd(a.estimated_cost_usd),
                "externalCostUsd" => round_usd(a.external_cost_usd),
                "externalTokens" => a.external_tokens,
                "externalTurns" => a.external_turns,
                "turns" => a.turns,
                "inputTokens" => a.tokens.input_tokens,
                "cachedReadTokens" => a.tokens.cached_read_tokens,
                "cachedWriteTokens" => a.tokens.cached_write_tokens,
                "outputTokens" => a.tokens.output_tokens,
                "thoughtTokens" => a.tokens.thought_tokens,
                "totalTokens" => a.tokens.effective_total_tokens(),
            }
        })
        .collect();

    let mut model_list: Vec<ModelAcc> = by_model.into_values().collect();
    model_list.sort_by(|a, b| b.cost_usd.total_cmp(&a.cost_usd).then_with(|| b.tokens.effective_total_tokens().cmp(&a.tokens.effective_total_tokens())));
    let model_vals: Vec<Value> = model_list
        .into_iter()
        .map(|m| {
            let src = if m.has_reported && !m.has_estimated && !m.has_unpriced {
                "reported"
            } else if m.has_reported && m.has_estimated {
                "mixed"
            } else if m.has_estimated {
                "estimated"
            } else {
                "unpriced"
            };
            obj! {
                "model" => m.model,
                "agent" => m.agent,
                "costUsd" => round_usd(m.cost_usd),
                "costSource" => src,
                "turns" => m.turns,
                "externalTurns" => m.external_turns,
                "inputTokens" => m.tokens.input_tokens,
                "cachedReadTokens" => m.tokens.cached_read_tokens,
                "cachedWriteTokens" => m.tokens.cached_write_tokens,
                "outputTokens" => m.tokens.output_tokens,
                "thoughtTokens" => m.tokens.thought_tokens,
                "totalTokens" => m.tokens.effective_total_tokens(),
            }
        })
        .collect();

    let mut unpriced_list: Vec<String> = unpriced_models.into_iter().collect();
    unpriced_list.sort();

    let previous = prev_range.map(|_| {
        obj! {
            "costUsd" => round_usd(prev_cost),
            "totalTokens" => prev_tokens,
            "turns" => prev_turns,
        }
    }).unwrap_or(Value::Null);

    obj! {
        "period" => period.as_str(),
        "fromMs" => from_ms,
        "toMs" => to_ms,
        "timezone" => localtime::zone_name(),
        "granularity" => granularity,
        "generatedAt" => now_ms,
        "totals" => obj! {
            "turns" => total_turns,
            "costUsd" => round_usd(total_cost),
            "reportedCostUsd" => round_usd(reported_cost),
            "estimatedCostUsd" => round_usd(estimated_cost),
            "externalCostUsd" => round_usd(external_cost),
            "externalTokens" => external_tokens,
            "externalTurns" => external_turns,
            "inputTokens" => total_tokens.input_tokens,
            "cachedReadTokens" => total_tokens.cached_read_tokens,
            "cachedWriteTokens" => total_tokens.cached_write_tokens,
            "outputTokens" => total_tokens.output_tokens,
            "thoughtTokens" => total_tokens.thought_tokens,
            "totalTokens" => total_tokens.effective_total_tokens(),
            "unpricedModels" => unpriced_list,
        },
        "previous" => previous,
        "buckets" => bucket_vals,
        "byAgent" => agent_vals,
        "byModel" => model_vals,
    }
}
