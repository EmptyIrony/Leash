//! Quota window spend aggregation, dynamic USD capacity estimation, and persistent
//! user/observed calibration (`~/.leash/quota-budgets.json`).
//!
//! For every configured harness and quota window (5-hour, weekly, daily, monthly):
//! - Computes exact API-equivalent USD, tokens, and turns recorded in SQLite during
//!   that window's own active interval (`[resetTime - windowDuration, now]`, or rolling
//!   `[now - windowDuration, now]` when no live `resetTime` is present).
//! - Derives the implied 100% USD capacity (`windowSpendUsd / usedFraction`) whenever
//!   meaningful quota and ledger spend coexist, persists an EMA of observed capacities
//!   so Auto estimates survive window resets, and honors explicit user overrides that
//!   can be adjusted dynamically from macOS or iOS.

use super::extract::TokenBreakdown;
use super::pricing::PricingTable;
use super::StoredRecord;
use crate::json::{self, Value};
use std::collections::HashMap;

const HOUR_MS: u64 = 3_600_000;
const DAY_MS: u64 = 86_400_000;
pub const WINDOW_5H_MS: u64 = 5 * HOUR_MS;
pub const WINDOW_DAILY_MS: u64 = DAY_MS;
pub const WINDOW_WEEKLY_MS: u64 = 7 * DAY_MS;
pub const WINDOW_MONTHLY_MS: u64 = 30 * DAY_MS;

/// Minimum used quota fraction & recorded spend before deriving an implied capacity.
const MIN_IMPLIED_USED_FRAC: f64 = 0.04;
const MIN_IMPLIED_SPEND_USD: f64 = 0.01;
/// Stricter thresholds before persisting a learned observation into the EMA.
const MIN_LEARN_USED_FRAC: f64 = 0.08;
const MIN_LEARN_SPEND_USD: f64 = 0.05;
const MAX_REASONABLE_CAP_USD: f64 = 100_000.0;

#[derive(Clone, Debug, PartialEq)]
pub struct BudgetOverride {
    pub usd: f64,
    pub updated_at: u64,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ObservedCap {
    pub usd: f64,
    pub samples: u32,
    pub updated_at: u64,
    /// Reset timestamp (ms) of the window when this observation was last folded in,
    /// so repeated polls inside the same window update smoothly without double-counting.
    pub last_reset_ms: Option<u64>,
}

#[derive(Clone, Debug, Default)]
pub struct QuotaBudgetState {
    pub overrides: HashMap<String, BudgetOverride>,
    pub observed: HashMap<String, ObservedCap>,
}

impl QuotaBudgetState {
    pub fn load(path: Option<&str>) -> Self {
        let Some(p) = path else { return Self::default() };
        let Ok(raw) = std::fs::read_to_string(p) else { return Self::default() };
        let Ok(v) = json::parse(&raw) else { return Self::default() };
        Self::from_json(&v)
    }

    pub fn from_json(v: &Value) -> Self {
        let mut overrides = HashMap::new();
        if let Some(obj) = v.get("overrides").as_object() {
            for (k, entry) in obj.iter() {
                if let Some(usd) = entry.get("usd").as_f64().filter(|n| n.is_finite() && *n > 0.0 && *n <= MAX_REASONABLE_CAP_USD) {
                    let updated_at = entry.get("updatedAt").as_u64().unwrap_or(0);
                    overrides.insert(k.clone(), BudgetOverride { usd, updated_at });
                }
            }
        }
        let mut observed = HashMap::new();
        if let Some(obj) = v.get("observed").as_object() {
            for (k, entry) in obj.iter() {
                if let Some(usd) = entry.get("usd").as_f64().filter(|n| n.is_finite() && *n > 0.0 && *n <= MAX_REASONABLE_CAP_USD) {
                    let samples = entry.get("samples").as_u64().unwrap_or(1).min(u32::MAX as u64) as u32;
                    let updated_at = entry.get("updatedAt").as_u64().unwrap_or(0);
                    let last_reset_ms = entry.get("lastResetMs").as_u64();
                    observed.insert(k.clone(), ObservedCap { usd, samples, updated_at, last_reset_ms });
                }
            }
        }
        QuotaBudgetState { overrides, observed }
    }

