//! Per-hub, per-model EMA of UTF-8 bytes per output token, learned at turn end from text whose exact
//! token count is known apart from thinking and tool arguments (`TurnSpeedClock::text_sample`).
//!
//! Clients estimate live `tok/s` from streamed bytes before any exact count exists, so they need
//! this ratio before a turn streams: the hub sends it in every `op: turn` and in `bridge/attach`.
//!
//! Byte counting matches the clients' live sliding window: UTF-8 bytes of `content.text` of the
//! root session's `agent_message_chunk` and `agent_thought_chunk` (subagent children excluded).
//!
//! Persisted per hub as `<state_dir>/bytes-per-token-<hub>.json`:
//! `{ "agent": 4.1, "models": { "<model>": 3.8 } }`.

use crate::json::Value;
use std::collections::BTreeMap;

pub const DEFAULT_BYTES_PER_TOKEN: f64 = 4.0;
const MIN_BPT: f64 = 2.0;
const MAX_BPT: f64 = 6.5;
const EMA_WEIGHT: f64 = 0.35;
/// A turn teaches only with enough text to be meaningful.
const MIN_OBSERVED_BYTES: u64 = 140;
const MIN_EXACT_TOKENS: u64 = 30;
/// Ratios outside this band mean the bytes and tokens describe different output (buffered tool args, etc).
const MIN_RATIO: f64 = 1.8;
const MAX_RATIO: f64 = 7.0;

#[derive(Clone, Debug, Default, PartialEq)]
pub struct BytesPerToken {
    /// Agent-wide fallback for models not seen yet.
    agent: Option<f64>,
    models: BTreeMap<String, f64>,
}

fn model_key(model: Option<&str>) -> Option<String> {
    let m = model?.trim().to_lowercase();
    (!m.is_empty() && m != "unknown").then_some(m)
}

fn clamp(v: f64) -> f64 { v.clamp(MIN_BPT, MAX_BPT) }

fn ema(cur: f64, sample: f64) -> f64 { clamp(cur * (1.0 - EMA_WEIGHT) + sample * EMA_WEIGHT) }

fn valid(v: &Value) -> Option<f64> { v.as_f64().filter(|x| x.is_finite() && *x > 0.0).map(clamp) }

impl BytesPerToken {
    /// The ratio to use for `model`: its own, else the agent's, else the default.
    pub fn get(&self, model: Option<&str>) -> f64 {
        model_key(model)
            .and_then(|k| self.models.get(&k).copied())
            .or(self.agent)
            .unwrap_or(DEFAULT_BYTES_PER_TOKEN)
    }

    /// Learn from one finished turn. Returns whether the table changed (and so should be saved).
    pub fn calibrate(&mut self, model: Option<&str>, observed_bytes: u64, exact_output_tokens: u64) -> bool {
        if observed_bytes < MIN_OBSERVED_BYTES || exact_output_tokens < MIN_EXACT_TOKENS {
            return false;
        }
        let ratio = observed_bytes as f64 / exact_output_tokens as f64;
        if !(MIN_RATIO..=MAX_RATIO).contains(&ratio) {
            return false;
        }
        if let Some(k) = model_key(model) {
            let cur = self.models.get(&k).copied().or(self.agent).unwrap_or(DEFAULT_BYTES_PER_TOKEN);
            self.models.insert(k, ema(cur, ratio));
        }
        self.agent = Some(ema(self.agent.unwrap_or(DEFAULT_BYTES_PER_TOKEN), ratio));
        true
    }

    pub fn from_value(v: &Value) -> Self {
        let mut models = BTreeMap::new();
        if let Some(obj) = v.get("models").as_object() {
            for (k, x) in obj.iter() {
                if let (Some(k), Some(x)) = (model_key(Some(k)), valid(x)) {
                    models.insert(k, x);
                }
            }
        }
        BytesPerToken { agent: valid(v.get("agent")), models }
    }

    pub fn to_value(&self) -> Value {
        let mut models = Value::object();
        for (k, x) in &self.models {
            models.set(k.as_str(), *x);
        }
        obj! { "agent" => self.agent.map(Value::from).unwrap_or(Value::Null), "models" => models }
    }

    /// The saved table at `path` (empty when missing or unreadable).
    pub fn load(path: Option<&str>) -> Self {
        path.and_then(|p| std::fs::read_to_string(p).ok())
            .and_then(|raw| crate::json::parse(&raw).ok())
            .map(|v| Self::from_value(&v))
            .unwrap_or_default()
    }
}

