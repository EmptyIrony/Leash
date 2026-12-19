//! An agent's live quota (Antigravity's statusLine, Claude Code's `/usage`), as the apps get it: in `ready`'s and
//! `bridge/agents`' agent entries (`quota`, absent or null without a reading), the `quota` push, and `bridge/quota`.

use super::Millis;
use serde::{Deserialize, Serialize};
use typeshare_annotation::typeshare;

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct QuotaBucket {
    pub id: String,
    /// `5h`, `weekly`, `daily`, `monthly`, or whatever else the agent reports (`other` when it says nothing).
    pub window: String,
    /// What is left, 0...1.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub remaining_fraction: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reset_ms: Option<Millis>,
    /// The bridge-priced reference USD capacity; on forecast windows (5h, weekly, daily, monthly) only.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub baseline_cap_usd: Option<f64>,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct QuotaPool {
    pub id: String,
    pub label: String,
    /// Set on a model-scoped pool (Claude's `Fable`).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
    pub buckets: Vec<QuotaBucket>,
    /// False for a model-scoped pool already inside the agent's general pool (left out of summaries).
    pub counts_in_summary: bool,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct QuotaInfo {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub plan_tier: Option<String>,
    pub pools: Vec<QuotaPool>,
    pub fetched_at: Millis,
}

/// The `quota` push: an agent has a new reading.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct QuotaPush {
    pub agent_id: String,
    pub quota: QuotaInfo,
}

/// `bridge/quota` params: the agent's reading, read again unless the last one is under two minutes old (`force`: always).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct QuotaParams {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub force: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

/// The `bridge/quota` result: the reading, and why there is no fresh one (the last one, if any, still comes).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct QuotaResult {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub quota: Option<QuotaInfo>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}
