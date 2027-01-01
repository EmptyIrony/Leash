//! What the agent sends the bridge: session updates, permission / elicitation requests and MCP messages for the
//! servers the bridge serves (Phone Use, extensions).

use super::state::*;
use super::util::{clean_title, normalize_update};
use super::{Hub, HubEvent, Locked};
use crate::acp::{RpcError, RpcResult};
use crate::client::ClientRef;
use crate::ext::PermissionDecision;
use crate::json::Value;
use crate::protocol::{self, RequestMethod, RequestSubagent, ResolveReason, ResolvedPush, SessionInfoPush};
use crate::rt::{self, Cancel};

/// The tools of the bridge's own MCP servers that need no prompt: the Team board gates hand-overs itself, and a project's
/// coordinator only plans and hands out.
const OWN_TOOLS: [(&str, &[&str]); 2] = [("team", &["hand_over", "finish"]), ("project", &crate::projects::TOOLS)];

/// The first allow option: allow_once, else any allow_*.
fn allow_option(params: &Value) -> Option<Value> {
    let opts = params.get("options").items();
    opts.iter().find(|o| o.get("kind").as_str() == Some("allow_once"))
        .or_else(|| opts.iter().find(|o| o.get("kind").to_js_string().starts_with("allow")))
        .map(|o| o.get("optionId").clone())
}

fn selected(option_id: Value) -> Value { obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => option_id } } }

/// What a conversation's permission mode says about a mutating bridge-run tool of an ACP kind (`edit` / `execute`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum PermissionModeRule { Allow, Ask, Deny }

fn normalized_mode(mode: &str) -> String {
    mode.chars().filter(|c| c.is_ascii_alphanumeric()).map(|c| c.to_ascii_lowercase()).collect()
}

/// Mode ids are each harness's own:
/// - Antigravity: `default`, `accept-edits`, `auto`, `plan`
/// - Claude Code: `default`, `acceptEdits`, `auto`, `bypassPermissions`, `dontAsk`, `plan`
/// - Codex: `read-only`, `auto`/`workspace-write`, `agent` (Auto review), `full-access`/`agent-full-access`
///
/// Auto and full-auto modes let edits and commands run without asking; accept-edits lets edits run but still asks for
/// shell commands; plan and dontAsk never ask (plan runs no tools, dontAsk denies what is not pre-approved).
pub(super) fn permission_mode_rule(mode: Option<&str>, kind: &str) -> PermissionModeRule {
    let Some(m) = mode.map(normalized_mode) else { return PermissionModeRule::Ask };
    match m.as_str() {
        "auto" | "fullauto" | "bypasspermissions" | "bypass" | "bypassedits" | "yolo" | "fullaccess" | "agentfullaccess" | "unrestricted"
        | "workspacewrite" | "agent" | "autoreview" => PermissionModeRule::Allow,
        "acceptedits" | "autoedit" | "autoedits" => {
            if kind == "edit" { PermissionModeRule::Allow } else { PermissionModeRule::Ask }
        }
        "plan" | "dontask" => PermissionModeRule::Deny,
        _ => PermissionModeRule::Ask,
    }
}

/// The session's current permission mode: the mode config option's current value, else `modes.currentModeId`, else the
/// last mode chosen on this bridge.
fn session_mode(s: &Session) -> Option<String> {
    let opt = super::sessions::mode_option(&s.config_options);
    let from_opt = opt.get("currentValue").as_str().filter(|m| !m.is_empty());
    let from_modes = s.modes.get("currentModeId").as_str().filter(|m| !m.is_empty());
    from_opt.or(from_modes).map(String::from).or_else(|| s.chosen_mode.clone())
}

fn permission_options() -> Value {
    arr![
        obj! { "optionId" => "allow_once", "name" => "Allow once", "kind" => "allow_once" },
        obj! { "optionId" => "allow_always", "name" => "Always allow in this conversation", "kind" => "allow_always" },
        obj! { "optionId" => "reject_once", "name" => "Deny", "kind" => "reject_once" },
    ]
}

fn permission_cancelled() -> Value { obj! { "outcome" => obj! { "outcome" => "cancelled" } } }

/// Option kind (`allow_once`, `allow_always`, `reject_once`, …) chosen in a permission reply, resolved from the
/// request's `options` array by `optionId` (falling back to `optionId` itself when options carry no `kind`).
fn selected_option_kind(pending_params: &Value, result: &Value) -> Option<String> {
    let outcome = result.get("outcome");
    if outcome.get("outcome").as_str() != Some("selected") { return None; }
    let opt_id = outcome.get("optionId").as_str()?;
    let matched = pending_params.get("options").items().iter()
        .find(|o| o.get("optionId").as_str() == Some(opt_id))
        .and_then(|o| o.get("kind").as_str());
    Some(matched.unwrap_or(opt_id).to_string())
}

/// Whether an agy permission request's `_meta.antigravity.autoReview` shows no real review judgement:
/// absent/null, or `{ decision: "escalated", trigger: { type: "default_fallback" } }`.
/// Any other trigger type (e.g. `force_ask_hook`, `secure_mode`, `cross_project_isolation`) or decision
/// is a real escalation from agy's reviewer and must still be shown to the user.
fn agy_unjudged_auto_review(params: &Value) -> bool {
    let ar = params.at(&["_meta", "antigravity", "autoReview"]);
    if ar.is_null() { return true; }
    ar.get("decision").as_str() == Some("escalated")
        && ar.at(&["trigger", "type"]).as_str() == Some("default_fallback")
}

