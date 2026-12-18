//! Incremental local JSONL usage scanner for Claude Code (`~/.claude/projects/**/*.jsonl`)
//! and Codex (`~/.codex/sessions/**/*.jsonl`), modeled after `ccusage` with SQLite-backed
//! `(mtime, size, byte_offset)` cursors and idempotent deduplication.

use super::budget::parse_iso_ms;
use super::extract::TokenBreakdown;
use crate::json::{self, Value};
use crate::platform::{self, Platform};
use rusqlite::{params, Connection, OptionalExtension};
use std::collections::HashSet;
use std::fs::File;
use std::io::{BufRead, BufReader, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

#[derive(Clone, Debug, Default)]
pub struct JsonlScanConfig {
    pub claude_projects_dirs: Vec<String>,
    pub codex_sessions_dirs: Vec<String>,
}

impl JsonlScanConfig {
    pub fn disabled() -> Self {
        Self::default()
    }

    pub fn is_enabled(&self) -> bool {
        !self.claude_projects_dirs.is_empty() || !self.codex_sessions_dirs.is_empty()
    }

    /// Standard local Claude Code & Codex transcript directories (respecting `CLAUDE_CONFIG_DIR` / `CODEX_HOME`).
    pub fn default_local() -> Self {
        let pl = Platform::current();
        let home = platform::home_dir();
        let mut claude_dirs = Vec::new();
        let mut seen = HashSet::new();
        let mut push_unique = |target: &mut Vec<String>, p: String| {
            if !p.is_empty() && seen.insert(p.clone()) {
                target.push(p);
            }
        };

        if let Ok(raw) = std::env::var("CLAUDE_CONFIG_DIR") {
            for part in raw.split(',').map(str::trim).filter(|s| !s.is_empty()) {
                push_unique(&mut claude_dirs, platform::join(pl, &[part, "projects"]));
            }
        }
        if claude_dirs.is_empty() && !home.is_empty() {
            push_unique(&mut claude_dirs, platform::join(pl, &[&home, ".claude", "projects"]));
            push_unique(&mut claude_dirs, platform::join(pl, &[&home, ".config", "claude", "projects"]));
        }

        let mut codex_dirs = Vec::new();
        if let Ok(raw) = std::env::var("CODEX_HOME") {
            let trimmed = raw.trim();
            if !trimmed.is_empty() {
                push_unique(&mut codex_dirs, platform::join(pl, &[trimmed, "sessions"]));
            }
        }
        if codex_dirs.is_empty() && !home.is_empty() {
            push_unique(&mut codex_dirs, platform::join(pl, &[&home, ".codex", "sessions"]));
        }

        JsonlScanConfig { claude_projects_dirs: claude_dirs, codex_sessions_dirs: codex_dirs }
    }
}

#[derive(Clone, Debug, Default)]
pub struct ScanSummary {
    pub files_scanned: usize,
    pub rows_upserted: usize,
}

#[derive(Clone, Debug, Default)]
struct FileCursor {
    mtime_ms: i64,
    file_size: i64,
    byte_offset: u64,
    session_id: Option<String>,
    current_model: Option<String>,
    current_cwd: Option<String>,
    last_total_tokens: u64,
    last_total_input: u64,
    last_total_output: u64,
    last_total_cached: u64,
    last_total_cache_write: u64,
}

#[derive(Clone, Debug)]
struct ParsedEntry<'a> {
    ext_key: String,
    ts: u64,
    agent: &'a str,
    session_id: String,
    cwd: Option<String>,
    model: String,
    tokens: TokenBreakdown,
    reported_cost_usd: Option<f64>,
}

