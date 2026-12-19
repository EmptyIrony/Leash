//! Hand-overs the agents ask for: a thread's conversation has the bridge's own "team" MCP server (hand_over, finish).
//! What an agent asks for happens when its turn ends, with the note it gave. After autoLimit automatic hand-overs in a
//! row the next one waits for your approval, so two agents cannot bounce a thread between them for ever.

use super::handover::Give;
use super::util::*;
use super::{params, s, Team, TeamState};
use crate::protocol::{TeamApproveParams, TeamThreadParams};
use crate::acp::{RpcError, RpcResult};
use crate::json::Value;
use crate::rt;

impl Team {
    /// The team tools as an agent sees them (agent: whose conversation).
    pub fn tool_defs(&self, agent: &str) -> Vec<Value> {
        let me_remote = self.remote(agent);
        let members: Vec<String> = self.order.iter().map(|id| {
            let h = &self.hubs[id];
            let notes: Vec<&str> = [if id == agent { "you: a fresh conversation of yours" } else { "" }, if id != agent && (h.remote || me_remote) { "on another computer" } else { "" }]
                .into_iter().filter(|x| !x.is_empty()).collect();
            format!("{} ({}{})", id, h.label, if notes.is_empty() { String::new() } else { format!("; {}", notes.join(", ")) })
        }).collect();
        let limit = self.auto_limit();
        let description = format!(
            "Pass this Leash thread to another agent of the team when your part is done and the user's instructions (or the thread so far) say who takes it on. Team: {}. It happens when your turn ends: end your turn right after calling it, without working on. The note is all the other agent gets of your conversation: the goal, what you did and what is left, the files and branch, decisions and why, and anything open. An agent on another computer cannot see uncommitted changes: push a branch first and name it in the note. {}",
            members.join(", "),
            if limit > 0 { format!("After {} automatic hand-overs in a row the user approves the one after.", limit) } else { "The user approves every automatic hand-over.".into() });
        vec![
            obj! { "name" => "hand_over", "title" => "Hand Over", "description" => description,
                "inputSchema" => obj! { "type" => "object", "properties" => obj! {
                    "to" => obj! { "type" => "string", "enum" => self.order.clone(), "description" => "The agent that takes it on" },
                    "note" => obj! { "type" => "string", "description" => "Your handoff note" },
                    "question" => obj! { "type" => "string", "description" => "What you want that agent to do, in a line (a review, a fix, a decision)" },
                }, "required" => arr!["to", "note"] } },
            obj! { "name" => "finish", "title" => "Finish",
                "description" => "Mark this Leash thread done when the whole work is finished (merged, shipped, or nothing is left to do). It happens when your turn ends.",
                "inputSchema" => obj! { "type" => "object", "properties" => obj! { "summary" => obj! { "type" => "string", "description" => "How it ended, in a line" } } } },
        ]
    }

    /// A team tool called in agent's conversation sessionId: the tool's answer (text, or an error the agent reads).
    pub fn tool_call(&self, agent: &str, session_id: &str, tool: &str, args: &Value) -> Value {
        let no = |text: String| obj! { "content" => arr![obj! { "type" => "text", "text" => text }], "isError" => true };
        let mut st = self.lock();
        let Some(tid) = st.by_session.get(&key(agent, session_id)).cloned().filter(|id| st.threads.has(id)) else { return no("This conversation is not in a Leash thread.".into()) };
        let t = st.threads.get(&tid).unwrap();
        if t.at(&["sessions", agent]).as_str() != Some(session_id) { return no("This is an earlier conversation of the thread; it carries on elsewhere.".into()); }
        if t.get("doneAt").truthy() { return no("The thread is done.".into()); }
        if t.get("holder").as_str() != Some(agent) { return no(format!("{} holds this thread now, not you.", self.label(&t.get("holder").to_js_string()))); }
        if t.get("handoff").truthy() || self.asking.lock().unwrap().contains_key(session_id) { return no("The user is handing this thread over already.".into()); }
        if t.get("approval").truthy() { return no("A hand-over of this thread waits for the user already.".into()); }
        if tool == "finish" {
            st.threads.get_mut(&tid).unwrap().set("next", obj! { "finish" => true, "summary" => clip(args.get("summary"), 500), "at" => rt::now_ms() });
            self.changed(&mut st, Some(&tid));
            return "The thread is marked done when this turn ends.".into();
        }
        if tool != "hand_over" { return no(format!("Unknown tool: {}", tool)); }
        let want = args.get("to");
        let want_s = if want.is_null() { String::new() } else { want.to_js_string() };
        let to = self.order.iter().find(|id| want.as_str() == Some(id.as_str()))
            .or_else(|| self.order.iter().find(|id| self.label(id).to_lowercase() == crate::text::js_trim(&want_s).to_lowercase())).cloned();
        let Some(to) = to else { return no(format!("No agent \"{}\" on the team. Team: {}.", if want.is_null() { "undefined".into() } else { want_s }, self.order.join(", "))) };
        let note = clip(args.get("note"), MAX_TEXT);
        if note.is_empty() { return no("Write a handoff note: the other agent sees nothing else of this conversation.".into()); }
        if self.hubs[&to].agent_state() != "ready" { return no(format!("{} is not running, so it cannot take the thread. Tell the user.", self.label(&to))); }
        let auto = t.get("auto").as_i64().unwrap_or(0);
        st.threads.get_mut(&tid).unwrap().set("next", obj! { "to" => to.as_str(), "note" => note, "question" => clip(args.get("question"), 2000), "fresh" => to == agent, "at" => rt::now_ms() });
        self.changed(&mut st, Some(&tid));
        let waits = auto >= st.auto_limit;
        Value::from(format!("{}End your turn now, with a line on what you passed on.", if waits {
            format!("It waits for the user's approval: {} automatic hand-overs in a row. ", auto)
        } else {
            format!("It goes to {}{} when this turn ends. ", self.label(&to), if to == agent { " (a fresh conversation)" } else { "" })
        }))
    }

