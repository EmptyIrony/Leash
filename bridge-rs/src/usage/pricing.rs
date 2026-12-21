//! Model pricing table (USD per 1M tokens) and cost calculation.
//!
//! Lookup priority:
//! 1. User overrides (`~/.leash/pricing.json`)
//! 2. Exact match in synced remote pricing cache (`~/.leash/pricing-cache.json`, LiteLLM format)
//! 3. Built-in probe-calibrated & standard API table (`BUILTIN_PRICES`)
//! 4. Longest prefix match across remote cache and built-in table
//!
//! Granular billing:
//! - Splits Anthropic 5-minute (`1.25x`) vs 1-hour (`2.0x`) cache writes whenever present
//!   (e.g. Claude JSONL `cache_creation.ephemeral_5m_input_tokens` / `ephemeral_1h_input_tokens`).
//! - Applies long-context tiered pricing (`>200K` prompt tokens) ONLY when `is_single_call` is true
//!   (single API calls from JSONL), never falsely doubling aggregated multi-step ACP turns.

use super::extract::{ModelUsageEntry, TokenBreakdown};
use crate::json::{self, Value};
use std::collections::HashMap;

/// USD per 1,000,000 tokens.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ModelPrice {
    pub input: f64,
    pub output: f64,
    pub cache_read: f64,
    /// Fallback cache write rate when 5m/1h split is not reported.
    pub cache_write: f64,
    /// 5-minute ephemeral cache write rate (optional).
    pub cache_write_5m: Option<f64>,
    /// 1-hour ephemeral cache write rate (optional).
    pub cache_write_1h: Option<f64>,
    /// Prompt-token threshold above which long-context rates apply on single API calls (e.g. 200_000).
    pub long_context_threshold: Option<u64>,
    pub input_long: Option<f64>,
    pub output_long: Option<f64>,
    pub cache_read_long: Option<f64>,
    pub cache_write_5m_long: Option<f64>,
    pub cache_write_1h_long: Option<f64>,
}

impl ModelPrice {
    pub const fn new(input: f64, output: f64, cache_read: f64, cache_write: f64) -> Self {
        ModelPrice {
            input,
            output,
            cache_read,
            cache_write,
            cache_write_5m: None,
            cache_write_1h: None,
            long_context_threshold: None,
            input_long: None,
            output_long: None,
            cache_read_long: None,
            cache_write_5m_long: None,
            cache_write_1h_long: None,
        }
    }

    pub const fn with_cache_ttls(mut self, cw_5m: f64, cw_1h: f64) -> Self {
        self.cache_write_5m = Some(cw_5m);
        self.cache_write_1h = Some(cw_1h);
        self
    }

    pub const fn with_long_context(
        mut self,
        threshold: u64,
        input_long: f64,
        output_long: f64,
        cache_read_long: f64,
        cw_5m_long: f64,
        cw_1h_long: f64,
    ) -> Self {
        self.long_context_threshold = Some(threshold);
        self.input_long = Some(input_long);
        self.output_long = Some(output_long);
        self.cache_read_long = Some(cache_read_long);
        self.cache_write_5m_long = Some(cw_5m_long);
        self.cache_write_1h_long = Some(cw_1h_long);
        self
    }

    pub fn cost_usd(&self, t: &TokenBreakdown) -> f64 {
        let use_long = t.is_single_call
            && self
                .long_context_threshold
                .is_some_and(|th| th > 0 && t.prompt_tokens() > th);

        let in_rate = if use_long { self.input_long.unwrap_or(self.input) } else { self.input };
        let out_rate = if use_long { self.output_long.unwrap_or(self.output) } else { self.output };
        let cr_rate = if use_long { self.cache_read_long.unwrap_or(self.cache_read) } else { self.cache_read };

        let cw_5m_base = self.cache_write_5m.unwrap_or(self.cache_write);
        let cw_1h_base = self.cache_write_1h.unwrap_or(self.cache_write);
        let cw_5m_rate = if use_long { self.cache_write_5m_long.unwrap_or(cw_5m_base) } else { cw_5m_base };
        let cw_1h_rate = if use_long { self.cache_write_1h_long.unwrap_or(cw_1h_base) } else { cw_1h_base };
        let cw_default_rate = if use_long {
            if self.cache_write == cw_1h_base {
                cw_1h_rate
            } else {
                cw_5m_rate
            }
        } else {
            self.cache_write
        };

        let cw_cost = if t.cached_write_5m_tokens > 0 || t.cached_write_1h_tokens > 0 {
            let split = t.cached_write_5m_tokens.saturating_add(t.cached_write_1h_tokens);
            let unattributed = t.cached_write_tokens.saturating_sub(split);
            t.cached_write_5m_tokens as f64 * cw_5m_rate
                + t.cached_write_1h_tokens as f64 * cw_1h_rate
                + unattributed as f64 * cw_default_rate
        } else {
            t.cached_write_tokens as f64 * cw_default_rate
        };

        let billable_out = t.billable_output_tokens() as f64;
        (t.input_tokens as f64 * in_rate
            + t.cached_read_tokens as f64 * cr_rate
            + cw_cost
            + billable_out * out_rate)
            / 1_000_000.0
    }

