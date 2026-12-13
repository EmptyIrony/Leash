//! The hub against the Node bridge's own mock agent (bridge/test/mock-agent.mjs).

use super::*;
use crate::client::Client;
use crate::json::Map;

fn node() -> String { std::env::var("LEASH_NODE").unwrap_or_else(|_| if platform::exists("/opt/node22/bin/node") { "/opt/node22/bin/node".into() } else { "node".into() }) }
fn mock() -> String { format!("{}/tests/fixtures/mock-agent.mjs", env!("CARGO_MANIFEST_DIR")) }
fn helper_script() -> String { format!("{}/../bridge/remote/helper.mjs", env!("CARGO_MANIFEST_DIR")) }

struct Phone { client: ClientRef, got: Arc<Mutex<Vec<Value>>> }

impl Phone {
    fn new(id: u64) -> Phone {
        let got = Arc::new(Mutex::new(Vec::new()));
        let g = got.clone();
        Phone { client: Client::new(id, Box::new(move |v| g.lock().unwrap().push(v)), Map::new()), got }
    }
    fn ops(&self, op: &str) -> Vec<Value> { self.got.lock().unwrap().iter().filter(|m| m.get("op").as_str() == Some(op)).cloned().collect() }
    fn wait_op(&self, op: &str, pred: impl Fn(&Value) -> bool) -> Value {
        for _ in 0..400 {
            if let Some(m) = self.ops(op).into_iter().find(|m| pred(m)) { return m; }
            rt::sleep_ms(10);
        }
        panic!("no {} message", op);
    }
}

fn hub(env: &[(&str, &str)]) -> Hub {
    let mut agent_env = platform::process_env();
    for (k, v) in env { agent_env.insert(k.to_string(), v.to_string()); }
    let h = Hub::new(HubOptions {
        id: "agy".into(), agent_command: node(), agent_args: vec![mock()], agent_env, log: Arc::new(|_| {}),
        home: std::env::temp_dir().to_string_lossy().into_owned(), locks: Locks::Off, idle_close_ms: 0,
        local_helper: vec![node(), helper_script()], ..Default::default()
    });
    h.start_agent();
    assert_eq!(h.agent_state(), "ready");
    h
}

fn text_prompt(sid: &str, text: &str) -> Value { obj! { "sessionId" => sid, "prompt" => vec![obj! { "type" => "text", "text" => text }] } }

#[test]
fn a_turn_with_a_permission_request() {
    let h = hub(&[]);
    let p = Phone::new(1);
    h.add_client(&p.client);
    let r = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => "/tmp" }).unwrap();
    let sid = r.get("sessionId").to_js_string();
    assert_eq!(r.get("lastSeq").as_f64(), Some(0.0));
    assert!(p.ops("session_created").iter().any(|m| m.get("sessionId").as_str() == Some(sid.as_str())));
    let h2 = h.clone();
    let s2 = sid.clone();
    let turn = rt::background("turn", move || h2.handle_call(None, "session/prompt", text_prompt(&s2, "please edit it")));
    let req = p.wait_op("request", |_| true);
    assert_eq!(req.get("method").as_str(), Some("session/request_permission"));
    h.reply(Some(&p.client), req.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "allow" } }, Value::Null).unwrap();
    let r = turn.wait().unwrap();
    assert_eq!(r.get("stopReason").as_str(), Some("end_turn"));
    assert!(p.ops("resolved").iter().any(|m| m.get("key") == req.get("key")));
    // the phone saw its own message echoed, the reply, the stats; the turn went running -> idle
    let ups: Vec<Value> = p.ops("update").iter().map(|m| m.get("update").clone()).collect();
    assert_eq!(ups[0].get("sessionUpdate").as_str(), Some("user_message_chunk"));
    assert!(ups.iter().any(|u| u.get("sessionUpdate").as_str() == Some("tool_call_update")));
    let stats = ups.iter().find(|u| u.get("sessionUpdate").as_str() == Some("leash_turn_stats")).unwrap();
    assert_eq!(stats.get("model").as_str(), Some("Gemini 4 Hydrogen"));
    let turns = p.ops("turn");
    assert!(turns.first().unwrap().get("running").truthy());
    assert_eq!(turns.last().unwrap().get("stopReason").as_str(), Some("end_turn"));
    // a second phone attaches and gets the whole log
    let q = Phone::new(2);
    let a = h.attach(Some(&q.client), &obj! { "sessionId" => sid.as_str() }).unwrap();
    assert!(a.get("reset").truthy());
    assert!(a.get("events").items().len() > 5);
    assert_eq!(a.get("title").as_str().map(|t| t.starts_with("Chat: please")), Some(true));
    // catching up from where it is: nothing missed
    let a2 = h.attach(Some(&q.client), &obj! { "sessionId" => sid.as_str(), "epoch" => a.get("epoch").clone(), "sinceSeq" => a.get("lastSeq").clone() }).unwrap();
    assert!(!a2.get("reset").truthy());
    assert!(a2.get("events").items().is_empty());
    h.stop();
}

