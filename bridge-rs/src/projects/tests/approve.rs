//! Tasks follow their coordinator's approve-all (projects/approve.rs, hub/approve.rs).

use super::*;
use ProjectTaskStatus::ReadyForReview;

const ALL: &str = "bypassPermissions";
const FULL: &str = "agent-full-access";

/// Claude Code and Codex with the modes they have. more: (hub, variable, value) for the mock agent.
fn with_modes(more: &[(&str, &str, &str)]) -> T {
    setup_with(|id, o| {
        o.turbo = Some(false);
        o.agent_env.insert("MOCK_MODES".into(), id.into());
        for (h, k, v) in more { if *h == id { o.agent_env.insert(k.to_string(), v.to_string()); } }
    }, false)
}

fn mode(h: &Hub, sid: &str) -> String { h.lock().sessions.get(sid).map(|s| s.modes.get("currentModeId").to_js_string()).unwrap_or_default() }
fn choose_as(h: &Hub, c: &ClientRef, sid: &str, to: &str) { h.handle_call(Some(c), "session/set_mode", obj! { "sessionId" => sid, "modeId" => to }).unwrap(); }
/// A client that keeps what it is sent.
fn listener(h: &Hub) -> (ClientRef, Arc<Mutex<Vec<Value>>>) {
    let got: Arc<Mutex<Vec<Value>>> = Arc::default();
    let g = got.clone();
    let c = Client::new(7, Box::new(move |m| g.lock().unwrap().push(m)), Map::new());
    h.attach_client(&c);
    (c, got)
}

impl T {
    fn coordinator(&self, pid: &str) -> String { self.project(pid).coordinator.session_id.unwrap() }
    fn choose(&self, h: &Hub, sid: &str, to: &str) { choose_as(h, &self.phone, sid, to); }
    fn sid(&self, pid: &str, tid: &str) -> String { self.task(pid, tid).session_id.unwrap() }
    fn in_mode(&self, h: &Hub, sid: &str, want: &str) { self.wait(&format!("{} in {}, not {}", sid, want, mode(h, sid)), || (mode(h, sid) == want).then_some(())); }
    fn says(&self, h: &Hub, sid: &str, text: &str) { h.prompt(Some(&self.phone), obj! { "sessionId" => sid, "prompt" => arr![obj! { "type" => "text", "text" => text }] }).unwrap(); }
    fn hand(&self, pid: &str, tid: &str, to: &str) -> String {
        let mut q = ids(pid, tid);
        q.set("to", to);
        self.call("taskHandoff", q).unwrap();
        self.wait("handed on", || Some(self.task(pid, tid)).filter(|x| x.agent == to && x.handoff.is_none() && x.status == ReadyForReview)).session_id.unwrap()
    }
    /// What the bridge has noted: the task is on approve-all through it, or not.
    fn followed(&self, pid: &str, tid: &str, on: bool) { self.wait(&format!("follow.on {}", on), || (self.p.lock().task_mut(pid, tid).unwrap().follow.on == on).then_some(())); }
    fn logged(&self, what: &str) { self.wait(what, || self.said.lock().unwrap().iter().any(|l| l.contains(what)).then_some(())); }
    /// What a switch sets off has had the time to happen.
    fn settle(&self) { rt::sleep_ms(250); }
    /// The bridge starts again: projects.json is read, and the hubs know nothing of the conversations' modes.
    fn restart(&mut self) {
        self.p.stop();
        self.p = Projects::new(ProjectsOptions::new(vec![]));
        for h in [&self.claude, &self.codex] {
            let mut st = h.lock();
            for sid in st.sessions.keys() { st.sessions.remove(&sid); }
        }
        self.p = self.open_projects();
    }
}

