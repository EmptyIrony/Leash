//! The router against two mock agents (bridge/test/mock-agent.mjs), as bridge.test.mjs and agents.test.mjs test it.

use super::*;
use crate::client::Client;
use crate::hub::{HubOptions, Locks};
use crate::platform;

fn node() -> String { std::env::var("LEASH_NODE").unwrap_or_else(|_| if platform::exists("/opt/node22/bin/node") { "/opt/node22/bin/node".into() } else { "node".into() }) }
fn mock() -> String { format!("{}/tests/fixtures/mock-agent.mjs", env!("CARGO_MANIFEST_DIR")) }

struct Phone { client: ClientRef, got: Arc<Mutex<Vec<Value>>> }

impl Phone {
    fn new(id: u64) -> Phone {
        let got = Arc::new(Mutex::new(Vec::new()));
        let g = got.clone();
        Phone { client: Client::new(id, Box::new(move |v| g.lock().unwrap().push(v)), Map::new()), got }
    }
    fn ops(&self, op: &str) -> Vec<Value> { self.got.lock().unwrap().iter().filter(|m| m.get("op").as_str() == Some(op)).cloned().collect() }
    fn wait_op(&self, op: &str, pred: impl Fn(&Value) -> bool) -> Value {
        for _ in 0..500 {
            if let Some(m) = self.ops(op).into_iter().find(|m| pred(m)) { return m; }
            rt::sleep_ms(10);
        }
        panic!("no {} message", op);
    }
}

fn hub(id: &str, env: &[(&str, &str)], unavailable: Option<&str>) -> Hub {
    let mut agent_env = platform::process_env();
    for (k, v) in env { agent_env.insert(k.to_string(), v.to_string()); }
    Hub::new(HubOptions {
        id: id.into(), label: id.into(), agent_command: if unavailable.is_some() { "x".into() } else { node() },
        agent_args: if unavailable.is_some() { vec![] } else { vec![mock()] }, agent_env, log: Arc::new(|_| {}),
        home: std::env::temp_dir().to_string_lossy().into_owned(), locks: Locks::Off, idle_close_ms: 0,
        unavailable: unavailable.map(|c| vec![crate::protocol::AgentInstall { missing: crate::protocol::MissingPiece::Command, run: None, command: Some(c.into()), config_path: Some("config.json".into()) }]),
        ..Default::default()
    })
}

fn router(hubs: &[Hub], sync_ms: u64, soon_ms: u64) -> Router {
    for h in hubs { h.start_agent(); }
    Router::new(RouterOptions { session_sync_ms: sync_ms, session_sync_soon_ms: soon_ms, ..RouterOptions::new(hubs.to_vec()) }).unwrap()
}

fn has_session(h: &Hub, sid: &str) -> bool { h.lock().sessions.has(sid) }

#[test]
fn limit_the_merged_session_list_is_one_page() {
    // pins: the router merges every agent's list into one answer (protocol::SessionList), newest first, and never pages
    // (no nextCursor). See hub/transport_tests.rs for the other transport limits.
    let (agy, claude) = (hub("agy", &[], None), hub("claude", &[], None));
    let r = router(&[agy.clone(), claude.clone()], 0, 0);
    for _ in 0..3 { r.call(None, "session/new", obj! { "agent" => "claude", "cwd" => "/tmp" }).unwrap(); }
    let list = r.call(None, "session/list", Value::object()).unwrap();
    assert!(!list.has("nextCursor"));
    let at: Vec<String> = list.get("sessions").items().iter().map(|s| s.get("updatedAt").to_js_string()).collect();
    assert!(at.len() >= 5, "old-1 from each agent and the three new ones: {:?}", at);
    assert!(at.windows(2).all(|w| w[0] >= w[1]), "newest first: {:?}", at);
    r.stop();
}

#[test]
fn ready_lists_agents_the_merged_list_is_tagged_and_calls_follow_their_session() {
    let (agy, claude) = (hub("agy", &[], None), hub("claude", &[], None));
    let r = router(&[agy.clone(), claude.clone()], 0, 0);
    let p = Phone::new(1);
    r.add_client(&p.client);
    let ready = p.wait_op("ready", |_| true);
    let ids: Vec<String> = ready.get("agents").items().iter().map(|a| a.get("id").to_js_string()).collect();
    assert_eq!(ids, ["agy", "claude"]);
    assert_eq!(ready.get("bridge").get("multiAgent"), &Value::Bool(true));

    let list = r.handle_call(&p.client, "session/list", Value::object()).unwrap();
    let mut agents: Vec<String> = list.get("sessions").items().iter().map(|s| s.get("agent").to_js_string()).collect();
    agents.sort();
    assert_eq!(agents, ["agy", "claude"], "old-1 from each mock agent");

    let ns = r.handle_call(&p.client, "session/new", obj! { "agent" => "claude", "cwd" => "/tmp" }).unwrap();
    let sid = ns.get("sessionId").to_js_string();
    assert!(has_session(&claude, &sid) && !has_session(&agy, &sid));

    // a call about a session, with no agent, goes to its owner
    let (r2, c2) = (r.clone(), p.client.clone());
    let sid2 = sid.clone();
    let turn = rt::background("prompt", move || r2.handle_call(&c2, "session/prompt",
        obj! { "id" => crate::crypto::uuid(), "sessionId" => sid2.as_str(), "prompt" => vec![obj! { "type" => "text", "text" => "edit it" }] }));
    let req = p.wait_op("request", |_| true);
    assert_eq!(req.get("agentId").as_str(), Some("claude"));
    let key = req.get("key").to_js_string();
    assert!(key.starts_with("claude:"));
    r.reply(&p.client, &key, obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "allow" } }, Value::Null).unwrap();
    assert_eq!(turn.wait().unwrap().get("stopReason").as_str(), Some("end_turn"));
    let up = p.wait_op("update", |m| m.get("sessionId").as_str() == Some(sid.as_str()));
    assert_eq!(up.get("agentId").as_str(), Some("claude"));

    assert_eq!(r.call(None, "session/new", obj! { "agent" => "codex", "cwd" => "/tmp" }).unwrap_err().code, -32010);
    let h = r.health();
    assert_eq!(h.get("agents").map(|a| a.items().len()), Some(2));
    r.stop();
}

