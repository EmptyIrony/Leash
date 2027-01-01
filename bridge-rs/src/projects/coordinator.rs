//! The coordinator's conversation: one of the project's agent, in its folder, with the "project" tools. It starts in the
//! background with the project; when it has grown long the user asks for a fresh one, which the bridge briefs.

use super::tasks::prompt_of;
use super::{busy, words, Projects, St, PROJECT_SERVER};
use crate::acp::{RpcError, RpcResult};
use crate::handoff::words::{clip_str, key};
use crate::hub::{projectnotes, Hub, PromptAddition};
use crate::json::Value;
use crate::protocol::*;
use crate::rt;

impl Projects {
    /// Binding for a newly created or forked coordinator conversation (ext/project.rs): freezes the notes into it.
    pub fn attach_binding(&self, pid: &str, forked_from: Option<&str>) -> Option<Value> {
        let mut st = self.lock();
        let p = st.project_mut(pid)?;
        let (notes, rev) = if forked_from.is_some() && p.coordinator.session_id.as_deref() == forked_from {
            if let Some(n) = p.coordinator.prompt_notes.clone() {
                (n, p.coordinator.prompt_notes_revision.unwrap_or(0))
            } else {
                // legacy conversation forked before its first load: freeze current notes for both
                let n = words::clip_notes(&p.notes);
                let r = p.context.revision;
                p.coordinator.prompt_notes = Some(n.clone());
                p.coordinator.prompt_notes_revision = Some(r);
                if p.coordinator.seen_notes_revision.is_none() { p.coordinator.seen_notes_revision = Some(r); }
                self.save_soon(&mut st);
                (n, r)
            }
        } else {
            (words::clip_notes(&p.notes), p.context.revision)
        };
        Some(obj! { "project" => pid, "notes" => notes.as_str(), "notesRevision" => rev })
    }

    /// What its system prompt says (ext/project.rs), keeping the notes frozen as of creation (or first load for legacy).
    pub fn instructions_for(&self, binding: &Value, session_id: Option<&str>) -> Option<String> {
        let pid = binding.get("project").str_or_empty();
        if let Some(notes) = binding.get("notes").as_str() {
            let rev = binding.get("notesRevision").as_u64();
            let st = self.lock();
            return st.project(pid).map(|p| words::instructions(p, &self.label(&p.agent), notes, rev));
        }
        let mut st = self.lock();
        let label = st.project(pid).map(|p| self.label(&p.agent))?;
        let p = st.project_mut(pid)?;
        let is_current = session_id.is_none() || p.coordinator.session_id.as_deref() == session_id;
        let (notes, rev) = if is_current {
            if let Some(n) = p.coordinator.prompt_notes.clone() {
                (n, p.coordinator.prompt_notes_revision)
            } else {
                // a conversation from before this change: freeze the notes of this load and keep them from here on
                let n = words::clip_notes(&p.notes);
                let r = p.context.revision;
                p.coordinator.prompt_notes = Some(n.clone());
                p.coordinator.prompt_notes_revision = Some(r);
                if p.coordinator.seen_notes_revision.is_none() { p.coordinator.seen_notes_revision = Some(r); }
                self.save_soon(&mut st);
                (n, Some(r))
            }
        } else {
            (words::clip_notes(&p.notes), Some(p.context.revision))
        };
        let p = st.project(pid)?;
        Some(words::instructions(p, &label, &notes, rev))
    }

