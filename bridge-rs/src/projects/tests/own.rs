//! A task in a folder of the bridge's own computer, for an agent in a container there (projects/own.rs): Codex plays that
//! agent here, Claude Code the one that sees the folder.

use super::*;
use crate::hub::ExtensionsApi;
use crate::workspace::{own::FOLDER, WorkspaceExtension, WorkspacePeers};
use ProjectTaskStatus::ReadyForReview;

const MAC: &str = "mac-1";

struct Own { t: T, peers: Arc<WorkspacePeers>, base: String, game: String }

/// What an app saw: (kind, root, the worktree operation).
type Seen = Arc<Mutex<Vec<(String, Option<String>, String)>>>;

fn projects(t: &T, peers: &Arc<WorkspacePeers>) -> Projects {
    let p = Projects::new(ProjectsOptions { dir: Some(format!("{}/.leash", t.home)), timing: QUICK, workspace_peers: Some(peers.clone()), ..ProjectsOptions::new(vec![t.claude.clone(), t.codex.clone()]) });
    if let Some(e) = &t.ext { e.set_projects(&p); }
    p
}

/// container: what the configuration says of Codex (None: nothing, it is to be found out).
fn start(container: Option<bool>) -> Own {
    let base = std::env::temp_dir().join(format!("leash-own-{}", crate::crypto::random_hex(4))).to_string_lossy().into_owned();
    std::fs::create_dir_all(format!("{}/private", base)).unwrap();
    let peers = WorkspacePeers::new(Some(&base));
    peers.keep_words_in(format!("{}/private", base));
    let ext = Arc::new(ProjectExtension::new());
    let host: Arc<dyn ExtensionsApi> = ExtensionHost::new(HostOptions {
        extensions: vec![ext.clone(), Arc::new(WorkspaceExtension::with_peers(None, None, peers.clone()))],
        state_dir: Some(base.clone()), version: "test".into(), log: Arc::new(|_| {}), relay_command: vec![node(), here("tests/fixtures/mcp-relay.mjs")],
    });
    let mut t = setup_with(|id, o| {
        o.extensions = Some(host.clone());
        o.workspace_peers = Some(peers.clone());
        if id == "codex" { o.remote = Some(true); o.container = container; o.agent_env.insert("MOCK_MCP_ACP".into(), "1".into()); }
    }, false);
    // both mocks number their conversations from s1: advance claude so WorkspacePeers (keyed by sessionId) never collides
    for _ in 0..9 { let _ = t.claude.new_session(None, obj! { "cwd" => t.home.as_str() }); }
    t.ext = Some(ext);
    t.p.stop();
    t.p = Projects::new(ProjectsOptions::new(vec![]));
    t.p = projects(&t, &peers);
    let game = format!("{}/game", t.home);
    Own { t, peers, base, game }
}