#[test]
fn queued_while_running_then_flushed() {
    let h = hub(&[]);
    let p = Phone::new(1);
    h.add_client(&p.client);
    let sid = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => "/tmp" }).unwrap().get("sessionId").to_js_string();
    let h2 = h.clone();
    let s2 = sid.clone();
    let first = rt::background("turn", move || h2.handle_call(None, "session/prompt", text_prompt(&s2, "slow one")));
    p.wait_op("turn", |m| m.get("running").truthy());
    let q = h.handle_call(Some(&p.client), "session/prompt", text_prompt(&sid, "second")).unwrap();
    assert!(q.get("queued").truthy());
    assert_eq!(p.wait_op("queue", |m| !m.get("items").items().is_empty()).get("items").idx(0).get("text").as_str(), Some("second"));
    assert_eq!(first.wait().unwrap().get("stopReason").as_str(), Some("end_turn"));
    // the queue goes out right after, as its own prompt, with no idle in between
    let title = p.wait_op("update", |m| m.get("update").get("sessionUpdate").as_str() == Some("session_info_update") && m.get("update").get("title").to_js_string().contains("second"));
    assert!(title.get("update").get("title").truthy());
    p.wait_op("turn", |m| !m.get("running").truthy());
    let turns = p.ops("turn");
    assert_eq!(turns.iter().filter(|m| !m.get("running").truthy()).count(), 1);
    // unqueue of a sent message
    assert_eq!(h.unqueue(&obj! { "sessionId" => sid.as_str(), "id" => q.get("id").clone() }).unwrap_err().code, -32024);
    h.stop();
}

#[test]
fn stop_keeps_the_queue_and_interrupt_sends_it() {
    let h = hub(&[]);
    let p = Phone::new(1);
    h.add_client(&p.client);
    let sid = h.handle_call(Some(&p.client), "session/new", obj! {}).unwrap().get("sessionId").to_js_string();
    let h2 = h.clone();
    let s2 = sid.clone();
    let first = rt::background("turn", move || h2.handle_call(None, "session/prompt", text_prompt(&s2, "slow one")));
    p.wait_op("turn", |m| m.get("running").truthy());
    h.handle_call(None, "session/prompt", text_prompt(&sid, "kept")).unwrap();
    h.handle_call(None, "session/cancel", obj! { "sessionId" => sid.as_str() }).unwrap();
    assert_eq!(first.wait().unwrap().get("stopReason").as_str(), Some("cancelled"));
    let a = h.attach(None, &obj! { "sessionId" => sid.as_str() }).unwrap();
    assert_eq!(a.get("queue").items().len(), 1);
    assert!(!a.get("running").truthy());
    // take it back, put it back
    let it = h.unqueue(&obj! { "sessionId" => sid.as_str(), "id" => a.get("queue").idx(0).get("id").clone() }).unwrap();
    let back = h.requeue(None, &obj! { "sessionId" => sid.as_str(), "id" => it.get("id").clone(), "prompt" => it.get("prompt").clone(), "index" => 5 }).unwrap();
    assert_eq!(back.get("id"), it.get("id"));
    assert_eq!(back.get("index").as_f64(), Some(0.0));
    // a plain prompt while idle sends the held queue first, merged
    let r = h.handle_call(None, "session/prompt", text_prompt(&sid, "now")).unwrap();
    assert_eq!(r.get("stopReason").as_str(), Some("end_turn"));
    let a = h.attach(None, &obj! { "sessionId" => sid.as_str() }).unwrap();
    assert!(a.get("title").to_js_string().contains("kept | now"));
    h.stop();
}