    pub fn to_json(&self) -> Value {
        let mut o = obj! {
            "input" => self.input,
            "output" => self.output,
            "cacheRead" => self.cache_read,
            "cacheWrite" => self.cache_write,
        };
        if let Some(v) = self.cache_write_5m { o.set("cacheWrite5m", v); }
        if let Some(v) = self.cache_write_1h { o.set("cacheWrite1h", v); }
        if let Some(v) = self.long_context_threshold { o.set("longContextThreshold", v); }
        if let Some(v) = self.input_long { o.set("inputLong", v); }
        if let Some(v) = self.output_long { o.set("outputLong", v); }
        if let Some(v) = self.cache_read_long { o.set("cacheReadLong", v); }
        if let Some(v) = self.cache_write_5m_long { o.set("cacheWrite5mLong", v); }
        if let Some(v) = self.cache_write_1h_long { o.set("cacheWrite1hLong", v); }
        o
    }

    pub fn from_json(val: &Value) -> Option<Self> {
        let input = val.get("input").as_f64().filter(|n| n.is_finite() && *n >= 0.0)?;
        let output = val.get("output").as_f64().filter(|n| n.is_finite() && *n >= 0.0)?;
        let cache_read = val.get("cacheRead").as_f64().filter(|n| n.is_finite() && *n >= 0.0).unwrap_or(0.0);
        let cache_write = val.get("cacheWrite").as_f64().filter(|n| n.is_finite() && *n >= 0.0).unwrap_or(0.0);
        let opt_f = |k: &str| val.get(k).as_f64().filter(|n| n.is_finite() && *n >= 0.0);
        Some(ModelPrice {
            input,
            output,
            cache_read,
            cache_write,
            cache_write_5m: opt_f("cacheWrite5m"),
            cache_write_1h: opt_f("cacheWrite1h"),
            long_context_threshold: val.get("longContextThreshold").as_u64().filter(|n| *n > 0),
            input_long: opt_f("inputLong"),
            output_long: opt_f("outputLong"),
            cache_read_long: opt_f("cacheReadLong"),
            cache_write_5m_long: opt_f("cacheWrite5mLong"),
            cache_write_1h_long: opt_f("cacheWrite1hLong"),
        })
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CostSource {
    /// Exact USD reported directly by the agent/SDK on the wire (e.g. Claude Code `cost.amount` delta).
    Reported,
    /// Computed from per-model token breakdown via the pricing table.
    Estimated,
    /// One or more models were not found in the pricing table.
    Unpriced,
}

impl CostSource {
    pub fn as_str(&self) -> &'static str {
        match self {
            CostSource::Reported => "reported",
            CostSource::Estimated => "estimated",
            CostSource::Unpriced => "unpriced",
        }
    }
}

/// Normalize a raw model identifier for lookup:
/// - lowercase, trim whitespace
/// - strip provider prefix (`anthropic/`, `openai/`, `google/`, `models/`)
/// - strip Codex bracketed effort (`gpt-6.2-sol[ultra]` -> `gpt-6.2-sol`)
/// - strip trailing effort suffix (`gemini-4-neon-high` -> `gemini-4-neon`, `claude-opus-5-5-medium` -> `claude-opus-5-5`)
/// - strip trailing 8-digit snapshot date (`claude-haiku-4-5-20251001` -> `claude-haiku-4-5`)
/// - collapse spaces to `-` so human labels like `"Opus 5.5"` still normalize cleanly
pub fn normalize_model_key(raw: &str) -> String {
    let mut s = raw.trim().to_lowercase();
    for pfx in ["anthropic/", "openai/", "google/", "models/"] {
        if let Some(rest) = s.strip_prefix(pfx) {
            s = rest.to_string();
        }
    }
    if let Some(idx) = s.find('[') {
        s.truncate(idx);
    }
    // Strip parenthesized effort like "(High)" / "(medium)"
    if let Some(idx) = s.find('(') {
        if !s.starts_with("orchestrator") {
            s.truncate(idx);
        }
    }
    let mut s = s.trim().replace([' ', '_'], "-");
    while s.contains("--") {
        s = s.replace("--", "-");
    }
    // Strip trailing 8-digit date stamp (-YYYYMMDD)
    if s.len() > 9 {
        let bytes = s.as_bytes();
        if bytes[s.len() - 9] == b'-' && bytes[s.len() - 8..].iter().all(|b| b.is_ascii_digit()) {
            s.truncate(s.len() - 9);
        }
    }
    // Strip trailing effort suffixes (keep "-max" only if it isn't part of a model name)
    for suffix in ["-xhigh", "-high", "-medium", "-low", "-ultra", "-persistent"] {
        if let Some(rest) = s.strip_suffix(suffix) {
            if !rest.is_empty() {
                s = rest.to_string();
                break;
            }
        }
    }
    s
}

/// Built-in table ordered from most specific prefix to broader family fallback.
/// Claude 5.5/5.6 rates are calibrated against Claude Code SDK's wire `total_cost_usd`
/// and Anthropic/LiteLLM published rates:
/// - Opus 5.5 / 5.6: $4 in / $20 out / $0.20 cache read / $5 5m / $8 1h cache write (flat across 1M context).
/// - Sonnet 5.5 / 5.6: $2 in / $10 out / $0.10 cache read / $2.50 5m / $4 1h cache write (flat across 1M context).
/// - Fable 5.2 / Mythos 5.2 (advisor): $8 in / $40 out / $0.20 cache read / $10 5m / $16 1h cache write.
const CLAUDE_OPUS_5_5: ModelPrice = ModelPrice::new(4.00, 20.00, 0.20, 8.00)
    .with_cache_ttls(5.00, 8.00);
const CLAUDE_OPUS_5: ModelPrice = ModelPrice::new(5.00, 25.00, 0.50, 6.25)
    .with_cache_ttls(6.25, 10.00)
    .with_long_context(200_000, 10.00, 37.50, 1.00, 12.50, 20.00);
const CLAUDE_OPUS_4: ModelPrice = ModelPrice::new(15.00, 75.00, 1.50, 18.75)
    .with_cache_ttls(18.75, 30.00);
const CLAUDE_FABLE_5_2: ModelPrice = ModelPrice::new(8.00, 40.00, 0.20, 16.00)
    .with_cache_ttls(10.00, 16.00);
const CLAUDE_FABLE_5_1: ModelPrice = ModelPrice::new(10.00, 50.00, 0.25, 20.00)
    .with_cache_ttls(12.50, 20.00);
const CLAUDE_FABLE_5: ModelPrice = ModelPrice::new(10.00, 50.00, 1.00, 20.00)
    .with_cache_ttls(12.50, 20.00);
const CLAUDE_SONNET_5_5: ModelPrice = ModelPrice::new(2.00, 10.00, 0.10, 2.50)
    .with_cache_ttls(2.50, 4.00);
const CLAUDE_SONNET_5: ModelPrice = ModelPrice::new(2.00, 10.00, 0.20, 2.50)
    .with_cache_ttls(2.50, 4.00);
const CLAUDE_SONNET_4_PLUS: ModelPrice = ModelPrice::new(3.00, 15.00, 0.30, 3.75)
    .with_cache_ttls(3.75, 6.00)
    .with_long_context(200_000, 6.00, 22.50, 0.60, 7.50, 12.00);
const CLAUDE_HAIKU_5_5: ModelPrice = ModelPrice::new(0.10, 0.50, 0.01, 0.125)
    .with_cache_ttls(0.125, 0.20)
    .with_long_context(100_000, 0.50, 2.50, 0.05, 0.625, 1.00);
const CLAUDE_HAIKU_4_5: ModelPrice = ModelPrice::new(1.00, 5.00, 0.10, 1.25)
    .with_cache_ttls(1.25, 2.00);
const CLAUDE_HAIKU_3_5: ModelPrice = ModelPrice::new(0.80, 4.00, 0.08, 1.00)
    .with_cache_ttls(1.00, 1.60);

const GEMINI_4_NEON: ModelPrice = ModelPrice::new(3.00, 15.00, 0.15, 0.00);
const GEMINI_4_CARBON: ModelPrice = ModelPrice::new(4.00, 20.00, 0.20, 0.00);
const GEMINI_4_HYDROGEN: ModelPrice = ModelPrice::new(1.50, 7.50, 0.075, 0.00);
const GEMINI_PRO_2_00: ModelPrice = ModelPrice::new(2.00, 12.00, 0.20, 0.00)
    .with_long_context(200_000, 4.00, 18.00, 0.40, 0.00, 0.00);
const GEMINI_PRO_1_25: ModelPrice = ModelPrice::new(1.25, 10.00, 0.125, 0.00)
    .with_long_context(200_000, 2.50, 15.00, 0.25, 0.00, 0.00);

const GPT_6_2_ASTRA: ModelPrice = ModelPrice::new(8.00, 40.00, 0.40, 10.00)
    .with_cache_ttls(10.00, 10.00)
    .with_long_context(272_000, 16.00, 60.00, 0.80, 20.00, 20.00);
const GPT_6_ASTRA: ModelPrice = ModelPrice::new(10.00, 50.00, 1.00, 12.50)
    .with_cache_ttls(12.50, 12.50)
    .with_long_context(272_000, 20.00, 75.00, 2.00, 25.00, 25.00);
const GPT_6_1_SOL: ModelPrice = ModelPrice::new(2.00, 10.00, 0.10, 2.50)
    .with_cache_ttls(2.50, 2.50)
    .with_long_context(272_000, 4.00, 15.00, 0.20, 5.00, 5.00);
const GPT_6_SOL: ModelPrice = ModelPrice::new(2.00, 10.00, 0.20, 2.50)
    .with_cache_ttls(2.50, 2.50)
    .with_long_context(272_000, 4.00, 15.00, 0.40, 5.00, 5.00);
const GPT_6_1_TERRA: ModelPrice = ModelPrice::new(1.00, 5.00, 0.05, 1.25)
    .with_cache_ttls(1.25, 1.25)
    .with_long_context(272_000, 2.00, 7.50, 0.10, 2.50, 2.50);
const GPT_6_LUNA: ModelPrice = ModelPrice::new(0.10, 0.50, 0.01, 0.125)
    .with_cache_ttls(0.125, 0.125)
    .with_long_context(272_000, 0.20, 0.75, 0.02, 0.25, 0.25);

const BUILTIN_PRICES: &[(&str, ModelPrice)] = &[
    // --- Claude (Anthropic) ---
    ("claude-opus-5-6", CLAUDE_OPUS_5_5),
    ("claude-opus-5.6", CLAUDE_OPUS_5_5),
    ("opus-5.6", CLAUDE_OPUS_5_5),
    ("claude-opus-5-5", CLAUDE_OPUS_5_5),
    ("claude-opus-5.5", CLAUDE_OPUS_5_5),
    ("opus-5.5", CLAUDE_OPUS_5_5),
    ("claude-opus-5", CLAUDE_OPUS_5),
    ("claude-opus-4-8", CLAUDE_OPUS_5),
    ("claude-opus-4-7", CLAUDE_OPUS_5),
    ("claude-opus-4-6", CLAUDE_OPUS_5),
    ("claude-opus-4-5", CLAUDE_OPUS_5),
    ("claude-opus-4", CLAUDE_OPUS_4),
    ("claude-opus", CLAUDE_OPUS_5),
    ("claude-fable-5-2", CLAUDE_FABLE_5_2),
    ("claude-fable-5.2", CLAUDE_FABLE_5_2),
    ("claude-fable-5-1", CLAUDE_FABLE_5_1),
    ("claude-fable-5.1", CLAUDE_FABLE_5_1),
    ("claude-fable-5", CLAUDE_FABLE_5),
    ("claude-fable", CLAUDE_FABLE_5_2),
    ("fable", CLAUDE_FABLE_5_2),
    ("claude-mythos-5-2", CLAUDE_FABLE_5_2),
    ("claude-mythos-5.2", CLAUDE_FABLE_5_2),
    ("claude-mythos-5-1", CLAUDE_FABLE_5_1),
    ("claude-mythos-5.1", CLAUDE_FABLE_5_1),
    ("claude-mythos-5", CLAUDE_FABLE_5),
    ("claude-mythos", CLAUDE_FABLE_5_2),
    ("claude-sonnet-5-6", CLAUDE_SONNET_5_5),
    ("claude-sonnet-5.6", CLAUDE_SONNET_5_5),
    ("sonnet-5.6", CLAUDE_SONNET_5_5),
    ("claude-sonnet-5-5", CLAUDE_SONNET_5_5),
    ("claude-sonnet-5.5", CLAUDE_SONNET_5_5),
    ("sonnet-5.5", CLAUDE_SONNET_5_5),
    ("claude-sonnet-5", CLAUDE_SONNET_5),
    ("claude-sonnet-4", CLAUDE_SONNET_4_PLUS),
    ("claude-sonnet", CLAUDE_SONNET_4_PLUS),
    ("claude-3-7-sonnet", ModelPrice::new(3.00, 15.00, 0.30, 3.75).with_cache_ttls(3.75, 6.00)),
    ("claude-3-5-sonnet", ModelPrice::new(3.00, 15.00, 0.30, 3.75).with_cache_ttls(3.75, 6.00)),
    ("claude-haiku-5-5", CLAUDE_HAIKU_5_5),
    ("claude-haiku-5.5", CLAUDE_HAIKU_5_5),
    ("claude-haiku-4-5", CLAUDE_HAIKU_4_5),
    ("claude-haiku-4.5", CLAUDE_HAIKU_4_5),
    ("claude-3-5-haiku", CLAUDE_HAIKU_3_5),
    ("claude-haiku", CLAUDE_HAIKU_3_5),
    // Short aliases used in Claude configOptions
    ("opus", CLAUDE_OPUS_5_5),
    ("sonnet", CLAUDE_SONNET_5_5),
    ("haiku", CLAUDE_HAIKU_5_5),

    // --- Gemini / Antigravity (Google) ---
    ("gemini-4-neon", GEMINI_4_NEON),
    ("gemini-4-carbon", GEMINI_4_CARBON),
    ("gemini-4-argon", GEMINI_4_CARBON),
    ("gemini-4-hydrogen", GEMINI_4_HYDROGEN),
    ("gemini-4-helium", GEMINI_4_HYDROGEN),
    ("gemini-pro-orchestrator-neon", GEMINI_4_NEON),
    ("gemini-pro-orchestrator-argon", GEMINI_4_CARBON),
    ("gemini-pro-orchestrator", GEMINI_4_NEON),
    ("gemini-3-pro", GEMINI_PRO_2_00),
    ("gemini-3-flash", ModelPrice::new(0.50, 3.00, 0.05, 0.00)),
    ("gemini-2.5-pro", GEMINI_PRO_1_25),
    ("gemini-2.5-flash-lite", ModelPrice::new(0.10, 0.40, 0.01, 0.00)),
    ("gemini-2.5-flash", ModelPrice::new(0.30, 2.50, 0.03, 0.00)),
    ("gemini-2.0-flash", ModelPrice::new(0.10, 0.40, 0.025, 0.00)),

    // --- OpenAI / Codex ---
    ("gpt-6.3-astra", GPT_6_2_ASTRA),
    ("gpt-6.2-astra", GPT_6_2_ASTRA),
    ("gpt-6-astra", GPT_6_ASTRA),
    ("gpt-6.2-sol", GPT_6_1_SOL),
    ("gpt-6.1-sol", GPT_6_1_SOL),
    ("gpt-6-sol", GPT_6_SOL),
    ("gpt-6.1-terra", GPT_6_1_TERRA),
    ("gpt-6-luna", GPT_6_LUNA),
    ("gpt-5.6-sol", ModelPrice::new(5.00, 30.00, 0.50, 6.25).with_cache_ttls(6.25, 6.25)),
    ("gpt-5.6-terra", ModelPrice::new(2.00, 12.00, 0.20, 2.50).with_cache_ttls(2.50, 2.50)),
    ("gpt-5.6-luna", ModelPrice::new(0.20, 1.20, 0.02, 0.25).with_cache_ttls(0.25, 0.25)),
    ("gpt-5.6", ModelPrice::new(5.00, 30.00, 0.50, 6.25).with_cache_ttls(6.25, 6.25)),
    ("gpt-5.5", ModelPrice::new(5.00, 30.00, 0.50, 0.00)),
    ("gpt-5.4", ModelPrice::new(2.50, 15.00, 0.25, 0.00)),
    ("gpt-5.3", ModelPrice::new(1.75, 14.00, 0.175, 0.00)),
    ("gpt-5.2", ModelPrice::new(1.75, 14.00, 0.175, 0.00)),
    ("gpt-5.1", ModelPrice::new(1.25, 10.00, 0.125, 0.00)),
    ("gpt-5-mini", ModelPrice::new(0.25, 2.00, 0.025, 0.00)),
    ("gpt-5-nano", ModelPrice::new(0.05, 0.40, 0.005, 0.00)),
    ("gpt-5", ModelPrice::new(1.25, 10.00, 0.125, 0.00)),
    ("gpt-4.1-mini", ModelPrice::new(0.40, 1.60, 0.10, 0.00)),
    ("gpt-4.1-nano", ModelPrice::new(0.10, 0.40, 0.025, 0.00)),
    ("gpt-4.1", ModelPrice::new(2.00, 8.00, 0.50, 0.00)),
    ("gpt-4o-mini", ModelPrice::new(0.15, 0.60, 0.075, 0.00)),
    ("gpt-4o", ModelPrice::new(2.50, 10.00, 1.25, 0.00)),
    ("o4-mini", ModelPrice::new(1.10, 4.40, 0.275, 0.00)),
    ("o3-mini", ModelPrice::new(1.10, 4.40, 0.275, 0.00)),
    ("o3", ModelPrice::new(2.00, 8.00, 0.50, 0.00)),
];

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct PricingCacheInfo {
    pub synced_at: Option<u64>,
    pub model_count: usize,
}

#[derive(Clone, Debug, Default)]
pub struct PricingTable {
    overrides: HashMap<String, ModelPrice>,
    remote_cache: HashMap<String, ModelPrice>,
    cache_synced_at: Option<u64>,
}

impl PricingTable {
    pub fn load(path: Option<&str>) -> Self {
        Self::load_with_cache(path, None)
    }