#[test]
fn a_task_starts_on_approve_all_before_its_first_prompt_and_so_does_one_handed_on() {
    let t = with_modes(&[]);
    let pid = t.create(Value::object());
    let c = t.coordinator(&pid);
    t.choose(&t.claude, &c, ALL);
    // what each conversation was in when its first prompt was about to go out
    let first: Arc<Mutex<Vec<(String, String)>>> = Arc::default();
    let (f, claude, codex) = (first.clone(), t.claude.clone(), t.codex.clone());
    t.p.set_before_prompt(Some(Arc::new(move |sid: &str| -> Box<dyn Send> { f.lock().unwrap().push((mode(&claude, sid), mode(&codex, sid))); Box::new(()) })));
    let a = t.spawn(&pid, "One", "mock: edit", Value::object());
    let was = t.until(&pid, &a, ReadyForReview).session_id.unwrap();
    assert_eq!((mode(&t.claude, &was).as_str(), first.lock().unwrap()[0].0.as_str()), (ALL, ALL));
    let b = t.spawn(&pid, "Two", "mock: edit", obj! { "agent" => "codex" });
    let x = t.until(&pid, &b, ReadyForReview).session_id.unwrap();
    assert_eq!(mode(&t.codex, &x), FULL);
    assert!(first.lock().unwrap().iter().any(|(_, m)| m == FULL));
    // the conversation it leaves is off it again
    let now = t.hand(&pid, &a, "codex");
    assert_eq!(mode(&t.codex, &now), FULL);
    t.in_mode(&t.claude, &was, "default");
    // started on it: back to the default
    t.choose(&t.claude, &c, "default");
    t.in_mode(&t.codex, &now, "workspace-write");
    t.in_mode(&t.codex, &x, "workspace-write");
    let after = t.spawn(&pid, "Three", "mock: edit", Value::object());
    t.waits(&pid, &after, ProjectWaitReason::Permission);
    t.p.set_before_prompt(None);
    t.done();
}

#[test]
fn a_switch_answers_what_waits_in_running_tasks_and_off_puts_each_back_where_it_was() {
    let t = with_modes(&[]);
    let pid = t.create(Value::object());
    let c = t.coordinator(&pid);
    // this one's agent went to Accept edits by itself
    let a = t.spawn(&pid, "Claude's", "mock: setmode:acceptEdits edit", Value::object());
    let b = t.spawn(&pid, "Codex's", "mock: edit", obj! { "agent" => "codex" });
    for x in [&a, &b] { t.waits(&pid, x, ProjectWaitReason::Permission); }
    let (sa, sb) = (t.sid(&pid, &a), t.sid(&pid, &b));
    let (phone, got) = listener(&t.claude);
    t.claude.attach(Some(&phone), &obj! { "sessionId" => sa.as_str() }).unwrap();
    let modes = |m: &Value| (m.get("sessionId").as_str() == Some(sa.as_str())).then(|| m.at(&["update", "currentModeId"]).as_str().map(String::from)).flatten();
    t.choose(&t.claude, &c, ALL);
    for x in [&a, &b] { t.until(&pid, x, ReadyForReview); }
    assert_eq!((mode(&t.claude, &sa).as_str(), mode(&t.codex, &sb).as_str()), (ALL, FULL));
    assert!(t.claude.pending_of(&sa).is_empty() && t.codex.pending_of(&sb).is_empty());
    assert!(got.lock().unwrap().iter().filter_map(modes).any(|m| m == ALL), "the apps see the task's mode");
    assert!(got.lock().unwrap().iter().any(|m| m.get("sessionId").as_str() == Some(sa.as_str()) && m.at(&["update", "sessionUpdate"]).as_str() == Some("config_option_update")));
    // any other mode of the coordinator's is off, and is not what the tasks get
    t.choose(&t.claude, &c, "plan");
    t.in_mode(&t.claude, &sa, "acceptEdits");
    t.in_mode(&t.codex, &sb, "workspace-write");
    t.wait("told", || got.lock().unwrap().iter().filter_map(modes).next_back().filter(|m| m == "acceptEdits"));
    for to in ["acceptEdits", "default"] { t.choose(&t.claude, &c, to); }
    t.settle();
    assert_eq!((mode(&t.claude, &sa).as_str(), mode(&t.codex, &sb).as_str()), ("acceptEdits", "workspace-write"), "only approve-all follows");
    t.done();
}