pub fn scan_all(conn: &mut Connection, cfg: &JsonlScanConfig) -> rusqlite::Result<ScanSummary> {
    let mut summary = ScanSummary::default();
    if !cfg.is_enabled() {
        return Ok(summary);
    }

    let mut files: Vec<(&'static str, PathBuf)> = Vec::new();
    for dir in &cfg.claude_projects_dirs {
        collect_jsonl_files(Path::new(dir), "claude", &mut files);
    }
    for dir in &cfg.codex_sessions_dirs {
        collect_jsonl_files(Path::new(dir), "codex", &mut files);
    }

    for (agent, path) in files {
        let Ok(meta) = std::fs::metadata(&path) else { continue };
        if !meta.is_file() {
            continue;
        }
        let file_size = meta.len() as i64;
        if file_size == 0 {
            continue;
        }
        let mtime_ms = meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
            .map(|d| d.as_millis() as i64)
            .unwrap_or(0);
        let path_str = path.to_string_lossy().to_string();

        let prev = load_cursor(conn, &path_str)?;
        if let Some(ref c) = prev {
            if c.mtime_ms == mtime_ms && c.file_size == file_size {
                continue;
            }
        }

        let mut cursor = match prev {
            Some(c) if (file_size as u64) >= c.byte_offset => c,
            _ => FileCursor::default(),
        };

        let entries = match agent {
            "claude" => parse_claude_incremental(&path, &path_str, &mut cursor),
            "codex" => parse_codex_incremental(&path, &path_str, &mut cursor),
            _ => continue,
        };
        let Ok(entries) = entries else { continue };

        cursor.mtime_ms = mtime_ms;
        cursor.file_size = file_size;
        summary.files_scanned += 1;

        let tx = conn.transaction()?;
        for e in &entries {
            if upsert_jsonl_entry(&tx, e)? {
                summary.rows_upserted += 1;
            }
        }
        save_cursor(&tx, &path_str, agent, &cursor)?;
        tx.commit()?;
    }

    Ok(summary)
}

fn collect_jsonl_files(dir: &Path, agent: &'static str, out: &mut Vec<(&'static str, PathBuf)>) {
    let Ok(rd) = std::fs::read_dir(dir) else { return };
    for entry in rd.flatten() {
        let p = entry.path();
        if p.is_dir() {
            collect_jsonl_files(&p, agent, out);
        } else if p.extension().and_then(|s| s.to_str()) == Some("jsonl") {
            out.push((agent, p));
        }
    }
}

fn load_cursor(conn: &Connection, path: &str) -> rusqlite::Result<Option<FileCursor>> {
    conn.query_row(
        "SELECT mtime_ms, file_size, byte_offset, session_id, current_model, current_cwd,
                last_total_tokens, last_total_input, last_total_output, last_total_cached, last_total_cache_write
         FROM usage_jsonl_files WHERE path = ?1",
        params![path],
        |r| {
            Ok(FileCursor {
                mtime_ms: r.get(0)?,
                file_size: r.get(1)?,
                byte_offset: r.get::<_, i64>(2)?.max(0) as u64,
                session_id: r.get(3)?,
                current_model: r.get(4)?,
                current_cwd: r.get(5)?,
                last_total_tokens: r.get::<_, i64>(6)?.max(0) as u64,
                last_total_input: r.get::<_, i64>(7)?.max(0) as u64,
                last_total_output: r.get::<_, i64>(8)?.max(0) as u64,
                last_total_cached: r.get::<_, i64>(9)?.max(0) as u64,
                last_total_cache_write: r.get::<_, i64>(10)?.max(0) as u64,
            })
        },
    )
    .optional()
}

fn save_cursor(
    tx: &rusqlite::Transaction<'_>,
    path: &str,
    agent: &str,
    c: &FileCursor,
) -> rusqlite::Result<()> {
    tx.execute(
        "INSERT INTO usage_jsonl_files
         (path, agent, mtime_ms, file_size, byte_offset, session_id, current_model, current_cwd,
          last_total_tokens, last_total_input, last_total_output, last_total_cached, last_total_cache_write)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13)
         ON CONFLICT(path) DO UPDATE SET
          mtime_ms = excluded.mtime_ms,
          file_size = excluded.file_size,
          byte_offset = excluded.byte_offset,
          session_id = excluded.session_id,
          current_model = excluded.current_model,
          current_cwd = excluded.current_cwd,
          last_total_tokens = excluded.last_total_tokens,
          last_total_input = excluded.last_total_input,
          last_total_output = excluded.last_total_output,
          last_total_cached = excluded.last_total_cached,
          last_total_cache_write = excluded.last_total_cache_write",
        params![
            path,
            agent,
            c.mtime_ms,
            c.file_size,
            c.byte_offset as i64,
            c.session_id,
            c.current_model,
            c.current_cwd,
            c.last_total_tokens as i64,
            c.last_total_input as i64,
            c.last_total_output as i64,
            c.last_total_cached as i64,
            c.last_total_cache_write as i64,
        ],
    )?;
    Ok(())
}

