//! Subagents: child sessions the agent announces (subagent_update), filed under their root session; and the ones
//! made up from agy's invoke_subagent tool calls, since `agy acp` has no subagent_update yet.

use super::snapshot::{is_truncation_marker, Ev};
use super::state::*;
use super::util::{child_busy, extract_tool_text, is_obj, normalize_update, CHILD_DROPPED};
use super::{subagents_running, Hub, HubEvent, Locked, SubagentQuery, SubagentStatus};
use crate::agylock::is_safe_conversation_id;
use crate::json::{self, Value};
use crate::protocol::{BridgeNotice, LeashMeta, NoticeKind, NoticeSeverity};
use crate::rt;
use std::collections::{HashMap, HashSet};

fn first_truthy<'a>(vs: &[&'a Value]) -> &'a Value { vs.iter().find(|v| v.truthy()).copied().unwrap_or(&crate::json::NULL) }

fn leash_meta(child: Option<&str>) -> Value {
    LeashMeta { synthetic: Some(true), subagent: child.map(String::from), ..Default::default() }.meta()
}

const CID_KEYS: [&str; 4] = ["conversationId", "conversation_id", "ConversationId", "ConversationID"];

fn cid_from_obj(v: &Value) -> Option<String> {
    if !v.is_object() { return None; }
    for k in CID_KEYS {
        if let Some(s) = v.get(k).as_str().filter(|s| is_safe_conversation_id(s)) { return Some(s.to_string()); }
    }
    for nested in ["result", "subagent", "data"] {
        if let Some(id) = cid_from_obj(v.get(nested)) { return Some(id); }
    }
    None
}

fn cid_from_text(text: &str) -> Option<String> {
    for k in CID_KEYS {
        let needle = format!("\"{}\"", k);
        let mut rest = text;
        while let Some(pos) = rest.find(&needle) {
            rest = &rest[pos + needle.len()..];
            let after_ws = rest.trim_start();
            let Some(after_colon) = after_ws.strip_prefix(':') else { continue };
            let after_ws2 = after_colon.trim_start();
            let Some(after_quote) = after_ws2.strip_prefix('"') else { continue };
            let Some(end) = after_quote.find('"') else { continue };
            let candidate = &after_quote[..end];
            if is_safe_conversation_id(candidate) { return Some(candidate.to_string()); }
        }
    }
    None
}

/// Extract the agent-side subagent conversationId from an `invoke_subagent` tool update.
pub(crate) fn extract_subagent_conversation_id(u: &Value) -> Option<String> {
    if let Some(id) = cid_from_obj(u.get("rawOutput")) { return Some(id); }
    if let Some(text) = extract_tool_text(u) {
        if let Some(id) = cid_from_text(&text) { return Some(id); }
    }
    None
}

fn id_list_from(v: &Value) -> Vec<String> {
    v.items().iter().filter_map(|x| x.as_str().filter(|s| is_safe_conversation_id(s)).map(String::from)).collect()
}

pub(crate) struct ManageListResult {
    pub active_busy: HashSet<String>,
    pub known_idle: HashMap<String, &'static str>,
    pub authoritative_active_set: bool,
}

fn list_items(v: &Value) -> Option<&[Value]> {
    if v.is_array() { return Some(v.items()); }
    if v.is_object() {
        for k in ["subagents", "Subagents", "activeSubagents", "items"] {
            if v.get(k).is_array() { return Some(v.get(k).items()); }
        }
    }
    None
}

fn parse_embedded_json(text: &str) -> Option<Value> {
    if let Ok(v) = json::parse(text.trim()) { return Some(v); }
    for (open, close) in [('[', ']'), ('{', '}')] {
        if let (Some(a), Some(b)) = (text.find(open), text.rfind(close)) {
            if a < b {
                if let Ok(v) = json::parse(&text[a..=b]) { return Some(v); }
            }
        }
    }
    None
}