/// "codex" stands for Antigravity here: Turbo, no such mode of its own.
#[test]
fn turbo_goes_by_what_it_means_to_each_agent() {
    let t = setup_with(|id, o| {
        let turbo = id == "codex";
        o.turbo = Some(turbo);
        let modes = if turbo { "1" } else { "claude" };
        o.agent_env.insert("MOCK_MODES".into(), modes.into());
        if turbo { o.default_mode = Some("auto".into()); }
    }, false);
    let pid = t.create(obj! { "agent" => "codex" });
    let c = t.coordinator(&pid);
    let turbo = |on: bool| { t.codex.handle_call(Some(&t.phone), "bridge/setAutoApprove", obj! { "sessionId" => c.as_str(), "enabled" => on }).unwrap(); };
    let (_phone, got) = listener(&t.codex);
    let a = t.spawn(&pid, "Turbo's", "mock: edit risky", obj! { "agent" => "codex" });
    let b = t.spawn(&pid, "Claude's", "mock: edit", obj! { "agent" => "claude" });
    for x in [&a, &b] { t.waits(&pid, x, ProjectWaitReason::Permission); }
    let (sa, sb) = (t.sid(&pid, &a), t.sid(&pid, &b));
    turbo(true);
    for x in [&a, &b] { t.until(&pid, x, ReadyForReview); }
    assert_eq!((t.codex.approves_all(&sa), mode(&t.codex, &sa).as_str(), mode(&t.claude, &sb).as_str()), (Some(true), "auto", ALL));
    let flags = || got.lock().unwrap().iter().filter(|m| m.get("op").as_str() == Some("session_flags") && m.get("sessionId").as_str() == Some(sa.as_str())).map(|m| m.get("autoApprove").truthy()).collect::<Vec<_>>();
    assert_eq!(flags(), vec![true]);
    let later = t.spawn(&pid, "Later", "mock: edit risky", obj! { "agent" => "codex" });
    t.until(&pid, &later, ReadyForReview);
    // in Plan it is not on approve-all, whatever the flag says
    t.choose(&t.codex, &c, "plan");
    t.wait("off", || (t.codex.approves_all(&sa) == Some(false)).then_some(()));
    t.in_mode(&t.claude, &sb, "default");
    assert_eq!((flags(), mode(&t.codex, &sa).as_str()), (vec![true, false], "auto"));
    t.choose(&t.codex, &c, "auto");
    t.in_mode(&t.claude, &sb, ALL);
    turbo(false);
    t.in_mode(&t.claude, &sb, "default");
    t.done();
}

#[test]
fn a_mode_set_by_hand_in_a_task_is_left_alone() {
    let t = with_modes(&[]);
    let pid = t.create(Value::object());
    let c = t.coordinator(&pid);
    let [asks, runs, other] = ["Asks", "Runs", "Other"].map(|n| { let x = t.spawn(&pid, n, "mock: say hi", Value::object()); t.until(&pid, &x, ReadyForReview); x });
    let [sa, sr, so] = [&asks, &runs, &other].map(|x| t.sid(&pid, x));
    t.choose(&t.claude, &sa, "default");
    t.choose(&t.claude, &sr, ALL);
    t.settle();
    assert_eq!((mode(&t.claude, &c).as_str(), mode(&t.claude, &so).as_str()), ("default", "default"), "nothing goes up or sideways");
    t.choose(&t.claude, &c, ALL);
    t.in_mode(&t.claude, &so, ALL);
    t.settle();
    assert_eq!(mode(&t.claude, &sa), "default");
    // also for a task that had followed until then
    t.choose(&t.claude, &so, "acceptEdits");
    t.choose(&t.claude, &c, "default");
    t.settle();
    assert_eq!([&sa, &sr, &so].map(|s| mode(&t.claude, s)), ["default", ALL, "acceptEdits"]);
    t.choose(&t.claude, &c, ALL);
    t.settle();
    assert_eq!([&sa, &sr, &so].map(|s| mode(&t.claude, s)), ["default", ALL, "acceptEdits"]);
    // the choice goes along to another agent, which starts as it would without a coordinator on approve-all
    let now = t.hand(&pid, &asks, "codex");
    assert_eq!(mode(&t.codex, &now), "workspace-write");
    // and it outlives the bridge
    assert!(t.p.lock().task_mut(&pid, &asks).unwrap().follow.by_hand);
    let kept = to_value(&*t.p.lock().task_mut(&pid, &asks).unwrap());
    assert!(kept.at(&["follow", "byHand"]).truthy(), "{}", kept.to_json());
    t.done();
}

