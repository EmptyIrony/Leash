//! Agent quota, read only when the phone asks (bridge/quota); nothing runs on a timer.
//!  * QuotaPoller: Antigravity through the agy CLI's own statusLine hook (statusline.rs).
//!  * CodexQuotaPoller: Codex through one-shot `codex app-server --stdio` `account/rateLimits/read` (codex.rs).
//!  * FnQuotaPoller: a function that returns it normalized (the Claude host helper's "quota" command).

use crate::hub::{LogFn, QuotaApi};
use crate::json::Value;
use crate::protocol::{QuotaBucket, QuotaInfo, QuotaPool};
use crate::rt::{self, Deferred};
use std::sync::{Arc, Mutex};

mod codex;
mod statusline;
mod tail;
#[cfg(test)]
mod tests;

pub use codex::{normalize_codex_rate_limits, resolve_codex_bin, sanitize_codex_error, CodexQuotaPoller};
pub use statusline::{sink_main, QuotaPoller, SpawnFn, SpawnReq, Spawned};
pub use tail::tui_tail;

pub type QuotaResult = Result<Value, String>;

fn group_label(group: &str) -> String {
    match group {
        "gemini" => "Gemini".into(),
        "3p" => "Claude & GPT".into(),
        "gemini-argon-wtu" | "gemini-argon" => "Argon".into(),
        _ => {
            // .replace(/[-_]+/g, ' ').replace(/^./, c => c.toUpperCase())
            let mut spaced = String::new();
            let mut run = false;
            for c in group.chars() { if c == '-' || c == '_' { if !run { spaced.push(' '); } run = true; } else { spaced.push(c); run = false; } }
            let mut c = spaced.chars();
            match c.next() { Some(f) if f != '\n' => f.to_uppercase().chain(c).collect(), _ => spaced }
        }
    }
}

fn window_of(id: &str) -> (String, String) {
    for w in ["5h", "weekly", "daily", "monthly"] {
        if id.len() > w.len() && id[id.len() - w.len()..].eq_ignore_ascii_case(w) && id.as_bytes()[id.len() - w.len() - 1] == b'-' {
            return (id[..id.len() - w.len() - 1].to_string(), w.to_string());
        }
    }
    (id.to_string(), "other".into())
}

/// statusLine "quota" map -> {planTier, pools: [{id, label, buckets: [{id, window, remainingFraction, remainingAmount, resetTime}]}], fetchedAt}
pub fn normalize_quota(status: &Value) -> Option<Value> {
    let q = status.get("quota");
    if !q.is_object() { return None; }
    let mut pools: Vec<(String, Value)> = vec![];
    for (id, b) in q.as_object().unwrap().iter() {
        if !b.truthy() || b.get("disabled").truthy() { continue; }
        let (group, window) = window_of(id);
        let frac = b.get("remaining_fraction").as_f64().map(|f| Value::from(f.clamp(0.0, 1.0))).unwrap_or(Value::Null);
        let nul = |v: &Value| v.clone();
        let bucket = obj! { "id" => id.as_str(), "window" => window.as_str(), "remainingFraction" => frac, "remainingAmount" => nul(b.get("remaining_amount")), "resetTime" => nul(b.get("reset_time")) };
        match pools.iter_mut().find(|(g, _)| *g == group) {
            Some((_, p)) => p.get_mut("buckets").and_then(Value::as_array_mut).unwrap().push(bucket),
            None => { let p = obj! { "id" => group.as_str(), "label" => group_label(&group), "buckets" => arr![bucket] }; pools.push((group, p)); }
        }
    }
    let order = |w: &str| ["5h", "daily", "weekly", "monthly", "other"].iter().position(|x| *x == w).unwrap_or(4);
    let rank = |id: &str| match id { "gemini" => 0, "3p" => 1, _ => 2 };
    let mut list: Vec<Value> = pools.into_iter().map(|(_, mut p)| {
        let b = p.get_mut("buckets").and_then(Value::as_array_mut).unwrap();
        b.sort_by_key(|x| order(x.get("window").str_or_empty()));
        p
    }).collect();
    list.sort_by(|a, b| { let (x, y) = (a.get("id").str_or_empty(), b.get("id").str_or_empty()); rank(x).cmp(&rank(y)).then_with(|| crate::text::locale_cmp(x, y)) });
    let tier = status.get("plan_tier");
    Some(obj! { "planTier" => tier.clone(), "pools" => list, "fetchedAt" => rt::now_ms() })
}