impl Own {
    /// The Leash app of a computer whose user's own folder is `private`, and which opens `allowed` and its worktrees to agents.
    fn app(&self, client: u64, private: &str, allowed: &[&str]) -> (ClientRef, Seen) {
        let seen: Seen = Arc::default();
        let (s, peers, private, allowed) = (seen.clone(), Arc::downgrade(&self.peers), private.to_string(), allowed.iter().map(|a| a.to_string()).collect::<Vec<_>>());
        let c = Client::new(client, Box::new(move |m| {
            if m.get("op").as_str() != Some("workspace_request") { return; }
            let q = crate::json::parse(m.get("payload").str_or_empty()).unwrap();
            let (id, kind, root) = (m.get("id").to_js_string(), m.get("kind").to_js_string(), m.get("root").as_str().map(String::from));
            s.lock().unwrap().push((kind.clone(), root.clone(), q.get("op").str_or_empty().to_string()));
            let (peers, private, allowed) = (peers.clone(), private.clone(), allowed.clone());
            rt::spawn("app", move || {
                let real = |p: &str| std::fs::canonicalize(p).ok();
                let opens = root.as_deref().is_some_and(|r| allowed.iter().any(|a| real(a).is_some() && real(a) == real(r)) || (!allowed.is_empty() && r.replace('\\', "/").contains("/.leash/worktrees/")));
                let r: Result<Value, String> = match kind.as_str() {
                    "sameComputer" => std::fs::read_to_string(format!("{}/{}/{}", private, FOLDER, q.get("id").str_or_empty())).map(|w| obj! { "word" => w }).map_err(|_| "There is no such word here.".into()),
                    _ if !opens => Err("This folder is not one of the allowed folders.".into()),
                    "browse" => Ok(Value::object()),
                    "worktree" => {
                        let o = Command::new(node()).arg(here("../bridge/remote/helper.mjs")).arg(format!("worktree-{}", q.get("op").str_or_empty())).args(q.get("args").items().iter().map(Value::to_js_string)).output().unwrap();
                        crate::json::parse(String::from_utf8_lossy(&o.stdout).trim()).map_err(|_| String::from_utf8_lossy(&o.stderr).into_owned())
                    }
                    _ => Err(format!("unexpected: {}", kind)),
                };
                let (ok, payload, error) = match r { Ok(v) => (true, Some(v.to_json()), None), Err(e) => (false, None, Some(e)) };
                if let Some(p) = peers.upgrade() { p.on_response(client, WorkspaceResponseFrame { id, ok, payload, error }); }
            });
        }), Map::new());
        (c, seen)
    }
    fn announce(&self, c: &ClientRef, peer: &str, enabled: bool) {
        self.peers.announce(c, WorkspaceAnnounceFrame {
            enabled, peer_id: peer.into(), name: "MacBook Pro".into(), platform: WorkspacePeerPlatform::Macos, home: self.t.home.clone(), roots: vec![self.game.clone()], mcp_servers: vec![WorkspaceMcpServerInfo { id: "db".into(), name: "DB".into(), transport: "stdio".into(), tool_count: 0, tools: None, error: None }],
            skills: vec![], abilities: Some(vec![WorkspaceAbility::Tools, WorkspaceAbility::SameComputer]),
        });
    }
    /// The app of this computer, which opens the project's folder.
    fn mac(&self) -> (ClientRef, Seen) {
        let (c, seen) = self.app(5, &format!("{}/private", self.base), &[&self.game]);
        self.announce(&c, MAC, true);
        (c, seen)
    }
    fn bound(&self, root: &str) -> SessionWorkspaceRef { SessionWorkspaceRef { peer_id: MAC.into(), peer_name: Some("MacBook Pro".into()), root: root.into(), mcp_servers: Some(vec![]), skills: Some(vec![]) } }
    fn binding(&self, x: &ProjectTask) -> Option<SessionWorkspaceRef> { self.peers.session_workspace(x.session_id.as_deref().unwrap()) }
    fn rec(&self, pid: &str, tid: &str) -> TaskRec { self.t.p.lock().project(pid).unwrap().task(tid).unwrap().clone() }
    /// What the coordinator is told when Codex cannot have a task. No task comes of it.
    fn refused(&self, pid: &str) -> String {
        let before = self.t.project(pid).tasks.len();
        let e = self.t.tool(pid, "spawn_task", obj! { "title" => "No", "prompt" => "mock: say no", "agent" => "codex" }).unwrap_err();
        assert_eq!(self.t.project(pid).tasks.len(), before);
        e
    }
    fn hand(&self, pid: &str, tid: &str, to: &str) -> ProjectTask {
        self.try_hand(pid, tid, to, None).unwrap();
        self.t.wait("handed on", || Some(self.t.task(pid, tid)).filter(|x| x.agent == to && x.handoff.is_none() && x.status == ReadyForReview && !x.running))
    }
    fn try_hand(&self, pid: &str, tid: &str, to: &str, folder: Option<&str>) -> RpcResult {
        let mut q = ids(pid, tid);
        q.set("to", to);
        if let Some(f) = folder { q.set("cwd", f); }
        self.t.call("taskHandoff", q)
    }
    fn repo(&self) {
        let r = &self.game;
        git(r, &["init", "-q", "-b", "main"]);
        git(r, &["config", "user.name", "t"]); git(r, &["config", "user.email", "t@example.invalid"]); git(r, &["config", "core.autocrlf", "false"]);
        put(r, "a.txt", "one\n");
        git(r, &["add", "."]); git(r, &["commit", "-q", "-m", "start"]);
    }
    fn commit(&self, dir: &str, name: &str) { put(dir, name, "two\n"); git(dir, &["add", "."]); git(dir, &["commit", "-q", "-m", name]); }
    fn merge(&self, pid: &str, tid: &str) { let mut q = ids(pid, tid); q.set("action", "merge"); self.t.call("taskWorktree", q).unwrap(); }
    fn done(self) { let Own { t, base, .. } = self; t.done(); let _ = std::fs::remove_dir_all(base); }
}