#[test]
fn only_the_users_own_switch_counts() {
    let t = with_modes(&[]);
    let pid = t.create(Value::object());
    let c = t.coordinator(&pid);
    let live = t.spawn(&pid, "Live", "mock: say hi", Value::object());
    t.until(&pid, &live, ReadyForReview);
    t.quiet(&pid);
    let s = t.sid(&pid, &live);
    // the coordinator's agent goes there by itself
    t.says(&t.claude, &c, "setmode:bypassPermissions");
    assert_eq!(mode(&t.claude, &c), ALL);
    let asks = t.spawn(&pid, "Asks", "mock: edit", Value::object());
    t.waits(&pid, &asks, ProjectWaitReason::Permission);
    // an extension, or the bridge itself, calls for it
    choose_as(&t.claude, &Client::tagged("ext:x", Box::new(|_| {})), &c, ALL);
    t.settle();
    assert_eq!(mode(&t.claude, &s), "default");
    assert_eq!(t.claude.pending_of(&t.sid(&pid, &asks)).len(), 1);
    // a task's agent does: neither the coordinator nor another task notices
    t.choose(&t.claude, &c, "default");
    t.call("taskReply", obj! { "projectId" => pid.as_str(), "taskId" => live.as_str(), "text" => "mock: setmode:bypassPermissions say there" }).unwrap();
    t.in_mode(&t.claude, &s, ALL);
    t.settle();
    assert_eq!((mode(&t.claude, &c).as_str(), t.claude.pending_of(&t.sid(&pid, &asks)).len()), ("default", 1));
    assert!(!t.p.lock().project(&pid).unwrap().coordinator.approve_all);
    t.done();
}

#[test]
fn an_agent_that_leaves_approve_all_ends_it_and_does_not_bring_it_back() {
    let t = with_modes(&[]);
    let pid = t.create(Value::object());
    let c = t.coordinator(&pid);
    let x = t.spawn(&pid, "Task", "mock: say hi", Value::object());
    t.until(&pid, &x, ReadyForReview);
    t.quiet(&pid);
    let s = t.sid(&pid, &x);
    t.choose(&t.claude, &c, ALL);
    t.in_mode(&t.claude, &s, ALL);
    t.says(&t.claude, &c, "setmode:plan");
    t.in_mode(&t.claude, &s, "default");
    t.says(&t.claude, &c, "setmode:bypassPermissions");
    t.settle();
    assert_eq!(mode(&t.claude, &s), "default");
    t.choose(&t.claude, &c, ALL);
    t.in_mode(&t.claude, &s, ALL);
    t.done();
}

#[test]
fn plan_beats_approve_all_in_a_task_and_is_no_way_to_keep_it() {
    let t = with_modes(&[]);
    let pid = t.create(Value::object());
    let c = t.coordinator(&pid);
    let x = t.spawn(&pid, "Plans", "mock: setmode:plan say hi", Value::object());
    t.until(&pid, &x, ReadyForReview);
    t.quiet(&pid);
    let s = t.sid(&pid, &x);
    let reply = |text: &str| { t.call("taskReply", obj! { "projectId" => pid.as_str(), "taskId" => x.as_str(), "text" => text }).unwrap(); };
    t.choose(&t.claude, &c, ALL);
    t.logged("was not put on approve-all: it is in a mode that beats it");
    assert_eq!(mode(&t.claude, &s), "plan");
    // on it, into Plan, and the coordinator is off it meanwhile
    t.choose(&t.claude, &c, "default");
    reply("mock: setmode:default say one");
    t.in_mode(&t.claude, &s, "default");
    t.choose(&t.claude, &c, ALL);
    t.in_mode(&t.claude, &s, ALL);
    reply("mock: setmode:plan say two");
    t.in_mode(&t.claude, &s, "plan");
    t.choose(&t.claude, &c, "default");
    t.logged("was not taken off approve-all");
    assert_eq!(mode(&t.claude, &s), "plan");
    // its agent goes back to where it was before the plan: that is over by now
    reply("mock: setmode:bypassPermissions say three");
    t.in_mode(&t.claude, &s, "default");
    // the agent tells its mode before it answers the call, and only the answer is noted
    t.followed(&pid, &x, false);
    t.done();
}