    pub fn load_with_cache(overrides_path: Option<&str>, cache_path: Option<&str>) -> Self {
        let mut overrides = HashMap::new();
        if let Some(p) = overrides_path {
            if let Ok(text) = std::fs::read_to_string(p) {
                if let Ok(v) = json::parse(&text) {
                    overrides = parse_overrides(&v);
                }
            }
        }
        let (remote_cache, cache_synced_at) = cache_path
            .and_then(|p| std::fs::read_to_string(p).ok())
            .and_then(|text| json::parse(&text).ok())
            .map(|v| parse_pricing_cache(&v))
            .unwrap_or_default();
        PricingTable { overrides, remote_cache, cache_synced_at }
    }

    pub fn from_overrides_json(v: &Value) -> Self {
        PricingTable { overrides: parse_overrides(v), remote_cache: HashMap::new(), cache_synced_at: None }
    }

    pub fn from_cache_json(v: &Value) -> Self {
        let (remote_cache, cache_synced_at) = parse_pricing_cache(v);
        PricingTable { overrides: HashMap::new(), remote_cache, cache_synced_at }
    }

    pub fn cache_info(&self) -> PricingCacheInfo {
        PricingCacheInfo { synced_at: self.cache_synced_at, model_count: self.remote_cache.len() }
    }