fn upsert_jsonl_entry(tx: &rusqlite::Transaction<'_>, e: &ParsedEntry<'_>) -> rusqlite::Result<bool> {
    let existing: Option<(i64, i64, i64)> = tx
        .query_row(
            "SELECT t.id, COALESCE(m.output_tokens, 0), COALESCE(m.total_tokens, 0)
             FROM usage_turns t
             LEFT JOIN usage_models m ON m.turn_id = t.id
             WHERE t.agent = ?1 AND t.ext_key = ?2
             LIMIT 1",
            params![e.agent, e.ext_key],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional()?;

    let new_out = e.tokens.output_tokens as i64;
    let new_tot = e.tokens.effective_total_tokens() as i64;

    if let Some((turn_id, prev_out, prev_tot)) = existing {
        // Streaming messages can emit multiple lines with the same (message.id, requestId);
        // keep whichever has greater output/total tokens so partial chunks converge to the final count.
        if new_out < prev_out || (new_out == prev_out && new_tot <= prev_tot) {
            return Ok(false);
        }
        tx.execute(
            "UPDATE usage_turns
             SET ts = ?1, cwd = COALESCE(?2, cwd), reported_cost_usd = COALESCE(?3, reported_cost_usd)
             WHERE id = ?4",
            params![
                e.ts as i64,
                e.cwd.as_deref().filter(|s| !s.is_empty()),
                e.reported_cost_usd.filter(|x| x.is_finite() && *x >= 0.0),
                turn_id,
            ],
        )?;
        tx.execute("DELETE FROM usage_models WHERE turn_id = ?1", params![turn_id])?;
        insert_model_row(tx, turn_id, &e.model, &e.tokens)?;
        return Ok(true);
    }

    tx.execute(
        "INSERT INTO usage_turns
         (ts, agent, session_id, cwd, kind, reported_cost_usd, session_cost_usd, duration_ms, source, ext_key)
         VALUES (?1, ?2, ?3, ?4, 'api_call', ?5, NULL, NULL, 'jsonl', ?6)",
        params![
            e.ts as i64,
            e.agent,
            e.session_id,
            e.cwd.as_deref().filter(|s| !s.is_empty()),
            e.reported_cost_usd.filter(|x| x.is_finite() && *x >= 0.0),
            e.ext_key,
        ],
    )?;
    let turn_id = tx.last_insert_rowid();
    insert_model_row(tx, turn_id, &e.model, &e.tokens)?;
    Ok(true)
}

fn insert_model_row(
    tx: &rusqlite::Transaction<'_>,
    turn_id: i64,
    model: &str,
    tokens: &TokenBreakdown,
) -> rusqlite::Result<()> {
    tx.execute(
        "INSERT INTO usage_models
         (turn_id, model, input_tokens, cached_read_tokens, cached_write_tokens,
          cached_write_5m_tokens, cached_write_1h_tokens, output_tokens, thought_tokens,
          total_tokens, thought_separate, is_single_call)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)",
        params![
            turn_id,
            model,
            tokens.input_tokens as i64,
            tokens.cached_read_tokens as i64,
            tokens.cached_write_tokens as i64,
            tokens.cached_write_5m_tokens as i64,
            tokens.cached_write_1h_tokens as i64,
            tokens.output_tokens as i64,
            tokens.thought_tokens as i64,
            tokens.effective_total_tokens() as i64,
            if tokens.thought_separate { 1i64 } else { 0i64 },
            if tokens.is_single_call { 1i64 } else { 0i64 },
        ],
    )?;
    Ok(())
}

fn fnv1a_hex(s: &str) -> String {
    let mut h: u64 = 0xcbf29ce484222325;
    for b in s.as_bytes() {
        h ^= *b as u64;
        h = h.wrapping_mul(0x100000001b3);
    }
    format!("{:016x}", h)
}

fn file_stem_or_hash(path: &Path, path_str: &str) -> String {
    path.file_stem()
        .and_then(|s| s.to_str())
        .filter(|s| !s.is_empty())
        .map(String::from)
        .unwrap_or_else(|| fnv1a_hex(path_str))
}

/// Extract trailing UUID from Codex rollout filenames like `rollout-2026-12-18T08-30-21-01a2868e-980b-73a2-a680-65a40494767e.jsonl`.
fn codex_stem_session_id(path: &Path, path_str: &str) -> String {
    let stem = file_stem_or_hash(path, path_str);
    if stem.len() >= 36 {
        let tail = &stem[stem.len() - 36..];
        let b = tail.as_bytes();
        if b[8] == b'-' && b[13] == b'-' && b[18] == b'-' && b[23] == b'-' {
            return tail.to_string();
        }
    }
    stem
}

