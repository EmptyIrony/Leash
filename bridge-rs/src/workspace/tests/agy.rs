//! Antigravity in a workspace: its own request for every call, the bridge's gate behind it, and who of the two asks.

use super::*;
use crate::client::{Client, ClientRef};
use crate::ext::{PermissionAsk, PermissionDecision};
use crate::hub::{Hub, HubOptions, Locks};
use crate::json::Map;

struct Bench { dir: TempDir, _server: WorkspaceServer, hub: Hub, host: Arc<ExtensionHost>, sid: String, got: Arc<Mutex<Vec<Value>>>, client: ClientRef, logs: Arc<Mutex<Vec<String>>> }

/// An agent that names its calls as `form` says (mock-agent.mjs, MOCK_MCP_PERMISSION), in a conversation with a workspace.
fn bench(form: &str, prompt_via: Option<&str>) -> Bench {
    let dir = TempDir::new("agy");
    let server = WorkspaceServer::start(&dir.path, "127.0.0.1:0", Some("agy-workspace-token".into())).unwrap();
    let logs: Arc<Mutex<Vec<String>>> = Arc::default();
    let l = logs.clone();
    let log: LogFn = Arc::new(move |s| l.lock().unwrap().push(s));
    let ws = Arc::new(RemoteWorkspaceClient::new(server.url().to_string(), "agy-workspace-token", recording_fetch(Arc::default())));
    let ext = Arc::new(WorkspaceExtension::new(ws, Some(vec!["agy".to_string()])));
    let host = ExtensionHost::new(HostOptions { extensions: vec![ext], state_dir: None, version: "0".into(), log: log.clone(), relay_command: vec![] });
    let mut agent_env = crate::platform::process_env();
    for (k, v) in [("MOCK_MODES", "1"), ("MOCK_MCP_ACP", "1"), ("MOCK_MCP_PERMISSION", form)] { agent_env.insert(k.into(), v.into()); }
    let hub = Hub::new(HubOptions {
        id: "agy".into(), agent_command: test_node(), agent_args: vec![format!("{}/tests/fixtures/mock-agent.mjs", env!("CARGO_MANIFEST_DIR"))],
        agent_env, log, home: dir.path.to_string_lossy().into_owned(), extensions: Some(host.clone()), prompt_via: prompt_via.map(String::from),
        remote: Some(true), locks: Locks::Off, idle_close_ms: 0, ..Default::default()
    });
    hub.start_agent();
    assert_eq!(hub.agent_state(), "ready");
    let h = hub.clone();
    host.set_permission(Arc::new(move |ask| h.permit(ask)));
    let got: Arc<Mutex<Vec<Value>>> = Arc::default();
    let g = got.clone();
    let client = Client::new(1, Box::new(move |v| g.lock().unwrap().push(v)), Map::new());
    hub.add_client(&client);
    let sid = hub.handle_call(Some(&client), "session/new", obj! { "cwd" => "/tmp" }).unwrap().get("sessionId").to_js_string();
    assert!(host.serves("agy", &sid, crate::workspace::WORKSPACE_SERVER));
    Bench { dir, _server: server, hub, host, sid, got, client, logs }
}

fn agy(form: &str) -> Bench { let b = bench(form, Some("antigravity")); b.mode("auto"); b }

