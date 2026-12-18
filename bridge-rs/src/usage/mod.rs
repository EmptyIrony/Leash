//! Real-time token and USD usage ledger backed by SQLite (`~/.leash/usage.db`, WAL mode),
//! combining live ACP turn accounting with `ccusage`-style incremental Claude/Codex JSONL ingestion
//! and optional synced LiteLLM pricing cache (`~/.leash/pricing-cache.json`).

pub mod aggregate;
pub mod budget;
pub mod bytes_per_token;
pub mod extract;
pub mod jsonl;
pub mod pricing;
pub mod pricing_sync;
pub mod speed;
#[cfg(test)]
mod tests;

pub use aggregate::Period;
pub use budget::{AgentQuotaInput, QuotaBudgetState};
pub use bytes_per_token::BytesPerToken;
pub use extract::{
    compute_session_cost_delta, extract_btw_helper_usage, extract_prompt_usage, merge_model_entries,
    resolve_session_model, usage_update_cost_usd, ModelUsageEntry, TokenBreakdown,
};
pub use jsonl::{JsonlScanConfig, ScanSummary};
pub use pricing::{CostSource, ModelPrice, PricingCacheInfo, PricingTable, TurnCostResult};
pub use pricing_sync::{PricingSyncResult, DEFAULT_LITELLM_PRICING_URL, PRICING_CACHE_TTL_MS};
pub use speed::TurnSpeedClock;

use crate::json::Value;
use crate::net::FetchFn;
use crate::platform::{self, Platform};
use crate::rt;
use rusqlite::{params, Connection, OptionalExtension};
use std::collections::HashMap;
use std::ops::Deref;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

const SCHEMA_VERSION: i32 = 3;
const JSONL_SCAN_COOLDOWN_MS: u64 = 2_000;
const REMOTE_SCAN_COOLDOWN_MS: u64 = 60_000;
const RECONCILE_SLACK_MS: u64 = 15_000;
const DEFAULT_ACP_WINDOW_MS: u64 = 60_000;
const MAX_ACP_WINDOW_MS: u64 = 3_600_000;
const MAX_REMOTE_SCAN_PAGES: usize = 25;

/// Invokes `helper.mjs usage-scan` on a remote host with stdin JSON `{ agent, cursors, maxEntries }`.
pub type RemoteScanFn = Arc<dyn Fn(Value) -> Result<Value, String> + Send + Sync>;

const SCHEMA_SQL: &str = "
PRAGMA journal_mode = WAL;
PRAGMA synchronous = NORMAL;
PRAGMA foreign_keys = ON;
PRAGMA busy_timeout = 5000;

CREATE TABLE IF NOT EXISTS usage_turns (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    ts INTEGER NOT NULL,
    agent TEXT NOT NULL,
    session_id TEXT NOT NULL,
    cwd TEXT,
    kind TEXT NOT NULL DEFAULT 'turn',
    reported_cost_usd REAL,
    session_cost_usd REAL,
    duration_ms INTEGER,
    source TEXT NOT NULL DEFAULT 'acp',
    ext_key TEXT
);

