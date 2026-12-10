//! The app's team/* calls: starting a thread, saying something in one, done and reopened, settings.

use super::util::*;
use super::{s, Team};
use crate::acp::{RpcError, RpcResult};
use crate::json::Value;
use crate::rt;
use crate::text::{js_len, js_trim};

impl Team {
    pub fn handle(&self, method: &str, p: &Value) -> RpcResult {
        let p = if p.is_null() { &Value::object() } else { p };
        match method {
            "team/board" => Ok(self.board()),
            "team/start" => self.start(p),
            "team/send" => self.send(p),
            "team/handOver" => self.hand_over(p),
            "team/cancelHandOver" => self.cancel_hand_over(p),
            "team/approve" => self.approve(p),
            "team/decline" => self.decline(p),
            "team/settings" => {
                let mut st = self.lock();
                if p.has("autoLimit") {
                    let l = p.get("autoLimit").as_f64().filter(|n| n.fract() == 0.0 && (0.0..=100.0).contains(n));
                    let Some(l) = l else { return Err(RpcError::new(-32602, "autoLimit is a whole number from 0 to 100")) };
                    st.auto_limit = l as i64;
                }
                if p.has("standing") {
                    // {agentId: text}: only the agents named change; empty text removes theirs
                    let Some(m) = p.get("standing").as_object() else { return Err(RpcError::new(-32602, "standing is {agentId: text}")) };
                    for (id, text) in m.iter() {
                        if !self.hubs.contains_key(id) { return Err(RpcError::new(-32010, format!("unknown agent {}", id))); }
                        let Some(text) = text.as_str() else { return Err(RpcError::new(-32602, "standing instructions are text")) };
                        if js_len(js_trim(text)) > MAX_STANDING { return Err(RpcError::new(-32602, format!("standing instructions are at most {} characters", MAX_STANDING))); }
                    }
                    for (id, text) in m.iter() {
                        let words = js_trim(text.str_or_empty());
                        if words.is_empty() { st.standing.remove(id); } else { st.standing.set(id.clone(), words); }
                    }
                }
                self.changed(&mut st, None);
                Ok(obj! { "autoLimit" => st.auto_limit, "standing" => st.standing.clone() })
            }
            "team/done" => self.done(p, true),
            "team/reopen" => self.done(p, false),
            "team/schedule" => self.schedule(p),
            "team/unschedule" => {
                let mut st = self.lock();
                let id = p.get("id").to_js_string();
                if st.schedules.remove(&id).is_none() { return Err(RpcError::new(-32049, format!("no schedule {}", p.get("id").to_js_string_or_undefined()))); }
                self.changed(&mut st, None);
                Ok(Value::object())
            }
            "team/runSchedule" => {
                let id = p.get("id").to_js_string();
                {
                    let mut st = self.lock();
                    if !st.schedules.has(&id) { return Err(RpcError::new(-32049, format!("no schedule {}", p.get("id").to_js_string_or_undefined()))); }
                    if !st.firing.insert(id.clone()) { return Err(RpcError::new(-32050, "it is starting already")); }
                }
                Ok(obj! { "thread" => self.fire(&id, true)? })
            }
            "team/rename" => {
                let mut st = self.lock();
                let tid = Self::thread_id(&st, p.get("threadId"))?;
                let title = if p.get("title").is_null() { String::new() } else { p.get("title").to_js_string() };
                if js_trim(&title).is_empty() { return Err(RpcError::new(-32602, "title required")); }
                st.threads.get_mut(&tid).unwrap().set("title", clip_str(&title, 120));
                self.changed(&mut st, Some(&tid));
                Ok(obj! { "thread" => self.view_of(&st, &tid) })
            }
            _ => Err(RpcError::new(-32601, format!("method not found: {}", method))),
        }
    }

