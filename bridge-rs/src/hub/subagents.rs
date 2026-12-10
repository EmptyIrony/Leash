//! Subagents: child sessions the agent announces (subagent_update), filed under their root session; and the ones
//! made up from agy's invoke_subagent tool calls, since `agy acp` has no subagent_update yet.

use super::state::*;
use super::util::{child_busy, extract_tool_text, is_obj, normalize_update, with_leash, CHILD_DROPPED};
use super::{subagents_running, Hub, HubEvent, Locked};
use crate::json::{Map, Value};
use crate::rt;

fn first_truthy<'a>(vs: &[&'a Value]) -> &'a Value { vs.iter().find(|v| v.truthy()).copied().unwrap_or(&crate::json::NULL) }

fn leash_meta(child: Option<&str>) -> Value {
    let mut l = obj! { "synthetic" => true };
    if let Some(c) = child { l.set("subagent", c); }
    obj! { "leash" => l }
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
            live: false, synthetic: false, tool_call_id: Value::Null, modeled: false, prompted: false, replied: false,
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
                let action = if !args.get("Action").is_null() { args.get("Action") } else { args.get("action") };
                if u.get("name").as_str() == Some("manage_subagents") && action.as_str() == Some("kill_all") { st.synth_kill_all_tools.insert(key.clone()); }
                if st.synth_kill_all_tools.contains(&key) && matches!(status, "completed" | "failed" | "error") {
                    st.synth_kill_all_tools.remove(&key);
                    if status == "completed" { self.settle_synthetic_subagents(st, sid, "cancelled"); }
                }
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
        let state = if loading { obj! { "state" => "idle", "stopReason" => if failed { "error" } else { "end_turn" } } }
            else if failed { obj! { "state" => "idle", "stopReason" => "error" } }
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
            if state_changed { ann.set("state", state); }
            ann.set("_meta", leash_meta(None));
            have = self.track_subagent(st, sid, &ann, Some((true, u.get("toolCallId").clone()))).is_some();
            self.record(st, sid, ann);
        }
        let mut c = if have { st.children.get(&child_id).cloned() } else { None };
        if let Some(ch) = c.as_mut() {
            if model.truthy() && model.as_str() != Some("inherit") && !ch.modeled {
                ch.modeled = true;
                st.children.get_mut(&child_id).unwrap().modeled = true;
                let opt = obj! { "id" => "model", "category" => "model", "type" => "select", "currentValue" => model.clone(), "options" => vec![obj! { "value" => model.clone(), "name" => model.clone() }] };
                self.record(st, sid, obj! { "sessionUpdate" => "config_option_update", "configOptions" => vec![opt], "_meta" => leash_meta(Some(&child_id)) });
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
                        obj! { "sessionUpdate" => "notice", "severity" => "error", "title" => "Subagent failed", "description" => text, "_meta" => leash_meta(Some(&child_id)) }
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

    /// Close any still-running synthetic subagents of `sid` once its turn ends (agy acp emits no subagent end event).
    pub(crate) fn settle_synthetic_subagents(&self, st: &mut Locked<'_>, sid: &str, stop_reason: &str) {
        let ids: Vec<(String, Value)> = st.children.iter().filter(|(_, c)| c.root == sid && c.synthetic && child_busy(&c.state)).map(|(k, c)| (k.clone(), c.tool_call_id.clone())).collect();
        for (child_id, tcid) in ids {
            let ann = obj! { "sessionUpdate" => "subagent_update", "sessionId" => child_id.as_str(), "state" => obj! { "state" => "idle", "stopReason" => stop_reason }, "_meta" => leash_meta(None) };
            self.track_subagent(st, sid, &ann, Some((true, tcid)));
            self.record(st, sid, ann);
        }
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
            if own { s.ext_baseline = Some((now + 3000) as f64); }
            let v = s.view();
            st.outbox.push(HubEvent::TurnEnd(v));
        }
        self.broadcast_turn(st, sid, Map::new().into());
    }

    /// A child session's update goes into its root's log, tagged with the child id; it never touches the root's state.
    pub(crate) fn on_child_update(&self, st: &mut Locked<'_>, child_id: &str, root: &str, update: &Value) {
        if !st.sessions.has(root) { return; }
        let u = normalize_update(if update.is_null() { &Value::Null } else { update });
        let u = if u.is_null() { Value::object() } else { u };
        if u.get("sessionUpdate").as_str().is_some_and(|k| CHILD_DROPPED.contains(&k)) { return; }
        self.track_subagent(st, child_id, &u, None);
        let mut extra = Map::new();
        extra.insert("subagent", child_id);
        let rec = with_leash(&u, extra);
        self.record(st, root, rec);
    }
}