/// Types a poller's reading (`normalize_quota`'s shape, or the Claude helper's): loose on purpose, as the agents'
/// own feeds change under us. A pool or bucket without an id is dropped, a label defaults to the id, a window to
/// `other`; `resetTime` (ISO 8601) becomes `resetMs`. None unless there is a `pools` list.
/// `countsInSummary` and `baselineCapUsd` are the bridge's own: `usage::budget::live_quota` sets them.
pub fn read_feed(feed: &Value) -> Option<QuotaInfo> {
    let pools = feed.get("pools").as_array()?;
    let pools = pools.iter().filter_map(|p| {
        let id = p.get("id").as_str()?;
        let buckets = p.get("buckets").items().iter().filter_map(|b| Some(QuotaBucket {
            id: b.get("id").as_str()?.to_string(),
            window: b.get("window").str_or("other").to_string(),
            remaining_fraction: b.get("remainingFraction").as_f64().filter(|f| f.is_finite()).map(|f| f.clamp(0.0, 1.0)),
            reset_ms: b.get("resetMs").as_u64().or_else(|| b.get("resetTime").as_str().and_then(crate::usage::budget::parse_iso_ms)),
            baseline_cap_usd: None,
        })).collect();
        Some(QuotaPool {
            id: id.to_string(),
            label: p.get("label").str_or(id).to_string(),
            model: p.get("model").as_str().filter(|m| !m.is_empty()).map(str::to_string),
            buckets,
            counts_in_summary: true,
        })
    }).collect();
    Some(QuotaInfo {
        plan_tier: feed.get("planTier").as_str().map(str::to_string),
        pools,
        fetched_at: feed.get("fetchedAt").as_u64().unwrap_or_else(rt::now_ms),
    })
}

/// What both pollers share: the latest reading, and one run at a time (concurrent callers wait for it).
struct Shared {
    latest: Mutex<Value>,
    error: Mutex<Option<String>>,
    inflight: Mutex<Option<Deferred<QuotaResult>>>,
    on_update: Mutex<Option<Arc<dyn Fn(Value) + Send + Sync>>>,
    log: LogFn,
}

impl Shared {
    fn new(log: LogFn) -> Self { Shared { latest: Mutex::new(Value::Null), error: Mutex::new(None), inflight: Mutex::new(None), on_update: Mutex::new(None), log } }

    fn refresh(&self, max_age_ms: u64, run: impl FnOnce() -> QuotaResult) -> QuotaResult {
        { let l = self.latest.lock().unwrap(); if !l.is_null() && rt::now_ms().saturating_sub(l.get("fetchedAt").as_f64().unwrap_or(0.0) as u64) < max_age_ms { return Ok(l.clone()); } }
        let d = {
            let mut g = self.inflight.lock().unwrap();
            if let Some(d) = g.clone() { drop(g); return d.wait(); }
            let d = Deferred::new(); *g = Some(d.clone()); d
        };
        let r = run();
        match &r {
            Ok(q) => { *self.latest.lock().unwrap() = q.clone(); *self.error.lock().unwrap() = None; let f = self.on_update.lock().unwrap().clone(); if let Some(f) = f { f(q.clone()); } }
            Err(e) => { *self.error.lock().unwrap() = Some(e.clone()); (self.log)(format!("quota: {}", e)); }
        }
        *self.inflight.lock().unwrap() = None;
        d.resolve(r.clone());
        r
    }
}

/// Quota from a function that returns it normalized.
pub struct FnQuotaPoller { fetch: Arc<dyn Fn() -> QuotaResult + Send + Sync>, s: Shared }

impl FnQuotaPoller {
    pub fn new(fetch: Arc<dyn Fn() -> QuotaResult + Send + Sync>, log: LogFn) -> Arc<Self> { Arc::new(FnQuotaPoller { fetch, s: Shared::new(log) }) }
    pub fn error(&self) -> Option<String> { self.s.error.lock().unwrap().clone() }
}

impl QuotaApi for FnQuotaPoller {
    fn latest(&self) -> Value { self.s.latest.lock().unwrap().clone() }
    fn refresh(&self, max_age_ms: u64) -> QuotaResult {
        self.s.refresh(max_age_ms, || {
            let mut q = (self.fetch)()?;
            if !q.get("pools").truthy() { return Err("no quota".into()); }
            if q.get("fetchedAt").is_null() { q.set("fetchedAt", rt::now_ms()); }
            Ok(q)
        })
    }
    fn set_on_update(&self, f: Box<dyn Fn(Value) + Send + Sync>) { *self.s.on_update.lock().unwrap() = Some(Arc::from(f)); }
}