#[test]
fn turbo_list_modes_and_reload() {
    let h = Hub::new(HubOptions {
        id: "agy".into(), agent_command: node(), agent_args: vec![mock()],
        agent_env: { let mut e = platform::process_env(); e.insert("MOCK_MODES".into(), "1".into()); e },
        log: Arc::new(|_| {}), home: "/tmp".into(), locks: Locks::Off, idle_close_ms: 0, default_mode: Some("auto".into()), ..Default::default()
    });
    h.start_agent();
    let p = Phone::new(1);
    h.add_client(&p.client);
    let r = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => "/tmp" }).unwrap();
    let sid = r.get("sessionId").to_js_string();
    assert_eq!(r.get("modes").get("currentModeId").as_str(), Some("auto"));
    // listed before its first message
    let l = h.handle_call(None, "session/list", obj! {}).unwrap();
    let row = l.get("sessions").items().iter().find(|s| s.get("sessionId").as_str() == Some(sid.as_str())).cloned().unwrap();
    assert_eq!(row.get("_leash").get("agent").as_str(), Some("agy"));
    assert!(row.get("_leash").get("loaded").truthy());
    // the user's choice of mode outlives a reload
    h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "plan" }).unwrap();
    h.release_session(&sid);
    let e = h.handle_call(None, "session/prompt", text_prompt(&sid, "x")).unwrap_err();
    assert_eq!(e.code, -32021);
    let a = h.handle_call(Some(&p.client), "session/load", obj! { "sessionId" => sid.as_str(), "cwd" => "/tmp" }).unwrap();
    assert_eq!(a.get("modes").get("currentModeId").as_str(), Some("plan"));
    // Turbo answers a waiting request at once
    h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "default" }).unwrap();
    let h2 = h.clone();
    let s2 = sid.clone();
    let turn = rt::background("turn", move || h2.handle_call(None, "session/prompt", text_prompt(&s2, "edit please")));
    p.wait_op("request", |_| true);
    h.handle_call(None, "bridge/setAutoApprove", obj! { "sessionId" => sid.as_str(), "enabled" => true }).unwrap();
    assert_eq!(turn.wait().unwrap().get("stopReason").as_str(), Some("end_turn"));
    assert!(p.ops("session_flags").iter().any(|m| m.get("autoApprove").truthy()));
    assert_eq!(h.handle_call(None, "fs/read_text_file", obj! {}).unwrap_err().code, -32601);
    h.stop();
}

