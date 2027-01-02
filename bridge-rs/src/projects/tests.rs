use super::outputs::{commits_in, FileScope, Made, Tools};
use super::state::{CoordRec, ProjRec, TaskRec, Tree, MAX_OUTPUTS};
use super::worktree::branch_name;
use super::*;
use crate::ext::{ExtensionHost, HostOptions, ProjectExtension};
use crate::hub::{HubOptions, Locks};
use crate::json::Map;
use crate::platform;
use crate::protocol::*;
use std::process::Command;

mod approve;
mod own;

// ------------------------------------------------------------------ on their own

#[test]
fn branch_names_come_from_titles_and_fall_back_to_the_task() {
    assert_eq!(branch_name("Fix the Login, again!", "a1b2c3"), "leash/fix-the-login-again");
    assert_eq!(branch_name("修复登录", "a1b2c3"), "leash/a1b2c3");
    assert_eq!(branch_name("../../x y", "a1b2c3"), "leash/x-y");
    assert!(branch_name(&"long title ".repeat(20), "x").len() <= 46);
}

#[test]
fn commits_are_read_off_gits_own_answer() {
    assert_eq!(commits_in("[main 1a2b3c4] Fix it\n 1 file changed\n[leash/x (root-commit) abcdef0123] First"), vec![("1a2b3c4".into(), "Fix it".into()), ("abcdef0123".into(), "First".into())]);
    assert!(commits_in("[INFO] done\n[main] x\n[a b] c\nnothing [main 1a2b3c4] here").is_empty());
}

#[test]
fn a_files_changes_are_summed_over_calls_and_a_failed_call_counts_for_nothing() {
    let u = |id: &str, status: &str, adds: u64, dels: u64| obj! { "sessionUpdate" => "tool_call_update", "toolCallId" => id, "kind" => "edit", "status" => status, "_meta" => obj! { "leash" => obj! { "tool" => obj! { "editedPath" => "/p/a.rs", "adds" => adds, "dels" => dels } } } };
    let mut t = Tools::default();
    t.take(&u("1", "pending", 2, 1));
    assert!(t.drain().is_empty());
    t.take(&u("1", "completed", 2, 1));
    t.take(&u("1", "completed", 2, 1));
    t.take(&u("1", "completed", 3, 1));
    t.take(&u("2", "failed", 9, 9));
    let f = |adds, dels| Made::File { path: "/p/a.rs".into(), adds, dels, created: false };
    assert_eq!(t.drain(), vec![f(2, 1), f(1, 0)]);
}

// ------------------------------------------------------------------ against the mock agent

fn node() -> String { std::env::var("LEASH_NODE").unwrap_or_else(|_| if platform::exists("/opt/node22/bin/node") { "/opt/node22/bin/node".into() } else { "node".into() }) }
fn here(p: &str) -> String { format!("{}/{}", env!("CARGO_MANIFEST_DIR"), p) }
const QUICK: Timing = Timing { push_ms: 10, save_ms: 10, step_ms: 40, wake_ms: 80, note_ms: 20_000 };

struct T { claude: Hub, codex: Hub, p: Projects, boards: Arc<Mutex<Vec<Value>>>, notices: Arc<Mutex<Vec<Notice>>>, phone: ClientRef, home: String, ext: Option<Arc<ProjectExtension>>, said: Arc<Mutex<Vec<String>>> }

fn setup_with(o: impl Fn(&str, &mut HubOptions), with_tools: bool) -> T {
    let home = std::env::temp_dir().join(format!("leash-projects-{}", crate::crypto::random_hex(4))).to_string_lossy().into_owned();
    for d in ["game", ".leash"] { std::fs::create_dir_all(format!("{}/{}", home, d)).unwrap(); }
    let ext = with_tools.then(|| Arc::new(ProjectExtension::new()));
    let host = ext.as_ref().map(|e| ExtensionHost::new(HostOptions { extensions: vec![e.clone()], state_dir: Some(format!("{}/.leash", home)), version: "test".into(), log: Arc::new(|_| {}), relay_command: vec![node(), here("tests/fixtures/mcp-relay.mjs")] }));
    let mk = |id: &str, label: &str| {
        let mut opts = HubOptions { id: id.into(), label: label.into(), agent_command: node(), agent_args: vec![here("tests/fixtures/mock-agent.mjs")], log: Arc::new(|_| {}),
            home: home.clone(), locks: Locks::Off, idle_close_ms: 0, local_helper: vec![node(), here("../bridge/remote/helper.mjs")], extensions: host.clone().map(|h| h as Arc<dyn crate::hub::ExtensionsApi>), ..Default::default() };
        o(id, &mut opts);
        let h = Hub::new(opts);
        h.start_agent();
        h
    };
    let (claude, codex) = (mk("claude", "Claude Code"), mk("codex", "Codex"));
    let phone = Client::new(1, Box::new(|_| {}), Map::new());
    claude.attach_client(&phone);
    codex.attach_client(&phone);
    let (boards, notices) = (Arc::new(Mutex::new(Vec::new())), Arc::new(Mutex::new(Vec::new())));
    let mut t = T { p: Projects::new(ProjectsOptions::new(vec![])), claude, codex, boards, notices, phone, home, ext, said: Arc::default() };
    t.p = t.open_projects();
    t
}
fn setup() -> T { setup_with(|_, _| {}, false) }

impl T {
    fn open_projects(&self) -> Projects {
        let (b, n, said) = (self.boards.clone(), self.notices.clone(), self.said.clone());
        let p = Projects::new(ProjectsOptions { dir: Some(format!("{}/.leash", self.home)), broadcast: Arc::new(move |m| b.lock().unwrap().push(m)), log: Arc::new(move |s| said.lock().unwrap().push(s)), timing: QUICK, ..ProjectsOptions::new(vec![self.claude.clone(), self.codex.clone()]) });
        p.on_notice(Arc::new(move |x| n.lock().unwrap().push(x)));
        if let Some(e) = &self.ext { e.set_projects(&p); }
        p
    }
    fn call(&self, method: &str, params: Value) -> RpcResult { self.p.handle(&format!("projects/{}", method), &params) }
    fn wait<R>(&self, what: &str, f: impl Fn() -> Option<R>) -> R {
        for _ in 0..1000 { if let Some(r) = f() { return r; } rt::sleep_ms(10); }
        panic!("timed out: {}\n{}", what, to_value(&self.p.board()).to_json());
    }
    fn project(&self, pid: &str) -> Project { self.p.board().projects.into_iter().find(|p| p.id == pid).expect("project") }
    /// A project of Claude's whose coordinator is there and idle.
    fn create(&self, more: Value) -> String {
        let mut q = obj! { "name" => "Game", "agent" => "claude", "cwd" => format!("{}/game", self.home) };
        q.obj_mut().extend(more.as_object().unwrap());
        let pid = self.call("create", q).unwrap().at(&["project", "id"]).to_js_string();
        self.wait("coordinator", || self.project(&pid).coordinator.session_id);
        pid
    }
    fn tool(&self, pid: &str, tool: &str, args: Value) -> Result<String, String> {
        let p = self.project(pid);
        let r = self.p.tool_call(&p.agent, p.coordinator.session_id.as_deref().unwrap(), tool, &args);
        if r.get("isError").truthy() { Err(r.at(&["content"]).idx(0).get("text").to_js_string()) } else { Ok(r.to_js_string()) }
    }
    fn spawn(&self, pid: &str, title: &str, prompt: &str, more: Value) -> String {
        let mut q = obj! { "title" => title, "prompt" => prompt };
        q.obj_mut().extend(more.as_object().unwrap());
        let said = self.tool(pid, "spawn_task", q).unwrap();
        said.split_once('[').unwrap().1.split_once(']').unwrap().0.to_string()
    }
    fn detail(&self, pid: &str, tid: &str) -> ProjectTaskDetail { from_value(&self.call("task", obj! { "projectId" => pid, "taskId" => tid }).unwrap()).unwrap() }
    fn task(&self, pid: &str, tid: &str) -> ProjectTask { self.detail(pid, tid).task }
    fn until(&self, pid: &str, tid: &str, s: ProjectTaskStatus) -> ProjectTask { self.wait(&format!("{} {:?}", tid, s), || Some(self.task(pid, tid)).filter(|t| t.status == s && (s == ProjectTaskStatus::Working || !t.running))) }
    fn waits(&self, pid: &str, tid: &str, r: ProjectWaitReason) -> ProjectTask { self.wait(&format!("{} {:?}", tid, r), || Some(self.task(pid, tid)).filter(|t| t.wait.as_ref().is_some_and(|w| w.reason == r))) }
    fn answer(&self, h: &Hub, t: &ProjectTask, result: Value) { h.reply(Some(&self.phone), t.wait.as_ref().unwrap().request_key.as_deref().unwrap(), result, Value::Null).unwrap(); }
    fn allow() -> Value { obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "allow" } } }
    /// The user's side of a conversation: (words, project note).
    fn asked(&self, h: &Hub, sid: &str) -> Vec<(String, Value)> {
        h.events_after(sid, 0).iter().filter(|(_, u)| u.get("sessionUpdate").as_str() == Some("user_message_chunk")).map(|(_, u)| (u.at(&["content", "text"]).to_js_string(), u.at(&["_meta", "leash", "project"]).clone())).collect()
    }
    /// The news the coordinator got: [(task ids)]
    fn news(&self, pid: &str) -> Vec<Vec<String>> {
        let sid = self.project(pid).coordinator.session_id.unwrap();
        self.asked(&self.claude, &sid).iter().filter(|(_, n)| n.get("kind").as_str() == Some("events")).map(|(_, n)| n.get("events").items().iter().map(|e| e.get("taskId").to_js_string()).collect()).collect()
    }
    /// The coordinator is through with what it was told. A prompt on its way is neither in its conversation nor makes it
    /// busy until its thread gets to run, but it is in `sending` from the moment the timer is gone until its turn is over.
    fn quiet(&self, pid: &str) {
        let mut same = 0;
        let mut last = usize::MAX;
        for _ in 0..300 {
            rt::sleep_ms(100);
            let (sid, waits) = { let st = self.p.lock(); let p = st.project(pid).unwrap(); (p.coordinator.session_id.clone().unwrap(), p.wake_timer.is_some() || !p.coordinator.sending.is_empty()) };
            let n = self.claude.events_after(&sid, 0).len();
            if waits || self.claude.is_busy(&sid) || n != last { same = 0; last = n; } else { same += 1; }
            if same == 4 { return; }
        }
        panic!("the coordinator does not come to rest: {}", self.wakes(pid));
    }
    /// What is known of the news to the coordinator, for a failure's text.
    fn wakes(&self, pid: &str) -> String {
        let (sid, s) = {
            let st = self.p.lock();
            let p = st.project(pid).unwrap();
            (p.coordinator.session_id.clone().unwrap(), format!("news {:?}, wakes used {}, timer {}, prompts on their way {}", p.news, p.wakes_used, p.wake_timer.is_some(), p.coordinator.sending.len()))
        };
        let events: Vec<String> = self.claude.events_after(&sid, 0).iter().map(|(n, u)| format!("{} {}", n, u.get("sessionUpdate").str_or_empty())).collect();
        format!("{}, busy {}, agent {}\nits conversation: {:?}\nlog: {:?}", s, self.claude.is_busy(&sid), self.claude.agent_state(), events, self.said.lock().unwrap())
    }
    fn kinds(&self, pid: &str, tid: &str) -> Vec<ProjectEntryKind> { self.detail(pid, tid).entries.iter().map(|e| e.kind).collect() }
    fn notices_now(&self) -> Vec<Notice> { self.notices.lock().unwrap().clone() }
    fn notices(&self) -> Vec<Notice> { rt::sleep_ms(40); self.notices_now() }
    fn done(self) { self.p.stop(); self.claude.stop(); self.codex.stop(); let _ = std::fs::remove_dir_all(&self.home); }
}

fn kind_of(e: RpcError) -> CallFailure { e.problem.map(|p| p.kind).unwrap_or_else(|| panic!("no kind: {}", e.message)) }
fn ids(pid: &str, tid: &str) -> Value { obj! { "projectId" => pid, "taskId" => tid } }

#[test]
fn a_goal_opens_the_coordinators_conversation_as_the_users_own_words() {
    let t = setup();
    let r = t.call("create", obj! { "name" => " Game ", "agent" => "claude", "goal" => "Make the menu springy", "context" => "Use Rust." }).unwrap();
    let pid = r.at(&["project", "id"]).to_js_string();
    assert!(r.at(&["project", "coordinator", "sessionId"]).is_null(), "it answers at once");
    assert_eq!((r.at(&["project", "name"]).as_str(), r.at(&["project", "cwd"]).as_str(), r.at(&["project", "context", "revision"]).as_u64()), (Some("Game"), Some(t.home.as_str()), Some(1)));
    let step = t.wait("its answer", || Some(t.project(&pid).coordinator).filter(|c| !c.step.is_empty() && !c.running));
    assert_eq!(step.step, "Sure, editing the file.");
    let sid = step.session_id.unwrap();
    assert_eq!(t.asked(&t.claude, &sid), vec![("Make the menu springy".to_string(), Value::Null)]);
    let place = t.p.place("claude", &sid).unwrap();
    assert!(place.by_user && place.task.is_none() && place.project == "Game");
    assert_eq!(kind_of(t.call("create", obj! { "name" => "x", "agent" => "gone" }).unwrap_err()), CallFailure::UnknownAgent);
    assert_eq!(t.call("create", obj! { "name" => "  ", "agent" => "claude" }).unwrap_err().code, -32602);
    let mut list = arr![obj! { "sessionId" => sid.as_str(), "_leash" => obj! { "agent" => "claude" } }, obj! { "sessionId" => "other", "_leash" => obj! { "agent" => "claude" } }];
    t.p.mark(&mut list);
    assert_eq!(list.idx(0).at(&["_leash", "project"]).to_json(), format!("{{\"id\":\"{}\",\"name\":\"Game\",\"earlier\":false,\"archived\":false}}", pid));
    assert!(list.idx(1).at(&["_leash", "project"]).is_null());
    t.done();
}

#[test]
fn a_task_works_reports_and_its_news_reaches_the_coordinator() {
    let t = setup();
    let pid = t.create(obj! { "context" => "Use Rust." });
    let tid = t.spawn(&pid, "Parser", "Write it. mock: slow plan newdoc commit", Value::object());
    let first = t.task(&pid, &tid);
    assert_eq!((first.status, first.agent.as_str(), first.isolation), (ProjectTaskStatus::Working, "claude", ProjectIsolation::Shared));
    let busy = t.wait("its plan's step", || Some(t.task(&pid, &tid)).filter(|x| x.step == "Write the parser"));
    assert!(busy.running && busy.spans.len() == 1 && busy.spans[0].end.is_none());
    let x = t.until(&pid, &tid, ProjectTaskStatus::ReadyForReview);
    assert_eq!((x.stats.turns, x.stats.commits, x.stats.files, x.stats.adds), (1, 1, 1, 3));
    assert!(x.stats.active_ms >= 900 && x.spans[0].end.is_some() && x.wait.is_none(), "{:?}", x);
    let outs: Vec<_> = x.outputs.iter().map(|o| (o.kind, o.label.as_str(), o.target.as_str())).collect();
    let study = format!("{}/game/STUDY.md", t.home);
    assert_eq!(outs, vec![(ProjectOutputKind::Commit, "Fix it", "1a2b3c4"), (ProjectOutputKind::Doc, "STUDY.md", study.as_str())]);
    assert_eq!(t.kinds(&pid, &tid), vec![ProjectEntryKind::Brief, ProjectEntryKind::Agent]);
    // the apps get the brief alone; the agent got the project's notes and the rules around it
    let sid = x.session_id.unwrap();
    assert_eq!(t.asked(&t.claude, &sid), vec![("Write it. mock: slow plan newdoc commit".to_string(), obj! { "kind" => "brief" })]);
    t.quiet(&pid);
    assert_eq!(t.news(&pid), vec![vec![tid.clone()]], "{}", t.wakes(&pid));
    let p = t.project(&pid);
    assert_eq!((p.wakes.used, p.counts.review), (1, 1));
    assert!(!t.p.place("claude", p.coordinator.session_id.as_deref().unwrap()).unwrap().by_user, "the bridge woke it");
    // Working coordinator gets the news and answers, so no separate Notice::Through fires.
    assert!(t.notices().is_empty(), "{:?}", t.notices());
    // nothing changed: nothing is sent
    let n = t.boards.lock().unwrap().len();
    t.p.show(&mut t.p.lock());
    rt::sleep_ms(60);
    assert_eq!(t.boards.lock().unwrap().len(), n);
    assert_eq!(t.boards.lock().unwrap().last().unwrap().get("op").as_str(), Some("projects"));
    t.done();
}

#[test]
fn a_request_makes_a_task_wait_and_the_answer_puts_it_back_to_work() {
    let t = setup();
    let pid = t.create(Value::object());
    let tid = t.spawn(&pid, "Edit", "mock: edit", Value::object());
    let x = t.waits(&pid, &tid, ProjectWaitReason::Permission);
    assert_eq!((x.status, x.wait.as_ref().unwrap().detail.as_deref()), (ProjectTaskStatus::WaitingOnYou, Some("Edit README.md")));
    assert_eq!(t.p.board().waiting, 1);
    t.answer(&t.claude, &x, T::allow());
    let x = t.until(&pid, &tid, ProjectTaskStatus::ReadyForReview);
    assert_eq!((x.outputs[0].kind, x.outputs[0].label.as_str(), x.outputs[0].adds, x.outputs[0].dels), (ProjectOutputKind::File, "README.md", Some(1), Some(1)));
    let q = t.spawn(&pid, "Ask", "mock: askform slow", Value::object());
    let y = t.waits(&pid, &q, ProjectWaitReason::Question);
    assert_eq!(y.wait.as_ref().unwrap().detail.as_deref(), Some("Which one?"));
    t.answer(&t.claude, &y, obj! { "action" => "decline" });
    t.wait("back at work", || Some(t.task(&pid, &q)).filter(|x| x.status == ProjectTaskStatus::Working));
    t.until(&pid, &q, ProjectTaskStatus::ReadyForReview);
    t.quiet(&pid);
    // neither the coordinator nor a notice hears of a request (the hub's own Attention does)
    assert!(!t.notices().iter().any(|n| matches!(n, Notice::Waiting { .. })));
    assert_eq!(t.news(&pid).concat(), vec![tid, q]);
    t.done();
}