    pub fn to_json(&self) -> Value {
        let mut ov = Value::object();
        let mut ov_keys: Vec<&String> = self.overrides.keys().collect();
        ov_keys.sort();
        for k in ov_keys {
            let e = &self.overrides[k];
            ov.set(k.as_str(), obj! {
                "usd" => round_usd2(e.usd),
                "updatedAt" => e.updated_at,
            });
        }
        let mut ob = Value::object();
        let mut ob_keys: Vec<&String> = self.observed.keys().collect();
        ob_keys.sort();
        for k in ob_keys {
            let e = &self.observed[k];
            let mut item = obj! {
                "usd" => round_usd2(e.usd),
                "samples" => e.samples as u64,
                "updatedAt" => e.updated_at,
            };
            if let Some(r) = e.last_reset_ms {
                item.set("lastResetMs", r);
            }
            ob.set(k.as_str(), item);
        }
        obj! {
            "version" => 1u64,
            "overrides" => ov,
            "observed" => ob,
        }
    }

    pub fn save(&self, path: Option<&str>) -> Result<(), String> {
        let Some(p) = path else { return Ok(()) };
        let content = self.to_json().to_json_pretty();
        let tmp = format!("{}.tmp", p);
        std::fs::write(&tmp, &content).map_err(|e| format!("write {}: {}", tmp, e))?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = std::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(0o600));
        }
        if std::fs::rename(&tmp, p).is_err() {
            std::fs::write(p, &content).map_err(|e| format!("write {}: {}", p, e))?;
            let _ = std::fs::remove_file(&tmp);
        }
        Ok(())
    }

    pub fn set_custom(&mut self, key: &str, usd: f64, now_ms: u64) -> Result<(), String> {
        let k = key.trim();
        if k.is_empty() || k.len() > 128 {
            return Err("invalid budget key".into());
        }
        if !usd.is_finite() || usd <= 0.0 || usd > MAX_REASONABLE_CAP_USD {
            return Err("usd must be a positive finite number".into());
        }
        self.overrides.insert(k.to_string(), BudgetOverride { usd, updated_at: now_ms });
        Ok(())
    }

    pub fn set_auto(&mut self, key: &str) {
        self.overrides.remove(key.trim());
    }

    /// Record a live implied capacity into the persisted EMA. Returns true if state changed meaningfully.
    pub fn record_observation(&mut self, key: &str, implied_usd: f64, reset_ms: Option<u64>, now_ms: u64) -> bool {
        if !implied_usd.is_finite() || implied_usd < 0.25 || implied_usd > MAX_REASONABLE_CAP_USD {
            return false;
        }
        match self.observed.get_mut(key) {
            Some(prev) => {
                let same_window = reset_ms.is_some() && prev.last_reset_ms == reset_ms;
                let next_usd = if same_window {
                    // Within the same active window, refine toward the latest higher-signal reading.
                    if prev.samples <= 1 {
                        implied_usd
                    } else {
                        prev.usd * 0.55 + implied_usd * 0.45
                    }
                } else {
                    // New window completed/active: EMA across windows.
                    prev.samples = prev.samples.saturating_add(1);
                    prev.last_reset_ms = reset_ms;
                    prev.usd * 0.65 + implied_usd * 0.35
                };
                let delta = (next_usd - prev.usd).abs();
                let changed = !same_window || delta >= (prev.usd * 0.03).max(0.10);
                if changed {
                    prev.usd = next_usd;
                    prev.updated_at = now_ms;
                }
                changed
            }
            None => {
                self.observed.insert(
                    key.to_string(),
                    ObservedCap { usd: implied_usd, samples: 1, updated_at: now_ms, last_reset_ms: reset_ms },
                );
                true
            }
        }
    }
}

pub fn budget_key(agent: &str, pool_id: &str, window: &str) -> String {
    format!("{}:{}:{}", agent, pool_id, window)
}

pub fn window_duration_ms(window: &str) -> u64 {
    match window {
        "5h" => WINDOW_5H_MS,
        "daily" => WINDOW_DAILY_MS,
        "weekly" => WINDOW_WEEKLY_MS,
        "monthly" => WINDOW_MONTHLY_MS,
        _ => WINDOW_5H_MS,
    }
}

