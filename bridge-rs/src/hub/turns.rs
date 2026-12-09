//! Turns: a phone's message starts one, is steered into the running one, or waits in the queue for it to end.

use super::state::*;
use super::util::link_text;
use super::{subagents_running, Core, HubEvent, Hub, Locked};
use crate::acp::{RpcError, RpcResult};
use crate::client::ClientRef;
use crate::json::Value;
use crate::rt;
use crate::text::{js_slice, js_trim};

/// A block's text as Array.join writes it (null and undefined are empty).
fn join_text(v: &Value) -> String { if v.is_null() { String::new() } else { v.to_js_string() } }

fn synthetic() -> Value { obj! { "leash" => obj! { "synthetic" => true } } }

impl Hub {
    /// The turn's state to the phones, and to the Team board (who is working).
    pub(crate) fn broadcast_turn(&self, st: &mut Locked<'_>, sid: &str, extra: Value) {
        let subagents = subagents_running(st, sid);
        let Some(s) = st.sessions.get(sid) else { return };
        let busy = s.running || subagents > 0;
        let mut msg = obj! {
            "op" => "turn", "sessionId" => sid, "running" => s.running, "subagents" => subagents,
            "stopReason" => if busy { Value::Null } else { s.last_stop_reason.clone().into() },
            "startedAt" => if busy && s.turn_start > 0 { Value::from(s.turn_start) } else { Value::Null },
        };
        if let Some(m) = extra.as_object() { msg.obj_mut().extend(m); }
        let v = s.view();
        self.broadcast(msg);
        st.outbox.push(HubEvent::Turn(v));
    }

    /// A message from a phone. Idle: it starts a turn (after anything still queued). Mid-turn it is delivered by steering
    /// (Claude Code's `_session/steering`: injected into the running turn) or else queued on the bridge and sent, merged,
    /// when the turn ends. `interrupt: true` queues it and stops the turn, so it goes out right after.
    pub fn prompt(&self, client: Option<&ClientRef>, params: Value) -> RpcResult {
        { let st = self.lock(); self.require_agent(&st)?; }
        let sid = params.get("sessionId").to_js_string();
        self.check_lock(&sid, true, self.locks_max_age_ms)?;
        let interrupt = params.get("interrupt").truthy();
        let mut rest = params.clone();
        rest.remove("interrupt");
        let blocks: Vec<Value> = rest.get("prompt").as_array().cloned().unwrap_or_default();
        let mut st = self.lock();
        match st.sessions.get(&sid) {
            Some(s) if !s.loaded && s.released_elsewhere => return Err(RpcError::with_data(-32021, "conversation changed on another device; reload it before sending", obj! { "stale" => true })),
            Some(s) if s.loaded => {}
            _ => return Err(RpcError::new(-32004, "attach to the session before prompting")),
        }
        let item = if blocks.is_empty() { None } else { Some(self.queue_item(&mut st, blocks.clone(), client)) };
        let s = st.sessions.get_mut(&sid).unwrap();
        if !s.running {
            let mut items = std::mem::take(&mut s.queue);
            let had_queue = !items.is_empty();
            if had_queue { self.broadcast_queue(&st, &sid); }
            items.extend(item);
            if items.is_empty() { return Err(RpcError::new(-32602, "prompt required")); }
            drop(st);
            return self.run_turn(&sid, items, rest, false);
        }
        if interrupt {
            let id = item.as_ref().map(|i| Value::from(i.id.as_str())).unwrap_or(Value::Null);
            if let Some(it) = item { s.queue.push(it); }
            if s.queue.is_empty() { return Err(RpcError::new(-32602, "prompt required")); }
            s.flush_after_cancel = true;
            s.hold_queue = false;
            self.broadcast_queue(&st, &sid);
            self.cancel_turn(&mut st, &sid);
            return Ok(obj! { "queued" => true, "interrupting" => true, "id" => id });
        }
        let Some(mut item) = item else { return Err(RpcError::new(-32602, "prompt required")) };
        if Core::steers(&st) {
            self.echo(&mut st, &sid, std::slice::from_mut(&mut item));
            let agent = st.agent.clone();
            drop(st);
            let r = agent.map(|a| a.call("_session/steering", obj! { "sessionId" => sid.as_str(), "prompt" => blocks, "_meta" => obj! { "steering" => obj! { "idleBehavior" => "promptRequired" } } }, 0));
            match r {
                Some(Ok(r)) if r.get("outcome").as_str() == Some("injected") => return Ok(obj! { "steered" => true }),
                Some(Err(e)) => {
                    if e.code == -32601 { self.lock().steering_broken = true; }
                    self.log(format!("steering failed, sending as a prompt: {}", e.message));
                }
                _ => {}
            }
            // the turn ended meanwhile (or steering failed): a plain prompt; already on screen, so not echoed again
            item.echoed = true;
            return self.run_turn(&sid, vec![item], rest, false);
        }
        let id = item.id.clone();
        st.sessions.get_mut(&sid).unwrap().queue.push(item);
        self.broadcast_queue(&st, &sid);
        Ok(obj! { "queued" => true, "id" => id })
    }