    /// Current project notes to append to the coordinator's next prompt, when it may not have them.
    pub(super) fn prompt_addition(&self, agent: &str, sid: &str) -> Option<PromptAddition> {
        let mut st = self.lock();
        let (pid, None) = st.by_session.get(&key(agent, sid)).cloned()? else { return None };
        let key_str = st.key.clone();
        let p = st.project_mut(&pid).filter(|p| p.agent == agent && p.coordinator.session_id.as_deref() == Some(sid))?;
        let cur = p.context.revision;
        if p.coordinator.seen_notes_revision == Some(cur) { return None; }
        let cgen = p.coordinator.context_gen;
        if p.coordinator.inflight_notes == Some((cgen, cur)) { return None; }
        p.coordinator.inflight_notes = Some((cgen, cur));
        let wrapped = projectnotes::wrap_notes(&key_str, &words::current_notes(p));
        let w = self.downgrade();
        let sid = sid.to_string();
        Some(PromptAddition::new(wrapped, move |delivered| {
            if let Some(me) = w.upgrade() { me.finish_notes_addition(&pid, &sid, cgen, cur, delivered); }
        }))
    }

    fn finish_notes_addition(&self, pid: &str, sid: &str, cgen: u64, rev: Count, delivered: bool) {
        let mut st = self.lock();
        let Some(p) = st.project_mut(pid).filter(|p| p.coordinator.session_id.as_deref() == Some(sid)) else { return };
        let c = &mut p.coordinator;
        if c.inflight_notes == Some((cgen, rev)) { c.inflight_notes = None; }
        if delivered && c.context_gen == cgen && c.seen_notes_revision.is_none_or(|r| r < rev) {
            c.seen_notes_revision = Some(rev);
            self.save_soon(&mut st);
        }
    }

    fn new_coordinator(&self, agent: &str, cwd: &str, pid: &str) -> RpcResult<(Hub, String, String, Count)> {
        let h = self.hub(agent)?;
        let (fallback, workspace) = {
            let st = self.lock();
            let p = st.project(pid);
            let fb = p.map(|p| (words::clip_notes(&p.notes), p.context.revision)).unwrap_or_default();
            let ws = p.and_then(|p| p.workspace_for(cwd));
            (fb, ws)
        };
        let mut req = obj! { "cwd" => cwd, "projectCoordinator" => pid };
        if let Some(ws) = &workspace { req.set("workspace", to_value(ws)); }
        let r = h.new_session(Some(&self.client), req)?;
        if h.extensions.is_some() && !r.get("extensions").items().iter().any(|e| e.as_str() == Some(PROJECT_SERVER)) {
            return Err(RpcError::internal(format!("{} takes no tools from this bridge (it runs on another computer and has no MCP over ACP), so it cannot coordinate", h.label)));
        }
        let sid = r.get("sessionId").to_js_string();
        let (notes, rev) = h.extensions.as_ref()
            .and_then(|e| e.binding(&h.id, &sid, PROJECT_SERVER))
            .filter(|b| b.get("notes").is_string())
            .map(|b| (b.get("notes").str_or_empty().to_string(), b.get("notesRevision").as_u64().unwrap_or(fallback.1)))
            .unwrap_or(fallback);
        Ok((h, sid, notes, rev))
    }

