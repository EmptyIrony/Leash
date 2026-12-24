//! News of tasks to the coordinator: one short prompt for all that comes together, after its turn, and only so many in a
//! row before the user has a say. A prompt says where the tasks stand when it goes out, not what happened on the way.

use super::state::TaskRec;
use super::tasks::prompt_of;
use super::{words, Projects, St, WAKE_LIMIT};
use crate::protocol::ProjectNoteKind;
use crate::rt;

impl Projects {
    /// There may be news to pass on: looked at in a moment. Whatever holds it up (a turn, an agent that is away, the limit)
    /// calls this again when it is over.
    pub(super) fn wake_soon(&self, st: &mut St, pid: &str) {
        let w = self.downgrade();
        let ms = self.timing.wake_ms;
        let Some(p) = st.project_mut(pid) else { return };
        if p.archived() || !p.wakes || p.news.is_empty() || p.wake_timer.is_some() { return; }
        let id = pid.to_string();
        p.wake_timer = Some(rt::set_timeout(ms, move || { if let Some(me) = w.upgrade() { me.wake(&id); } }));
    }

    fn wake(&self, pid: &str) {
        let mut st = self.lock();
        let key = st.key.clone();
        let Some(p) = st.project_mut(pid) else { return };
        p.wake_timer = None;
        if p.archived() || !p.wakes { return; }
        let Some(sid) = p.coordinator.session_id.clone() else { return };
        let Some(h) = self.hubs.get(&p.agent).filter(|h| h.agent_state() == "ready" && !h.is_busy(&sid)).cloned() else { return };
        // one that is at work again has no news any more
        let told: Vec<String> = p.news.iter().filter(|id| p.task(id).is_some_and(|t| !t.under_way() && !t.moving())).cloned().collect();
        p.news = told.clone();
        if told.is_empty() || p.wakes_used >= WAKE_LIMIT { self.changed(&mut st); return; }
        p.news.clear();
        p.wakes_used += 1;
        let tasks: Vec<&TaskRec> = told.iter().filter_map(|id| p.task(id)).collect();
        let (events, machine, said) = words::news(p, &tasks);
        let cwd = p.coordinator.cwd.clone();
        let (back, before) = (pid.to_string(), p.coordinator.turn);
        self.send_coordinator(&mut st, pid, h, &sid, &cwd, vec![prompt_of(&key, ProjectNoteKind::Events, Some(events), &machine, &said)], move |me, e| {
            // it never got there: it goes with the next one (when its agent is back)
            let mut st = me.lock();
            let Some(p) = st.project_mut(&back) else { return };
            if p.coordinator.turn != before { return; }   // it did, and that turn failed
            me.log(format!("projects: news did not reach the coordinator of {}: {}", back, e.message));
            for id in told { if !p.news.contains(&id) { p.news.push(id); } }
            p.wakes_used = p.wakes_used.saturating_sub(1);
            me.changed(&mut st);
        });
        self.changed(&mut st);
    }
}
