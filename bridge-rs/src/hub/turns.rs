//! Turns: a phone's message starts one, waits in the queue for it to end, or steers into the running one after the current step.

use super::state::*;
use super::util::link_text;
use super::{subagents_running, Core, Hub, HubEvent, Locked, PromptAddition};
use crate::acp::{AcpProcess, RpcError, RpcResult};
use crate::client::ClientRef;
use super::calls::params_of;
use crate::json::Value;
use crate::protocol::{self, AgentFeature, CallFailure, CallProblem, LeashMeta, BridgeNotice, NoticeKind, NoticeSeverity, ContinueParams, OkResult, PromptHandling, PromptOutcome, PromptParams, QueuePush, RequeueParams, RequeueResult, TurnPush, UnqueueParams, UnqueueResult};
use crate::rt;
use crate::text::{js_slice, js_trim};

/// A block's text as Array.join writes it (null and undefined are empty).
fn join_text(v: &Value) -> String { if v.is_null() { String::new() } else { v.to_js_string() } }

fn synthetic() -> Value { LeashMeta::synthetic().meta() }

fn steered() -> Value { protocol::to_value(&PromptHandling::new(PromptOutcome::Steered)) }

pub const CONTINUE_PROMPT: &str = "<leash-continue>Continue from where you left off.</leash-continue>";

/// Append machine-only notes (already wrapped by projectnotes::wrap_notes) at the end of the prompt's text.
fn append_prompt_notes(prompt: &mut Vec<Value>, notes: &str) {
    if let Some(last) = prompt.iter_mut().rev().find(|b| b.get("type").as_str() == Some("text")) {
        let cur = join_text(last.get("text"));
        let joined = if cur.is_empty() { notes.to_string() } else { format!("{}\n\n{}", cur, notes) };
        last.set("text", joined);
    } else {
        prompt.push(obj! { "type" => "text", "text" => notes });
    }
}

/// Keep `synth_user_text` matching the prompt text sent to the agent, so its live echo is deduped.
fn append_synth_notes(s: &mut Session, notes: &str) {
    if notes.is_empty() { return; }
    if !s.synth_user_text.is_empty() { s.synth_user_text.push_str("\n\n"); }
    s.synth_user_text.push_str(notes);
}

fn merge_usage(acc: Option<Value>, next: Value) -> Value {
    let Some(prev) = acc else { return next };
    if !prev.is_object() { return next; }
    if !next.is_object() { return prev; }
    let mut out = prev;
    for k in ["inputTokens", "outputTokens", "thoughtTokens", "cachedReadTokens", "cachedWriteTokens", "totalTokens"] {
        let a = out.get(k).as_f64();
        let b = next.get(k).as_f64();
        if a.is_some() || b.is_some() { out.set(k, a.unwrap_or(0.0) + b.unwrap_or(0.0)); }
    }
    out
}

impl Hub {
    /// The turn's state to the phones, and to the Team board (who is working).
    pub(crate) fn broadcast_turn(&self, st: &mut Locked<'_>, sid: &str) {
        let subagents = subagents_running(st, sid);
        let Some(s) = st.sessions.get(sid) else { return };
        let busy = s.running || subagents > 0;
        let msg = TurnPush {
            agent_id: self.id.clone(), session_id: sid.to_string(), running: s.running, subagents: subagents as u64,
            stop_reason: if busy { None } else { s.last_stop_reason.clone() },
            started_at: (busy && s.turn_start > 0).then_some(s.turn_start),
            // the bridge's clock, as session/list's turnEndedAt and the read marks (bridge/read) are
            turn_ended_at: if busy { None } else { s.turn_ended_at },
            // for the phones' live tok/s estimate from streamed bytes (the model may change between turns)
            bytes_per_token: super::session_bytes_per_token(&**st, s),
        };
        let v = s.view();
        self.broadcast(protocol::push("turn", &msg));
        st.outbox.push(HubEvent::Turn(v));
    }

    /// A message from a phone. Idle: starts a turn (after anything still queued). Mid-turn: plain messages wait in the
    /// queue for the turn's end; `steer: true` injects after the current step without cancelling in-flight tools (via
    /// `_session/steering` or agy's overlapping `session/prompt`). An app's comes through `prompt_once` (sent.rs), the
    /// bridge's own (the Team, projects) here, and gets an id here.
    pub fn prompt(&self, client: Option<&ClientRef>, params: Value) -> RpcResult {
        self.prompt_cancellable(client, params, None)
    }

