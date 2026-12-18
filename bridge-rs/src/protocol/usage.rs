//! `bridge/usage` (the usage report, with each harness's quota windows) and `bridge/usageBudget`.
//! `usage_changed` (a push with no fields) tells the apps to ask `bridge/usage` again.

use super::{Count, Millis};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use typeshare_annotation::typeshare;

/// The window a usage report covers.
#[typeshare(swift = "CaseIterable")]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum UsagePeriod {
    #[serde(rename = "today")]
    Today,
    #[serde(rename = "7d")]
    Days7,
    #[serde(rename = "30d")]
    Days30,
    #[serde(rename = "month")]
    Month,
    #[serde(rename = "all")]
    All,
}

/// How long each chart bucket of a report is.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum UsageGranularity {
    Hour,
    Day,
    Month,
}

/// Where a model's cost comes from: the agent's own figure, the bridge's price table, both, or neither.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum UsageCostSource {
    Reported,
    Estimated,
    Mixed,
    Unpriced,
}

/// Where a quota window's USD capacity comes from: the user's override, the bridge's calibration, or its table.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum QuotaCapSource {
    Custom,
    Observed,
    Baseline,
}

/// `bridge/usageBudget`: set a window's USD capacity (`custom`, with `usd`) or go back to the bridge's (`auto`).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum QuotaBudgetMode {
    Custom,
    Auto,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct UsageTotals {
    pub turns: Count,
    pub cost_usd: f64,
    pub reported_cost_usd: f64,
    pub estimated_cost_usd: f64,
    /// Spent outside Leash (the agents' own CLIs / IDEs), read from their local transcripts.
    pub external_cost_usd: f64,
    pub external_tokens: Count,
    pub external_turns: Count,
    pub input_tokens: Count,
    pub cached_read_tokens: Count,
    pub cached_write_tokens: Count,
    pub output_tokens: Count,
    pub thought_tokens: Count,
    pub total_tokens: Count,
    /// Models with no price, sorted.
    pub unpriced_models: Vec<String>,
}

/// The same length of time just before the report's (absent for `all`).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UsagePrevious {
    pub cost_usd: f64,
    pub total_tokens: Count,
    pub turns: Count,
}

/// One chart bar: an hour (`today`), a day, or a month (`all` over 90 days), in the bridge's local time.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UsageBucket {
    /// `HH:00`, `YYYY-MM-DD` or `YYYY-MM`.
    pub key: String,
    /// Short axis tag: `HH`, `MM/DD` or `YYYY/MM`.
    pub label: String,
    pub start_ms: Millis,
    pub end_ms: Millis,
    pub cost_usd: f64,
    pub input_tokens: Count,
    pub cached_read_tokens: Count,
    pub cached_write_tokens: Count,
    pub output_tokens: Count,
    pub thought_tokens: Count,
    pub total_tokens: Count,
    pub turns: Count,
    /// USD by agent id.
    #[typeshare(serialized_as = "HashMap<String, f64>")]
    pub by_agent: BTreeMap<String, f64>,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UsageAgentRow {
    pub agent: String,
    pub label: String,
    pub cost_usd: f64,
    pub reported_cost_usd: f64,
    pub estimated_cost_usd: f64,
    pub external_cost_usd: f64,
    pub external_tokens: Count,
    pub external_turns: Count,
    pub turns: Count,
    pub input_tokens: Count,
    pub cached_read_tokens: Count,
    pub cached_write_tokens: Count,
    pub output_tokens: Count,
    pub thought_tokens: Count,
    pub total_tokens: Count,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UsageModelRow {
    pub model: String,
    pub agent: String,
    pub cost_usd: f64,
    pub cost_source: UsageCostSource,
    pub turns: Count,
    pub external_turns: Count,
    pub input_tokens: Count,
    pub cached_read_tokens: Count,
    pub cached_write_tokens: Count,
    pub output_tokens: Count,
    pub thought_tokens: Count,
    pub total_tokens: Count,
}

/// One quota window of one pool of one harness (5h, weekly, daily, monthly), with what was spent in it and the
/// window's USD capacity. Harnesses without a live quota reading get rolling 5h and weekly ledger windows.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct QuotaWindowTelemetry {
    /// `<agent>:<poolId>:<window>`, also the `bridge/usageBudget` key.
    pub key: String,
    pub agent: String,
    pub agent_label: String,
    pub pool_id: String,
    pub pool_label: String,
    /// `5h`, `weekly`, `daily` or `monthly`.
    pub window: String,
    pub window_duration_ms: Millis,
    pub window_start_ms: Millis,
    pub has_live_quota: bool,
    pub window_spend_usd: f64,
    pub window_tokens: Count,
    pub window_turns: Count,
    pub estimated_cap_usd: f64,
    pub baseline_cap_usd: f64,
    pub cap_source: QuotaCapSource,
    /// False for a model-scoped pool already inside the harness's general pool.
    pub counts_in_summary: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub plan_tier: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pool_model: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub remaining_fraction: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reset_ms: Option<Millis>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub implied_cap_usd: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub observed_cap_usd: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub observed_samples: Option<Count>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub custom_cap_usd: Option<f64>,
    /// Ledger windows only: the first turn inside the window.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub first_turn_ms: Option<Millis>,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct UsagePricingStatus {
    /// When the LiteLLM price cache was last synced; absent when it never was.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cache_synced_at: Option<Millis>,
    pub cached_models: Count,
}

/// The `bridge/usage` result.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UsageReport {
    pub period: UsagePeriod,
    pub from_ms: Millis,
    pub to_ms: Millis,
    /// The bridge's IANA zone (bucket boundaries are its local time).
    pub timezone: String,
    pub granularity: UsageGranularity,
    pub generated_at: Millis,
    pub totals: UsageTotals,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub previous: Option<UsagePrevious>,
    pub buckets: Vec<UsageBucket>,
    pub by_agent: Vec<UsageAgentRow>,
    pub by_model: Vec<UsageModelRow>,
    pub quota_windows: Vec<QuotaWindowTelemetry>,
    pub pricing: UsagePricingStatus,
}

/// `bridge/usage` params.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UsageQueryParams {
    pub period: UsagePeriod,
    /// Only this agent's usage.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

/// `bridge/usageBudget` params.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UsageBudgetParams {
    /// A `QuotaWindowTelemetry.key`.
    pub key: String,
    pub mode: QuotaBudgetMode,
    /// Required for `custom`.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub usd: Option<f64>,
}

/// `bridge/usageBudget` result: the window's override now (`usd` absent in `auto`).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UsageBudgetResult {
    pub key: String,
    pub mode: QuotaBudgetMode,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub usd: Option<f64>,
}
