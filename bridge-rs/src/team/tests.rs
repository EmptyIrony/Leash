use super::util::*;
use crate::json::Value;
use std::sync::Arc;

fn ev(seq: u64, u: Value) -> (u64, Arc<Value>) { (seq, Arc::new(u)) }
fn text(kind: &str, t: &str) -> Value { obj! { "sessionUpdate" => kind, "content" => obj! { "type" => "text", "text" => t } } }

#[test]
fn turn_summary_and_words() {
    let mut phone = text("user_message_chunk", "from the phone");
    phone.set("_meta", obj! { "leash" => obj! { "synthetic" => true, "clientId" => 3 } });
    let mut handed = text("user_message_chunk", "[Leash] handed");
    handed.set("_meta", obj! { "leash" => obj! { "synthetic" => true, "clientId" => TEAM_CLIENT } });
    let mut sub = text("agent_message_chunk", "sub says hi");
    sub.set("_meta", obj! { "leash" => obj! { "subagent" => "c1" } });
    let events = vec![
        ev(1, text("agent_message_chunk", "old turn")), ev(2, phone), ev(3, handed), ev(4, text("agent_thought_chunk", "hmm")),
        ev(5, text("agent_message_chunk", "Let me look.")), ev(6, obj! { "sessionUpdate" => "tool_call", "toolCallId" => "a" }), ev(7, sub),
        ev(8, text("agent_message_chunk", "All ")), ev(9, text("agent_message_chunk", "done.")),
    ];
    assert_eq!(turn_summary(&events, 1), TurnSummary { you: "from the phone".into(), reply: "All done.".into(), tools: 1 });
    assert_eq!(turn_summary(&events[..5], 1).reply, "Let me look.");
    assert!(note_request("Codex", "", true, false).starts_with("[Leash] The user is handing this work over to Codex.\n"));
    assert_eq!(packet(&Packet { title: "T", question: "q", ..Default::default() }), "[Leash] The user gave you this work: T.\nWhat the user wants from you: q\n\nCarry on from here.");
    let p = packet(&Packet { title: "T", from: Some("Codex"), note: Some("N"), question: "Fix it", back: true, auto: true, tools: true, ..Default::default() });
    assert!(p.starts_with("[Leash] Codex worked on this after you, and hands it back to you: T."));
    assert!(p.contains("What Codex wants from you: Fix it") && p.contains("hand_over tool"));
    assert!(!packet(&Packet { title: "T", from: Some("Codex"), note: Some("N"), ..Default::default() }).contains("hand_over"));
    assert!(packet(&Packet { title: "T", from: Some("Codex"), note: Some("N"), question: "Q", self_: true, auto: true, ..Default::default() }).starts_with("[Leash] You passed this work on to a fresh conversation of yours"));
    assert_eq!(standing_text(None), "");
    assert_eq!(standing_text(Some("  \n ")), "");
    assert_eq!(standing_text(Some(" Merge it. ")), "[Leash] Standing instructions from the user, written in Leash's Team settings for you and sent with your work in every thread:\nMerge it.");
}

#[test]
fn times() {
    assert_eq!(parse_time(&"8:30".into()), Some("08:30".into()));
    assert_eq!(parse_time(&" 23:59 ".into()), Some("23:59".into()));
    for bad in ["24:00", "8:3", "830", "", "x:30", "29:00", "123:00"] { assert_eq!(parse_time(&bad.into()), None, "{}", bad); }
    let at = crate::localtime::at_local(1797000000000, 0, 9, 0);
    let wd = crate::localtime::local(at).weekday as usize;
    let p = schedule_preface(&obj! { "title" => "Sounds", "time" => "09:00", "days" => arr![0, 6] }, at, false);
    assert!(p.contains("every weekend day at 09:00"), "{}", p);
    assert!(p.contains(&format!("{} {} 09:00", WEEKDAYS[wd], day_key(at))), "{}", p);
    assert!(schedule_preface(&obj! { "title" => "x", "time" => "09:00", "days" => arr![1, 3] }, at, true).contains("by hand: \"x\", every Monday, Wednesday at 09:00"));
}