    pub fn lookup(&self, model: &str) -> Option<ModelPrice> {
        let norm = normalize_model_key(model);
        if norm.is_empty() || norm == "unknown" {
            return None;
        }
        // 1. User overrides (~/.leash/pricing.json): exact then longest prefix
        if let Some(p) = self.overrides.get(&norm) {
            return Some(*p);
        }
        if let Some((_, p)) = longest_prefix(&self.overrides, &norm) {
            return Some(p);
        }
        // 2. Exact match in synced remote cache (~/.leash/pricing-cache.json)
        if let Some(p) = self.remote_cache.get(&norm) {
            return Some(*p);
        }
        // 3. Exact match in built-in probe-calibrated table
        for (k, p) in BUILTIN_PRICES {
            if norm == *k {
                return Some(*p);
            }
        }
        // 4. Longest prefix across synced remote cache & built-in table (most specific wins; remote breaks ties)
        let best_remote = longest_prefix(&self.remote_cache, &norm);
        let best_builtin = BUILTIN_PRICES
            .iter()
            .filter(|(k, _)| matches_prefix(&norm, k))
            .max_by_key(|(k, _)| k.len())
            .map(|(k, p)| (k.len(), *p));
        match (best_remote, best_builtin) {
            (Some((rl, rp)), Some((bl, bp))) => if rl >= bl { Some(rp) } else { Some(bp) },
            (Some((_, rp)), None) => Some(rp),
            (None, Some((_, bp))) => Some(bp),
            (None, None) => None,
        }
    }