#[test]
fn btw_over_a_session_fork_answers_mid_turn_refuses_requests_cleans_up_and_hides_the_fork() {
    // agy with no helper and no fork: no side questions
    let plain = hub(&[]);
    assert!(!plain.agent_summary().get("btw").truthy());
    assert!(plain.btw(&obj! { "sessionId" => "s", "question" => "q" }).unwrap_err().message.contains("side questions"));
    plain.stop();

    let cleaned = Arc::new(Mutex::new(Vec::<String>::new()));
    let c2 = cleaned.clone();
    let home = std::env::temp_dir().to_string_lossy().into_owned();
    let h = Hub::new(HubOptions {
        id: "agy".into(), agent_command: node(), agent_args: vec![mock()],
        agent_env: { let mut e = platform::process_env(); e.insert("MOCK_FORK".into(), "1".into()); e },
        log: Arc::new(|_| {}), home: home.clone(), locks: Locks::Off, idle_close_ms: 0, prompt_via: Some("antigravity".into()),
        cleanup_fork: Some(Arc::new(move |id: &str| { c2.lock().unwrap().push(id.into()); Ok(()) })), ..Default::default()
    });
    h.start_agent();
    let p = Phone::new(1);
    h.add_client(&p.client);
    assert!(h.agent_summary().get("btw").truthy());
    let cwd = platform::join(platform::Platform::current(), &[&home, "proj"]);
    let sid = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => cwd.as_str() }).unwrap().get("sessionId").to_js_string();
    h.handle_call(None, "session/set_config_option", obj! { "sessionId" => sid.as_str(), "configId" => "model", "value" => "gemini-4-carbon" }).unwrap();
    let h2 = h.clone();
    let s2 = sid.clone();
    let turn = rt::background("turn", move || h2.handle_call(None, "session/prompt", text_prompt(&s2, "please edit")));
    let req = p.wait_op("request", |m| m.get("method").as_str() == Some("session/request_permission"));
    let (seq, seen, pending) = { let st = h.lock(); (st.sessions.get(&sid).unwrap().seq, p.got.lock().unwrap().len(), st.pending.len()) };

    let r = h.handle_call(Some(&p.client), "bridge/btw", obj! { "sessionId" => sid.as_str(), "question" => "  /why askperm askform?  " }).unwrap();
    assert_eq!(r.get("model").as_str(), Some("gemini-4-carbon"), "the fork is moved to the parent's model");
    assert!(r.get("durationMs").as_f64().is_some());
    let got = crate::json::parse(r.get("text").str_or_empty()).unwrap();
    assert_eq!(got.get("from").as_str(), Some(sid.as_str()));
    assert_eq!(got.get("cwd").as_str(), Some(cwd.as_str()));
    assert_eq!(got.get("mcpServers"), &arr![]);
    assert!(got.at(&["meta", "antigravity", "systemPrompt", "append"]).to_js_string().contains("side question (/btw)"));
    assert_eq!(got.get("model").as_str(), Some("gemini-4-carbon"));
    let prompt = got.get("prompt").to_js_string();
    assert!(prompt.starts_with("<system-reminder>") && prompt.ends_with("/why askperm askform?"), "{}", prompt);
    assert_eq!(got.get("perm"), &obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "deny" } });
    assert_eq!(got.get("elicit"), &obj! { "action" => "decline" });
    let fork = got.get("forkId").to_js_string();
    assert_eq!(*cleaned.lock().unwrap(), [fork.clone()], "the throwaway fork is cleaned up");
    {
        let st = h.lock();
        assert!(st.sessions.get(&fork).is_none(), "a fork never becomes a hub session");
        assert_eq!(st.pending.len(), pending, "its requests never wait on a phone");
        assert_eq!(st.sessions.get(&sid).unwrap().seq, seq, "nothing recorded in the conversation");
        assert!(st.sessions.get(&sid).unwrap().running, "its turn goes on");
    }
    let after: Vec<Value> = p.got.lock().unwrap()[seen..].to_vec();
    assert!(!after.iter().any(|m| ["update", "turn", "request", "session_info"].contains(&m.get("op").str_or_empty())), "nothing broadcast: {:?}", after);
    // the mock keeps listing forks (like agy): the bridge leaves them out
    let listed = h.handle_call(None, "session/list", obj! {}).unwrap();
    let ids: Vec<String> = listed.get("sessions").items().iter().map(|x| x.get("sessionId").to_js_string()).collect();
    assert!(ids.contains(&sid) && !ids.contains(&fork), "{:?}", ids);
    h.reply(Some(&p.client), req.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "allow" } }, Value::Null).unwrap();
    assert_eq!(turn.wait().unwrap().get("stopReason").as_str(), Some("end_turn"));
    h.stop();

    // btw: false in config.json wins over the agent's fork
    let off = Hub::new(HubOptions {
        id: "agy".into(), agent_command: node(), agent_args: vec![mock()], btw: Some(false),
        agent_env: { let mut e = platform::process_env(); e.insert("MOCK_FORK".into(), "1".into()); e },
        log: Arc::new(|_| {}), home, locks: Locks::Off, idle_close_ms: 0, ..Default::default()
    });
    off.start_agent();
    assert!(!off.agent_summary().get("btw").truthy());
    assert!(off.btw(&obj! { "sessionId" => "s1", "question" => "hi" }).unwrap_err().message.contains("side questions"));
    off.stop();
}

