//! What an attach sends: the log compacted (chunk runs merged, tool updates folded) and fitted under a byte budget.

use super::util::{is_tool, subagent_of, CHUNK_KINDS};
use crate::json::{Map, Value};
use crate::protocol::{BridgeNotice, LeashMeta, NoticeKind, NoticeSeverity};
use crate::text::{js_len, js_slice};
use std::collections::{HashMap, HashSet};

/// The phone's pings wait behind a frame while it downloads: an attach result stays under this.
pub const SNAPSHOT_BUDGET: usize = 2 * 1024 * 1024;
/// Default byte budget for one paged history segment (`bridge/attach` with `paged: true` and `bridge/history`).
pub const HISTORY_PAGE_BUDGET: usize = 512 * 1024;
pub const HISTORY_PAGE_MIN: usize = 64 * 1024;
pub const HISTORY_PAGE_MAX: usize = 2 * 1024 * 1024;
const LONG_TEXT: usize = 16 * 1024;
const SHORT_TEXT: usize = 300;
const MAX_SAFE_INTEGER: u64 = 9007199254740991;

#[derive(Clone, Debug)]
pub struct Ev { pub seq: u64, pub update: Value }

/// A compacted event carrying the strictly increasing `first_seq` of the earliest raw event that created it.
/// Used as a stable cursor for backward history paging even when tool_call_update folds raise `ev.seq`.
#[derive(Clone, Debug)]
pub struct CompactedEv { pub first_seq: u64, pub ev: Ev }

pub struct HistoryPage {
    pub events: Vec<Ev>,
    pub has_more: bool,
    pub oldest_cursor: Option<u64>,
}

impl Ev {
    pub fn to_value(&self) -> Value { obj! { "seq" => self.seq, "update" => self.update.clone() } }
    fn size(&self) -> usize { self.to_value().json_len() + 1 }
}

fn kb(n: usize) -> String { format!("{} KB", ((n as f64 / 1024.0).round() as i64).max(1)) }

/// The notice's `_meta.leash`: the start of the conversation (or of the subagent's) is cut off.
fn truncated(subagent: Option<&str>) -> LeashMeta {
    LeashMeta { synthetic: Some(true), history_truncated: Some(true), subagent: subagent.map(String::from), ..Default::default() }
}

/// The first event of a snapshot that lacks the start of the conversation.
pub fn truncation_marker(seq: u64) -> Ev {
    let notice = BridgeNotice { notice: NoticeKind::HistoryTruncated, severity: NoticeSeverity::Info, description: None, compaction: None };
    Ev { seq, update: notice.update(truncated(None).meta()) }
}

pub fn is_truncation_marker(e: Option<&Ev>) -> bool {
    e.is_some_and(|e| { let l = e.update.get("_meta").get("leash"); l.get("historyTruncated").truthy() && !l.get("subagent").truthy() })
}

/// Two texts of one message, where a project's prompt is concerned (`_meta.leash.project`): one follows the other without
/// an answer between them when prompts were queued, and each has its own note.
fn same_note(a: &Value, b: &Value) -> bool {
    let note = |u: &Value| u.at(&["_meta", "leash", "project"]).clone();
    let (x, y) = (note(a), note(b));
    (x.is_null() && y.is_null()) || (x == y && !a.get("messageId").is_null())
}

/// Append one event into a compacted timeline, preserving each compacted item's birth `first_seq`.
pub fn append_compacted(out: &mut Vec<CompactedEv>, tool_index: &mut HashMap<String, usize>, item: CompactedEv) {
    let CompactedEv { first_seq, ev: Ev { seq, update } } = item;
    let k = update.get("sessionUpdate").as_str().unwrap_or("").to_string();
    if CHUNK_KINDS.contains(&k.as_str()) && update.get("content").get("type").as_str() == Some("text") {
        if let Some(prev) = out.last_mut() {
            let pu = &prev.ev.update;
            if pu.get("sessionUpdate").as_str() == Some(&k) && pu.get("content").get("type").as_str() == Some("text")
                && pu.get("messageId") == update.get("messageId") && subagent_of(pu) == subagent_of(&update) && same_note(pu, &update) {
                let text = format!("{}{}", pu.get("content").get("text").to_js_string(), update.get("content").get("text").to_js_string());
                let mut content = pu.get("content").clone();
                content.set("text", text);
                prev.ev.update.set("content", content);
                prev.ev.seq = seq;
                return;
            }
        }
        out.push(CompactedEv { first_seq, ev: Ev { seq, update } });
        return;
    }
    let tid = update.get("toolCallId").to_json();
    if k == "tool_call_update" {
        if let Some(&i) = tool_index.get(&tid) {
            let target = &mut out[i].ev;
            if let Some(m) = update.as_object() {
                for (key, v) in m.iter() {
                    if key == "sessionUpdate" || v.is_null() { continue; }
                    target.update.set(key.clone(), v.clone());
                }
            }
            target.seq = target.seq.max(seq);
            return;
        }
    }
    if k == "tool_call" { tool_index.insert(tid, out.len()); }
    out.push(CompactedEv { first_seq, ev: Ev { seq, update } });
}