    pub(crate) fn queue_item(&self, st: &mut State, blocks: Vec<Value>, client: Option<&ClientRef>) -> QueueItem {
        let text = blocks.iter().filter(|b| b.get("type").as_str() == Some("text")).map(|b| join_text(b.get("text"))).collect::<Vec<_>>().join("\n");
        let links: Vec<&Value> = blocks.iter().filter(|b| b.get("type").as_str() == Some("resource_link")).collect();
        let mut echo: Vec<String> = vec![text.clone()];
        echo.extend(links.iter().map(|b| link_text(b)));
        let n = st.next_key;
        st.next_key += 1;
        QueueItem {
            id: format!("{}:q{}", self.id, n),
            image_count: blocks.iter().filter(|b| b.get("type").as_str() == Some("image")).count(),
            file_count: links.len(),
            echo_text: echo.into_iter().filter(|s| !s.is_empty()).collect::<Vec<_>>().join("\n"),
            text, blocks, client_id: client.map(|c| Value::from(c.id)).unwrap_or(Value::Null), at: rt::now_ms(), echoed: false,
        }
    }

    pub(crate) fn take_queue(&self, st: &mut State, sid: &str) -> Vec<QueueItem> {
        let Some(s) = st.sessions.get_mut(sid) else { return vec![] };
        if s.queue.is_empty() { return vec![]; }
        let items = std::mem::take(&mut s.queue);
        self.broadcast_queue(st, sid);
        items
    }

    pub(crate) fn broadcast_queue(&self, st: &State, sid: &str) {
        let items = st.sessions.get(sid).map(Session::queue_summary).unwrap_or(Value::Array(vec![]));
        self.broadcast(obj! { "op" => "queue", "sessionId" => sid, "items" => items });
    }

    pub(crate) fn cancel_turn(&self, st: &mut Locked<'_>, sid: &str) {
        self.cancel_pending_for(st, sid);
        if let Some(a) = &st.agent { let _ = a.notify("session/cancel", obj! { "sessionId" => sid }); }
    }

    /// Echo user messages into the log so every device (and reconnects) see them.
    fn echo(&self, st: &mut Locked<'_>, sid: &str, items: &mut [QueueItem]) {
        for it in items.iter_mut() {
            let Some(s) = st.sessions.get_mut(sid) else { return };
            // the text also dedupes the agent's own echo of it (a steering fallback re-sends an echoed item)
            if !it.echo_text.is_empty() {
                if !s.synth_user_text.is_empty() { s.synth_user_text.push('\n'); }
                s.synth_user_text.push_str(&it.echo_text);
            }
            if it.echoed { continue; }
            it.echoed = true;
            for block in &it.blocks {
                let u = obj! { "sessionUpdate" => "user_message_chunk", "content" => block.clone(), "_meta" => obj! { "leash" => obj! { "synthetic" => true, "clientId" => it.client_id.clone() } } };
                self.record(st, sid, u);
            }
        }
    }