#[test]
fn the_hub_that_owns_a_session_wins_over_a_wrong_guess() {
    let (agy, claude) = (hub("agy", &[], None), hub("claude", &[], None));
    let r = router(&[agy.clone(), claude.clone()], 0, 0);
    let p = Phone::new(1);
    r.add_client(&p.client);
    let sid = r.handle_call(&p.client, "session/new", obj! { "agent" => "claude", "cwd" => "/tmp" }).unwrap().get("sessionId").to_js_string();
    let a = r.handle_call(&p.client, "bridge/attach", obj! { "sessionId" => sid.as_str(), "agent" => "agy" }).unwrap();
    assert_eq!(a.get("sessionId").as_str(), Some(sid.as_str()));
    assert!(!claude.lock().sessions.get(&sid).unwrap().subscribers.is_empty());
    r.stop();
}

#[test]
fn a_projects_conversation_not_loaded_yet_wins_over_a_wrong_guess() {
    let (agy, claude) = (hub("agy", &[], None), hub("claude", &[], None));
    let r = router(&[agy.clone(), claude.clone()], 0, 0);
    claude.mark_project("coordinator-1", Some("p1"));   // as Projects does with projects.json at the start
    let p = Phone::new(1);
    r.add_client(&p.client);
    let _ = r.handle_call(&p.client, "bridge/attach", obj! { "sessionId" => "coordinator-1", "agent" => "agy" });
    assert!(has_session(&claude, "coordinator-1") && !has_session(&agy, "coordinator-1"));
    r.stop();
}

#[test]
fn the_default_agent_is_the_first_that_can_run_and_a_missing_one_shows_as_down() {
    let missing = hub("agy", &[], Some("agy-cli"));
    let ok = hub("claude", &[], None);
    let r = router(&[missing.clone(), ok.clone()], 0, 0);
    assert_eq!(r.default_id(), "claude");
    let info = r.info();
    let states: Vec<(String, crate::protocol::AgentState)> = info.agents.iter().map(|a| (a.id.clone(), a.state)).collect();
    assert_eq!(states, [("agy".to_string(), crate::protocol::AgentState::Down), ("claude".to_string(), crate::protocol::AgentState::Ready)]);
    let e = info.agents[0].error.clone().unwrap();
    assert_eq!(e.kind, crate::protocol::AgentProblemKind::NotInstalled);
    let fix = e.install.unwrap();
    assert_eq!((fix[0].missing, fix[0].command.as_deref()), (crate::protocol::MissingPiece::Command, Some("agy-cli")));
    let sid = r.call(None, "session/new", obj! { "cwd" => std::env::temp_dir().to_string_lossy().as_ref() }).unwrap().get("sessionId").to_js_string();
    assert_eq!(r.owner.lock().unwrap().get(&sid).map(String::as_str), Some("claude"));
    // the merged list still answers, and says which agent is missing
    let list = r.call(None, "session/list", Value::object()).unwrap();
    assert_eq!(list.get("failed"), &arr!["agy"]);
    r.stop();
    let alone = Router::new(RouterOptions::new(vec![hub("agy", &[], Some("gone"))])).unwrap();
    assert_eq!(alone.default_id(), "agy", "nothing available: still answers");
    alone.stop();
}

#[test]
fn connected_clients_get_the_session_list_when_it_changes() {
    let h = hub("agy", &[("MOCK_LIST_PROMPTED", "1")], None);
    let r = router(&[h.clone()], 60, 20);
    let p = Phone::new(1);
    r.add_client(&p.client);
    p.wait_op("sessions", |m| m.get("sessions").items().iter().any(|s| s.get("sessionId").as_str() == Some("old-1")));
    rt::sleep_ms(250);
    assert_eq!(p.ops("sessions").len(), 1, "an unchanged list is not sent again");

    let sid = r.handle_call(&p.client, "session/new", obj! { "cwd" => "/tmp/proj" }).unwrap().get("sessionId").to_js_string();
    let created = p.wait_op("sessions", |m| m.get("sessions").items().iter().any(|s| s.get("sessionId").as_str() == Some(sid.as_str())));
    assert_eq!(created.get("failed"), &arr![]);

    // changed without anything happening in the bridge (started on the computer): the next tick has it
    h.lock().sessions.get_mut(&sid).unwrap().title = Value::from("Renamed");
    p.wait_op("sessions", |m| m.get("sessions").items().iter().any(|s| s.get("title").as_str() == Some("Renamed")));
    r.stop();
}