/// Sensible editable baseline USD equivalent for each harness/pool/window when neither
/// a user override nor an observed calibration is available yet.
pub fn baseline_cap_usd(agent: &str, pool_id: &str, window: &str, plan_tier: Option<&str>) -> f64 {
    let tier = plan_tier.unwrap_or("").to_lowercase();
    let is_high_tier = tier.contains("20x") || tier.contains("ultra") || tier.contains("enterprise");
    match (agent, pool_id, window) {
        ("claude", _, "5h") => if is_high_tier { 40.0 } else { 20.0 },
        ("claude", _, "weekly") => if is_high_tier { 300.0 } else { 150.0 },
        ("claude", _, "daily") => if is_high_tier { 80.0 } else { 40.0 },
        ("claude", _, "monthly") => if is_high_tier { 1200.0 } else { 600.0 },

        ("agy", p, "5h") if p.starts_with("3p") => if is_high_tier { 25.0 } else { 15.0 },
        ("agy", p, "weekly") if p.starts_with("3p") => if is_high_tier { 180.0 } else { 100.0 },
        ("agy", _, "5h") => if is_high_tier { 30.0 } else { 20.0 },
        ("agy", _, "weekly") => if is_high_tier { 220.0 } else { 140.0 },
        ("agy", _, "daily") => if is_high_tier { 60.0 } else { 40.0 },
        ("agy", _, "monthly") => if is_high_tier { 800.0 } else { 500.0 },

        ("codex", _, "5h") => 15.0,
        ("codex", _, "weekly") => 100.0,
        ("codex", _, "daily") => 30.0,
        ("codex", _, "monthly") => 400.0,

        (_, _, "5h") => 20.0,
        (_, _, "daily") => 40.0,
        (_, _, "weekly") => 140.0,
        (_, _, "monthly") => 500.0,
        _ => 20.0,
    }
}

/// The windows the quota runway forecasts (and the bridge prices a baseline for).
pub fn is_forecast_window(window: &str) -> bool {
    matches!(window, "5h" | "weekly" | "daily" | "monthly")
}

/// Whether a pool's windows count towards the cross-harness runway summary: Claude's model-scoped
/// sub-pools (e.g. Fable) are already inside the general "claude" pool, so they are left out when it is forecast.
pub fn counts_in_summary(agent: &str, pool_id: &str, pools: &[Value]) -> bool {
    if agent != "claude" || pool_id == "claude" {
        return true;
    }
    !pools.iter().any(|p| {
        p.get("id").as_str() == Some("claude") && p.get("buckets").items().iter().any(|b| is_forecast_window(b.get("window").str_or_empty()))
    })
}

/// The live quota reading as the apps get it: each forecast-window bucket carries its `baselineCapUsd`
/// and each pool says whether it `countsInSummary`, so no client keeps its own cap table.
pub fn decorate_live_quota(agent: &str, quota: &Value) -> Value {
    if !quota.get("pools").is_array() {
        return quota.clone();
    }
    let mut out = quota.clone();
    let plan_tier = quota.get("planTier").as_str();
    let pools = quota.get("pools").items();
    let decorated: Vec<Value> = pools
        .iter()
        .map(|p| {
            let mut pool = p.clone();
            let pool_id = p.get("id").str_or(agent);
            let buckets: Vec<Value> = p
                .get("buckets")
                .items()
                .iter()
                .map(|b| {
                    let mut bucket = b.clone();
                    let window = b.get("window").str_or_empty();
                    if is_forecast_window(window) {
                        bucket.set("baselineCapUsd", round_usd2(baseline_cap_usd(agent, pool_id, window, plan_tier)));
                    }
                    bucket
                })
                .collect();
            pool.set("buckets", buckets);
            pool.set("countsInSummary", counts_in_summary(agent, pool_id, pools));
            pool
        })
        .collect();
    out.set("pools", decorated);
    out
}

/// Match a usage model entry to a quota pool (mirrors `QuotaInfo.pool(forModel:)` / `limiting(forModel:agent:)`).
pub fn model_belongs_to_pool(agent: &str, pool_id: &str, pool_model: Option<&str>, model: &str) -> bool {
    let m = model.to_lowercase();
    match agent {
        "agy" => {
            let is_3p = m.contains("claude") || m.contains("gpt") || m.contains("oss");
            let is_argon = m.contains("argon");
            if pool_id == "3p" || pool_id.starts_with("3p") {
                is_3p
            } else if pool_id.contains("argon") {
                is_argon
            } else if pool_id == "gemini" {
                !is_3p && !is_argon
            } else {
                true
            }
        }
        "claude" => {
            if let Some(pm) = pool_model.filter(|s| !s.is_empty()) {
                m.contains(&pm.to_lowercase())
            } else {
                true
            }
        }
        _ => true,
    }
}