pub(crate) fn parse_manage_list_output(u: &Value) -> Option<ManageListResult> {
    let parsed_text;
    let items: Option<&[Value]> = if let Some(its) = list_items(u.get("rawOutput")) {
        Some(its)
    } else if let Some(text) = extract_tool_text(u) {
        let lower = text.to_lowercase();
        if lower.contains("no active subagents") || lower.contains("0 active subagents") {
            return Some(ManageListResult { active_busy: HashSet::new(), known_idle: HashMap::new(), authoritative_active_set: true });
        }
        parsed_text = parse_embedded_json(&text);
        parsed_text.as_ref().and_then(list_items)
    } else {
        None
    };
    let items = items?;
    let mut active_busy = HashSet::new();
    let mut known_idle = HashMap::new();
    for it in items {
        if !it.is_object() { continue; }
        let cid = cid_from_obj(it).or_else(|| it.get("id").as_str().filter(|s| is_safe_conversation_id(s)).map(String::from));
        let Some(cid) = cid else { continue };
        let killed = it.get("killed").as_bool() == Some(true) || it.get("isKilled").as_bool() == Some(true);
        let state = ["runState", "run_state", "liveState", "live_state", "state", "status"]
            .iter().find_map(|k| it.get(k).as_str()).unwrap_or("").to_lowercase();
        if killed || state.contains("kill") || state.contains("cancel") {
            known_idle.insert(cid, "cancelled");
        } else if state.contains("idle") || state.contains("done") || state.contains("complete") || state.contains("finish") || state.contains("stop") {
            known_idle.insert(cid, "end_turn");
        } else {
            active_busy.insert(cid);
        }
    }
    Some(ManageListResult { active_busy, known_idle, authoritative_active_set: true })
}

fn subagent_db_match_tier(child: &Child, row: &SubagentStatus) -> Option<u8> {
    let title = child.title.as_str().filter(|s| !s.is_empty());
    let desc = child.description.as_str().filter(|s| !s.is_empty());
    match (row.role.as_deref(), title) {
        (Some(r), Some(t)) if r == t => {
            if desc.is_some() && row.type_name.as_deref() == desc { Some(3) } else { Some(2) }
        }
        (Some(_), _) => None,
        (None, _) => {
            if desc.is_some() && row.type_name.as_deref() == desc { Some(1) } else { None }
        }
    }
}

impl Hub {
    /// subagent_update on `parent_id` (a root or itself a child) announces or updates a child session.
    pub(crate) fn track_subagent(&self, st: &mut Locked<'_>, parent_id: &str, u: &Value, extra: Option<(bool, Value)>) -> Option<Child> {
        if u.get("sessionUpdate").as_str() != Some("subagent_update") { return None; }
        let cid = u.get("sessionId").as_str()?.to_string();
        let root = st.children.get(parent_id).map(|c| c.root.clone()).unwrap_or_else(|| parent_id.to_string());
        let loading = st.sessions.get(&root).map(|s| s.loading.is_some());
        let before = if loading.is_some() { subagents_running(st, &root) } else { 0 };
        let mut c = st.children.get(&cid).cloned().unwrap_or(Child {
            root: root.clone(), parent: parent_id.to_string(), title: Value::Null, description: Value::Null, state: Value::Null,
            model_config: Value::Null, live: false, synthetic: false, tool_call_id: Value::Null, agy_conversation_id: None, launched_at: 0,
            launch_completed_at: 0, seen_busy_in_db: false, settled: false, modeled: false, prompted: false, replied: false,
        });
        for k in ["title", "description", "state"] {
            if !u.has(k) { continue; }
            let v = u.get(k).clone();
            match k { "title" => c.title = v, "description" => c.description = v, _ => c.state = v }
        }
        if let Some((synthetic, tool_call_id)) = extra { c.synthetic = synthetic; c.tool_call_id = tool_call_id; }
        if loading != Some(true) { c.live = true; }
        st.children.insert(cid, c.clone());
        if loading == Some(false) && subagents_running(st, &root) != before { self.subagents_changed(st, &root); }
        Some(c)
    }