CREATE TABLE IF NOT EXISTS usage_models (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    turn_id INTEGER NOT NULL REFERENCES usage_turns(id) ON DELETE CASCADE,
    model TEXT NOT NULL,
    input_tokens INTEGER NOT NULL,
    cached_read_tokens INTEGER NOT NULL,
    cached_write_tokens INTEGER NOT NULL,
    cached_write_5m_tokens INTEGER NOT NULL DEFAULT 0,
    cached_write_1h_tokens INTEGER NOT NULL DEFAULT 0,
    output_tokens INTEGER NOT NULL,
    thought_tokens INTEGER NOT NULL,
    total_tokens INTEGER NOT NULL,
    thought_separate INTEGER NOT NULL DEFAULT 0,
    is_single_call INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS usage_jsonl_files (
    path TEXT PRIMARY KEY,
    agent TEXT NOT NULL,
    mtime_ms INTEGER NOT NULL,
    file_size INTEGER NOT NULL,
    byte_offset INTEGER NOT NULL,
    session_id TEXT,
    current_model TEXT,
    current_cwd TEXT,
    last_total_tokens INTEGER NOT NULL DEFAULT 0,
    last_total_input INTEGER NOT NULL DEFAULT 0,
    last_total_output INTEGER NOT NULL DEFAULT 0,
    last_total_cached INTEGER NOT NULL DEFAULT 0,
    last_total_cache_write INTEGER NOT NULL DEFAULT 0
);

CREATE INDEX IF NOT EXISTS idx_usage_turns_ts ON usage_turns(ts);
CREATE INDEX IF NOT EXISTS idx_usage_turns_agent_ts ON usage_turns(agent, ts);
CREATE INDEX IF NOT EXISTS idx_usage_turns_session ON usage_turns(agent, session_id, ts DESC, id DESC);
CREATE INDEX IF NOT EXISTS idx_usage_models_turn ON usage_models(turn_id);
";

const V2_INDEX_SQL: &str = "
CREATE UNIQUE INDEX IF NOT EXISTS idx_usage_turns_ext_key ON usage_turns(agent, ext_key) WHERE ext_key IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_usage_turns_source_agent_ts ON usage_turns(source, agent, ts);
";

#[derive(Clone, Debug, PartialEq)]
pub struct UsageRecord {
    pub ts: u64,
    pub agent: String,
    pub session_id: String,
    pub cwd: Option<String>,
    /// "turn", "turn_partial", "btw", or "api_call" (JSONL)
    pub kind: String,
    pub models: Vec<ModelUsageEntry>,
    /// Wire-reported exact USD delta for this turn (e.g. Claude Code SDK delta or `/btw` total_cost_usd).
    pub reported_cost_usd: Option<f64>,
    /// Cumulative session USD reported on the wire at the end of this turn (persisted so restarts keep the baseline).
    pub session_cost_usd: Option<f64>,
    pub duration_ms: Option<u64>,
}

/// Persisted record with provenance metadata used by reconciliation & aggregation.
#[derive(Clone, Debug, PartialEq)]
pub struct StoredRecord {
    pub record: UsageRecord,
    /// `"acp"` (live bridge turn / `/btw`) or `"jsonl"` (local CLI transcript entry)
    pub source: String,
    /// True when this entry came from an external CLI/IDE turn outside any Leash ACP turn window.
    pub is_external: bool,
}

impl Deref for StoredRecord {
    type Target = UsageRecord;
    fn deref(&self) -> &Self::Target {
        &self.record
    }
}

struct RemoteScanner {
    agent_id: String,
    /// `"claude"` or `"codex"`
    agent_kind: String,
    runner: RemoteScanFn,
    last_scan_ms: u64,
    unsupported: bool,
}

struct Inner {
    conn: Connection,
    pricing_path: Option<String>,
    pricing_cache_path: Option<String>,
    budgets_path: Option<String>,
    budgets: QuotaBudgetState,
    jsonl_config: JsonlScanConfig,
    last_jsonl_scan_ms: u64,
    remote_scanners: Vec<RemoteScanner>,
    remote_sync_inflight: Arc<AtomicBool>,
    on_usage_changed: Option<Arc<dyn Fn() + Send + Sync>>,
    log: crate::hub::LogFn,
}

#[derive(Clone)]
pub struct UsageStore(Arc<Mutex<Inner>>);

fn table_has_column(conn: &Connection, table: &str, col: &str) -> rusqlite::Result<bool> {
    let mut stmt = conn.prepare(&format!("PRAGMA table_info({})", table))?;
    let mut rows = stmt.query([])?;
    while let Some(r) = rows.next()? {
        let name: String = r.get(1)?;
        if name == col {
            return Ok(true);
        }
    }
    Ok(false)
}

fn init_db(conn: &Connection) -> rusqlite::Result<()> {
    conn.execute_batch(SCHEMA_SQL)?;
    // Safe idempotent migration for pre-existing v1 databases on disk.
    if !table_has_column(conn, "usage_turns", "source")? {
        conn.execute("ALTER TABLE usage_turns ADD COLUMN source TEXT NOT NULL DEFAULT 'acp'", [])?;
    }
    if !table_has_column(conn, "usage_turns", "ext_key")? {
        conn.execute("ALTER TABLE usage_turns ADD COLUMN ext_key TEXT", [])?;
    }
    if !table_has_column(conn, "usage_models", "cached_write_5m_tokens")? {
        conn.execute("ALTER TABLE usage_models ADD COLUMN cached_write_5m_tokens INTEGER NOT NULL DEFAULT 0", [])?;
    }
    if !table_has_column(conn, "usage_models", "cached_write_1h_tokens")? {
        conn.execute("ALTER TABLE usage_models ADD COLUMN cached_write_1h_tokens INTEGER NOT NULL DEFAULT 0", [])?;
    }
    if !table_has_column(conn, "usage_models", "is_single_call")? {
        conn.execute("ALTER TABLE usage_models ADD COLUMN is_single_call INTEGER NOT NULL DEFAULT 0", [])?;
    }
    conn.execute_batch(V2_INDEX_SQL)?;

    let ver: i32 = conn.pragma_query_value(None, "user_version", |r| r.get(0))?;
    // Upgrading v2 -> v3: reset only JSONL cache/cursors so Claude `usage.iterations` (advisor_message &
    // per-iteration 5m/1h cache splits) re-ingest cleanly while preserving all ACP turns and baselines.
    if ver == 2 {
        conn.execute("DELETE FROM usage_turns WHERE source = 'jsonl'", [])?;
        conn.execute("DELETE FROM usage_jsonl_files", [])?;
    }
    if ver < SCHEMA_VERSION {
        conn.pragma_update(None, "user_version", SCHEMA_VERSION)?;
    }
    Ok(())
}

impl UsageStore {
    /// Open (or create) `~/.leash/usage.db` in WAL mode without external JSONL scanning
    /// (keeps unit tests isolated; production `serve` calls `open_with_jsonl`).
    pub fn open(state_dir: Option<&str>, log: crate::hub::LogFn) -> Self {
        Self::open_with_jsonl(state_dir, JsonlScanConfig::disabled(), log)
    }

    /// Open (or create) `~/.leash/usage.db` with optional Claude/Codex local JSONL scanning.
    pub fn open_with_jsonl(
        state_dir: Option<&str>,
        jsonl_config: JsonlScanConfig,
        log: crate::hub::LogFn,
    ) -> Self {
        let pl = Platform::current();
        let pricing_path = state_dir.map(|d| platform::join(pl, &[d, "pricing.json"]));
        let pricing_cache_path = state_dir.map(|d| platform::join(pl, &[d, "pricing-cache.json"]));
        let budgets_path = state_dir.map(|d| platform::join(pl, &[d, "quota-budgets.json"]));
        let budgets = QuotaBudgetState::load(budgets_path.as_deref());
        let conn = match state_dir {
            Some(dir) => {
                let _ = std::fs::create_dir_all(dir);
                let db_path = platform::join(pl, &[dir, "usage.db"]);
                match Connection::open(&db_path) {
                    Ok(c) => {
                        #[cfg(unix)]
                        {
                            use std::os::unix::fs::PermissionsExt;
                            let _ = std::fs::set_permissions(&db_path, std::fs::Permissions::from_mode(0o600));
                        }
                        if let Err(e) = init_db(&c) {
                            (log)(format!("usage: sqlite init {} failed ({}); using in-memory fallback", db_path, e));
                            let mem = Connection::open_in_memory().expect("in-memory sqlite");
                            let _ = init_db(&mem);
                            mem
                        } else {
                            c
                        }
                    }
                    Err(e) => {
                        (log)(format!("usage: open {} failed ({}); using in-memory fallback", db_path, e));
                        let mem = Connection::open_in_memory().expect("in-memory sqlite");
                        let _ = init_db(&mem);
                        mem
                    }
                }
            }
            None => {
                let mem = Connection::open_in_memory().expect("in-memory sqlite");
                init_db(&mem).expect("init in-memory sqlite");
                mem
            }
        };
        UsageStore(Arc::new(Mutex::new(Inner {
            conn,
            pricing_path,
            pricing_cache_path,
            budgets_path,
            budgets,
            jsonl_config,
            last_jsonl_scan_ms: 0,
            remote_scanners: Vec::new(),
            remote_sync_inflight: Arc::new(AtomicBool::new(false)),
            on_usage_changed: None,
            log,
        })))
    }

    /// In-memory SQLite store (used in unit tests without touching disk).
    pub fn memory() -> Self {
        Self::open(None, Arc::new(|_| {}))
    }

    /// In-memory SQLite store wired to custom JSONL directories (used in unit tests).
    pub fn memory_with_jsonl(jsonl_config: JsonlScanConfig) -> Self {
        Self::open_with_jsonl(None, jsonl_config, Arc::new(|_| {}))
    }

    /// Register a callback invoked whenever background sync ingests new usage rows (e.g. to broadcast `usage_changed`).
    pub fn set_on_change(&self, cb: Arc<dyn Fn() + Send + Sync>) {
        self.0.lock().unwrap().on_usage_changed = Some(cb);
    }

    /// Register a remote host's `helper.mjs usage-scan` runner (e.g. SSH Claude Code / Codex host).
    pub fn register_remote_scanner(&self, agent_id: String, agent_kind: String, runner: RemoteScanFn) {
        let mut g = self.0.lock().unwrap();
        g.remote_scanners.retain(|s| s.agent_id != agent_id);
        g.remote_scanners.push(RemoteScanner {
            agent_id,
            agent_kind,
            runner,
            last_scan_ms: 0,
            unsupported: false,
        });
    }

    /// Run a paginated incremental scan on a single remote host without holding the SQLite lock during SSH I/O.
    pub fn sync_remote_jsonl(
        &self,
        agent_id: &str,
        agent_kind: &str,
        runner: &RemoteScanFn,
    ) -> Result<ScanSummary, String> {
        let mut total = ScanSummary::default();
        for _ in 0..MAX_REMOTE_SCAN_PAGES {
            let cursors = {
                let g = self.0.lock().unwrap();
                jsonl::load_remote_cursors(&g.conn, agent_id)
                    .map_err(|e| format!("load remote cursors: {}", e))?
            };
            let req = obj! {
                "agent" => agent_kind,
                "cursors" => cursors,
                "maxEntries" => 4000u64,
            };
            let resp = (runner)(req)?;
            let (page, has_more) = {
                let mut g = self.0.lock().unwrap();
                jsonl::ingest_remote_scan(&mut g.conn, agent_id, &resp)
                    .map_err(|e| format!("ingest remote scan: {}", e))?
            };
            total.files_scanned += page.files_scanned;
            total.rows_upserted += page.rows_upserted;
            if !has_more || page.files_scanned == 0 {
                break;
            }
        }
        {
            let mut g = self.0.lock().unwrap();
            if let Some(sc) = g.remote_scanners.iter_mut().find(|x| x.agent_id == agent_id) {
                sc.last_scan_ms = rt::now_ms();
            }
        }
        Ok(total)
    }

    /// Scan all registered remote hosts incrementally; returns total rows upserted.
    pub fn sync_all_remotes(&self) -> usize {
        let targets: Vec<(String, String, RemoteScanFn)> = {
            let g = self.0.lock().unwrap();
            g.remote_scanners
                .iter()
                .filter(|s| !s.unsupported)
                .map(|s| (s.agent_id.clone(), s.agent_kind.clone(), s.runner.clone()))
                .collect()
        };
        if targets.is_empty() {
            return 0;
        }
        let mut total_rows = 0usize;
        for (agent_id, agent_kind, runner) in targets {
            let now = rt::now_ms();
            match self.sync_remote_jsonl(&agent_id, &agent_kind, &runner) {
                Ok(s) => {
                    let mut g = self.0.lock().unwrap();
                    if let Some(sc) = g.remote_scanners.iter_mut().find(|x| x.agent_id == agent_id) {
                        sc.last_scan_ms = now;
                    }
                    total_rows += s.rows_upserted;
                }
                Err(e) => {
                    let mut g = self.0.lock().unwrap();
                    let log = g.log.clone();
                    if e.contains("unknown helper command") || e.contains("-32601") {
                        if let Some(sc) = g.remote_scanners.iter_mut().find(|x| x.agent_id == agent_id) {
                            sc.unsupported = true;
                            sc.last_scan_ms = now;
                        }
                        drop(g);
                        (log)(format!("usage: remote {} helper does not support usage-scan yet (update remote bridge/remote/helper.mjs); using ACP only", agent_id));
                    } else {
                        if let Some(sc) = g.remote_scanners.iter_mut().find(|x| x.agent_id == agent_id) {
                            sc.last_scan_ms = now;
                        }
                        drop(g);
                        (log)(format!("usage: remote {} jsonl scan skipped ({})", agent_id, e));
                    }
                }
            }
        }
        total_rows
    }

    /// Explicitly run an incremental scan of configured Claude/Codex JSONL transcript directories.
    pub fn sync_jsonl(&self) -> ScanSummary {
        let mut g = self.0.lock().unwrap();
        let cfg = g.jsonl_config.clone();
        if !cfg.is_enabled() {
            return ScanSummary::default();
        }
        g.last_jsonl_scan_ms = rt::now_ms();
        match jsonl::scan_all(&mut g.conn, &cfg) {
            Ok(s) => s,
            Err(e) => {
                (g.log)(format!("usage: jsonl scan failed: {}", e));
                ScanSummary::default()
            }
        }
    }

    /// Sync remote LiteLLM pricing into `~/.leash/pricing-cache.json` without holding the SQLite lock during HTTP.
    pub fn sync_pricing(
        &self,
        fetch: &FetchFn,
        url: Option<&str>,
        force: bool,
    ) -> Result<PricingSyncResult, String> {
        let cache_path = {
            let g = self.0.lock().unwrap();
            g.pricing_cache_path.clone()
        };
        let Some(path) = cache_path else {
            return Err("pricing cache unavailable for in-memory usage store".into());
        };
        pricing_sync::sync_remote_pricing(fetch, &path, url, rt::now_ms(), force)
    }

    /// Look up the last persisted cumulative wire cost for `(agent, session_id)` via `idx_usage_turns_session`.
    pub fn session_cost_baseline(&self, agent: &str, session_id: &str) -> Option<f64> {
        if session_id.is_empty() {
            return None;
        }
        let g = self.0.lock().unwrap();
        g.conn
            .query_row(
                "SELECT session_cost_usd FROM usage_turns
                 WHERE agent = ?1 AND session_id = ?2 AND session_cost_usd IS NOT NULL
                 ORDER BY ts DESC, id DESC LIMIT 1",
                params![agent, session_id],
                |row| row.get::<_, f64>(0),
            )
            .optional()
            .ok()
            .flatten()
            .filter(|v| v.is_finite() && *v >= 0.0)
    }

    /// Atomically persist a completed (or partial) ACP turn or `/btw` into SQLite and return the computed turn USD + total tokens.
    pub fn record(&self, rec: UsageRecord) -> Option<(f64, u64)> {
        if rec.models.is_empty() {
            return None;
        }
        let mut g = self.0.lock().unwrap();
        let pricing = PricingTable::load_with_cache(
            g.pricing_path.as_deref(),
            g.pricing_cache_path.as_deref(),
        );
        let cost = pricing.price_turn(&rec.models, rec.reported_cost_usd).total_cost_usd;
        let total_tokens: u64 = rec.models.iter().map(|m| m.tokens.effective_total_tokens()).sum();

        let res: rusqlite::Result<()> = (|| {
            let tx = g.conn.transaction()?;
            tx.execute(
                "INSERT INTO usage_turns
                 (ts, agent, session_id, cwd, kind, reported_cost_usd, session_cost_usd, duration_ms, source, ext_key)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, 'acp', NULL)",
                params![
                    rec.ts as i64,
                    rec.agent,
                    rec.session_id,
                    rec.cwd.as_deref().filter(|s| !s.is_empty()),
                    rec.kind,
                    rec.reported_cost_usd.filter(|x| x.is_finite() && *x >= 0.0),
                    rec.session_cost_usd.filter(|x| x.is_finite() && *x >= 0.0),
                    rec.duration_ms.map(|d| d as i64),
                ],
            )?;
            let turn_id = tx.last_insert_rowid();
            {
                let mut stmt = tx.prepare_cached(
                    "INSERT INTO usage_models
                     (turn_id, model, input_tokens, cached_read_tokens, cached_write_tokens,
                      cached_write_5m_tokens, cached_write_1h_tokens, output_tokens, thought_tokens,
                      total_tokens, thought_separate, is_single_call)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)",
                )?;
                for m in &rec.models {
                    stmt.execute(params![
                        turn_id,
                        m.model,
                        m.tokens.input_tokens as i64,
                        m.tokens.cached_read_tokens as i64,
                        m.tokens.cached_write_tokens as i64,
                        m.tokens.cached_write_5m_tokens as i64,
                        m.tokens.cached_write_1h_tokens as i64,
                        m.tokens.output_tokens as i64,
                        m.tokens.thought_tokens as i64,
                        m.tokens.effective_total_tokens() as i64,
                        if m.tokens.thought_separate { 1i64 } else { 0i64 },
                        if m.tokens.is_single_call { 1i64 } else { 0i64 },
                    ])?;
                }
            }
            tx.commit()?;
            Ok(())
        })();

        if let Err(e) = res {
            (g.log)(format!("usage: sqlite insert failed: {}", e));
            return None;
        }
        Some((cost, total_tokens))
    }

    /// Query aggregated usage for `bridge/usage` using an indexed time-range scan in SQLite.
    pub fn query(&self, params_val: &Value, agent_labels: &HashMap<String, String>) -> Value {
        let mut agents: Vec<AgentQuotaInput> = agent_labels
            .iter()
            .map(|(id, label)| AgentQuotaInput { id: id.clone(), label: label.clone(), quota: Value::Null })
            .collect();
        agents.sort_by(|a, b| a.id.cmp(&b.id));
        self.query_with_quotas(params_val, &agents)
    }

    /// Query aggregated usage plus per-harness quota window telemetry & dynamic USD capacity estimates.
    pub fn query_with_quotas(&self, params_val: &Value, agents: &[AgentQuotaInput]) -> Value {
        let period = Period::parse(params_val.get("period").str_or("7d"));
        let agent_filter = params_val.get("agent").as_str().filter(|s| !s.is_empty());
        let now_ms = params_val.get("nowMs").as_u64().unwrap_or_else(rt::now_ms);
        let mut g = self.0.lock().unwrap();

        // Incrementally ingest any newly written local Claude/Codex JSONL entries (throttled to 2s).
        let wall = rt::now_ms();
        if g.jsonl_config.is_enabled() && wall.saturating_sub(g.last_jsonl_scan_ms) >= JSONL_SCAN_COOLDOWN_MS {
            let cfg = g.jsonl_config.clone();
            g.last_jsonl_scan_ms = wall;
            if let Err(e) = jsonl::scan_all(&mut g.conn, &cfg) {
                (g.log)(format!("usage: jsonl scan failed: {}", e));
            }
        }

        // Non-blocking on-demand remote JSONL refresh (throttled to 60s, never blocks bridge/usage).
        let need_remote = g
            .remote_scanners
            .iter()
            .any(|s| !s.unsupported && wall.saturating_sub(s.last_scan_ms) >= REMOTE_SCAN_COOLDOWN_MS);
        let remote_inflight = if need_remote
            && g.remote_sync_inflight
                .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
                .is_ok()
        {
            Some((g.remote_sync_inflight.clone(), g.on_usage_changed.clone()))
        } else {
            None
        };

        let pricing = PricingTable::load_with_cache(
            g.pricing_path.as_deref(),
            g.pricing_cache_path.as_deref(),
        );

        let earliest_ts = if period == Period::All {
            query_earliest_ts(&g.conn, agent_filter)
        } else {
            None
        };
        let (from_ms, to_ms) = aggregate::query_window(period, now_ms, earliest_ts);
        let quota_from_ms = budget::required_lookback_ms(agents, now_ms);
        let scan_from = from_ms.min(quota_from_ms).saturating_sub(DEFAULT_ACP_WINDOW_MS);
        let scan_to = to_ms.max(now_ms.saturating_add(1)).saturating_add(RECONCILE_SLACK_MS);

        let raw_records = match load_records_in_range(&g.conn, scan_from, scan_to, agent_filter) {
            Ok(r) => r,
            Err(e) => {
                (g.log)(format!("usage: sqlite query failed: {}", e));
                Vec::new()
            }
        };
        let records = reconcile_records(raw_records);

        let agent_labels: HashMap<String, String> = agents
            .iter()
            .map(|a| (a.id.clone(), a.label.clone()))
            .collect();
        let mut report = aggregate::aggregate(&records, &pricing, &agent_labels, period, agent_filter, now_ms);

        let (quota_windows, dirty) = budget::build_quota_windows(
            agents,
            &records,
            &pricing,
            &mut g.budgets,
            agent_filter,
            now_ms,
        );
        if dirty {
            if let Err(e) = g.budgets.save(g.budgets_path.as_deref()) {
                (g.log)(format!("usage: save quota budgets failed: {}", e));
            }
        }
        report.set("quotaWindows", quota_windows);
        let cache_info = pricing.cache_info();
        report.set(
            "pricing",
            obj! {
                "cacheSyncedAt" => cache_info.synced_at.map(Value::from).unwrap_or(Value::Null),
                "cachedModels" => cache_info.model_count as u64,
            },
        );
        drop(g);
        if let Some((inflight, on_change)) = remote_inflight {
            let store = self.clone();
            rt::spawn("usage-remote-sync", move || {
                let added = store.sync_all_remotes();
                inflight.store(false, Ordering::SeqCst);
                if added > 0 {
                    if let Some(cb) = on_change {
                        cb();
                    }
                }
            });
        }
        report
    }

    /// Update or reset a harness/pool/window USD capacity override (`bridge/usageBudget`).
    pub fn set_quota_budget(
        &self,
        key: &str,
        mode: &str,
        usd: Option<f64>,
        now_ms: u64,
    ) -> Result<Value, String> {
        let mut g = self.0.lock().unwrap();
        let normalized_mode = mode.trim().to_lowercase();
        if normalized_mode == "auto" || normalized_mode == "reset" {
            g.budgets.set_auto(key);
        } else if normalized_mode == "custom" {
            let val = usd.ok_or_else(|| "usd is required for custom mode".to_string())?;
            g.budgets.set_custom(key, val, now_ms)?;
        } else {
            return Err(format!("unknown mode: {}", mode));
        }
        g.budgets.save(g.budgets_path.as_deref())?;
        let active_usd = g.budgets.overrides.get(key.trim()).map(|o| o.usd);
        Ok(obj! {
            "ok" => true,
            "key" => key.trim(),
            "mode" => if active_usd.is_some() { "custom" } else { "auto" },
            "usd" => active_usd.map(Value::from).unwrap_or(Value::Null),
        })
    }

    pub fn len(&self) -> usize {
        let g = self.0.lock().unwrap();
        g.conn
            .query_row("SELECT COUNT(*) FROM usage_turns", [], |r| r.get::<_, i64>(0))
            .map(|n| n.max(0) as usize)
            .unwrap_or(0)
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }
}