fn kinds(seen: &Seen) -> Vec<String> { seen.lock().unwrap().iter().map(|s| s.0.clone()).collect() }
const IN_CONTAINER: &str = "runs in a container on this computer";
const ASK: &str = "Ask the user which folder there has this project";

#[test]
fn a_task_for_an_agent_in_a_container_works_through_the_app_here_and_nothing_else_changes() {
    let mut o = start(Some(true));
    let (_mac, seen) = o.mac();
    let pid = o.t.create(Value::object());
    let near = o.t.spawn(&pid, "Near", "mock: say near", Value::object());
    o.t.until(&pid, &near, ReadyForReview);
    assert!(seen.lock().unwrap().is_empty(), "nobody needed it yet");
    let tid = o.t.spawn(&pid, "Far", "mock: say far", obj! { "agent" => "codex" });
    let x = o.t.until(&pid, &tid, ReadyForReview);
    assert_eq!(o.binding(&x), Some(o.bound(&o.game)), "the project's folder, and no MCP servers or Skills that nobody chose");
    assert_eq!(seen.lock().unwrap()[..2], [("sameComputer".to_string(), None, String::new()), ("browse".to_string(), Some(o.game.clone()), String::new())]);
    assert_eq!(std::fs::read_dir(format!("{}/private/{}", o.base, FOLDER)).unwrap().count(), 0, "the word is gone");
    // the project and its other task are as they were
    assert_eq!(o.t.project(&pid).workspace, None);
    assert_eq!((o.peers.session_workspace(o.t.project(&pid).coordinator.session_id.as_deref().unwrap()), o.binding(&o.t.task(&pid, &near))), (None, None));
    assert_eq!((o.rec(&pid, &near).workspace, o.t.p.places.all().len()), (None, 0));
    // after a restart too, in the same conversation and in a new one
    o.t.p.stop();
    o.t.p = Projects::new(ProjectsOptions::new(vec![]));
    o.t.p = projects(&o.t, &o.peers);
    assert_eq!(o.rec(&pid, &tid).workspace, Some(o.bound(&o.game)));
    assert_eq!(WorkspacePeers::new(Some(&o.base)).session_workspace(x.session_id.as_deref().unwrap()), Some(o.bound(&o.game)));
    o.t.p.lock().task_mut(&pid, &tid).unwrap().task.session_id = None;
    o.t.call("taskReply", obj! { "projectId" => pid.as_str(), "taskId" => tid.as_str(), "text" => "mock: say more" }).unwrap();
    let y = o.t.wait("a new conversation", || Some(o.t.task(&pid, &tid)).filter(|y| y.status == ReadyForReview && !y.running && y.session_id.is_some()));
    assert_ne!(y.session_id, x.session_id);
    assert_eq!(o.binding(&y), Some(o.bound(&o.game)));
    o.done();
}