#[test]
fn a_task_the_user_stops_waits_quietly_and_a_reply_puts_it_back_to_work() {
    let t = setup();
    let pid = t.create(Value::object());
    let tid = t.spawn(&pid, "Long", "mock: slow", Value::object());
    t.wait("running", || Some(()).filter(|_| t.task(&pid, &tid).running));
    t.call("taskStop", ids(&pid, &tid)).unwrap();
    t.waits(&pid, &tid, ProjectWaitReason::Stopped);
    t.quiet(&pid);
    assert!(t.news(&pid).is_empty() && t.notices().is_empty());
    assert_eq!(t.call("taskReply", obj! { "projectId" => pid.as_str(), "taskId" => tid.as_str(), "text" => " " }).unwrap_err().code, -32602);
    let r = t.call("taskReply", obj! { "projectId" => pid.as_str(), "taskId" => tid.as_str(), "text" => "Go on" }).unwrap();
    assert_eq!(r.at(&["task", "status"]).as_str(), Some("working"));
    let x = t.until(&pid, &tid, ProjectTaskStatus::ReadyForReview);
    assert_eq!(t.asked(&t.claude, x.session_id.as_deref().unwrap()).last().unwrap(), &("Go on".to_string(), obj! { "kind" => "reply" }));
    use ProjectEntryKind::*;
    assert_eq!(t.kinds(&pid, &tid), vec![Brief, Agent, Status, You, Agent]);
    // stopped before its conversation was there: it starts with its brief when the user goes on
    let early = t.spawn(&pid, "Early", "mock: say brief", Value::object());
    t.call("taskStop", ids(&pid, &early)).unwrap();
    t.waits(&pid, &early, ProjectWaitReason::Stopped);
    t.wait("made", || t.task(&pid, &early).session_id);
    t.call("taskReply", obj! { "projectId" => pid.as_str(), "taskId" => early.as_str(), "text" => "Now" }).unwrap();
    let x = t.until(&pid, &early, ProjectTaskStatus::ReadyForReview);
    assert!(t.asked(&t.claude, x.session_id.as_deref().unwrap())[0].1.get("kind").as_str() == Some("brief"));
    t.done();
}

#[test]
fn a_failed_turn_and_an_agent_that_goes_away_are_told_to_the_coordinator_without_double_notice() {
    let t = setup();
    let pid = t.create(Value::object());
    let tid = t.spawn(&pid, "Fails", "mock: fail-with-usage", Value::object());
    let x = t.waits(&pid, &tid, ProjectWaitReason::Failed);
    assert!(x.wait.unwrap().detail.unwrap().contains("simulated mid-turn failure"));
    t.quiet(&pid);
    assert_eq!(t.news(&pid), vec![vec![tid.clone()]]);
    assert!(t.notices().is_empty(), "working coordinator handles the failure news: {:?}", t.notices());
    let gone = t.spawn(&pid, "Dies", "mock: die", obj! { "agent" => "codex" });
    let x = t.waits(&pid, &gone, ProjectWaitReason::AgentDown);
    assert_eq!(x.agent, "codex");
    t.done();
}

#[test]
fn typing_in_a_tasks_own_conversation_counts_as_a_reply() {
    let t = setup();
    let pid = t.create(Value::object());
    let tid = t.spawn(&pid, "Task", "mock: say one", Value::object());
    let sid = t.until(&pid, &tid, ProjectTaskStatus::ReadyForReview).session_id.unwrap();
    t.quiet(&pid);
    assert_eq!(t.project(&pid).wakes.used, 1);
    let (h, phone, s) = (t.claude.clone(), t.phone.clone(), sid.clone());
    let go = rt::background("prompt", move || h.prompt(Some(&phone), obj! { "sessionId" => s.as_str(), "prompt" => arr![obj! { "type" => "text", "text" => "slow please" }] }));
    t.until(&pid, &tid, ProjectTaskStatus::Working);
    assert_eq!(t.project(&pid).wakes.used, 0);
    go.wait().unwrap();
    t.until(&pid, &tid, ProjectTaskStatus::ReadyForReview);
    let d = t.detail(&pid, &tid);
    assert_eq!(d.entries.iter().find(|e| e.kind == ProjectEntryKind::You).unwrap().text.as_deref(), Some("slow please"));
    assert_eq!(d.task.stats.turns, 2);
    t.done();
}

#[test]
fn a_mark_holds_until_the_next_turn_starts() {
    let t = setup();
    let pid = t.create(Value::object());
    let tid = t.spawn(&pid, "Task", "mock: slow", Value::object());
    t.wait("running", || Some(()).filter(|_| t.task(&pid, &tid).running));
    let mut q = ids(&pid, &tid);
    q.set("status", "done");
    t.call("taskStatus", q.clone()).unwrap();
    t.wait("turn over", || Some(()).filter(|_| t.task(&pid, &tid).stats.turns == 1));
    assert_eq!(t.task(&pid, &tid).status, ProjectTaskStatus::Done);
    q.set("status", "waitingOnYou");
    assert_eq!(t.call("taskStatus", q.clone()).unwrap_err().code, -32602);
    // the coordinator's question to the user
    assert!(t.tool(&pid, "set_task_status", obj! { "task_id" => tid.as_str(), "status" => "waiting_on_you" }).unwrap_err().contains("summary"));
    t.tool(&pid, "set_task_status", obj! { "task_id" => tid.as_str(), "status" => "waiting_on_you", "summary" => "Red or blue?" }).unwrap();
    let x = t.waits(&pid, &tid, ProjectWaitReason::Decision);
    assert_eq!(x.wait.unwrap().detail.as_deref(), Some("Red or blue?"));
    assert!(t.notices().is_empty(), "coordinator answers in the same turn, no separate Waiting notice: {:?}", t.notices());
    t.tool(&pid, "send_to_task", obj! { "task_id" => tid.as_str(), "message" => "Blue. mock: say blue it is" }).unwrap();
    let x = t.until(&pid, &tid, ProjectTaskStatus::ReadyForReview);
    assert_eq!(x.summary.as_deref(), Some("blue it is"));
    t.tool(&pid, "set_task_status", obj! { "task_id" => tid.as_str(), "status" => "done", "summary" => "Blue won." }).unwrap();
    let x = t.task(&pid, &tid);
    assert_eq!((x.status, x.summary.as_deref()), (ProjectTaskStatus::Done, Some("Blue won.")));
    t.done();
}

#[test]
fn a_task_is_through_only_once_its_subagents_are() {
    let t = setup();
    let pid = t.create(Value::object());
    let tid = t.spawn(&pid, "Team", "mock: delegate bgend", Value::object());
    let x = t.waits(&pid, &tid, ProjectWaitReason::Permission);
    t.answer(&t.claude, &x, T::allow());
    let x = t.wait("through", || {
        let x = t.task(&pid, &tid);
        assert!(x.status != ProjectTaskStatus::ReadyForReview || !x.running, "ready while it runs");
        Some(x).filter(|x| x.status == ProjectTaskStatus::ReadyForReview)
    });
    assert_eq!(x.stats.turns, 1);
    t.done();
}

#[test]
fn news_comes_in_batches_after_the_coordinators_turn_and_waits_at_the_limit() {
    let t = setup();
    let pid = t.create(Value::object());
    // together: one prompt
    let mut two = vec![t.spawn(&pid, "A", "mock: say a", Value::object()), t.spawn(&pid, "B", "mock: say b", Value::object())];
    for x in &two { t.until(&pid, x, ProjectTaskStatus::ReadyForReview); }
    t.quiet(&pid);
    let mut got = t.news(&pid).concat();
    got.sort(); two.sort();
    assert_eq!(got, two);
    let before = t.news(&pid).len();
    assert!(before <= 2);
    // in its turn: held until that is over
    let sid = t.project(&pid).coordinator.session_id.unwrap();
    let (h, phone, s) = (t.claude.clone(), t.phone.clone(), sid.clone());
    let go = rt::background("prompt", move || h.prompt(Some(&phone), obj! { "sessionId" => s.as_str(), "prompt" => arr![obj! { "type" => "text", "text" => "slow" }] }));
    t.wait("its turn", || Some(()).filter(|_| t.project(&pid).coordinator.running));
    assert_eq!(t.project(&pid).wakes.used, 0, "the user stepped in");
    let c = t.spawn(&pid, "C", "mock: say c", Value::object());
    t.until(&pid, &c, ProjectTaskStatus::ReadyForReview);
    rt::sleep_ms(200);
    assert_eq!(t.news(&pid).len(), before);
    go.wait().unwrap();
    t.wait("news after the turn", || Some(()).filter(|_| t.news(&pid).len() == before + 1));
    t.quiet(&pid);
    // too many in a row: held, until the user says so
    t.p.lock().project_mut(&pid).unwrap().wakes_used = WAKE_LIMIT;
    let d = t.spawn(&pid, "D", "mock: say d", Value::object());
    t.until(&pid, &d, ProjectTaskStatus::ReadyForReview);
    t.wait("held", || Some(()).filter(|_| t.project(&pid).wakes.held));
    assert_eq!(t.news(&pid).len(), before + 1);
    t.call("resume", obj! { "projectId" => pid.as_str() }).unwrap();
    t.wait("let through", || Some(()).filter(|_| t.news(&pid).len() == before + 2));
    assert!(!t.project(&pid).wakes.held);
    // switched off
    t.quiet(&pid);
    t.call("update", obj! { "projectId" => pid.as_str(), "wakes" => false, "name" => "Other" }).unwrap();
    let e = t.spawn(&pid, "E", "mock: say e", Value::object());
    t.until(&pid, &e, ProjectTaskStatus::ReadyForReview);
    t.quiet(&pid);
    assert_eq!(t.news(&pid).len(), before + 2);
    assert_eq!(t.project(&pid).name, "Other");
    t.done();
}

#[test]
fn what_the_user_wrote_in_the_notes_is_not_overwritten() {
    let t = setup();
    let pid = t.create(Value::object());
    assert!(t.tool(&pid, "read_context", Value::object()).unwrap().contains("Revision 0"));
    t.tool(&pid, "update_context", obj! { "markdown" => "# Goals\nA menu", "revision" => 0 }).unwrap();
    let set = |rev: u64, text: &str| t.call("contextSet", obj! { "projectId" => pid.as_str(), "markdown" => text, "revision" => rev });
    assert_eq!(kind_of(set(0, "mine").unwrap_err()), CallFailure::ContextChanged);
    let r = set(1, "# Goals\nA springy menu").unwrap();
    assert_eq!((r.at(&["info", "revision"]).as_u64(), r.at(&["info", "by"]).as_str()), (Some(2), Some("you")));
    let e = t.tool(&pid, "update_context", obj! { "markdown" => "x", "revision" => 1 }).unwrap_err();
    assert!(e.contains("A springy menu") && e.contains("Revision 2"), "{}", e);
    t.tool(&pid, "update_context", obj! { "markdown" => "both", "revision" => 2 }).unwrap();
    let r = t.call("context", obj! { "projectId" => pid.as_str() }).unwrap();
    assert_eq!((r.get("markdown").as_str(), r.at(&["info", "by"]).as_str()), (Some("both"), Some("coordinator")));
    assert_eq!(std::fs::read_to_string(format!("{}/.leash/projects/{}/context.md", t.home, pid)).unwrap(), "both");
    t.done();
}

#[test]
fn after_a_restart_what_was_under_way_is_stopped_and_the_rest_is_as_it_was() {
    let mut t = setup();
    let pid = t.create(obj! { "context" => "Use Rust.", "goal" => "hello" });
    let old = t.spawn(&pid, "Old", "mock: say old", Value::object());
    t.until(&pid, &old, ProjectTaskStatus::ReadyForReview);
    t.quiet(&pid);
    let cut = t.spawn(&pid, "Cut", "mock: edit", Value::object());
    t.waits(&pid, &cut, ProjectWaitReason::Permission);
    let key = |t: &T| t.p.lock().key.clone();
    let was = (key(&t), t.project(&pid).coordinator.session_id, t.news(&pid).len());
    t.p.stop();
    t.p = Projects::new(ProjectsOptions::new(vec![]));   // the old one is gone before the new one reads
    t.p = t.open_projects();
    assert_eq!((key(&t), t.project(&pid).coordinator.session_id), (was.0, was.1));
    let x = t.task(&pid, &cut);
    assert_eq!((x.status, x.wait.unwrap().reason), (ProjectTaskStatus::WaitingOnYou, ProjectWaitReason::Stopped));
    assert!(x.spans[0].end.is_some());
    assert_eq!(t.task(&pid, &old).status, ProjectTaskStatus::ReadyForReview);
    assert_eq!(t.call("context", obj! { "projectId" => pid.as_str() }).unwrap().get("markdown").as_str(), Some("Use Rust."));
    t.wait("news of it", || Some(()).filter(|_| t.news(&pid).len() == was.2 + 1));
    assert_eq!(t.news(&pid).last().unwrap(), &vec![cut]);
    t.done();
}

#[test]
fn a_task_goes_to_another_agent_with_a_note() {
    let t = setup();
    let pid = t.create(Value::object());
    let tid = t.spawn(&pid, "Move", "mock: say half of it", Value::object());
    let before = t.until(&pid, &tid, ProjectTaskStatus::ReadyForReview);
    t.quiet(&pid);
    let mut q = ids(&pid, &tid);
    q.set("to", "claude");
    assert_eq!(kind_of(t.call("taskHandoff", q.clone()).unwrap_err()), CallFailure::AlreadyHolds);
    q.set("to", "codex");
    q.set("question", "Finish it");
    let r = t.call("taskHandoff", q.clone()).unwrap();
    assert_eq!((r.at(&["task", "handoff", "to"]).as_str(), r.at(&["task", "status"]).as_str()), (Some("codex"), Some("working")));
    assert_eq!(kind_of(t.call("taskHandoff", q.clone()).unwrap_err()), CallFailure::TaskBusy);
    let x = t.wait("handed on", || Some(t.task(&pid, &tid)).filter(|x| x.agent == "codex" && x.status == ProjectTaskStatus::ReadyForReview));
    assert_eq!((x.earlier.len(), x.earlier[0].session_id.as_str(), x.handoff.is_none()), (1, before.session_id.as_deref().unwrap(), true));
    use ProjectEntryKind::*;
    assert_eq!(t.kinds(&pid, &tid), vec![Brief, Agent, Handoff, Agent], "the note is no answer of its own");
    let got = t.asked(&t.codex, x.session_id.as_deref().unwrap());
    assert_eq!((got.len(), got[0].1.get("kind").as_str(), got[0].0.as_str()), (1, Some("handoff"), "Sure, editing the file."));
    let place = t.p.place("claude", before.session_id.as_deref().unwrap()).unwrap();
    assert_eq!(place.task.unwrap().0, tid);
    // stopped while the note is written: it stays
    q.set("to", "claude");
    q.set("question", "mock: slow");
    t.call("taskHandoff", q).unwrap();
    t.wait("the note", || Some(()).filter(|_| t.task(&pid, &tid).running));
    t.call("taskStop", ids(&pid, &tid)).unwrap();
    let x = t.waits(&pid, &tid, ProjectWaitReason::Stopped);
    assert_eq!((x.agent.as_str(), x.handoff.is_none()), ("codex", true));
    t.wait("its turn stopped", || Some(()).filter(|_| !t.task(&pid, &tid).running));
    rt::sleep_ms(100);
    assert_eq!(t.kinds(&pid, &tid).iter().filter(|k| **k == Status).count(), 1);
    assert_eq!(t.task(&pid, &tid).agent, "codex");
    t.done();
}

#[test]
fn an_agent_that_is_down_is_not_asked_for_a_note() {
    let t = setup();
    let pid = t.create(Value::object());
    let tid = t.spawn(&pid, "Rescue", "Save it. mock: say saved half", obj! { "agent" => "codex" });
    t.until(&pid, &tid, ProjectTaskStatus::ReadyForReview);
    t.codex.stop();
    t.wait("down", || Some(()).filter(|_| t.codex.agent_state() != "ready"));
    let mut q = ids(&pid, &tid);
    q.set("to", "claude");
    t.call("taskHandoff", q).unwrap();
    let x = t.wait("rescued", || Some(t.task(&pid, &tid)).filter(|x| x.agent == "claude" && x.status == ProjectTaskStatus::ReadyForReview));
    assert_eq!(x.earlier[0].agent, "codex");
    t.done();
}