    /// Send `items` (merged into one prompt) as a turn; joins the running one when a prompt is already in flight.
    pub(crate) fn run_turn(&self, sid: &str, mut items: Vec<QueueItem>, params: Value, continued: bool) -> RpcResult {
        let (agent, prompt) = {
            let mut st = self.lock();
            let agent = self.require_agent(&st)?;
            let Some(s) = st.sessions.get_mut(sid) else { return Err(RpcError::new(-32004, "unknown session")) };
            let was_running = s.running && !continued;
            if !was_running { s.synth_user_text.clear(); s.turn_seq = s.seq; }   // the turn's log starts after turn_seq (team.rs reads it)
            self.echo(&mut st, sid, &mut items);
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
            s.inflight += 1;
            s.running = true;
            if !was_running {
                s.turn_start = rt::now_ms();
                s.turn_first_output = 0;
                s.last_stop_reason = None;
                s.end_pending = false;
                self.broadcast_turn(&mut st, sid, Value::object());
            }
            (agent, prompt)
        };
        let mut call = super::util::spread(&Value::object(), &params);
        call.set("sessionId", sid);
        call.set("prompt", prompt);
        let r = agent.call("session/prompt", call, 0);
        let mut st = self.lock();
        let lock_own_writes = st.lock_own_writes;
        let agent_ok = Self::same_agent(&st, &agent) && st.agent_state == "ready";
        let Some(s) = st.sessions.get_mut(sid) else { return r };
        match &r {
            Ok(v) => {
                s.last_stop_reason = Some(if v.get("stopReason").is_null() { "end_turn".into() } else { v.get("stopReason").to_js_string() });
                if s.inflight <= 1 { let usage = v.get("usage").clone(); self.record_turn_stats(&mut st, sid, usage); }
            }
            Err(e) => {
                s.last_stop_reason = Some("error".into());
                self.record(&mut st, sid, obj! { "sessionUpdate" => "notice", "severity" => "error", "title" => "Prompt failed", "description" => e.message.as_str(), "_meta" => synthetic() });
            }
        }
        // Another prompt sent while running (a steering fallback) shares the same turn; only the last one finishing clears it.
        let s = st.sessions.get_mut(sid).unwrap();
        s.inflight -= 1;
        if s.inflight > 0 { return r; }
        s.inflight = 0;
        s.turn_ended_at = Some(rt::now_ms());
        if lock_own_writes { s.ext_baseline = Some((rt::now_ms() + 3000) as f64); }   // our own turn just wrote the shared status DB
        // Queued messages go out right away (running stays true, no idle blip); a plain Stop or a failure keeps them.
        let stop = s.last_stop_reason.clone().unwrap_or_default();
        let flush = !s.queue.is_empty() && agent_ok && s.loaded && stop != "error" && !s.hold_queue && (stop != "cancelled" || s.flush_after_cancel);
        // Synthetic agy subagents have no separate ACP completion event: settle them before checking background work.
        let settle = match stop.as_str() { "cancelled" => "cancelled", "error" => "error", _ => "end_turn" };
        self.settle_synthetic_subagents(&mut st, sid, settle);
        // background subagents still working: the turn ends with the last of them (subagents_changed)
        let end_pending = !flush && subagents_running(&st, sid) > 0;
        let s = st.sessions.get_mut(sid).unwrap();
        s.end_pending = end_pending;
        s.flush_after_cancel = false;
        s.hold_queue = false;
        if !end_pending { let v = s.view(); st.outbox.push(HubEvent::TurnEnd(v)); }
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
            self.broadcast_turn(&mut st, sid, Value::object());
        }
        r
    }

    /// Take a queued message back (to edit it, or drop it): it is returned with its content.
    pub fn unqueue(&self, params: &Value) -> RpcResult {
        let sid = params.get("sessionId").to_js_string();
        let id = params.get("id");
        let mut st = self.lock();
        let s = st.sessions.get_mut(&sid);
        let i = s.as_ref().and_then(|s| s.queue.iter().position(|q| id.as_str() == Some(q.id.as_str())));
        let (Some(s), Some(i)) = (s, i) else { return Err(RpcError::new(-32024, "message already sent")) };
        let it = s.queue.remove(i);
        self.broadcast_queue(&st, &sid);
        Ok(obj! { "id" => it.id, "prompt" => it.blocks })
    }

    /// Undo of a dropped queued message: the `prompt` that unqueue returned goes back in at `index` (clamped), under its
    /// old `id` while no other message has it. It waits like any queued message (a held queue stays held).
    pub fn requeue(&self, client: Option<&ClientRef>, params: &Value) -> RpcResult {
        let sid = params.get("sessionId").to_js_string();
        let mut st = self.lock();
        if !st.sessions.has(&sid) { return Err(RpcError::new(-32004, "attach to the session before queueing")); }
        let blocks: Vec<Value> = params.get("prompt").as_array().cloned().unwrap_or_default();
        if blocks.is_empty() { return Err(RpcError::new(-32602, "prompt required")); }
        let mut item = self.queue_item(&mut st, blocks, client);
        let s = st.sessions.get_mut(&sid).unwrap();
        if let Some(id) = params.get("id").as_str().filter(|id| !id.is_empty()) {
            if !s.queue.iter().any(|q| q.id == id) { item.id = id.to_string(); }
        }
        let index = params.get("index").as_f64().filter(|n| n.fract() == 0.0 && n.is_finite());
        let at = match index { Some(n) => (n.max(0.0) as usize).min(s.queue.len()), None => s.queue.len() };
        let id = item.id.clone();
        s.queue.insert(at, item);
        self.broadcast_queue(&st, &sid);
        Ok(obj! { "id" => id, "index" => at })
    }

    fn record_turn_stats(&self, st: &mut Locked<'_>, sid: &str, usage: Value) {
        let Some(s) = st.sessions.get(sid) else { return };
        let end = rt::now_ms();
        let out = usage.get("outputTokens").as_f64().unwrap_or(0.0) + usage.get("thoughtTokens").as_f64().unwrap_or(0.0);
        let gen_ms = if s.turn_first_output > 0 { end.saturating_sub(s.turn_first_output) } else { 0 };
        let find = |cat: &str| s.config_options.items().iter().find(|o| o.get("category").as_str() == Some(cat) || o.get("id").as_str() == Some(cat)).cloned();
        let name = |opt: Option<Value>| -> Value {
            let Some(opt) = opt else { return Value::Null };
            let v = opt.get("currentValue");
            super::sessions::flat_options(&opt).iter().find(|o| o.get("value") == v).map(|o| o.get("name").clone()).filter(|n| !n.is_null()).unwrap_or_else(|| v.clone())
        };
        let tps = if out > 0.0 && gen_ms > 250 { Value::from((out / (gen_ms as f64 / 1000.0) * 10.0).round() / 10.0) } else { Value::Null };
        let u = obj! {
            "sessionUpdate" => "leash_turn_stats",
            "usage" => usage.clone(),
            "durationMs" => if s.turn_start > 0 { Value::from(end.saturating_sub(s.turn_start)) } else { Value::Null },
            "ttftMs" => if s.turn_first_output > 0 && s.turn_start > 0 { Value::from(s.turn_first_output as f64 - s.turn_start as f64) } else { Value::Null },
            "tokensPerSecond" => tps,
            "model" => name(find("model")), "effort" => name(find("thought_level")),
            "stopReason" => s.last_stop_reason.clone(),
        };
        self.record(st, sid, u);
    }

    /// session/cancel from a phone: a plain Stop keeps the queue for the user to send, edit or drop.
    pub fn cancel(&self, sid: &str) -> RpcResult {
        let mut st = self.lock();
        self.require_agent(&st)?;
        if let Some(s) = st.sessions.get_mut(sid) { if s.running { s.flush_after_cancel = false; s.hold_queue = true; } }
        self.cancel_turn(&mut st, sid);
        Ok(obj! { "ok" => true })
    }
}