    /// Like `prompt`, aborted before starting if `cancel` fires first, or cancelling the turn if it fires after.
    pub fn prompt_cancellable(&self, client: Option<&ClientRef>, params: Value, cancel: Option<&rt::Cancel>) -> RpcResult {
        let mut params = params;
        let own = params.get("id").is_null();
        if own { params.set("id", crate::crypto::uuid()); }
        let p: PromptParams = params_of(&params)?;
        if cancel.is_some_and(rt::Cancel::is_cancelled) { return Ok(Value::Null); }
        { let st = self.lock(); self.require_agent(&st)?; }
        let sid = p.session_id;
        self.check_lock(&sid, true, self.locks_max_age_ms)?;
        let steer = p.steer == Some(true);
        let mut rest = params.clone();
        for k in ["steer", "id", "after"] { rest.remove(k); }
        let blocks: Vec<Value> = rest.get("prompt").as_array().cloned().unwrap_or_default();
        let mut st = self.lock();
        if cancel.is_some_and(rt::Cancel::is_cancelled) { return Ok(Value::Null); }
        st.interrupted_on_restart.remove(&sid);
        match st.sessions.get(&sid) {
            Some(s) if !s.loaded && s.released_elsewhere => return Err(RpcError::of(-32021, CallFailure::ChangedElsewhere, "conversation changed on another device; reload it before sending")),
            Some(s) if s.loaded => {}
            _ => return Err(RpcError::of(-32004, CallFailure::NotAttached, "attach to the session before prompting")),
        }
        if self.moved_on(&st, &sid, p.after.as_ref(), client) { return Ok(protocol::to_value(&PromptHandling::new(PromptOutcome::MovedOn))); }
        let mut item = if blocks.is_empty() { None } else { Some(self.queue_item(&mut st, blocks, client)) };
        if let Some(it) = item.as_mut().filter(|_| !own) { it.prompt_id = Some(p.id); }
        // one that may be called off goes by itself: what the user queued goes out after it, and stays when it is called off
        let alone = cancel.is_some();
        let s = st.sessions.get_mut(&sid).unwrap();
        if !s.running {
            s.steer_after_pending = false;
            let first = s.queue_rewound;
            let mut items = if alone { vec![] } else { self.take_queue(&mut st, &sid) };
            items.splice(if first { 0..0 } else { items.len()..items.len() }, item);
            if items.is_empty() { return Err(RpcError::new(-32602, "prompt required")); }
            drop(st);
            return self.run_turn_cancellable(&sid, items, rest, false, cancel);
        }
        if steer {
            if Core::protocol_steers(&st) {
                let mut items = if alone { vec![] } else { self.take_queue(&mut st, &sid) };
                items.extend(item);
                if items.is_empty() { return Err(RpcError::new(-32602, "prompt required")); }
                return self.steer_via_protocol(st, &sid, items, rest, cancel);
            }
            if self.prompt_steers(&st) {
                let has_pending = st.pending.values().any(|p| p.session_id == sid);
                if has_pending {
                    let id = item.as_ref().map(|i| i.id.clone());
                    let s = st.sessions.get_mut(&sid).unwrap();
                    let news: Vec<QueueItem> = item.iter().cloned().collect();
                    if let Some(it) = item { s.queue.push(it); }
                    if s.queue.is_empty() { return Err(RpcError::new(-32602, "prompt required")); }
                    s.steer_after_pending = true;
                    s.hold_queue = false;
                    self.sent_queued(&mut st, &news);
                    self.broadcast_queue(&st, &sid);
                    return Ok(protocol::to_value(&PromptHandling::queued(PromptOutcome::QueuedToSteer, id)));
                }
                let mut items = if alone { vec![] } else { self.take_queue(&mut st, &sid) };
                items.extend(item);
                if items.is_empty() { return Err(RpcError::new(-32602, "prompt required")); }
                return self.steer_via_prompt_cancellable(&mut st, &sid, items, rest, 0, cancel.cloned());
            }
            return Err(RpcError::of(-32601, CallProblem::unsupported(&self.id, AgentFeature::Steering), format!("{} does not support steering mid-turn", self.label)));
        }
        let Some(item) = item else { return Err(RpcError::new(-32602, "prompt required")) };
        let id = item.id.clone();
        self.sent_queued(&mut st, std::slice::from_ref(&item));
        st.sessions.get_mut(&sid).unwrap().queue.push(item);
        self.broadcast_queue(&st, &sid);
        Ok(protocol::to_value(&PromptHandling::queued(PromptOutcome::Queued, Some(id))))
    }

    /// Resume an interrupted turn (e.g. after bridge/agent restart or max_tokens) with a tagged prompt that renders
    /// as a subtle divider instead of a user bubble, across all agents (agy, Claude Code, Codex).
    pub fn continue_turn(&self, client: Option<&ClientRef>, params: Value) -> RpcResult {
        let p: ContinueParams = params_of(&params)?;
        { let st = self.lock(); self.require_agent(&st)?; }
        let sid = p.session_id;
        self.check_lock(&sid, true, self.locks_max_age_ms)?;
        let mut st = self.lock();
        st.interrupted_on_restart.remove(&sid);
        match st.sessions.get(&sid) {
            Some(s) if !s.loaded && s.released_elsewhere => return Err(RpcError::of(-32021, CallFailure::ChangedElsewhere, "conversation changed on another device; reload it before sending")),
            Some(s) if s.loaded => {}
            _ => return Err(RpcError::of(-32004, CallFailure::NotAttached, "attach to the session before prompting")),
        }
        if st.sessions.get(&sid).is_some_and(|s| s.running) {
            return Ok(protocol::to_value(&PromptHandling::new(PromptOutcome::AlreadyRunning)));
        }
        let item = self.queue_item(&mut st, vec![obj! { "type" => "text", "text" => CONTINUE_PROMPT }], client);
        let s = st.sessions.get_mut(&sid).unwrap();
        s.steer_after_pending = false;
        s.last_stop_reason = None;
        let mut items = vec![item];
        items.extend(self.take_queue(&mut st, &sid));
        drop(st);
        self.run_turn(&sid, items, obj! { "sessionId" => sid.as_str() }, false)
    }