#[test]
fn orchestrator_toggle_switches_active_and_new_sessions_and_restores_effort() {
    let model_of = |opts: &Value| opts.items().iter().find(|o| o.get("id").as_str() == Some("model")).and_then(|o| o.get("currentValue").as_str()).map(String::from);
    let has_effort = |opts: &Value| opts.items().iter().any(|o| o.get("id").as_str() == Some("thought_level"));
    let saved = Arc::new(Mutex::new(Vec::<bool>::new()));
    let s2 = saved.clone();
    let home = std::env::temp_dir().to_string_lossy().into_owned();
    let h = Hub::new(HubOptions {
        id: "agy".into(), agent_command: node(), agent_args: vec![mock()],
        agent_env: { let mut e = platform::process_env(); e.insert("MOCK_ORCHESTRATOR".into(), "1".into()); e },
        log: Arc::new(|_| {}), home: home.clone(), locks: Locks::Off, idle_close_ms: 0,
        orchestrator: Some(true),
        on_orchestrator_change: Some(Arc::new(move |v| s2.lock().unwrap().push(v))),
        ..Default::default()
    });
    h.start_agent();
    let p = Phone::new(1);
    h.add_client(&p.client);
    assert_eq!(h.agent_summary().get("orchestrator").as_bool(), Some(true));

    // 1. Default ON: new session keeps orchestrator model (no thought_level)
    let r1 = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => home.as_str() }).unwrap();
    let sid1 = r1.get("sessionId").to_js_string();
    assert_eq!(model_of(r1.get("configOptions")).as_deref(), Some("gemini-pro-orchestrator-neon"));
    assert!(!has_effort(r1.get("configOptions")));

    // 2. Toggle OFF: persists, broadcasts agent_flags, switches active session off orchestrator and restores thought_level
    let off = h.handle_call(Some(&p.client), "bridge/setOrchestrator", obj! { "enabled" => false }).unwrap();
    assert_eq!(off.get("orchestrator").as_bool(), Some(false));
    assert_eq!(*saved.lock().unwrap(), [false]);
    assert!(p.ops("agent_flags").iter().any(|m| m.get("orchestrator").as_bool() == Some(false)));
    let cfg_up = p.wait_op("update", |m| m.get("sessionId").as_str() == Some(sid1.as_str()) && m.at(&["update", "sessionUpdate"]).as_str() == Some("config_option_update"));
    assert_eq!(model_of(cfg_up.at(&["update", "configOptions"])).as_deref(), Some("gemini-4-neon"));
    assert!(has_effort(cfg_up.at(&["update", "configOptions"])));

    // 3. Explicit standalone model choice is remembered for new sessions while orchestrator is OFF
    h.handle_call(Some(&p.client), "session/set_config_option", obj! { "sessionId" => sid1.as_str(), "configId" => "model", "value" => "gemini-4-carbon" }).unwrap();
    let r2 = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => home.as_str() }).unwrap();
    assert_eq!(model_of(r2.get("configOptions")).as_deref(), Some("gemini-4-carbon"));
    assert!(has_effort(r2.get("configOptions")));

    // 4. Toggle back ON: persists, broadcasts agent_flags, new sessions stay on orchestrator
    let on = h.handle_call(Some(&p.client), "bridge/setOrchestrator", obj! { "enabled" => true }).unwrap();
    assert_eq!(on.get("orchestrator").as_bool(), Some(true));
    assert_eq!(*saved.lock().unwrap(), [false, true]);
    assert!(p.ops("agent_flags").iter().any(|m| m.get("orchestrator").as_bool() == Some(true)));
    let r3 = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => home.as_str() }).unwrap();
    assert_eq!(model_of(r3.get("configOptions")).as_deref(), Some("gemini-pro-orchestrator-neon"));
    assert!(!has_effort(r3.get("configOptions")));
    h.stop();

    // Non-orchestrator hub rejects bridge/setOrchestrator
    let plain = hub(&[]);
    assert!(plain.agent_summary().get("orchestrator").is_null());
    assert_eq!(plain.handle_call(None, "bridge/setOrchestrator", obj! { "enabled" => false }).unwrap_err().code, -32601);
    plain.stop();
}