    /// A new thread. With sessionId it is that conversation (its agent holds it); otherwise a new conversation of
    /// agent's in cwd, started with text. Returns once the thread exists; the agent works on in the background.
    /// schedule and preface come from a schedule's run.
    pub fn start(&self, p: &Value) -> RpcResult {
        let agent = p.get("agent").to_js_string();
        let h = self.hub(&agent)?;
        let session_id = p.get("sessionId").as_str().filter(|x| !x.is_empty()).map(String::from);
        if let Some(sid) = &session_id { if self.lock().by_session.contains_key(&key(&agent, sid)) { return Err(RpcError::new(-32042, "that conversation is already in a thread")); } }
        let words = js_trim(&if p.get("text").is_null() { String::new() } else { p.get("text").to_js_string() }).to_string();
        if session_id.is_none() && words.is_empty() { return Err(RpcError::new(-32602, "text required")); }
        let mut title = p.get("title").clone();
        let (sid, dir, tools) = match session_id {
            Some(sid) => {
                // a conversation you had already: the team tools come with its next load (this one, when it is not open yet)
                self.grant(&agent, &sid);
                let cwd = p.get("cwd").as_str().filter(|c| !c.is_empty());
                h.ensure_loaded(&sid, cwd)?;
                let v = h.session_view(&sid);
                if !title.truthy() { title = v.as_ref().map(|v| v.title.clone()).unwrap_or(Value::Null); }
                let tools = h.extensions.as_ref().is_some_and(|e| e.serves(&h.id, &sid, TEAM_SERVER));
                (sid, Value::from(v.and_then(|v| v.cwd)), tools)
            }
            None => {
                let dir = if p.get("cwd").truthy() { p.get("cwd").to_js_string() } else { h.home.clone() };
                let r = h.new_session(Some(&self.client), obj! { "cwd" => dir.as_str(), "teamThread" => true })?;
                let sid = r.get("sessionId").to_js_string();
                let tools = r.get("extensions").items().iter().any(|e| e.as_str() == Some(TEAM_SERVER));
                h.unwatch(&sid, &self.client);
                (sid, Value::from(dir), tools)
            }
        };
        let now = rt::now_ms();
        let title = if title.truthy() { title.to_js_string() } else { let f = first_line(&words, 60); if f.is_empty() { "Untitled".into() } else { f } };
        let mut t = obj! {
            "id" => crate::crypto::random_hex(6), "title" => clip_str(&title, 120), "createdAt" => now, "updatedAt" => now,
            "holder" => agent.as_str(), "usual" => agent.as_str(), "from" => Value::Null, "heldSince" => now, "borrowedFrom" => Value::Null,
            "handoff" => Value::Null, "error" => Value::Null,
            "sessions" => obj! { agent.as_str() => sid.as_str() }, "cwds" => obj! { agent.as_str() => dir }, "participants" => arr![agent.as_str()],
            "retired" => arr![], "step" => if words.is_empty() { String::new() } else { first_line(&words, 80) }, "doneAt" => Value::Null, "entries" => arr![],
            // given work and left to it: a turn that ends without passing it on waits for you
            "auto" => 0, "unattended" => !words.is_empty(), "waiting" => Value::Null, "approval" => Value::Null, "next" => Value::Null,
        };
        if p.get("schedule").truthy() { t.set("schedule", p.get("schedule").clone()); }
        let tid = s(&t, "id").to_string();
        let mut st = self.lock();
        Self::index(&mut st, &t);
        st.threads.insert(tid.clone(), t);
        if !words.is_empty() {
            Self::entry(st.threads.get_mut(&tid).unwrap(), "you", obj! { "text" => clip_str(&words, MAX_TEXT) });
            let preface = p.get("preface").as_str().unwrap_or("");
            let standing = standing_text(st.standing.get(&agent).as_str());
            let text = [preface, standing.as_str(), if tools { TEAM_HINT } else { "" }, words.as_str()].iter().filter(|x| !x.is_empty()).copied().collect::<Vec<_>>().join("\n\n");
            self.prompt(&st, &tid, &agent, vec![obj! { "type" => "text", "text" => text }]);
        }
        self.changed(&mut st, Some(&tid));
        Ok(obj! { "thread" => self.view_of(&st, &tid) })
    }

    /// Something you say in a thread: to whoever holds it, in that agent's conversation.
    pub fn send(&self, p: &Value) -> RpcResult {
        let mut st = self.lock();
        let tid = Self::thread_id(&st, p.get("threadId"))?;
        let words = js_trim(&if p.get("text").is_null() { String::new() } else { p.get("text").to_js_string() }).to_string();
        let extra = extra_blocks(p.get("images"), p.get("attachments"));
        if words.is_empty() && extra.blocks.is_empty() { return Err(RpcError::new(-32602, "text or attachment required")); }
        let t = st.threads.get(&tid).unwrap();
        let holder = s(t, "holder").to_string();
        if holder.is_empty() { return Err(RpcError::new(-32043, "nobody holds this thread: hand it to an agent")); }
        if t.get("handoff").truthy() { return Err(RpcError::new(-32044, "wait for the hand-over to finish")); }
        self.hub(&holder)?;
        let t = st.threads.get_mut(&tid).unwrap();
        self.touched(t);
        let mut fields = obj! { "text" => clip_str(&words, MAX_TEXT) };
        if let Some(m) = extra.seen.as_object() { fields.obj_mut().extend(m); }
        Self::entry(t, "you", fields);
        t.set("error", Value::Null);
        let mut blocks = if words.is_empty() { vec![] } else { vec![obj! { "type" => "text", "text" => words.as_str() }] };
        blocks.extend(extra.blocks);
        self.prompt(&st, &tid, &holder, blocks);
        self.changed(&mut st, Some(&tid));
        Ok(obj! { "thread" => self.view_of(&st, &tid) })
    }

    pub fn done(&self, p: &Value, done: bool) -> RpcResult {
        let mut st = self.lock();
        let tid = Self::thread_id(&st, p.get("threadId"))?;
        let t = st.threads.get_mut(&tid).unwrap();
        t.set("doneAt", if done { Value::from(rt::now_ms()) } else { Value::Null });
        self.touched(t);
        t.set("next", Value::Null);
        Self::entry(t, "event", obj! { "agent" => Value::Null, "text" => if done { "done" } else { "reopened" } });
        self.changed(&mut st, Some(&tid));
        Ok(obj! { "thread" => self.view_of(&st, &tid) })
    }
}

trait Undefined { fn to_js_string_or_undefined(&self) -> String; }
impl Undefined for Value {
    /// String(v) for a field that may be missing (JS prints undefined).
    fn to_js_string_or_undefined(&self) -> String { if self.is_null() { "undefined".into() } else { self.to_js_string() } }
}