use std::collections::VecDeque;

const MAX_TRACKED_AGY_CALLS: usize = 200;

#[derive(Clone, Debug, PartialEq)]
enum AgyTracked {
    Call { server: String, tool: String, args: Value },
    Other,
}

/// Tracks active Antigravity `call_mcp_tool` calls by `(session, toolCallId)` so a bare `session/request_permission`
/// or `tool_call_update` that omits `name`/`args`/`rawInput` is tied to its `tool_call` in the same session.
/// A title alone is never proof, and any contradiction taints the id.
#[derive(Default)]
pub(crate) struct AgyCallTracker {
    known: VecDeque<(String, AgyTracked)>,
}

impl AgyCallTracker {
    /// Inspects an `agy` tool event or permission `toolCall`. Returns `Some(enriched)` when `u` lacked
    /// structured `call_mcp_tool` fields (or arguments) that were supplied by an earlier update of the same
    /// `(session, toolCallId)`.
    pub(crate) fn resolve(&mut self, session: &str, u: &Value) -> Option<Value> {
        let ended = matches!(u.get("status").as_str(), Some("completed" | "failed" | "cancelled"));
        let now = match crate::workspace::cards::agy_mcp_call(u) {
            Some((server, tool, args)) => Some(AgyTracked::Call { server, tool, args }),
            None => {
                let name = u.get("name");
                let has_input = ["args", "rawInput"].into_iter().any(|k| {
                    let v = u.get(k);
                    !v.is_null() && !v.as_object().is_some_and(|m| m.is_empty())
                });
                if name.as_str() == Some("call_mcp_tool") && !has_input {
                    None
                } else if !name.is_null() || has_input {
                    Some(AgyTracked::Other)
                } else {
                    None
                }
            }
        };
        let id = u.get("toolCallId").as_str().filter(|i| !i.is_empty())?;
        let key = format!("{}\n{}", session, id);
        let before = self.known.iter().position(|(k, _)| *k == key).and_then(|i| self.known.remove(i)).map(|(_, v)| v);
        let before = before.filter(|_| u.get("sessionUpdate").as_str() != Some("tool_call"));
        let had_input_now = matches!(&now, Some(AgyTracked::Call { args, .. }) if !args.as_object().is_some_and(|m| m.is_empty()));
        let merged = match (before, now.clone()) {
            (Some(b), None) => Some(b),
            (Some(AgyTracked::Call { server: bs, tool: bt, args: ba }), Some(AgyTracked::Call { server, tool, args }))
                if bs == server && bt == tool =>
            {
                let args = if had_input_now { args } else { ba };
                Some(AgyTracked::Call { server, tool, args })
            }
            (Some(_), Some(_)) => Some(AgyTracked::Other),
            (None, n) => n,
        };
        if !ended && let Some(m) = &merged {
            self.known.push_back((key, m.clone()));
            if self.known.len() > MAX_TRACKED_AGY_CALLS { self.known.pop_front(); }
        }
        let Some(AgyTracked::Call { server, tool, args }) = merged else { return None };
        // Already fully described on `u` itself.
        if now.is_some() && had_input_now { return None; }
        // Bare progress updates carry no display fields; leave them untouched so clients keep prior content.
        let shows = ["args", "rawInput", "title", "name"].iter().any(|k| u.has(k)) || ended || u.get("sessionUpdate").is_null();
        if !shows { return None; }
        let mut out = u.clone();
        out.set("name", "call_mcp_tool");
        out.remove("args");
        out.set("rawInput", obj! { "ServerName" => server, "ToolName" => tool, "Arguments" => args });
        Some(out)
    }

    pub(crate) fn forget(&mut self, session: &str) {
        self.known.retain(|(k, _)| k.split('\n').next() != Some(session));
    }
}