    fn steer_via_protocol(&self, mut st: Locked<'_>, sid: &str, mut items: Vec<QueueItem>, params: Value, cancel: Option<&rt::Cancel>) -> RpcResult {
        if cancel.is_some_and(rt::Cancel::is_cancelled) { return Ok(Value::Null); }
        self.echo(&mut st, sid, &mut items);
        let mut blocks: Vec<Value> = items.iter().flat_map(|it| it.blocks.iter().cloned()).collect();
        let agent = st.agent.clone();
        self.sent_steering(&mut st, &items, true);
        drop(st);
        self.save_sent();
        if cancel.is_some_and(rt::Cancel::is_cancelled) { return Ok(Value::Null); }
        let notes = self.take_project_prompt(sid);
        if cancel.is_some_and(rt::Cancel::is_cancelled) {
            if let Some(n) = notes { n.finish(false); }
            return Ok(Value::Null);
        }
        if let Some(n) = &notes {
            append_prompt_notes(&mut blocks, &n.text);
            if let Some(s) = self.lock().sessions.get_mut(sid) { append_synth_notes(s, &n.text); }
        }
        let r = agent.map(|a| a.call_cancellable("_session/steering", obj! { "sessionId" => sid, "prompt" => blocks, "_meta" => obj! { "steering" => obj! { "idleBehavior" => "promptRequired" } } }, 0, cancel));
        {
            let mut st = self.lock();
            self.sent_steering(&mut st, &items, false);
        }
        match r {
            Some(Ok(r)) if r.get("outcome").as_str() == Some("injected") => {
                {
                    // the turn it went into may be over by now
                    let mut st = self.lock();
                    if st.sessions.get(sid).is_some_and(|s| !s.running) { self.sent_done(&mut st, sid); }
                }
                self.save_sent();
                if let Some(n) = notes { n.finish(!cancel.is_some_and(rt::Cancel::is_cancelled)); }
                return Ok(steered());
            }
            Some(Err(e)) => {
                if let Some(n) = notes { n.finish(false); }
                if e.code == -32601 { self.lock().steering_broken = true; }
                self.log(format!("steering failed, sending as a prompt: {}", e.message));
            }
            _ => {
                if let Some(n) = notes { n.finish(false); }
            }
        }
        for it in &mut items { it.echoed = true; }
        self.run_turn_cancellable(sid, items, params, false, cancel)
    }

    pub(crate) fn attach_project_prompt(&self, sid: &str, prompt: &mut Vec<Value>) -> Option<PromptAddition> {
        let notes = self.take_project_prompt(sid)?;
        append_prompt_notes(prompt, &notes.text);
        if let Some(s) = self.lock().sessions.get_mut(sid) { append_synth_notes(s, &notes.text); }
        Some(notes)
    }

    pub(crate) fn steer_via_prompt_locked(&self, st: &mut Locked<'_>, sid: &str, items: Vec<QueueItem>, params: Value, delay_ms: u64) -> RpcResult {
        self.steer_via_prompt_cancellable(st, sid, items, params, delay_ms, None)
    }

    fn steer_via_prompt_cancellable(&self, st: &mut Locked<'_>, sid: &str, items: Vec<QueueItem>, params: Value, delay_ms: u64, cancel: Option<rt::Cancel>) -> RpcResult {
        if cancel.as_ref().is_some_and(rt::Cancel::is_cancelled) { return Ok(Value::Null); }
        if let Err(e) = self.require_agent(st) { self.back_to_queue(st, sid, &items); return Err(e); }
        let (agent, mut prompt) = self.prepare_turn_locked(st, sid, items, false, None)?;
        let h = self.clone();
        let sid = sid.to_string();
        rt::spawn("steer-prompt", move || {
            if delay_ms > 0 { std::thread::sleep(std::time::Duration::from_millis(delay_ms)); }
            let notes = if cancel.as_ref().is_some_and(rt::Cancel::is_cancelled) { None } else { h.attach_project_prompt(&sid, &mut prompt) };
            if let Err(e) = h.exec_turn_call_cancellable(&sid, agent, prompt, params, notes, cancel.as_ref()) {
                h.log(format!("steered prompt failed: {}", e.message));
            }
        });
        Ok(steered())
    }