    /// agy's invoke_subagent tool calls as subagent_update (plus the child's prompt, model and answer), so phones show
    /// them in the subagent tray instead of a raw "Run invoke_subagent" row. True when `u` was taken.
    pub(crate) fn handle_synthetic_subagent(&self, st: &mut Locked<'_>, sid: &str, u: &Value) -> bool {
        if st.native_subagents { return false; }
        if !super::util::is_tool(u) { return false; }
        let Some(tcid) = u.get("toolCallId").truthy().then(|| u.get("toolCallId").to_js_string()) else { return false };
        let key = format!("{}:{}", sid, tcid);
        let (loading, running) = { let s = st.sessions.get(sid).unwrap(); (s.loading.is_some(), s.running) };
        let args = if is_obj(u.get("rawInput")) { u.get("rawInput").clone() } else if is_obj(u.get("args")) { u.get("args").clone() } else { Value::Null };
        let status = u.get("status").as_str().unwrap_or("");
        let is_invoke = u.get("name").as_str() == Some("invoke_subagent") || st.synth_tool_children.has(&key);
        if !is_invoke {
            if !loading {
                self.handle_synthetic_manage_or_message(st, sid, &key, u, &args, status, running);
            }
            return false;
        }
        let child_id = st.synth_tool_children.get(&key).cloned().unwrap_or_else(|| format!("agy-sub:{}:{}", sid, tcid));
        st.synth_tool_children.insert(key, child_id.clone());
        let prev = st.children.get(&child_id).cloned();
        let role = first_truthy(&[args.get("Role"), args.get("role")]);
        let type_name = first_truthy(&[args.get("TypeName"), args.get("typeName")]);
        let p = if !args.get("Prompt").is_null() { args.get("Prompt") } else { args.get("prompt") };
        let prompt = p.as_str().map(String::from);
        let model = first_truthy(&[args.get("Model"), args.get("model")]).clone();
        let title = first_truthy(&[role, type_name]).clone();
        let description = type_name.clone();
        let failed = matches!(status, "failed" | "error");
        let terminal = failed || status == "completed";
        let already_settled = prev.as_ref().is_some_and(|p| p.settled);
        let state = if loading { obj! { "state" => "idle", "stopReason" => if failed { "error" } else { "end_turn" } } }
            else if failed { obj! { "state" => "idle", "stopReason" => "error" } }
            else if already_settled { prev.as_ref().unwrap().state.clone() }
            else if !running && terminal { obj! { "state" => "idle", "stopReason" => "end_turn" } }
            else { obj! { "state" => "running" } };
        let title_changed = prev.as_ref().is_none_or(|p| !title.is_null() && title != p.title);
        let desc_changed = prev.as_ref().is_none_or(|p| !description.is_null() && description != p.description);
        let state_changed = prev.as_ref().is_none_or(|p| p.state.get("state") != state.get("state") || p.state.get("stopReason") != state.get("stopReason"));
        let mut have = prev.is_some();
        if title_changed || desc_changed || state_changed {
            let mut ann = obj! { "sessionUpdate" => "subagent_update", "sessionId" => child_id.as_str() };
            if title_changed { ann.set("title", title); }
            if desc_changed { ann.set("description", description); }
            if state_changed { ann.set("state", state.clone()); }
            ann.set("_meta", leash_meta(None));
            have = self.track_subagent(st, sid, &ann, Some((true, u.get("toolCallId").clone()))).is_some();
            self.record(st, sid, ann);
        }
        if have {
            if let Some(ch) = st.children.get_mut(&child_id) {
                let now = rt::now_ms();
                if ch.launched_at == 0 { ch.launched_at = now; }
                if status == "completed" && ch.launch_completed_at == 0 { ch.launch_completed_at = now; }
                if !child_busy(&ch.state) { ch.settled = true; }
                if let Some(agy_cid) = extract_subagent_conversation_id(u) {
                    if ch.agy_conversation_id.is_none() {
                        ch.agy_conversation_id = Some(agy_cid);
                        ch.launch_completed_at = now;
                    }
                }
            }
        }
        let mut c = if have { st.children.get(&child_id).cloned() } else { None };
        if let Some(ch) = c.as_mut() {
            if model.truthy() && model.as_str() != Some("inherit") && !ch.modeled {
                ch.modeled = true;
                let opt = obj! { "id" => "model", "category" => "model", "type" => "select", "currentValue" => model.clone(), "options" => vec![obj! { "value" => model.clone(), "name" => model.clone() }] };
                let opts = Value::Array(vec![opt]);
                let cm = st.children.get_mut(&child_id).unwrap();
                cm.modeled = true;
                cm.model_config = opts.clone();
                self.record(st, sid, obj! { "sessionUpdate" => "config_option_update", "configOptions" => opts, "_meta" => leash_meta(Some(&child_id)) });
            }
            if let Some(pr) = prompt.filter(|p| !p.is_empty()) {
                if !ch.prompted {
                    st.children.get_mut(&child_id).unwrap().prompted = true;
                    self.record(st, sid, obj! { "sessionUpdate" => "user_message_chunk", "content" => obj! { "type" => "text", "text" => pr }, "_meta" => leash_meta(Some(&child_id)) });
                }
            }
            if !ch.replied {
                if let Some(text) = extract_tool_text(u) {
                    st.children.get_mut(&child_id).unwrap().replied = true;
                    let rec = if failed {
                        BridgeNotice { notice: NoticeKind::SubagentFailed, severity: NoticeSeverity::Error, description: Some(text.to_string()), compaction: None }.update(leash_meta(Some(&child_id)))
                    } else {
                        obj! { "sessionUpdate" => "agent_message_chunk", "content" => obj! { "type" => "text", "text" => text }, "_meta" => leash_meta(Some(&child_id)) }
                    };
                    self.record(st, sid, rec);
                }
            }
        }
        let s = st.sessions.get_mut(sid).unwrap();
        if s.running && s.turn_first_output == 0 { s.turn_first_output = rt::now_ms(); }
        true
    }