/// What a harness `session/request_permission` targets when it names a tool of a bridge-served extension.
enum BridgeTool {
    /// A mutating tool of `leash_workspace` (`workspace == true`) or `local_mcp` (`workspace == false`).
    Gated { tool_key: String, kind: &'static str, workspace: bool },
    /// A read-only or background-control tool of `leash_workspace` (`needs_no_approval`).
    WorkspaceNoApproval,
}

impl Hub {
    pub(crate) fn on_agent_notification(&self, method: &str, params: Value) {
        let mut st = self.lock();
        // the agent gave up on a request it made: for a call to the phone that is Stop, and the script ends
        if method == "$/cancel_request" {
            if let Some(c) = st.mcp_calls.get(&params.get("requestId").to_json()) { c.cancel(); }
            return;
        }
        // asked for by the bridge itself, never meant for the phones
        if method == super::promptcache::RAW_MESSAGE { self.on_raw_message(&mut st, &params); return; }
        let sid = params.get("sessionId");
        if method != "session/update" || !sid.truthy() {
            let mut msg = protocol::push("notification", &protocol::NotificationPush { agent_id: self.id.clone(), method: method.to_string() });
            msg.set("params", params);
            self.broadcast(msg);
            return;
        }
        let sid = sid.to_js_string();
        // a /btw fork's reply is collected for its answer; nothing of a fork is recorded or shown
        if let Some(text) = st.btw_forks.get_mut(&sid) {
            let raw = params.get("update");
            let u = normalize_update(if raw.is_null() { &Value::Null } else { raw });
            if u.get("sessionUpdate").as_str() == Some("agent_message_chunk") && u.get("content").get("type").as_str() == Some("text") {
                text.push_str(&u.get("content").get("text").to_js_string());
            }
            return;
        }
        if st.hidden_sessions.contains(&sid) { return; }
        if let Some(child) = st.children.get(&sid) {
            let root = child.root.clone();
            self.on_child_update(&mut st, &sid, &root, params.get("update"));
            return;
        }
        self.session_mut(&mut st, &sid, None);
        let raw = params.get("update");
        let resolved = if self.is_agy(&st) && super::util::is_tool(raw) {
            st.agy_calls.resolve(&sid, raw)
        } else {
            None
        };
        let src = resolved.as_ref().unwrap_or(raw);
        let u = self.ordinary_card(&sid, normalize_update(if src.is_null() { &Value::Null } else { src }));
        let mut u = if u.is_null() { Value::object() } else { u };
        let synth_u = if u.get("rawOutput").is_null() && !raw.get("rawOutput").is_null() && super::util::is_tool(&u) {
            let mut c = u.clone();
            c.set("rawOutput", raw.get("rawOutput").clone());
            Some(c)
        } else { None };
        if self.handle_synthetic_subagent(&mut st, &sid, synth_u.as_ref().unwrap_or(&u)) {
            if let Some(s) = st.sessions.get_mut(&sid).filter(|s| s.running) { s.speed_clock.note_tool_call(); }
            return;
        }
        match u.get("sessionUpdate").as_str().unwrap_or("") {
            "subagent_update" => {
                st.native_subagents = true;
                self.track_subagent(&mut st, &sid, &u, None);
            }
            "config_option_update" => {
                if u.get("configOptions").truthy() {
                    let s = st.sessions.get_mut(&sid).unwrap();
                    let before = super::session_model_key(s);
                    s.config_options = u.get("configOptions").clone();
                    if s.cache.is_some() && super::session_model_key(s) != before { self.broadcast_cache(s); }
                }
            }
            "current_mode_update" => {
                let s = st.sessions.get_mut(&sid).unwrap();
                if s.modes.truthy() && u.get("currentModeId").truthy() { s.modes.set("currentModeId", u.get("currentModeId").clone()); }
            }
            "session_info_update" => {
                let mut changed = false;
                let cleaned_title = if u.has("title") {
                    let clean = u.get("title").as_str().and_then(clean_title);
                    if let Some(ref t) = clean {
                        if u.get("title").as_str() != Some(t.as_str()) {
                            u.set("title", t.as_str());
                        }
                    }
                    clean
                } else {
                    None
                };
                let s = st.sessions.get_mut(&sid).unwrap();
                if let Some(t) = cleaned_title {
                    if s.title.as_str() != Some(t.as_str()) {
                        s.title = Value::from(t);
                        changed = true;
                    }
                    s.title_source = TitleSource::Info;
                }
                if u.get("updatedAt").truthy() && s.updated_at != *u.get("updatedAt") {
                    s.updated_at = u.get("updatedAt").clone();
                    changed = true;
                }
                if changed {
                    let msg = SessionInfoPush {
                        agent_id: self.id.clone(), session_id: sid.clone(),
                        title: s.title.as_str().map(String::from), updated_at: s.updated_at.as_str().map(String::from),
                    };
                    self.broadcast(protocol::push("session_info", &msg));
                }
            }
            "user_message_chunk" => {
                // We already echoed the user's prompt ourselves; drop the agent's live echo of it.
                let s = st.sessions.get(&sid).unwrap();
                if s.running && u.get("content").get("type").as_str() == Some("text") && !s.synth_user_text.is_empty()
                    && s.synth_user_text.contains(&u.get("content").get("text").to_js_string()) { return; }
            }
            "prompt_suggestions_update" => {
                let raw_list = u.get("suggestions");
                let arr = if raw_list.is_array() { raw_list.clone() } else { Value::Array(vec![]) };
                let s = st.sessions.get_mut(&sid).unwrap();
                if s.loading.is_some() { return; }
                s.prompt_suggestions = if arr.items().is_empty() { None } else { Some(arr.clone()) };
                self.push_ephemeral_update(s, obj! { "sessionUpdate" => "prompt_suggestions_update", "suggestions" => arr });
                return;
            }
            "usage_update" => {
                let s = st.sessions.get_mut(&sid).unwrap();
                if let Some(m) = u.at(&["_meta", "_claude/model"]).as_str().filter(|m| !m.is_empty()) {
                    s.last_usage_model = Some(m.to_string());
                }
                if u.at(&["_meta", "antigravity", "turnUsage"]).is_object() {
                    s.turn_usage_fallback = Some(u.at(&["_meta", "antigravity", "turnUsage"]).clone());
                }
                if let Some(used) = u.get("used").as_u64() {
                    s.context_used = Some(used);
                    // claude-agent-acp reports the context when a model request starts to answer and when it is done
                    if s.running && !u.at(&["_meta", "_claude/model"]).is_null() { s.speed_clock.on_request_usage(rt::now_ms(), used); }
                }
                if let Some(cost) = crate::usage::usage_update_cost_usd(&u) {
                    s.turn_cost_latest = Some(cost);
                }
                if let (true, Some(used), Some(size)) = (st.project_sessions.contains_key(&sid), u.get("used").as_u64(), u.get("size").as_u64()) {
                    st.outbox.push(HubEvent::Context { session_id: sid.clone(), used, size });
                }
            }
            _ => {}
        }
        let s = st.sessions.get_mut(&sid).unwrap();
        if s.running {
            let now = rt::now_ms();
            let kind = u.get("sessionUpdate").as_str().unwrap_or("");
            if s.turn_first_output == 0 && matches!(kind, "agent_message_chunk" | "agent_thought_chunk" | "tool_call") {
                s.turn_first_output = now;
            }
            match kind {
                "agent_message_chunk" | "agent_thought_chunk" => {
                    if let Some(txt) = u.get("content").get("text").as_str() {
                        s.speed_clock.on_stream_chunk(now, txt.len() as u64, kind == "agent_thought_chunk");
                    }
                }
                "tool_call" => {
                    let id = u.get("toolCallId").str_or_empty();
                    let status = u.get("status").str_or_empty();
                    s.speed_clock.on_tool_call(now, id, status);
                }
                "tool_call_update" => {
                    let id = u.get("toolCallId").str_or_empty();
                    let status = u.get("status").str_or_empty();
                    s.speed_clock.on_tool_update(now, id, status);
                }
                _ => {}
            }
        }
        let compacted = super::promptcache::finished_compaction(raw);
        let rfd_compacted = st.sessions.get(&sid).is_some_and(|s| s.loading.is_none()) && super::promptcache::rfd_compaction_completed(raw);
        self.record(&mut st, &sid, u);
        if let Some(c) = compacted { self.note_compaction(&mut st, &sid, c); }
        else if rfd_compacted { st.outbox.push(HubEvent::Compacted { session_id: sid }); }
    }