    pub(crate) fn queue_item(&self, st: &mut State, blocks: Vec<Value>, client: Option<&ClientRef>) -> QueueItem {
        let text = blocks.iter().filter(|b| b.get("type").as_str() == Some("text")).map(|b| join_text(b.get("text"))).collect::<Vec<_>>().join("\n");
        // a project's prompt shows as its words, whoever sends it (a dropped one can be queued again)
        let note = blocks.iter().find_map(|b| super::projectnotes::unwrap(&st.project_key, b.get("text").str_or_empty())).map(|(n, _)| n);
        let links: Vec<&Value> = blocks.iter().filter(|b| b.get("type").as_str() == Some("resource_link")).collect();
        let with_links = |text: &str| std::iter::once(text.to_string()).chain(links.iter().map(|b| link_text(b))).filter(|s| !s.is_empty()).collect::<Vec<_>>().join("\n");
        let sent_text = with_links(&text);
        let text = if note.is_none() { text } else {
            blocks.iter().filter(|b| b.get("type").as_str() == Some("text")).map(|b| join_text(super::projectnotes::words_block(&st.project_key, b).get("text"))).collect::<Vec<_>>().join("\n")
        };
        let echo_text = if note.is_none() { sent_text.clone() } else { with_links(&text) };
        QueueItem {
            id: self.next_key(st, 'q'),
            image_count: blocks.iter().filter(|b| b.get("type").as_str() == Some("image")).count(),
            file_count: links.len(),
            echo_text, sent_text, note, text, blocks, client_id: client.map(|c| c.wire_id()), at: rt::now_ms(), echoed: false,
            waited: false, prompt_id: None, device: super::sent::device_of(client),
        }
    }

    pub(crate) fn take_queue(&self, st: &mut State, sid: &str) -> Vec<QueueItem> {
        let Some(s) = st.sessions.get_mut(sid) else { return vec![] };
        s.queue_rewound = false;
        if s.queue.is_empty() { return vec![]; }
        let mut items = std::mem::take(&mut s.queue);
        for it in &mut items { it.waited = true; }
        self.broadcast_queue(st, sid);
        items
    }

    /// The agent cannot take `items`: those that waited in the queue wait there again (the others are told no).
    fn back_to_queue(&self, st: &mut State, sid: &str, items: &[QueueItem]) {
        let waited: Vec<QueueItem> = items.iter().filter(|it| it.waited && !it.echoed).cloned().collect();
        if waited.is_empty() { return; }
        let Some(s) = st.sessions.get_mut(sid) else { return };
        s.queue.splice(0..0, waited);
        self.broadcast_queue(st, sid);
    }

    pub(crate) fn broadcast_queue(&self, st: &State, sid: &str) {
        let items = st.sessions.get(sid).map(Session::queue_summary).unwrap_or_default();
        self.broadcast(protocol::push("queue", &QueuePush { agent_id: self.id.clone(), session_id: sid.to_string(), items }));
    }

    pub(crate) fn cancel_turn(&self, st: &mut Locked<'_>, sid: &str) {
        self.cancel_pending_for(st, sid);
        if let Some(a) = &st.agent { let _ = a.notify("session/cancel", obj! { "sessionId" => sid }); }
    }

    /// Echo user messages into the log so every device (and reconnects) see them.
    fn echo(&self, st: &mut Locked<'_>, sid: &str, items: &mut [QueueItem]) {
        self.sent_running(st, sid, items);
        for it in items.iter_mut() {
            let Some(s) = st.sessions.get_mut(sid) else { return };
            // the text also dedupes the agent's own echo of it (a steering fallback re-sends an echoed item)
            if !it.sent_text.is_empty() {
                if !s.synth_user_text.is_empty() { s.synth_user_text.push('\n'); }
                s.synth_user_text.push_str(&it.sent_text);
            }
            if it.echoed { continue; }
            it.echoed = true;
            for block in &it.blocks {
                let content = if it.note.is_some() { super::projectnotes::words_block(&st.project_key, block) } else { block.clone() };
                let u = obj! { "sessionUpdate" => "user_message_chunk", "content" => content, "_meta" => LeashMeta { synthetic: Some(true), client_id: it.client_id.clone(), prompt_id: it.prompt_id.clone(), project: it.note.clone(), ..Default::default() }.meta() };
                self.record(st, sid, u);
            }
            // a project's own notes are no one's words: a message written before them still fits
            if it.note.is_none() { if let Some(s) = st.sessions.get_mut(sid) { s.wrote(it.device.clone()); } }
        }
    }

    pub(crate) fn prepare_turn_locked(&self, st: &mut Locked<'_>, sid: &str, mut items: Vec<QueueItem>, continued: bool, notes: Option<&str>) -> RpcResult<(AcpProcess, Vec<Value>)> {
        let agent = self.require_agent(st)?;
        let Some(s) = st.sessions.get_mut(sid) else { return Err(RpcError::of(-32004, CallFailure::UnknownSession, "unknown session")) };
        if s.prompt_suggestions.take().is_some() {
            self.push_ephemeral_update(s, obj! { "sessionUpdate" => "prompt_suggestions_update", "suggestions" => Value::Array(vec![]) });
        }
        let was_running = s.running && !continued;
        if !was_running {
            self.forget_compaction(s);
            s.synth_user_text.clear();
            s.turn_seq = s.seq;   // the turn's log starts after turn_seq (team.rs reads it)
            s.accum_usage = None;
            s.accum_models.clear();
            s.turn_usage_fallback = None;
            s.turn_cost_latest = None;
        }
        s.steer_after_pending = false;
        self.echo(st, sid, &mut items);
        let s = st.sessions.get_mut(sid).unwrap();
        if let Some(u) = &s.unlisted {
            let first = items.iter().find(|it| !it.text.is_empty()).map(|it| js_slice(js_trim(&it.text).split('\n').next().unwrap_or(""), 0, Some(100)).to_string()).filter(|t| !t.is_empty());
            let title = if u.title.is_null() { first.into() } else { u.title.clone() };
            s.unlisted = Some(Unlisted { at: rt::iso_now(), title, prompted: true });
        }
        let mut prompt: Vec<Value> = items.iter().flat_map(|it| it.blocks.iter().cloned()).collect();
        // "!" commands run since the last prompt reach the model with this one (already on screen, so not echoed again)
        if !s.shell_context.is_empty() {
            let ctx = std::mem::take(&mut s.shell_context);
            let joined = ctx.join("\n");
            s.synth_user_text = if s.synth_user_text.is_empty() { joined } else { format!("{}\n{}", joined, s.synth_user_text) };
            let mut p: Vec<Value> = ctx.into_iter().map(|text| obj! { "type" => "text", "text" => text }).collect();
            p.extend(prompt);
            prompt = p;
        }
        if let Some(n) = notes {
            append_prompt_notes(&mut prompt, n);
            append_synth_notes(s, n);
        }
        s.inflight += 1;
        s.running = true;
        let model = super::session_model_key(s);
        let bytes_per_token = st.bytes_per_token.get(Some(&model));
        let s = st.sessions.get_mut(sid).unwrap();
        if !was_running {
            let now = rt::now_ms();
            s.turn_start = now;
            s.turn_first_output = 0;
            s.speed_clock.reset(now, bytes_per_token, s.context_used);
            s.last_stop_reason = None;
            s.last_error = None;
            s.agent_gone = false;
            s.end_pending = false;
            self.broadcast_turn(st, sid);
        }
        Ok((agent, prompt))
    }