/// Compact a sequence of indexed events while keeping strictly monotonic `first_seq` cursors.
pub fn compact_events_indexed(events: Vec<CompactedEv>) -> Vec<CompactedEv> {
    let mut out = Vec::with_capacity(events.len());
    let mut tool_index = HashMap::new();
    for item in events { append_compacted(&mut out, &mut tool_index, item); }
    out
}

fn is_turn_start(u: &Value) -> bool {
    u.get("sessionUpdate").as_str() == Some("user_message_chunk") && !subagent_of(u).truthy()
}

/// Slice one backward page of compacted events strictly older than `before` (or from the newest end when None).
/// Always returns at least one event when any exist before `before`, prefers cutting at a top-level user turn boundary,
/// and never sheds tool outputs or drops history behind a truncation wall while older pages remain.
pub fn slice_history_page(items: &[CompactedEv], before: Option<u64>, budget: usize, archive_trimmed: bool) -> HistoryPage {
    let end = match before {
        Some(cursor) => items.partition_point(|x| x.first_seq < cursor),
        None => items.len(),
    };
    if end == 0 {
        return HistoryPage { events: Vec::new(), has_more: false, oldest_cursor: None };
    }
    let mut start = end - 1;
    let mut used = 1 + items[start].ev.size();
    while start > 0 {
        let next_sz = items[start - 1].ev.size();
        if used + next_sz > budget { break; }
        used += next_sz;
        start -= 1;
    }
    if start > 0 {
        let mut snap = None;
        let mut dropped_bytes = 0usize;
        for idx in start..end {
            if idx > start && is_turn_start(&items[idx].ev.update) {
                let kept_count = end - idx;
                let kept_bytes = used.saturating_sub(dropped_bytes);
                if kept_count >= 4 || kept_bytes * 4 >= budget {
                    snap = Some(idx);
                }
                break;
            }
            dropped_bytes += items[idx].ev.size();
        }
        if let Some(idx) = snap { start = idx; }
    }
    let has_more = start > 0;
    let oldest_cursor = if has_more { Some(items[start].first_seq) } else { None };
    let mut events: Vec<Ev> = items[start..end].iter().map(|x| x.ev.clone()).collect();
    if !has_more && archive_trimmed {
        let seq = items[start].first_seq.saturating_sub(1);
        events.insert(0, truncation_marker(seq));
    }
    HistoryPage { events, has_more, oldest_cursor }
}

/// Merge chunk runs and fold tool_call_update into their tool_call so a fresh client gets a small snapshot.
pub fn compact_events(events: Vec<Ev>) -> Vec<Ev> {
    let mut out: Vec<Ev> = Vec::with_capacity(events.len());
    let mut tool_index: HashMap<String, usize> = HashMap::new();
    for Ev { seq, update } in events {
        let k = update.get("sessionUpdate").as_str().unwrap_or("").to_string();
        if CHUNK_KINDS.contains(&k.as_str()) && update.get("content").get("type").as_str() == Some("text") {
            if let Some(prev) = out.last_mut() {
                let pu = &prev.update;
                if pu.get("sessionUpdate").as_str() == Some(&k) && pu.get("content").get("type").as_str() == Some("text")
                    && pu.get("messageId") == update.get("messageId") && subagent_of(pu) == subagent_of(&update) && same_note(pu, &update) {
                    let text = format!("{}{}", pu.get("content").get("text").to_js_string(), update.get("content").get("text").to_js_string());
                    let mut content = pu.get("content").clone();
                    content.set("text", text);
                    prev.update.set("content", content);
                    prev.seq = seq;
                    continue;
                }
            }
            out.push(Ev { seq, update });
            continue;
        }
        let tid = update.get("toolCallId").to_json();
        if k == "tool_call_update" {
            if let Some(&i) = tool_index.get(&tid) {
                let target = &mut out[i];
                if let Some(m) = update.as_object() {
                    for (key, v) in m.iter() {
                        if key == "sessionUpdate" || v.is_null() { continue; }
                        target.update.set(key.clone(), v.clone());
                    }
                }
                target.seq = target.seq.max(seq);
                continue;
            }
        }
        if k == "tool_call" { tool_index.insert(tid, out.len()); }
        out.push(Ev { seq, update });
    }
    out
}