    pub(crate) fn on_agent_request(&self, rpc_id: Value, method: &str, params: Value) {
        let mut st = self.lock();
        let agent = st.agent.clone();
        let respond = |v: Value| { if let Some(a) = &agent { let _ = a.respond(&rpc_id, v); } };
        if method == "session/request_permission" || method == "elicitation/create" {
            let mut sid = if params.get("sessionId").is_null() { None } else { Some(params.get("sessionId").to_js_string()) };
            // a /btw fork asks no one: it is told no
            if params.get("sessionId").truthy() && sid.as_ref().is_some_and(|f| st.btw_forks.contains_key(f) || st.hidden_sessions.contains(f)) {
                if method == "elicitation/create" { respond(obj! { "action" => "decline" }); } else {
                    let opts = params.get("options").items();
                    let deny = opts.iter().find(|o| matches!(o.get("kind").as_str(), Some("reject_once" | "reject_always")));
                    respond(match deny { Some(o) => selected(o.get("optionId").clone()), None => obj! { "outcome" => obj! { "outcome" => "cancelled" } } });
                }
                return;
            }
            if sid.is_none() {
                // Request-scoped elicitation: attribute it to the running session if unambiguous, else decline.
                let running: Vec<String> = st.sessions.values().filter(|s| s.running).map(|s| s.session_id.clone()).collect();
                if running.len() == 1 { sid = Some(running[0].clone()); } else {
                    respond(if method == "elicitation/create" { obj! { "action" => "decline" } } else { obj! { "outcome" => obj! { "outcome" => "cancelled" } } });
                    self.log(format!("declined {} with no session scope", method));
                    return;
                }
            }
            let mut sid = sid.unwrap();
            let asked_in = sid.clone();
            // a subagent's request names its child session: file it under the root, which shows and cancels it
            let subagent = match st.children.get(&sid) {
                Some(c) => {
                    let v = RequestSubagent { session_id: sid.clone(), title: c.title.as_str().map(String::from), description: c.description.as_str().map(String::from) };
                    sid = c.root.clone();
                    Some(v)
                }
                None => None,
            };
            let is_agy = self.is_agy(&st);
            let resolved_tc = if method == "session/request_permission" && is_agy && params.get("toolCall").is_object() {
                st.agy_calls.resolve(&asked_in, params.get("toolCall"))
            } else {
                None
            };
            let tc_ref = resolved_tc.as_ref().unwrap_or_else(|| params.get("toolCall"));
            if method == "session/request_permission" && subagent.is_none() && self.own_tool(is_agy, &sid, tc_ref) {
                if let Some(opt) = allow_option(&params) { respond(selected(opt)); return; }
            }
            // Tools of bridge-served `leash_workspace` and `local_mcp` servers (R1, PR6 R2):
            // - agy `leash_workspace` read-only / background-control tools: allow without a card except in Deny modes
            //   (plan / dontAsk keep their present behaviour).
            // - Mutating tools:
            //   - plan / dontAsk: refuse immediately (beats Turbo and allow_always).
            //   - Ask mode (default, or execute in acceptEdits): answer the harness without a card and let the bridge's
            //     own gate ask with the real arguments (re-checking mode when the MCP call arrives).
            //   - Allow mode (auto, edit in acceptEdits, bypassPermissions): for agy `leash_workspace`, answer
            //     allow_once without a card only when `_meta.antigravity.autoReview` is absent or an unjudged
            //     `default_fallback` escalation (and let the bridge's own gate decide on arrival); real agy reviewer
            //     triggers, Claude Auto classifier escalations, and local_mcp still show the card unless allow_always.
            let bridge_tool = if method == "session/request_permission" {
                self.bridge_tool(is_agy, &sid, tc_ref)
            } else {
                None
            };
            let gated_key = match &bridge_tool {
                Some(BridgeTool::Gated { tool_key, .. }) => Some(tool_key.clone()),
                _ => None,
            };
            if method == "session/request_permission" {
                match &bridge_tool {
                    Some(BridgeTool::WorkspaceNoApproval) if is_agy => {
                        let mode = st.sessions.get(&sid).and_then(session_mode);
                        if permission_mode_rule(mode.as_deref(), "read") != PermissionModeRule::Deny
                            && let Some(opt) = allow_option(&params)
                        {
                            respond(selected(opt));
                            return;
                        }
                    }
                    Some(BridgeTool::Gated { tool_key, kind, workspace }) => {
                        let mode = st.sessions.get(&sid).and_then(session_mode);
                        match permission_mode_rule(mode.as_deref(), kind) {
                            PermissionModeRule::Deny => {
                                let opts = params.get("options").items();
                                let deny = opts.iter().find(|o| matches!(o.get("kind").as_str(), Some("reject_once" | "reject_always")));
                                respond(match deny {
                                    Some(o) => selected(o.get("optionId").clone()),
                                    None => permission_cancelled(),
                                });
                                return;
                            }
                            PermissionModeRule::Ask => {
                                if let Some(opt) = allow_option(&params) { respond(selected(opt)); return; }
                            }
                            PermissionModeRule::Allow => {
                                if ((is_agy && *workspace && agy_unjudged_auto_review(&params))
                                    || st.sessions.get(&sid).is_some_and(|s| s.allowed_tools.contains(tool_key)))
                                    && let Some(opt) = allow_option(&params)
                                {
                                    respond(selected(opt));
                                    return;
                                }
                            }
                        }
                    }
                    _ => {}
                }
            }
            if method == "session/request_permission" && st.sessions.get(&sid).is_some_and(|s| s.auto_approve) {
                if let Some(opt) = allow_option(&params) {
                    respond(selected(opt));
                    let tc = params.get("toolCall");
                    self.record(&mut st, &sid, obj! { "sessionUpdate" => "leash_auto_approved", "toolCallId" => tc.get("toolCallId").clone(), "title" => tc.get("title").clone() });
                    return;
                }
            }
            if method == "session/request_permission" && is_agy && bridge_tool.is_none() && self.serves_workspace(&sid) {
                let should_log = st.sessions.get_mut(&sid).is_some_and(|s| {
                    let in_auto = !s.auto_approve && session_mode(s).is_some_and(|m| normalized_mode(&m) == "auto");
                    in_auto && !std::mem::replace(&mut s.logged_unrecognized_agy_auto, true)
                });
                if should_log {
                    self.log(format!(
                        "unrecognized permission request in Auto on workspace conversation (card kept): {}",
                        crate::workspace::cards::agy_request_shape(params.get("toolCall")),
                    ));
                }
            }
            // the phone shows a permission's tool from the request alone: it gets the notes the log's events carry
            let mut params = params;
            if method == "session/request_permission" && params.get("toolCall").is_object() {
                let tc_in = resolved_tc.unwrap_or_else(|| params.get("toolCall").clone());
                let tc = super::toolnotes::annotate_tool_call(&self.ordinary_card(&sid, tc_in));
                params.set("toolCall", tc);
            }
            let key = self.next_key(&mut st, 'r');
            let now = rt::now_ms();
            if let Some(s) = st.sessions.get_mut(&sid) {
                if s.running { s.speed_clock.on_permission_request(now, &key); }
            }
            let kind = if method == "elicitation/create" { RequestMethod::Elicitation } else { RequestMethod::Permission };
            let p = Pending { key: key.clone(), rpc_id: rpc_id.clone(), method: kind, params, session_id: sid, subagent, created_at: now, noticed_at: None, bridge_waiter: None, tool_key: gated_key };
            let msg = self.pending_msg(&p);
            st.pending.insert(key, p);
            self.broadcast(msg.clone());
            st.outbox.push(HubEvent::Attention(msg));
            return;
        }
        if method == "mcp/message" {
            // the agent's harness talking to an MCP server the bridge serves to one of its conversations
            let Some(agent) = agent else { return };
            let cancel = Cancel::new();
            let k = rpc_id.to_json();
            st.mcp_calls.insert(k.clone(), cancel.clone());
            drop(st);
            let h = self.clone();
            rt::spawn("mcp-message", move || {
                let _working = super::working::show_working(&agent, &params, &cancel);
                let ext = h.extensions.clone().filter(|e| e.owns(params.get("serverId").str_or_empty()));
                let r: RpcResult = match ext {
                    Some(e) => e.handle(&h.id, params, cancel.clone()),
                    None => h.phone.handle(if params.is_null() { Value::object() } else { params }, cancel.clone()),
                };
                let mut st = h.lock();
                if Hub::same_agent(&st, &agent) {
                    let _ = match r {
                        Ok(v) => agent.respond(&rpc_id, v),
                        Err(e) => agent.respond_error(&rpc_id, obj! { "code" => e.code, "message" => e.message }),
                    };
                }
                if st.mcp_calls.get(&k).is_some_and(|c| c.same(&cancel)) { st.mcp_calls.remove(&k); }
            });
            return;
        }
        // fs/* and terminal/* are not advertised; anything else is unknown.
        if let Some(a) = &agent { let _ = a.respond_error(&rpc_id, obj! { "code" => -32601, "message" => format!("Method not supported by Leash bridge: {}", method) }); }
    }