    pub(crate) fn exec_turn_call(&self, sid: &str, agent: AcpProcess, prompt: Vec<Value>, params: Value, notes: Option<PromptAddition>) -> RpcResult {
        self.exec_turn_call_cancellable(sid, agent, prompt, params, notes, None)
    }

    fn exec_turn_call_cancellable(&self, sid: &str, agent: AcpProcess, prompt: Vec<Value>, params: Value, notes: Option<PromptAddition>, cancel: Option<&rt::Cancel>) -> RpcResult {
        let mut call = super::util::spread(&Value::object(), &params);
        call.set("sessionId", sid);
        call.set("prompt", prompt);
        self.save_sent();
        let (hub, cancel_sid) = (self.clone(), sid.to_string());
        let r = agent.call_on_cancel("session/prompt", call, 0, cancel, move |_| {
            let _ = hub.cancel(&cancel_sid);
        });
        // Settle the notes addition outside the hub lock and before any queued prompt runs.
        if let Some(n) = notes {
            let cancelled = cancel.is_some_and(rt::Cancel::is_cancelled);
            let delivered = !cancelled && r.as_ref().is_ok_and(|v| !matches!(v.get("stopReason").as_str(), Some("error" | "cancelled")));
            n.finish(delivered);
        }
        let mut st = self.lock();
        let lock_own_writes = st.lock_own_writes;
        let agent_ok = Self::same_agent(&st, &agent) && st.agent_state == "ready";
        let Some(s) = st.sessions.get_mut(sid) else { return r };
        match &r {
            Ok(v) => {
                s.last_stop_reason = Some(if v.get("stopReason").is_null() { "end_turn".into() } else { v.get("stopReason").to_js_string() });
                let usage = v.get("usage").clone();
                let fallback_model = crate::usage::resolve_session_model(&s.config_options, s.last_usage_model.as_deref());
                let models = crate::usage::extract_prompt_usage(v, s.turn_usage_fallback.as_ref(), &fallback_model);
                crate::usage::merge_model_entries(&mut s.accum_models, models);
                if s.inflight <= 1 {
                    self.note_turn_cache(s);
                    let total = merge_usage(s.accum_usage.take(), usage);
                    self.record_turn_stats(&mut st, sid, total);
                } else {
                    s.accum_usage = Some(merge_usage(s.accum_usage.take(), usage));
                }
            }
            Err(e) => {
                s.last_stop_reason = Some("error".into());
                s.last_error = Some(e.message.clone());
                s.agent_gone = e.problem.as_ref().is_some_and(|p| p.kind == CallFailure::AgentExited);
                if s.inflight <= 1 {
                    self.record_partial_turn_usage(&mut st, sid);
                }
                let notice = BridgeNotice { notice: NoticeKind::PromptFailed, severity: NoticeSeverity::Error, description: Some(e.message.clone()), compaction: None };
                self.record(&mut st, sid, notice.update(synthetic()));
            }
        }
        // Another prompt sent while running (agy mid-turn steer or protocol-steering fallback) shares the same turn; only the last one finishing clears it.
        let s = st.sessions.get_mut(sid).unwrap();
        s.inflight -= 1;
        if s.inflight > 0 { return r; }
        s.inflight = 0;
        if s.agent_gone { self.sent_left_open(&mut st, sid) } else { self.sent_done(&mut st, sid) }
        let s = st.sessions.get_mut(sid).unwrap();
        s.accum_usage = None;
        s.accum_models.clear();
        s.turn_usage_fallback = None;
        s.turn_cost_latest = None;
        let now = rt::now_ms();
        s.turn_ended_at = Some(now);
        s.last_active = now;
        if lock_own_writes { s.ext_baseline = Some((now + 3000) as f64); }   // our own turn just wrote the shared status DB
        self.publish_cache(&mut st, sid);
        let s = st.sessions.get_mut(sid).unwrap();
        // Queued messages go out right away (running stays true, no idle blip); a plain Stop or a failure keeps them.
        let stop = s.last_stop_reason.clone().unwrap_or_default();
        let flush = !s.queue.is_empty() && agent_ok && s.loaded && stop != "error" && !s.hold_queue && stop != "cancelled";
        // Synthetic agy subagents have no separate ACP completion event: settle them before checking background work.
        let settle = match stop.as_str() { "cancelled" => "cancelled", "error" => "error", _ => "end_turn" };
        self.settle_synthetic_subagents(&mut st, sid, settle);
        // background subagents still working: the turn ends with the last of them (subagents_changed)
        let end_pending = !flush && subagents_running(&st, sid) > 0;
        let s = st.sessions.get_mut(sid).unwrap();
        s.end_pending = end_pending;
        s.steer_after_pending = false;
        s.hold_queue = false;
        s.approved_once_calls.clear();
        if !end_pending { let v = s.view(); st.outbox.push(HubEvent::TurnEnd(v)); }
        st.agy_calls.forget(sid);
        if flush {
            let items = self.take_queue(&mut st, sid);
            drop(st);
            let h = self.clone();
            let sid = sid.to_string();
            rt::spawn("queued", move || {
                if let Err(e) = h.run_turn(&sid, items, obj! { "sessionId" => sid.as_str() }, true) { h.log(format!("queued prompt failed: {}", e.message)); }
            });
        } else {
            let s = st.sessions.get_mut(sid).unwrap();
            s.running = false;
            s.synth_user_text.clear();
            self.broadcast_turn(&mut st, sid);
            drop(st);
        }
        self.save_sent();
        r
    }