fn git(dir: &str, args: &[&str]) -> String {
    let o = Command::new("git").args(["-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "core.autocrlf=false"]).args(args).current_dir(dir).output().unwrap();
    assert!(o.status.success(), "git {:?}: {}{}", args, String::from_utf8_lossy(&o.stdout), String::from_utf8_lossy(&o.stderr));
    String::from_utf8_lossy(&o.stdout).trim().to_string()
}
fn put(dir: &str, name: &str, text: &str) { std::fs::write(format!("{}/{}", dir, name), text).unwrap(); }
fn read(dir: &str, name: &str) -> String { std::fs::read_to_string(format!("{}/{}", dir, name)).unwrap().replace("\r\n", "\n") }

#[test]
fn a_worktree_is_made_merged_and_refused_where_work_would_be_lost() {
    let t = setup();
    let pid = t.create(Value::object());
    let repo = format!("{}/game", t.home);
    // no repository yet: it says so, and the task works in the folder
    let said = t.tool(&pid, "spawn_task", obj! { "title" => "No git", "prompt" => "mock: say x", "isolation" => "worktree" }).unwrap();
    assert!(said.contains("not a git repository"), "{}", said);
    git(&repo, &["init", "-q", "-b", "main"]);
    git(&repo, &["config", "user.name", "t"]); git(&repo, &["config", "user.email", "t@example.invalid"]); git(&repo, &["config", "core.autocrlf", "false"]);
    put(&repo, "a.txt", "one\n");
    git(&repo, &["add", "."]); git(&repo, &["commit", "-q", "-m", "start"]);
    put(&repo, "mine.txt", "not committed\n");
    let act = |tid: &str, action: &str, force: bool| { let mut q = ids(&pid, tid); q.set("action", action); if force { q.set("force", true); } t.call("taskWorktree", q) };
    let make = |title: &str, prompt: &str| {
        let tid = t.spawn(&pid, title, prompt, obj! { "isolation" => "worktree" });
        let w = t.task(&pid, &tid).worktree.unwrap();
        (tid, w)
    };
    let (a, w) = make("Add b", "mock: slow");
    assert_eq!((w.branch.as_str(), w.base.as_str(), w.state), ("leash/add-b", "main", ProjectWorktreeState::Active));
    assert!(w.path.replace('\\', "/").ends_with(&format!(".leash/worktrees/{}/{}", pid, a)), "{}", w.path);
    assert_eq!(kind_of(act(&a, "merge", false).unwrap_err()), CallFailure::TaskBusy);
    t.until(&pid, &a, ProjectTaskStatus::ReadyForReview);
    put(&w.path, "b.txt", "two\n");
    assert_eq!(kind_of(act(&a, "merge", false).unwrap_err()), CallFailure::WorktreeUnmerged);
    git(&w.path, &["add", "."]); git(&w.path, &["commit", "-q", "-m", "Add b"]);
    assert_eq!(kind_of(act(&a, "remove", false).unwrap_err()), CallFailure::WorktreeUnmerged);
    // its next turn's end finds the commit
    t.tool(&pid, "send_to_task", obj! { "task_id" => a.as_str(), "message" => "mock: say done" }).unwrap();
    let x = t.wait("its commit", || Some(t.task(&pid, &a)).filter(|x| x.worktree.as_ref().is_some_and(|w| w.ahead == 1 && !w.dirty)));
    assert!(x.outputs.iter().any(|o| o.kind == ProjectOutputKind::Commit && o.label == "Add b") && x.outputs.iter().any(|o| o.kind == ProjectOutputKind::Branch && o.target == "leash/add-b"), "{:?}", x.outputs);
    t.until(&pid, &a, ProjectTaskStatus::ReadyForReview);
    // a second one that will be in the way of the first
    let (b, w2) = make("Clash", "mock: say x");
    t.until(&pid, &b, ProjectTaskStatus::ReadyForReview);
    put(&w2.path, "b.txt", "other\n");
    git(&w2.path, &["add", "."]); git(&w2.path, &["commit", "-q", "-m", "Clash"]);
    let r = act(&a, "merge", false).unwrap();
    assert_eq!(r.at(&["task", "worktree", "state"]).as_str(), Some("merged"));
    assert_eq!((read(&repo, "b.txt").as_str(), read(&repo, "mine.txt").as_str()), ("two\n", "not committed\n"));
    assert!(!std::path::Path::new(&w.path).exists() && !git(&repo, &["branch"]).contains("add-b"));
    let head = git(&repo, &["rev-parse", "HEAD"]);
    assert_eq!(kind_of(act(&b, "merge", false).unwrap_err()), CallFailure::MergeConflict);
    assert_eq!((git(&repo, &["rev-parse", "HEAD"]), read(&repo, "b.txt").as_str(), git(&repo, &["status", "--porcelain"])), (head, "two\n", "?? mine.txt".to_string()));
    assert_eq!(act(&b, "remove", true).unwrap().at(&["task", "worktree", "state"]).as_str(), Some("removed"));
    assert!(!std::path::Path::new(&w2.path).exists());
    assert_eq!(act(&b, "remove", false).unwrap_err().code, -32602);
    // the merged one goes on in the project's folder, in a conversation of its own
    let was = t.task(&pid, &a).session_id.unwrap();
    t.call("taskReply", obj! { "projectId" => pid.as_str(), "taskId" => a.as_str(), "text" => "One more thing" }).unwrap();
    let x = t.wait("new conversation", || Some(t.task(&pid, &a)).filter(|x| x.status == ProjectTaskStatus::ReadyForReview && x.session_id.as_deref().is_some_and(|s| s != was)));
    assert_eq!((x.isolation, x.earlier.last().unwrap().session_id.as_str()), (ProjectIsolation::Shared, was.as_str()));
    t.done();
}

#[test]
fn a_fresh_coordinator_is_briefed_and_a_busy_one_is_not_replaced() {
    let t = setup();
    let pid = t.create(obj! { "context" => "Use Rust. mock: usage 80 100" });
    let tid = t.spawn(&pid, "Open one", "mock: say x", Value::object());
    t.until(&pid, &tid, ProjectTaskStatus::ReadyForReview);
    t.quiet(&pid);
    let old = t.project(&pid).coordinator.session_id.unwrap();
    let (h, phone, s) = (t.claude.clone(), t.phone.clone(), old.clone());
    let go = rt::background("prompt", move || h.prompt(Some(&phone), obj! { "sessionId" => s.as_str(), "prompt" => arr![obj! { "type" => "text", "text" => "slow" }] }));
    t.wait("its turn", || Some(()).filter(|_| t.project(&pid).coordinator.running));
    let q = obj! { "projectId" => pid.as_str() };
    assert_eq!(kind_of(t.call("coordinatorReset", q.clone()).unwrap_err()), CallFailure::TaskBusy);
    go.wait().unwrap();
    t.quiet(&pid);
    let r = t.call("coordinatorReset", q).unwrap();
    let new = r.at(&["project", "coordinator", "sessionId"]).to_js_string();
    assert_ne!(new, old);
    let c = t.wait("its recap", || Some(t.project(&pid).coordinator).filter(|c| !c.step.is_empty() && !c.running));
    assert_eq!((c.earlier.len(), c.earlier[0].session_id.as_str()), (1, old.as_str()));
    assert_eq!((c.context_used, c.context_size, c.crowded), (Some(80), Some(100), true), "the notes in its briefing carry the mock's usage");
    let got = t.asked(&t.claude, &new);
    assert_eq!((got[0].1.get("kind").as_str(), got[0].0.as_str()), (Some("start"), "Game\n- Open one"));
    // the old one has no say any more
    assert!(t.p.tool_call("claude", &old, "list_tasks", &Value::object()).get("isError").truthy());
    assert!(t.p.tool_call("claude", "stranger", "list_tasks", &Value::object()).get("isError").truthy());
    t.done();
}

#[test]
fn only_so_many_tasks_work_at_once_and_an_unknown_agent_or_task_is_said() {
    let t = setup();
    let pid = t.create(Value::object());
    for i in 0..MAX_WORKING { t.spawn(&pid, &format!("T{}", i), "mock: edit", Value::object()); }
    let e = t.tool(&pid, "spawn_task", obj! { "title" => "one more", "prompt" => "x" }).unwrap_err();
    assert!(e.contains("8 tasks are at work"), "{}", e);
    assert!(t.tool(&pid, "spawn_task", obj! { "title" => "x" }).unwrap_err().contains("prompt is required"));
    assert!(t.tool(&pid, "read_task", obj! { "task_id" => "nope" }).unwrap_err().contains("No task nope"));
    let list = t.tool(&pid, "list_tasks", Value::object()).unwrap();
    assert_eq!(list.lines().count(), MAX_WORKING, "{}", list);
    // archived: everything stops, and nothing is left to do but look and restore
    let first = t.project(&pid).tasks[0].id.clone();
    let b = t.call("archive", obj! { "projectId" => pid.as_str() }).unwrap();
    assert_eq!((b.at(&["board", "projects"]).items().len(), b.at(&["board", "archived"]).idx(0).get("id").as_str()), (0, Some(pid.as_str())));
    assert_eq!(kind_of(t.call("taskReply", obj! { "projectId" => pid.as_str(), "taskId" => first.as_str(), "text" => "x" }).unwrap_err()), CallFailure::ProjectArchived);
    t.wait("all stopped", || Some(()).filter(|_| t.p.lock().project(&pid).unwrap().tasks.iter().all(|x| !x.under_way())));
    assert_eq!(t.task(&pid, &first).id, first);
    t.call("restore", obj! { "projectId" => pid.as_str() }).unwrap();
    assert_eq!(t.project(&pid).tasks.len(), MAX_WORKING);
    assert!(t.tool(&pid, "spawn_task", obj! { "title" => "x", "prompt" => "y", "agent" => "gpt" }).unwrap_err().contains("No agent"));
    assert_eq!(kind_of(t.call("task", ids("nope", "x")).unwrap_err()), CallFailure::NoProject);
    assert_eq!(kind_of(t.call("task", ids(&pid, "nope")).unwrap_err()), CallFailure::NoTask);
    t.done();
}

#[test]
fn archiving_leaves_all_conversations_of_the_project() {
    let left = Arc::new(crate::ext::tests::Left { texts: ["", ""], heard: Mutex::default(), heirs: Mutex::default() });
    let proj_ext = Arc::new(ProjectExtension::new());
    let host = ExtensionHost::new(HostOptions {
        extensions: vec![proj_ext.clone(), left.clone()],
        state_dir: None,
        version: "test".into(),
        log: Arc::new(|_| {}),
        relay_command: vec![node(), here("tests/fixtures/mcp-relay.mjs")],
    });
    let t = setup_with(|_, o| o.extensions = Some(host.clone()), false);
    proj_ext.set_projects(&t.p);
    let (pid, other) = (t.create(Value::object()), t.create(Value::object()));
    let tid = t.spawn(&pid, "Parser", "mock: say done", Value::object());
    let task = t.until(&pid, &tid, ProjectTaskStatus::ReadyForReview).session_id.unwrap();
    let coordinator = t.project(&pid).coordinator.session_id.unwrap();
    t.call("archive", obj! { "projectId" => pid.as_str() }).unwrap();
    let mut heard = left.heard();
    heard.sort();
    let mut all = vec![(task, None), (coordinator, None)];
    all.sort();
    assert_eq!(heard, all, "and not those of {}", other);
    t.done();
    host.close();
}

#[test]
fn a_report_has_the_coordinators_words_and_the_bridges_numbers() {
    let t = setup();
    let pid = t.create(Value::object());
    let tid = t.spawn(&pid, "Parser", "mock: commit newdoc", Value::object());
    t.until(&pid, &tid, ProjectTaskStatus::ReadyForReview);
    assert!(t.tool(&pid, "record_output", obj! { "task_id" => tid.as_str(), "kind" => "check", "label" => "Tests", "target" => "cargo test" }).unwrap_err().contains("passed"));
    t.tool(&pid, "record_output", obj! { "task_id" => tid.as_str(), "kind" => "check", "label" => "Tests", "target" => "cargo test", "passed" => true }).unwrap();
    t.tool(&pid, "publish_report", obj! { "title" => "Milestone", "headline" => "The parser works.", "body" => "# Parser\nIt parses.", "metrics" => arr![obj! { "label" => "Speed", "value" => "2x", "tone" => "good" }, obj! { "label" => "Bugs", "value" => 0 }] }).unwrap();
    let head = t.project(&pid).reports[0].clone();
    assert_eq!((head.title.as_str(), head.headline.as_str()), ("Milestone", "The parser works."));
    let r: ProjectReport = from_value(&t.call("report", obj! { "projectId" => pid.as_str(), "reportId" => head.id.as_str() }).unwrap()).unwrap();
    assert_eq!((r.metrics.len(), r.metrics[0].tone, r.metrics[1].value.as_str(), r.counts.review, r.stats.commits, r.stats.checks_passed), (2, ProjectTone::Good, "0", 1, 1, 1));
    assert_eq!((r.lanes.len(), r.lanes[0].spans.len(), r.outputs[0].label.as_str()), (1, 1, "Tests"));
    assert_eq!(kind_of(t.call("report", obj! { "projectId" => pid.as_str(), "reportId" => "../x" }).unwrap_err()), CallFailure::NoReport);
    let d = t.tool(&pid, "read_task", obj! { "task_id" => tid.as_str() }).unwrap();
    assert!(d.contains("cargo test (passed)") || d.contains("[cargo test] (passed)"), "{}", d);
    t.done();
}

#[test]
fn the_coordinator_has_its_tools_and_its_tasks_do_not() {
    let t = setup_with(|_, o| { for (k, v) in [("MOCK_SYSPROMPT", "1"), ("MOCK_MCP_PERMISSION", "claude")] { o.agent_env.insert(k.to_string(), v.to_string()); } }, true);
    let pid = t.create(Value::object());
    let sid = t.project(&pid).coordinator.session_id.unwrap();
    // the mock calls the tool as a model would, and asks first: the bridge answers that itself
    t.claude.prompt(Some(&t.phone), obj! { "sessionId" => sid.as_str(), "prompt" => arr![obj! { "type" => "text", "text" => "ext: project spawn_task {\"title\":\"From the model\",\"prompt\":\"mock: say hi\"}" }] }).unwrap();
    let task = t.wait("its task", || t.project(&pid).tasks.first().cloned());
    assert_eq!((task.title.as_str(), task.agent.as_str()), ("From the model", "claude"), "its own kind of agent, unless told otherwise");
    assert!(t.claude.pending_of(&sid).is_empty());
    let ran = |sid: &str| t.claude.events_after(sid, 0).iter().rev().find_map(|(_, u)| Some(u.at(&["_meta", "mockExt"]).clone()).filter(|x| x.truthy()));
    let e = ran(&sid).unwrap();
    assert!(e.get("systemPrompt").to_json().contains("coordinator of the project \\\"Game\\\""), "{}", e.get("systemPrompt").to_json());
    let sid2 = t.until(&pid, &task.id, ProjectTaskStatus::ReadyForReview).session_id.unwrap();
    t.claude.prompt(Some(&t.phone), obj! { "sessionId" => sid2.as_str(), "prompt" => arr![obj! { "type" => "text", "text" => "ext: project list_tasks {}" }] }).unwrap();
    assert!(!ran(&sid2).unwrap().get("servers").to_json().contains("\"project\""));
    let defs = t.p.tool_defs(&pid);
    assert_eq!(defs.iter().map(|d| d.get("name").to_js_string()).collect::<Vec<_>>(), TOOLS);
    assert!(defs[0].at(&["inputSchema", "properties", "agent", "description"]).str_or_empty().contains("only when the user asked"));
    t.done();
}

#[test]
fn briefs_are_for_specialists_in_english_and_the_user_hears_their_own_language() {
    let mut p = stub_project("p", "claude", "/p", vec![]);
    p.notes = "Notes.".into();
    let s = words::instructions(&p, "Claude Code", &p.notes, Some(1));
    for rule in ["The user often dictates", "the established term", "conditions one can check", "mark what you assumed", "always in the user's language", "do not force a translation", "Between agents the language is English", "never forced into English"] {
        assert!(s.contains(rule), "{}: {}", rule, s);
    }
    assert!(s.ends_with("Notes.\n---"), "{}", s);
    let s = words::preamble(&p, &stub_task("t", "claude", "/p"));
    assert!(s.contains("Write it in English") && s.contains("use the user's language") && s.ends_with("The task, \"t\", follows."), "{}", s);
}

#[test]
fn a_reloaded_conversation_shows_the_words_alone_again() {
    let t = setup();
    let pid = t.create(Value::object());
    let tid = t.spawn(&pid, "Parser", "Write it.\nmock: say fine", Value::object());
    let sid = t.until(&pid, &tid, ProjectTaskStatus::ReadyForReview).session_id.unwrap();
    let before = t.asked(&t.claude, &sid);
    // the agent replays the prompt as it got it, wrapper and all
    t.claude.handle_call(Some(&t.phone), "session/load", obj! { "sessionId" => sid.as_str(), "cwd" => format!("{}/game", t.home) }).unwrap();
    let after = t.asked(&t.claude, &sid);
    assert_eq!(after.last().unwrap(), before.last().unwrap());
    assert!(!t.claude.events_after(&sid, 0).iter().any(|(_, u)| u.get("sessionUpdate").as_str() == Some("user_message_chunk") && u.to_json().contains("leash-project")));
    t.done();
}

#[test]
fn a_notice_holds_until_the_user_acts_or_a_device_alerted() {
    let t = setup();
    let pid = t.create(Value::object());
    // Fallback mode (wakes off): waiting and round-through notices fire directly.
    t.call("update", obj! { "projectId" => pid.as_str(), "wakes" => false }).unwrap();
    let tid = t.spawn(&pid, "Fails", "mock: fail-with-usage", Value::object());
    let x = t.waits(&pid, &tid, ProjectWaitReason::Failed);
    let n = t.wait("notice", || t.notices_now().first().cloned());
    assert!(t.p.still(&n));
    t.claude.handle_call(Some(&t.phone), "bridge/noticed", obj! { "sessionId" => x.session_id.as_deref().unwrap(), "turnEnd" => true }).unwrap();
    assert!(!t.p.still(&n));
    t.tool(&pid, "send_to_task", obj! { "task_id" => tid.as_str(), "message" => "again" }).unwrap();
    t.until(&pid, &tid, ProjectTaskStatus::ReadyForReview);
    assert!(!t.p.still(&n));
    let n = t.wait("round", || t.notices_now().get(1).cloned());
    assert!(matches!(n, Notice::Through { .. }) && t.p.still(&n));
    t.done();
}

#[test]
fn an_undo_that_needed_a_new_conversation_moves_the_task_and_the_coordinator_there() {
    let t = setup();
    let pid = t.create(Value::object());
    let tid = t.spawn(&pid, "Parser", "mock: say fine", Value::object());
    let was = t.until(&pid, &tid, ProjectTaskStatus::ReadyForReview).session_id.unwrap();
    let new = |cwd: &str| t.claude.handle_call(Some(&t.phone), "session/new", obj! { "cwd" => cwd }).unwrap().get("sessionId").to_js_string();
    let to = new(&t.home);
    t.p.on_event(&t.claude, &HubEvent::Forked { from: was.clone(), to: to.clone(), undo: false });
    assert_eq!(t.task(&pid, &tid).session_id.as_deref(), Some(was.as_str()), "a fork of the user's own is no part of the task");
    t.p.on_event(&t.claude, &HubEvent::Forked { from: was.clone(), to: to.clone(), undo: true });
    let x = t.task(&pid, &tid);
    assert_eq!((x.session_id.as_deref(), x.earlier.last().unwrap().session_id.as_str()), (Some(to.as_str()), was.as_str()));
    t.quiet(&pid);
    let old = t.project(&pid).coordinator.session_id.unwrap();
    let to = new(&t.home);
    t.p.on_event(&t.claude, &HubEvent::Forked { from: old.clone(), to: to.clone(), undo: true });
    let c = t.project(&pid).coordinator;
    assert_eq!((c.session_id.as_deref(), c.earlier[0].session_id.as_str()), (Some(to.as_str()), old.as_str()));
    t.done();
}

/// The raw prompt texts that reached the mock agent on each finished turn of `sid`.
fn mock_prompts(h: &Hub, sid: &str) -> Vec<String> {
    h.events_after(sid, 0).iter()
        .filter(|(_, u)| u.get("sessionUpdate").as_str() == Some("session_info_update"))
        .filter_map(|(_, u)| u.at(&["_meta", "mockPrompt"]).as_str().map(String::from))
        .collect()
}

#[test]
fn coordinator_system_prompt_stays_fixed_across_note_edits_reloads_restarts_and_legacy_upgrade() {
    let mut t = setup_with(|_, o| {
        for (k, v) in [("MOCK_SYSPROMPT", "1"), ("MOCK_SYSPROMPT_STRICT", "1"), ("MOCK_MCP_PERMISSION", "claude")] {
            o.agent_env.insert(k.to_string(), v.to_string());
        }
    }, true);
    let pid = t.create(obj! { "context" => "Alpha notes v1." });
    let sid = t.project(&pid).coordinator.session_id.unwrap();
    let cwd = format!("{}/game", t.home);

    let last_ext = |h: &Hub, sid: &str| {
        h.events_after(sid, 0).iter().rev()
            .find_map(|(_, u)| Some(u.at(&["_meta", "mockExt"]).clone()).filter(|x| x.truthy()))
            .expect("mockExt")
    };

    t.claude.prompt(Some(&t.phone), obj! { "sessionId" => sid.as_str(), "prompt" => arr![obj! { "type" => "text", "text" => "mock: ext: project list_tasks {}" }] }).unwrap();
    let sp1 = last_ext(&t.claude, &sid).get("systemPrompt").clone();
    let sp1_text = sp1.at(&["content"]).idx(0).get("text").to_js_string();
    assert!(sp1_text.contains("Alpha notes v1."), "{}", sp1_text);
    assert!(sp1_text.contains("as of this conversation's start") && sp1_text.contains("replaces these"), "{}", sp1_text);

    // User changes the notes; reloading the coordinator (under Codex-like strict systemPrompt checking) must keep sp1.
    t.call("contextSet", obj! { "projectId" => pid.as_str(), "markdown" => "Beta notes v2.", "revision" => 1 }).unwrap();
    t.claude.lock().sessions.get_mut(&sid).unwrap().loaded = false;
    t.claude.handle_call(Some(&t.phone), "session/load", obj! { "sessionId" => sid.as_str(), "cwd" => cwd.as_str() }).unwrap();
    t.claude.prompt(Some(&t.phone), obj! { "sessionId" => sid.as_str(), "prompt" => arr![obj! { "type" => "text", "text" => "mock: ext: project list_tasks {}" }] }).unwrap();
    let ext_after = last_ext(&t.claude, &sid);
    assert_eq!(ext_after.get("loads").as_u64(), Some(1), "session/load must have actually hit the agent");
    assert_eq!(ext_after.get("loadSystemPrompt"), &sp1, "systemPrompt must stay identical after note edits");

    // Restart from disk (both Projects and ExtensionHost re-read from ~/.leash).
    t.p.stop();
    t.p = Projects::new(ProjectsOptions::new(vec![]));
    t.p = t.open_projects();
    let ext2 = Arc::new(ProjectExtension::new());
    ext2.set_projects(&t.p);
    let host2 = ExtensionHost::new(HostOptions {
        extensions: vec![ext2],
        state_dir: Some(format!("{}/.leash", t.home)),
        version: "test".into(),
        log: Arc::new(|_| {}),
        relay_command: vec![node(), here("tests/fixtures/mcp-relay.mjs")],
    });
    let decl = crate::hub::ExtensionsApi::declarations(host2.as_ref(), obj! {
        "hubId" => "claude", "agentLabel" => "Claude Code", "cwd" => cwd.as_str(), "transport" => "stdio", "instructionsInMcp" => false, "sessionId" => sid.as_str()
    }).unwrap();
    assert_eq!(decl.get("prompts").idx(0).as_str(), Some(sp1_text.as_str()), "restarted bridge keeps identical system prompt");
    host2.close();

    // Legacy conversation (created before this change: no prompt_notes in projects.json, no notes in extensions.json):
    // uses the notes at its next load, and keeps those frozen on every load after (including across restart).
    t.p.stop();
    let pfile = format!("{}/.leash/projects.json", t.home);
    let mut pj = crate::json::parse(&std::fs::read_to_string(&pfile).unwrap()).unwrap();
    let coord = pj.get_mut("projects").unwrap().as_array_mut().unwrap()[0].get_mut("coordinator").unwrap();
    coord.remove("promptNotes");
    coord.remove("promptNotesRevision");
    coord.remove("seenNotesRevision");
    std::fs::write(&pfile, pj.to_json()).unwrap();
    let efile = format!("{}/.leash/extensions.json", t.home);
    let mut ej = crate::json::parse(&std::fs::read_to_string(&efile).unwrap()).unwrap();
    ej.get_mut("hubs").unwrap().get_mut("claude").unwrap().get_mut(&sid).unwrap().set("project", obj! { "project" => pid.as_str() });
    std::fs::write(&efile, ej.to_json_pretty()).unwrap();

    t.p = Projects::new(ProjectsOptions::new(vec![]));
    t.p = t.open_projects();
    let ext3 = Arc::new(ProjectExtension::new());
    ext3.set_projects(&t.p);
    let host3 = ExtensionHost::new(HostOptions {
        extensions: vec![ext3],
        state_dir: Some(format!("{}/.leash", t.home)),
        version: "test".into(),
        log: Arc::new(|_| {}),
        relay_command: vec![node(), here("tests/fixtures/mcp-relay.mjs")],
    });
    let decl_legacy_1 = crate::hub::ExtensionsApi::declarations(host3.as_ref(), obj! {
        "hubId" => "claude", "agentLabel" => "Claude Code", "cwd" => cwd.as_str(), "transport" => "stdio", "instructionsInMcp" => false, "sessionId" => sid.as_str()
    }).unwrap();
    let frozen_legacy = decl_legacy_1.get("prompts").idx(0).to_js_string();
    assert!(frozen_legacy.contains("Beta notes v2."), "legacy session uses notes at next load: {}", frozen_legacy);

    // Change notes again; legacy session must keep the notes from that load, also after another restart.
    t.call("contextSet", obj! { "projectId" => pid.as_str(), "markdown" => "Gamma notes v3.", "revision" => 2 }).unwrap();
    let decl_legacy_2 = crate::hub::ExtensionsApi::declarations(host3.as_ref(), obj! {
        "hubId" => "claude", "agentLabel" => "Claude Code", "cwd" => cwd.as_str(), "transport" => "stdio", "instructionsInMcp" => false, "sessionId" => sid.as_str()
    }).unwrap();
    assert_eq!(decl_legacy_2.get("prompts").idx(0).as_str(), Some(frozen_legacy.as_str()));
    host3.close();

    t.p.stop();
    t.p = Projects::new(ProjectsOptions::new(vec![]));
    t.p = t.open_projects();
    let ext4 = Arc::new(ProjectExtension::new());
    ext4.set_projects(&t.p);
    let host4 = ExtensionHost::new(HostOptions {
        extensions: vec![ext4],
        state_dir: Some(format!("{}/.leash", t.home)),
        version: "test".into(),
        log: Arc::new(|_| {}),
        relay_command: vec![node(), here("tests/fixtures/mcp-relay.mjs")],
    });
    let decl_legacy_3 = crate::hub::ExtensionsApi::declarations(host4.as_ref(), obj! {
        "hubId" => "claude", "agentLabel" => "Claude Code", "cwd" => cwd.as_str(), "transport" => "stdio", "instructionsInMcp" => false, "sessionId" => sid.as_str()
    }).unwrap();
    assert_eq!(decl_legacy_3.get("prompts").idx(0).as_str(), Some(frozen_legacy.as_str()));
    host4.close();

    t.done();
}

#[test]
fn notes_are_added_once_on_user_edit_compaction_rewind_and_retry_without_showing_to_user() {
    let t = setup();
    let pid = t.create(obj! { "context" => "Initial notes." });
    let sid = t.project(&pid).coordinator.session_id.unwrap();
    let cwd = format!("{}/game", t.home);
    let send_user = |text: &str| t.claude.prompt(Some(&t.phone), obj! { "sessionId" => sid.as_str(), "prompt" => arr![obj! { "type" => "text", "text" => text }] });

    // 1. Nothing changed: nothing is added.
    send_user("first user msg").unwrap();
    let p1 = mock_prompts(&t.claude, &sid).pop().unwrap();
    assert_eq!(p1, "first user msg");

    // 2. User edits notes -> next user message carries the current notes once; the one after does not.
    t.call("contextSet", obj! { "projectId" => pid.as_str(), "markdown" => "User edit v2.", "revision" => 1 }).unwrap();
    send_user("second user msg").unwrap();
    let p2 = mock_prompts(&t.claude, &sid).pop().unwrap();
    assert!(p2.starts_with("second user msg\n\n<leash-project "), "{}", p2);
    assert!(p2.contains("kind=\"notes\"") && p2.contains("User edit v2.") && p2.contains("revision 2"), "{}", p2);

    // Live echo: user sees only their own words (no ProjectNote, no wrapper).
    assert_eq!(t.asked(&t.claude, &sid).last().unwrap(), &("second user msg".to_string(), Value::Null));

    // Following prompt with no further change: nothing added.
    send_user("third user msg").unwrap();
    let p3 = mock_prompts(&t.claude, &sid).pop().unwrap();
    assert_eq!(p3, "third user msg");

    // 3. Reload after replay: the addition STILL does not show as the user's words!
    t.claude.lock().sessions.get_mut(&sid).unwrap().loaded = false;
    t.claude.handle_call(Some(&t.phone), "session/load", obj! { "sessionId" => sid.as_str(), "cwd" => cwd.as_str() }).unwrap();
    let replayed = t.asked(&t.claude, &sid);
    assert_eq!(replayed, vec![
        ("first user msg".to_string(), Value::Null),
        ("second user msg".to_string(), Value::Null),
        ("third user msg".to_string(), Value::Null),
    ]);

    // 4. Coordinator's own update_context: must NOT be sent back to it.
    t.tool(&pid, "update_context", obj! { "markdown" => "Coordinator edit v3.", "revision" => 2 }).unwrap();
    send_user("after own update").unwrap();
    assert_eq!(mock_prompts(&t.claude, &sid).pop().unwrap(), "after own update");

    // 5. After a Claude Code compaction (when current notes differ from system prompt's "Initial notes."): current notes are added once.
    t.claude.on_agent_notification("session/update", obj! {
        "sessionId" => sid.as_str(),
        "update" => obj! {
            "sessionUpdate" => "tool_call_update",
            "toolCallId" => "cmp1",
            "_meta" => obj! { "claudeCode" => obj! { "toolName" => "compact" } },
            "rawOutput" => obj! { "trigger" => "idle", "preTokens" => 200_000, "postTokens" => 20_000 },
        }
    });
    send_user("after compaction 1").unwrap();
    let pc1 = mock_prompts(&t.claude, &sid).pop().unwrap();
    assert!(pc1.contains("Coordinator edit v3.") && pc1.contains("revision 3"), "{}", pc1);
    send_user("after compaction 2").unwrap();
    assert_eq!(mock_prompts(&t.claude, &sid).pop().unwrap(), "after compaction 2");

    // ACP compaction_update (completed) also marks context compacted; non-completed does not.
    t.claude.on_agent_notification("session/update", obj! {
        "sessionId" => sid.as_str(),
        "update" => obj! { "sessionUpdate" => "compaction_update", "compactionId" => "c2", "status" => "in_progress" }
    });
    send_user("during compaction").unwrap();
    assert_eq!(mock_prompts(&t.claude, &sid).pop().unwrap(), "during compaction");
    t.claude.on_agent_notification("session/update", obj! {
        "sessionId" => sid.as_str(),
        "update" => obj! { "sessionUpdate" => "compaction_update", "compactionId" => "c2", "status" => "completed" }
    });
    send_user("after rfd compaction").unwrap();
    assert!(mock_prompts(&t.claude, &sid).pop().unwrap().contains("Coordinator edit v3."));

    // 6. User edit delivered via task news (exact once), and does not show in the news card's words.
    t.call("contextSet", obj! { "projectId" => pid.as_str(), "markdown" => "User edit for news v4.", "revision" => 3 }).unwrap();
    let tid = t.spawn(&pid, "Worker", "mock: say all good", Value::object());
    t.until(&pid, &tid, ProjectTaskStatus::ReadyForReview);
    t.quiet(&pid);
    let p_news = mock_prompts(&t.claude, &sid).pop().unwrap();
    assert!(p_news.contains("kind=\"events\"") && p_news.contains("kind=\"notes\"") && p_news.contains("User edit for news v4."), "{}", p_news);
    // Live echo of task news keeps kind="events" and hides the notes addition.
    let (news_words, news_note) = t.asked(&t.claude, &sid).pop().unwrap();
    assert_eq!(news_note.get("kind").as_str(), Some("events"));
    assert!(!news_words.contains("User edit for news v4.") && !news_words.contains("leash-project"), "{}", news_words);
    // Next prompt after news: nothing added.
    send_user("after news").unwrap();
    assert_eq!(mock_prompts(&t.claude, &sid).pop().unwrap(), "after news");

    // 7. A failed prompt keeps the pending notes for the next prompt.
    t.call("contextSet", obj! { "projectId" => pid.as_str(), "markdown" => "Pending across failure v5.", "revision" => 4 }).unwrap();
    assert!(send_user("mock: fail-with-usage").is_err());
    send_user("retry after failure").unwrap();
    let p_retry = mock_prompts(&t.claude, &sid).pop().unwrap();
    assert!(p_retry.contains("Pending across failure v5.") && p_retry.contains("revision 5"), "{}", p_retry);
    send_user("after retry").unwrap();
    assert_eq!(mock_prompts(&t.claude, &sid).pop().unwrap(), "after retry");

    // 8. Rewind cuts history -> current notes differ from system prompt -> re-added once on next prompt.
    t.p.on_event(&t.claude, &HubEvent::Rewound { session_id: sid.clone() });
    send_user("after rewind").unwrap();
    let p_rw = mock_prompts(&t.claude, &sid).pop().unwrap();
    assert!(p_rw.contains("Pending across failure v5.") && p_rw.contains("revision 5"), "{}", p_rw);
    send_user("after rewind 2").unwrap();
    assert_eq!(mock_prompts(&t.claude, &sid).pop().unwrap(), "after rewind 2");

    // 9. read_context satisfies a pending edit so the next prompt adds nothing.
    t.call("contextSet", obj! { "projectId" => pid.as_str(), "markdown" => "Read via tool v6.", "revision" => 5 }).unwrap();
    assert!(t.tool(&pid, "read_context", Value::object()).unwrap().contains("Read via tool v6."));
    send_user("after read_context").unwrap();
    assert_eq!(mock_prompts(&t.claude, &sid).pop().unwrap(), "after read_context");

    t.done();
}

// ------------------------------------------------------------------ project-scoped file/line totals

fn fake_hub(id: &str, home: &str, remote: bool) -> Hub {
    Hub::new(HubOptions { id: id.into(), label: id.into(), home: home.into(), remote: Some(remote), locks: Locks::Off, idle_close_ms: 0, ..Default::default() })
}

fn stub_task(id: &str, agent: &str, cwd: &str) -> TaskRec {
    TaskRec {
        task: ProjectTask {
            id: id.into(), title: id.into(), agent: agent.into(), session_id: None, earlier: vec![], status: ProjectTaskStatus::Working, status_at: 0,
            wait: None, running: false, step: String::new(), summary: None, isolation: ProjectIsolation::Shared, worktree: None, handoff: None,
            outputs: vec![], spans: vec![], stats: ProjectStats::default(), created_at: 0, updated_at: 0,
        },
        entries: vec![], brief: String::new(), cwd: cwd.into(), workspace: None, briefed: true, since: 0, tree: None, paths: vec![], summed_up: false, marked: false,
        follow: Default::default(), follow_turn: Default::default(), live: None, ended: (0, 0), starting: false, called_off: false, sending: vec![], tidying: false, by_user: false, user_sent: false,
    }
}

fn stub_project(id: &str, agent: &str, cwd: &str, tasks: Vec<TaskRec>) -> ProjRec {
    ProjRec {
        id: id.into(), name: id.into(), tint: ProjectTint::Indigo, agent: agent.into(), cwd: cwd.into(), workspace: None,
        coordinator: CoordRec {
            session_id: None, cwd: cwd.into(), since: 0, step: String::new(), context_used: None, context_size: None, earlier: vec![], error: None,
            goal: None, used: true,
            prompt_notes: None, prompt_notes_revision: None, seen_notes_revision: None, approve_all: false, context_gen: 0, inflight_notes: None,
            starting: false, turn: 0, by_user: false, goal_sent: false, sending: vec![],
        },
        tasks, context: ProjectContextInfo { revision: 0, chars: 0, preview: String::new(), updated_at: None, by: None }, user_revision: 0,
        reports: vec![], wakes: true, wakes_used: 0, news: vec![], archived_at: None, created_at: 0, updated_at: 0, batch: false, notes: String::new(), wake_timer: None,
    }
}

#[test]
fn file_scope_checks_components_traversal_relative_windows_and_other_worktrees() {
    let hubs: HashMap<String, Hub> = [
        ("mac".into(), fake_hub("mac", "/Users/me", false)),
        ("linux".into(), fake_hub("linux", "/home/me", true)),
        ("win".into(), fake_hub("win", r"C:\Users\me", true)),
    ].into_iter().collect();
    let places = Places::default();
    places.learn(&hubs, "mac", "/Users/me/Leash", "linux", "/home/me/Leash");
    places.learn(&hubs, "mac", "/Users/me/Leash", "win", r"C:\Users\me\Leash");

    // Task 1 in project folder (with trailing slash), Task 2 in a worktree inside the project folder (.claude/worktrees/t2)
    let t1 = stub_task("t1", "mac", "/Users/me/Leash/");
    let mut t2 = stub_task("t2", "mac", "/Users/me/Leash/.claude/worktrees/t2");
    t2.task.isolation = ProjectIsolation::Worktree;
    t2.tree = Some(Tree { agent: "mac".into(), peer_id: None, root: "/Users/me/Leash".into(), cwd: "/Users/me/Leash/.claude/worktrees/t2".into(), base_head: "abc".into() });
    t2.task.worktree = Some(ProjectWorktree { path: "/Users/me/Leash/.claude/worktrees/t2".into(), branch: "leash/t2".into(), base: "main".into(), state: ProjectWorktreeState::Active, ahead: 0, dirty: false });
    let mut t3 = stub_task("t3", "mac", "/Users/me/.leash/worktrees/p1/t3");
    t3.task.isolation = ProjectIsolation::Worktree;
    t3.tree = Some(Tree { agent: "mac".into(), peer_id: None, root: "/Users/me/Leash".into(), cwd: "/Users/me/.leash/worktrees/p1/t3".into(), base_head: "abc".into() });
    t3.task.worktree = Some(ProjectWorktree { path: "/Users/me/.leash/worktrees/p1/t3".into(), branch: "leash/t3".into(), base: "main".into(), state: ProjectWorktreeState::Active, ahead: 0, dirty: false });

    let p = stub_project("p1", "mac", "/Users/me/Leash/", vec![t1, t2, t3]);
    let all = vec![p.clone()];

    let s1 = FileScope::for_task(&hubs, &places, &all, &p, &p.tasks[0], false);
    assert!(s1.contains("/Users/me/Leash/src/main.rs"));
    assert!(s1.contains("/Users/me/Leash/src/../lib.rs"));
    assert!(s1.contains("src/main.rs"), "relative to task folder");
    assert!(s1.contains("src/../..file"), "filename starting with .. stays inside");
    assert!(s1.contains("~/Leash/src/a.rs"), "~ expands against agent home");
    assert!(s1.contains("file:///Users/me/Leash/src/a.rs"));
    assert!(!s1.contains("/Users/me/Leash-personal/src/main.rs"), "whole path components");
    assert!(!s1.contains("/Users/me/Leash/../Leash-personal/a.rs"), ".. escapes project");
    assert!(!s1.contains("../Leash-personal/a.rs"), "relative .. escapes project");
    assert!(!s1.contains("/Users/me/.gemini/antigravity/brain/id/scratch/render_v4.swift"));
    assert!(!s1.contains("/Users/me/Leash/.claude/worktrees/t2/src/a.rs"), "other task worktree inside project");
    assert!(!s1.contains(".claude/worktrees/t2/src/a.rs"), "relative path into other task worktree");
    assert!(!s1.contains("/Users/me/.leash/worktrees/p1/t3/src/a.rs"), "other task worktree under ~/.leash");

    // Task 2 counts its own worktree and the project folder, not t3's worktree
    let s2 = FileScope::for_task(&hubs, &places, &all, &p, &p.tasks[1], false);
    assert!(s2.contains("/Users/me/Leash/.claude/worktrees/t2/src/a.rs"));
    assert!(s2.contains("/Users/me/Leash/src/a.rs"));
    assert!(!s2.contains("/Users/me/.leash/worktrees/p1/t3/src/a.rs"));

    // Project whose cwd is $HOME: own worktree under ~/.leash/worktrees counts, other tasks' worktrees do not
    let mut ht1 = stub_task("ht1", "mac", "/Users/me/.leash/worktrees/ph/ht1");
    ht1.tree = Some(Tree { agent: "mac".into(), peer_id: None, root: "/Users/me".into(), cwd: "/Users/me/.leash/worktrees/ph/ht1".into(), base_head: "a".into() });
    ht1.task.worktree = Some(ProjectWorktree { path: "/Users/me/.leash/worktrees/ph/ht1".into(), branch: "leash/ht1".into(), base: "main".into(), state: ProjectWorktreeState::Active, ahead: 0, dirty: false });
    let mut ht2 = stub_task("ht2", "mac", "/Users/me/.leash/worktrees/ph/ht2");
    ht2.tree = Some(Tree { agent: "mac".into(), peer_id: None, root: "/Users/me".into(), cwd: "/Users/me/.leash/worktrees/ph/ht2".into(), base_head: "a".into() });
    ht2.task.worktree = Some(ProjectWorktree { path: "/Users/me/.leash/worktrees/ph/ht2".into(), branch: "leash/ht2".into(), base: "main".into(), state: ProjectWorktreeState::Active, ahead: 0, dirty: false });
    let ph = stub_project("ph", "mac", "/Users/me", vec![ht1, ht2]);
    let sh1 = FileScope::for_task(&hubs, &places, &[ph.clone()], &ph, &ph.tasks[0], false);
    assert!(sh1.contains("/Users/me/notes.txt"));
    assert!(sh1.contains("/Users/me/.leash/worktrees/ph/ht1/a.rs"), "own worktree inside $HOME");
    assert!(!sh1.contains("/Users/me/.leash/worktrees/ph/ht2/a.rs"), "sibling task worktree inside $HOME");
    assert!(!sh1.contains("/Users/me/.leash/worktrees/other-proj/x/a.rs"), "other project worktree inside $HOME");

    // Windows agent: case-insensitive, mixed separators, UNC, drives, cross-OS rejection
    let tw = stub_task("tw", "win", r"C:\Users\me\Leash\");
    let pw = stub_project("pw", "mac", "/Users/me/Leash", vec![tw]);
    let sw = FileScope::for_task(&hubs, &places, &[pw.clone()], &pw, &pw.tasks[0], false);
    assert!(sw.contains(r"c:\users\ME\leash\src\Main.kt"));
    assert!(sw.contains("c:/users/me/leash/src/Main.kt"));
    assert!(sw.contains(r"src\..\src\Main.kt"));
    assert!(sw.contains("file:///C:/Users/me/Leash/src/Main.kt"));
    assert!(sw.contains(r"\\?\C:\Users\me\Leash\src\Main.kt"));
    assert!(!sw.contains(r"C:\Users\me\Leash-personal\src\Main.kt"));
    assert!(!sw.contains(r"D:\Users\me\Leash\src\Main.kt"));
    assert!(!sw.contains(r"..\scratch\render.swift"));
    assert!(!sw.contains("/Users/me/Leash/src/Main.kt"), "Posix path does not match Windows place");
    assert!(!s1.contains(r"C:\Users\me\Leash\src\Main.kt"), "Windows path does not match Posix place");

    // UNC path on Windows
    let t_unc = stub_task("tunc", "win", r"\\Server\Share\Leash");
    let p_unc = stub_project("punc", "win", r"\\Server\Share\Leash", vec![t_unc]);
    let s_unc = FileScope::for_task(&hubs, &places, &[p_unc.clone()], &p_unc, &p_unc.tasks[0], false);
    assert!(s_unc.contains(r"\\server\share\leash\src\a.rs"));
    assert!(s_unc.contains(r"\\?\UNC\Server\Share\Leash\src\a.rs"));
    assert!(!s_unc.contains(r"\\server\share\leash-other\src\a.rs"));
    assert!(!s_unc.contains(r"\\other\share\leash\src\a.rs"));

    // Remote agent only checks its own machine's folder on a live turn; after handoff, reconcile counts both machines
    let mut t_handed = stub_task("th", "linux", "/home/me/Leash");
    t_handed.task.earlier.push(ProjectPastSession { agent: "mac".into(), session_id: "s1".into(), since: 1, until: 2 });
    let phand = stub_project("phand", "mac", "/Users/me/Leash", vec![t_handed]);
    let live_linux = FileScope::for_task(&hubs, &places, &[phand.clone()], &phand, &phand.tasks[0], false);
    assert!(live_linux.contains("/home/me/Leash/src/a.rs"));
    assert!(!live_linux.contains("/Users/me/Leash/src/a.rs"), "live turn on Linux does not match Mac's path");
    assert!(!live_linux.contains("/home/me/.claude/plans/x.md"));
    let all_places = FileScope::for_task(&hubs, &places, &[phand.clone()], &phand, &phand.tasks[0], true);
    assert!(all_places.contains("/home/me/Leash/src/a.rs"));
    assert!(all_places.contains("/Users/me/Leash/src/a.rs"), "reconcile counts earlier Mac place too");
    assert!(!all_places.contains("/Users/me/.gemini/scratch/a.swift"));
}

#[test]
fn project_subdir_of_git_repo_excludes_sibling_subdirs_but_counts_own_worktree() {
    let hubs: HashMap<String, Hub> = [("mac".into(), fake_hub("mac", "/Users/me", false))].into_iter().collect();
    let places = Places::default();
    let mut t = stub_task("t1", "mac", "/Users/me/.leash/worktrees/p1/t1/apps/leash");
    t.task.isolation = ProjectIsolation::Worktree;
    t.tree = Some(Tree { agent: "mac".into(), peer_id: None, root: "/Users/me/mono".into(), cwd: "/Users/me/.leash/worktrees/p1/t1/apps/leash".into(), base_head: "abc".into() });
    t.task.worktree = Some(ProjectWorktree { path: "/Users/me/.leash/worktrees/p1/t1".into(), branch: "leash/t1".into(), base: "main".into(), state: ProjectWorktreeState::Merged, ahead: 0, dirty: false });
    let p = stub_project("p1", "mac", "/Users/me/mono/apps/leash", vec![t]);
    let s = FileScope::for_task(&hubs, &places, &[p.clone()], &p, &p.tasks[0], true);
    assert!(s.contains("/Users/me/mono/apps/leash/src/a.rs"));
    assert!(s.contains("/Users/me/.leash/worktrees/p1/t1/apps/leash/src/a.rs"));
    assert!(s.contains("/Users/me/.leash/worktrees/p1/t1/Cargo.toml"));
    assert!(!s.contains("/Users/me/mono/apps/other/src/a.rs"), "sibling subdir in monorepo is outside project");
}

#[cfg(unix)]
#[test]
fn symlinks_resolve_locally_and_never_touch_disk_for_remote_agents() {
    use std::os::unix::fs::symlink;
    let base = std::env::temp_dir().join(format!("leash-sym-{}", crate::crypto::random_hex(4)));
    let real_proj = base.join("real_proj");
    let outside = base.join("outside");
    let link_proj = base.join("link_proj");
    std::fs::create_dir_all(real_proj.join("src")).unwrap();
    std::fs::create_dir_all(&outside).unwrap();
    std::fs::write(real_proj.join("src/a.rs"), "fn a() {}\n").unwrap();
    std::fs::write(outside.join("secret.swift"), "let x = 1\n").unwrap();
    symlink(&real_proj, &link_proj).unwrap();
    symlink(&outside, real_proj.join("escape")).unwrap();

    let hubs: HashMap<String, Hub> = [
        ("local".into(), fake_hub("local", &base.to_string_lossy(), false)),
        ("remote".into(), fake_hub("remote", &base.to_string_lossy(), true)),
    ].into_iter().collect();
    let places = Places::default();

    // Local agent: project opened through symlink matches real path, deleted file inside matches, symlink escape does not
    let t_local = stub_task("t1", "local", &link_proj.to_string_lossy());
    let p_local = stub_project("p1", "local", &link_proj.to_string_lossy(), vec![t_local]);
    let sl = FileScope::for_task(&hubs, &places, &[p_local.clone()], &p_local, &p_local.tasks[0], false);
    assert!(sl.contains(&real_proj.join("src/a.rs").to_string_lossy()), "symlinked cwd matches real path");
    assert!(sl.contains(&link_proj.join("src/a.rs").to_string_lossy()));
    assert!(sl.contains(&real_proj.join("src/deleted.rs").to_string_lossy()), "non-existent/deleted file inside project still matches");
    assert!(!sl.contains(&real_proj.join("escape/secret.swift").to_string_lossy()), "symlink escaping project does not count");
    assert!(!sl.contains(&link_proj.join("escape/secret.swift").to_string_lossy()));
    assert!(!sl.contains(&outside.join("secret.swift").to_string_lossy()));

    // Remote agent: never consults local symlinks (so local link_proj -> real_proj is NOT bridged on remote)
    let t_rem = stub_task("t2", "remote", &link_proj.to_string_lossy());
    let p_rem = stub_project("p2", "remote", &link_proj.to_string_lossy(), vec![t_rem]);
    let sr = FileScope::for_task(&hubs, &places, &[p_rem.clone()], &p_rem, &p_rem.tasks[0], false);
    assert!(sr.contains(&link_proj.join("src/a.rs").to_string_lossy()));
    assert!(!sr.contains(&real_proj.join("src/a.rs").to_string_lossy()), "remote agent does not resolve local disk symlinks");

    let _ = std::fs::remove_dir_all(&base);
}

#[test]
fn outside_files_stay_in_outputs_without_counting_and_old_tasks_reconcile_on_restart() {
    let mut t = setup();
    let pid = t.create(Value::object());
    let tid = t.spawn(&pid, "Design", "mock: say done", Value::object());
    t.until(&pid, &tid, ProjectTaskStatus::ReadyForReview);
    t.quiet(&pid);

    let inside = format!("{}/game/src/widget.swift", t.home);
    let scratch = format!("{}/.gemini/antigravity/brain/abc/scratch/render_v4.swift", t.home);

    // 1. Live produced_in: outside file stays in outputs with its own adds/dels, adds nothing to task or project stats
    {
        let mut st = t.p.lock();
        let scope = {
            let p = st.project(&pid).unwrap();
            FileScope::for_task(&t.p.hubs, &t.p.places, &st.projects, p, p.task(&tid).unwrap(), false)
        };
        let task = st.task_mut(&pid, &tid).unwrap();
        task.produced_in(Made::File { path: scratch.clone(), adds: 1051, dels: 0, created: true }, &scope);
        task.produced_in(Made::File { path: inside.clone(), adds: 12, dels: 3, created: false }, &scope);
    }
    let task = t.task(&pid, &tid);
    assert_eq!((task.stats.files, task.stats.adds, task.stats.dels), (1, 12, 3));
    let proj = t.project(&pid);
    assert_eq!((proj.stats.files, proj.stats.adds, proj.stats.dels), (1, 12, 3));
    let scratch_out = task.outputs.iter().find(|o| o.target == scratch).expect("scratch file kept in outputs");
    assert_eq!((scratch_out.adds, scratch_out.dels), (Some(1051), Some(0)));

    // 2. Simulate pre-fix persisted projects.json where scratch files WERE counted in stats and paths
    let tid2 = t.spawn(&pid, "ScratchOnly", "mock: say done", Value::object());
    t.until(&pid, &tid2, ProjectTaskStatus::ReadyForReview);
    t.quiet(&pid);
    {
        let mut st = t.p.lock();
        let t1 = st.task_mut(&pid, &tid).unwrap();
        t1.task.stats.files = 2;
        t1.task.stats.adds = 1063;
        t1.paths.push(scratch.clone());
        let t2 = st.task_mut(&pid, &tid2).unwrap();
        t2.produced(Made::File { path: scratch.clone(), adds: 8000, dels: 50, created: true });
    }
    t.p.save_now();
    t.p.stop();
    t.p = Projects::new(ProjectsOptions::new(vec![]));
    t.p = t.open_projects();

    // After restart: both tasks, project totals, and new reports exclude scratch files; scratch stays in outputs
    let r1 = t.task(&pid, &tid);
    let r2 = t.task(&pid, &tid2);
    assert_eq!((r1.stats.files, r1.stats.adds, r1.stats.dels), (1, 12, 3));
    assert_eq!((r2.stats.files, r2.stats.adds, r2.stats.dels), (0, 0, 0));
    assert!(r2.outputs.iter().any(|o| o.target == scratch && o.adds == Some(8000)));
    let p = t.project(&pid);
    assert_eq!((p.stats.files, p.stats.adds, p.stats.dels), (1, 12, 3));

    t.tool(&pid, "publish_report", obj! { "title" => "Check", "headline" => "Clean.", "body" => "Body" }).unwrap();
    let rid = t.project(&pid).reports[0].id.clone();
    let rep: ProjectReport = from_value(&t.call("report", obj! { "projectId" => pid.as_str(), "reportId" => rid.as_str() }).unwrap()).unwrap();
    assert_eq!((rep.stats.files, rep.stats.adds, rep.stats.dels), (1, 12, 3));

    // Second restart is idempotent
    t.p.save_now();
    t.p.stop();
    t.p = Projects::new(ProjectsOptions::new(vec![]));
    t.p = t.open_projects();
    assert_eq!((t.project(&pid).stats.files, t.project(&pid).stats.adds, t.project(&pid).stats.dels), (1, 12, 3));
    t.done();
}

#[test]
fn compaction_when_notes_unchanged_from_system_prompt_adds_nothing_and_fork_keeps_system_prompt() {
    let t = setup_with(|_, o| {
        for (k, v) in [("MOCK_SYSPROMPT", "1"), ("MOCK_FORK", "1"), ("MOCK_AIR_FORK", "1"), ("MOCK_MCP_PERMISSION", "claude")] {
            o.agent_env.insert(k.to_string(), v.to_string());
        }
    }, true);
    let pid = t.create(obj! { "context" => "Steady notes." });
    let sid = t.project(&pid).coordinator.session_id.unwrap();

    // Compaction when notes never changed since start: nothing added.
    t.p.on_event(&t.claude, &HubEvent::Compacted { session_id: sid.clone() });
    t.claude.prompt(Some(&t.phone), obj! { "sessionId" => sid.as_str(), "prompt" => arr![obj! { "type" => "text", "text" => "turn 0" }] }).unwrap();
    assert_eq!(mock_prompts(&t.claude, &sid).pop().unwrap(), "turn 0");

    // Edit notes -> delivered on turn 1 -> now undo turn 1 via fork -> forked coordinator keeps original system prompt
    // ("Steady notes.") AND delivers the current notes ("Edited v2.") on its next prompt!
    t.call("contextSet", obj! { "projectId" => pid.as_str(), "markdown" => "Edited v2.", "revision" => 1 }).unwrap();
    t.claude.prompt(Some(&t.phone), obj! { "sessionId" => sid.as_str(), "prompt" => arr![obj! { "type" => "text", "text" => "turn 1" }] }).unwrap();
    assert!(mock_prompts(&t.claude, &sid).pop().unwrap().contains("Edited v2."));

    let undo = t.claude.undo(Some(&t.phone), &obj! { "sessionId" => sid.as_str(), "userIndex" => 1, "revertFiles" => false }).unwrap();
    let forked_sid = undo.get("newSessionId").to_js_string();
    assert_ne!(forked_sid, sid);
    // The forked coordinator's binding has the parent's frozen notes ("Steady notes."), not "Edited v2.".
    let bound = t.claude.extensions.as_ref().unwrap().binding("claude", &forked_sid, PROJECT_SERVER).unwrap();
    assert_eq!(bound.get("notes").as_str(), Some("Steady notes."));
    assert_eq!(bound.get("notesRevision").as_u64(), Some(1));
    // And its next prompt receives "Edited v2." because the undo cut turn 1.
    let c = t.wait("forked coordinator", || Some(t.project(&pid).coordinator).filter(|c| c.session_id.as_deref() == Some(forked_sid.as_str())));
    assert_eq!(c.session_id.as_deref(), Some(forked_sid.as_str()));
    assert_eq!(t.p.lock().project(&pid).unwrap().coordinator.seen_notes_revision, Some(1));
    let before_seq = t.claude.events_after(&forked_sid, 0).last().map(|(s, _)| *s).unwrap_or(0);
    t.claude.prompt(Some(&t.phone), obj! { "sessionId" => forked_sid.as_str(), "prompt" => arr![obj! { "type" => "text", "text" => "after fork" }] }).unwrap();
    // mock-agent.mjs returns the forked session's systemPrompt and parsed prompt in its JSON reply;
    // when the prompt carries <leash-project ...> with no "mock:" line, mock-agent sets `prompt` to "".
    let reply = t.claude.events_after(&forked_sid, before_seq).iter()
        .filter(|(_, u)| u.get("sessionUpdate").as_str() == Some("agent_message_chunk"))
        .map(|(_, u)| u.at(&["content", "text"]).to_js_string())
        .collect::<String>();
    let info = crate::json::parse(&reply).expect("fork reply json");
    assert!(info.get("systemPrompt").to_json().contains("Steady notes."), "fork must keep parent's systemPrompt: {}", reply);
    assert!(!info.get("systemPrompt").to_json().contains("Edited v2."), "fork must not replace systemPrompt notes: {}", reply);
    assert_eq!(info.get("prompt").as_str(), Some(""), "forked prompt carried the <leash-project> notes addition");
    assert_eq!(t.p.lock().project(&pid).unwrap().coordinator.seen_notes_revision, Some(2));
    // Subsequent prompt on the forked coordinator has no wrapper added.
    let before_seq2 = t.claude.events_after(&forked_sid, 0).last().map(|(s, _)| *s).unwrap_or(0);
    t.claude.prompt(Some(&t.phone), obj! { "sessionId" => forked_sid.as_str(), "prompt" => arr![obj! { "type" => "text", "text" => "second after fork" }] }).unwrap();
    let reply2 = t.claude.events_after(&forked_sid, before_seq2).iter()
        .filter(|(_, u)| u.get("sessionUpdate").as_str() == Some("agent_message_chunk"))
        .map(|(_, u)| u.at(&["content", "text"]).to_js_string())
        .collect::<String>();
    let info2 = crate::json::parse(&reply2).expect("fork reply2 json");
    assert_eq!(info2.get("prompt").as_str(), Some("second after fork"));
    t.done();
}

#[test]
fn cancelled_coordinator_prompt_keeps_notes_pending_for_the_next_prompt() {
    use std::sync::mpsc;
    let t = setup();
    let pid = t.create(obj! { "context" => "Initial v1." });
    let sid = t.project(&pid).coordinator.session_id.unwrap();

    // User updates notes to v2.
    t.call("contextSet", obj! { "projectId" => pid.as_str(), "markdown" => "Updated v2.", "revision" => 1 }).unwrap();
    assert_eq!(t.p.lock().project(&pid).unwrap().coordinator.seen_notes_revision, Some(1));

    // 1. Cancelled before sent via prompt_cancellable (early Ok(Null) return): notes stay pending and inflight_notes is clear.
    let pre_cancel = rt::Cancel::new();
    pre_cancel.cancel();
    let r = t.claude.prompt_cancellable(
        Some(&t.phone),
        obj! { "sessionId" => sid.as_str(), "prompt" => arr![obj! { "type" => "text", "text" => "dropped" }] },
        Some(&pre_cancel),
    ).unwrap();
    assert!(r.is_null());
    {
        let st = t.p.lock();
        let c = &st.project(&pid).unwrap().coordinator;
        assert_eq!(c.seen_notes_revision, Some(1));
        assert_eq!(c.inflight_notes, None);
    }

    // 2. Cancelled while on its way (mid-turn via prompt_cancellable -> stopReason: "cancelled"):
    // notes must NOT count as seen and inflight_notes must be cleared.
    let mid_cancel = rt::Cancel::new();
    let mid_cancel_bg = mid_cancel.clone();
    let (h_bg, phone_bg, sid_bg) = (t.claude.clone(), t.phone.clone(), sid.clone());
    let slow = rt::background("coord-slow", move || {
        h_bg.prompt_cancellable(
            Some(&phone_bg),
            obj! { "sessionId" => sid_bg.as_str(), "prompt" => arr![obj! { "type" => "text", "text" => "mock: slow" }] },
            Some(&mid_cancel_bg),
        )
    });
    t.wait("coordinator running", || Some(()).filter(|_| t.project(&pid).coordinator.running));
    mid_cancel.cancel();
    let slow_res = slow.wait().unwrap();
    assert_eq!(slow_res.get("stopReason").as_str(), Some("cancelled"));
    t.wait("coordinator idle", || Some(()).filter(|_| !t.project(&pid).coordinator.running));
    {
        let st = t.p.lock();
        let c = &st.project(&pid).unwrap().coordinator;
        assert_eq!(c.seen_notes_revision, Some(1), "cancelled turn must not mark notes as seen");
        assert_eq!(c.inflight_notes, None, "inflight_notes must not stay behind after cancellation");
    }

    // 3. Cancelled in the before_prompt window via archive on a task-news wake, then restored:
    // the aborted wake never delivers the notes, and the next prompt carries them once.
    let (entered_tx, entered_rx) = mpsc::channel::<String>();
    let (release_tx, release_rx) = mpsc::channel::<()>();
    let (exited_tx, exited_rx) = mpsc::channel::<()>();
    let release = Mutex::new(Some(release_rx));
    let exited = Mutex::new(Some(exited_tx));
    let p2 = t.p.clone();
    let coord_sid = sid.clone();
    t.p.set_before_prompt(Some(Arc::new(move |s: &str| {
        if s != coord_sid { return Box::new(()); }
        p2.set_before_prompt(None);
        let _ = entered_tx.send(s.to_string());
        if let Some(rx) = release.lock().unwrap().take() { let _ = rx.recv(); }
        Box::new(exited.lock().unwrap().take())
    })));
    let tid = t.spawn(&pid, "Work", "mock: say done", Value::object());
    t.until(&pid, &tid, ProjectTaskStatus::ReadyForReview);
    assert_eq!(entered_rx.recv().unwrap(), sid);
    t.call("archive", obj! { "projectId" => pid.as_str() }).unwrap();
    release_tx.send(()).unwrap();
    let _ = exited_rx.recv();
    {
        let st = t.p.lock();
        let c = &st.project(&pid).unwrap().coordinator;
        assert_eq!(c.seen_notes_revision, Some(1));
        assert_eq!(c.inflight_notes, None);
    }
    t.call("restore", obj! { "projectId" => pid.as_str() }).unwrap();

    // Next prompt carries Updated v2. once, and the one after does not repeat it.
    t.claude.prompt(Some(&t.phone), obj! { "sessionId" => sid.as_str(), "prompt" => arr![obj! { "type" => "text", "text" => "after cancel 1" }] }).unwrap();
    let p_after = mock_prompts(&t.claude, &sid).pop().unwrap();
    assert!(p_after.contains("Updated v2.") && p_after.contains("revision 2"), "{}", p_after);
    assert_eq!(t.p.lock().project(&pid).unwrap().coordinator.seen_notes_revision, Some(2));
    assert_eq!(t.p.lock().project(&pid).unwrap().coordinator.inflight_notes, None);

    t.claude.prompt(Some(&t.phone), obj! { "sessionId" => sid.as_str(), "prompt" => arr![obj! { "type" => "text", "text" => "after cancel 2" }] }).unwrap();
    assert_eq!(mock_prompts(&t.claude, &sid).pop().unwrap(), "after cancel 2");
    t.done();
}

#[test]
fn archiving_or_stopping_between_launch_and_prompt_stops_the_task_before_its_turn() {
    use std::sync::mpsc;
    let gate = |p: &Projects| {
        let (entered_tx, entered_rx) = mpsc::channel::<String>();
        let (release_tx, release_rx) = mpsc::channel::<()>();
        let (exited_tx, exited_rx) = mpsc::channel::<()>();
        let release = Mutex::new(Some(release_rx));
        let exited = Mutex::new(Some(exited_tx));
        let p2 = p.clone();
        p.set_before_prompt(Some(Arc::new(move |sid: &str| {
            p2.set_before_prompt(None);
            let _ = entered_tx.send(sid.to_string());
            if let Some(rx) = release.lock().unwrap().take() { let _ = rx.recv(); }
            Box::new(exited.lock().unwrap().take())
        })));
        (entered_rx, release_tx, exited_rx)
    };

    // 1. Archive after launch made the session (starting == false) and before h.prompt().
    let t = setup();
    let pid = t.create(Value::object());
    let (entered, release, exited) = gate(&t.p);
    let tid = t.spawn(&pid, "Edit", "mock: edit", Value::object());
    let sid = entered.recv().unwrap();
    assert!(!t.p.lock().task_mut(&pid, &tid).unwrap().starting);
    assert!(!t.claude.is_busy(&sid));
    t.call("archive", obj! { "projectId" => pid.as_str() }).unwrap();
    let after = t.task(&pid, &tid);
    assert_eq!((after.status, after.wait.as_ref().map(|w| w.reason)), (ProjectTaskStatus::WaitingOnYou, Some(ProjectWaitReason::Stopped)));
    release.send(()).unwrap();
    let _ = exited.recv();
    assert!(!t.claude.is_busy(&sid));
    assert!(t.claude.pending_of(&sid).is_empty());
    assert!(t.asked(&t.claude, &sid).is_empty(), "aborted brief must not be sent");
    // Restore and reply: the task never got its brief, so the reply carries it.
    t.call("restore", obj! { "projectId" => pid.as_str() }).unwrap();
    t.call("taskReply", obj! { "projectId" => pid.as_str(), "taskId" => tid.as_str(), "text" => "mock: say resumed" }).unwrap();
    t.until(&pid, &tid, ProjectTaskStatus::ReadyForReview);
    let asked = t.asked(&t.claude, &sid);
    assert_eq!(asked.len(), 2, "expected brief + reply after restore");
    assert_eq!((asked[0].0.as_str(), asked[0].1.get("kind").as_str()), ("mock: edit", Some("brief")));
    assert_eq!(asked[1].0.as_str(), "mock: say resumed");
    t.done();

    // 2. Single-task stop in the same post-launch window, and again in the post-reply window.
    let t = setup();
    let pid = t.create(Value::object());
    let (entered, release, exited) = gate(&t.p);
    let tid = t.spawn(&pid, "Edit", "mock: edit", Value::object());
    let sid = entered.recv().unwrap();
    assert!(!t.p.lock().task_mut(&pid, &tid).unwrap().starting);
    assert!(!t.claude.is_busy(&sid));
    t.call("taskStop", ids(&pid, &tid)).unwrap();
    let after = t.task(&pid, &tid);
    assert_eq!((after.status, after.wait.as_ref().map(|w| w.reason)), (ProjectTaskStatus::WaitingOnYou, Some(ProjectWaitReason::Stopped)));
    release.send(()).unwrap();
    let _ = exited.recv();
    assert!(!t.claude.is_busy(&sid));
    assert!(t.claude.pending_of(&sid).is_empty());
    assert!(t.asked(&t.claude, &sid).is_empty(), "aborted brief must not be sent");
    // Reply goes through normally with the brief, then a second reply stopped before h.prompt() is also dropped.
    t.call("taskReply", obj! { "projectId" => pid.as_str(), "taskId" => tid.as_str(), "text" => "mock: say first" }).unwrap();
    t.until(&pid, &tid, ProjectTaskStatus::ReadyForReview);
    let count_before = t.asked(&t.claude, &sid).len();
    assert_eq!(count_before, 2);
    let (entered, release, exited) = gate(&t.p);
    t.call("taskReply", obj! { "projectId" => pid.as_str(), "taskId" => tid.as_str(), "text" => "mock: edit" }).unwrap();
    assert_eq!(entered.recv().unwrap(), sid);
    assert!(!t.claude.is_busy(&sid));
    t.call("taskStop", ids(&pid, &tid)).unwrap();
    let after = t.task(&pid, &tid);
    assert_eq!((after.status, after.wait.as_ref().map(|w| w.reason)), (ProjectTaskStatus::WaitingOnYou, Some(ProjectWaitReason::Stopped)));
    release.send(()).unwrap();
    let _ = exited.recv();
    assert!(!t.claude.is_busy(&sid));
    assert!(t.claude.pending_of(&sid).is_empty());
    assert_eq!(t.asked(&t.claude, &sid).len(), count_before, "aborted reply must not be sent");
    t.done();
}

#[test]
fn reconcile_handles_truncated_outputs_past_cap() {
    let hubs: HashMap<String, Hub> = [("mac".into(), fake_hub("mac", "/Users/me", false))].into_iter().collect();
    let places = Places::default();
    let mut task = stub_task("t1", "mac", "/Users/me/Leash");
    for i in 0..MAX_OUTPUTS + 5 {
        task.produced(Made::File { path: format!("/Users/me/Leash/f{}.rs", i), adds: 10, dels: 1, created: false });
    }
    task.produced(Made::File { path: "/tmp/scratch.swift".into(), adds: 500, dels: 20, created: true });
    let p = stub_project("p1", "mac", "/Users/me/Leash", vec![task]);
    let scope = FileScope::for_task(&hubs, &places, &[p.clone()], &p, &p.tasks[0], true);
    let mut task = p.tasks[0].clone();
    assert!(task.reconcile_file_stats(&scope));
    assert_eq!((task.task.stats.files, task.task.stats.adds, task.task.stats.dels), ((MAX_OUTPUTS + 5) as u64, (MAX_OUTPUTS + 5) as u64 * 10, (MAX_OUTPUTS + 5) as u64));
    assert!(!task.reconcile_file_stats(&scope), "second pass is a no-op");
}

#[test]
fn file_scope_and_produced_in_handle_multibyte_utf8_around_prefix_offsets() {
    let hubs: HashMap<String, Hub> = [
        ("mac".into(), fake_hub("mac", "/Users/me", false)),
        ("win".into(), fake_hub("win", r"C:\Users\me", true)),
    ].into_iter().collect();
    let places = Places::default();

    // POSIX: relative and absolute paths with CJK (3-byte) and emoji (4-byte) across byte offsets 0..=9 (hits 7 & 8)
    let p_pos = stub_project("pp", "mac", "/项目/工作", vec![stub_task("tp", "mac", "/项目/工作")]);
    let s_pos = FileScope::for_task(&hubs, &places, &[p_pos.clone()], &p_pos, &p_pos.tasks[0], false);
    let mut t_pos = p_pos.tasks[0].clone();
    let mut expected_pos = 0u64;
    for pad in 0..=9 {
        let pre = "a".repeat(pad);
        for leaf in [format!("{pre}文档/笔记.md"), format!("{pre}🚀📁/文件.rs")] {
            assert!(s_pos.contains(&leaf), "posix relative inside: {leaf}");
            t_pos.produced_in(Made::File { path: leaf, adds: 1, dels: 0, created: false }, &s_pos);
            expected_pos += 1;
        }
        for abs_out in [format!("/{pre}文档/笔记.md"), format!("/{pre}🚀📁/外.rs")] {
            assert!(!s_pos.contains(&abs_out), "posix abs outside: {abs_out}");
            t_pos.produced_in(Made::File { path: abs_out, adds: 9, dels: 0, created: false }, &s_pos);
        }
    }
    assert!(s_pos.contains("/项目/工作/文档/笔记.md"));
    assert!(s_pos.contains("/项目/工作/🚀/笔记.md"));
    assert_eq!((t_pos.task.stats.files, t_pos.task.stats.adds), (expected_pos, expected_pos));

    // Windows drive paths: C:\项目\a.kt (byte 7 & 8 inside '目') and every offset around 7 and 8
    let p_win = stub_project("pw", "win", r"C:\项目", vec![stub_task("tw", "win", r"C:\项目")]);
    let s_win = FileScope::for_task(&hubs, &places, &[p_win.clone()], &p_win, &p_win.tasks[0], false);
    let mut t_win = p_win.tasks[0].clone();
    assert!(s_win.contains(r"C:\项目\a.kt"));
    assert!(s_win.contains(r"\\?\C:\项目\a.kt"));
    t_win.produced_in(Made::File { path: r"C:\项目\a.kt".into(), adds: 3, dels: 1, created: false }, &s_win);
    let mut expected_win = 1u64;
    for pad in 0..=9 {
        let pre = "a".repeat(pad);
        for rel in [format!(r"{pre}文档\笔记.md"), format!(r"{pre}🚀📁\a.kt")] {
            assert!(s_win.contains(&rel), "win relative inside: {rel}");
            t_win.produced_in(Made::File { path: rel, adds: 1, dels: 0, created: false }, &s_win);
            expected_win += 1;
        }
        for abs_out in [format!(r"C:\{pre}项目外\a.kt"), format!(r"C:\{pre}🚀外\a.kt")] {
            assert!(!s_win.contains(&abs_out), "win abs outside: {abs_out}");
            t_win.produced_in(Made::File { path: abs_out, adds: 5, dels: 0, created: false }, &s_win);
        }
    }
    assert_eq!(t_win.task.stats.files, expected_win);
    assert_eq!(t_win.task.stats.adds, 3 + (expected_win - 1));

    // Windows UNC paths with CJK and emoji across offsets 7 and 8
    let p_unc = stub_project("pu", "win", r"\\服务器\共享\项目", vec![stub_task("tu", "win", r"\\服务器\共享\项目")]);
    let s_unc = FileScope::for_task(&hubs, &places, &[p_unc.clone()], &p_unc, &p_unc.tasks[0], false);
    let mut t_unc = p_unc.tasks[0].clone();
    assert!(s_unc.contains(r"\\服务器\共享\项目\a.kt"));
    assert!(s_unc.contains(r"\\?\UNC\服务器\共享\项目\a.kt"));
    t_unc.produced_in(Made::File { path: r"\\服务器\共享\项目\a.kt".into(), adds: 2, dels: 0, created: false }, &s_unc);
    for pad in 0..=6 {
        let pre = "s".repeat(pad);
        let other = format!(r"\\{pre}服\共享\a.kt");
        assert!(!s_unc.contains(&other), "unc outside: {other}");
        t_unc.produced_in(Made::File { path: other, adds: 4, dels: 0, created: false }, &s_unc);
        let emo = format!(r"\\{pre}🚀\📁\a.kt");
        assert!(!s_unc.contains(&emo), "unc emoji outside: {emo}");
        t_unc.produced_in(Made::File { path: emo, adds: 4, dels: 0, created: false }, &s_unc);
    }
    assert_eq!((t_unc.task.stats.files, t_unc.task.stats.adds), (1, 2));
}

#[test]
fn coordinator_idle_close_uses_60_min_limit_and_locks_still_release_it() {
    use crate::hub::COORDINATOR_IDLE_CLOSE_MS;
    const MIN: u64 = 60 * 1000;
    assert_eq!(COORDINATOR_IDLE_CLOSE_MS, 60 * MIN);

    let lock_state: Arc<Mutex<Value>> = Arc::new(Mutex::new(obj! { "now" => 1000, "held" => arr![], "touched" => obj! {} }));
    let ls = lock_state.clone();
    let t = setup_with(move |id, o| {
        o.idle_close_ms = if id == "codex" { 90 * MIN } else { 20 * MIN };
        o.agent_env.insert("MOCK_FORK".into(), "1".into());
        o.agent_env.insert("MOCK_AIR_FORK".into(), "1".into());
        if id == "claude" {
            let ls = ls.clone();
            o.locks = Locks::With(Arc::new(move || Ok(ls.lock().unwrap().clone())));
            o.locks_max_age_ms = 0;
            o.lock_sweep_ms = 0;
        }
    }, false);
    let is_loaded = |h: &Hub, sid: &str| h.session_view(sid).is_some_and(|v| v.loaded);

    // Active projects on two different agents (20m ordinary vs 90m ordinary > 60m coordinator floor).
    let pid = t.create(obj! {});
    let pid_codex = t.call("create", obj! { "name" => "Other", "agent" => "codex", "cwd" => format!("{}/game", t.home) }).unwrap().at(&["project", "id"]).to_js_string();
    let coord_codex = t.wait("codex coordinator", || t.project(&pid_codex).coordinator.session_id);

    // Ordinary session (no subscriber).
    let ordinary = t.claude.new_session(None, obj! { "cwd" => format!("{}/game", t.home) }).unwrap().get("sessionId").to_js_string();

    // Task session (wait until it finishes its turn so it is idle).
    let tid = t.spawn(&pid, "Work", "do it", Value::object());
    let task_sid = t.until(&pid, &tid, ProjectTaskStatus::ReadyForReview).session_id.unwrap();
    t.quiet(&pid);

    // Earlier coordinator via coordinatorReset.
    let old_coord = t.project(&pid).coordinator.session_id.unwrap();
    t.call("coordinatorReset", obj! { "projectId" => pid.as_str() }).unwrap();
    let coord = t.project(&pid).coordinator.session_id.unwrap();
    assert_ne!(coord, old_coord);
    t.quiet(&pid);

    // Archived project (prompted first so `used == true` survives a restart).
    let pid_arch = t.create(obj! {});
    let arch_coord = t.project(&pid_arch).coordinator.session_id.unwrap();
    t.claude.prompt(None, obj! { "sessionId" => arch_coord.as_str(), "prompt" => arr![obj! { "type" => "text", "text" => "hello" }] }).unwrap();
    t.call("archive", obj! { "projectId" => pid_arch.as_str() }).unwrap();

    // Past the ordinary 20-minute limit: ordinary, task, earlier coordinator, and archived project's coordinator close;
    // both active current coordinators stay loaded.
    let base = rt::now_ms();
    let closed_20 = t.claude.close_idle_sessions(base + 20 * MIN + 1000);
    for sid in [&ordinary, &task_sid, &old_coord, &arch_coord] {
        assert!(closed_20.contains(sid), "expected {} closed at ordinary limit, got {:?}", sid, closed_20);
        assert!(!is_loaded(&t.claude, sid));
    }
    assert!(is_loaded(&t.claude, &coord), "current coordinator must stay loaded past ordinary limit");
    assert!(t.claude.close_idle_sessions(base + 59 * MIN).is_empty(), "current coordinator stays loaded before 60m");
    assert!(is_loaded(&t.claude, &coord));

    // Past 60 minutes: claude's coordinator closes; codex's (idleCloseMin = 90 > 60) stays loaded until 90m.
    assert_eq!(t.claude.close_idle_sessions(base + 60 * MIN + 1000), vec![coord.clone()]);
    assert!(!is_loaded(&t.claude, &coord), "current coordinator must close past 60m");
    assert!(t.codex.close_idle_sessions(base + 60 * MIN + 1000).is_empty(), "higher idleCloseMin (90m) must win over 60m");
    assert!(is_loaded(&t.codex, &coord_codex));
    assert_eq!(t.codex.close_idle_sessions(base + 90 * MIN + 1000), vec![coord_codex.clone()]);
    assert!(!is_loaded(&t.codex, &coord_codex));

    // Reload coordinator and replace it via undo: old coordinator closes at 20m, replacement uses 60m.
    t.claude.ensure_loaded(&coord, None).unwrap();
    t.claude.prompt(Some(&t.phone), obj! { "sessionId" => coord.as_str(), "prompt" => arr![obj! { "type" => "text", "text" => "turn 1" }] }).unwrap();
    let undo = t.claude.undo(Some(&t.phone), &obj! { "sessionId" => coord.as_str(), "userIndex" => 1, "revertFiles" => false }).unwrap();
    let replaced_coord = undo.get("newSessionId").to_js_string();
    assert_ne!(replaced_coord, coord);
    t.wait("coordinator updated after undo", || (t.project(&pid).coordinator.session_id.as_deref() == Some(replaced_coord.as_str())).then_some(()));
    t.claude.unwatch(&coord, &t.phone);
    t.claude.unwatch(&replaced_coord, &t.phone);
    let after_undo = rt::now_ms();
    assert_eq!(t.claude.close_idle_sessions(after_undo + 20 * MIN + 1000), vec![coord.clone()]);
    assert!(!is_loaded(&t.claude, &coord));
    assert!(is_loaded(&t.claude, &replaced_coord), "post-undo coordinator must stay loaded past ordinary limit");

    // After archiving, the ordinary 20-minute limit applies immediately.
    t.call("archive", obj! { "projectId" => pid.as_str() }).unwrap();
    assert_eq!(t.claude.close_idle_sessions(after_undo + 20 * MIN + 1000), vec![replaced_coord.clone()]);
    assert!(!is_loaded(&t.claude, &replaced_coord), "archived coordinator must close at ordinary limit");

    // Restoring (unarchiving) restores the 60-minute limit once loaded.
    t.call("restore", obj! { "projectId" => pid.as_str() }).unwrap();
    t.claude.ensure_loaded(&replaced_coord, None).unwrap();
    let after_restore = rt::now_ms();
    assert!(t.claude.close_idle_sessions(after_restore + 20 * MIN + 1000).is_empty());
    assert!(is_loaded(&t.claude, &replaced_coord), "restored coordinator must stay loaded past ordinary limit");

    // After a bridge restart (introduce from projects.json): archived project's coordinator closes at ordinary limit,
    // while active project's current coordinator stays loaded until 60m.
    t.p.save_now();
    t.p.stop();
    let mut t = t;
    t.p = Projects::new(ProjectsOptions::new(vec![]));
    t.p = t.open_projects();
    t.claude.ensure_loaded(&arch_coord, None).unwrap();
    let after_restart = rt::now_ms();
    assert_eq!(t.claude.close_idle_sessions(after_restart + 20 * MIN + 1000), vec![arch_coord.clone()]);
    assert!(!is_loaded(&t.claude, &arch_coord), "archived coordinator reloaded after restart must close at ordinary limit");
    assert!(is_loaded(&t.claude, &replaced_coord), "active coordinator stays loaded past ordinary limit after restart");
    assert_eq!(t.claude.close_idle_sessions(after_restart + 60 * MIN + 1000), vec![replaced_coord.clone()]);
    assert!(!is_loaded(&t.claude, &replaced_coord));

    // Open elsewhere still takes precedence and releases a current coordinator immediately.
    t.claude.ensure_loaded(&replaced_coord, None).unwrap();
    *lock_state.lock().unwrap() = obj! {
        "now" => 2000,
        "held" => arr![obj! { "sessionId" => replaced_coord.as_str(), "pid" => 4242, "entrypoint" => "cli", "status" => "busy", "basis" => "busy" }],
        "touched" => obj! {}
    };
    assert_eq!(t.claude.sweep_locks(), vec![replaced_coord.clone()]);
    assert!(!is_loaded(&t.claude, &replaced_coord), "coordinator open elsewhere must still be released");

    // Changed elsewhere (touched > ext_baseline) also releases a current coordinator.
    *lock_state.lock().unwrap() = obj! { "now" => 3000, "held" => arr![], "touched" => obj! {} };
    t.claude.attach(None, &obj! { "sessionId" => replaced_coord.as_str() }).unwrap();
    assert!(is_loaded(&t.claude, &replaced_coord));
    *lock_state.lock().unwrap() = obj! { "now" => 4000, "held" => arr![], "touched" => obj! { replaced_coord.as_str() => 3500 } };
    assert_eq!(t.claude.sweep_locks(), vec![replaced_coord.clone()]);
    assert!(!is_loaded(&t.claude, &replaced_coord), "coordinator changed elsewhere must still be released");

    t.done();
}

#[test]
fn idle_compaction_updates_last_active_at_start_and_end_without_sticking() {
    use crate::hub::COORDINATOR_IDLE_CLOSE_MS;
    const MIN: u64 = 60 * 1000;

    let t = setup_with(|id, o| {
        if id == "claude" {
            o.idle_close_ms = 20 * MIN;
            o.prompt_cache = crate::usage::cache::CachePolicy::Reported;
        }
    }, false);
    let is_loaded = |sid: &str| t.claude.session_view(sid).is_some_and(|v| v.loaded);
    let last_active = |sid: &str| t.claude.lock().sessions.get(sid).unwrap().last_active;
    let set_last_active = |sid: &str, ts: u64| { t.claude.lock().sessions.get_mut(sid).unwrap().last_active = ts; };

    let pid = t.create(obj! {});
    let coord = t.project(&pid).coordinator.session_id.unwrap();
    let meta = || obj! { "claudeCode" => obj! { "toolName" => "compact" } };

    // Simulate 54 idle minutes (just when claude-agent-acp triggers idle /compact).
    let now = rt::now_ms();
    set_last_active(&coord, now - 54 * MIN);
    assert!(t.claude.close_idle_sessions(now).is_empty(), "54m idle is still under 60m limit");

    // 1. Compaction starts: last_active jumps forward, staying loaded 59m later, and if it never ends it still closes at 60m.
    let before_start = rt::now_ms();
    t.claude.on_agent_notification("session/update", obj! {
        "sessionId" => coord.as_str(),
        "update" => obj! { "sessionUpdate" => "tool_call", "toolCallId" => "c1", "title" => "Compact conversation", "kind" => "think", "status" => "in_progress", "_meta" => meta() }
    });
    let start_active = last_active(&coord);
    assert!(start_active >= before_start, "compaction start must update last_active");
    assert!(t.claude.close_idle_sessions(start_active + 59 * MIN).is_empty(), "must stay loaded 59m after compaction start");
    assert!(is_loaded(&coord));
    assert_eq!(t.claude.close_idle_sessions(start_active + COORDINATOR_IDLE_CLOSE_MS), vec![coord.clone()], "unfinished compaction must still close 60m after start");
    assert!(!is_loaded(&coord));

    // 2. Compaction start + end: end updates last_active again and starts a fresh 60-minute idle window.
    t.claude.ensure_loaded(&coord, None).unwrap();
    let before_start2 = rt::now_ms();
    t.claude.on_agent_notification("session/update", obj! {
        "sessionId" => coord.as_str(),
        "update" => obj! { "sessionUpdate" => "tool_call", "toolCallId" => "c2", "title" => "Compact conversation", "kind" => "think", "status" => "in_progress", "_meta" => meta() }
    });
    assert!(last_active(&coord) >= before_start2);
    set_last_active(&coord, before_start2 - 10_000);
    let before_end = rt::now_ms();
    t.claude.on_agent_notification("session/update", obj! {
        "sessionId" => coord.as_str(),
        "update" => obj! { "sessionUpdate" => "tool_call_update", "toolCallId" => "c2", "status" => "completed", "_meta" => meta() }
    });
    t.claude.on_agent_notification("session/update", obj! {
        "sessionId" => coord.as_str(),
        "update" => obj! { "sessionUpdate" => "tool_call_update", "toolCallId" => "c2", "_meta" => meta(),
            "rawOutput" => obj! { "trigger" => "idle", "preTokens" => 260_000, "postTokens" => 20_000, "durationMs" => 45_000 } }
    });
    let end_active = last_active(&coord);
    assert!(end_active >= before_end, "compaction end must update last_active");
    assert!(t.claude.close_idle_sessions(end_active + 59 * MIN).is_empty(), "fresh 60m window must start after compaction ends");
    assert!(is_loaded(&coord));
    assert_eq!(t.claude.close_idle_sessions(end_active + COORDINATOR_IDLE_CLOSE_MS), vec![coord.clone()]);
    assert!(!is_loaded(&coord));

    // 3. Raw SDK assistant message (model request outside a Leash prompt) also advances last_active.
    t.claude.ensure_loaded(&coord, None).unwrap();
    let before_raw = rt::now_ms();
    set_last_active(&coord, before_raw - 54 * MIN);
    t.claude.on_agent_notification("_claude/sdkMessage", obj! {
        "sessionId" => coord.as_str(),
        "message" => obj! {
            "type" => "assistant",
            "parent_tool_use_id" => Value::Null,
            "message" => obj! { "id" => "m1", "model" => "claude-opus-5-6", "usage" => obj! { "input_tokens" => 100, "output_tokens" => 10 } }
        }
    });
    let raw_active = last_active(&coord);
    assert_eq!(raw_active, last_active(&coord));
    assert!(raw_active >= before_raw, "raw SDK assistant message must update last_active");
    assert!(t.claude.close_idle_sessions(raw_active + 59 * MIN).is_empty());
    assert!(is_loaded(&coord));

    t.done();
}

#[test]
fn fallback_notices_fire_for_each_unavailable_coordinator_case_and_user_task_replies_mark_by_user() {
    let t = setup();

    // 1. Wakes switched off: failed task -> Waiting, finished round -> Through.
    let pid = t.create(Value::object());
    t.call("update", obj! { "projectId" => pid.as_str(), "wakes" => false }).unwrap();
    let tid = t.spawn(&pid, "Off", "mock: say done", Value::object());
    t.until(&pid, &tid, ProjectTaskStatus::ReadyForReview);
    let n = t.wait("through when wakes off", || t.notices_now().into_iter().last());
    assert!(matches!(n, Notice::Through { ready: 1, total: 1, .. }), "{:?}", n);

    // 2. Wake limit reached with news held: emits fallback notice once.
    let pid2 = t.create(Value::object());
    { t.p.lock().project_mut(&pid2).unwrap().wakes_used = WAKE_LIMIT; }
    let before = t.notices().len();
    let tid2 = t.spawn(&pid2, "Held", "mock: say done", Value::object());
    t.until(&pid2, &tid2, ProjectTaskStatus::ReadyForReview);
    let n = t.wait("through when held", || t.notices_now().into_iter().nth(before));
    assert!(matches!(n, Notice::Through { ready: 1, total: 1, .. }), "{:?}", n);
    assert!(t.project(&pid2).wakes.held);

    // 3. Coordinator conversation gone: emits fallback notice once.
    let pid3 = t.create(Value::object());
    let before = t.notices().len();
    let tid3 = t.spawn(&pid3, "NoCoord", "mock: slow", Value::object());
    t.wait("running", || Some(()).filter(|_| t.task(&pid3, &tid3).running));
    { t.p.lock().project_mut(&pid3).unwrap().coordinator.session_id = None; }
    t.until(&pid3, &tid3, ProjectTaskStatus::ReadyForReview);
    let n = t.wait("through when coordinator session gone", || t.notices_now().into_iter().nth(before));
    assert!(matches!(n, Notice::Through { ready: 1, total: 1, .. }), "{:?}", n);

    // 4. Coordinator agent down while task runs on another ready agent (codex): emits fallback notice once.
    let pid4 = t.create(Value::object());
    let before = t.notices().len();
    let tid4 = t.spawn(&pid4, "CodexTask", "mock: slow", obj! { "agent" => "codex" });
    t.wait("codex running", || Some(()).filter(|_| t.task(&pid4, &tid4).running));
    t.claude.stop();
    t.until(&pid4, &tid4, ProjectTaskStatus::ReadyForReview);
    let n = t.wait("through when coordinator agent down", || t.notices_now().into_iter().nth(before));
    assert!(matches!(n, Notice::Through { ready: 1, total: 1, .. }), "{:?}", n);

    // 5. Task the user replies to directly marks place.by_user = true and does not emit a duplicate Through notice.
    let before = t.notices().len();
    t.call("taskReply", obj! { "projectId" => pid4.as_str(), "taskId" => tid4.as_str(), "text" => "follow up" }).unwrap();
    let x = t.until(&pid4, &tid4, ProjectTaskStatus::ReadyForReview);
    assert!(t.p.place("codex", x.session_id.as_deref().unwrap()).unwrap().by_user);
    rt::sleep_ms(60);
    assert_eq!(t.notices().len(), before, "direct user task turn uses TurnEnd, not Notice::Through");

    t.done();
}

#[test]
fn peer_bound_project_binds_coordinator_and_routes_task_worktrees_to_desktop_peer() {
    let home = std::env::temp_dir().join(format!("leash-proj-peer-{}", crate::crypto::random_hex(4))).to_string_lossy().into_owned();
    std::fs::create_dir_all(format!("{}/.leash", home)).unwrap();

    let peers = crate::workspace::WorkspacePeers::new(Some(&format!("{}/.leash", home)));
    let peer_calls: Arc<Mutex<Vec<(String, Vec<String>)>>> = Arc::new(Mutex::new(Vec::new()));
    let peers_cb = peers.clone();
    let calls_cb = peer_calls.clone();
    let peer_client = Client::new(42, Box::new(move |msg| {
        if msg.get("op").as_str() != Some("workspace_request") { return; }
        let id = msg.get("id").to_js_string();
        let kind = msg.get("kind").to_js_string();
        let payload_str = msg.get("payload").to_js_string();
        let payload = crate::json::parse(&payload_str).unwrap_or(Value::Null);
        if kind != "worktree" { return; }
        let op = payload.get("op").to_js_string();
        let args: Vec<String> = payload.get("args").items().iter().map(Value::to_js_string).collect();
        calls_cb.lock().unwrap().push((op.clone(), args.clone()));
        let resp_json = match op.as_str() {
            "create" => {
                let project = args.get(1).cloned().unwrap_or_default();
                let task = args.get(2).cloned().unwrap_or_default();
                let branch = args.get(3).cloned().unwrap_or_else(|| "leash/t".into());
                let wt = format!(r"C:\Users\me\.leash\worktrees\{}\{}", project, task);
                obj! {
                    "supported" => true,
                    "root" => r"D:\Projects\Demo",
                    "path" => wt.as_str(),
                    "cwd" => wt.as_str(),
                    "branch" => branch,
                    "base" => "main",
                    "baseHead" => "abc1234",
                    "dirty" => false,
                }
            }
            "status" => obj! {
                "exists" => true,
                "head" => "def5678",
                "subject" => "feat: work",
                "branch" => "leash/wt-task",
                "ahead" => 1,
                "dirty" => false,
                "commits" => arr![obj! { "hash" => "def5678", "subject" => "feat: work" }],
            },
            "merge" if calls_cb.lock().unwrap().iter().filter(|(op, _)| op == "merge").count() == 1 => obj! {
                "merged" => false,
                "reason" => "busy",
                "message" => "npm run watch",
            },
            "merge" => obj! {
                "merged" => true,
                "into" => "main",
                "head" => "9999999",
                "removed" => true,
            },
            "remove" => obj! {
                "removed" => true,
                "branchGone" => true,
            },
            _ => obj! { "error" => "unexpected op" },
        };
        let peers_reply = peers_cb.clone();
        rt::spawn("peer-wt-reply", move || {
            peers_reply.on_response(42, WorkspaceResponseFrame {
                id,
                ok: true,
                payload: Some(resp_json.to_json()),
                error: None,
            });
        });
    }), Map::new());

    assert!(peers.announce(&peer_client, WorkspaceAnnounceFrame {
        peer_id: "win-14900k".into(),
        name: "Win 14900K".into(),
        platform: WorkspacePeerPlatform::Windows,
        enabled: true,
        home: r"C:\Users\me".into(),
        roots: vec![r"D:\Projects\Demo".into()],
        mcp_servers: vec![],
        skills: vec![],
        abilities: Some(vec![crate::protocol::WorkspaceAbility::Tools]),
    }));

    let proj_ext = Arc::new(ProjectExtension::new());
    let ws_host = ExtensionHost::new(HostOptions {
        extensions: vec![
            proj_ext.clone(),
            Arc::new(crate::workspace::WorkspaceExtension::with_peers(None, None, peers.clone())),
        ],
        state_dir: Some(format!("{}/.leash", home)),
        version: "test".into(),
        log: Arc::new(|_| {}),
        relay_command: vec![node(), here("tests/fixtures/mcp-relay.mjs")],
    });
    let claude = Hub::new(HubOptions {
        id: "claude".into(),
        label: "Claude Code".into(),
        agent_command: node(),
        agent_args: vec![here("tests/fixtures/mock-agent.mjs")],
        log: Arc::new(|_| {}),
        home: home.clone(),
        locks: Locks::Off,
        idle_close_ms: 0,
        extensions: Some(ws_host as Arc<dyn crate::hub::ExtensionsApi>),
        workspace_peers: Some(peers.clone()),
        ..Default::default()
    });
    claude.start_agent();
    let phone = Client::new(1, Box::new(|_| {}), Map::new());
    claude.attach_client(&phone);

    let p = Projects::new(ProjectsOptions {
        dir: Some(format!("{}/.leash", home)),
        timing: QUICK,
        workspace_peers: Some(peers.clone()),
        ..ProjectsOptions::new(vec![claude.clone()])
    });
    proj_ext.set_projects(&p);

    // 1. Create project bound to Windows desktop peer.
    let ws_ref = SessionWorkspaceRef {
        peer_id: "win-14900k".into(),
        peer_name: Some("Win 14900K".into()),
        root: r"D:\Projects\Demo".into(),
        mcp_servers: Some(vec!["unity".into()]),
        skills: Some(vec!["shader".into()]),
    };
    let created = p.handle("projects/create", &obj! {
        "name" => "Win Game",
        "agent" => "claude",
        "cwd" => r"D:\Projects\Demo",
        "workspace" => to_value(&ws_ref),
    }).unwrap();
    let pid = created.at(&["project", "id"]).to_js_string();
    let mut coord_sid = None;
    for _ in 0..300 {
        if let Some(proj) = p.board().projects.into_iter().find(|x| x.id == pid) {
            if proj.coordinator.session_id.is_some() {
                assert_eq!(proj.workspace, Some(ws_ref.clone()));
                coord_sid = proj.coordinator.session_id;
                break;
            }
        }
        rt::sleep_ms(10);
    }
    let coord_sid = coord_sid.expect("coordinator started");

    // Coordinator session must be bound to the desktop peer with the project's root, MCP, and Skills.
    let coord_binding = peers.session_workspace(&coord_sid).expect("coordinator workspace binding");
    assert_eq!(coord_binding, ws_ref);

    // 2. Spawning a worktree task routes `create` to the desktop peer and binds task session to the worktree path.
    let spawn_res = p.tool_call("claude", &coord_sid, "spawn_task", &obj! {
        "title" => "WT Task",
        "prompt" => "mock: say done",
        "isolation" => "worktree",
    });
    assert!(!spawn_res.get("isError").truthy(), "spawn failed: {}", spawn_res.to_json());
    let said = spawn_res.to_js_string();
    let tid = said.split_once('[').unwrap().1.split_once(']').unwrap().0.to_string();

    let mut task_done = None;
    for _ in 0..400 {
        let d: ProjectTaskDetail = from_value(&p.handle("projects/task", &ids(&pid, &tid)).unwrap()).unwrap();
        if d.task.status == ProjectTaskStatus::ReadyForReview && !d.task.running {
            task_done = Some(d.task);
            break;
        }
        rt::sleep_ms(10);
    }
    let task_done = task_done.expect("task ready for review");
    let task_sid = task_done.session_id.clone().expect("task session id");
    let expected_wt = format!(r"C:\Users\me\.leash\worktrees\{}\{}", pid, tid);
    let task_binding = peers.session_workspace(&task_sid).expect("task workspace binding");
    assert_eq!(task_binding.peer_id, "win-14900k");
    assert_eq!(task_binding.root, expected_wt);
    assert_eq!(task_binding.mcp_servers, Some(vec!["unity".to_string()]));
    assert_eq!(task_binding.skills, Some(vec!["shader".to_string()]));

    // 3. Merging the worktree routes `merge` to the desktop peer.
    let merge = || p.handle("projects/taskWorktree", &obj! { "projectId" => pid.as_str(), "taskId" => tid.as_str(), "action" => "merge" });
    let refused = merge().unwrap_err().problem.expect("a kind");
    assert_eq!((refused.kind, refused.command.as_deref()), (CallFailure::CommandRunning, Some("npm run watch")), "a command still runs there");
    merge().unwrap();
    let recorded: Vec<String> = peer_calls.lock().unwrap().iter().map(|(op, _)| op.clone()).collect();
    assert!(recorded.contains(&"create".to_string()), "expected worktree create on peer: {:?}", recorded);
    assert!(recorded.contains(&"merge".to_string()), "expected worktree merge on peer: {:?}", recorded);

    // 4. FileScope for a peer-bound project accepts Windows paths inside the project root and rejects outside paths.
    let hubs: HashMap<String, Hub> = [("claude".into(), fake_hub("claude", "/home/docker", false))].into_iter().collect();
    let places = Places::default();
    let mut pr = stub_project("p-win", "claude", r"D:\Projects\Demo", vec![stub_task("t1", "claude", r"D:\Projects\Demo")]);
    pr.workspace = Some(ws_ref);
    let scope = FileScope::for_task(&hubs, &places, std::slice::from_ref(&pr), &pr, &pr.tasks[0], false);
    assert!(scope.contains(r"D:\Projects\Demo\src\main.cpp"));
    assert!(scope.contains("src/main.cpp"));
    assert!(!scope.contains(r"C:\Windows\System32\cmd.exe"));

    p.stop();
    claude.stop();
    let _ = std::fs::remove_dir_all(&home);
}

#[test]
fn peer_project_spawn_task_folder_is_confined_to_project_root() {
    use super::tools::resolve_peer_task_folder;
    use crate::platform::Platform;

    // POSIX peer: default, valid subfolder, valid absolute inside root, valid ~ inside root
    assert_eq!(resolve_peer_task_folder("/Users/me/code/app", "", Some("/Users/me"), Platform::Posix).unwrap(), "/Users/me/code/app");
    assert_eq!(resolve_peer_task_folder("/Users/me/code/app", "packages/ui", Some("/Users/me"), Platform::Posix).unwrap(), "/Users/me/code/app/packages/ui");
    assert_eq!(resolve_peer_task_folder("/Users/me/code/app", "sub/../ok", Some("/Users/me"), Platform::Posix).unwrap(), "/Users/me/code/app/ok");
    assert_eq!(resolve_peer_task_folder("/Users/me/code/app", "~/code/app/sub", Some("/Users/me"), Platform::Posix).unwrap(), "/Users/me/code/app/sub");
    // POSIX escapes rejected: ~, ~/.ssh, .., sibling prefix, /etc, offline ~
    for bad in ["~", "~/.ssh", "../other", "sub/../../other", "/Users/me/code/app-other", "/etc/passwd", "file:///etc/passwd"] {
        assert!(resolve_peer_task_folder("/Users/me/code/app", bad, Some("/Users/me"), Platform::Posix).is_err(), "must reject {}", bad);
    }
    assert!(resolve_peer_task_folder("/Users/me/code/app", "~", None, Platform::Posix).is_err());

    // Windows peer: default, subfolder, case-insensitive inside root
    assert_eq!(resolve_peer_task_folder(r"D:\Projects\Demo", "", Some(r"C:\Users\me"), Platform::Win32).unwrap(), r"D:\Projects\Demo");
    assert_eq!(resolve_peer_task_folder(r"D:\Projects\Demo", r"src\ui", Some(r"C:\Users\me"), Platform::Win32).unwrap(), r"D:\Projects\Demo\src\ui");
    assert!(resolve_peer_task_folder(r"D:\Projects\Demo", r"d:\projects\demo\sub", Some(r"C:\Users\me"), Platform::Win32).is_ok());
    // Windows escapes rejected: ~, .., other drive, drive-relative, UNC, sibling prefix
    for bad in ["~", r"~\.ssh", r"..\Secret", r"C:\Windows\System32", "D:other", r"\\server\share", r"D:\Projects\Demo2"] {
        assert!(resolve_peer_task_folder(r"D:\Projects\Demo", bad, Some(r"C:\Users\me"), Platform::Win32).is_err(), "must reject {}", bad);
    }

    // End-to-end spawn_task refuses escaping folder on a peer-bound project
    let home = std::env::temp_dir().join(format!("leash-proj-confine-{}", crate::crypto::random_hex(4))).to_string_lossy().into_owned();
    std::fs::create_dir_all(format!("{}/.leash", home)).unwrap();
    let peers = crate::workspace::WorkspacePeers::new(Some(&format!("{}/.leash", home)));
    let peer_client = Client::new(77, Box::new(|_| {}), Map::new());
    peers.announce(&peer_client, WorkspaceAnnounceFrame {
        peer_id: "mac-desk".into(), name: "Mac".into(), platform: WorkspacePeerPlatform::Macos,
        enabled: true, home: "/Users/me".into(), roots: vec![], mcp_servers: vec![], skills: vec![],
        abilities: None,
    });
    let proj_ext = Arc::new(ProjectExtension::new());
    let ws_host = ExtensionHost::new(HostOptions {
        extensions: vec![
            proj_ext.clone(),
            Arc::new(crate::workspace::WorkspaceExtension::with_peers(None, None, peers.clone())),
        ],
        state_dir: Some(format!("{}/.leash", home)),
        version: "test".into(),
        log: Arc::new(|_| {}),
        relay_command: vec![node(), here("tests/fixtures/mcp-relay.mjs")],
    });
    let claude = Hub::new(HubOptions {
        id: "claude".into(), label: "Claude Code".into(),
        agent_command: node(), agent_args: vec![here("tests/fixtures/mock-agent.mjs")],
        log: Arc::new(|_| {}), home: home.clone(), locks: Locks::Off, idle_close_ms: 0,
        extensions: Some(ws_host as Arc<dyn crate::hub::ExtensionsApi>),
        workspace_peers: Some(peers.clone()), ..Default::default()
    });
    claude.start_agent();
    let phone = Client::new(1, Box::new(|_| {}), Map::new());
    claude.attach_client(&phone);
    let p = Projects::new(ProjectsOptions {
        dir: Some(format!("{}/.leash", home)), timing: QUICK, workspace_peers: Some(peers),
        ..ProjectsOptions::new(vec![claude.clone()])
    });
    proj_ext.set_projects(&p);
    let ws_ref = SessionWorkspaceRef { peer_id: "mac-desk".into(), peer_name: Some("Mac".into()), root: "/Users/me/code/app".into(), mcp_servers: None, skills: None };
    let created = p.handle("projects/create", &obj! { "name" => "App", "agent" => "claude", "cwd" => "/Users/me/code/app", "workspace" => to_value(&ws_ref) }).unwrap();
    let pid = created.at(&["project", "id"]).to_js_string();
    let mut coord_sid = None;
    for _ in 0..300 {
        if let Some(proj) = p.board().projects.into_iter().find(|x| x.id == pid) && proj.coordinator.session_id.is_some() {
            coord_sid = proj.coordinator.session_id; break;
        }
        rt::sleep_ms(10);
    }
    let coord_sid = coord_sid.expect("coordinator");
    let escaped = p.tool_call("claude", &coord_sid, "spawn_task", &obj! { "title" => "Escape", "prompt" => "read ~/.ssh", "folder" => "~" });
    assert!(escaped.get("isError").truthy(), "expected error for folder '~': {}", escaped.to_json());
    assert!(escaped.at(&["content"]).idx(0).get("text").str_or_empty().contains("escapes project root"));
    p.stop();
    claude.stop();
    let _ = std::fs::remove_dir_all(&home);
}

#[test]
fn git_locks_are_isolated_per_computer_so_a_sleeping_peer_does_not_block_local_or_other_peers() {
    let p = Projects::new(ProjectsOptions::new(vec![]));
    let slow_peer = p.git_lock(Some("win-sleeping"));
    let _held = slow_peer.lock().unwrap();
    // Local bridge (None) and another desktop peer must acquire their git locks without blocking.
    let local = p.git_lock(None);
    assert!(local.try_lock().is_ok(), "local bridge git lock must not be blocked by a sleeping peer");
    let other_peer = p.git_lock(Some("mac-awake"));
    assert!(other_peer.try_lock().is_ok(), "another peer's git lock must not be blocked by a sleeping peer");
    // Same peer still serializes.
    assert!(p.git_lock(Some("win-sleeping")).try_lock().is_err(), "same peer must still serialize git ops");
    p.stop();
}