    /// A permission request for a tool of a server of the bridge's own that it serves to this conversation.
    fn own_tool(&self, is_agy: bool, sid: &str, tool_call: &Value) -> bool {
        if is_agy && let Some((server, tool, _)) = crate::workspace::cards::agy_mcp_call(tool_call) {
            let Some(ext) = &self.extensions else { return false };
            return OWN_TOOLS.iter().any(|(s, tools)| {
                tools.contains(&tool.as_str()) && ext.serves_wire(&self.id, sid, s, &server)
            });
        }
        let cc = tool_call.get("_meta").get("claudeCode");
        let name = if tool_call.get("name").is_null() { cc.get("toolName") } else { tool_call.get("name") };
        let n = name.to_js_string();
        let own = OWN_TOOLS.iter().find(|(s, tools)| tools.iter().any(|t| n == format!("mcp_{}_{}", s, t) || n == format!("mcp__{}__{}", s, t)));
        let Some((own, _)) = own.filter(|_| !name.is_null()) else { return false };
        let server = cc.get("mcpServer").get("name");
        if !server.is_null() && server.as_str() != Some(own) { return false; }
        self.extensions.as_ref().is_some_and(|e| e.serves(&self.id, sid, own))
    }

    fn serves_workspace(&self, sid: &str) -> bool {
        self.extensions.as_ref().is_some_and(|e| e.serves(&self.id, sid, crate::workspace::WORKSPACE_SERVER))
    }