fn parse_claude_incremental(
    path: &Path,
    path_str: &str,
    cursor: &mut FileCursor,
) -> std::io::Result<Vec<ParsedEntry<'static>>> {
    let mut file = File::open(path)?;
    file.seek(SeekFrom::Start(cursor.byte_offset))?;
    let mut reader = BufReader::new(file);
    let mut out = Vec::new();
    let mut line = String::new();
    let mut offset = cursor.byte_offset;
    let fallback_sid = file_stem_or_hash(path, path_str);
    let file_hash = fnv1a_hex(path_str);

    loop {
        line.clear();
        let n = reader.read_line(&mut line)?;
        if n == 0 {
            break;
        }
        // Wait for newline before advancing offset so partially flushed lines at EOF aren't lost.
        if !line.ends_with('\n') {
            break;
        }
        let line_start = offset;
        offset += n as u64;

        if !line.contains("\"usage\"") {
            continue;
        }
        let Ok(d) = json::parse(&line) else { continue };
        let msg = d.get("message");
        if !msg.is_object() {
            continue;
        }
        let usage = msg.get("usage");
        if !usage.is_object() {
            continue;
        }
        let model = msg.get("model").as_str().unwrap_or("").trim();
        if model.is_empty() || model == "<synthetic>" {
            continue;
        }
        let Some(ts) = d.get("timestamp").as_str().and_then(parse_iso_ms) else {
            continue;
        };

        let base_tokens = TokenBreakdown::from_value(usage);
        let session_id = d
            .get("sessionId")
            .as_str()
            .or_else(|| d.get("session_id").as_str())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or(&fallback_sid)
            .to_string();
        let cwd = d.get("cwd").as_str().map(str::trim).filter(|s| !s.is_empty()).map(String::from);
        let reported_cost_usd = d.get("costUSD").as_f64().filter(|c| c.is_finite() && *c >= 0.0);

        let msg_id = msg.get("id").as_str().unwrap_or("").trim();
        let req_id = d.get("requestId").as_str().unwrap_or("").trim();
        let base_ext_key = if !msg_id.is_empty() && !req_id.is_empty() {
            format!("claude:{}:{}", msg_id, req_id)
        } else if !msg_id.is_empty() {
            format!("claude:msg:{}", msg_id)
        } else if let Some(uuid) = d.get("uuid").as_str().map(str::trim).filter(|s| !s.is_empty()) {
            format!("claude:uuid:{}", uuid)
        } else {
            format!("claude:off:{}:{}", file_hash, line_start)
        };

        cursor.session_id = Some(session_id.clone());
        cursor.current_model = Some(model.to_string());
        if cwd.is_some() {
            cursor.current_cwd = cwd.clone();
        }

        let iterations = usage.get("iterations").items();
        if !iterations.is_empty() {
            let advisor_fallback = d.get("advisorModel").as_str().map(str::trim).filter(|s| !s.is_empty());
            let last_primary_idx = iterations
                .iter()
                .rposition(|it| it.get("type").as_str() != Some("advisor_message"));
            for (idx, it) in iterations.iter().enumerate() {
                if !it.is_object() {
                    continue;
                }
                let mut iter_tokens = TokenBreakdown::from_value(it);
                iter_tokens.thought_separate = false;
                iter_tokens.is_single_call = true;
                if Some(idx) == last_primary_idx && iter_tokens.thought_tokens == 0 {
                    iter_tokens.thought_tokens = base_tokens.thought_tokens;
                }
                if iter_tokens.is_empty() {
                    continue;
                }
                let is_advisor = it.get("type").as_str() == Some("advisor_message");
                let iter_model = it
                    .get("model")
                    .as_str()
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .or_else(|| if is_advisor { advisor_fallback } else { None })
                    .unwrap_or(model);
                let ext_key = if idx == 0 {
                    base_ext_key.clone()
                } else {
                    format!("{}:i{}", base_ext_key, idx)
                };
                out.push(ParsedEntry {
                    ext_key,
                    ts,
                    agent: "claude",
                    session_id: session_id.clone(),
                    cwd: cwd.clone(),
                    model: iter_model.to_string(),
                    tokens: iter_tokens,
                    reported_cost_usd: if iterations.len() == 1 { reported_cost_usd } else { None },
                });
            }
        } else {
            let mut tokens = base_tokens;
            tokens.thought_separate = false;
            tokens.is_single_call = true;
            if tokens.is_empty() {
                continue;
            }
            out.push(ParsedEntry {
                ext_key: base_ext_key,
                ts,
                agent: "claude",
                session_id,
                cwd,
                model: model.to_string(),
                tokens,
                reported_cost_usd,
            });
        }
    }

    cursor.byte_offset = offset;
    Ok(out)
}