#[test]
fn what_the_user_has_to_do_is_said_instead_of_asking_for_a_folder() {
    let o = start(Some(true));
    let pid = o.t.create(Value::object());
    let says = |want: &[&str]| {
        let e = o.refused(&pid);
        for w in want.iter().chain(&[IN_CONTAINER, "do not ask for a path"]) { assert!(e.contains(w), "{:?} is not in: {}", w, e); }
        assert!(!e.contains(ASK), "{}", e);
    };
    says(&["the bridge cannot tell which", "\"Enable Local Workspace\"", "\"Allowed Folders\""]);
    // one that looks the same, on another computer: its words are not ours
    let elsewhere = format!("{}/elsewhere", o.base);
    std::fs::create_dir_all(format!("{}/{}", elsewhere, FOLDER)).unwrap();
    let (other, others) = o.app(6, &elsewhere, &[&o.game]);
    o.announce(&other, "mac-2", true);
    says(&["no connected Leash app has shown that it is on this computer"]);
    assert_eq!(kinds(&others), ["sameComputer"], "nothing else is asked of it");
    // ours
    let (mac, seen) = o.app(5, &format!("{}/private", o.base), &[]);
    o.announce(&mac, MAC, true);
    says(&["does not open the folder", "This folder is not one of the allowed folders", "\"MacBook Pro\""]);
    assert_eq!(kinds(&seen), ["sameComputer", "browse"]);
    o.announce(&mac, MAC, false);
    says(&["the user switched the local workspace", "\"Enable Local Workspace\""]);
    o.announce(&mac, MAC, true);
    says(&["does not open the folder"]);
    o.peers.on_disconnect(5);
    says(&["is not connected any more"]);
    o.done();
}

#[test]
fn a_folder_the_user_named_wins_and_agents_on_other_machines_are_as_before() {
    let o = start(Some(true));
    let (_mac, seen) = o.mac();
    let pid = o.t.create(Value::object());
    let there = o.t.home.clone();
    let tid = o.t.spawn(&pid, "Named", "mock: say x", obj! { "agent" => "codex", "folder" => there.as_str() });
    let x = o.t.until(&pid, &tid, ReadyForReview);
    assert_eq!((o.rec(&pid, &tid).cwd, o.rec(&pid, &tid).workspace, o.binding(&x)), (there.clone(), None, None));
    // it is remembered
    let tid = o.t.spawn(&pid, "Again", "mock: say x", obj! { "agent" => "codex" });
    o.t.until(&pid, &tid, ReadyForReview);
    assert_eq!((o.rec(&pid, &tid).cwd, o.rec(&pid, &tid).workspace), (there.clone(), None));
    // a hand-over that names one
    let tid = o.t.spawn(&pid, "Hand", "mock: say x", Value::object());
    o.t.until(&pid, &tid, ReadyForReview);
    o.try_hand(&pid, &tid, "codex", Some(&there)).unwrap();
    o.t.wait("handed on", || Some(()).filter(|_| { let x = o.t.task(&pid, &tid); x.agent == "codex" && x.status == ReadyForReview }));
    assert_eq!((o.rec(&pid, &tid).cwd, o.rec(&pid, &tid).workspace), (there, None));
    assert!(seen.lock().unwrap().is_empty());
    o.done();

    // said to be elsewhere, or nothing to tell it by (no helper to ask)
    for container in [Some(false), None] {
        let o = start(container);
        let (_mac, seen) = o.mac();
        let pid = o.t.create(Value::object());
        let e = o.refused(&pid);
        assert!(e.contains(ASK) && !e.contains(IN_CONTAINER), "{}", e);
        let tid = o.t.spawn(&pid, "Here", "mock: say x", Value::object());
        o.t.until(&pid, &tid, ReadyForReview);
        assert_eq!(kind_of(o.try_hand(&pid, &tid, "codex", None).unwrap_err()), CallFailure::NeedsFolder);
        assert!(seen.lock().unwrap().is_empty());
        o.done();
    }
}

