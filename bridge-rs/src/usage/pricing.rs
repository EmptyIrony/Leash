//! Model pricing table (USD per 1M tokens) and cost calculation.
//!
//! Built-in rates cover all models observed across Antigravity (`agy`), Claude Code, and Codex ACP
//! probes plus standard Anthropic / OpenAI / Gemini API models. Users can override or add any model
//! in `~/.leash/pricing.json` without recompiling the bridge:
//!   { "gpt-6.2-sol": { "input": 1.75, "output": 14.0, "cacheRead": 0.175, "cacheWrite": 0.0 } }
//!
//! Note on long-context tiers: ACP `session/prompt` returns aggregated multi-step turn totals where
//! summed input tokens across tool calls can exceed 200K even when every individual API call stayed
//! well below 200K. Using standard flat per-model rates avoids falsely doubling multi-step turns.

use super::extract::{ModelUsageEntry, TokenBreakdown};
use crate::json::{self, Value};
use std::collections::HashMap;

/// USD per 1,000,000 tokens.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ModelPrice {
    pub input: f64,
    pub output: f64,
    pub cache_read: f64,
    pub cache_write: f64,
}

impl ModelPrice {
    pub const fn new(input: f64, output: f64, cache_read: f64, cache_write: f64) -> Self {
        ModelPrice { input, output, cache_read, cache_write }
    }