/// Parse an RFC 3339 / ISO-8601 timestamp (`2026-12-15T10:30:00Z`, with optional fractional
/// seconds and `±HH:MM` timezone offset) into Unix epoch milliseconds.
pub fn parse_iso_ms(s: &str) -> Option<u64> {
    let b = s.trim().as_bytes();
    if b.len() < 20 || b[4] != b'-' || b[7] != b'-' || (b[10] != b'T' && b[10] != b't' && b[10] != b' ') || b[13] != b':' || b[16] != b':' {
        return None;
    }
    let year: i64 = std::str::from_utf8(&b[0..4]).ok()?.parse().ok()?;
    let month: u32 = std::str::from_utf8(&b[5..7]).ok()?.parse().ok()?;
    let day: u32 = std::str::from_utf8(&b[8..10]).ok()?.parse().ok()?;
    let hour: u32 = std::str::from_utf8(&b[11..13]).ok()?.parse().ok()?;
    let min: u32 = std::str::from_utf8(&b[14..16]).ok()?.parse().ok()?;
    let sec: u32 = std::str::from_utf8(&b[17..19]).ok()?.parse().ok()?;
    if !(1..=12).contains(&month) || !(1..=31).contains(&day) || hour > 23 || min > 59 || sec > 60 {
        return None;
    }

    let mut idx = 19;
    let mut frac_ms: i64 = 0;
    if idx < b.len() && b[idx] == b'.' {
        idx += 1;
        let start = idx;
        while idx < b.len() && b[idx].is_ascii_digit() {
            idx += 1;
        }
        let digits = std::str::from_utf8(&b[start..idx]).ok()?;
        let mut mul = 100i64;
        for ch in digits.bytes().take(3) {
            frac_ms += ((ch - b'0') as i64) * mul;
            mul /= 10;
        }
    }

    let tz_offset_secs: i64 = if idx < b.len() && (b[idx] == b'Z' || b[idx] == b'z') {
        0
    } else if idx + 5 < b.len() && (b[idx] == b'+' || b[idx] == b'-') && b[idx + 3] == b':' {
        let sign = if b[idx] == b'+' { 1i64 } else { -1i64 };
        let th: i64 = std::str::from_utf8(&b[idx + 1..idx + 3]).ok()?.parse().ok()?;
        let tm: i64 = std::str::from_utf8(&b[idx + 4..idx + 6]).ok()?.parse().ok()?;
        sign * (th * 3600 + tm * 60)
    } else {
        return None;
    };

    let days = days_from_civil(year, month, day);
    let secs = days * 86_400 + (hour as i64) * 3600 + (min as i64) * 60 + (sec as i64) - tz_offset_secs;
    let total_ms = secs * 1000 + frac_ms;
    (total_ms >= 0).then_some(total_ms as u64)
}

/// Howard Hinnant's civil-to-days algorithm (days since 1970-01-01).
fn days_from_civil(year: i64, month: u32, day: u32) -> i64 {
    let y = year - if month <= 2 { 1 } else { 0 };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = (y - era * 400) as u64; // [0, 399]
    let m = month as u64;
    let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + (day as u64) - 1; // [0, 365]
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy; // [0, 146096]
    era * 146_097 + (doe as i64) - 719_468
}

fn round_usd(v: f64) -> f64 {
    (v * 1_000_000.0).round() / 1_000_000.0
}

fn round_usd2(v: f64) -> f64 {
    (v * 100.0).round() / 100.0
}

#[derive(Clone, Debug)]
pub struct AgentQuotaInput {
    pub id: String,
    pub label: String,
    pub quota: Value,
}

#[derive(Default)]
struct WindowStats {
    spend_usd: f64,
    tokens: u64,
    turns: u64,
    earliest_ts: Option<u64>,
}