#[test]
fn a_worktree_through_the_app_is_one_of_the_same_repository() {
    let o = start(Some(true));
    let (_mac, seen) = o.mac();
    o.repo();
    let pid = o.t.create(Value::object());
    let tid = o.t.spawn(&pid, "Add b", "mock: say x", obj! { "agent" => "codex", "isolation" => "worktree" });
    let x = o.t.until(&pid, &tid, ReadyForReview);
    let (rec, w) = (o.rec(&pid, &tid), x.worktree.clone().unwrap());
    assert_eq!((rec.tree.as_ref().unwrap().peer_id.as_deref(), w.branch.as_str()), (Some(MAC), "leash/add-b"));
    assert_eq!(o.binding(&x), Some(o.bound(&rec.cwd)), "it works in its worktree");
    assert!(seen.lock().unwrap().contains(&("worktree".to_string(), Some(o.game.clone()), "create".to_string())));
    assert!(git(&o.game, &["branch"]).contains("leash/add-b"));
    // one at a time with the agents that see the repository themselves
    assert!(Arc::ptr_eq(&o.t.p.git_lock(Some(MAC)), &o.t.p.git_lock(None)) && !Arc::ptr_eq(&o.t.p.git_lock(Some("mac-2")), &o.t.p.git_lock(None)));
    o.commit(&w.path, "b.txt");
    o.merge(&pid, &tid);
    assert_eq!((read(&o.game, "b.txt").as_str(), std::path::Path::new(&w.path).exists()), ("two\n", false));
    // it goes on in the project's folder
    o.t.call("taskReply", obj! { "projectId" => pid.as_str(), "taskId" => tid.as_str(), "text" => "mock: say more" }).unwrap();
    let y = o.t.wait("a new conversation", || Some(o.t.task(&pid, &tid)).filter(|y| y.status == ReadyForReview && !y.running && y.session_id.as_ref().is_some_and(|s| Some(s) != x.session_id.as_ref())));
    assert_eq!((y.isolation, o.binding(&y)), (ProjectIsolation::Shared, Some(o.bound(&o.game))));
    o.done();
}

#[test]
fn a_task_handed_to_such_an_agent_is_bound_and_free_again_when_it_comes_back() {
    let o = start(Some(true));
    let pid = o.t.create(Value::object());
    let tid = o.t.spawn(&pid, "Move", "mock: say half", Value::object());
    let was = o.t.until(&pid, &tid, ReadyForReview);
    // not yet: it stays where it is
    let e = o.try_hand(&pid, &tid, "codex", None).unwrap_err();
    assert!(e.message.contains(IN_CONTAINER), "{}", e.message);
    assert_eq!(kind_of(e), CallFailure::WorkspaceOffline);
    let (closed, _) = o.app(4, &format!("{}/private", o.base), &[]);
    o.announce(&closed, MAC, true);
    let problem = o.try_hand(&pid, &tid, "codex", None).unwrap_err().problem.unwrap();
    assert_eq!((problem.kind, problem.path.as_deref()), (CallFailure::WorkspaceFolderNotAllowed, Some(o.game.as_str())));
    let x = o.t.task(&pid, &tid);
    assert_eq!((x.agent.as_str(), x.handoff.is_none(), x.session_id.clone()), ("claude", true, was.session_id.clone()));
    // there and back
    let (_mac, _) = o.mac();
    let x = o.hand(&pid, &tid, "codex");
    assert_eq!((o.binding(&x), o.rec(&pid, &tid).workspace), (Some(o.bound(&o.game)), Some(o.bound(&o.game))));
    let note = o.t.asked(&o.t.claude, was.session_id.as_deref().unwrap()).len();
    assert!(note >= 1);
    let y = o.hand(&pid, &tid, "claude");
    assert_eq!((o.binding(&y), o.rec(&pid, &tid).workspace, o.rec(&pid, &tid).cwd), (None, None, o.game.clone()));
    o.done();
}