// ------------------------------------------------------------------ against the mock agent

mod live {
    use super::super::*;
    use crate::client::Client;
    use crate::hub::{HubOptions, Locks};
    use crate::json::Map;
    use crate::platform;

    fn node() -> String { std::env::var("LEASH_NODE").unwrap_or_else(|_| if platform::exists("/opt/node22/bin/node") { "/opt/node22/bin/node".into() } else { "node".into() }) }
    fn mock() -> String { format!("{}/tests/fixtures/mock-agent.mjs", env!("CARGO_MANIFEST_DIR")) }

    struct T { claude: Hub, agy: Hub, team: Team, boards: Arc<Mutex<Vec<Value>>>, got: Arc<Mutex<Vec<Value>>>, phone: ClientRef, home: String }

    fn setup() -> T { setup_with(None) }

    fn setup_with(file: Option<String>) -> T {
        let home = std::env::temp_dir().join(format!("leash-team-{}", crate::crypto::random_hex(4))).to_string_lossy().into_owned();
        std::fs::create_dir_all(format!("{}/game", home)).unwrap();
        let mk = |id: &str, label: &str| {
            let h = Hub::new(HubOptions { id: id.into(), label: label.into(), agent_command: node(), agent_args: vec![mock()], log: Arc::new(|_| {}),
                home: home.clone(), locks: Locks::Off, idle_close_ms: 0, ..Default::default() });
            h.start_agent();
            h
        };
        let (claude, agy) = (mk("claude", "Claude Code"), mk("agy", "Antigravity"));
        let got = Arc::new(Mutex::new(Vec::new()));
        let g = got.clone();
        let phone = Client::new(1, Box::new(move |v| g.lock().unwrap().push(v)), Map::new());
        claude.attach_client(&phone);
        agy.attach_client(&phone);
        let boards = Arc::new(Mutex::new(Vec::new()));
        let b = boards.clone();
        let team = Team::new(TeamOptions { file, broadcast: Arc::new(move |m| b.lock().unwrap().push(m.get("board").clone())), ..TeamOptions::new(vec![claude.clone(), agy.clone()]) });
        T { claude, agy, team, boards, got, phone, home }
    }