    /// Starts the coordinator of a project that has none, in the background; it gets the goal, if the user gave one.
    pub(super) fn start_coordinator(&self, st: &mut St, pid: &str) {
        let Some(p) = st.project_mut(pid) else { return };
        let c = &mut p.coordinator;
        if c.starting || c.session_id.is_some() { return; }
        c.starting = true;
        c.error = None;
        c.cwd = p.cwd.clone();
        let (agent, cwd) = (p.agent.clone(), c.cwd.clone());
        self.changed(st);
        let (me, pid) = (self.clone(), pid.to_string());
        rt::spawn("project-coordinator", move || {
            drop(me.lock());   // the call that asked for it answers first
            let made = me.new_coordinator(&agent, &cwd, &pid);
            let mut st = me.lock();
            let Some(p) = st.project_mut(&pid) else { return };
            let archived = p.archived();
            let c = &mut p.coordinator;
            c.starting = false;
            match made {
                Err(e) => {
                    me.log(format!("projects: the coordinator of {} could not start: {}", pid, e.message));
                    c.error = Some(BoardProblem { text: clip_str(&e.message, 600), at: rt::now_ms() });
                }
                Ok((h, sid, notes, rev)) => {
                    c.session_id = Some(sid.clone());
                    c.since = rt::now_ms();
                    c.used = false;
                    c.prompt_notes = Some(notes);
                    c.prompt_notes_revision = Some(rev);
                    c.seen_notes_revision = Some(rev);
                    c.context_gen += 1;
                    c.inflight_notes = None;
                    let goal = if archived { None } else { c.goal.take() };
                    c.goal_sent = goal.is_some();
                    me.adopt(&mut st, &h, &sid, &pid, None);
                    me.new_approve_all(&mut st, &pid, &h, &sid);
                    if let Some(g) = goal {
                        let back = pid.clone();
                        // the user's own words, so nothing is put around them
                        me.send_coordinator(&mut st, &pid, h, &sid, &cwd, vec![obj! { "type" => "text", "text" => g.as_str() }], move |me, e| {
                            let mut st = me.lock();
                            let Some(p) = st.project_mut(&back) else { return };
                            if p.coordinator.used { return; }
                            let old_sid = p.coordinator.session_id.take();
                            p.coordinator.goal = Some(g);
                            p.coordinator.goal_sent = false;
                            p.coordinator.error = Some(BoardProblem { text: clip_str(&e.message, 600), at: rt::now_ms() });
                            if let Some(old_sid) = old_sid {
                                if let Some(h) = me.hubs.get(&p.agent) { h.mark_project(&old_sid, None); }
                            }
                            me.changed(&mut st);
                        });
                    }
                }
            }
            me.wake_soon(&mut st, &pid);
            me.changed(&mut st);
        });
    }

    /// projects/coordinatorReset: a new conversation of the same agent's, briefed with the notes and where the tasks stand.
    /// When it cannot start the old one stays.
    pub(super) fn reset_coordinator(&self, pid: &str) -> RpcResult {
        let (agent, cwd, old) = {
            let mut st = self.lock();
            let p = self.open(&mut st, pid)?;
            let (agent, cwd, old) = (p.agent.clone(), p.cwd.clone(), p.coordinator.session_id.clone());
            if p.coordinator.starting { return Err(busy("the coordinator is being started")); }
            let h = self.hub(&agent)?;
            let Some(old) = old else { self.start_coordinator(&mut st, pid); return self.project_result(&st, pid); };
            if h.is_busy(&old) { return Err(busy("the coordinator is in a turn; wait for its end or stop it")); }
            st.project_mut(pid).expect("open").coordinator.starting = true;
            (agent, cwd, old)
        };
        let made = self.new_coordinator(&agent, &cwd, pid);
        let mut st = self.lock();
        let key = st.key.clone();
        let p = st.project_mut(pid).ok_or_else(|| super::no_project(pid))?;
        p.coordinator.starting = false;
        let (h, sid, notes, rev) = made?;
        // the user wrote to the old one meanwhile: they go on there
        if h.is_busy(&old) || p.archived() { return Err(busy("the coordinator is in a turn; wait for its end or stop it")); }
        let now = rt::now_ms();
        let (machine, said) = words::start(p);
        let c = &mut p.coordinator;
        c.earlier.push(ProjectPastSession { agent, session_id: old.clone(), since: c.since, until: now });
        c.session_id = Some(sid.clone());
        c.since = now;
        c.cwd = cwd.clone();
        c.context_used = None;
        c.context_size = None;
        c.error = None;
        c.used = false;
        c.step = String::new();
        c.prompt_notes = Some(notes);
        c.prompt_notes_revision = Some(rev);
        c.seen_notes_revision = Some(rev);
        c.context_gen += 1;
        c.inflight_notes = None;
        p.touch();
        h.mark_project(&old, None);
        self.adopt(&mut st, &h, &sid, pid, None);
        self.new_approve_all(&mut st, pid, &h, &sid);
        self.send_coordinator(&mut st, pid, h, &sid, &cwd, vec![prompt_of(&key, ProjectNoteKind::Start, None, &machine, &said)], |_, _| {});
        self.changed(&mut st);
        self.project_result(&st, pid)
    }
}
