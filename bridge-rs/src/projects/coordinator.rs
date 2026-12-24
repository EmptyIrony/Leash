//! The coordinator's conversation: one of the project's agent, in its folder, with the "project" tools. It starts in the
//! background with the project; when it has grown long the user asks for a fresh one, which the bridge briefs.

use super::tasks::prompt_of;
use super::{busy, words, Projects, St, PROJECT_SERVER};
use crate::acp::{RpcError, RpcResult};
use crate::handoff::words::clip_str;
use crate::hub::Hub;
use crate::protocol::*;
use crate::rt;

impl Projects {
    /// What its system prompt says (ext/project.rs).
    pub fn instructions(&self, pid: &str) -> Option<String> { let st = self.lock(); st.project(pid).map(|p| words::instructions(p, &self.label(&p.agent))) }

    fn new_coordinator(&self, agent: &str, cwd: &str, pid: &str) -> RpcResult<(Hub, String)> {
        let h = self.hub(agent)?;
        let r = h.new_session(Some(&self.client), obj! { "cwd" => cwd, "projectCoordinator" => pid })?;
        if h.extensions.is_some() && !r.get("extensions").items().iter().any(|e| e.as_str() == Some(PROJECT_SERVER)) {
            return Err(RpcError::internal(format!("{} takes no tools from this bridge (it runs on another computer and has no MCP over ACP), so it cannot coordinate", h.label)));
        }
        Ok((h, r.get("sessionId").to_js_string()))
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
                Ok((h, sid)) => {
                    c.session_id = Some(sid.clone());
                    c.since = rt::now_ms();
                    c.used = false;
                    let goal = if archived { None } else { c.goal.take() };
                    c.goal_sent = goal.is_some();
                    me.adopt(&mut st, &h, &sid, &pid, None);
                    if let Some(g) = goal {
                        let back = pid.clone();
                        // the user's own words, so nothing is put around them
                        me.send_coordinator(&mut st, &pid, h, &sid, &cwd, vec![obj! { "type" => "text", "text" => g.as_str() }], move |me, e| {
                            let mut st = me.lock();
                            let Some(c) = st.project_mut(&back).map(|p| &mut p.coordinator).filter(|c| !c.used) else { return };
                            c.goal = Some(g);
                            c.goal_sent = false;
                            c.session_id = None;
                            c.error = Some(BoardProblem { text: clip_str(&e.message, 600), at: rt::now_ms() });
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
        let (h, sid) = made?;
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
        p.touch();
        h.mark_project(&old, None);
        self.adopt(&mut st, &h, &sid, pid, None);
        self.send_coordinator(&mut st, pid, h, &sid, &cwd, vec![prompt_of(&key, ProjectNoteKind::Start, None, &machine, &said)], |_, _| {});
        self.changed(&mut st);
        self.project_result(&st, pid)
    }
}