    impl T {
        fn board(&self, pred: impl Fn(&Value) -> bool) -> Value {
            for _ in 0..500 {
                if let Some(b) = self.boards.lock().unwrap().last() { if pred(b) { return b.clone(); } }
                rt::sleep_ms(10);
            }
            panic!("board wait timeout: {}", self.boards.lock().unwrap().last().map(|b| b.get("threads").to_json()).unwrap_or_default());
        }
        fn request(&self, sid: &str) -> Value {
            for _ in 0..500 {
                if let Some(m) = self.got.lock().unwrap().iter().find(|m| m.get("op").as_str() == Some("request") && m.get("sessionId").as_str() == Some(sid)) { return m.clone(); }
                rt::sleep_ms(10);
            }
            panic!("no request for {}", sid);
        }
        fn allow(&self, h: &Hub, req: &Value) {
            h.reply(Some(&self.phone), req.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "allow" } }, Value::Null).unwrap();
        }
        /// Allows every permission request from now on (the mock asks before an edit, and every note says "editing").
        fn allow_all(&self) {
            let (got, phone, hubs) = (self.got.clone(), self.phone.clone(), [self.claude.clone(), self.agy.clone()]);
            rt::spawn("allow-all", move || {
                let mut seen = 0;
                for _ in 0..3000 {
                    let new: Vec<Value> = { let g = got.lock().unwrap(); let n = g[seen..].to_vec(); seen = g.len(); n };
                    for m in new.iter().filter(|m| m.get("op").as_str() == Some("request")) {
                        for h in hubs.iter().filter(|h| m.get("agentId").as_str() == Some(h.id.as_str())) {
                            let _ = h.reply(Some(&phone), m.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "allow" } }, Value::Null);
                        }
                    }
                    if hubs[0].agent_state() == "down" { return; }
                    rt::sleep_ms(10);
                }
            });
        }
        fn user_texts(&self, h: &Hub, sid: &str) -> Vec<String> {
            h.events_after(sid, 0).iter().filter(|(_, u)| u.get("sessionUpdate").as_str() == Some("user_message_chunk")).map(|(_, u)| u.at(&["content", "text"]).to_js_string()).collect()
        }
        fn done(self) { self.team.stop(); self.claude.stop(); self.agy.stop(); let _ = std::fs::remove_dir_all(&self.home); }
    }

    fn thread<'a>(b: &'a Value, id: &str) -> Option<&'a Value> { b.get("threads").items().iter().find(|t| t.get("id").as_str() == Some(id)) }
    fn kinds(t: &Value) -> Vec<String> { t.get("entries").items().iter().map(|e| format!("{}{}", e.get("kind").str_or_empty(), if e.get("note").truthy() { ":note" } else { "" })).collect() }

    #[test]
    fn a_thread_is_handed_over_and_comes_back() {
        let t = setup();
        t.allow_all();
        let cwd = format!("{}/game", t.home);
        let th = t.team.start(&obj! { "agent" => "claude", "cwd" => cwd.as_str(), "text" => "Build the main menu buttons\nwith a springy press" }).unwrap().get("thread").clone();
        let id = th.get("id").to_js_string();
        assert_eq!(th.get("title").as_str(), Some("Build the main menu buttons"));
        let b = t.board(|b| thread(b, &id).is_some_and(|x| x.get("entries").items().iter().any(|e| e.get("kind").as_str() == Some("agent"))));
        let first = thread(&b, &id).unwrap();
        assert_eq!(kinds(first), ["you", "agent"]);
        assert_eq!(first.get("entries").idx(1).get("text").as_str(), Some("Sure, editing the file."));
        let claude_sid = first.at(&["sessions", "claude"]).to_js_string();

        t.team.hand_over(&obj! { "threadId" => id.as_str(), "to" => "agy", "question" => "Which spring curve fits the rest of the motion?" }).unwrap();
        let b = t.board(|b| thread(b, &id).is_some_and(|x| x.get("handoff").truthy()));
        assert_eq!(thread(&b, &id).unwrap().get("holder").as_str(), Some("agy"));
        assert_eq!(thread(&b, &id).unwrap().get("borrowedFrom").as_str(), Some("claude"));
        let b = t.board(|b| thread(b, &id).is_some_and(|x| !x.get("handoff").truthy() && x.at(&["sessions", "agy"]).truthy()
            && x.get("entries").items().iter().any(|e| e.get("kind").as_str() == Some("agent") && e.get("agent").as_str() == Some("agy"))));
        let moved = thread(&b, &id).unwrap().clone();
        assert_eq!(moved.get("participants").to_json(), r#"["claude","agy"]"#);
        assert_eq!(t.team.lock().threads.get(&id).unwrap().at(&["cwds", "agy"]).as_str(), Some(cwd.as_str()), "same computer: same folder");
        assert_eq!(kinds(&moved), ["you", "agent", "handoff", "agent:note", "agent"]);
        let ask = t.user_texts(&t.claude, &claude_sid).last().cloned().unwrap();
        assert!(ask.contains("handing this work over to Antigravity. What they want Antigravity to do: Which spring curve"), "{}", ask);
        assert!(ask.contains("same folder on this computer"));
        let agy_sid = moved.at(&["sessions", "agy"]).to_js_string();
        let given = t.user_texts(&t.agy, &agy_sid).last().cloned().unwrap();
        assert!(given.starts_with("[Leash] The user handed you this work from Claude Code: Build the main menu buttons."), "{}", given);
        assert!(given.contains("What the user wants from you: Which spring curve"));
        assert!(given.contains("Claude Code's handoff note:\nSure, editing the file."));
        let mut list = arr![obj! { "sessionId" => claude_sid.as_str(), "_leash" => obj! { "agent" => "claude" } }, obj! { "sessionId" => agy_sid.as_str(), "_leash" => obj! { "agent" => "agy" } }];
        t.team.mark(&mut list);
        for s in list.items() { assert_eq!(s.at(&["_leash", "thread", "id"]).as_str(), Some(id.as_str())); }

        // something said in the thread goes to whoever holds it
        t.team.send(&obj! { "threadId" => id.as_str(), "text" => "Use the softer one" }).unwrap();
        t.board(|b| thread(b, &id).is_some_and(|x| x.get("entries").items().iter().filter(|e| e.get("kind").as_str() == Some("agent") && e.get("agent").as_str() == Some("agy")).count() == 2));
        assert_eq!(t.user_texts(&t.agy, &agy_sid).last().map(String::as_str), Some("Use the softer one"));

        // hand it back: Claude Code's own conversation carries on with the note
        t.team.hand_over(&obj! { "threadId" => id.as_str(), "to" => "claude", "question" => "" }).unwrap();
        let b = t.board(|b| thread(b, &id).is_some_and(|x| !x.get("handoff").truthy() && x.get("holder").as_str() == Some("claude")
            && x.get("entries").items().last().is_some_and(|e| e.get("kind").as_str() == Some("agent") && e.get("agent").as_str() == Some("claude"))));
        let back = thread(&b, &id).unwrap();
        assert!(back.get("borrowedFrom").is_null(), "home again");
        assert_eq!(back.at(&["sessions", "claude"]).as_str(), Some(claude_sid.as_str()));
        assert!(t.user_texts(&t.claude, &claude_sid).last().unwrap().starts_with("[Leash] Antigravity worked on this after you, and the user hands it back to you"));
        assert!(t.team.client.subs.lock().unwrap().is_empty(), "nothing of the bridge's own stays subscribed");

        t.team.done(&obj! { "threadId" => id.as_str() }, true).unwrap();
        let b = t.board(|b| thread(b, &id).is_none());
        assert_eq!(b.get("doneToday").as_f64(), Some(1.0));
        assert_eq!(b.get("done").idx(0).get("id").as_str(), Some(id.as_str()));
        t.team.done(&obj! { "threadId" => id.as_str() }, false).unwrap();
        assert_eq!(t.team.board().get("done").items().len(), 0);
        t.done();
    }

    #[test]
    fn a_busy_holder_writes_its_note_after_its_turn_and_the_hand_over_can_be_stopped() {
        let t = setup();
        let th = t.team.start(&obj! { "agent" => "claude", "cwd" => t.home.as_str(), "text" => "edit the readme" }).unwrap().get("thread").clone();
        let id = th.get("id").to_js_string();
        let sid = th.at(&["sessions", "claude"]).to_js_string();
        let req = t.request(&sid);
        t.team.hand_over(&obj! { "threadId" => id.as_str(), "to" => "agy", "question" => "take over" }).unwrap();
        rt::sleep_ms(150);
        assert_eq!(t.claude.session_view(&sid).unwrap().queue_ids.len(), 1, "the note request waits behind the running turn");
        assert!(t.team.lock().threads.get(&id).unwrap().get("handoff").truthy());
        t.allow(&t.claude, &req);
        let b = t.board(|b| thread(b, &id).is_some_and(|x| !x.get("handoff").truthy() && x.at(&["sessions", "agy"]).truthy()));
        let y = thread(&b, &id).unwrap();
        let es = y.get("entries").items();
        assert_eq!(es.iter().find(|e| e.get("note").truthy()).unwrap().get("text").as_str(), Some("Sure, editing the file."));
        assert_eq!(es.iter().filter(|e| e.get("kind").as_str() == Some("agent") && e.get("agent").as_str() == Some("claude") && !e.get("note").truthy()).count(), 1);

        // stopped while writing: it stays with the holder, with why
        let t2 = t.team.start(&obj! { "agent" => "claude", "cwd" => t.home.as_str(), "text" => "edit again" }).unwrap().get("thread").clone();
        let id2 = t2.get("id").to_js_string();
        let sid2 = t2.at(&["sessions", "claude"]).to_js_string();
        let req2 = t.request(&sid2);
        t.team.hand_over(&obj! { "threadId" => id2.as_str(), "to" => "agy" }).unwrap();
        rt::sleep_ms(150);
        assert_eq!(t.claude.session_view(&sid2).unwrap().queue_ids.len(), 1);
        let r = t.team.cancel_hand_over(&obj! { "threadId" => id2.as_str() }).unwrap();
        rt::sleep_ms(50);
        assert_eq!(t.claude.session_view(&sid2).unwrap().queue_ids.len(), 0, "the note request is taken back");
        assert!(t.claude.pending_noticed(req2.get("key").str_or_empty()).is_some(), "the turn it was in goes on");
        let r = r.get("thread");
        assert_eq!(r.get("holder").as_str(), Some("claude"));
        assert!(r.get("from").is_null() && r.get("handoff").is_null());
        assert!(r.at(&["error", "text"]).str_or_empty().contains("stopped the hand-over"));
        let e = t.team.hand_over(&obj! { "threadId" => id2.as_str(), "to" => "claude" }).unwrap_err();
        assert!(e.message.contains("holds it already"));
        t.allow(&t.claude, &req2);
        t.done();
    }

    #[test]
    fn standing_instructions_go_with_the_work_that_reaches_an_agent_and_are_kept() {
        let file = std::env::temp_dir().join(format!("leash-team-standing-{}", crate::crypto::random_hex(4))).join("team.json").to_string_lossy().into_owned();
        let t = setup_with(Some(file.clone()));
        let team = &t.team;
        t.allow_all();
        let settings = |p: Value| team.handle("team/settings", &obj! { "standing" => p });
        let r = settings(obj! { "agy" => "  You may merge pull requests you approved.  " }).unwrap();
        assert_eq!(r.get("standing").to_json(), r#"{"agy":"You may merge pull requests you approved."}"#);
        let err = |p: Value| settings(p).unwrap_err();
        let e = err(obj! { "nobody" => "x" });
        assert_eq!((e.code, e.message.as_str()), (-32010, "unknown agent nobody"));
        assert_eq!(err(obj! { "agy" => 7 }).code, -32602, "standing instructions are text");
        assert!(err(obj! { "agy" => "x".repeat(MAX_STANDING + 1) }).message.contains("at most 4000"));
        assert_eq!(err(obj! { "claude" => "fine", "agy" => 7 }).code, -32602, "checked before anything changes");
        assert_eq!(err(arr!["agy"]).code, -32602, "standing is an object of agentId to text");
        assert_eq!(team.board().get("standing").to_json(), r#"{"agy":"You may merge pull requests you approved."}"#, "a refused change changes nothing");
        let agy_text = standing_text(Some("You may merge pull requests you approved."));

        // Claude Code has none: its first prompt is as before; Antigravity's hand-over starts with its own
        let th = team.start(&obj! { "agent" => "claude", "cwd" => t.home.as_str(), "text" => "Merge" }).unwrap().get("thread").clone();
        let id = th.get("id").to_js_string();
        t.board(|b| thread(b, &id).is_some_and(|x| !x.get("running").truthy() && x.get("entries").items().iter().any(|e| e.get("kind").as_str() == Some("agent"))));
        assert_eq!(t.user_texts(&t.claude, th.at(&["sessions", "claude"]).str_or_empty()), ["Merge"]);
        team.hand_over(&obj! { "threadId" => id.as_str(), "to" => "agy", "question" => "PR #3 is up" }).unwrap();
        let b = t.board(|b| thread(b, &id).is_some_and(|x| !x.get("handoff").truthy() && x.at(&["sessions", "agy"]).truthy()
            && x.get("entries").items().iter().any(|e| e.get("kind").as_str() == Some("agent") && e.get("agent").as_str() == Some("agy"))));
        let claude_sid = th.at(&["sessions", "claude"]).to_js_string();
        assert!(t.user_texts(&t.claude, &claude_sid).last().unwrap().starts_with("[Leash] The user is handing this work over to Antigravity"), "the note request has none");
        let agy_sid = thread(&b, &id).unwrap().at(&["sessions", "agy"]).to_js_string();
        let given = t.user_texts(&t.agy, &agy_sid).last().cloned().unwrap();
        assert!(given.starts_with(&format!("{}\n\n[Leash] The user handed you this work from Claude Code: Merge.", agy_text)), "{}", given);
        // what you say in the thread yourself goes as it is
        team.send(&obj! { "threadId" => id.as_str(), "text" => "Go on" }).unwrap();
        t.board(|b| thread(b, &id).is_some_and(|x| x.get("entries").items().iter().filter(|e| e.get("kind").as_str() == Some("agent") && e.get("agent").as_str() == Some("agy")).count() == 2));
        assert_eq!(t.user_texts(&t.agy, &agy_sid).last().map(String::as_str), Some("Go on"));

        // a thread that starts with Antigravity: after a schedule's preface, before your words
        settings(obj! { "claude" => "Push branches, never main." }).unwrap();
        let p = crate::protocol::TeamStartParams { agent: "agy".into(), cwd: Some(t.home.clone()), text: Some("Review #4".into()), title: None, session_id: None };
        let run = super::super::calls::Run { schedule: Value::Null, preface: "[Leash] A schedule.".into() };
        let th2 = crate::protocol::to_value(&team.start_thread(p, Some(run)).unwrap());
        let id2 = th2.get("id").to_js_string();
        t.board(|b| thread(b, &id2).is_some_and(|x| x.get("entries").items().iter().any(|e| e.get("kind").as_str() == Some("agent"))));
        assert_eq!(t.user_texts(&t.agy, th2.at(&["sessions", "agy"]).str_or_empty())[0], ["[Leash] A schedule.", agy_text.as_str(), "Review #4"].join("\n\n"));

        // empty text removes them; they are kept across restarts
        assert_eq!(settings(obj! { "claude" => "" }).unwrap().get("standing").to_json(), r#"{"agy":"You may merge pull requests you approved."}"#);
        team.save_now();
        team.stop();
        let again = Team::new(TeamOptions { file: Some(file.clone()), ..TeamOptions::new(vec![t.claude.clone(), t.agy.clone()]) });
        assert_eq!(again.board().get("standing").to_json(), r#"{"agy":"You may merge pull requests you approved."}"#);
        again.stop();
        t.done();
        let _ = std::fs::remove_dir_all(std::path::Path::new(&file).parent().unwrap());
    }

    #[test]
    fn threads_are_kept_across_restarts() {
        let t = setup();
        let file = format!("{}/team.json", t.home);
        let th = t.team.start(&obj! { "agent" => "claude", "cwd" => t.home.as_str(), "text" => "hello" }).unwrap().get("thread").clone();
        let id = th.get("id").to_js_string();
        t.team.lock().threads.get_mut(&id).unwrap().set("handoff", obj! { "from" => "claude", "to" => "agy", "question" => "", "startedAt" => 1 });
        let data = obj! { "version" => 1, "settings" => obj! { "autoLimit" => 3 }, "places" => arr![], "schedules" => arr![], "threads" => t.team.lock().threads.values().cloned().collect::<Vec<_>>() };
        std::fs::write(&file, data.to_json()).unwrap();
        let again = Team::new(TeamOptions { file: Some(file.clone()), ..TeamOptions::new(vec![t.claude.clone(), t.agy.clone()]) });
        assert_eq!(again.auto_limit(), 3);
        let x = again.lock().threads.get(&id).cloned().unwrap();
        assert!(x.get("handoff").is_null());
        assert_eq!(x.get("holder").as_str(), Some("claude"));
        assert!(x.at(&["error", "text"]).str_or_empty().contains("The bridge restarted while Claude Code was writing its handoff note."));
        again.save_now();
        assert!(std::fs::read_to_string(&file).unwrap().contains("\"autoLimit\":3"));
        again.stop();
        t.done();
    }

    #[test]
    fn team_handover_preserves_desktop_workspace_binding() {
        use crate::ext::{ExtensionHost, HostOptions};
        use crate::protocol::SessionWorkspaceRef;
        use crate::workspace::{WorkspaceExtension, WorkspacePeers};

        let home = std::env::temp_dir().join(format!("leash-team-ws-{}", crate::crypto::random_hex(4))).to_string_lossy().into_owned();
        std::fs::create_dir_all(&home).unwrap();
        let peers = WorkspacePeers::new(Some(&home));
        let host = ExtensionHost::new(HostOptions {
            extensions: vec![Arc::new(WorkspaceExtension::with_peers(None, None, peers.clone()))],
            state_dir: None, version: "test".into(), log: Arc::new(|_| {}),
            relay_command: vec![node(), format!("{}/tests/fixtures/mcp-relay.mjs", env!("CARGO_MANIFEST_DIR"))],
        });
        let mk = |id: &str, label: &str| {
            let h = Hub::new(HubOptions {
                id: id.into(), label: label.into(),
                agent_command: node(), agent_args: vec![format!("{}/tests/fixtures/mock-agent.mjs", env!("CARGO_MANIFEST_DIR"))],
                log: Arc::new(|_| {}), home: home.clone(), locks: Locks::Off, idle_close_ms: 0,
                extensions: Some(host.clone() as Arc<dyn crate::hub::ExtensionsApi>),
                workspace_peers: Some(peers.clone()), ..Default::default()
            });
            h.start_agent();
            h
        };
        let (claude, agy) = (mk("claude", "Claude Code"), mk("agy", "Antigravity"));
        let team = Team::new(TeamOptions::new(vec![claude.clone(), agy.clone()]));
        let ws_ref = SessionWorkspaceRef {
            peer_id: "win-1".into(), peer_name: Some("WinPC".into()),
            root: r"D:\Projects\Demo".into(), mcp_servers: None, skills: None,
        };
        // Start a workspace-bound session on claude, adopt it into a Team thread, then hand over to agy.
        let created = claude.handle_call(None, "session/new", obj! {
            "cwd" => r"D:\Projects\Demo",
            "workspace" => crate::protocol::to_value(&ws_ref),
        }).unwrap();
        let claude_sid = created.get("sessionId").to_js_string();
        assert_eq!(peers.session_workspace(&claude_sid), Some(ws_ref.clone()));

        let th = team.start(&obj! { "agent" => "claude", "sessionId" => claude_sid.as_str(), "cwd" => r"D:\Projects\Demo" }).unwrap().get("thread").clone();
        let tid = th.get("id").to_js_string();
        team.hand_over(&obj! { "threadId" => tid.as_str(), "to" => "agy", "question" => "Continue on Windows" }).unwrap();

        let mut agy_sid = None;
        for _ in 0..300 {
            if let Some(th) = thread(&team.board(), &tid) && !th.get("handoff").truthy() {
                if let Some(s) = th.at(&["sessions", "agy"]).as_str().filter(|s| !s.is_empty()) {
                    agy_sid = Some(s.to_string());
                    break;
                }
            }
            rt::sleep_ms(10);
        }
        let agy_sid = agy_sid.expect("agy session created by hand-over");
        assert_eq!(peers.session_workspace(&agy_sid), Some(ws_ref), "team hand-over must keep desktop workspace binding");

        team.stop();
        claude.stop();
        agy.stop();
        host.close();
        let _ = std::fs::remove_dir_all(&home);
    }
}