/// Reconcile live ACP records with local JSONL single-call records without double-counting:
/// - `/btw` ACP records are always retained (they run in throwaway forks outside main session JSONL).
/// - When a `(agent, session_id)` has JSONL API calls overlapping an ACP turn's window, the finer-grained
///   JSONL entries supersede that ACP turn (preserving single-call >200K tiering & 5m/1h cache split)
///   and are attributed as Leash-originated (`is_external = false`).
/// - JSONL entries outside any Leash ACP turn window are retained and marked `is_external = true`.
/// - ACP turns without overlapping JSONL entries (e.g. `agy`, remote hosts, or tests) are retained verbatim.
pub fn reconcile_records(raw: Vec<StoredRecord>) -> Vec<StoredRecord> {
    let has_jsonl = raw.iter().any(|r| r.source == "jsonl");
    if !has_jsonl {
        return raw;
    }

    let mut acp_windows: HashMap<(String, String), Vec<(u64, u64)>> = HashMap::new();
    let mut jsonl_ts_by_sess: HashMap<(String, String), Vec<u64>> = HashMap::new();

    for r in &raw {
        let key = (r.agent.clone(), r.session_id.clone());
        if r.source == "jsonl" {
            jsonl_ts_by_sess.entry(key).or_default().push(r.ts);
        } else if r.kind != "btw" && !r.session_id.is_empty() {
            let dur = r
                .duration_ms
                .unwrap_or(DEFAULT_ACP_WINDOW_MS)
                .min(MAX_ACP_WINDOW_MS);
            let start = r.ts.saturating_sub(dur).saturating_sub(RECONCILE_SLACK_MS);
            let end = r.ts.saturating_add(RECONCILE_SLACK_MS);
            acp_windows.entry(key).or_default().push((start, end));
        }
    }

    let mut out = Vec::with_capacity(raw.len());
    for mut r in raw {
        if r.source == "jsonl" {
            let key = (r.agent.clone(), r.session_id.clone());
            let inside_leash_turn = acp_windows
                .get(&key)
                .is_some_and(|wins| wins.iter().any(|&(s, e)| r.ts >= s && r.ts <= e));
            r.is_external = !inside_leash_turn;
            out.push(r);
        } else if r.kind == "btw" || r.session_id.is_empty() {
            r.is_external = false;
            out.push(r);
        } else {
            let key = (r.agent.clone(), r.session_id.clone());
            let dur = r
                .duration_ms
                .unwrap_or(DEFAULT_ACP_WINDOW_MS)
                .min(MAX_ACP_WINDOW_MS);
            let start = r.ts.saturating_sub(dur).saturating_sub(RECONCILE_SLACK_MS);
            let end = r.ts.saturating_add(RECONCILE_SLACK_MS);
            let superseded = jsonl_ts_by_sess
                .get(&key)
                .is_some_and(|ts_list| ts_list.iter().any(|&t| t >= start && t <= end));
            if !superseded {
                r.is_external = false;
                out.push(r);
            }
        }
    }
    out.sort_by_key(|r| r.ts);
    out
}

