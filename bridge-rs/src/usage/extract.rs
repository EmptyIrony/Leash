//! Extract normalized per-model token counts and wire-reported cost from ACP payloads.
//!
//! Verified against live ACP probes of all three supported agents:
//! - Antigravity (`agy` 1.5.31): `result.usage` has disjoint `inputTokens`, `cachedReadTokens`,
//!   `cachedWriteTokens`, and `outputTokens` (which ALREADY includes `thoughtTokens`:
//!   `inputTokens + cachedReadTokens + cachedWriteTokens + outputTokens == totalTokens`).
//!   `usage_update` may also carry `_meta.antigravity.turnUsage` with the same shape.
//! - Claude Code (`@agentclientprotocol/claude-agent-acp` 0.109.1): `result._meta.quota.model_usage`
//!   holds the accounting-grade per-turn delta across all models invoked in the turn (main loop,
//!   subagents, auxiliary haiku calls, compaction), using `cachedInputTokens` and `cachedWriteTokens`.
//!   `usage_update.cost.amount` (USD) is the SDK's exact **cumulative session** cost, even across
//!   process restarts / `session/load`.
//! - Codex (`@agentclientprotocol/codex-acp` 2.13.0): `result._meta.quota.model_usage` holds the
//!   per-turn delta with `cachedInputTokens` and `cacheWriteInputTokens`; `codex-acp` already
//!   subtracts cached input from `inputTokens`, and `outputTokens` already includes `reasoningOutputTokens`.

use crate::json::Value;

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct TokenBreakdown {
    pub input_tokens: u64,
    pub cached_read_tokens: u64,
    pub cached_write_tokens: u64,
    /// Optional 5-minute TTL cache write tokens (Anthropic `cache_creation.ephemeral_5m_input_tokens`).
    pub cached_write_5m_tokens: u64,
    /// Optional 1-hour TTL cache write tokens (Anthropic `cache_creation.ephemeral_1h_input_tokens`).
    pub cached_write_1h_tokens: u64,
    pub output_tokens: u64,
    pub thought_tokens: u64,
    pub total_tokens: u64,
    /// True only when an adapter reports `thoughtTokens` outside `outputTokens`
    /// (detected mathematically via `input + cachedRead + cachedWrite + output + thought == total`).
    /// False for agy, Claude Code, and Codex, where thinking/reasoning is included in `outputTokens`.
    pub thought_separate: bool,
    /// True when this breakdown comes from a single model API call (e.g. a JSONL message entry)
    /// rather than a multi-step aggregated ACP turn, making >200K long-context tiering safe.
    pub is_single_call: bool,
}

impl TokenBreakdown {
    pub fn is_empty(&self) -> bool {
        self.input_tokens == 0
            && self.cached_read_tokens == 0
            && self.cached_write_tokens == 0
            && self.cached_write_5m_tokens == 0
            && self.cached_write_1h_tokens == 0
            && self.output_tokens == 0
            && self.thought_tokens == 0
            && self.total_tokens == 0
    }

    /// Total prompt tokens (uncached input + cached read + cached write) for long-context tier checks.
    pub fn prompt_tokens(&self) -> u64 {
        self.input_tokens
            .saturating_add(self.cached_read_tokens)
            .saturating_add(self.cached_write_tokens)
    }

    /// Output tokens that are billed at the model's output rate (avoids double-counting
    /// `thoughtTokens` when it is already nested inside `outputTokens`).
    pub fn billable_output_tokens(&self) -> u64 {
        if self.thought_separate {
            self.output_tokens.saturating_add(self.thought_tokens)
        } else {
            self.output_tokens
        }
    }

    /// Total tokens across all categories, computed consistently without double-counting thoughts.
    pub fn effective_total_tokens(&self) -> u64 {
        let sum = self
            .input_tokens
            .saturating_add(self.cached_read_tokens)
            .saturating_add(self.cached_write_tokens)
            .saturating_add(self.billable_output_tokens());
        if self.total_tokens > 0 { self.total_tokens } else { sum }
    }