    pub fn cost_usd(&self, t: &TokenBreakdown) -> f64 {
        let billable_out = t.billable_output_tokens() as f64;
        (t.input_tokens as f64 * self.input
            + t.cached_read_tokens as f64 * self.cache_read
            + t.cached_write_tokens as f64 * self.cache_write
            + billable_out * self.output)
            / 1_000_000.0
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
/// Claude 5.5 rates are calibrated directly against Claude Code SDK's wire `total_cost_usd`
/// observed in the live probe (Turn 1, Turn 2, and resumed Turn 3 matched to 1e-7 USD).
const BUILTIN_PRICES: &[(&str, ModelPrice)] = &[
    // --- Claude (Anthropic) ---
    // Calibrated against live Claude Code ACP probe (Opus 5.5: $4 in / $20 out / $0.20 cache read / $8 1h cache write;
    // Haiku 5.5: $0.10 in / $0.50 out).
    ("claude-opus-5-5", ModelPrice::new(4.00, 20.00, 0.20, 8.00)),
    ("claude-opus-5.5", ModelPrice::new(4.00, 20.00, 0.20, 8.00)),
    ("opus-5.5", ModelPrice::new(4.00, 20.00, 0.20, 8.00)),
    ("claude-opus-5", ModelPrice::new(5.00, 25.00, 0.50, 6.25)),
    ("claude-opus-4-8", ModelPrice::new(5.00, 25.00, 0.50, 6.25)),
    ("claude-opus-4-7", ModelPrice::new(5.00, 25.00, 0.50, 6.25)),
    ("claude-opus-4-6", ModelPrice::new(5.00, 25.00, 0.50, 6.25)),
    ("claude-opus-4-5", ModelPrice::new(5.00, 25.00, 0.50, 6.25)),
    ("claude-opus-4", ModelPrice::new(15.00, 75.00, 1.50, 18.75)),
    ("claude-opus", ModelPrice::new(5.00, 25.00, 0.50, 6.25)),
    ("claude-fable", ModelPrice::new(15.00, 75.00, 1.50, 18.75)),
    ("fable", ModelPrice::new(15.00, 75.00, 1.50, 18.75)),
    ("claude-sonnet-5-5", ModelPrice::new(3.00, 15.00, 0.30, 3.75)),
    ("claude-sonnet-5.5", ModelPrice::new(3.00, 15.00, 0.30, 3.75)),
    ("sonnet-5.5", ModelPrice::new(3.00, 15.00, 0.30, 3.75)),
    ("claude-sonnet-5", ModelPrice::new(3.00, 15.00, 0.30, 3.75)),
    ("claude-sonnet-4", ModelPrice::new(3.00, 15.00, 0.30, 3.75)),
    ("claude-sonnet", ModelPrice::new(3.00, 15.00, 0.30, 3.75)),
    ("claude-3-7-sonnet", ModelPrice::new(3.00, 15.00, 0.30, 3.75)),
    ("claude-3-5-sonnet", ModelPrice::new(3.00, 15.00, 0.30, 3.75)),
    ("claude-haiku-5-5", ModelPrice::new(0.10, 0.50, 0.01, 0.125)),
    ("claude-haiku-5.5", ModelPrice::new(0.10, 0.50, 0.01, 0.125)),
    ("claude-haiku-4-5", ModelPrice::new(1.00, 5.00, 0.10, 1.25)),
    ("claude-haiku-4.5", ModelPrice::new(1.00, 5.00, 0.10, 1.25)),
    ("claude-3-5-haiku", ModelPrice::new(0.80, 4.00, 0.08, 1.00)),
    ("claude-haiku", ModelPrice::new(0.80, 4.00, 0.08, 1.00)),
    // Short aliases used in Claude configOptions
    ("opus", ModelPrice::new(4.00, 20.00, 0.20, 8.00)),
    ("sonnet", ModelPrice::new(3.00, 15.00, 0.30, 3.75)),
    ("haiku", ModelPrice::new(0.10, 0.50, 0.01, 0.125)),

    // --- Gemini / Antigravity (Google) ---
    ("gemini-4-neon", ModelPrice::new(2.00, 12.00, 0.20, 0.00)),
    ("gemini-4-carbon", ModelPrice::new(1.25, 10.00, 0.125, 0.00)),
    ("gemini-4-hydrogen", ModelPrice::new(0.30, 2.50, 0.03, 0.00)),
    ("gemini-pro-orchestrator-neon", ModelPrice::new(2.00, 12.00, 0.20, 0.00)),
    ("gemini-pro-orchestrator-argon", ModelPrice::new(1.25, 10.00, 0.125, 0.00)),
    ("gemini-pro-orchestrator", ModelPrice::new(1.25, 10.00, 0.125, 0.00)),
    ("gemini-3-pro", ModelPrice::new(2.00, 12.00, 0.20, 0.00)),
    ("gemini-3-flash", ModelPrice::new(0.30, 2.50, 0.03, 0.00)),
    ("gemini-2.5-pro", ModelPrice::new(1.25, 10.00, 0.125, 0.00)),
    ("gemini-2.5-flash-lite", ModelPrice::new(0.10, 0.40, 0.01, 0.00)),
    ("gemini-2.5-flash", ModelPrice::new(0.30, 2.50, 0.03, 0.00)),
    ("gemini-2.0-flash", ModelPrice::new(0.10, 0.40, 0.025, 0.00)),

    // --- OpenAI / Codex ---
    ("gpt-6.3-astra", ModelPrice::new(2.50, 15.00, 0.25, 0.00)),
    ("gpt-6.2-astra", ModelPrice::new(2.50, 15.00, 0.25, 0.00)),
    ("gpt-6-astra", ModelPrice::new(2.50, 15.00, 0.25, 0.00)),
    ("gpt-6.2-sol", ModelPrice::new(1.75, 14.00, 0.175, 0.00)),
    ("gpt-6.1-sol", ModelPrice::new(1.75, 14.00, 0.175, 0.00)),
    ("gpt-6-sol", ModelPrice::new(1.75, 14.00, 0.175, 0.00)),
    ("gpt-6.1-terra", ModelPrice::new(1.50, 10.00, 0.15, 0.00)),
    ("gpt-6-luna", ModelPrice::new(0.40, 1.60, 0.04, 0.00)),
    ("gpt-5.6-luna", ModelPrice::new(0.40, 1.60, 0.04, 0.00)),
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

#[derive(Clone, Debug, Default)]
pub struct PricingTable {
    overrides: HashMap<String, ModelPrice>,
}

impl PricingTable {
    pub fn load(path: Option<&str>) -> Self {
        let mut overrides = HashMap::new();
        if let Some(p) = path {
            if let Ok(text) = std::fs::read_to_string(p) {
                if let Ok(v) = json::parse(&text) {
                    overrides = parse_overrides(&v);
                }
            }
        }
        PricingTable { overrides }
    }

    pub fn from_overrides_json(v: &Value) -> Self {
        PricingTable { overrides: parse_overrides(v) }
    }

    pub fn lookup(&self, model: &str) -> Option<ModelPrice> {
        let norm = normalize_model_key(model);
        if norm.is_empty() || norm == "unknown" {
            return None;
        }
        // 1. Exact or longest-prefix match in user overrides
        if let Some(p) = self.overrides.get(&norm) {
            return Some(*p);
        }
        let mut best_override: Option<(usize, ModelPrice)> = None;
        for (k, p) in &self.overrides {
            if matches_prefix(&norm, k) && best_override.is_none_or(|(len, _)| k.len() > len) {
                best_override = Some((k.len(), *p));
            }
        }
        if let Some((_, p)) = best_override {
            return Some(p);
        }
        // 2. Built-in exact or prefix match (ordered most-specific first)
        for (k, p) in BUILTIN_PRICES {
            if norm == *k || matches_prefix(&norm, k) {
                return Some(*p);
            }
        }
        None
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
        let Some(input) = val.get("input").as_f64().filter(|n| n.is_finite() && *n >= 0.0) else { continue };
        let Some(output) = val.get("output").as_f64().filter(|n| n.is_finite() && *n >= 0.0) else { continue };
        let cache_read = val.get("cacheRead").as_f64().filter(|n| n.is_finite() && *n >= 0.0).unwrap_or(0.0);
        let cache_write = val.get("cacheWrite").as_f64().filter(|n| n.is_finite() && *n >= 0.0).unwrap_or(0.0);
        out.insert(normalize_model_key(k), ModelPrice::new(input, output, cache_read, cache_write));
    }
    out
}