    fn handle_synthetic_manage_or_message(&self, st: &mut Locked<'_>, sid: &str, key: &str, u: &Value, args: &Value, status: &str, running: bool) {
        match u.get("name").as_str() {
            Some("manage_subagents") => {
                let action = first_truthy(&[args.get("Action"), args.get("action")]).as_str().unwrap_or("");
                match action {
                    "kill_all" => { st.synth_manage_tools.insert(key.to_string(), SynthManageAction::KillAll); }
                    "kill" => {
                        let ids = id_list_from(first_truthy(&[args.get("ConversationIds"), args.get("conversationIds"), args.get("conversation_ids")]));
                        st.synth_manage_tools.insert(key.to_string(), SynthManageAction::Kill(ids));
                    }
                    "list" => { st.synth_manage_tools.insert(key.to_string(), SynthManageAction::List); }
                    _ => {}
                }
            }
            Some("send_message") => {
                let recipient = first_truthy(&[args.get("Recipient"), args.get("recipient")]).as_str().filter(|s| is_safe_conversation_id(s));
                if let Some(r) = recipient {
                    let message = first_truthy(&[args.get("Message"), args.get("message")]).as_str().filter(|m| !m.is_empty()).map(String::from);
                    st.synth_manage_tools.insert(key.to_string(), SynthManageAction::SendMessage { recipient: r.to_string(), message });
                }
            }
            _ => {}
        }
        if !matches!(status, "completed" | "failed" | "error") { return; }
        let Some(op) = st.synth_manage_tools.remove(key) else { return };
        if status != "completed" { return; }
        match op {
            SynthManageAction::KillAll => { self.settle_synthetic_subagents(st, sid, "cancelled"); }
            SynthManageAction::Kill(mut ids) => {
                let ro = u.get("rawOutput");
                for k in ["killed_conversation_ids", "killedConversationIds", "killed"] {
                    for id in id_list_from(ro.get(k)) {
                        if !ids.contains(&id) { ids.push(id); }
                    }
                }
                if !ids.is_empty() {
                    let targets: Vec<(String, Value)> = st.children.iter()
                        .filter(|(_, c)| c.root == sid && c.synthetic && child_busy(&c.state) && c.agy_conversation_id.as_ref().is_some_and(|id| ids.contains(id)))
                        .map(|(k, c)| (k.clone(), c.tool_call_id.clone()))
                        .collect();
                    for (child_id, tcid) in targets {
                        self.settle_one_synthetic_subagent(st, sid, &child_id, tcid, "cancelled");
                    }
                }
            }
            SynthManageAction::List => {
                let Some(res) = parse_manage_list_output(u) else { return };
                let targets: Vec<(String, Value, &'static str)> = st.children.iter()
                    .filter(|(_, c)| c.root == sid && c.synthetic && child_busy(&c.state))
                    .filter_map(|(k, c)| {
                        let reason = match &c.agy_conversation_id {
                            Some(id) => res.known_idle.get(id).copied()
                                .or_else(|| (res.authoritative_active_set && !res.active_busy.contains(id)).then_some("end_turn")),
                            None => (res.authoritative_active_set && res.active_busy.is_empty()).then_some("end_turn"),
                        }?;
                        Some((k.clone(), c.tool_call_id.clone(), reason))
                    })
                    .collect();
                for (child_id, tcid, reason) in targets {
                    self.settle_one_synthetic_subagent(st, sid, &child_id, tcid, reason);
                }
            }
            SynthManageAction::SendMessage { recipient, message } if running => {
                self.wake_synthetic_subagent(st, sid, &recipient, message.as_deref());
            }
            SynthManageAction::SendMessage { .. } => {}
        }
    }

    fn settle_one_synthetic_subagent(&self, st: &mut Locked<'_>, sid: &str, child_id: &str, tcid: Value, stop_reason: &str) {
        let ann = obj! { "sessionUpdate" => "subagent_update", "sessionId" => child_id, "state" => obj! { "state" => "idle", "stopReason" => stop_reason }, "_meta" => leash_meta(None) };
        self.track_subagent(st, sid, &ann, Some((true, tcid)));
        if let Some(c) = st.children.get_mut(child_id) {
            c.settled = true;
            c.seen_busy_in_db = false;
        }
        self.record(st, sid, ann);
    }

    fn wake_synthetic_subagent(&self, st: &mut Locked<'_>, sid: &str, agy_cid: &str, message: Option<&str>) {
        let found = st.children.iter()
            .find(|(_, c)| c.root == sid && c.synthetic && c.agy_conversation_id.as_deref() == Some(agy_cid) && !child_busy(&c.state))
            .map(|(k, c)| (k.clone(), c.tool_call_id.clone()));
        let Some((child_id, tcid)) = found else { return };
        if let Some(c) = st.children.get_mut(&child_id) {
            let now = rt::now_ms();
            c.settled = false;
            c.seen_busy_in_db = false;
            c.launched_at = now;
            c.launch_completed_at = now;
        }
        let ann = obj! { "sessionUpdate" => "subagent_update", "sessionId" => child_id.as_str(), "state" => obj! { "state" => "running" }, "_meta" => leash_meta(None) };
        self.track_subagent(st, sid, &ann, Some((true, tcid)));
        self.record(st, sid, ann);
        if let Some(msg) = message.filter(|m| !m.is_empty()) {
            self.record(st, sid, obj! { "sessionUpdate" => "user_message_chunk", "content" => obj! { "type" => "text", "text" => msg }, "_meta" => leash_meta(Some(&child_id)) });
        }
    }

    /// Close any still-running synthetic subagents of `sid` once its turn ends (agy acp emits no subagent end event).
    pub(crate) fn settle_synthetic_subagents(&self, st: &mut Locked<'_>, sid: &str, stop_reason: &str) {
        let ids: Vec<(String, Value)> = st.children.iter().filter(|(_, c)| c.root == sid && c.synthetic && child_busy(&c.state)).map(|(k, c)| (k.clone(), c.tool_call_id.clone())).collect();
        for (child_id, tcid) in ids {
            self.settle_one_synthetic_subagent(st, sid, &child_id, tcid, stop_reason);
        }
    }

    /// Reconcile live synthetic subagents against Antigravity's status DB (only runs DB I/O when any are marked running).
    pub fn poll_synthetic_subagents(&self) -> usize {
        let Some(check) = self.subagent_status.clone() else { return 0 };
        let query = {
            let mut st = self.lock();
            if st.subagent_poll_inflight { return 0; }
            let mut q = SubagentQuery::default();
            for c in st.children.values() {
                if c.synthetic && child_busy(&c.state) {
                    if let Some(id) = &c.agy_conversation_id {
                        if !q.child_ids.contains(id) { q.child_ids.push(id.clone()); }
                    } else if !q.parent_ids.contains(&c.root) {
                        q.parent_ids.push(c.root.clone());
                    }
                }
            }
            if q.child_ids.is_empty() && q.parent_ids.is_empty() { return 0; }
            st.subagent_poll_inflight = true;
            q
        };
        let res = check(&query);
        let mut st = self.lock();
        st.subagent_poll_inflight = false;
        match res {
            Ok(rows) => self.reconcile_synthetic_subagents(&mut st, &rows, rt::now_ms()),
            Err(_) => 0,
        }
    }

    pub(crate) fn reconcile_synthetic_subagents(&self, st: &mut Locked<'_>, rows: &[SubagentStatus], now_ms: u64) -> usize {
        const DB_MATCH_SKEW_MS: u64 = 15_000;
        let by_id: HashMap<&str, &SubagentStatus> = rows.iter().map(|r| (r.conversation_id.as_str(), r)).collect();
        let mut claimed: HashSet<String> = st.children.values().filter_map(|c| c.agy_conversation_id.clone()).collect();
        let keys = st.children.keys();
        // Bind unbound synthetic subagents (agy acp omits rawOutput/content on invoke_subagent) using parent_id,
        // protobuf role/type_name and creation timestamp from conversation_summaries.db.
        for child_id in &keys {
            let Some(c) = st.children.get(child_id) else { continue };
            if !c.synthetic || !child_busy(&c.state) || c.agy_conversation_id.is_some() { continue; }
            let mut best: Option<(u8, u64, u64, &str)> = None;
            for r in rows {
                if r.parent_id != c.root || claimed.contains(&r.conversation_id) { continue; }
                let row_ts = if r.created_at_ms > 0 { r.created_at_ms } else { r.modified_at_ms };
                if row_ts == 0 || row_ts.saturating_add(DB_MATCH_SKEW_MS) < c.launched_at || row_ts > now_ms.saturating_add(DB_MATCH_SKEW_MS) {
                    continue;
                }
                let Some(tier) = subagent_db_match_tier(c, r) else { continue };
                let dist = row_ts.abs_diff(c.launched_at);
                let better = match best {
                    None => true,
                    Some((bt, bd, bts, bid)) => tier > bt || (tier == bt && (dist < bd || (dist == bd && (row_ts < bts || (row_ts == bts && r.conversation_id.as_str() < bid))))),
                };
                if better { best = Some((tier, dist, row_ts, r.conversation_id.as_str())); }
            }
            if let Some((_, _, _, matched_id)) = best {
                claimed.insert(matched_id.to_string());
                if let Some(c_mut) = st.children.get_mut(child_id) {
                    c_mut.agy_conversation_id = Some(matched_id.to_string());
                }
            }
        }
        let mut to_settle: Vec<(String, String, Value, &'static str)> = Vec::new();
        for child_id in keys {
            let Some(c) = st.children.get_mut(&child_id) else { continue };
            if !c.synthetic || !child_busy(&c.state) { continue; }
            let Some(agy_id) = c.agy_conversation_id.as_deref() else { continue };
            let Some(row) = by_id.get(agy_id) else { continue };
            if row.killed {
                to_settle.push((c.root.clone(), child_id, c.tool_call_id.clone(), "cancelled"));
            } else if row.busy {
                c.seen_busy_in_db = true;
            } else {
                let created_clamped = if row.created_at_ms > 0 { row.created_at_ms.min(now_ms) } else { 0 };
                let grace_since = c.launched_at.max(c.launch_completed_at).max(created_clamped);
                if c.seen_busy_in_db || now_ms.saturating_sub(grace_since) >= self.synth_subagent_grace_ms {
                    to_settle.push((c.root.clone(), child_id, c.tool_call_id.clone(), "end_turn"));
                }
            }
        }
        let settled = to_settle.len();
        for (root, child_id, tcid, stop_reason) in to_settle {
            self.settle_one_synthetic_subagent(st, &root, &child_id, tcid, stop_reason);
        }
        settled
    }

    /// Phones see a turn as over once its prompt has returned and its last subagent has finished.
    pub(crate) fn subagents_changed(&self, st: &mut Locked<'_>, sid: &str) {
        let n = subagents_running(st, sid);
        let own = st.lock_own_writes;
        let s = st.sessions.get_mut(sid).unwrap();
        if s.end_pending && !s.running && n == 0 {
            s.end_pending = false;
            let now = rt::now_ms();
            s.turn_ended_at = Some(now);
            s.last_active = now;
            if own { s.ext_baseline = Some((now + 3000) as f64); }
            let v = s.view();
            st.outbox.push(HubEvent::TurnEnd(v));
        }
        self.broadcast_turn(st, sid);
    }

    /// A child session's update goes into its root's log, tagged with the child id; it never touches the root's state.
    pub(crate) fn on_child_update(&self, st: &mut Locked<'_>, child_id: &str, root: &str, update: &Value) {
        if !st.sessions.has(root) { return; }
        let resolved = if self.is_agy(st) && super::util::is_tool(update) {
            st.agy_calls.resolve(child_id, update)
        } else {
            None
        };
        let src = resolved.as_ref().unwrap_or(update);
        let u = self.ordinary_card(root, normalize_update(if src.is_null() { &Value::Null } else { src }));
        let u = if u.is_null() { Value::object() } else { u };
        if u.get("sessionUpdate").as_str().is_some_and(|k| CHILD_DROPPED.contains(&k)) { return; }
        if u.get("sessionUpdate").as_str() == Some("config_option_update") && u.get("configOptions").truthy() {
            if let Some(c) = st.children.get_mut(child_id) { c.model_config = u.get("configOptions").clone(); }
        }
        self.track_subagent(st, child_id, &u, None);
        let rec = LeashMeta { subagent: Some(child_id.to_string()), ..Default::default() }.merged_into(u);
        self.record(st, root, rec);
    }
}

/// Carry forward `subagent_update` (and model config) for subagents whose initial announcement fell before
/// a paged or trimmed attach snapshot, so clients always see every running subagent (matching `AttachResult.subagents`)
/// and every subagent referenced in the page with its title, type, model, and state.
pub(crate) fn carry_forward_subagents(st: &State, sid: &str, events: &mut Vec<Ev>) {
    let mut announced_state: HashSet<String> = HashSet::new();
    let mut announced_title: HashSet<String> = HashSet::new();
    let mut announced_desc: HashSet<String> = HashSet::new();
    let mut has_model: HashSet<String> = HashSet::new();
    let mut referenced: HashSet<String> = HashSet::new();
    for ev in events.iter() {
        let u = &ev.update;
        if let Some(sub) = super::util::subagent_of(u).as_str() {
            referenced.insert(sub.to_string());
            if u.get("sessionUpdate").as_str() == Some("config_option_update") && u.get("configOptions").truthy() {
                has_model.insert(sub.to_string());
            }
        }
        if u.get("sessionUpdate").as_str() == Some("subagent_update") {
            if let Some(cid) = u.get("sessionId").as_str() {
                referenced.insert(cid.to_string());
                if !u.get("state").is_null() { announced_state.insert(cid.to_string()); }
                if !u.get("title").is_null() { announced_title.insert(cid.to_string()); }
                if !u.get("description").is_null() { announced_desc.insert(cid.to_string()); }
            }
        }
    }
    let mut needed: HashSet<String> = HashSet::new();
    for (cid, c) in st.children.iter() {
        if c.root != sid { continue; }
        let running = c.live && child_busy(&c.state);
        if running || referenced.contains(cid) {
            let mut cur = cid.as_str();
            while needed.insert(cur.to_string()) {
                let Some(ch) = st.children.get(cur) else { break };
                if ch.parent == sid || ch.parent == cur { break; }
                cur = ch.parent.as_str();
            }
        }
    }
    if needed.is_empty() { return; }
    let insert_at = usize::from(is_truncation_marker(events.first()));
    let base_seq = events.get(insert_at).map(|e| e.seq.saturating_sub(1)).unwrap_or(0);
    let mut prefix: Vec<Ev> = Vec::new();
    for (cid, c) in st.children.iter() {
        if c.root != sid || !needed.contains(cid) { continue; }
        // Never carry forward a stale "running" from a load replay (`!c.live`).
        let carry_state = !c.state.is_null() && (!child_busy(&c.state) || c.live);
        let need_state = carry_state && !announced_state.contains(cid);
        let need_title = !c.title.is_null() && !announced_title.contains(cid);
        let need_desc = !c.description.is_null() && !announced_desc.contains(cid);
        let need_model = !c.model_config.is_null() && !has_model.contains(cid);
        let need_announce = need_state || need_title || need_desc || (c.parent != sid && !referenced.contains(cid));
        if need_announce {
            let mut ann = obj! { "sessionUpdate" => "subagent_update", "sessionId" => cid.as_str() };
            if !c.title.is_null() { ann.set("title", c.title.clone()); }
            if !c.description.is_null() { ann.set("description", c.description.clone()); }
            if need_state { ann.set("state", c.state.clone()); }
            let parent = (c.parent != sid).then(|| c.parent.as_str());
            ann.set("_meta", leash_meta(parent));
            prefix.push(Ev { seq: base_seq, update: ann });
        }
        if need_model {
            prefix.push(Ev {
                seq: base_seq,
                update: obj! {
                    "sessionUpdate" => "config_option_update",
                    "configOptions" => c.model_config.clone(),
                    "_meta" => leash_meta(Some(cid.as_str())),
                },
            });
        }
    }
    if !prefix.is_empty() {
        events.splice(insert_at..insert_at, prefix);
    }
}