fn parse_codex_incremental(
    path: &Path,
    path_str: &str,
    cursor: &mut FileCursor,
) -> std::io::Result<Vec<ParsedEntry<'static>>> {
    let mut file = File::open(path)?;
    file.seek(SeekFrom::Start(cursor.byte_offset))?;
    let mut reader = BufReader::new(file);
    let mut out = Vec::new();
    let mut line = String::new();
    let mut offset = cursor.byte_offset;
    let fallback_sid = codex_stem_session_id(path, path_str);
    let file_hash = fnv1a_hex(path_str);

    loop {
        line.clear();
        let n = reader.read_line(&mut line)?;
        if n == 0 {
            break;
        }
        if !line.ends_with('\n') {
            break;
        }
        let line_start = offset;
        offset += n as u64;

        let interesting = line.contains("\"token_count\"")
            || line.contains("\"turn_context\"")
            || line.contains("\"session_meta\"");
        if !interesting {
            continue;
        }
        let Ok(d) = json::parse(&line) else { continue };
        let kind = d.get("type").as_str().unwrap_or("");
        let payload = d.get("payload");
        if !payload.is_object() {
            continue;
        }

        match kind {
            "session_meta" => {
                if let Some(id) = payload
                    .get("id")
                    .as_str()
                    .or_else(|| payload.get("session_id").as_str())
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                {
                    cursor.session_id = Some(id.to_string());
                }
                if let Some(cwd) = payload.get("cwd").as_str().map(str::trim).filter(|s| !s.is_empty()) {
                    cursor.current_cwd = Some(cwd.to_string());
                }
                if let Some(m) = payload.get("model").as_str().map(str::trim).filter(|s| !s.is_empty()) {
                    cursor.current_model = Some(m.to_string());
                }
            }
            "turn_context" => {
                if let Some(m) = payload
                    .get("model")
                    .as_str()
                    .or_else(|| payload.at(&["collaboration_mode", "settings", "model"]).as_str())
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                {
                    cursor.current_model = Some(m.to_string());
                }
                if let Some(cwd) = payload.get("cwd").as_str().map(str::trim).filter(|s| !s.is_empty()) {
                    cursor.current_cwd = Some(cwd.to_string());
                }
            }
            "event_msg" if payload.get("type").as_str() == Some("token_count") => {
                let info = payload.get("info");
                if !info.is_object() {
                    continue;
                }
                let Some(ts) = d.get("timestamp").as_str().and_then(parse_iso_ms) else {
                    continue;
                };

                let tot = info.get("total_token_usage");
                let has_tot = tot.is_object();
                let t_in = if has_tot { codex_u64(tot, &["input_tokens"]) } else { 0 };
                let t_cr = if has_tot { codex_u64(tot, &["cached_input_tokens", "cache_read_input_tokens"]) } else { 0 };
                let t_cw = if has_tot { codex_u64(tot, &["cache_write_input_tokens", "cache_creation_input_tokens"]) } else { 0 };
                let t_out = if has_tot { codex_u64(tot, &["output_tokens"]) } else { 0 };
                let t_tot = if has_tot { codex_u64(tot, &["total_tokens"]) } else { 0 };

                // Skip duplicate consecutive snapshots with identical cumulative counters
                if has_tot
                    && t_tot > 0
                    && t_tot == cursor.last_total_tokens
                    && t_in == cursor.last_total_input
                    && t_out == cursor.last_total_output
                    && t_cr == cursor.last_total_cached
                    && t_cw == cursor.last_total_cache_write
                {
                    continue;
                }

                let last = info.get("last_token_usage");
                let tokens = if last.is_object() {
                    let raw_in = codex_u64(last, &["input_tokens"]);
                    let cr = codex_u64(last, &["cached_input_tokens", "cache_read_input_tokens"]);
                    let cw = codex_u64(last, &["cache_write_input_tokens", "cache_creation_input_tokens"]);
                    let out_tok = codex_u64(last, &["output_tokens"]);
                    let thought = codex_u64(last, &["reasoning_output_tokens", "reasoning_tokens"]);
                    // In Codex JSONL `input_tokens` includes `cached_input_tokens` (`input + output == total`).
                    let uncached = raw_in.saturating_sub(cr);
                    let eff_total = uncached
                        .saturating_add(cr)
                        .saturating_add(cw)
                        .saturating_add(out_tok);
                    TokenBreakdown {
                        input_tokens: uncached,
                        cached_read_tokens: cr,
                        cached_write_tokens: cw,
                        cached_write_5m_tokens: 0,
                        cached_write_1h_tokens: 0,
                        output_tokens: out_tok,
                        thought_tokens: thought,
                        total_tokens: eff_total,
                        thought_separate: false,
                        is_single_call: true,
                    }
                } else if has_tot && t_tot > cursor.last_total_tokens {
                    let d_in = t_in.saturating_sub(cursor.last_total_input);
                    let d_cr = t_cr.saturating_sub(cursor.last_total_cached);
                    let d_cw = t_cw.saturating_sub(cursor.last_total_cache_write);
                    let d_out = t_out.saturating_sub(cursor.last_total_output);
                    let uncached = d_in.saturating_sub(d_cr);
                    let eff_total = uncached
                        .saturating_add(d_cr)
                        .saturating_add(d_cw)
                        .saturating_add(d_out);
                    TokenBreakdown {
                        input_tokens: uncached,
                        cached_read_tokens: d_cr,
                        cached_write_tokens: d_cw,
                        cached_write_5m_tokens: 0,
                        cached_write_1h_tokens: 0,
                        output_tokens: d_out,
                        thought_tokens: 0,
                        total_tokens: eff_total,
                        thought_separate: false,
                        is_single_call: true,
                    }
                } else {
                    TokenBreakdown::default()
                };

                if has_tot {
                    cursor.last_total_tokens = t_tot;
                    cursor.last_total_input = t_in;
                    cursor.last_total_output = t_out;
                    cursor.last_total_cached = t_cr;
                    cursor.last_total_cache_write = t_cw;
                }

                if tokens.is_empty() {
                    continue;
                }

                let session_id = cursor.session_id.clone().unwrap_or_else(|| fallback_sid.clone());
                let model = info
                    .get("model")
                    .as_str()
                    .or_else(|| cursor.current_model.as_deref())
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .unwrap_or("unknown")
                    .to_string();

                out.push(ParsedEntry {
                    ext_key: format!("codex:{}:{}", file_hash, line_start),
                    ts,
                    agent: "codex",
                    session_id,
                    cwd: cursor.current_cwd.clone(),
                    model,
                    tokens,
                    reported_cost_usd: None,
                });
            }
            _ => {}
        }
    }

    cursor.byte_offset = offset;
    Ok(out)
}