    pub fn add_assign(&mut self, other: &TokenBreakdown) {
        let was_empty = self.is_empty();
        self.input_tokens = self.input_tokens.saturating_add(other.input_tokens);
        self.cached_read_tokens = self.cached_read_tokens.saturating_add(other.cached_read_tokens);
        self.cached_write_tokens = self.cached_write_tokens.saturating_add(other.cached_write_tokens);
        self.cached_write_5m_tokens = self.cached_write_5m_tokens.saturating_add(other.cached_write_5m_tokens);
        self.cached_write_1h_tokens = self.cached_write_1h_tokens.saturating_add(other.cached_write_1h_tokens);
        self.output_tokens = self.output_tokens.saturating_add(other.output_tokens);
        self.thought_tokens = self.thought_tokens.saturating_add(other.thought_tokens);
        self.total_tokens = self.total_tokens.saturating_add(other.total_tokens);
        self.thought_separate = self.thought_separate || other.thought_separate;
        self.is_single_call = if was_empty { other.is_single_call } else { false };
    }

    pub fn to_value(&self) -> Value {
        let mut o = obj! {
            "inputTokens" => self.input_tokens,
            "cachedReadTokens" => self.cached_read_tokens,
            "cachedWriteTokens" => self.cached_write_tokens,
            "outputTokens" => self.output_tokens,
            "thoughtTokens" => self.thought_tokens,
            "totalTokens" => self.effective_total_tokens(),
        };
        if self.cached_write_5m_tokens > 0 {
            o.set("cachedWrite5mTokens", self.cached_write_5m_tokens);
        }
        if self.cached_write_1h_tokens > 0 {
            o.set("cachedWrite1hTokens", self.cached_write_1h_tokens);
        }
        if self.thought_separate {
            o.set("thoughtSeparate", true);
        }
        o
    }