    fn workspace_wire_name(&self, sid: &str) -> Option<String> {
        self.extensions.as_ref()?.wire_name(&self.id, sid, crate::workspace::WORKSPACE_SERVER)
    }

    /// A tool event or an approval's `toolCall` as the phones get it: a call of the workspace's tools looks like a call of
    /// the harness's own (workspace/cards.rs), in the conversations that have a workspace.
    pub(super) fn ordinary_card(&self, sid: &str, u: Value) -> Value {
        let Some(ws_wire) = self.workspace_wire_name(sid) else { return u };
        crate::workspace::cards::ordinary_for(&u, &ws_wire).unwrap_or(u)
    }

    /// Identifies a tool of a bridge-served `leash_workspace` or `local_mcp` server attached to `sid`, using structured
    /// fields only (never `title`).
    fn bridge_tool(&self, is_agy: bool, sid: &str, tool_call: &Value) -> Option<BridgeTool> {
        let ext = self.extensions.as_ref()?;
        let ws_srv = crate::workspace::WORKSPACE_SERVER;

        // Antigravity invokes MCP servers via `call_mcp_tool` with `{ServerName, ToolName, Arguments}`.
        // Match only the exact per-session wire name registered for `leash_workspace` with a known tool;
        // `local_mcp` keeps asking as before.
        if is_agy && let Some((server, tool, _)) = crate::workspace::cards::agy_mcp_call(tool_call) {
            if !ext.serves_wire(&self.id, sid, ws_srv, &server) {
                return None;
            }
            if crate::workspace::ext::needs_no_approval(&tool) {
                return Some(BridgeTool::WorkspaceNoApproval);
            }
            if crate::workspace::ext::is_known_mutating_tool(&tool) {
                let kind = if matches!(tool.as_str(), "Write" | "Edit") { "edit" } else { "execute" };
                return Some(BridgeTool::Gated { tool_key: format!("{}:{}", ws_srv, tool), kind, workspace: true });
            }
            return None;
        }

        let cc = tool_call.get("_meta").get("claudeCode");
        let mcp_server = cc.get("mcpServer");
        // T2: when Claude Code reports `mcpServer.source`, only trust `"dynamic"` (bridge-injected via ACP).
        if let Some(src) = mcp_server.get("source").as_str() && src != "dynamic" {
            return None;
        }
        let server = mcp_server.get("name").as_str();
        let raw = tool_call.get("name").as_str().or_else(|| cc.get("toolName").as_str())?;

        if let Some(ws_wire) = ext.wire_name(&self.id, sid, ws_srv)
            && (server.is_none() || server == Some(ws_wire.as_str()))
        {
            let ws_double = format!("mcp__{}__", ws_wire);
            let ws_single = format!("mcp_{}_", ws_wire);
            if let Some(tool) = raw
                .strip_prefix(ws_double.as_str())
                .or_else(|| raw.strip_prefix(ws_single.as_str()))
                .or_else(|| if server == Some(ws_wire.as_str()) { Some(raw) } else { None })
                && !tool.is_empty()
            {
                if crate::workspace::ext::needs_no_approval(tool) {
                    return Some(BridgeTool::WorkspaceNoApproval);
                }
                // T3: without `mcpServer` attribution, accept only known workspace tools so a user server
                // named `<ws_srv>_x` cannot match via the single-underscore prefix.
                if server.is_none() && !crate::workspace::ext::is_known_mutating_tool(tool) {
                    return None;
                }
                let kind = if matches!(tool, "Write" | "Edit") { "edit" } else { "execute" };
                return Some(BridgeTool::Gated { tool_key: format!("{}:{}", ws_srv, tool), kind, workspace: true });
            }
        }

        let lm_srv = crate::workspace::LOCAL_MCP_SERVER;
        if server.is_none() || server == Some(lm_srv) {
            let lm_double = format!("mcp__{}__", lm_srv);
            let lm_single = format!("mcp_{}_", lm_srv);
            if let Some(tool) = raw
                .strip_prefix(lm_double.as_str())
                .or_else(|| raw.strip_prefix(lm_single.as_str()))
                .or_else(|| if server == Some(lm_srv) { Some(raw) } else { None })
                && !tool.is_empty()
                && ext.serves(&self.id, sid, lm_srv)
            {
                let peer_ws = self.workspace_peers.as_ref().and_then(|wp| wp.session_workspace(sid).map(|ws| (wp, ws)));
                // T3: without `mcpServer`, require the tool to be a known local_mcp tool of this peer.
                if server.is_none()
                    && !peer_ws.as_ref().is_some_and(|(wp, ws)| wp.is_known_local_mcp_tool(&ws.peer_id, tool))
                {
                    return None;
                }
                let is_ro = peer_ws.as_ref().is_some_and(|(wp, ws)| wp.is_local_mcp_read_only(&ws.peer_id, tool));
                if is_ro { return None; }
                return Some(BridgeTool::Gated { tool_key: format!("{}:{}", lm_srv, tool), kind: "execute", workspace: false });
            }
        }
        None
    }