    /// What the holder asked for in the turn that just ended: done, a hand-over, or a hand-over waiting for you.
    pub(crate) fn carry_out(&self, st: &mut TeamState, tid: &str, from: &str, next: &Value) {
        let limit = st.auto_limit;
        let t = st.threads.get_mut(tid).unwrap();
        if next.get("finish").truthy() {
            t.set("doneAt", rt::now_ms());
            let mut e = obj! { "agent" => from, "text" => "finished" };
            if next.get("summary").truthy() { e.set("detail", next.get("summary").clone()); }
            Self::entry(t, "event", e);
            return;
        }
        let to = s(next, "to").to_string();
        Self::entry(t, "agent", obj! { "agent" => from, "text" => next.get("note").clone(), "note" => true, "work" => Value::Null });
        let t = st.threads.get(tid).unwrap();
        let dir = self.place_for(&st.places, t, &to, None);
        let auto = t.get("auto").as_i64().unwrap_or(0);
        let (reason, why) = if auto >= limit { ("limit", format!("{} automatic hand-overs in a row", auto)) }
            else if self.hubs.get(&to).is_none_or(|h| h.agent_state() != "ready") { ("offline", format!("{} is not running", self.label(&to))) }
            else if dir.is_none() { ("folder", format!("{} works on another computer: say which folder there has this project", self.label(&to))) }
            else { ("", String::new()) };
        if !reason.is_empty() {
            let title = s(t, "title").to_string();
            let a = obj! { "from" => from, "to" => to.as_str(), "note" => next.get("note").clone(), "question" => next.get("question").clone(), "fresh" => next.get("fresh").clone(),
                "reason" => reason, "why" => why.as_str(), "at" => rt::now_ms() };
            st.threads.get_mut(tid).unwrap().set("approval", a);
            self.log(format!("team: {} asks to hand \"{}\" to {}; it waits for you ({})", self.label(from), title, self.label(&to), why));
            return;
        }
        self.pass(st, tid, &to, &dir.unwrap(), next.get("note").str_or_empty(), next.get("question").str_or_empty(), next.get("fresh").truthy(), true);
    }

    /// An agent's hand-over goes ahead (count: it counts toward autoLimit; one you approved does not).
    #[allow(clippy::too_many_arguments)]
    fn pass(&self, st: &mut TeamState, tid: &str, to: &str, dir: &str, note: &str, question: &str, fresh: bool, count: bool) {
        let t = st.threads.get_mut(tid).unwrap();
        let from = self.move_to(t, to, question, fresh, true, &Value::Null);
        t.set("error", Value::Null);
        t.set("unattended", true);
        if count { let n = t.get("auto").as_i64().unwrap_or(0); t.set("auto", n + 1); }
        self.give_later(tid, to, dir, Give { note: Some(note.to_string()), from, question: question.to_string(), fresh, auto: true, extra: vec![] });
    }

    /// Lets a hand-over that waits for you go ahead, to the agent it named or to another one (to); cwd: a folder for an
    /// agent on another computer. The automatic hand-overs count from zero again.
    pub fn approve(&self, p: &Value) -> RpcResult {
        let p: TeamApproveParams = params(p)?;
        let mut st = self.lock();
        let tid = Self::thread_id(&st, &p.thread_id)?;
        let t = st.threads.get(&tid).unwrap();
        let a = t.get("approval").clone();
        if !a.truthy() { return Err(RpcError::of(-32051, crate::protocol::CallFailure::NothingToApprove, "nothing waits for approval in this thread")); }
        let target = p.to.filter(|t| !t.is_empty()).unwrap_or_else(|| a.get("to").to_js_string());
        self.hub(&target)?;
        let Some(dir) = self.place_for(&st.places, t, &target, p.cwd.as_deref()) else { return Err(self.needs_folder(&target)) };
        let t = st.threads.get_mut(&tid).unwrap();
        t.set("approval", Value::Null);
        t.set("auto", 0);
        Self::entry(t, "event", obj! { "agent" => Value::Null, "text" => "approved" });
        let fresh = a.get("fresh").truthy() || a.get("from").as_str() == Some(target.as_str());
        self.pass(&mut st, &tid, &target, &dir, a.get("note").str_or_empty(), a.get("question").str_or_empty(), fresh, false);
        self.changed(&mut st, Some(&tid));
        self.thread_result(&st, &tid)
    }

    /// The hand-over that waits for you does not happen: the agent that asked keeps the thread, and you drive it.
    pub fn decline(&self, p: &Value) -> RpcResult {
        let p: TeamThreadParams = params(p)?;
        let mut st = self.lock();
        let tid = Self::thread_id(&st, &p.thread_id)?;
        let t = st.threads.get_mut(&tid).unwrap();
        let a = t.get("approval").clone();
        if !a.truthy() { return Err(RpcError::of(-32051, crate::protocol::CallFailure::NothingToApprove, "nothing waits for approval in this thread")); }
        t.set("approval", Value::Null);
        self.touched(t);
        Self::entry(t, "event", obj! { "agent" => Value::Null, "text" => "declined", "detail" => self.label(a.get("to").str_or_empty()) });
        self.changed(&mut st, Some(&tid));
        self.thread_result(&st, &tid)
    }
}