#[test]
fn the_desk_is_told_when_a_mac_comes_and_goes() {
    let r = router(&[hub("agy", &[], None)], 0, 0);
    let (phone, mac) = (Phone::new(1), Phone::new(2));
    r.add_client(&phone.client);
    r.add_client(&mac.client);
    assert_eq!(phone.wait_op("ready", |_| true).get("desk"), &Value::Bool(false));
    mac.client.set_prop("desk", true);
    r.desk_changed();
    r.desk_changed();
    assert_eq!(phone.ops("desk").len(), 1);
    assert_eq!(phone.ops("desk")[0].get("attended"), &Value::Bool(true));
    r.remove_client(&mac.client);
    assert_eq!(phone.wait_op("desk", |m| m.get("attended") == &Value::Bool(false)).get("op").as_str(), Some("desk"));
    r.stop();
}

#[test]
fn reading_a_conversation_on_one_device_reads_it_on_the_others() {
    let file = std::env::temp_dir().join(format!("leash-reads-{}.json", crate::crypto::random_hex(6))).to_string_lossy().into_owned();
    let hubs = [hub("agy", &[], None)];
    for h in &hubs { h.start_agent(); }
    let r = Router::new(RouterOptions { session_sync_ms: 0, session_sync_soon_ms: 0, read_file: Some(file.clone()), ..RouterOptions::new(hubs.to_vec()) }).unwrap();
    let (phone, mac) = (Phone::new(1), Phone::new(2));
    r.add_client(&phone.client);
    r.add_client(&mac.client);
    let sid = r.call(None, "session/list", Value::object()).unwrap().get("sessions").items()[0].get("sessionId").to_js_string();
    let row = |r: &Router| r.call(None, "session/list", Value::object()).unwrap().get("sessions").items().iter().find(|s| s.get("sessionId").as_str() == Some(sid.as_str())).unwrap().clone();
    assert!(row(&r).get("seenAt").is_null(), "never read (absent)");
    assert_eq!(row(&r).get("markedUnread"), &Value::Bool(false));

    let before = rt::now_ms();
    r.call(Some(&phone.client), "bridge/read", obj! { "sessionId" => sid.as_str(), "agent" => "agy" }).unwrap();
    let got = mac.wait_op("read", |m| m.get("sessionId").as_str() == Some(sid.as_str()));
    assert!(got.get("seenAt").as_u64().unwrap() >= before, "stamped with the bridge's clock");
    assert_eq!(got.get("markedUnread"), &Value::Bool(false));
    assert_eq!(row(&r).get("seenAt"), got.get("seenAt"), "the list carries it to a client that connects later");

    r.call(Some(&mac.client), "bridge/read", obj! { "sessionId" => sid.as_str(), "unread" => true }).unwrap();
    phone.wait_op("read", |m| m.get("markedUnread") == &Value::Bool(true));
    assert_eq!(row(&r).get("markedUnread"), &Value::Bool(true));
    assert_eq!(row(&r).get("seenAt"), got.get("seenAt"), "marking unread keeps when it was read");
    assert!(r.call(None, "bridge/read", Value::object()).is_err(), "needs a sessionId");
    r.stop();

    // kept across a restart
    let again = reads::Reads::new(Some(file.clone()));
    assert!(again.get(&sid).unread);
    assert_eq!(Value::from(again.get(&sid).seen_at), *got.get("seenAt"));
    let _ = std::fs::remove_file(&file);
}

#[test]
fn new_conversation_gets_list_title_automatically_after_first_prompt() {
    let h = hub("agy", &[("MOCK_LIST_ONLY_TITLE", "1")], None);
    let r = router(&[h.clone()], 30000, 30);
    let p = Phone::new(1);
    r.add_client(&p.client);

    let sid = r.handle_call(&p.client, "session/new", obj! { "cwd" => "/tmp" }).unwrap().get("sessionId").to_js_string();
    r.handle_call(&p.client, "session/prompt", obj! {
        "id" => crate::crypto::uuid(), "sessionId" => sid.as_str(),
        "prompt" => vec![obj! { "type" => "text", "text" => "broken-utf8" }],
    }).unwrap();

    // Without the client calling session/list, the router's post-turn sync fetches it and broadcasts session_info.
    let info = p.wait_op("session_info", |m| m.get("sessionId").as_str() == Some(sid.as_str()));
    assert_eq!(info.get("title").as_str(), Some("哇塞，我觉得这个功能有点太爽了，..."));
    r.stop();
}