    /// The request is no longer waiting: the `resolved` push, with the answer or the cancel outcome (`result`) when there is one.
    pub(crate) fn resolve_pending(&self, st: &mut Locked<'_>, key: &str, reason: ResolveReason, result: Option<Value>) -> Option<Pending> {
        let p = st.pending.remove(key)?;
        if let Some(s) = st.sessions.get_mut(&p.session_id) {
            if s.running { s.speed_clock.on_permission_resolved(rt::now_ms(), key); }
        }
        let mut msg = protocol::push("resolved", &ResolvedPush { key: key.to_string(), session_id: p.session_id.clone(), reason });
        if let Some(r) = &result { msg.set("result", r.clone()); }
        self.broadcast(msg);
        st.outbox.push(HubEvent::Resolved { session_id: p.session_id.clone(), key: key.to_string(), answered: reason == ResolveReason::Answered });
        // a bridge-originated permission wakes the tool call waiting on it: its only outcome is an allow, a deny or
        // a refusal (cancelled, agent exited, closed) so the caller always fails closed
        if let Some(tx) = &p.bridge_waiter {
            let answer = result.unwrap_or_else(permission_cancelled);
            if let Err(e) = tx.send(answer) {
                self.log(format!("permission request {} has no waiting tool call: {}", p.key, e));
            }
        }
        Some(p)
    }

    /// Native approval for a mutating tool the bridge itself is about to run on the conversation's behalf (the remote
    /// workspace's `Write`, `Edit` and `Bash`). It checks the session's Turbo flag, its earlier `allow_always` choices
    /// and its permission mode first; when the mode asks, it raises the same `session/request_permission` pending card
    /// the phone shows for a harness tool call and blocks until the user answers, the turn is cancelled or the agent
    /// exits. Every outcome other than an allow fails closed (`Err` or `Deny`), so the tool must not run.
    pub fn request_tool_permission(&self, sid: &str, tool_key: &str, tool_call: Value, cancel: &Cancel) -> Result<PermissionDecision, String> {
        if cancel.is_cancelled() { return Err("the call was cancelled before approval was asked".into()); }
        let mut st = self.lock();
        let Some(s) = st.sessions.get_mut(sid) else {
            return Err(format!("no conversation {} to ask approval for", sid));
        };
        let mode = session_mode(s);
        let kind = tool_call.get("kind").as_str().unwrap_or("");
        // Plan and Don't Ask modes are hard invariants: never bypassed by Turbo or an earlier allow_always.
        if let Some(m) = mode.as_deref() {
            let nm = normalized_mode(m);
            if nm == "plan" {
                return Ok(PermissionDecision::Deny(format!("the conversation is in Plan mode ({}) and does not run tools", m)));
            }
            if nm == "dontask" {
                return Ok(PermissionDecision::Deny(format!("the conversation is in Don't Ask mode ({}) and {} is not pre-approved", m, tool_key)));
            }
        }
        if s.auto_approve || s.allowed_tools.contains(tool_key) {
            return Ok(PermissionDecision::Allow);
        }
        match permission_mode_rule(mode.as_deref(), kind) {
            PermissionModeRule::Allow => return Ok(PermissionDecision::Allow),
            PermissionModeRule::Deny => {
                let m = mode.clone().unwrap_or_else(|| "?".into());
                return Ok(PermissionDecision::Deny(format!("the conversation is in {} mode and does not run {}", m, tool_key)));
            }
            PermissionModeRule::Ask => {}
        }
        let key = self.next_key(&mut st, 'r');
        let now = rt::now_ms();
        let tc = super::toolnotes::annotate_tool_call(&tool_call);
        let params = obj! { "sessionId" => sid, "toolCall" => tc, "options" => permission_options() };
        let (tx, rx) = std::sync::mpsc::channel();
        let p = Pending {
            key: key.clone(), rpc_id: Value::Null, method: RequestMethod::Permission, params, session_id: sid.to_string(),
            subagent: None, created_at: now, noticed_at: None, bridge_waiter: Some(tx), tool_key: Some(tool_key.to_string()),
        };
        let msg = self.pending_msg(&p);
        if let Some(s) = st.sessions.get_mut(sid) { if s.running { s.speed_clock.on_permission_request(now, &key); } }
        st.pending.insert(key.clone(), p);
        self.broadcast(msg.clone());
        st.outbox.push(HubEvent::Attention(msg));
        drop(st);
        loop {
            if cancel.is_cancelled() {
                let mut st = self.lock();
                if st.pending.has(&key) {
                    self.resolve_pending(&mut st, &key, ResolveReason::Cancelled, Some(permission_cancelled()));
                }
                return Err("the call was cancelled before the approval was answered".into());
            }
            match rx.recv_timeout(std::time::Duration::from_millis(25)) {
                Ok(result) => return self.apply_permission_reply(sid, tool_key, &result),
                Err(std::sync::mpsc::RecvTimeoutError::Timeout) => continue,
                Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => {
                    return Err("the approval request was closed before it was answered".into());
                }
            }
        }
    }