fn sum_pool_window(
    records: &[StoredRecord],
    pricing: &PricingTable,
    agent: &str,
    pool_id: &str,
    pool_model: Option<&str>,
    from_ms: u64,
    to_ms: u64,
) -> WindowStats {
    let mut stats = WindowStats::default();
    for rec in records {
        if rec.agent != agent || rec.ts < from_ms || rec.ts > to_ms {
            continue;
        }
        let priced = pricing.price_turn(&rec.models, rec.reported_cost_usd);
        let mut matched_turn = false;
        let mut rec_tokens = TokenBreakdown::default();
        for (idx, m) in rec.models.iter().enumerate() {
            if !model_belongs_to_pool(agent, pool_id, pool_model, &m.model) {
                continue;
            }
            matched_turn = true;
            if let Some((_, c, _)) = priced.per_model.get(idx) {
                stats.spend_usd += *c;
            }
            rec_tokens.add_assign(&m.tokens);
        }
        if matched_turn {
            stats.tokens = stats.tokens.saturating_add(rec_tokens.effective_total_tokens());
            stats.turns += 1;
            stats.earliest_ts = Some(stats.earliest_ts.map_or(rec.ts, |prev| prev.min(rec.ts)));
        }
    }
    stats
}

/// Earliest SQLite timestamp needed to cover all active quota windows (at least 7 days back, up to 31 days for monthly).
pub fn required_lookback_ms(agents: &[AgentQuotaInput], now_ms: u64) -> u64 {
    let mut earliest = now_ms.saturating_sub(WINDOW_WEEKLY_MS);
    for a in agents {
        for p in a.quota.get("pools").items() {
            for b in p.get("buckets").items() {
                let w = b.get("window").str_or("5h");
                let dur = window_duration_ms(w);
                let start = b
                    .get("resetTime")
                    .as_str()
                    .and_then(parse_iso_ms)
                    .map(|r| r.saturating_sub(dur))
                    .unwrap_or_else(|| now_ms.saturating_sub(dur));
                if start < earliest {
                    earliest = start;
                }
            }
        }
    }
    earliest
}