fn cut_text(s: &str, keep: usize) -> Option<String> {
    if js_len(s) <= keep + 100 { return None; }
    let rest = js_slice(s, keep, None);
    Some(format!("{}\n… [{} more not sent to the phone]", js_slice(s, 0, Some(keep)), kb(rest.len())))
}

/// `v` with every long string in it cut to SHORT_TEXT, keys and shape kept; None when none is long.
fn short_strings(v: &Value) -> Option<Value> {
    match v {
        Value::String(s) => cut_text(s, SHORT_TEXT).map(Value::String),
        Value::Object(m) => {
            let mut out: Option<Map> = None;
            for (k, x) in m.iter() { if let Some(n) = short_strings(x) { out.get_or_insert_with(|| m.clone()).insert(k.clone(), n); } }
            out.map(Value::Object)
        }
        Value::Array(a) => {
            let mut out: Option<Vec<Value>> = None;
            for (i, x) in a.iter().enumerate() { if let Some(n) = short_strings(x) { out.get_or_insert_with(|| a.clone())[i] = n; } }
            out.map(Value::Array)
        }
        _ => None,
    }
}

fn text_block(text: String) -> Value { obj! { "type" => "content", "content" => obj! { "type" => "text", "text" => text } } }

/// A tool call's output cut to 16 KB per block.
fn cut_long_output(u: &Value) -> Option<Value> {
    if !is_tool(u) { return None; }
    let a = u.get("content").as_array()?;
    let mut changed = false;
    let content: Vec<Value> = a.iter().map(|b| {
        if b.get("type").as_str() != Some("content") || b.get("content").get("type").as_str() != Some("text") { return b.clone(); }
        let Some(t) = b.get("content").get("text").as_str() else { return b.clone() };
        if js_len(t) <= LONG_TEXT { return b.clone(); }
        changed = true;
        text_block(cut_text(t, LONG_TEXT).unwrap_or_else(|| t.to_string()))
    }).collect();
    if !changed { return None; }
    let mut out = u.clone();
    out.set("content", content);
    Some(out)
}

/// A tool call down to what its row needs: long input and output cut short, a large diff replaced by a line naming its file.
fn short_tool(u: &Value) -> Option<Value> {
    if !is_tool(u) { return None; }
    let mut out: Option<Value> = None;
    for key in ["title", "rawInput", "rawOutput", "args"] {
        if !u.has(key) { continue; }
        if let Some(n) = short_strings(u.get(key)) { out.get_or_insert_with(|| u.clone()).set(key, n); }
    }
    if let Some(a) = u.get("content").as_array() {
        let mut changed = false;
        let mut dropped: Vec<Value> = Vec::new();
        let content: Vec<Value> = a.iter().map(|b| {
            if b.get("type").as_str() == Some("diff") {
                let s = |v: &Value| if v.is_null() { 0 } else { js_len(&v.to_js_string()) };
                let length = s(b.get("oldText")) + s(b.get("newText"));
                if length <= 2 * SHORT_TEXT { return b.clone(); }
                changed = true;
                if b.get("path").truthy() { dropped.push(b.get("path").clone()); }
                let name = if b.get("path").is_null() { "a file".to_string() } else { b.get("path").to_js_string() };
                return text_block(format!("[changes to {} not sent to the phone ({})]", name, kb(length)));
            }
            if b.get("type").as_str() != Some("content") || b.get("content").get("type").as_str() != Some("text") { return b.clone(); }
            let Some(t) = b.get("content").get("text").as_str() else { return b.clone() };
            match cut_text(t, SHORT_TEXT) { Some(text) => { changed = true; text_block(text) } None => b.clone() }
        }).collect();
        if changed { out.get_or_insert_with(|| u.clone()).set("content", content); }
        let locs = u.get("locations").items();
        let known: HashSet<String> = locs.iter().map(|l| l.get("path").to_json()).collect();
        let mut seen = HashSet::new();
        let missing: Vec<Value> = dropped.into_iter().filter(|p| seen.insert(p.to_json()) && !known.contains(&p.to_json())).collect();
        if !missing.is_empty() {
            let mut all = locs.to_vec();
            all.extend(missing.into_iter().map(|p| obj! { "path" => p }));
            out.get_or_insert_with(|| u.clone()).set("locations", all);
        }
    }
    out
}

pub struct FitOpts { pub trimmed: bool, pub shed: bool }
impl Default for FitOpts { fn default() -> Self { FitOpts { trimmed: false, shed: true } } }