impl Bench {
    fn mode(&self, m: &str) { self.hub.handle_call(None, "session/set_mode", obj! { "sessionId" => self.sid.as_str(), "modeId" => m }).unwrap(); }
    fn ops(&self, op: &str) -> Vec<Value> { self.got.lock().unwrap().iter().filter(|m| m.get("op").as_str() == Some(op)).cloned().collect() }
    fn reply(&self, card: &Value, option: &str) {
        self.hub.reply(Some(&self.client), card.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => option } }, Value::Null).unwrap();
    }

    /// Lets the agent call a tool. Each card is given to `answer`; returns what the tool said and the cards.
    fn call_with(&self, tool: &str, args: Value, answer: impl Fn(&Value)) -> (String, Vec<Value>) {
        let line = format!("ext: leash_workspace {} {}", tool, args.to_json());
        let from = self.got.lock().unwrap().len();
        let mut seen = self.ops("request").len();
        let mut cards = Vec::new();
        let (hub, client, sid, prompt_line) = (self.hub.clone(), self.client.clone(), self.sid.clone(), line.clone());
        let turn = crate::rt::background("agy-turn", move || {
            let _ = hub.handle_call(Some(&client), "session/prompt", obj! { "id" => crypto::uuid(), "sessionId" => sid.as_str(), "prompt" => arr![obj! { "type" => "text", "text" => prompt_line.as_str() }] });
        });
        for _ in 0..3000 {
            while let Some(c) = self.ops("request").get(seen).cloned() { seen += 1; answer(&c); cards.push(c); }
            let done = self.got.lock().unwrap()[from..].iter().find(|m| m.at(&["update", "_meta", "mockPrompt"]).as_str() == Some(&line)).map(|m| m.at(&["update", "_meta", "mockExt", "call"]).to_json());
            if let Some(d) = done {
                let _ = turn.wait();
                for _ in 0..500 { if self.hub.lock().sessions.get(&self.sid).is_some_and(|s| !s.running) { break; } std::thread::sleep(Duration::from_millis(10)); }
                return (d, cards);
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        panic!(
            "no end of {}\nlogs: {:?}\ngot: {:?}",
            line,
            self.logs.lock().unwrap(),
            self.got.lock().unwrap()[from..].iter().map(|v| v.to_json()).collect::<Vec<_>>(),
        );
    }
    fn call(&self, tool: &str, args: Value, option: &str) -> (String, Vec<Value>) { self.call_with(tool, args, |c| self.reply(c, option)) }
    fn quiet(&self, tool: &str, args: Value) -> String {
        let (said, cards) = self.call(tool, args, "deny");
        assert!(cards.is_empty(), "{} asked: {}", tool, cards[0].to_json());
        said
    }
    fn has(&self, name: &str) -> bool { self.dir.path.join(name).exists() }
    fn logged(&self, text: &str) -> usize { self.logs.lock().unwrap().iter().filter(|l| l.contains(text)).count() }
    fn done(self) { self.host.close(); self.hub.stop(); }
}

fn tool_call(card: &Value) -> &Value { card.at(&["params", "toolCall"]) }

#[test]
fn auto_runs_ordinary_calls_without_a_card_however_agy_names_them() {
    for form in ["agy", "agy-lazy", "agy-before"] {
        let b = agy(form);
        b.quiet("Write", obj! { "file_path" => "a.txt", "content" => "one two" });
        b.quiet("Edit", obj! { "file_path" => "a.txt", "old_string" => "two", "new_string" => "three" });
        assert_eq!(fs::read_to_string(b.dir.path.join("a.txt")).unwrap(), "one three", "{}", form);
        assert!(b.quiet("Read", obj! { "file_path" => "a.txt" }).contains("one three"));
        assert!(b.quiet("Bash", obj! { "command" => "echo auto-ok" }).contains("auto-ok"));
        assert_eq!(b.logged("left to the bridge's gate in Auto"), 1, "the shape of the first request is enough");
        assert_eq!(b.logged("one two"), 0);
        b.done();
    }
}

#[test]
fn a_risky_call_asks_once_and_shows_what_it_would_do() {
    let b = agy("agy-lazy");
    let push = || obj! { "command" => "git push origin main" };
    let (said, cards) = b.call("Bash", push(), "reject_once");
    assert!(said.contains("was not run"), "{}", said);
    assert_eq!(cards.len(), 1);
    let c = tool_call(&cards[0]);
    assert_eq!((c.get("title").as_str(), c.at(&["rawInput", "command"]).as_str(), c.get("kind").as_str()), (Some("Run git push origin main"), Some("git push origin main"), Some("execute")));
    assert_eq!(cards[0].at(&["params", "options"]).items().iter().map(|o| o.get("kind").to_js_string()).collect::<Vec<_>>(), ["allow_once", "allow_always", "reject_once"]);

    let (_, cards) = b.call("Write", obj! { "file_path" => ".claude/settings.json", "content" => "{}" }, "reject_once");
    assert_eq!(tool_call(&cards[0]).get("content").idx(0).get("type").as_str(), Some("diff"));
    assert!(!b.has(".claude"));
    let (_, cards) = b.call("Read", obj! { "file_path" => ".env" }, "reject_once");
    assert_eq!((tool_call(&cards[0]).get("title").as_str(), tool_call(&cards[0]).get("kind").as_str()), (Some("Read .env"), Some("read")));

    // "always" (the folder is no repository: the push fails by itself) is for this command only
    assert_eq!(b.call("Bash", push(), "allow_always").1.len(), 1);
    b.quiet("Bash", push());
    assert_eq!(b.call("Bash", obj! { "command" => "git push origin other" }, "reject_once").1.len(), 1);
    // and an "always" for all commands, given in another mode, does not cover the risky ones
    b.mode("default");
    b.call("Bash", obj! { "command" => "echo one" }, "allow_always");
    b.quiet("Bash", obj! { "command" => "git push origin third" });
    b.mode("auto");
    assert_eq!(b.call("Bash", obj! { "command" => "git push origin third" }, "reject_once").1.len(), 1);
    b.done();
}

#[test]
fn a_request_that_is_not_known_to_be_for_the_workspace_keeps_its_card() {
    let b = agy("agy-title");
    let (_, cards) = b.call("Write", obj! { "file_path" => "a.txt", "content" => "x" }, "allow");
    assert_eq!((cards.len(), tool_call(&cards[0]).get("title").as_str()), (1, Some("MCP Tool Write")));
    assert!(b.has("a.txt"), "the gate does not ask again");
    assert_eq!(b.logged("its card stays: name=- title=MCP Tool Write"), 1);

    let once = || arr![obj! { "optionId" => "allow", "kind" => "allow_once" }, obj! { "optionId" => "deny", "kind" => "reject_once" }];
    let ask = |id: u64, tool_call: Value, options: Value| {
        let n = b.ops("request").len();
        b.hub.on_agent_request(Value::from(id), "session/request_permission", obj! { "sessionId" => b.sid.as_str(), "toolCall" => tool_call, "options" => options });
        b.ops("request").len() - n
    };
    let lazy = |server: &str| obj! { "toolCallId" => format!("t-{}", server), "title" => "MCP Tool Edit", "name" => "call_mcp_tool", "args" => obj! { "ServerName" => server, "ToolName" => "Edit", "Arguments" => obj! { "file_path" => "a.txt" } } };
    assert_eq!(ask(901, lazy("notion"), once()), 1, "another server's Edit");
    assert_eq!(ask(902, obj! { "toolCallId" => "x", "name" => "mcp_other_Edit", "args" => obj! { "file_path" => "a" } }, once()), 1);
    assert_eq!(ask(903, obj! { "toolCallId" => "y", "name" => "run_command", "args" => obj! { "CommandLine" => "ls" } }, once()), 1, "its own tools");
    assert_eq!(ask(904, lazy("leash_workspace"), once()), 0);
    let always = arr![obj! { "optionId" => "a", "kind" => "allow_always" }, obj! { "optionId" => "deny", "kind" => "reject_once" }];
    assert_eq!(ask(905, lazy("leash_workspace"), always), 1, "nothing that allows this one call only");
    b.done();
}

#[test]
fn the_other_modes_stay_as_they_are() {
    let b = agy("agy-lazy");
    let (write, risky) = (|n: &str| obj! { "file_path" => n, "content" => "x" }, || obj! { "command" => "git push origin main" });
    b.mode("default");
    let (_, cards) = b.call("Write", write("a.txt"), "reject_once");
    assert_eq!((cards.len(), tool_call(&cards[0]).get("title").as_str()), (1, Some("Write a.txt (the whole file)")));
    assert!(!b.has("a.txt"));
    assert_eq!(b.call("Bash", obj! { "command" => "echo hi" }, "reject_once").1.len(), 1);

    b.mode("accept-edits");
    b.quiet("Write", write("b.txt"));
    assert!(b.has("b.txt"));
    assert_eq!(b.call("Bash", obj! { "command" => "echo hi" }, "reject_once").1.len(), 1);

    for m in ["plan", "dontAsk"] {
        b.mode(m);
        b.quiet("Write", write("c.txt"));
        assert!(!b.has("c.txt"), "{}", m);
    }
    b.mode("auto");
    b.hub.handle_call(None, "bridge/setAutoApprove", obj! { "sessionId" => b.sid.as_str(), "enabled" => true }).unwrap();
    b.quiet("Bash", risky());
    b.done();

    // the same requests from an agent that is not Antigravity
    let b = bench("agy-lazy", None);
    b.mode("auto");
    assert_eq!(b.call("Write", write("a.txt"), "allow").1.len(), 1);
    let ask = PermissionAsk {
        hub_id: "agy".into(), agent_id: "agy".into(), session_id: Some(b.sid.clone()), tool_key: "leash_workspace:Bash".into(), tool_call: obj! { "kind" => "execute" },
        risk: Some(crate::workspace::risk::Risk { kind: crate::workspace::risk::RiskKind::Git, key: "k".into() }), reads: false, cancel: Cancel::new(),
    };
    assert_eq!(b.hub.permit(ask.clone()), Ok(PermissionDecision::Allow), "their Auto has a review of its own");
    b.mode("plan");
    assert_eq!(b.hub.permit(PermissionAsk { reads: true, ..ask }), Ok(PermissionDecision::Allow), "reading was never refused");
    b.done();
}

#[test]
fn stopping_the_turn_takes_the_card_away_and_runs_nothing() {
    let b = agy("agy-lazy");
    let (said, cards) = b.call_with("Bash", obj! { "command" => "git push origin main > pushed.txt" }, |_| { b.hub.handle_call(None, "session/cancel", obj! { "sessionId" => b.sid.as_str() }).unwrap(); });
    assert_eq!(cards.len(), 1);
    assert!(said.contains("was not run"), "{}", said);
    assert!(b.hub.pending_items().is_empty() && !b.has("pushed.txt"));
    b.done();
}

#[test]
fn a_tool_row_shows_the_file_and_the_change() {
    let b = agy("agy-lazy");
    let event = |u: Value| b.hub.on_agent_notification("session/update", obj! { "sessionId" => b.sid.as_str(), "update" => u });
    event(obj! {
        "sessionUpdate" => "tool_call", "toolCallId" => "row", "title" => "MCP Tool Edit", "kind" => "other", "status" => "in_progress", "name" => "call_mcp_tool",
        "args" => obj! { "ServerName" => "leash_workspace", "ToolName" => "Edit", "Arguments" => obj! { "file_path" => "a.rs", "old_string" => "a", "new_string" => "b" } },
    });
    event(obj! { "sessionUpdate" => "tool_call_update", "toolCallId" => "row", "title" => "MCP Tool Edit", "status" => "completed", "content" => arr![obj! { "type" => "content", "content" => obj! { "type" => "text", "text" => "updated" } }] });
    let rows: Vec<_> = b.hub.events_after(&b.sid, 0).into_iter().map(|(_, u)| u).filter(|u| u.get("toolCallId").as_str() == Some("row")).collect();
    assert_eq!(rows.len(), 2);
    for r in rows {
        assert_eq!((r.get("title").as_str(), r.get("name").as_str(), r.get("kind").as_str()), (Some("Edit a.rs"), Some("Edit"), Some("edit")), "{}", r.to_json());
        assert_eq!(r.get("content").to_json(), r#"[{"type":"diff","path":"a.rs","oldText":"a","newText":"b"}]"#);
    }
    b.done();
}