fn codex_u64(v: &Value, keys: &[&str]) -> u64 {
    for k in keys {
        if let Some(n) = v.get(k).as_u64() {
            return n;
        }
    }
    0
}

pub fn remote_path_prefix(agent_id: &str) -> String {
    format!("remote:{}:", agent_id)
}

/// Load persisted remote file cursors for `agent_id` as a JSON map `{ "<remotePath>": { ... } }`
/// ready to send on stdin to `helper.mjs usage-scan`.
pub fn load_remote_cursors(conn: &Connection, agent_id: &str) -> rusqlite::Result<Value> {
    let prefix = remote_path_prefix(agent_id);
    let mut stmt = conn.prepare(
        "SELECT path, mtime_ms, file_size, byte_offset, session_id, current_model, current_cwd,
                last_total_tokens, last_total_input, last_total_output, last_total_cached, last_total_cache_write
         FROM usage_jsonl_files
         WHERE substr(path, 1, length(?1)) = ?1",
    )?;
    let mut map = Value::object();
    let mut rows = stmt.query(params![prefix.as_str()])?;
    while let Some(r) = rows.next()? {
        let full_path: String = r.get(0)?;
        let Some(raw_path) = full_path.strip_prefix(&prefix) else { continue };
        let mut item = obj! {
            "mtimeMs" => r.get::<_, i64>(1)?.max(0) as u64,
            "size" => r.get::<_, i64>(2)?.max(0) as u64,
            "offset" => r.get::<_, i64>(3)?.max(0) as u64,
            "lastTotalTokens" => r.get::<_, i64>(7)?.max(0) as u64,
            "lastTotalInput" => r.get::<_, i64>(8)?.max(0) as u64,
            "lastTotalOutput" => r.get::<_, i64>(9)?.max(0) as u64,
            "lastTotalCached" => r.get::<_, i64>(10)?.max(0) as u64,
            "lastTotalCacheWrite" => r.get::<_, i64>(11)?.max(0) as u64,
        };
        if let Some(sid) = r.get::<_, Option<String>>(4)? {
            item.set("sessionId", sid);
        }
        if let Some(m) = r.get::<_, Option<String>>(5)? {
            item.set("model", m);
        }
        if let Some(c) = r.get::<_, Option<String>>(6)? {
            item.set("cwd", c);
        }
        map.set(raw_path, item);
    }
    Ok(map)
}