/// Events (as phones get them) that fit in `budget` bytes of JSON; see hub.mjs fitSnapshot for the order things go in.
pub fn fit_snapshot(events: Vec<Ev>, budget: usize, o: FitOpts) -> Vec<Ev> {
    let mut sizes: Vec<usize> = events.iter().map(Ev::size).collect();
    let mut total: i64 = 1 + sizes.iter().sum::<usize>() as i64;
    let marker = truncation_marker(MAX_SAFE_INTEGER).size() as i64;
    let budget = budget as i64;
    let limit = if o.trimmed { budget - marker } else { budget };
    let marked = |list: Vec<Ev>| {
        let first = list.first().map(|e| e.seq).unwrap_or(1);
        let mut v = vec![truncation_marker(first.saturating_sub(1))];
        v.extend(list);
        v
    };
    if total <= limit { return if o.trimmed { marked(events) } else { events }; }
    let mut out: Vec<Option<Ev>> = events.into_iter().map(Some).collect();
    let mut step = |out: &mut Vec<Option<Ev>>, change: &mut dyn FnMut(&Value, u64) -> Option<Option<Value>>| {
        for i in 0..out.len() {
            if total <= limit { break; }
            let Some(e) = &out[i] else { continue };
            // None: unchanged; Some(None): left out; Some(Some(u)): sent as u
            let Some(next) = change(&e.update, e.seq) else { continue };
            let seq = e.seq;
            out[i] = next.map(|update| Ev { seq, update });
            let n = out[i].as_ref().map(Ev::size).unwrap_or(0);
            total -= sizes[i] as i64 - n as i64;
            sizes[i] = n;
        }
    };
    step(&mut out, &mut |u, _| cut_long_output(u).map(Some));
    if o.shed {
        step(&mut out, &mut |u, _| if subagent_of(u).truthy() { short_tool(u).map(Some) } else { None });
        let mut noted: HashSet<String> = HashSet::new();
        step(&mut out, &mut |u, _| {
            let child = subagent_of(u);
            if !child.truthy() || u.get("sessionUpdate").as_str() == Some("subagent_update") { return None; }
            if !noted.insert(child.to_json()) { return Some(None); }
            let notice = BridgeNotice { notice: NoticeKind::HistoryTruncated, severity: NoticeSeverity::Info, description: None, compaction: None };
            Some(Some(notice.update(truncated(child.as_str()).meta())))
        });
        step(&mut out, &mut |u, _| if subagent_of(u).truthy() { None } else { short_tool(u).map(Some) });
    }
    let mut left = Vec::new();
    let mut left_sizes = Vec::new();
    for (i, e) in out.into_iter().enumerate() { if let Some(e) = e { left.push(e); left_sizes.push(sizes[i]); } }
    if total <= limit { return if o.trimmed { marked(left) } else { left }; }
    let mut drop = 0;
    while total > budget - marker && drop + 1 < left.len() { total -= left_sizes[drop] as i64; drop += 1; }
    let kept: Vec<Ev> = if drop > 0 { left.split_off(drop) } else { left };
    if drop > 0 || o.trimmed { marked(kept) } else { kept }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn evs(v: &Value) -> Vec<Ev> { v.items().iter().map(|e| Ev { seq: e.get("seq").as_u64().unwrap(), update: e.get("update").clone() }).collect() }
    fn val(v: &[Ev]) -> Value { Value::Array(v.iter().map(Ev::to_value).collect()) }
    #[test]
    fn golden() {
        for (i, c) in crate::golden::fixture("hub_compact_events").iter().enumerate() {
            crate::golden::same(&val(&compact_events(evs(c.get("in")))), c.get("out"), &format!("compact {}", i));
        }
        // the marker's own shape is the bridge's now: LEASH_REGEN_FIXTURES=1 cargo test hub::snapshot rewrites the outputs
        let regen = std::env::var("LEASH_REGEN_FIXTURES").as_deref() == Ok("1");
        let f = &crate::golden::fixture("hub_fit_snapshot")[0];
        let mut cases = Vec::new();
        for (i, c) in f.get("cases").items().iter().enumerate() {
            let o = FitOpts { trimmed: c.get("trimmed").truthy(), shed: !c.get("noShed").truthy() };
            let got = fit_snapshot(evs(f.get("base")), c.get("budget").as_u64().unwrap() as usize, o);
            if regen { let mut c = c.clone(); c.set("out", val(&got)); cases.push(c); continue; }
            crate::golden::same(&val(&got), c.get("out"), &format!("fit {}", i));
        }
        if regen {
            let mut f = f.clone();
            f.set("cases", Value::Array(cases));
            let p = format!("{}/tests/golden/fixtures/hub_fit_snapshot.json", env!("CARGO_MANIFEST_DIR"));
            std::fs::write(p, Value::Array(vec![f]).to_json() + "\n").unwrap();
        }
    }
}