    /// Send `items` (merged into one prompt) as a turn; joins the running one when a prompt is already in flight.
    pub(crate) fn run_turn(&self, sid: &str, items: Vec<QueueItem>, params: Value, continued: bool) -> RpcResult {
        self.run_turn_cancellable(sid, items, params, continued, None)
    }

    fn run_turn_cancellable(&self, sid: &str, items: Vec<QueueItem>, params: Value, continued: bool, cancel: Option<&rt::Cancel>) -> RpcResult {
        // Capture a lightweight git working-tree snapshot before a top-level user turn runs so "Undo to this point"
        // can optionally revert workspace files. Runs outside the hub lock and silently skips non-git dirs and
        // desktop peer workspace sessions (their files live on the desktop, never on the bridge host — BR S2).
        let is_peer_ws = self.workspace_peers.as_ref().is_some_and(|wp| wp.session_workspace(sid).is_some());
        let checkpoint_cwd: Option<String> = if super::undo::is_continue_only(&items) || is_peer_ws {
            None
        } else {
            let st = self.lock();
            st.sessions.get(sid)
                .filter(|s| !s.running || continued)
                .and_then(|s| s.cwd.clone())
                .filter(|c| !c.is_empty())
        };
        let captured_cp = checkpoint_cwd.as_deref().and_then(|cwd| self.capture_checkpoint(cwd));
        let prompt_text = if captured_cp.is_some() { super::undo::queue_items_prompt_text(&items) } else { String::new() };
        if cancel.is_some_and(rt::Cancel::is_cancelled) { return Ok(Value::Null); }
        let notes = self.take_project_prompt(sid);
        let sent_ids: Vec<String> = items.iter().filter_map(|i| i.prompt_id.clone()).collect();
        let prepared = {
            let mut st = self.lock();
            if cancel.is_some_and(rt::Cancel::is_cancelled) {
                drop(st);
                if let Some(n) = notes { n.finish(false); }
                return Ok(Value::Null);
            }
            // another prompt got here first, while the files were looked at: this one waits like any sent during a turn
            // (one that failed to steer is on screen already and joins)
            if !continued && !items.iter().any(|i| i.echoed) && let Some(s) = st.sessions.get_mut(sid).filter(|s| s.running) {
                let id = items.last().map(|i| i.id.clone());
                s.queue.extend(items.iter().cloned());
                self.sent_queued(&mut st, &items);
                self.broadcast_queue(&st, sid);
                drop(st);
                if let Some(n) = notes { n.finish(false); }
                return Ok(protocol::to_value(&PromptHandling::queued(PromptOutcome::Queued, id)));
            }
            if let Err(e) = self.require_agent(&st) {
                self.back_to_queue(&mut st, sid, &items);
                let refused: Vec<String> = items.iter().filter(|i| !i.waited).filter_map(|i| i.prompt_id.clone()).collect();
                self.sent_lost(&mut st, &refused);
                // the agent went while it was asked to take these into the turn: nobody knows whether they arrived
                if items.iter().any(|i| i.echoed) { self.sent_left_open(&mut st, sid); }
                drop(st);
                if let Some(n) = notes { n.finish(false); }
                return Err(e);
            }
            let prior_turns = captured_cp.as_ref().and_then(|_| st.sessions.get(sid).map(super::undo::count_turns));
            let res = self.prepare_turn_locked(&mut st, sid, items, continued, notes.as_ref().map(|n| n.text.as_str()));
            if let (Ok(_), Some(cp), Some(turn_index)) = (&res, captured_cp, prior_turns) {
                if let Some(first_seq) = st.sessions.get(sid).map(|s| s.turn_seq + 1) {
                    self.record_turn_checkpoint(&mut st, sid, turn_index, first_seq, &prompt_text, cp);
                }
            }
            res
        };
        let (agent, prompt) = match prepared {
            Ok(res) => res,
            Err(e) => {
                self.sent_lost(&mut self.lock(), &sent_ids);
                if let Some(n) = notes { n.finish(false); }
                return Err(e);
            }
        };
        self.exec_turn_call_cancellable(sid, agent, prompt, params, notes, cancel)
    }

