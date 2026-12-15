//! Real-time token and USD usage ledger backed by SQLite (`~/.leash/usage.db`, WAL mode),
//! shared across all agent hubs.

pub mod aggregate;
pub mod budget;
pub mod extract;
pub mod pricing;
pub mod speed;
#[cfg(test)]
mod tests;

pub use aggregate::Period;
pub use budget::{AgentQuotaInput, QuotaBudgetState};
pub use extract::{
    compute_session_cost_delta, extract_btw_helper_usage, extract_prompt_usage, merge_model_entries,
    resolve_session_model, usage_update_cost_usd, ModelUsageEntry, TokenBreakdown,
};
pub use pricing::{CostSource, ModelPrice, PricingTable, TurnCostResult};
pub use speed::TurnSpeedClock;

use crate::json::Value;
use crate::platform::{self, Platform};
use crate::rt;
use rusqlite::{params, Connection, OptionalExtension};
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

const SCHEMA_VERSION: i32 = 1;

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
    duration_ms INTEGER
);

CREATE TABLE IF NOT EXISTS usage_models (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    turn_id INTEGER NOT NULL REFERENCES usage_turns(id) ON DELETE CASCADE,
    model TEXT NOT NULL,
    input_tokens INTEGER NOT NULL,
    cached_read_tokens INTEGER NOT NULL,
    cached_write_tokens INTEGER NOT NULL,
    output_tokens INTEGER NOT NULL,
    thought_tokens INTEGER NOT NULL,
    total_tokens INTEGER NOT NULL,
    thought_separate INTEGER NOT NULL DEFAULT 0
);

CREATE INDEX IF NOT EXISTS idx_usage_turns_ts ON usage_turns(ts);
CREATE INDEX IF NOT EXISTS idx_usage_turns_agent_ts ON usage_turns(agent, ts);
CREATE INDEX IF NOT EXISTS idx_usage_turns_session ON usage_turns(agent, session_id, ts DESC, id DESC);
CREATE INDEX IF NOT EXISTS idx_usage_models_turn ON usage_models(turn_id);
";

#[derive(Clone, Debug, PartialEq)]
pub struct UsageRecord {
    pub ts: u64,
    pub agent: String,
    pub session_id: String,
    pub cwd: Option<String>,
    /// "turn" or "btw"
    pub kind: String,
    pub models: Vec<ModelUsageEntry>,
    /// Wire-reported exact USD delta for this turn (e.g. Claude Code SDK delta or `/btw` total_cost_usd).
    pub reported_cost_usd: Option<f64>,
    /// Cumulative session USD reported on the wire at the end of this turn (persisted so restarts keep the baseline).
    pub session_cost_usd: Option<f64>,
    pub duration_ms: Option<u64>,
}

struct Inner {
    conn: Connection,
    pricing_path: Option<String>,
    budgets_path: Option<String>,
    budgets: QuotaBudgetState,
    log: crate::hub::LogFn,
}

#[derive(Clone)]
pub struct UsageStore(Arc<Mutex<Inner>>);

fn init_db(conn: &Connection) -> rusqlite::Result<()> {
    conn.execute_batch(SCHEMA_SQL)?;
    let ver: i32 = conn.pragma_query_value(None, "user_version", |r| r.get(0))?;
    if ver < SCHEMA_VERSION {
        conn.pragma_update(None, "user_version", SCHEMA_VERSION)?;
    }
    Ok(())
}

impl UsageStore {
    /// Open (or create) `~/.leash/usage.db` in WAL mode. Falls back to in-memory SQLite only if `state_dir` is `None`.
    pub fn open(state_dir: Option<&str>, log: crate::hub::LogFn) -> Self {
        let pl = Platform::current();
        let pricing_path = state_dir.map(|d| platform::join(pl, &[d, "pricing.json"]));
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
        UsageStore(Arc::new(Mutex::new(Inner { conn, pricing_path, budgets_path, budgets, log })))
    }

