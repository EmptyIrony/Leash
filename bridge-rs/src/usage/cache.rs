//! What a conversation has in its provider's prompt cache, and what its next message costs with and without it.
//!
//! The clock starts at the last model request of the main conversation (a subagent has a cache of its own) and every
//! request that hits the cache starts it over. Claude Code says how long its cache is kept (`cache_creation`: 1 h for a
//! subscription's main conversation, 5 min otherwise); Antigravity does not, so its time is a cautious guess.

use super::extract::TokenBreakdown;
use super::pricing::{ModelPrice, PricingTable};
use super::UsageStore;
use crate::protocol::{self, ContextCompaction, PromptCache};
use rusqlite::{params, OptionalExtension};

pub const MINUTE_MS: u64 = 60_000;
pub const HOUR_MS: u64 = 60 * MINUTE_MS;
/// Gemini keeps an implicit cache for up to a day or two but may drop it earlier.
pub const GEMINI_TTL_MS: u64 = 6 * HOUR_MS;
/// A smaller difference between a hit and a miss is not worth a word above the composer.
const NOTABLE_USD: f64 = 0.10;
const SAVED_MIN_USD: f64 = 0.01;

pub(super) const SCHEMA_SQL: &str = "
CREATE TABLE IF NOT EXISTS prompt_cache (
    agent TEXT NOT NULL,
    session_id TEXT NOT NULL,
    at INTEGER NOT NULL,
    ttl_ms INTEGER NOT NULL,
    assumed INTEGER NOT NULL,
    tokens INTEGER NOT NULL,
    model TEXT NOT NULL,
    model_option TEXT NOT NULL,
    noted_at INTEGER NOT NULL,
    PRIMARY KEY (agent, session_id)
);
CREATE TABLE IF NOT EXISTS idle_compactions (
    agent TEXT NOT NULL,
    session_id TEXT NOT NULL,
    compaction TEXT NOT NULL,
    PRIMARY KEY (agent, session_id)
);
";

/// Where a hub learns how long its agent's cache is kept.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum CachePolicy {
    /// Nothing is said about this agent's cache.
    #[default]
    Off,
    /// Claude Code: from the raw usage of each model request.
    Reported,
    /// The provider does not say: this long (ms).
    Assumed(u64),
}

/// The last model request of a conversation, as far as its cache goes.
#[derive(Clone, Debug, PartialEq)]
pub struct CacheNote {
    /// When the request was made (bridge ms).
    pub at: u64,
    pub ttl_ms: u64,
    pub assumed: bool,
    /// The prompt it sent: what the next message reads again.
    pub tokens: u64,
    pub model: String,
    /// The model the conversation was set to: another one has no cache of it.
    pub model_option: String,
    /// When its turn ended: a conversation changed after that went on somewhere else.
    pub noted_at: u64,
}

/// How long the cache a Claude request wrote is kept; None when it wrote none (a pure hit keeps the time it had).
pub fn reported_ttl_ms(usage: &TokenBreakdown) -> Option<u64> {
    if usage.cached_write_1h_tokens > 0 { Some(HOUR_MS) }
    else if usage.cached_write_5m_tokens > 0 { Some(5 * MINUTE_MS) }
    else { None }
}

fn write_rate(p: &ModelPrice, ttl_ms: u64) -> f64 {
    if ttl_ms >= HOUR_MS { p.cache_write_1h.unwrap_or(p.cache_write) } else { p.cache_write_5m.unwrap_or(p.cache_write) }
}

/// The price of the context alone, read from the cache and sent anew. The rest of the message costs the same either way.
fn context_cost(p: &ModelPrice, note: &CacheNote) -> (f64, f64) {
    let one = TokenBreakdown { is_single_call: true, ..Default::default() };
    let hit = TokenBreakdown { cached_read_tokens: note.tokens, ..one.clone() };
    let miss = if note.assumed {
        TokenBreakdown { input_tokens: note.tokens, ..one }
    } else if note.ttl_ms >= HOUR_MS {
        TokenBreakdown { cached_write_tokens: note.tokens, cached_write_1h_tokens: note.tokens, ..one }
    } else {
        TokenBreakdown { cached_write_tokens: note.tokens, cached_write_5m_tokens: note.tokens, ..one }
    };
    (p.cost_usd(&hit), p.cost_usd(&miss))
}

fn micros(usd: f64) -> f64 { (usd * 1_000_000.0).round() / 1_000_000.0 }