#[test]
fn agy_step_boundary_steer_and_pending_deferral() {
    let h = hub(&[("MOCK_AGY_STEER", "1")]);
    let p = Phone::new(1);
    h.add_client(&p.client);
    assert_eq!(h.agent_summary().get("steering").as_bool(), Some(true));
    let sid = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => "/tmp" }).unwrap().get("sessionId").to_js_string();
    let h2 = h.clone();
    let s2 = sid.clone();
    let first = rt::background("turn", move || h2.handle_call(None, "session/prompt", text_prompt(&s2, "slow one")));
    p.wait_op("turn", |m| m.get("running").truthy());
    // Plain send queues
    let q = h.handle_call(Some(&p.client), "session/prompt", text_prompt(&sid, "queued")).unwrap();
    assert!(q.get("queued").truthy());
    // Send Next (steer: true) merges queue + draft and injects without cancelling the running turn
    let mut sp = text_prompt(&sid, "steer agy");
    sp.set("steer", true);
    let r = h.handle_call(Some(&p.client), "session/prompt", sp).unwrap();
    assert_eq!(r.get("steered").as_bool(), Some(true));
    assert_eq!(first.wait().unwrap().get("stopReason").as_str(), Some("end_turn"));
    p.wait_op("turn", |m| !m.get("running").truthy());
    assert_eq!(p.ops("turn").iter().filter(|m| !m.get("running").truthy()).count(), 1, "no idle blip");
    let text: String = p.ops("update").iter()
        .filter(|m| m.at(&["update", "sessionUpdate"]).as_str() == Some("agent_message_chunk"))
        .map(|m| m.at(&["update", "content", "text"]).to_js_string()).collect();
    assert!(text.contains("steered: queued | steer agy"), "got: {text}");
    let stats: Vec<Value> = p.ops("update").into_iter()
        .filter(|m| m.at(&["update", "sessionUpdate"]).as_str() == Some("leash_turn_stats")).collect();
    assert_eq!(stats.len(), 1);
    assert_eq!(stats[0].at(&["update", "usage", "outputTokens"]).as_f64(), Some(80.0));

    // Pending permission: Send Next defers without cancelling, then injects right after approval
    let h3 = h.clone();
    let s3 = sid.clone();
    let second = rt::background("turn2", move || h3.handle_call(None, "session/prompt", text_prompt(&s3, "please edit slow")));
    let req = p.wait_op("request", |m| m.get("sessionId").as_str() == Some(sid.as_str()));
    let mut sp2 = text_prompt(&sid, "after perm");
    sp2.set("steer", true);
    let def = h.handle_call(Some(&p.client), "session/prompt", sp2).unwrap();
    assert_eq!(def.get("queued").as_bool(), Some(true));
    assert_eq!(def.get("steeringAfterPending").as_bool(), Some(true));
    h.reply(Some(&p.client), req.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "allow" } }, Value::Null).unwrap();
    assert_eq!(second.wait().unwrap().get("stopReason").as_str(), Some("end_turn"));
    p.wait_op("turn", |_| p.ops("turn").iter().filter(|m| !m.get("running").truthy()).count() == 2);
    let text2: String = p.ops("update").iter()
        .filter(|m| m.at(&["update", "sessionUpdate"]).as_str() == Some("agent_message_chunk"))
        .map(|m| m.at(&["update", "content", "text"]).to_js_string()).collect();
    assert!(text2.contains("Done."), "approved tool finished: {text2}");
    assert!(text2.contains("steered: after perm"), "deferred steer injected: {text2}");
    h.stop();
}

