//! Background remote pricing sync (LiteLLM `model_prices_and_context_window.json`)
//! cached locally as a compact normalized JSON map (`~/.leash/pricing-cache.json`).
//!
//! Runs through the bridge's `FetchFn` (Bun sidecar in production, mockable in unit tests)
//! with a 24-hour TTL and offline fallback to `BUILTIN_PRICES` + `~/.leash/pricing.json`.

use super::pricing::{normalize_model_key, ModelPrice};
use crate::json::{self, Value};
use crate::net::{FetchFn, HttpRequest};
use std::collections::BTreeMap;

pub const DEFAULT_LITELLM_PRICING_URL: &str =
    "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json";
pub const PRICING_CACHE_TTL_MS: u64 = 24 * 60 * 60 * 1000;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PricingSyncResult {
    pub synced: bool,
    pub model_count: usize,
    pub synced_at: u64,
}

fn round6(v: f64) -> f64 {
    (v * 1_000_000.0).round() / 1_000_000.0
}

fn per_token_to_per_million(v: &Value, key: &str) -> Option<f64> {
    v.get(key)
        .as_f64()
        .filter(|n| n.is_finite() && *n >= 0.0 && *n <= 0.1)
        .map(|n| round6(n * 1_000_000.0))
}

fn is_disallowed_variant(lower_key: &str) -> bool {
    const BLOCKED_SUBSTRINGS: &[&str] = &[
        "bedrock",
        "vertex",
        "azure",
        "openrouter",
        "together",
        "fireworks",
        "groq",
        "perplexity",
        "replicate",
        "sagemaker",
        "databricks",
        "cloudflare",
        "deepseek/",
        "mistral/",
        "cohere/",
        "xai/",
        "ft:",
        "batch",
        "priority",
        "flex",
        "regional",
        "realtime",
        "audio",
        "tts",
        "transcribe",
        "image",
        "embedding",
        "rerank",
        "moderation",
        "search-preview",
        "deep-research",
    ];
    if BLOCKED_SUBSTRINGS.iter().any(|s| lower_key.contains(s)) {
        return true;
    }
    if lower_key.starts_with("us.")
        || lower_key.starts_with("eu.")
        || lower_key.starts_with("apac.")
        || lower_key.starts_with("global.")
    {
        return true;
    }
    false
}

fn canonical_litellm_key(raw_key: &str) -> Option<(String, bool)> {
    let lower = raw_key.trim().to_lowercase();
    if lower.is_empty() || lower == "sample_spec" || is_disallowed_variant(&lower) {
        return None;
    }
    let (stripped, had_provider_prefix) = if let Some(rest) = lower.strip_prefix("anthropic/") {
        (rest, true)
    } else if let Some(rest) = lower.strip_prefix("openai/") {
        (rest, true)
    } else if let Some(rest) = lower.strip_prefix("google/") {
        (rest, true)
    } else if let Some(rest) = lower.strip_prefix("gemini/") {
        (rest, true)
    } else if lower.contains('/') {
        // Ignore unknown third-party provider prefixes
        return None;
    } else {
        (lower.as_str(), false)
    };

    let norm = normalize_model_key(stripped);
    let supported_family = norm.starts_with("claude-")
        || norm.starts_with("gpt-")
        || norm.starts_with("o1")
        || norm.starts_with("o3")
        || norm.starts_with("o4")
        || norm.starts_with("codex")
        || norm.starts_with("gemini-");
    if !supported_family {
        return None;
    }
    Some((norm, !had_provider_prefix))
}

fn richness_score(p: &ModelPrice, bare_key: bool) -> u8 {
    let mut s = if bare_key { 2 } else { 0 };
    if p.cache_read > 0.0 { s += 1; }
    if p.cache_write_5m.is_some() { s += 1; }
    if p.cache_write_1h.is_some() { s += 1; }
    if p.long_context_threshold.is_some() { s += 2; }
    s
}