fn query_earliest_ts(conn: &Connection, agent_filter: Option<&str>) -> Option<u64> {
    let ts: Option<i64> = match agent_filter {
        Some(a) => conn
            .query_row("SELECT MIN(ts) FROM usage_turns WHERE agent = ?1", params![a], |r| r.get(0))
            .optional()
            .ok()
            .flatten()
            .flatten(),
        None => conn
            .query_row("SELECT MIN(ts) FROM usage_turns", [], |r| r.get(0))
            .optional()
            .ok()
            .flatten()
            .flatten(),
    };
    ts.and_then(|v| (v >= 0).then_some(v as u64))
}

fn load_records_in_range(
    conn: &Connection,
    from_ms: u64,
    to_ms: u64,
    agent_filter: Option<&str>,
) -> rusqlite::Result<Vec<StoredRecord>> {
    let sql = if agent_filter.is_some() {
        "SELECT t.id, t.ts, t.agent, t.session_id, t.cwd, t.kind, t.reported_cost_usd, t.session_cost_usd, t.duration_ms, t.source,
                m.model, m.input_tokens, m.cached_read_tokens, m.cached_write_tokens,
                m.cached_write_5m_tokens, m.cached_write_1h_tokens,
                m.output_tokens, m.thought_tokens, m.total_tokens, m.thought_separate, m.is_single_call
         FROM usage_turns t
         JOIN usage_models m ON m.turn_id = t.id
         WHERE t.ts >= ?1 AND t.ts < ?2 AND t.agent = ?3
         ORDER BY t.ts ASC, t.id ASC, m.id ASC"
    } else {
        "SELECT t.id, t.ts, t.agent, t.session_id, t.cwd, t.kind, t.reported_cost_usd, t.session_cost_usd, t.duration_ms, t.source,
                m.model, m.input_tokens, m.cached_read_tokens, m.cached_write_tokens,
                m.cached_write_5m_tokens, m.cached_write_1h_tokens,
                m.output_tokens, m.thought_tokens, m.total_tokens, m.thought_separate, m.is_single_call
         FROM usage_turns t
         JOIN usage_models m ON m.turn_id = t.id
         WHERE t.ts >= ?1 AND t.ts < ?2
         ORDER BY t.ts ASC, t.id ASC, m.id ASC"
    };

    let mut stmt = conn.prepare(sql)?;
    let mut out: Vec<StoredRecord> = Vec::new();
    let mut last_id: Option<i64> = None;

    let mut handle_row = |row: &rusqlite::Row<'_>| -> rusqlite::Result<()> {
        let id: i64 = row.get(0)?;
        let entry = ModelUsageEntry {
            model: row.get(10)?,
            tokens: TokenBreakdown {
                input_tokens: row.get::<_, i64>(11)?.max(0) as u64,
                cached_read_tokens: row.get::<_, i64>(12)?.max(0) as u64,
                cached_write_tokens: row.get::<_, i64>(13)?.max(0) as u64,
                cached_write_5m_tokens: row.get::<_, i64>(14)?.max(0) as u64,
                cached_write_1h_tokens: row.get::<_, i64>(15)?.max(0) as u64,
                output_tokens: row.get::<_, i64>(16)?.max(0) as u64,
                thought_tokens: row.get::<_, i64>(17)?.max(0) as u64,
                total_tokens: row.get::<_, i64>(18)?.max(0) as u64,
                thought_separate: row.get::<_, i64>(19)? != 0,
                is_single_call: row.get::<_, i64>(20)? != 0,
            },
        };
        if last_id == Some(id) {
            if let Some(rec) = out.last_mut() {
                rec.record.models.push(entry);
            }
        } else {
            last_id = Some(id);
            let source: String = row.get(9)?;
            out.push(StoredRecord {
                record: UsageRecord {
                    ts: row.get::<_, i64>(1)?.max(0) as u64,
                    agent: row.get(2)?,
                    session_id: row.get(3)?,
                    cwd: row.get(4)?,
                    kind: row.get(5)?,
                    models: vec![entry],
                    reported_cost_usd: row.get(6)?,
                    session_cost_usd: row.get(7)?,
                    duration_ms: row.get::<_, Option<i64>>(8)?.map(|d| d.max(0) as u64),
                },
                is_external: source == "jsonl",
                source,
            });
        }
        Ok(())
    };

    if let Some(agent) = agent_filter {
        let mut rows = stmt.query(params![from_ms as i64, to_ms as i64, agent])?;
        while let Some(row) = rows.next()? {
            handle_row(row)?;
        }
    } else {
        let mut rows = stmt.query(params![from_ms as i64, to_ms as i64])?;
        while let Some(row) = rows.next()? {
            handle_row(row)?;
        }
    }
    Ok(out)
}