    /// Take a queued message back (to edit it, or drop it): it is returned with its content.
    pub fn unqueue(&self, params: &Value) -> RpcResult {
        let p: UnqueueParams = params_of(params)?;
        let sid = p.session_id;
        let mut st = self.lock();
        let s = st.sessions.get_mut(&sid);
        let i = s.as_ref().and_then(|s| s.queue.iter().position(|q| q.id == p.id));
        let (Some(s), Some(i)) = (s, i) else { return Err(RpcError::of(-32024, CallFailure::AlreadySent, "message already sent")) };
        let it = s.queue.remove(i);
        if s.queue.is_empty() { s.steer_after_pending = false; }
        if let Some(id) = &it.prompt_id { self.sent_set(&mut st, id, protocol::PromptState::Dropped); }
        self.broadcast_queue(&st, &sid);
        // the blocks are ACP content: beside the typed result as they are
        let mut out = protocol::to_value(&UnqueueResult { id: it.id });
        // taken back, a project's prompt is the user's to edit: its words, not what the agent alone needs
        let key = st.project_key.clone();
        out.set("prompt", if it.note.is_some() { it.blocks.iter().map(|b| super::projectnotes::words_block(&key, b)).collect() } else { it.blocks });
        drop(st);
        self.save_sent();
        Ok(out)
    }

    /// Undo of a dropped queued message: the `prompt` that unqueue returned goes back in at `index` (clamped), under its
    /// old `id` while no other message has it. It waits like any queued message (a held queue stays held).
    pub fn requeue(&self, client: Option<&ClientRef>, params: &Value) -> RpcResult {
        let p: RequeueParams = params_of(params)?;
        let sid = p.session_id;
        let mut st = self.lock();
        if !st.sessions.has(&sid) { return Err(RpcError::of(-32004, CallFailure::NotAttached, "attach to the session before queueing")); }
        let blocks: Vec<Value> = params.get("prompt").as_array().cloned().unwrap_or_default();
        if blocks.is_empty() { return Err(RpcError::new(-32602, "prompt required")); }
        let mut item = self.queue_item(&mut st, blocks, client);
        item.prompt_id = p.id.as_deref().and_then(|id| self.sent_requeued(&st, id));
        let s = st.sessions.get_mut(&sid).unwrap();
        if let Some(id) = p.id.filter(|id| !id.is_empty()) {
            if !s.queue.iter().any(|q| q.id == id) { item.id = id; }
        }
        let at = match p.index { Some(n) => (n.min(usize::MAX as u64) as usize).min(s.queue.len()), None => s.queue.len() };
        let id = item.id.clone();
        let news = item.clone();
        s.queue.insert(at, item);
        self.sent_queued(&mut st, &[news]);
        self.broadcast_queue(&st, &sid);
        drop(st);
        self.save_sent();   // on disk it is dropped, and must not be after a restart
        Ok(protocol::to_value(&RequeueResult { id, index: at as u64 }))
    }

    /// Persist mid-turn usage observed before an errored/interrupted turn (e.g. `agy` `turnUsage`
    /// fallback or Claude SDK cumulative cost delta) so failed long turns do not vanish from the ledger.
    fn record_partial_turn_usage(&self, st: &mut Locked<'_>, sid: &str) {
        let Some(store) = &self.usage else { return };
        let end = rt::now_ms();
        let (models, cwd, duration_ms, reported_cost_usd, next_session_cost) = {
            let Some(s) = st.sessions.get_mut(sid) else { return };
            let mut models = std::mem::take(&mut s.accum_models);
            if models.is_empty() {
                let fallback_model = crate::usage::resolve_session_model(&s.config_options, s.last_usage_model.as_deref());
                models = crate::usage::extract_prompt_usage(&Value::object(), s.turn_usage_fallback.as_ref(), &fallback_model);
            }
            let (reported_cost_usd, next_session_cost) =
                crate::usage::compute_session_cost_delta(s.last_session_cost_usd, s.turn_cost_latest.take());
            s.last_session_cost_usd = next_session_cost;
            // If only a wire USD delta arrived (no token breakdown), attach a minimal placeholder model entry so spend is still recorded.
            if models.is_empty() && reported_cost_usd.is_some_and(|c| c > 0.0) {
                let fallback_model = crate::usage::resolve_session_model(&s.config_options, s.last_usage_model.as_deref());
                models.push(crate::usage::ModelUsageEntry {
                    model: fallback_model,
                    tokens: crate::usage::TokenBreakdown::default(),
                });
            }
            let duration_ms = (s.turn_start > 0).then(|| end.saturating_sub(s.turn_start));
            (models, s.cwd.clone(), duration_ms, reported_cost_usd, next_session_cost)
        };
        if models.is_empty() {
            return;
        }
        let rec = crate::usage::UsageRecord {
            ts: end,
            agent: self.id.clone(),
            session_id: sid.to_string(),
            cwd,
            kind: "turn_partial".into(),
            models,
            reported_cost_usd,
            session_cost_usd: next_session_cost,
            duration_ms,
        };
        if store.record(rec).is_some() {
            self.broadcast(crate::protocol::push("usage_changed", &crate::protocol::UsageChangedPush {}));
        }
    }