    /// In-memory SQLite store (used in unit tests without touching disk).
    pub fn memory() -> Self {
        Self::open(None, Arc::new(|_| {}))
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

    /// Atomically persist a completed turn or `/btw` into SQLite and return the computed turn USD + total tokens.
    pub fn record(&self, rec: UsageRecord) -> Option<(f64, u64)> {
        if rec.models.is_empty() {
            return None;
        }
        let mut g = self.0.lock().unwrap();
        let pricing = PricingTable::load(g.pricing_path.as_deref());
        let cost = pricing.price_turn(&rec.models, rec.reported_cost_usd).total_cost_usd;
        let total_tokens: u64 = rec.models.iter().map(|m| m.tokens.effective_total_tokens()).sum();

        let res: rusqlite::Result<()> = (|| {
            let tx = g.conn.transaction()?;
            tx.execute(
                "INSERT INTO usage_turns (ts, agent, session_id, cwd, kind, reported_cost_usd, session_cost_usd, duration_ms)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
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
                     (turn_id, model, input_tokens, cached_read_tokens, cached_write_tokens, output_tokens, thought_tokens, total_tokens, thought_separate)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
                )?;
                for m in &rec.models {
                    stmt.execute(params![
                        turn_id,
                        m.model,
                        m.tokens.input_tokens as i64,
                        m.tokens.cached_read_tokens as i64,
                        m.tokens.cached_write_tokens as i64,
                        m.tokens.output_tokens as i64,
                        m.tokens.thought_tokens as i64,
                        m.tokens.effective_total_tokens() as i64,
                        if m.tokens.thought_separate { 1i64 } else { 0i64 },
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
        let pricing = PricingTable::load(g.pricing_path.as_deref());

        let earliest_ts = if period == Period::All {
            query_earliest_ts(&g.conn, agent_filter)
        } else {
            None
        };
        let (from_ms, to_ms) = aggregate::query_window(period, now_ms, earliest_ts);
        let quota_from_ms = budget::required_lookback_ms(agents, now_ms);
        let scan_from = from_ms.min(quota_from_ms);
        let scan_to = to_ms.max(now_ms.saturating_add(1));

        let records = match load_records_in_range(&g.conn, scan_from, scan_to, agent_filter) {
            Ok(r) => r,
            Err(e) => {
                (g.log)(format!("usage: sqlite query failed: {}", e));
                Vec::new()
            }
        };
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
) -> rusqlite::Result<Vec<UsageRecord>> {
    let sql = if agent_filter.is_some() {
        "SELECT t.id, t.ts, t.agent, t.session_id, t.cwd, t.kind, t.reported_cost_usd, t.session_cost_usd, t.duration_ms,
                m.model, m.input_tokens, m.cached_read_tokens, m.cached_write_tokens, m.output_tokens, m.thought_tokens, m.total_tokens, m.thought_separate
         FROM usage_turns t
         JOIN usage_models m ON m.turn_id = t.id
         WHERE t.ts >= ?1 AND t.ts < ?2 AND t.agent = ?3
         ORDER BY t.ts ASC, t.id ASC, m.id ASC"
    } else {
        "SELECT t.id, t.ts, t.agent, t.session_id, t.cwd, t.kind, t.reported_cost_usd, t.session_cost_usd, t.duration_ms,
                m.model, m.input_tokens, m.cached_read_tokens, m.cached_write_tokens, m.output_tokens, m.thought_tokens, m.total_tokens, m.thought_separate
         FROM usage_turns t
         JOIN usage_models m ON m.turn_id = t.id
         WHERE t.ts >= ?1 AND t.ts < ?2
         ORDER BY t.ts ASC, t.id ASC, m.id ASC"
    };

    let mut stmt = conn.prepare(sql)?;
    let mut out: Vec<UsageRecord> = Vec::new();
    let mut last_id: Option<i64> = None;

    let mut handle_row = |row: &rusqlite::Row<'_>| -> rusqlite::Result<()> {
        let id: i64 = row.get(0)?;
        let entry = ModelUsageEntry {
            model: row.get(9)?,
            tokens: TokenBreakdown {
                input_tokens: row.get::<_, i64>(10)?.max(0) as u64,
                cached_read_tokens: row.get::<_, i64>(11)?.max(0) as u64,
                cached_write_tokens: row.get::<_, i64>(12)?.max(0) as u64,
                output_tokens: row.get::<_, i64>(13)?.max(0) as u64,
                thought_tokens: row.get::<_, i64>(14)?.max(0) as u64,
                total_tokens: row.get::<_, i64>(15)?.max(0) as u64,
                thought_separate: row.get::<_, i64>(16)? != 0,
            },
        };
        if last_id == Some(id) {
            if let Some(rec) = out.last_mut() {
                rec.models.push(entry);
            }
        } else {
            last_id = Some(id);
            out.push(UsageRecord {
                ts: row.get::<_, i64>(1)?.max(0) as u64,
                agent: row.get(2)?,
                session_id: row.get(3)?,
                cwd: row.get(4)?,
                kind: row.get(5)?,
                models: vec![entry],
                reported_cost_usd: row.get(6)?,
                session_cost_usd: row.get(7)?,
                duration_ms: row.get::<_, Option<i64>>(8)?.map(|d| d.max(0) as u64),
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