#[test]
fn a_worktree_goes_along_to_such_an_agent_and_back() {
    let o = start(Some(true));
    let (_mac, _) = o.mac();
    o.repo();
    let pid = o.t.create(Value::object());
    let tid = o.t.spawn(&pid, "Move", "mock: say half", obj! { "isolation" => "worktree" });
    o.t.until(&pid, &tid, ReadyForReview);
    let dir = o.rec(&pid, &tid).cwd;
    let x = o.hand(&pid, &tid, "codex");
    assert_eq!((x.isolation, o.rec(&pid, &tid).cwd, o.binding(&x)), (ProjectIsolation::Worktree, dir.clone(), Some(o.bound(&dir))));
    let way = |t: &TaskRec, to: &Hub| o.t.p.way(("claude", &o.game), None, t, to, None).unwrap();
    let back = way(&o.rec(&pid, &tid), &o.t.claude);
    assert!((back.cwd.as_str(), back.isolation, back.near) == (dir.as_str(), ProjectIsolation::Worktree, true) && back.own.is_none());
    o.hand(&pid, &tid, "claude");
    o.hand(&pid, &tid, "codex");
    // merged while this one has it: it goes on in the project's folder, through the app
    o.commit(&dir, "b.txt");
    o.merge(&pid, &tid);
    assert!(o.rec(&pid, &tid).homeless());
    o.done();

    // one that the app made, on to an agent that sees it
    let o = start(Some(true));
    let (_mac, _) = o.mac();
    o.repo();
    let pid = o.t.create(Value::object());
    let tid = o.t.spawn(&pid, "Move", "mock: say half", obj! { "isolation" => "worktree", "agent" => "codex" });
    o.t.until(&pid, &tid, ReadyForReview);
    let dir = o.rec(&pid, &tid).cwd;
    let x = o.hand(&pid, &tid, "claude");
    assert_eq!((x.isolation, o.rec(&pid, &tid).cwd, o.rec(&pid, &tid).workspace, o.binding(&x)), (ProjectIsolation::Worktree, dir.clone(), None, None));
    o.commit(&dir, "b.txt");
    o.merge(&pid, &tid);
    assert_eq!(read(&o.game, "b.txt"), "two\n");
    o.done();
}

#[test]
fn what_such_a_task_writes_counts_as_the_projects_work() {
    let hubs: HashMap<String, Hub> = [("mac".into(), fake_hub("mac", "/Users/me", false)), ("box".into(), fake_hub("box", "/root", true))].into_iter().collect();
    let places = Places::default();
    let ws = |root: &str| Some(SessionWorkspaceRef { peer_id: MAC.into(), peer_name: None, root: root.into(), mcp_servers: None, skills: None });
    let worktree = |id: &str| {
        let path = format!("/Users/me/.leash/worktrees/p/{}", id);
        let mut t = stub_task(id, "box", &path);
        t.workspace = ws(&path);
        t.tree = Some(Tree { agent: "box".into(), peer_id: Some(MAC.into()), root: "/Users/me/Game".into(), cwd: path.clone(), base_head: "a".into() });
        t.task.worktree = Some(ProjectWorktree { path, branch: format!("leash/{}", id), base: "main".into(), state: ProjectWorktreeState::Active, ahead: 0, dirty: false });
        t
    };
    let mut shared = stub_task("t1", "box", "/Users/me/Game");
    shared.workspace = ws("/Users/me/Game");
    let p = stub_project("p", "mac", "/Users/me/Game", vec![shared, worktree("t2"), stub_task("t3", "mac", "/Users/me/Game"), stub_task("t4", "box", "/srv/game")]);
    let all = vec![p.clone()];
    let scope = |i: usize| FileScope::for_task(&hubs, &places, &all, &p, &p.tasks[i], false);
    assert!(scope(0).contains("/Users/me/Game/a.rs") && scope(0).contains("~/Game/a.rs"), "the home is this computer's");
    assert!(!scope(0).contains("/Users/me/.leash/worktrees/p/t2/a.rs") && !scope(0).contains("/root/a.rs"));
    assert!(scope(1).contains("/Users/me/.leash/worktrees/p/t2/a.rs"));
    assert!(!scope(2).contains("/Users/me/.leash/worktrees/p/t2/a.rs"), "another task's, also for an agent that sees it itself");
    assert!(scope(3).contains("/srv/game/a.rs") && !scope(3).contains("/Users/me/Game/a.rs"), "one that works elsewhere");
}