    fn record_turn_stats(&self, st: &mut Locked<'_>, sid: &str, usage: Value) {
        let end = rt::now_ms();
        let (duration_ms, generation_ms, ttft_ms, tps, model_name, effort_name, stop_reason, cwd, models, reported_cost_usd, next_session_cost, learned) = {
            let Some(s) = st.sessions.get_mut(sid) else { return };
            let models = std::mem::take(&mut s.accum_models);
            // Use probe-verified billable output tokens so `thoughtTokens` nested inside `outputTokens`
            // (agy, codex) are never double-counted.
            let tokens = crate::usage::TokenBreakdown::from_value(&usage);
            let (mut exact_out, mut thought) = (tokens.billable_output_tokens(), tokens.thought_tokens);
            if exact_out == 0 && !models.is_empty() {
                exact_out = models.iter().map(|m| m.tokens.billable_output_tokens()).sum();
                thought = models.iter().map(|m| m.tokens.thought_tokens).sum();
            }
            let speed = s.speed_clock.finish(end, exact_out, thought);
            let learned = (super::session_model_key(s), s.speed_clock.text_sample(exact_out, thought));
            let generation_ms = speed.as_ref().map(|v| v.generation_ms);
            let tps = speed.map(|v| Value::from(v.tokens_per_second)).unwrap_or(Value::Null);
            let find = |cat: &str| s.config_options.items().iter().find(|o| o.get("category").as_str() == Some(cat) || o.get("id").as_str() == Some(cat)).cloned();
            let name = |opt: Option<Value>| -> Value {
                let Some(opt) = opt else { return Value::Null };
                let v = opt.get("currentValue");
                super::sessions::flat_options(&opt).iter().find(|o| o.get("value") == v).map(|o| o.get("name").clone()).filter(|n| !n.is_null()).unwrap_or_else(|| v.clone())
            };
            let duration_ms = (s.turn_start > 0).then(|| end.saturating_sub(s.turn_start));
            let ttft_ms = s.speed_clock.first_token_ms(s.turn_first_output, thought).map(Value::from).unwrap_or(Value::Null);
            let (reported_cost_usd, next_session_cost) = crate::usage::compute_session_cost_delta(s.last_session_cost_usd, s.turn_cost_latest.take());
            s.last_session_cost_usd = next_session_cost;
            (duration_ms, generation_ms, ttft_ms, tps, name(find("model")), name(find("thought_level")), s.last_stop_reason.clone(), s.cwd.clone(), models, reported_cost_usd, next_session_cost, learned)
        };
        let (model, (bytes, tokens)) = learned;
        if st.bytes_per_token.calibrate(Some(&model), bytes, tokens) {
            let snapshot = st.bytes_per_token.to_value();
            let h = self.clone();
            rt::spawn("save-bytes-per-token", move || h.persist_bytes_per_token(snapshot));
        }
        let mut recorded_cost: Option<f64> = None;
        if let Some(store) = &self.usage {
            if !models.is_empty() {
                let rec = crate::usage::UsageRecord {
                    ts: end,
                    agent: self.id.clone(),
                    session_id: sid.to_string(),
                    cwd,
                    kind: "turn".into(),
                    models,
                    reported_cost_usd,
                    session_cost_usd: next_session_cost,
                    duration_ms,
                };
                if let Some((cost, _)) = store.record(rec) {
                    recorded_cost = Some(cost);
                    self.broadcast(crate::protocol::push("usage_changed", &crate::protocol::UsageChangedPush {}));
                }
            }
        }
        let mut u = obj! {
            "sessionUpdate" => "leash_turn_stats",
            "usage" => usage.clone(),
            "durationMs" => duration_ms.map(Value::from).unwrap_or(Value::Null),
            "generationMs" => generation_ms.map(Value::from).unwrap_or(Value::Null),
            "ttftMs" => ttft_ms,
            "tokensPerSecond" => tps,
            "model" => model_name, "effort" => effort_name,
            "stopReason" => stop_reason,
        };
        if let Some(c) = recorded_cost {
            u.set("costUsd", (c * 1_000_000.0).round() / 1_000_000.0);
        }
        self.record(st, sid, u);
    }

    /// session/cancel from a phone: a plain Stop keeps the queue for the user to send, edit or drop.
    pub fn cancel(&self, sid: &str) -> RpcResult {
        let mut st = self.lock();
        self.require_agent(&st)?;
        if let Some(s) = st.sessions.get_mut(sid) { if s.running { s.steer_after_pending = false; s.hold_queue = true; } }
        self.cancel_turn(&mut st, sid);
        Ok(protocol::to_value(&OkResult { ok: true }))
    }
}