#[test]
fn protocol_steer_queues_on_plain_send_and_injects_on_steer() {
    let h = hub(&[("MOCK_STEERING", "1")]);
    let p = Phone::new(1);
    h.add_client(&p.client);
    assert_eq!(h.agent_summary().get("steering").as_bool(), Some(true));
    let sid = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => "/tmp" }).unwrap().get("sessionId").to_js_string();
    let h2 = h.clone();
    let s2 = sid.clone();
    let first = rt::background("turn", move || h2.handle_call(None, "session/prompt", text_prompt(&s2, "slow")));
    p.wait_op("turn", |m| m.get("running").truthy());
    let q = h.handle_call(Some(&p.client), "session/prompt", text_prompt(&sid, "first q")).unwrap();
    assert_eq!(q.get("queued").as_bool(), Some(true));
    let mut sp = text_prompt(&sid, "cut in");
    sp.set("steer", true);
    let r = h.handle_call(Some(&p.client), "session/prompt", sp).unwrap();
    assert_eq!(r.get("steered").as_bool(), Some(true));
    assert_eq!(first.wait().unwrap().get("stopReason").as_str(), Some("end_turn"));
    p.wait_op("turn", |m| !m.get("running").truthy());
    let text: String = p.ops("update").iter()
        .filter(|m| m.at(&["update", "sessionUpdate"]).as_str() == Some("agent_message_chunk"))
        .map(|m| m.at(&["update", "content", "text"]).to_js_string()).collect();
    assert!(text.contains("steered: first q | cut in"), "got: {text}");
    h.stop();
}