#[test]
fn a_switch_while_the_last_one_is_under_way_is_not_missed() {
    // the agent is in the mode at once and answers later
    let t = with_modes(&[("claude", "MOCK_SLOW_MODE", "1")]);
    let pid = t.create(Value::object());
    let c = t.coordinator(&pid);
    let x = t.spawn(&pid, "Task", "mock: say hi", Value::object());
    t.until(&pid, &x, ReadyForReview);
    let s = t.sid(&pid, &x);
    t.choose(&t.claude, &c, ALL);
    t.in_mode(&t.claude, &s, ALL);
    t.choose(&t.claude, &c, "default");
    t.in_mode(&t.claude, &s, "default");
    t.choose(&t.claude, &c, ALL);
    t.in_mode(&t.claude, &s, ALL);
    t.followed(&pid, &x, true);
    assert_eq!(mode(&t.claude, &s), ALL);
    t.choose(&t.claude, &c, "default");
    t.in_mode(&t.claude, &s, "default");
    t.followed(&pid, &x, false);
    assert_eq!(mode(&t.claude, &s), "default");
    t.done();
}

#[test]
fn a_task_that_is_not_loaded_has_the_right_mode_once_it_is() {
    let t = with_modes(&[("codex", "MOCK_KEEP_MODE", "1")]);
    let pid = t.create(Value::object());
    let c = t.coordinator(&pid);
    let a = t.spawn(&pid, "Claude's", "mock: say hi", Value::object());
    let b = t.spawn(&pid, "Codex's", "mock: say hi", obj! { "agent" => "codex" });
    for x in [&a, &b] { t.until(&pid, x, ReadyForReview); }
    let (sa, sb) = (t.sid(&pid, &a), t.sid(&pid, &b));
    let unload = || { t.claude.release_session(&sa); t.codex.release_session(&sb); };
    let load = || { t.claude.ensure_loaded(&sa, None).unwrap(); t.codex.ensure_loaded(&sb, None).unwrap(); };
    let modes = || (mode(&t.claude, &sa), mode(&t.codex, &sb));
    let want = |x: &str, y: &str| (x.to_string(), y.to_string());
    unload();
    t.choose(&t.claude, &c, ALL);
    t.settle();
    load();
    assert_eq!(modes(), want(ALL, FULL));
    // reloaded while it is on: this agent forgets its mode, that one does not
    unload();
    load();
    assert_eq!(modes(), want(ALL, FULL));
    unload();
    t.choose(&t.claude, &c, "default");
    t.settle();
    load();
    assert_eq!(modes(), want("default", "workspace-write"));
    t.done();
}

#[test]
fn a_restart_keeps_it_as_far_as_the_coordinators_agent_does() {
    // Claude Code comes back in its default, Codex as it was
    let mut t = with_modes(&[("codex", "MOCK_KEEP_MODE", "1")]);
    let (forgets, keeps) = (t.create(Value::object()), t.create(obj! { "agent" => "codex" }));
    let (cf, ck) = (t.coordinator(&forgets), t.coordinator(&keeps));
    // no news: nothing is under way when the bridge stops
    for p in [&forgets, &keeps] { t.call("update", obj! { "projectId" => p.as_str(), "wakes" => false }).unwrap(); }
    t.choose(&t.claude, &cf, ALL);
    t.choose(&t.codex, &ck, FULL);
    let (a, b) = (t.spawn(&forgets, "One", "mock: say hi", obj! { "agent" => "codex" }), t.spawn(&keeps, "Two", "mock: say hi", obj! { "agent" => "codex" }));
    let (sa, sb) = (t.until(&forgets, &a, ReadyForReview).session_id.unwrap(), t.until(&keeps, &b, ReadyForReview).session_id.unwrap());
    assert_eq!((mode(&t.codex, &sa).as_str(), mode(&t.codex, &sb).as_str()), (FULL, FULL));
    // nobody had prompted them: their conversations would be made anew
    for p in t.p.lock().projects.iter_mut() { p.coordinator.used = true; }
    t.restart();
    // before its coordinator is there, a task is not on it
    t.codex.ensure_loaded(&sa, None).unwrap();
    t.codex.ensure_loaded(&sb, None).unwrap();
    assert_eq!((mode(&t.codex, &sa).as_str(), mode(&t.codex, &sb).as_str()), ("workspace-write", "workspace-write"));
    t.claude.ensure_loaded(&cf, None).unwrap();
    t.codex.ensure_loaded(&ck, None).unwrap();
    assert_eq!((mode(&t.claude, &cf).as_str(), mode(&t.codex, &ck).as_str()), ("default", FULL));
    t.in_mode(&t.codex, &sb, FULL);
    t.settle();
    assert_eq!(mode(&t.codex, &sa), "workspace-write");
    t.done();
}

