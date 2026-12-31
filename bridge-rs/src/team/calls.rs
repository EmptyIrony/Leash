//! The app's team/* calls: starting a thread, saying something in one, done and reopened, settings. Params and results
//! are protocol/team.rs's types.

use super::util::*;
use super::{params, Team};
use crate::acp::{RpcError, RpcResult};
use crate::json::Value;
use crate::protocol::{self, CallFailure, CallProblem, BoardThread, TeamScheduleIdParams, TeamRenameParams, TeamSendParams, TeamSettingsParams, TeamSettingsResult, TeamStartParams, TeamThreadParams, TeamThreadResult};
use crate::rt;
use crate::text::{js_len, js_trim};

/// A schedule's run starting a thread: the run it records, and what goes before the schedule's words.
pub(crate) struct Run { pub schedule: Value, pub preface: String }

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
            "team/settings" => self.settings(p),
            "team/done" => self.done(p, true),
            "team/reopen" => self.done(p, false),
            "team/schedule" => self.schedule(p),
            "team/unschedule" => {
                let p: TeamScheduleIdParams = params(p)?;
                let mut st = self.lock();
                if st.schedules.remove(&p.id).is_none() { return Err(RpcError::of(-32049, CallFailure::NoSchedule, format!("no schedule {}", p.id))); }
                self.changed(&mut st, None);
                Ok(Value::object())
            }
            "team/runSchedule" => {
                let p: TeamScheduleIdParams = params(p)?;
                {
                    let mut st = self.lock();
                    if !st.schedules.has(&p.id) { return Err(RpcError::of(-32049, CallFailure::NoSchedule, format!("no schedule {}", p.id))); }
                    if !st.firing.insert(p.id.clone()) { return Err(RpcError::of(-32050, CallFailure::ScheduleStarting, "it is starting already")); }
                }
                let Some(thread) = self.fire(&p.id, true)? else { return Err(RpcError::of(-32049, CallFailure::NoSchedule, format!("no schedule {}", p.id))) };
                Ok(protocol::to_value(&TeamThreadResult { thread }))
            }
            "team/rename" => {
                let p: TeamRenameParams = params(p)?;
                let mut st = self.lock();
                let tid = Self::thread_id(&st, &p.thread_id)?;
                if js_trim(&p.title).is_empty() { return Err(RpcError::new(-32602, "title required")); }
                st.threads.get_mut(&tid).unwrap().set("title", clip_str(&p.title, 120));
                self.changed(&mut st, Some(&tid));
                self.thread_result(&st, &tid)
            }
            _ => Err(RpcError::new(-32601, format!("method not found: {}", method))),
        }
    }

    fn settings(&self, p: &Value) -> RpcResult {
        let p: TeamSettingsParams = params(p)?;
        let mut st = self.lock();
        if let Some(l) = p.auto_limit {
            if l > 100 { return Err(RpcError::new(-32602, "autoLimit is a whole number from 0 to 100")); }
            st.auto_limit = l as i64;
        }
        if let Some(m) = &p.standing {
            // {agentId: text}: only the agents named change; empty text removes theirs
            for (id, text) in m {
                if !self.hubs.contains_key(id) { return Err(RpcError::of(-32010, CallProblem::new(CallFailure::UnknownAgent).agent(id), format!("unknown agent {}", id))); }
                if js_len(js_trim(text)) > MAX_STANDING { return Err(RpcError::new(-32602, format!("standing instructions are at most {} characters", MAX_STANDING))); }
            }
            for (id, text) in m {
                let words = js_trim(text);
                if words.is_empty() { st.standing.remove(id); } else { st.standing.set(id.clone(), words); }
            }
        }
        self.changed(&mut st, None);
        Ok(protocol::to_value(&TeamSettingsResult { auto_limit: st.auto_limit.max(0) as u64, standing: super::view::strings(&st.standing) }))
    }

    /// `team/start` (TeamStartParams).
    pub fn start(&self, p: &Value) -> RpcResult {
        let thread = self.start_thread(params(p)?, None)?;
        Ok(protocol::to_value(&TeamThreadResult { thread }))
    }

    /// A new thread. With sessionId it is that conversation (its agent holds it); otherwise a new conversation of
    /// agent's in cwd, started with text. Returns once the thread exists; the agent works on in the background.
    /// run: a schedule's run starts it.
    pub(crate) fn start_thread(&self, p: TeamStartParams, run: Option<Run>) -> RpcResult<BoardThread> {
        let agent = p.agent;
        let h = self.hub(&agent)?;
        let session_id = p.session_id.filter(|x| !x.is_empty());
        if let Some(sid) = &session_id { if self.lock().by_session.contains_key(&key(&agent, sid)) { return Err(RpcError::of(-32042, CallFailure::AlreadyInThread, "that conversation is already in a thread")); } }
        let words = js_trim(p.text.as_deref().unwrap_or("")).to_string();
        if session_id.is_none() && words.is_empty() { return Err(RpcError::new(-32602, "text required")); }
        let mut title = p.title.filter(|t| !t.is_empty());
        let cwd = p.cwd.filter(|c| !c.is_empty());
        let (sid, dir, tools, ws) = match session_id {
            Some(sid) => {
                // a conversation you had already: the team tools come with its next load (this one, when it is not open yet)
                self.grant(&agent, &sid);
                h.ensure_loaded(&sid, cwd.as_deref())?;
                let v = h.session_view(&sid);
                if title.is_none() { title = v.as_ref().map(|v| v.title.clone()).filter(|t| t.truthy()).map(|t| t.to_js_string()); }
                let tools = h.extensions.as_ref().is_some_and(|e| e.serves(&h.id, &sid, TEAM_SERVER));
                let ws = h.workspace_peers.as_ref().and_then(|p| p.session_workspace(&sid));
                let shown_dir = ws.as_ref().map(|w| Value::from(w.root.as_str())).unwrap_or_else(|| Value::from(v.and_then(|v| v.cwd)));
                (sid, shown_dir, tools, ws)
            }
            None => {
                let dir = cwd.unwrap_or_else(|| h.home.clone());
                let r = h.new_session(Some(&self.client), obj! { "cwd" => dir.as_str(), "teamThread" => true })?;
                let sid = r.get("sessionId").to_js_string();
                let tools = r.get("extensions").items().iter().any(|e| e.as_str() == Some(TEAM_SERVER));
                h.unwatch(&sid, &self.client);
                (sid, Value::from(dir), tools, None)
            }
        };
        let now = rt::now_ms();
        let title = match title { Some(t) => t, None => { let f = first_line(&words, 60); if f.is_empty() { "Untitled".into() } else { f } } };
        let mut t = obj! {
            "id" => crate::crypto::random_hex(6), "title" => clip_str(&title, 120), "createdAt" => now, "updatedAt" => now,
            "holder" => agent.as_str(), "usual" => agent.as_str(), "from" => Value::Null, "heldSince" => now, "borrowedFrom" => Value::Null,
            "handoff" => Value::Null, "error" => Value::Null,
            "sessions" => obj! { agent.as_str() => sid.as_str() }, "cwds" => obj! { agent.as_str() => dir }, "participants" => arr![agent.as_str()],
            "retired" => arr![], "step" => if words.is_empty() { String::new() } else { first_line(&words, 80) }, "doneAt" => Value::Null, "entries" => arr![],
            // given work and left to it: a turn that ends without passing it on waits for you
            "auto" => 0, "unattended" => !words.is_empty(), "waiting" => Value::Null, "approval" => Value::Null, "next" => Value::Null,
        };
        if let Some(ws) = ws {
            t.set("workspace", protocol::to_value(&ws));
        }
        let preface = match run {
            Some(r) => { if r.schedule.truthy() { t.set("schedule", r.schedule); } r.preface }
            None => String::new(),
        };
        let tid = super::s(&t, "id").to_string();
        let mut st = self.lock();
        Self::index(&mut st, &t);
        st.threads.insert(tid.clone(), t);
        if !words.is_empty() {
            Self::entry(st.threads.get_mut(&tid).unwrap(), "you", obj! { "text" => clip_str(&words, MAX_TEXT) });
            let standing = standing_text(st.standing.get(&agent).as_str());
            let text = [preface.as_str(), standing.as_str(), if tools { TEAM_HINT } else { "" }, words.as_str()].iter().filter(|x| !x.is_empty()).copied().collect::<Vec<_>>().join("\n\n");
            self.prompt(&st, &tid, &agent, vec![obj! { "type" => "text", "text" => text }]);
        }
        self.changed(&mut st, Some(&tid));
        Ok(self.view(st.threads.get(&tid).unwrap()))
    }

    /// Something you say in a thread (TeamSendParams): to whoever holds it, in that agent's conversation.
    pub fn send(&self, p: &Value) -> RpcResult {
        let p: TeamSendParams = params(p)?;
        let mut st = self.lock();
        let tid = Self::thread_id(&st, &p.thread_id)?;
        let words = js_trim(p.text.as_deref().unwrap_or("")).to_string();
        let extra = extra_blocks(p.images.as_deref().unwrap_or(&[]), p.attachments.as_deref().unwrap_or(&[]));
        if words.is_empty() && extra.blocks.is_empty() { return Err(RpcError::new(-32602, "text or attachment required")); }
        let t = st.threads.get(&tid).unwrap();
        let holder = super::s(t, "holder").to_string();
        if holder.is_empty() { return Err(RpcError::of(-32043, CallFailure::NobodyHolds, "nobody holds this thread: hand it to an agent")); }
        if t.get("handoff").truthy() { return Err(RpcError::of(-32044, CallFailure::HandOverUnderway, "wait for the hand-over to finish")); }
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
        self.thread_result(&st, &tid)
    }

    /// `team/done` and `team/reopen` (TeamThreadParams).
    pub fn done(&self, p: &Value, done: bool) -> RpcResult {
        let p: TeamThreadParams = params(p)?;
        let mut st = self.lock();
        let tid = Self::thread_id(&st, &p.thread_id)?;
        let t = st.threads.get_mut(&tid).unwrap();
        t.set("doneAt", if done { Value::from(rt::now_ms()) } else { Value::Null });
        self.touched(t);
        t.set("next", Value::Null);
        Self::entry(t, "event", obj! { "agent" => Value::Null, "text" => if done { "done" } else { "reopened" } });
        self.changed(&mut st, Some(&tid));
        self.thread_result(&st, &tid)
    }
}