#[test]
fn continue_resumes_interrupted_turn_and_persists_across_restart() {
    let dir = format!("/tmp/leash-int-test-{}", crate::crypto::random_hex(6));
    let _ = std::fs::create_dir_all(&dir);
    let mk = || {
        let h = Hub::new(HubOptions {
            id: "agy".into(), agent_command: node(), agent_args: vec![mock()],
            log: Arc::new(|_| {}), home: "/tmp".into(), state_dir: Some(dir.clone()), locks: Locks::Off, idle_close_ms: 0, ..Default::default()
        });
        h.start_agent();
        h
    };
    let h1 = mk();
    let p1 = Phone::new(1);
    h1.add_client(&p1.client);
    // Use existing "old-1" session from mock-agent so a fresh hub can reload it after restart
    h1.attach(Some(&p1.client), &obj! { "sessionId" => "old-1" }).unwrap();
    let h1b = h1.clone();
    let running = rt::background("turn", move || h1b.handle_call(None, "session/prompt", text_prompt("old-1", "slow")));
    p1.wait_op("turn", |m| m.get("running").truthy());
    // Shut down bridge while turn is running -> persists interrupted-agy.json
    h1.stop();
    let _ = running.wait();

    // Fresh bridge boots up and reads interrupted-agy.json
    let h2 = mk();
    let p2 = Phone::new(2);
    h2.add_client(&p2.client);
    let a = h2.attach(Some(&p2.client), &obj! { "sessionId" => "old-1" }).unwrap();
    assert_eq!(a.get("running").as_bool(), Some(false));
    assert_eq!(a.get("lastStopReason").as_str(), Some("agent_exited"));
    // bridge/continue sends the tagged continue prompt and clears agent_exited
    let r = h2.handle_call(Some(&p2.client), "bridge/continue", obj! { "sessionId" => "old-1" }).unwrap();
    assert_eq!(r.get("stopReason").as_str(), Some("end_turn"));
    let echoed: Vec<String> = p2.ops("update").iter()
        .filter(|m| m.at(&["update", "sessionUpdate"]).as_str() == Some("user_message_chunk"))
        .map(|m| m.at(&["update", "content", "text"]).to_js_string()).collect();
    assert!(echoed.iter().any(|t| t.starts_with("<leash-continue>") && t.ends_with("</leash-continue>")), "echoed: {echoed:?}");
    let a2 = h2.attach(Some(&p2.client), &obj! { "sessionId" => "old-1" }).unwrap();
    assert_eq!(a2.get("lastStopReason").as_str(), Some("end_turn"));
    h2.stop();
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn shell_command_triggers_model_turn_with_output() {
    let h = hub(&[]);
    let p = Phone::new(1);
    h.add_client(&p.client);
    let cwd = std::env::temp_dir().to_string_lossy().into_owned();
    let ns = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => cwd.as_str() }).unwrap();
    let sid = ns.get("sessionId").to_js_string();
    #[cfg(windows)]
    let (cmd, expected_input) = (
        "Write-Output hi; [Console]::Error.WriteLine('err'); exit 2 # a & b > c",
        "<bash-input>Write-Output hi; [Console]::Error.WriteLine('err'); exit 2 # a &amp; b &gt; c</bash-input>",
    );
    #[cfg(not(windows))]
    let (cmd, expected_input) = (
        "echo hi && echo err >&2 && exit 2",
        "<bash-input>echo hi &amp;&amp; echo err &gt;&amp;2 &amp;&amp; exit 2</bash-input>",
    );
    let r = h.handle_call(Some(&p.client), "bridge/shell", obj! { "sessionId" => sid.as_str(), "command" => cmd }).unwrap();
    assert_eq!(r.get("exitCode").as_f64(), Some(2.0));
    assert_eq!(r.get("prompted").as_bool(), Some(true));
    p.wait_op("turn", |m| m.get("sessionId").as_str() == Some(sid.as_str()) && m.get("running").as_bool() == Some(false));
    let user_chunks: Vec<String> = p.ops("update").iter()
        .filter(|m| m.at(&["update", "sessionUpdate"]).as_str() == Some("user_message_chunk"))
        .map(|m| m.at(&["update", "content", "text"]).to_js_string()).collect();
    assert_eq!(user_chunks.len(), 2, "only shell input + output recorded: {user_chunks:?}");
    assert_eq!(user_chunks[0], expected_input);
    assert_eq!(user_chunks[1], "<bash-stdout>hi\n</bash-stdout><bash-stderr>err\n</bash-stderr><bash-exit-code>2</bash-exit-code>");
    let mock_prompt = p.ops("update").iter()
        .find_map(|m| m.at(&["update", "_meta", "mockPrompt"]).as_str().map(String::from))
        .expect("agent received shell prompt");
    assert!(mock_prompt.contains(&user_chunks[0]), "missing input: {mock_prompt}");
    assert!(mock_prompt.contains(&user_chunks[1]), "missing output: {mock_prompt}");
    assert!(mock_prompt.contains(extras::SHELL_PROMPT_REMINDER), "missing reminder: {mock_prompt}");
    assert!(p.ops("update").iter().any(|m| m.at(&["update", "sessionUpdate"]).as_str() == Some("agent_message_chunk")));
    assert!(h.lock().sessions.get(&sid).unwrap().shell_context.is_empty());
    h.stop();
}