/// Parse LiteLLM's `model_prices_and_context_window.json` into our normalized per-1M model table.
pub fn parse_litellm_pricing(root: &Value) -> BTreeMap<String, ModelPrice> {
    let mut best: BTreeMap<String, (u8, ModelPrice)> = BTreeMap::new();
    let Some(obj) = root.as_object() else { return BTreeMap::new() };

    for (raw_key, val) in obj.iter() {
        if !val.is_object() {
            continue;
        }
        if let Some(mode) = val.get("mode").as_str() {
            if !matches!(mode, "chat" | "responses" | "completion") {
                continue;
            }
        }
        let Some((norm, is_bare)) = canonical_litellm_key(raw_key) else {
            continue;
        };
        let Some(input) = per_token_to_per_million(val, "input_cost_per_token").filter(|n| *n > 0.0) else {
            continue;
        };
        let Some(output) = per_token_to_per_million(val, "output_cost_per_token").filter(|n| *n > 0.0) else {
            continue;
        };
        let cache_read = per_token_to_per_million(val, "cache_read_input_token_cost").unwrap_or(0.0);
        let cw_5m = per_token_to_per_million(val, "cache_creation_input_token_cost").filter(|n| *n > 0.0);
        let cw_1h = per_token_to_per_million(val, "cache_creation_input_token_cost_above_1hr").filter(|n| *n > 0.0);
        let cache_write = cw_5m.or(cw_1h).unwrap_or(0.0);

        let mut long_context_threshold = None;
        let mut input_long = None;
        let mut output_long = None;
        let mut cache_read_long = None;
        let mut cw_5m_long = None;
        let mut cw_1h_long = None;
        for (threshold, suffix) in [
            (200_000u64, "above_200k_tokens"),
            (272_000u64, "above_272k_tokens"),
            (100_000u64, "above_100k_tokens"),
        ] {
            let in_l = per_token_to_per_million(val, &format!("input_cost_per_token_{}", suffix))
                .filter(|n| *n > 0.0);
            let out_l = per_token_to_per_million(val, &format!("output_cost_per_token_{}", suffix))
                .filter(|n| *n > 0.0);
            if in_l.is_some() || out_l.is_some() {
                long_context_threshold = Some(threshold);
                input_long = in_l;
                output_long = out_l;
                cache_read_long =
                    per_token_to_per_million(val, &format!("cache_read_input_token_cost_{}", suffix));
                cw_5m_long = per_token_to_per_million(
                    val,
                    &format!("cache_creation_input_token_cost_{}", suffix),
                );
                cw_1h_long = per_token_to_per_million(
                    val,
                    &format!("cache_creation_input_token_cost_above_1hr_{}", suffix),
                );
                break;
            }
        }

        let price = ModelPrice {
            input,
            output,
            cache_read,
            cache_write,
            cache_write_5m: cw_5m,
            cache_write_1h: cw_1h,
            long_context_threshold,
            input_long,
            output_long,
            cache_read_long,
            cache_write_5m_long: cw_5m_long,
            cache_write_1h_long: cw_1h_long,
        };
        let score = richness_score(&price, is_bare);
        match best.get(&norm) {
            Some((prev_score, _)) if *prev_score > score => {}
            _ => {
                best.insert(norm, (score, price));
            }
        }
    }

    best.into_iter().map(|(k, (_, p))| (k, p)).collect()
}

pub fn read_cache_synced_at(cache_path: &str) -> Option<(u64, usize)> {
    let text = std::fs::read_to_string(cache_path).ok()?;
    let v = json::parse(&text).ok()?;
    let synced_at = v.get("syncedAt").as_u64()?;
    let count = v.get("models").as_object().map(|m| m.len()).unwrap_or(0);
    Some((synced_at, count))
}

pub fn sync_remote_pricing(
    fetch: &FetchFn,
    cache_path: &str,
    url: Option<&str>,
    now_ms: u64,
    force: bool,
) -> Result<PricingSyncResult, String> {
    if !force {
        if let Some((synced_at, count)) = read_cache_synced_at(cache_path) {
            if count > 0 && now_ms.saturating_sub(synced_at) < PRICING_CACHE_TTL_MS {
                return Ok(PricingSyncResult { synced: false, model_count: count, synced_at });
            }
        }
    }

    let target_url = url
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or(DEFAULT_LITELLM_PRICING_URL);
    let resp = (fetch)(HttpRequest::get(target_url).timeout(20_000))?;
    if !resp.ok() {
        return Err(format!("pricing sync HTTP {}", resp.status));
    }
    let root = json::parse(&resp.body).map_err(|e| format!("pricing sync JSON parse: {}", e))?;
    let models = parse_litellm_pricing(&root);
    if models.is_empty() {
        return Err("pricing sync yielded 0 supported models".into());
    }

    let mut models_obj = Value::object();
    for (k, p) in &models {
        models_obj.set(k.as_str(), p.to_json());
    }
    let payload = obj! {
        "version" => 1u64,
        "syncedAt" => now_ms,
        "source" => target_url,
        "models" => models_obj,
    };

    if let Some(parent) = std::path::Path::new(cache_path).parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    let tmp = format!("{}.tmp", cache_path);
    let content = payload.to_json_pretty();
    std::fs::write(&tmp, &content).map_err(|e| format!("write {}: {}", tmp, e))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(0o600));
    }
    if std::fs::rename(&tmp, cache_path).is_err() {
        std::fs::write(cache_path, &content).map_err(|e| format!("write {}: {}", cache_path, e))?;
        let _ = std::fs::remove_file(&tmp);
    }

    Ok(PricingSyncResult { synced: true, model_count: models.len(), synced_at: now_ms })
}