    /// Price one turn's per-model entries, using `reported_cost_usd` when available (wire-authoritative).
    /// When `reported_cost_usd` is present on a multi-model turn (e.g. Claude Opus + Haiku), each model's
    /// share is allocated proportionally to its estimated cost so per-model rows sum exactly to `reported_cost_usd`.
    pub fn price_turn(
        &self,
        models: &[ModelUsageEntry],
        reported_cost_usd: Option<f64>,
    ) -> TurnCostResult {
        let mut model_costs: Vec<(String, f64, CostSource)> = Vec::with_capacity(models.len());
        let mut estimated_sum = 0.0;
        let mut any_unpriced = false;

        for m in models {
            match self.lookup(&m.model) {
                Some(p) => {
                    let c = p.cost_usd(&m.tokens);
                    estimated_sum += c;
                    model_costs.push((m.model.clone(), c, CostSource::Estimated));
                }
                None => {
                    any_unpriced = true;
                    model_costs.push((m.model.clone(), 0.0, CostSource::Unpriced));
                }
            }
        }

        if let Some(rep) = reported_cost_usd.filter(|c| c.is_finite() && *c >= 0.0) {
            if model_costs.len() == 1 {
                model_costs[0].1 = rep;
                model_costs[0].2 = CostSource::Reported;
            } else if !model_costs.is_empty() {
                if estimated_sum > 0.0 {
                    for (_, c, src) in &mut model_costs {
                        *c = rep * (*c / estimated_sum);
                        *src = CostSource::Reported;
                    }
                } else {
                    let total_tok: u64 = models.iter().map(|m| m.tokens.effective_total_tokens()).sum();
                    for (idx, (_, c, src)) in model_costs.iter_mut().enumerate() {
                        let share = if total_tok > 0 {
                            models[idx].tokens.effective_total_tokens() as f64 / total_tok as f64
                        } else {
                            1.0 / models.len() as f64
                        };
                        *c = rep * share;
                        *src = CostSource::Reported;
                    }
                }
            }
            return TurnCostResult {
                total_cost_usd: rep,
                source: CostSource::Reported,
                per_model: model_costs,
            };
        }

        let source = if any_unpriced && estimated_sum == 0.0 {
            CostSource::Unpriced
        } else if any_unpriced {
            CostSource::Estimated
        } else {
            CostSource::Estimated
        };
        TurnCostResult {
            total_cost_usd: estimated_sum,
            source,
            per_model: model_costs,
        }
    }
}

#[derive(Clone, Debug)]
pub struct TurnCostResult {
    pub total_cost_usd: f64,
    pub source: CostSource,
    pub per_model: Vec<(String, f64, CostSource)>,
}

fn longest_prefix(map: &HashMap<String, ModelPrice>, norm: &str) -> Option<(usize, ModelPrice)> {
    let mut best: Option<(usize, ModelPrice)> = None;
    for (k, p) in map {
        if matches_prefix(norm, k) && best.is_none_or(|(len, _)| k.len() > len) {
            best = Some((k.len(), *p));
        }
    }
    best
}

fn matches_prefix(norm: &str, key: &str) -> bool {
    if norm == key {
        return true;
    }
    if let Some(rest) = norm.strip_prefix(key) {
        return rest.starts_with('-') || rest.starts_with('.') || rest.starts_with(':');
    }
    false
}

fn parse_overrides(v: &Value) -> HashMap<String, ModelPrice> {
    let mut out = HashMap::new();
    let Some(obj) = v.as_object() else { return out };
    for (k, val) in obj.iter() {
        if let Some(price) = ModelPrice::from_json(val) {
            out.insert(normalize_model_key(k), price);
        }
    }
    out
}

fn parse_pricing_cache(v: &Value) -> (HashMap<String, ModelPrice>, Option<u64>) {
    let synced_at = v.get("syncedAt").as_u64();
    let models = if v.get("models").is_object() {
        parse_overrides(v.get("models"))
    } else {
        parse_overrides(v)
    };
    (models, synced_at)
}