    pub fn from_value(v: &Value) -> TokenBreakdown {
        let input = num_u64(v, &["inputTokens", "input_tokens"]);
        let cached_read = num_u64(v, &["cachedReadTokens", "cachedInputTokens", "cacheReadInputTokens", "cache_read_input_tokens"]);
        let mut cached_write = num_u64(v, &["cachedWriteTokens", "cacheWriteInputTokens", "cacheCreationInputTokens", "cache_creation_input_tokens"]);
        let cache_creation = v.get("cache_creation");
        let cached_write_5m = {
            let top = num_u64(v, &["cachedWrite5mTokens", "cacheWrite5mInputTokens", "ephemeral_5m_input_tokens"]);
            if top > 0 {
                top
            } else if cache_creation.is_object() {
                num_u64(cache_creation, &["ephemeral_5m_input_tokens"])
            } else {
                0
            }
        };
        let cached_write_1h = {
            let top = num_u64(v, &["cachedWrite1hTokens", "cacheWrite1hInputTokens", "ephemeral_1h_input_tokens"]);
            if top > 0 {
                top
            } else if cache_creation.is_object() {
                num_u64(cache_creation, &["ephemeral_1h_input_tokens"])
            } else {
                0
            }
        };
        let split_sum = cached_write_5m.saturating_add(cached_write_1h);
        if cached_write == 0 && split_sum > 0 {
            cached_write = split_sum;
        }
        let output = num_u64(v, &["outputTokens", "output_tokens"]);
        let mut thought = num_u64(v, &["thoughtTokens", "reasoningOutputTokens", "reasoning_output_tokens", "thinkingTokens"]);
        if thought == 0 {
            let out_details = v.get("output_tokens_details");
            if out_details.is_object() {
                thought = num_u64(out_details, &["thinking_tokens", "reasoning_tokens"]);
            }
        }
        let total = num_u64(v, &["totalTokens", "total_tokens"]);
        let base_sum = input
            .saturating_add(cached_read)
            .saturating_add(cached_write)
            .saturating_add(output);
        let thought_separate = v.get("thoughtSeparate").as_bool().unwrap_or_else(|| {
            thought > 0 && total > 0 && base_sum.saturating_add(thought) == total
        });
        let effective_total = if total > 0 {
            total
        } else if thought_separate {
            base_sum.saturating_add(thought)
        } else {
            base_sum
        };
        TokenBreakdown {
            input_tokens: input,
            cached_read_tokens: cached_read,
            cached_write_tokens: cached_write,
            cached_write_5m_tokens: cached_write_5m,
            cached_write_1h_tokens: cached_write_1h,
            output_tokens: output,
            thought_tokens: thought,
            total_tokens: effective_total,
            thought_separate,
            is_single_call: v.get("isSingleCall").as_bool().unwrap_or(false),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ModelUsageEntry {
    pub model: String,
    pub tokens: TokenBreakdown,
}

impl ModelUsageEntry {
    pub fn to_value(&self) -> Value {
        let mut o = self.tokens.to_value();
        o.set("model", self.model.as_str());
        o
    }

    pub fn from_value(v: &Value) -> Option<ModelUsageEntry> {
        let model = v.get("model").as_str().unwrap_or("").trim().to_string();
        let tokens = TokenBreakdown::from_value(v);
        if model.is_empty() && tokens.is_empty() {
            return None;
        }
        Some(ModelUsageEntry {
            model: if model.is_empty() { "unknown".into() } else { model },
            tokens,
        })
    }
}

fn num_u64(v: &Value, keys: &[&str]) -> u64 {
    for k in keys {
        if let Some(n) = v.get(k).as_u64() {
            return n;
        }
    }
    0
}

/// Merge two per-model usage lists (used when overlapping steered prompts belong to one turn).
pub fn merge_model_entries(base: &mut Vec<ModelUsageEntry>, extra: Vec<ModelUsageEntry>) {
    for item in extra {
        if item.tokens.is_empty() {
            continue;
        }
        if let Some(existing) = base.iter_mut().find(|e| e.model == item.model) {
            existing.tokens.add_assign(&item.tokens);
        } else {
            base.push(item);
        }
    }
}

/// Extract the best available model slug from `session.config_options`, falling back to
/// `usage_update._meta._claude/model` or `fallback_model`.
pub fn resolve_session_model(config_options: &Value, usage_model: Option<&str>) -> String {
    if let Some(m) = usage_model.map(str::trim).filter(|m| !m.is_empty() && *m != "default") {
        return m.to_string();
    }
    let opt = config_options
        .items()
        .iter()
        .find(|o| o.get("category").as_str() == Some("model") || o.get("id").as_str() == Some("model"));
    if let Some(opt) = opt {
        let cur = opt.get("currentValue").as_str().unwrap_or("").trim();
        if !cur.is_empty() && cur != "default" {
            return cur.to_string();
        }
        // Claude's "default" option carries the resolved family name in its description (e.g. "Opus 5.5")
        if cur == "default" {
            for item in flat_select_options(opt) {
                if item.get("value").as_str() == Some("default") {
                    if let Some(desc) = item.get("description").as_str().map(str::trim).filter(|s| !s.is_empty()) {
                        return desc.to_string();
                    }
                }
            }
        }
    }
    "unknown".to_string()
}

fn flat_select_options(opt: &Value) -> Vec<&Value> {
    let mut out = Vec::new();
    for item in opt.get("options").items() {
        if item.get("options").is_array() {
            out.extend(item.get("options").items());
        } else {
            out.push(item);
        }
    }
    out
}

/// Extract per-model token usage from an ACP `session/prompt` response.
///
/// Prefers `_meta.quota.model_usage` (Claude Code & Codex), which gives exact model slugs and
/// captures multi-model activity (subagents, title generation, compaction). Falls back to
/// `result.usage` (Antigravity `agy` and generic ACP agents), and finally to an optional
/// `fallback_usage` observed from `usage_update._meta.antigravity.turnUsage`.
pub fn extract_prompt_usage(
    prompt_result: &Value,
    fallback_usage: Option<&Value>,
    fallback_model: &str,
) -> Vec<ModelUsageEntry> {
    let mut entries: Vec<ModelUsageEntry> = Vec::new();
    let model_usage = prompt_result.at(&["_meta", "quota", "model_usage"]).items();
    for row in model_usage {
        let model = row.get("model").as_str().unwrap_or("").trim();
        let tc = row.get("token_count");
        let tokens = TokenBreakdown::from_value(if tc.is_object() { tc } else { row });
        if tokens.is_empty() {
            continue;
        }
        let name = if model.is_empty() { fallback_model } else { model };
        merge_model_entries(
            &mut entries,
            vec![ModelUsageEntry { model: name.to_string(), tokens }],
        );
    }
    if !entries.is_empty() {
        return entries;
    }

    let raw = if prompt_result.get("usage").is_object() {
        prompt_result.get("usage")
    } else if prompt_result.at(&["_meta", "quota", "token_count"]).is_object() {
        prompt_result.at(&["_meta", "quota", "token_count"])
    } else if let Some(fb) = fallback_usage.filter(|v| v.is_object()) {
        fb
    } else {
        return Vec::new();
    };

    let tokens = TokenBreakdown::from_value(raw);
    if tokens.is_empty() {
        return Vec::new();
    }
    vec![ModelUsageEntry {
        model: if fallback_model.trim().is_empty() {
            "unknown".into()
        } else {
            fallback_model.trim().to_string()
        },
        tokens,
    }]
}

/// Extract per-model usage and optional direct USD cost from a `/btw` helper response
/// (`helper.mjs btw` returning Claude CLI's `modelUsage`, `usage`, and `costUsd`).
pub fn extract_btw_helper_usage(resp: &Value, fallback_model: &str) -> (Vec<ModelUsageEntry>, Option<f64>) {
    let mut entries: Vec<ModelUsageEntry> = Vec::new();
    if let Some(mu) = resp.get("modelUsage").as_object() {
        for (model, val) in mu.iter() {
            let tokens = TokenBreakdown::from_value(val);
            if !tokens.is_empty() {
                merge_model_entries(&mut entries, vec![ModelUsageEntry { model: model.clone(), tokens }]);
            }
        }
    }
    if entries.is_empty() && resp.get("usage").is_object() {
        let tokens = TokenBreakdown::from_value(resp.get("usage"));
        if !tokens.is_empty() {
            let m = resp.get("model").as_str().filter(|s| !s.is_empty()).unwrap_or(fallback_model);
            entries.push(ModelUsageEntry {
                model: if m.is_empty() { "unknown".into() } else { m.to_string() },
                tokens,
            });
        }
    }
    let cost = resp
        .get("costUsd")
        .as_f64()
        .filter(|c| c.is_finite() && *c >= 0.0);
    (entries, cost)
}

/// Extract the USD cost from an ACP `usage_update` notification (e.g. Claude Code SDK's cumulative `total_cost_usd`).
pub fn usage_update_cost_usd(update: &Value) -> Option<f64> {
    let cost = update.get("cost");
    if !cost.is_object() {
        return None;
    }
    let cur = cost.get("currency").as_str().unwrap_or("USD");
    if !cur.eq_ignore_ascii_case("USD") {
        return None;
    }
    cost.get("amount").as_f64().filter(|a| a.is_finite() && *a >= 0.0)
}

/// Compute the per-turn delta from a cumulative session USD figure.
///
/// Safety rule verified by the Claude `session/load` probe: `usage_update.cost.amount` is cumulative
/// across the whole session lifetime (including pre-resume turns). If `prev_session_cost` is `None`
/// (first turn observed on a pre-existing foreign session with no prior ledger baseline), we return
/// `None` so this turn falls back to the local pricing table, while the caller seeds the baseline
/// to `latest_cost` for subsequent turns.
pub fn compute_session_cost_delta(prev_session_cost: Option<f64>, latest_cost: Option<f64>) -> (Option<f64>, Option<f64>) {
    let Some(latest) = latest_cost.filter(|c| c.is_finite() && *c >= 0.0) else {
        return (None, prev_session_cost);
    };
    let delta = match prev_session_cost {
        Some(prev) if latest >= prev => Some((latest - prev).max(0.0)),
        // Either no baseline yet (resumed foreign session) or counter went backwards: fall back to pricing table.
        _ => None,
    };
    (delta, Some(latest))
}