#[test]
fn a_task_that_cannot_switch_holds_up_no_other() {
    for (var, value, why) in [("MOCK_REFUSE_MODE", FULL, "cannot switch to agent-full-access"), ("MOCK_MODES", "1", "its agent offers no such mode here")] {
        let t = with_modes(&[("codex", var, value)]);
        let pid = t.create(Value::object());
        let c = t.coordinator(&pid);
        let stuck = t.spawn(&pid, "Stuck", "mock: edit", obj! { "agent" => "codex" });
        let fine = t.spawn(&pid, "Fine", "mock: edit", Value::object());
        for x in [&stuck, &fine] { t.waits(&pid, x, ProjectWaitReason::Permission); }
        t.choose(&t.claude, &c, ALL);
        t.until(&pid, &fine, ReadyForReview);
        t.logged(why);
        let x = t.waits(&pid, &stuck, ProjectWaitReason::Permission);
        assert_eq!(t.codex.approves_all(x.session_id.as_deref().unwrap()), Some(false));
        // one started now works all the same, and asks
        let later = t.spawn(&pid, "Later", "mock: edit", obj! { "agent" => "codex" });
        t.waits(&pid, &later, ProjectWaitReason::Permission);
        t.done();
    }
}

#[test]
fn an_undone_coordinator_hands_it_on_a_fresh_one_ends_it_and_an_archived_project_waits() {
    // one that can go back: to a later message in a fork, to the first in a new conversation
    let t = with_modes(&[("claude", "MOCK_AIR_FORK", "1")]);
    let pid = t.create(Value::object());
    let old = t.coordinator(&pid);
    t.says(&t.claude, &old, "hello");
    t.says(&t.claude, &old, "again");
    t.choose(&t.claude, &old, ALL);
    let undo = |from: &str, index: u64, how: &str| {
        let r = t.claude.handle_call(Some(&t.phone), "bridge/undo", obj! { "sessionId" => from, "userIndex" => index, "revertFiles" => false }).unwrap();
        let to = t.coordinator(&pid);
        assert_eq!((r.get("mode").as_str(), r.get("newSessionId").as_str()), (Some(how), Some(to.as_str())));
        assert!(to != from && mode(&t.claude, &to) == ALL && t.p.lock().project(&pid).unwrap().coordinator.approve_all);
        to
    };
    let forked = undo(&old, 1, "fork");
    let c = undo(&forked, 0, "newSession");
    let x = t.spawn(&pid, "Task", "mock: edit", Value::object());
    let s = t.until(&pid, &x, ReadyForReview).session_id.unwrap();
    assert_eq!(mode(&t.claude, &s), ALL);
    // the one it replaced has no say any more
    t.choose(&t.claude, &old, "default");
    t.settle();
    assert_eq!(mode(&t.claude, &s), ALL);
    t.quiet(&pid);
    // archived: off reaches it, on waits for the project to be back
    let p = || obj! { "projectId" => pid.as_str() };
    t.call("archive", p()).unwrap();
    t.choose(&t.claude, &c, "default");
    t.in_mode(&t.claude, &s, "default");
    t.choose(&t.claude, &c, ALL);
    t.settle();
    assert_eq!(mode(&t.claude, &s), "default");
    t.call("restore", p()).unwrap();
    t.in_mode(&t.claude, &s, ALL);
    // a fresh coordinator starts in the default
    t.call("coordinatorReset", p()).unwrap();
    assert_eq!(mode(&t.claude, &t.coordinator(&pid)), "default");
    t.in_mode(&t.claude, &s, "default");
    t.done();
}