/// The ratio rounded for the wire.
pub fn wire(v: f64) -> f64 { (v * 1000.0).round() / 1000.0 }

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults_then_ema_per_model_and_agent() {
        let mut t = BytesPerToken::default();
        assert_eq!(t.get(Some("gemini-3")), 4.0);
        assert_eq!(t.get(None), 4.0);
        // 500 bytes / 100 tokens = 5.0 -> 0.65 * 4.0 + 0.35 * 5.0 = 4.35
        assert!(t.calibrate(Some("Gemini-3 "), 500, 100));
        assert!((t.get(Some("gemini-3")) - 4.35).abs() < 1e-9);
        assert!((t.get(None) - 4.35).abs() < 1e-9);
        // an unseen model starts from the agent's value
        assert!((t.get(Some("other")) - 4.35).abs() < 1e-9);
        assert!(t.calibrate(Some("other"), 300, 100));
        // other: 0.65 * 4.35 + 0.35 * 3.0 = 3.8775; agent: same inputs
        assert!((t.get(Some("other")) - 3.8775).abs() < 1e-9);
        assert!((t.get(Some("gemini-3")) - 4.35).abs() < 1e-9);
        // "unknown" (no model option) only teaches the agent value
        assert!(t.calibrate(Some("unknown"), 300, 100));
        assert!(!t.models.contains_key("unknown"));
    }

    #[test]
    fn converges_and_clamps() {
        let mut t = BytesPerToken::default();
        for _ in 0..60 { t.calibrate(Some("m"), 700, 100); }
        assert!((t.get(Some("m")) - 6.5).abs() < 1e-9, "clamped to max, got {}", t.get(Some("m")));
        for _ in 0..60 { t.calibrate(Some("m"), 190, 100); }
        assert!((t.get(Some("m")) - 2.0).abs() < 1e-9, "clamped to min, got {}", t.get(Some("m")));
        for _ in 0..60 { t.calibrate(Some("m"), 350, 100); }
        assert!((t.get(Some("m")) - 3.5).abs() < 1e-3);
    }

    #[test]
    fn ignores_small_or_implausible_turns() {
        let mut t = BytesPerToken::default();
        assert!(!t.calibrate(Some("m"), 139, 30));
        assert!(!t.calibrate(Some("m"), 1000, 29));
        assert!(!t.calibrate(Some("m"), 170, 100)); // 1.7 bytes/token
        assert!(!t.calibrate(Some("m"), 720, 100)); // 7.2 bytes/token
        assert_eq!(t, BytesPerToken::default());
        assert!(t.calibrate(Some("m"), 180, 100)); // 1.8 is in range
    }

    #[test]
    fn persistence_round_trip() {
        let mut t = BytesPerToken::default();
        t.calibrate(Some("a"), 500, 100);
        t.calibrate(Some("b"), 300, 100);
        let dir = std::env::temp_dir().join(format!("leash-bpt-{}-{}", std::process::id(), crate::rt::now_ms()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("bytes-per-token-x.json");
        let path = path.to_str().unwrap();
        crate::config::write_private(path, &t.to_value().to_json()).unwrap();
        let back = BytesPerToken::load(Some(path));
        for m in [None, Some("a"), Some("b"), Some("c")] {
            assert!((back.get(m) - t.get(m)).abs() < 1e-9, "{m:?}: {} vs {}", back.get(m), t.get(m));
        }
        assert_eq!(back.models.len(), 2);
        assert_eq!(BytesPerToken::load(Some(&format!("{}/missing.json", dir.display()))), BytesPerToken::default());
        assert_eq!(BytesPerToken::load(None), BytesPerToken::default());
        // junk values are dropped, out-of-band values clamped
        let junk = crate::json::parse(r#"{"agent":-1,"models":{"a":"x","b":9.0,"":3.0}}"#).unwrap();
        let j = BytesPerToken::from_value(&junk);
        assert_eq!(j.get(None), 4.0);
        assert_eq!(j.get(Some("a")), 4.0);
        assert_eq!(j.get(Some("b")), 6.5);
        let _ = std::fs::remove_dir_all(&dir);
        assert_eq!(wire(4.123456), 4.123);
    }
}