impl UsageStore {
    /// What the apps show for `note`; None when the model has no price or its cache no discount.
    pub fn price_cache(&self, agent: &str, session_id: &str, note: &CacheNote) -> Option<PromptCache> {
        let g = self.0.lock().unwrap();
        let pricing = PricingTable::load_with_cache(g.pricing_path.as_deref(), g.pricing_cache_path.as_deref());
        let (hit, miss) = context_cost(&pricing.lookup(&note.model)?, note);
        if miss <= hit { return None; }
        // what this conversation's turns in Leash read from the cache instead of sending it anew, less what writing it cost
        let mut saved = 0.0;
        let rows: rusqlite::Result<Vec<(String, i64, i64)>> = (|| {
            let mut q = g.conn.prepare_cached(
                "SELECT m.model, SUM(m.cached_read_tokens), SUM(m.cached_write_tokens)
                 FROM usage_turns t JOIN usage_models m ON m.turn_id = t.id
                 WHERE t.agent = ?1 AND t.session_id = ?2 AND t.source = 'acp' GROUP BY m.model",
            )?;
            let rows = q.query_map(params![agent, session_id], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?;
            rows.collect()
        })();
        for (model, read, written) in rows.unwrap_or_default() {
            let Some(p) = pricing.lookup(&model) else { continue };
            saved += read as f64 * (p.input - p.cache_read) - written as f64 * (write_rate(&p, note.ttl_ms) - p.input).max(0.0);
        }
        saved /= 1_000_000.0;
        Some(PromptCache {
            expires_at: note.at + note.ttl_ms,
            ttl_ms: note.ttl_ms,
            assumed: note.assumed,
            context_tokens: note.tokens,
            hit_usd: micros(hit),
            miss_usd: micros(miss),
            notable: miss - hit >= NOTABLE_USD,
            saved_usd: (saved >= SAVED_MIN_USD).then(|| micros(saved)),
        })
    }

    /// Keep `note` across bridge restarts; None forgets it.
    pub fn save_cache_note(&self, agent: &str, session_id: &str, note: Option<&CacheNote>) {
        let g = self.0.lock().unwrap();
        let r = match note {
            Some(n) => g.conn.execute(
                "INSERT OR REPLACE INTO prompt_cache (agent, session_id, at, ttl_ms, assumed, tokens, model, model_option, noted_at)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
                params![agent, session_id, n.at as i64, n.ttl_ms as i64, n.assumed, n.tokens as i64, n.model, n.model_option, n.noted_at as i64],
            ),
            None => g.conn.execute("DELETE FROM prompt_cache WHERE agent = ?1 AND session_id = ?2", params![agent, session_id]),
        };
        if let Err(e) = r { (g.log)(format!("usage: prompt cache note not saved: {}", e)); }
    }

    /// Keep a compaction nobody has written after yet (the agent's replay leaves it out); None forgets it.
    pub fn save_compaction(&self, agent: &str, session_id: &str, compaction: Option<&ContextCompaction>) {
        let g = self.0.lock().unwrap();
        let r = match compaction {
            Some(c) => g.conn.execute(
                "INSERT OR REPLACE INTO idle_compactions (agent, session_id, compaction) VALUES (?1, ?2, ?3)",
                params![agent, session_id, protocol::to_value(c).to_json()],
            ),
            None => g.conn.execute("DELETE FROM idle_compactions WHERE agent = ?1 AND session_id = ?2", params![agent, session_id]),
        };
        if let Err(e) = r { (g.log)(format!("usage: compaction not saved: {}", e)); }
    }

    pub fn compaction(&self, agent: &str, session_id: &str) -> Option<ContextCompaction> {
        let g = self.0.lock().unwrap();
        let text: String = g.conn
            .query_row("SELECT compaction FROM idle_compactions WHERE agent = ?1 AND session_id = ?2", params![agent, session_id], |r| r.get(0))
            .optional().ok().flatten()?;
        protocol::from_value(&crate::json::parse(&text).ok()?).ok()
    }

    pub fn cache_note(&self, agent: &str, session_id: &str) -> Option<CacheNote> {
        let g = self.0.lock().unwrap();
        g.conn
            .query_row(
                "SELECT at, ttl_ms, assumed, tokens, model, model_option, noted_at FROM prompt_cache WHERE agent = ?1 AND session_id = ?2",
                params![agent, session_id],
                |r| Ok(CacheNote {
                    at: r.get::<_, i64>(0)? as u64, ttl_ms: r.get::<_, i64>(1)? as u64, assumed: r.get(2)?, tokens: r.get::<_, i64>(3)? as u64,
                    model: r.get(4)?, model_option: r.get(5)?, noted_at: r.get::<_, i64>(6)? as u64,
                }),
            )
            .optional()
            .ok()
            .flatten()
    }
}