/// Atomically upsert sanitized entries and updated cursors returned by remote `helper.mjs usage-scan`.
/// Returns `(ScanSummary, has_more)`.
pub fn ingest_remote_scan(
    conn: &mut Connection,
    agent_id: &str,
    resp: &Value,
) -> rusqlite::Result<(ScanSummary, bool)> {
    let prefix = remote_path_prefix(agent_id);
    let files_scanned = resp.get("filesScanned").as_u64().unwrap_or(0) as usize;
    let has_more = resp.get("hasMore").as_bool().unwrap_or(false);
    let mut rows_upserted = 0usize;

    let tx = conn.transaction()?;
    for item in resp.get("entries").items() {
        let ext_key = item.get("extKey").as_str().unwrap_or("").trim();
        let Some(ts) = item.get("ts").as_u64() else { continue };
        let model = item.get("model").as_str().unwrap_or("").trim();
        if ext_key.is_empty() || model.is_empty() {
            continue;
        }
        let mut tokens = TokenBreakdown::from_value(item.get("tokens"));
        tokens.thought_separate = false;
        tokens.is_single_call = true;
        if tokens.is_empty() {
            continue;
        }
        let session_id = item.get("sessionId").as_str().unwrap_or("").trim().to_string();
        let cwd = item.get("cwd").as_str().map(str::trim).filter(|s| !s.is_empty()).map(String::from);
        let reported_cost_usd = item.get("reportedCostUsd").as_f64().filter(|c| c.is_finite() && *c >= 0.0);

        let entry = ParsedEntry {
            ext_key: ext_key.to_string(),
            ts,
            agent: agent_id,
            session_id,
            cwd,
            model: model.to_string(),
            tokens,
            reported_cost_usd,
        };
        if upsert_jsonl_entry(&tx, &entry)? {
            rows_upserted += 1;
        }
    }

    if let Some(cursors) = resp.get("cursors").as_object() {
        for (raw_path, cv) in cursors.iter() {
            if raw_path.is_empty() || !cv.is_object() {
                continue;
            }
            let c = FileCursor {
                mtime_ms: cv.get("mtimeMs").as_u64().unwrap_or(0) as i64,
                file_size: cv.get("size").as_u64().unwrap_or(0) as i64,
                byte_offset: cv.get("offset").as_u64().unwrap_or(0),
                session_id: cv.get("sessionId").as_str().map(String::from),
                current_model: cv.get("model").as_str().map(String::from),
                current_cwd: cv.get("cwd").as_str().map(String::from),
                last_total_tokens: cv.get("lastTotalTokens").as_u64().unwrap_or(0),
                last_total_input: cv.get("lastTotalInput").as_u64().unwrap_or(0),
                last_total_output: cv.get("lastTotalOutput").as_u64().unwrap_or(0),
                last_total_cached: cv.get("lastTotalCached").as_u64().unwrap_or(0),
                last_total_cache_write: cv.get("lastTotalCacheWrite").as_u64().unwrap_or(0),
            };
            let prefixed = format!("{}{}", prefix, raw_path);
            save_cursor(&tx, &prefixed, agent_id, &c)?;
        }
    }
    tx.commit()?;

    Ok((ScanSummary { files_scanned, rows_upserted }, has_more))
}