/// Build the `quotaWindows` payload array for `bridge/usage`.
/// Returns `(json_array, observed_state_changed)` so the caller can persist any newly learned EMA.
pub fn build_quota_windows(
    agents: &[AgentQuotaInput],
    records: &[StoredRecord],
    pricing: &PricingTable,
    state: &mut QuotaBudgetState,
    agent_filter: Option<&str>,
    now_ms: u64,
) -> (Vec<Value>, bool) {
    let mut out = Vec::new();
    let mut dirty = false;

    for ag in agents {
        if let Some(af) = agent_filter {
            if ag.id != af {
                continue;
            }
        }
        let plan_tier = ag.quota.get("planTier").as_str();
        let pools = ag.quota.get("pools").items();

        if !pools.is_empty() {
            for p in pools {
                let pool_id = p.get("id").str_or(ag.id.as_str());
                let pool_label = p.get("label").str_or(ag.label.as_str());
                let pool_model = p.get("model").as_str();
                let in_summary = counts_in_summary(&ag.id, pool_id, pools);
                for b in p.get("buckets").items() {
                    let window = b.get("window").str_or("other");
                    if !is_forecast_window(window) {
                        continue;
                    }
                    let dur_ms = window_duration_ms(window);
                    let remaining_frac = b.get("remainingFraction").as_f64().map(|f| f.clamp(0.0, 1.0));
                    let reset_iso = b.get("resetTime").as_str();
                    let reset_ms = reset_iso.and_then(parse_iso_ms);
                    let window_start_ms = reset_ms
                        .map(|r| r.saturating_sub(dur_ms))
                        .unwrap_or_else(|| now_ms.saturating_sub(dur_ms));
                    let stats = sum_pool_window(
                        records,
                        pricing,
                        &ag.id,
                        pool_id,
                        pool_model,
                        window_start_ms,
                        now_ms,
                    );
                    let key = budget_key(&ag.id, pool_id, window);
                    let used_frac = remaining_frac.map(|r| (1.0 - r).clamp(0.0, 1.0));
                    let implied_usd = used_frac.and_then(|u| {
                        if u >= MIN_IMPLIED_USED_FRAC && stats.spend_usd >= MIN_IMPLIED_SPEND_USD {
                            let c = stats.spend_usd / u;
                            (c.is_finite() && c <= MAX_REASONABLE_CAP_USD).then_some(c)
                        } else {
                            None
                        }
                    });

                    if let (Some(u), Some(imp)) = (used_frac, implied_usd) {
                        if u >= MIN_LEARN_USED_FRAC && stats.spend_usd >= MIN_LEARN_SPEND_USD {
                            if state.record_observation(&key, imp, reset_ms, now_ms) {
                                dirty = true;
                            }
                        }
                    }

                    let baseline = baseline_cap_usd(&ag.id, pool_id, window, plan_tier);
                    let observed = state.observed.get(&key);
                    let custom = state.overrides.get(&key);

                    let (cap_usd, cap_source) = if let Some(ov) = custom {
                        (ov.usd, "custom")
                    } else if let Some(imp) = implied_usd {
                        (imp, "observed")
                    } else if let Some(ob) = observed {
                        (ob.usd, "observed")
                    } else {
                        (baseline, "baseline")
                    };

                    let mut item = obj! {
                        "key" => key.as_str(),
                        "agent" => ag.id.as_str(),
                        "agentLabel" => ag.label.as_str(),
                        "poolId" => pool_id,
                        "poolLabel" => pool_label,
                        "window" => window,
                        "windowDurationMs" => dur_ms,
                        "windowStartMs" => window_start_ms,
                        "hasLiveQuota" => true,
                        "windowSpendUsd" => round_usd(stats.spend_usd),
                        "windowTokens" => stats.tokens,
                        "windowTurns" => stats.turns,
                        "estimatedCapUsd" => round_usd2(cap_usd),
                        "baselineCapUsd" => round_usd2(baseline),
                        "capSource" => cap_source,
                        "countsInSummary" => in_summary,
                    };
                    if let Some(pt) = plan_tier {
                        item.set("planTier", pt);
                    }
                    if let Some(pm) = pool_model {
                        item.set("poolModel", pm);
                    }
                    if let Some(rf) = remaining_frac {
                        item.set("remainingFraction", rf);
                    }
                    if let Some(rs) = reset_iso {
                        item.set("resetTime", rs);
                    }
                    if let Some(rm) = reset_ms {
                        item.set("resetMs", rm);
                    }
                    if let Some(imp) = implied_usd {
                        item.set("impliedCapUsd", round_usd2(imp));
                    }
                    if let Some(ob) = observed {
                        item.set("observedCapUsd", round_usd2(ob.usd));
                        item.set("observedSamples", ob.samples as u64);
                    }
                    if let Some(ov) = custom {
                        item.set("customCapUsd", round_usd2(ov.usd));
                    }
                    out.push(item);
                }
            }
        } else {
            // No live quota feed for this agent (e.g. Codex, or quota not fetched yet):
            // emit rolling 5h & weekly ledger windows so every harness has burn velocity & adjustable reference cap.
            for window in ["5h", "weekly"] {
                let dur_ms = window_duration_ms(window);
                let window_start_ms = now_ms.saturating_sub(dur_ms);
                let stats = sum_pool_window(
                    records,
                    pricing,
                    &ag.id,
                    &ag.id,
                    None,
                    window_start_ms,
                    now_ms,
                );
                let key = budget_key(&ag.id, &ag.id, window);
                let baseline = baseline_cap_usd(&ag.id, &ag.id, window, None);
                let custom = state.overrides.get(&key);
                let (cap_usd, cap_source) = if let Some(ov) = custom {
                    (ov.usd, "custom")
                } else {
                    (baseline, "baseline")
                };
                let mut item = obj! {
                    "key" => key.as_str(),
                    "agent" => ag.id.as_str(),
                    "agentLabel" => ag.label.as_str(),
                    "poolId" => ag.id.as_str(),
                    "poolLabel" => ag.label.as_str(),
                    "window" => window,
                    "windowDurationMs" => dur_ms,
                    "windowStartMs" => window_start_ms,
                    "hasLiveQuota" => false,
                    "windowSpendUsd" => round_usd(stats.spend_usd),
                    "windowTokens" => stats.tokens,
                    "windowTurns" => stats.turns,
                    "estimatedCapUsd" => round_usd2(cap_usd),
                    "baselineCapUsd" => round_usd2(baseline),
                    "capSource" => cap_source,
                    "countsInSummary" => true,
                };
                if let Some(ov) = custom {
                    item.set("customCapUsd", round_usd2(ov.usd));
                }
                if let Some(first) = stats.earliest_ts {
                    item.set("firstTurnMs", first);
                }
                out.push(item);
            }
        }
    }

    (out, dirty)
}