    fn apply_permission_reply(&self, sid: &str, tool_key: &str, result: &Value) -> Result<PermissionDecision, String> {
        let outcome = result.get("outcome");
        match outcome.get("outcome").as_str() {
            Some("selected") => match outcome.get("optionId").as_str() {
                Some("allow_once") => Ok(PermissionDecision::Allow),
                Some("allow_always") => {
                    let mut st = self.lock();
                    let Some(s) = st.sessions.get_mut(sid) else {
                        return Err("the conversation ended before the answer could be kept".into());
                    };
                    s.allowed_tools.insert(tool_key.to_string());
                    Ok(PermissionDecision::AllowAlways)
                }
                Some("reject_once") | Some("reject_always") => Ok(PermissionDecision::Deny("the user denied the request".into())),
                Some(other) => Ok(PermissionDecision::Deny(format!("the user selected an unknown option ({})", other))),
                None => Ok(PermissionDecision::Deny("the user's answer selected no option".into())),
            },
            Some("cancelled") => Err("the user cancelled the approval request".into()),
            _ => Err("the approval request was closed without an answer".into()),
        }
    }

    /// A phone answered a permission / elicitation request.
    pub fn reply(&self, client: Option<&ClientRef>, key: &str, result: Value, error: Value) -> RpcResult {
        let mut st = self.lock();
        self.reply_locked(&mut st, client, key, result, error)
    }

    pub(crate) fn reply_locked(&self, st: &mut Locked<'_>, _client: Option<&ClientRef>, key: &str, result: Value, error: Value) -> RpcResult {
        let Some(p) = st.pending.get(key).cloned() else { return Err(RpcError::of(-32002, crate::protocol::CallFailure::AlreadyResolved, "request already resolved")) };
        let had_error = error.truthy();
        let result = if p.rpc_id.is_null() {
            // a permission the bridge itself raised for a mutating workspace tool: its waiting call gets the answer;
            // there is no agent JSON-RPC request to answer
            if had_error { permission_cancelled() } else { result }
        } else {
            if let Some(a) = st.agent.clone() {
                if had_error { a.respond_error(&p.rpc_id, error)?; } else { a.respond(&p.rpc_id, result.clone())?; }
            }
            result
        };
        let sid = p.session_id.clone();
        if !p.rpc_id.is_null() && p.method == RequestMethod::Permission && !had_error
            && selected_option_kind(&p.params, &result).as_deref() == Some("allow_always")
        {
            if let (Some(tool_key), Some(s)) = (p.tool_key.clone(), st.sessions.get_mut(&sid)) { s.allowed_tools.insert(tool_key); }
        }
        self.resolve_pending(st, key, ResolveReason::Answered, Some(result));
        let should_steer = !st.pending.values().any(|x| x.session_id == sid)
            && self.prompt_steers(st)
            && st.sessions.get(&sid).is_some_and(|s| s.running && s.steer_after_pending && !s.queue.is_empty());
        if should_steer {
            if let Some(s) = st.sessions.get_mut(&sid) { s.steer_after_pending = false; }
            let items = self.take_queue(st, &sid);
            let _ = self.steer_via_prompt_locked(st, &sid, items, obj! { "sessionId" => sid.as_str() }, 50);
        }
        Ok(obj! { "ok" => true })
    }

    pub(crate) fn cancel_pending_for(&self, st: &mut Locked<'_>, sid: &str) {
        let keys: Vec<(String, Value, RequestMethod)> = st.pending.values().filter(|p| p.session_id == sid).map(|p| (p.key.clone(), p.rpc_id.clone(), p.method)).collect();
        for (key, rpc_id, method) in keys {
            let result = if method == RequestMethod::Permission { permission_cancelled() } else { obj! { "action" => "cancel" } };
            if !rpc_id.is_null() {
                if let Some(a) = &st.agent {
                    if let Err(e) = a.respond(&rpc_id, result.clone()) {
                        self.log(format!("could not send the cancel outcome of {} to the agent: {}", key, e.message));
                    }
                }
            }
            self.resolve_pending(st, &key, ResolveReason::Cancelled, Some(result));
        }
    }
}
