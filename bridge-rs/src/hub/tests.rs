//! The hub against the Node bridge's own mock agent (bridge/test/mock-agent.mjs).

use super::*;
use crate::client::Client;
use crate::ext::PermissionDecision;
use crate::json::Map;

/// The next `request` push the phone has not been given yet.
fn wait_new_request(p: &Phone, seen: &mut usize) -> Value {
    for _ in 0..3000 {
        let ops = p.ops("request");
        if ops.len() > *seen { *seen += 1; return ops[*seen - 1].clone(); }
        rt::sleep_ms(10);
    }
    panic!("no new request");
}

fn eventually(mut cond: impl FnMut() -> bool, what: &str) {
    for _ in 0..500 { if cond() { return; } rt::sleep_ms(10); }
    panic!("timed out waiting for {}", what);
}

mod sent;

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
        for _ in 0..2000 {   // a busy machine is slow, not wrong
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
        local_helper: crate::runtime::script_command(&crate::runtime::test_bun(), &helper_script()), ..Default::default()
    });
    h.start_agent();
    assert_eq!(h.agent_state(), "ready");
    h
}

#[test]
fn every_quota_exit_carries_bridge_baselines() {
    let h = Hub::new(HubOptions { id: "claude".into(), label: "Claude Code".into(), log: Arc::new(|_| {}), ..Default::default() });
    let p = Phone::new(1);
    h.add_client(&p.client);
    let raw = obj! { "planTier" => Value::Null, "pools" => vec![
        obj! { "id" => "claude", "label" => "Claude", "buckets" => vec![obj! { "id" => "session", "window" => "5h", "remainingFraction" => 0.5 }] },
        obj! { "id" => "claude-fable", "label" => "Claude · Fable", "model" => "Fable", "buckets" => vec![obj! { "id" => "w", "window" => "weekly", "remainingFraction" => 0.4 }] },
    ] };
    h.attach_quota(crate::quota::FnQuotaPoller::new(Arc::new(move || Ok(raw.clone())), Arc::new(|_| {})));
    let check = |q: &Value| {
        assert_eq!(q.get("pools").idx(0).get("buckets").idx(0).get("baselineCapUsd").as_f64(), Some(20.0), "{}", q.to_json());
        assert_eq!(q.get("pools").idx(0).get("countsInSummary").as_bool(), Some(true));
        assert_eq!(q.get("pools").idx(1).get("countsInSummary").as_bool(), Some(false));
    };
    let r = h.handle_call(Some(&p.client), "bridge/quota", obj! { "force" => true }).unwrap();
    check(r.get("quota"));
    check(p.wait_op("quota", |_| true).get("quota"));
    check(&protocol::to_value(&h.agent_summary()).get("quota").clone());
    check(&protocol::to_value(&h.info().agents[0]).get("quota").clone());
}

fn text_prompt(sid: &str, text: &str) -> Value { obj! { "sessionId" => sid, "id" => crate::crypto::uuid(), "prompt" => vec![obj! { "type" => "text", "text" => text }] } }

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
    // phones get the learned bytes-per-token (default here: the turn ran a tool, so nothing was learned)
    assert!(turns.iter().all(|m| m.get("bytesPerToken").as_f64() == Some(4.0)));
    // a second phone attaches and gets the whole log
    let q = Phone::new(2);
    let a = h.attach(Some(&q.client), &obj! { "sessionId" => sid.as_str() }).unwrap();
    assert!(a.get("reset").truthy());
    assert!(a.get("events").items().len() > 5);
    assert_eq!(a.get("bytesPerToken").as_f64(), Some(4.0));
    assert_eq!(a.get("title").as_str().map(|t| t.starts_with("Chat: please")), Some(true));
    // catching up from where it is: nothing missed
    let a2 = h.attach(Some(&q.client), &obj! { "sessionId" => sid.as_str(), "epoch" => a.get("epoch").clone(), "sinceSeq" => a.get("lastSeq").clone() }).unwrap();
    assert!(!a2.get("reset").truthy());
    assert!(a2.get("events").items().is_empty());
    h.stop();
}

#[test]
fn a_tool_free_turn_teaches_bytes_per_token_and_it_persists() {
    let state_dir = std::env::temp_dir().join(format!("leash-bpt-{}", crate::crypto::random_hex(6))).to_string_lossy().into_owned();
    let home = std::env::temp_dir().to_string_lossy().into_owned();
    let opts = || HubOptions {
        id: "agy".into(), agent_command: node(), agent_args: vec![mock()], agent_env: platform::process_env(), log: Arc::new(|_| {}),
        home: home.clone(), locks: Locks::Off, idle_close_ms: 0, state_dir: Some(state_dir.clone()), ..Default::default()
    };
    let h = Hub::new(opts());
    h.start_agent();
    let p = Phone::new(1);
    h.add_client(&p.client);
    let sid = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => home.as_str() }).unwrap().get("sessionId").to_js_string();
    // a turn with a tool call teaches nothing
    h.handle_call(None, "session/prompt", text_prompt(&sid, "bigreply 250")).unwrap();
    assert_eq!(p.wait_op("turn", |m| !m.get("running").truthy()).get("bytesPerToken").as_f64(), Some(4.0));
    // 250 streamed bytes for 40 output tokens (50 with thoughts counted apart): 4.0 moves toward 6.25 (5.0)
    h.handle_call(None, "session/prompt", text_prompt(&sid, "textreply 250")).unwrap();
    let learned = p.ops("turn").last().unwrap().get("bytesPerToken").as_f64().unwrap();
    assert!(learned > 4.0 && learned < 6.5, "learned {learned}");
    assert_eq!(h.attach(None, &obj! { "sessionId" => sid.as_str() }).unwrap().get("bytesPerToken").as_f64(), Some(learned));
    let file = format!("{}/bytes-per-token-agy.json", state_dir);
    for _ in 0..200 { if platform::exists(&file) { break; } rt::sleep_ms(10); }
    h.stop();
    let agent_value = h.lock().bytes_per_token.get(None);
    // a restarted hub starts from the saved table
    let again = Hub::new(opts());
    assert!((again.lock().bytes_per_token.get(None) - agent_value).abs() < 1e-9);
    again.stop();
    let _ = std::fs::remove_dir_all(&state_dir);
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
    assert_eq!(q.get("outcome").as_str(), Some("queued"));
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
    assert!(!plain.agent_summary().btw);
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
    assert!(h.agent_summary().btw);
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
        log: Arc::new(|_| {}), home: home.clone(), locks: Locks::Off, idle_close_ms: 0, ..Default::default()
    });
    off.start_agent();
    assert!(!off.agent_summary().btw);
    assert!(off.btw(&obj! { "sessionId" => "s1", "question" => "hi" }).unwrap_err().message.contains("side questions"));
    off.stop();

    // when a fork is not cleaned up (e.g. shared desktop data dir), its id is persisted as hidden across restarts
    let state_dir = std::env::temp_dir().join(format!("leash-hidden-{}", crate::crypto::random_hex(6))).to_string_lossy().into_owned();
    let h_keep = Hub::new(HubOptions {
        id: "agy".into(), agent_command: node(), agent_args: vec![mock()],
        agent_env: { let mut e = platform::process_env(); e.insert("MOCK_FORK".into(), "1".into()); e },
        log: Arc::new(|_| {}), home: home.clone(), locks: Locks::Off, idle_close_ms: 0,
        state_dir: Some(state_dir.clone()), ..Default::default()
    });
    h_keep.start_agent();
    let sid2 = h_keep.handle_call(None, "session/new", obj! { "cwd" => home.as_str() }).unwrap().get("sessionId").to_js_string();
    let r2 = h_keep.handle_call(None, "bridge/btw", obj! { "sessionId" => sid2.as_str(), "question" => "ping" }).unwrap();
    let kept_fork = crate::json::parse(r2.get("text").str_or_empty()).unwrap().get("forkId").to_js_string();
    h_keep.stop();

    let h_restarted = Hub::new(HubOptions {
        id: "agy".into(), agent_command: node(), agent_args: vec![mock()],
        agent_env: platform::process_env(), log: Arc::new(|_| {}), home, locks: Locks::Off, idle_close_ms: 0,
        state_dir: Some(state_dir.clone()), ..Default::default()
    });
    assert!(h_restarted.lock().hidden_sessions.contains(&kept_fork), "persisted hidden fork is reloaded");
    h_restarted.stop();
    let _ = std::fs::remove_dir_all(&state_dir);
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
    assert_eq!(h.agent_summary().orchestrator, Some(true));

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
    assert!(plain.agent_summary().orchestrator.is_none());
    assert_eq!(plain.handle_call(None, "bridge/setOrchestrator", obj! { "enabled" => false }).unwrap_err().code, -32601);
    plain.stop();
}

#[test]
fn agy_step_boundary_steer_and_pending_deferral() {
    let h = hub(&[("MOCK_AGY_STEER", "1")]);
    let p = Phone::new(1);
    h.add_client(&p.client);
    assert_eq!(h.agent_summary().steering, true);
    let sid = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => "/tmp" }).unwrap().get("sessionId").to_js_string();
    let h2 = h.clone();
    let s2 = sid.clone();
    let first = rt::background("turn", move || h2.handle_call(None, "session/prompt", text_prompt(&s2, "slow one")));
    p.wait_op("turn", |m| m.get("running").truthy());
    // Plain send queues
    let q = h.handle_call(Some(&p.client), "session/prompt", text_prompt(&sid, "queued")).unwrap();
    assert_eq!(q.get("outcome").as_str(), Some("queued"));
    // Send Next (steer: true) merges queue + draft and injects without cancelling the running turn
    let mut sp = text_prompt(&sid, "steer agy");
    sp.set("steer", true);
    let r = h.handle_call(Some(&p.client), "session/prompt", sp).unwrap();
    assert_eq!(r.get("outcome").as_str(), Some("steered"));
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
    assert_eq!(def.get("outcome").as_str(), Some("queuedToSteer"));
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
    assert_eq!(h.agent_summary().steering, true);
    let sid = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => "/tmp" }).unwrap().get("sessionId").to_js_string();
    let h2 = h.clone();
    let s2 = sid.clone();
    let first = rt::background("turn", move || h2.handle_call(None, "session/prompt", text_prompt(&s2, "slow")));
    p.wait_op("turn", |m| m.get("running").truthy());
    let q = h.handle_call(Some(&p.client), "session/prompt", text_prompt(&sid, "first q")).unwrap();
    assert_eq!(q.get("outcome").as_str(), Some("queued"));
    let mut sp = text_prompt(&sid, "cut in");
    sp.set("steer", true);
    let r = h.handle_call(Some(&p.client), "session/prompt", sp).unwrap();
    assert_eq!(r.get("outcome").as_str(), Some("steered"));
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
    let r = h.handle_call(Some(&p.client), "bridge/shell", obj! { "sessionId" => sid.as_str(), "id" => crate::crypto::uuid(), "command" => cmd }).unwrap();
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

fn mk_status(cid: &str, parent: &str, role: Option<&str>, type_name: Option<&str>, created_at_ms: u64, busy: bool, killed: bool) -> SubagentStatus {
    SubagentStatus {
        conversation_id: cid.into(), parent_id: parent.into(),
        role: role.map(String::from), type_name: type_name.map(String::from),
        created_at_ms, modified_at_ms: created_at_ms, busy, killed,
    }
}

#[test]
fn synthetic_subagents_reconcile_mid_turn_from_status_db() {
    let statuses: Arc<Mutex<HashMap<String, bool>>> = Arc::new(Mutex::new(HashMap::new()));
    let s_ref = statuses.clone();
    let h = Hub::new(HubOptions {
        id: "agy".into(), agent_command: node(), agent_args: vec![mock()],
        log: Arc::new(|_| {}), home: "/tmp".into(), locks: Locks::Off, idle_close_ms: 0,
        subagent_status: Some(Arc::new(move |_| {
            let rows = s_ref.lock().unwrap().iter().map(|(id, &busy)| mk_status(id, "", None, None, 0, busy, false)).collect();
            Ok(rows)
        })),
        subagent_poll_ms: 0, synth_subagent_grace_ms: 4000, ..Default::default()
    });
    let p = Phone::new(1);
    h.add_client(&p.client);
    let sid = "s-long-turn";
    {
        let mut st = h.lock();
        let s = h.session_mut(&mut st, sid, Some("/tmp"));
        s.loaded = true;
        s.running = true;
        s.subscribe(&p.client);
    }
    let cid_a = "0c3089bb-ba02-4f64-b48a-9f9e59bcd622";
    let cid_b = "05963a26-c70c-4867-a391-9a4355e52f0d";
    let cid_c = "2ef4246b-8e9d-4c3c-a93b-1c1ea8c31929";
    let launch = |tcid: &str, role: &str, cid: &str| {
        let mut st = h.lock();
        let text = format!("Created the following subagent:\n{{\n  \"conversationId\":  \"{cid}\",\n  \"logAbsoluteUri\":  \"file:///tmp/{cid}.jsonl\"\n}}");
        let u1 = obj! {
            "sessionUpdate" => "tool_call", "toolCallId" => tcid, "name" => "invoke_subagent", "status" => "in_progress",
            "args" => obj! { "Role" => role, "TypeName" => "research", "Prompt" => "inspect" }
        };
        assert!(h.handle_synthetic_subagent(&mut st, sid, &u1));
        let u2 = obj! {
            "sessionUpdate" => "tool_call_update", "toolCallId" => tcid, "status" => "completed",
            "content" => vec![obj! { "type" => "content", "content" => obj! { "type" => "text", "text" => text } }]
        };
        assert!(h.handle_synthetic_subagent(&mut st, sid, &u2));
    };
    launch("tc-a", "Shot Reviewer A", cid_a);
    launch("tc-b", "Shot Reviewer B", cid_b);
    launch("tc-c", "Audio QA Director", cid_c);
    assert_eq!(subagents_running(&h.lock(), sid), 3);

    // Poll 1: A is busy in DB, B reports idle but is still inside launch grace window, C is absent -> none settled yet
    {
        let mut m = statuses.lock().unwrap();
        m.insert(cid_a.into(), true);
        m.insert(cid_b.into(), false);
    }
    assert_eq!(h.poll_synthetic_subagents(), 0);
    assert_eq!(subagents_running(&h.lock(), sid), 3);

    // Poll 2: A flips busy -> idle (seen_busy_in_db = true) -> settles immediately even within grace window
    statuses.lock().unwrap().insert(cid_a.into(), false);
    assert_eq!(h.poll_synthetic_subagents(), 1);
    assert_eq!(subagents_running(&h.lock(), sid), 2);
    assert_eq!(h.lock().children.get(&format!("agy-sub:{sid}:tc-a")).unwrap().state.get("state").as_str(), Some("idle"));

    // A late tool_call_update for the original invoke_subagent must not resurrect A back to running
    {
        let mut st = h.lock();
        let late = obj! { "sessionUpdate" => "tool_call_update", "toolCallId" => "tc-a", "status" => "completed" };
        assert!(h.handle_synthetic_subagent(&mut st, sid, &late));
        assert_eq!(subagents_running(&st, sid), 2);
        assert_eq!(st.children.get(&format!("agy-sub:{sid}:tc-a")).unwrap().state.get("state").as_str(), Some("idle"));
    }

    // Poll 3: once grace window passes for fast-finishing B, reconcile settles B while missing C stays running
    {
        let mut st = h.lock();
        let b = st.children.get(&format!("agy-sub:{sid}:tc-b")).unwrap();
        let b_grace_since = b.launched_at.max(b.launch_completed_at);
        let snap: Vec<SubagentStatus> = statuses.lock().unwrap().iter().map(|(id, &busy)| mk_status(id, "", None, None, 0, busy, false)).collect();
        assert_eq!(h.reconcile_synthetic_subagents(&mut st, &snap, b_grace_since + 4000), 1);
        assert_eq!(subagents_running(&st, sid), 1);
    }

    // Follow-up send_message wakes A back up to running and records the follow-up message in A's transcript
    {
        let mut st = h.lock();
        let sm1 = obj! {
            "sessionUpdate" => "tool_call", "toolCallId" => "tc-msg-1", "name" => "send_message", "status" => "in_progress",
            "args" => obj! { "Recipient" => cid_a, "Message" => "check shot 09 again" }
        };
        assert!(!h.handle_synthetic_subagent(&mut st, sid, &sm1));
        let sm2 = obj! { "sessionUpdate" => "tool_call_update", "toolCallId" => "tc-msg-1", "status" => "completed" };
        assert!(!h.handle_synthetic_subagent(&mut st, sid, &sm2));
        assert_eq!(subagents_running(&st, sid), 2);
        assert_eq!(st.children.get(&format!("agy-sub:{sid}:tc-a")).unwrap().state.get("state").as_str(), Some("running"));
    }
    assert!(p.ops("update").iter().any(|m| {
        m.at(&["update", "sessionUpdate"]).as_str() == Some("user_message_chunk")
            && m.at(&["update", "_meta", "leash", "subagent"]).as_str() == Some(format!("agy-sub:{sid}:tc-a").as_str())
            && m.at(&["update", "content", "text"]).as_str() == Some("check shot 09 again")
    }));
    // And once A finishes again in DB (busy -> idle), it settles cleanly
    statuses.lock().unwrap().insert(cid_a.into(), true);
    assert_eq!(h.poll_synthetic_subagents(), 0);
    statuses.lock().unwrap().insert(cid_a.into(), false);
    assert_eq!(h.poll_synthetic_subagents(), 1);
    assert_eq!(subagents_running(&h.lock(), sid), 1);
    h.stop();
}

#[test]
fn synthetic_subagents_settle_on_manage_kill_and_list() {
    let h = Hub::new(HubOptions {
        id: "agy".into(), agent_command: node(), agent_args: vec![mock()],
        log: Arc::new(|_| {}), home: "/tmp".into(), locks: Locks::Off, idle_close_ms: 0,
        subagent_poll_ms: 0, ..Default::default()
    });
    let sid = "s-manage";
    {
        let mut st = h.lock();
        let s = h.session_mut(&mut st, sid, Some("/tmp"));
        s.loaded = true;
        s.running = true;
    }
    let cid_a = "11111111-1111-1111-1111-111111111111";
    let cid_b = "22222222-2222-2222-2222-222222222222";
    let cid_c = "33333333-3333-3333-3333-333333333333";
    for (tcid, role, cid) in [("t1", "Reviewer A", cid_a), ("t2", "Reviewer B", cid_b), ("t3", "Reviewer C", cid_c)] {
        let mut st = h.lock();
        let u = obj! {
            "sessionUpdate" => "tool_call", "toolCallId" => tcid, "name" => "invoke_subagent", "status" => "completed",
            "args" => obj! { "Role" => role, "TypeName" => "research" },
            "rawOutput" => obj! { "conversationId" => cid }
        };
        assert!(h.handle_synthetic_subagent(&mut st, sid, &u));
    }
    assert_eq!(subagents_running(&h.lock(), sid), 3);

    // Targeted kill settles only A with stopReason=cancelled
    {
        let mut st = h.lock();
        let k1 = obj! {
            "sessionUpdate" => "tool_call", "toolCallId" => "mk-1", "name" => "manage_subagents", "status" => "in_progress",
            "args" => obj! { "Action" => "kill", "ConversationIds" => arr![cid_a] }
        };
        assert!(!h.handle_synthetic_subagent(&mut st, sid, &k1));
        let k2 = obj! { "sessionUpdate" => "tool_call_update", "toolCallId" => "mk-1", "status" => "completed" };
        assert!(!h.handle_synthetic_subagent(&mut st, sid, &k2));
        assert_eq!(subagents_running(&st, sid), 2);
        assert_eq!(st.children.get(&format!("agy-sub:{sid}:t1")).unwrap().state.get("stopReason").as_str(), Some("cancelled"));
        assert_eq!(st.children.get(&format!("agy-sub:{sid}:t2")).unwrap().state.get("state").as_str(), Some("running"));
    }

    // manage_subagents list settles B (reported idle) while leaving C (reported running)
    {
        let mut st = h.lock();
        let l1 = obj! {
            "sessionUpdate" => "tool_call", "toolCallId" => "ml-1", "name" => "manage_subagents", "status" => "in_progress",
            "args" => obj! { "Action" => "list" }
        };
        assert!(!h.handle_synthetic_subagent(&mut st, sid, &l1));
        let payload = format!("[{{\"conversationId\":\"{cid_b}\",\"runState\":\"RUN_STATE_IDLE\"}},{{\"conversationId\":\"{cid_c}\",\"runState\":\"RUN_STATE_RUNNING\"}}]");
        let l2 = obj! {
            "sessionUpdate" => "tool_call_update", "toolCallId" => "ml-1", "status" => "completed",
            "content" => vec![obj! { "type" => "content", "content" => obj! { "type" => "text", "text" => payload } }]
        };
        assert!(!h.handle_synthetic_subagent(&mut st, sid, &l2));
        assert_eq!(subagents_running(&st, sid), 1);
        assert_eq!(st.children.get(&format!("agy-sub:{sid}:t2")).unwrap().state.get("stopReason").as_str(), Some("end_turn"));
        assert_eq!(st.children.get(&format!("agy-sub:{sid}:t3")).unwrap().state.get("state").as_str(), Some("running"));
    }

    // manage_subagents list saying "No active subagents" settles remaining C
    {
        let mut st = h.lock();
        let l3 = obj! {
            "sessionUpdate" => "tool_call", "toolCallId" => "ml-2", "name" => "manage_subagents", "status" => "completed",
            "args" => obj! { "Action" => "list" },
            "rawOutput" => "No active subagents."
        };
        assert!(!h.handle_synthetic_subagent(&mut st, sid, &l3));
        assert_eq!(subagents_running(&st, sid), 0);
        assert_eq!(st.children.get(&format!("agy-sub:{sid}:t3")).unwrap().state.get("stopReason").as_str(), Some("end_turn"));
    }
    h.stop();
}

#[test]
fn synthetic_subagent_poll_timer_auto_settles_and_idles_when_empty() {
    let polls = Arc::new(Mutex::new(0usize));
    let p_count = polls.clone();
    let cid = "44444444-4444-4444-4444-444444444444";
    let h = Hub::new(HubOptions {
        id: "agy".into(), agent_command: node(), agent_args: vec![mock()],
        log: Arc::new(|_| {}), home: "/tmp".into(), locks: Locks::Off, idle_close_ms: 0,
        subagent_status: Some(Arc::new(move |q| {
            *p_count.lock().unwrap() += 1;
            let rows = q.child_ids.iter().map(|id| mk_status(id, "", None, None, 0, false, false)).collect();
            Ok(rows)
        })),
        subagent_poll_ms: 30, synth_subagent_grace_ms: 0, ..Default::default()
    });
    let phone = Phone::new(1);
    h.add_client(&phone.client);
    // No running subagents -> timer performs zero status queries
    rt::sleep_ms(80);
    assert_eq!(*polls.lock().unwrap(), 0);
    let sid = "s-timer";
    {
        let mut st = h.lock();
        let s = h.session_mut(&mut st, sid, Some("/tmp"));
        s.loaded = true;
        s.running = true;
        s.subscribe(&phone.client);
        let u = obj! {
            "sessionUpdate" => "tool_call", "toolCallId" => "t-timer", "name" => "invoke_subagent", "status" => "completed",
            "args" => obj! { "Role" => "Worker", "TypeName" => "research" },
            "rawOutput" => obj! { "conversationId" => cid }
        };
        assert!(h.handle_synthetic_subagent(&mut st, sid, &u));
    }
    // Timer automatically detects idle and broadcasts subagent_update + turn with subagents=0
    let done = phone.wait_op("update", |m| {
        m.at(&["update", "sessionUpdate"]).as_str() == Some("subagent_update")
            && m.at(&["update", "state", "state"]).as_str() == Some("idle")
    });
    assert_eq!(done.at(&["update", "state", "stopReason"]).as_str(), Some("end_turn"));
    phone.wait_op("turn", |m| m.get("sessionId").as_str() == Some(sid) && m.get("subagents").as_f64() == Some(0.0));
    let settled_polls = *polls.lock().unwrap();
    assert!(settled_polls >= 1);
    // Once settled, timer goes back to zero queries
    rt::sleep_ms(80);
    assert_eq!(*polls.lock().unwrap(), settled_polls);
    h.stop();
}

#[test]
fn synthetic_subagents_discover_from_parent_db_without_tool_output() {
    let db_rows: Arc<Mutex<Vec<SubagentStatus>>> = Arc::new(Mutex::new(Vec::new()));
    let last_query: Arc<Mutex<SubagentQuery>> = Arc::new(Mutex::new(SubagentQuery::default()));
    let rows_ref = db_rows.clone();
    let q_ref = last_query.clone();
    let h = Hub::new(HubOptions {
        id: "agy".into(), agent_command: node(), agent_args: vec![mock()],
        log: Arc::new(|_| {}), home: "/tmp".into(), locks: Locks::Off, idle_close_ms: 0,
        subagent_status: Some(Arc::new(move |q| {
            *q_ref.lock().unwrap() = q.clone();
            Ok(rows_ref.lock().unwrap().clone())
        })),
        subagent_poll_ms: 0, synth_subagent_grace_ms: 4000, ..Default::default()
    });
    let sid = "44c1c803-69a5-41dc-bb8b-ef2cd3640898";
    {
        let mut st = h.lock();
        let s = h.session_mut(&mut st, sid, Some("/tmp"));
        s.loaded = true;
        s.running = true;
    }
    // Mimic real agy acp 1.6.0: invoke_subagent has ONLY args/rawInput, NO rawOutput and NO content.
    let launch_bare = |tcid: &str, role: &str, tname: &str| {
        let mut st = h.lock();
        let u = obj! {
            "sessionUpdate" => "tool_call", "toolCallId" => tcid, "name" => "invoke_subagent", "status" => "completed",
            "args" => obj! { "Role" => role, "TypeName" => tname, "Prompt" => "do work" },
            "rawInput" => obj! { "Role" => role, "TypeName" => tname, "Prompt" => "do work" }
        };
        assert!(h.handle_synthetic_subagent(&mut st, sid, &u));
    };
    launch_bare("tc-1", "ParallelRace Splitter", "self");
    launch_bare("tc-2", "DailyReceipt Splitter", "self");
    launch_bare("tc-3", "QuotaRunway Splitter", "self");
    assert_eq!(subagents_running(&h.lock(), sid), 3);

    let launched = h.lock().children.get(&format!("agy-sub:{sid}:tc-1")).unwrap().launched_at;
    let old_cid = "00000000-0000-0000-0000-000000000001";
    let cid_1 = "ed01270a-9804-4681-b16a-47a087e570cf";
    let cid_2 = "53349532-73b9-48cc-8512-13263437d2b6";
    let cid_3 = "8b9cca5d-3f48-4c37-b6c2-7c3fba6c480d";

    // Poll 1: DB has a stale historical row with the SAME role from 10 minutes ago, plus live cid_1 (busy)
    // and cid_2 (killed). cid_3 hasn't appeared in DB yet.
    *db_rows.lock().unwrap() = vec![
        mk_status(old_cid, sid, Some("ParallelRace Splitter"), Some("self"), launched.saturating_sub(600_000), false, false),
        mk_status(cid_1, sid, Some("ParallelRace Splitter"), Some("self"), launched + 50, true, false),
        mk_status(cid_2, sid, Some("DailyReceipt Splitter"), Some("self"), launched + 60, false, true),
    ];
    // Poll must query parent_ids even though none of the children have agy_conversation_id yet.
    assert_eq!(h.poll_synthetic_subagents(), 1, "killed cid_2 settles immediately");
    assert_eq!(last_query.lock().unwrap().parent_ids, vec![sid.to_string()]);
    {
        let st = h.lock();
        assert_eq!(st.children.get(&format!("agy-sub:{sid}:tc-1")).unwrap().agy_conversation_id.as_deref(), Some(cid_1));
        assert_eq!(st.children.get(&format!("agy-sub:{sid}:tc-2")).unwrap().agy_conversation_id.as_deref(), Some(cid_2));
        assert_eq!(st.children.get(&format!("agy-sub:{sid}:tc-2")).unwrap().state.get("stopReason").as_str(), Some("cancelled"));
        // tc-3 must NOT mis-bind to the stale old_cid or to any sibling with a different role
        assert_eq!(st.children.get(&format!("agy-sub:{sid}:tc-3")).unwrap().agy_conversation_id.as_deref(), None);
        assert_eq!(subagents_running(&st, sid), 2);
    }

    // Poll 2: cid_1 finishes (busy -> idle), cid_3 appears already idle (fast finish, still within grace window)
    *db_rows.lock().unwrap() = vec![
        mk_status(cid_1, sid, Some("ParallelRace Splitter"), Some("self"), launched + 50, false, false),
        mk_status(cid_3, sid, Some("QuotaRunway Splitter"), Some("self"), launched + 80, false, false),
    ];
    assert_eq!(h.poll_synthetic_subagents(), 1, "cid_1 saw busy->idle so settles immediately; cid_3 waits grace");
    {
        let st = h.lock();
        assert_eq!(st.children.get(&format!("agy-sub:{sid}:tc-1")).unwrap().state.get("state").as_str(), Some("idle"));
        assert_eq!(st.children.get(&format!("agy-sub:{sid}:tc-3")).unwrap().agy_conversation_id.as_deref(), Some(cid_3));
        assert_eq!(subagents_running(&st, sid), 1);
    }

    // Poll 3: after grace window passes, fast-finishing cid_3 settles too
    {
        let mut st = h.lock();
        let c3 = st.children.get(&format!("agy-sub:{sid}:tc-3")).unwrap();
        let c3_grace_since = c3.launched_at.max(c3.launch_completed_at).max(launched + 80);
        let snap = db_rows.lock().unwrap().clone();
        assert_eq!(h.reconcile_synthetic_subagents(&mut st, &snap, c3_grace_since + 4000), 1);
        assert_eq!(subagents_running(&st, sid), 0);
    }

    // Once bound via DB discovery, send_message(Recipient = cid_1) wakes tc-1 back up cleanly
    {
        let mut st = h.lock();
        let sm = obj! {
            "sessionUpdate" => "tool_call", "toolCallId" => "tc-sm", "name" => "send_message", "status" => "completed",
            "args" => obj! { "Recipient" => cid_1, "Message" => "recheck imports" }
        };
        assert!(!h.handle_synthetic_subagent(&mut st, sid, &sm));
        assert_eq!(subagents_running(&st, sid), 1);
        assert_eq!(st.children.get(&format!("agy-sub:{sid}:tc-1")).unwrap().state.get("state").as_str(), Some("running"));
    }
    // And settles again once DB flips busy -> idle
    *db_rows.lock().unwrap() = vec![mk_status(cid_1, sid, Some("ParallelRace Splitter"), Some("self"), launched + 50, true, false)];
    assert_eq!(h.poll_synthetic_subagents(), 0);
    *db_rows.lock().unwrap() = vec![mk_status(cid_1, sid, Some("ParallelRace Splitter"), Some("self"), launched + 50, false, false)];
    assert_eq!(h.poll_synthetic_subagents(), 1);
    assert_eq!(subagents_running(&h.lock(), sid), 0);
    h.stop();
}

#[test]
fn upload_prunes_expired_and_over_budget_copies() {
    use std::io::Write;
    use std::process::{Command, Stdio};

    let root = std::env::temp_dir().join(format!("leash-upload-prune-{}", rt::now_ms()));
    let _ = std::fs::remove_dir_all(&root);
    let old_dir = root.join("old-sess");
    let fresh_dir = root.join("fresh-sess");
    std::fs::create_dir_all(&old_dir).unwrap();
    std::fs::create_dir_all(&fresh_dir).unwrap();

    let old_file = old_dir.join("stale.bin");
    let fresh_file = fresh_dir.join("keep.bin");
    std::fs::write(&old_file, vec![b'a'; 128]).unwrap();
    std::fs::write(&fresh_file, vec![b'b'; 128]).unwrap();

    // Backdate `old_file` by 4 days so it exceeds the 72h TTL.
    let status = Command::new(node())
        .args(["-e", "const fs=require('fs'); const t=Date.now()/1000 - 4*86400; fs.utimesSync(process.argv[1], t, t);", old_file.to_str().unwrap()])
        .status().unwrap();
    assert!(status.success());

    // 1. Uploading a new file automatically prunes expired copies and removes empty session dirs.
    let payload = b"fresh-upload-body";
    let b64 = crate::crypto::base64(payload);
    let mut child = Command::new(node())
        .args([helper_script().as_str(), "upload", "new-sess", "doc.txt", &payload.len().to_string()])
        .env("LEASH_UPLOADS_DIR", &root)
        .env("LEASH_UPLOAD_TTL_MS", (72 * 3600 * 1000u64).to_string())
        .env("LEASH_UPLOAD_MAX_BYTES", (1024 * 1024u64).to_string())
        .stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped())
        .spawn().unwrap();
    child.stdin.take().unwrap().write_all(b64.as_bytes()).unwrap();
    let out = child.wait_with_output().unwrap();
    assert!(out.status.success(), "stderr: {}", String::from_utf8_lossy(&out.stderr));
    let uploaded = crate::json::parse(&String::from_utf8_lossy(&out.stdout)).unwrap();
    let uploaded_path = std::path::PathBuf::from(uploaded.get("path").str_or_empty());
    assert!(uploaded_path.exists());
    assert!(!old_file.exists(), "expired upload should be deleted");
    assert!(!old_dir.exists(), "empty expired session directory should be removed");
    assert!(fresh_file.exists(), "fresh upload within TTL should survive");

    // 2. Backdate `fresh_file` slightly (still within TTL) so it is older than `uploaded_path`, then enforce a tight
    // total size budget via `prune-uploads`: oldest file is evicted, newest stays.
    let status2 = Command::new(node())
        .args(["-e", "const fs=require('fs'); const t=Date.now()/1000 - 300; fs.utimesSync(process.argv[1], t, t);", fresh_file.to_str().unwrap()])
        .status().unwrap();
    assert!(status2.success());

    let out2 = Command::new(node())
        .args([helper_script().as_str(), "prune-uploads"])
        .env("LEASH_UPLOADS_DIR", &root)
        .env("LEASH_UPLOAD_TTL_MS", (72 * 3600 * 1000u64).to_string())
        .env("LEASH_UPLOAD_MAX_BYTES", "64")
        .output().unwrap();
    assert!(out2.status.success(), "stderr: {}", String::from_utf8_lossy(&out2.stderr));
    let stats = crate::json::parse(&String::from_utf8_lossy(&out2.stdout)).unwrap();
    assert_eq!(stats.get("removedFiles").as_f64(), Some(1.0));
    assert!(!fresh_file.exists(), "older file over budget should be evicted");
    assert!(!fresh_dir.exists(), "empty session directory after eviction should be removed");
    assert!(uploaded_path.exists(), "newest file within budget should survive");

    // 3. Uploading a file larger than maxTotalBytes never deletes the newly uploaded file itself.
    let big = vec![b'z'; 96];
    let big_b64 = crate::crypto::base64(&big);
    let mut child3 = Command::new(node())
        .args([helper_script().as_str(), "upload", "new-sess", "big.bin", &big.len().to_string()])
        .env("LEASH_UPLOADS_DIR", &root)
        .env("LEASH_UPLOAD_MAX_BYTES", "32")
        .stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped())
        .spawn().unwrap();
    child3.stdin.take().unwrap().write_all(big_b64.as_bytes()).unwrap();
    let out3 = child3.wait_with_output().unwrap();
    assert!(out3.status.success(), "stderr: {}", String::from_utf8_lossy(&out3.stderr));
    let uploaded3 = crate::json::parse(&String::from_utf8_lossy(&out3.stdout)).unwrap();
    let big_path = std::path::PathBuf::from(uploaded3.get("path").str_or_empty());
    assert!(big_path.exists(), "newly uploaded file must never be pruned during its own upload");
    assert!(!uploaded_path.exists(), "prior file should be evicted to respect budget");

    let _ = std::fs::remove_dir_all(&root);
}

fn init_temp_git_repo(tag: &str) -> std::path::PathBuf {
    use std::process::Command;
    let dir = std::env::temp_dir().join(format!("leash-undo-{}-{}-{}", tag, std::process::id(), rt::now_ms()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let run = |args: &[&str]| {
        let st = Command::new("git").args(args).current_dir(&dir).status().unwrap();
        assert!(st.success(), "git {:?} failed", args);
    };
    run(&["init", "-q"]);
    run(&["config", "user.email", "test@leash.local"]);
    run(&["config", "user.name", "Leash Test"]);
    std::fs::write(dir.join("app.txt"), "initial\n").unwrap();
    run(&["add", "-A"]);
    run(&["commit", "-q", "-m", "init"]);
    dir
}

#[test]
fn undo_native_rewind_with_git_checkpoint_reverts_files_and_truncates_history() {
    let repo = init_temp_git_repo("rewind");
    let state_dir = std::env::temp_dir().join(format!("leash-undo-state-{}-{}", std::process::id(), rt::now_ms()));
    let _ = std::fs::remove_dir_all(&state_dir);
    let mut env = platform::process_env();
    env.insert("MOCK_REWIND".into(), "1".into());
    let (left, host) = crate::ext::tests::Left::host(["first prompt", "second prompt"]);
    let h = Hub::new(HubOptions {
        id: "codex".into(),
        label: "Codex".into(),
        agent_command: node(),
        agent_args: vec![mock()],
        agent_env: env,
        log: Arc::new(|_| {}),
        home: std::env::temp_dir().to_string_lossy().into_owned(),
        locks: Locks::Off,
        idle_close_ms: 0,
        state_dir: Some(state_dir.to_string_lossy().into_owned()),
        local_helper: vec![node(), helper_script()],
        extensions: Some(host),
        ..Default::default()
    });
    h.start_agent();
    assert_eq!(h.agent_summary().undo, Some(protocol::UndoMode::Rewind));

    let p = Phone::new(1);
    h.add_client(&p.client);
    let cwd = repo.to_string_lossy().into_owned();
    let sid = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => cwd.as_str() }).unwrap().get("sessionId").to_js_string();

    // Turn 0: initial prompt, then simulate edits made during Turn 0.
    h.handle_call(Some(&p.client), "session/prompt", text_prompt(&sid, "first prompt")).unwrap();
    std::fs::write(repo.join("app.txt"), "after-turn-0\n").unwrap();

    // Turn 1: second prompt; checkpoint before Turn 1 captures "after-turn-0". Then simulate Turn 1 edits.
    h.handle_call(Some(&p.client), "session/prompt", text_prompt(&sid, "second prompt")).unwrap();
    std::fs::write(repo.join("app.txt"), "after-turn-1\n").unwrap();
    std::fs::write(repo.join("extra.txt"), "created-in-turn-1\n").unwrap();

    // Preview undoing to Turn 1 (userIndex 1).
    let prev = h.handle_call(Some(&p.client), "bridge/undoPreview", obj! { "sessionId" => sid.as_str(), "userIndex" => 1 }).unwrap();
    assert!(prev.get("plan").is_object(), "preview: {}", prev.to_json());
    assert_eq!(prev.at(&["plan", "mode"]).as_str(), Some("rewind"));
    assert_eq!(prev.at(&["plan", "promptText"]).as_str(), Some("second prompt"));
    assert_eq!(prev.at(&["plan", "turnsRemoved"]).as_u64(), Some(1));
    assert!(prev.at(&["plan", "canRevertFiles"]).truthy());
    assert_eq!(prev.at(&["plan", "changedFileCount"]).as_u64(), Some(2));

    // Execute undo with revertFiles: true.
    let res = h.handle_call(Some(&p.client), "bridge/undo", obj! { "sessionId" => sid.as_str(), "userIndex" => 1, "revertFiles" => true }).unwrap();
    assert_eq!(res.get("mode").as_str(), Some("rewind"));
    assert!(res.get("newSessionId").is_null());
    assert_eq!(res.get("promptText").as_str(), Some("second prompt"));
    assert!(res.get("filesReverted").truthy());
    assert_eq!(res.get("revertedFileCount").as_u64(), Some(2));

    // Workspace files rolled back cleanly to pre-Turn-1 state.
    assert_eq!(std::fs::read_to_string(repo.join("app.txt")).unwrap(), "after-turn-0\n");
    assert!(!repo.join("extra.txt").exists());

    // Connected client received session_rewound and the session log no longer contains Turn 1.
    let rw = p.wait_op("session_rewound", |m| m.get("sessionId").as_str() == Some(sid.as_str()));
    assert_eq!(rw.get("epoch"), res.get("epoch"));
    let att = h.attach(Some(&p.client), &obj! { "sessionId" => sid.as_str() }).unwrap();
    let user_texts: Vec<String> = att.get("events").items().iter()
        .filter(|e| e.at(&["update", "sessionUpdate"]).as_str() == Some("user_message_chunk"))
        .map(|e| e.at(&["update", "content", "text"]).to_js_string())
        .collect();
    assert_eq!(user_texts, vec!["first prompt"]);
    assert_eq!(left.heard(), [(sid.clone(), Some([false, true]))], "only what was undone is left behind");

    h.stop();
    let _ = std::fs::remove_dir_all(&repo);
    let _ = std::fs::remove_dir_all(&state_dir);
}

#[test]
fn undo_air_fork_branches_history_and_turn_zero_starts_fresh_session() {
    let repo = init_temp_git_repo("airfork");
    let mut env = platform::process_env();
    env.insert("MOCK_AIR_FORK".into(), "1".into());
    let (left, host) = crate::ext::tests::Left::host(["turn zero", "turn one"]);
    let h = Hub::new(HubOptions {
        id: "agy".into(),
        label: "Antigravity".into(),
        agent_command: node(),
        agent_args: vec![mock()],
        agent_env: env,
        log: Arc::new(|_| {}),
        home: std::env::temp_dir().to_string_lossy().into_owned(),
        locks: Locks::Off,
        idle_close_ms: 0,
        local_helper: vec![node(), helper_script()],
        extensions: Some(host),
        ..Default::default()
    });
    h.start_agent();
    assert_eq!(h.agent_summary().undo, Some(protocol::UndoMode::Fork));

    let p = Phone::new(1);
    h.add_client(&p.client);
    let cwd = repo.to_string_lossy().into_owned();
    let sid = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => cwd.as_str() }).unwrap().get("sessionId").to_js_string();
    h.handle_call(Some(&p.client), "session/prompt", text_prompt(&sid, "turn zero")).unwrap();
    std::fs::write(repo.join("app.txt"), "edited-in-t0\n").unwrap();
    h.handle_call(Some(&p.client), "session/prompt", text_prompt(&sid, "turn one")).unwrap();
    std::fs::write(repo.join("app.txt"), "edited-in-t1\n").unwrap();

    // 1. Undo Turn 1 via agy AIR per-turn session/fork (conversation only: files stay untouched).
    let prev1 = h.handle_call(Some(&p.client), "bridge/undoPreview", obj! { "sessionId" => sid.as_str(), "userIndex" => 1 }).unwrap();
    assert_eq!(prev1.at(&["plan", "mode"]).as_str(), Some("fork"));
    assert!(prev1.at(&["plan", "canRevertFiles"]).truthy());
    assert_eq!(prev1.at(&["plan", "changedFileCount"]).as_u64(), Some(1));

    let res1 = h.handle_call(Some(&p.client), "bridge/undo", obj! { "sessionId" => sid.as_str(), "userIndex" => 1, "revertFiles" => false }).unwrap();
    assert_eq!(res1.get("mode").as_str(), Some("fork"));
    let forked_sid = res1.get("newSessionId").to_js_string();
    assert!(!forked_sid.is_empty() && forked_sid != sid);
    assert_eq!(left.heard(), [(sid.clone(), Some([false, true]))], "what came before the undone part goes on");
    assert_eq!(*left.heirs.lock().unwrap(), [Some(forked_sid.clone())]);
    assert_eq!(res1.get("promptText").as_str(), Some("turn one"));
    assert!(!res1.get("filesReverted").truthy());
    assert_eq!(std::fs::read_to_string(repo.join("app.txt")).unwrap(), "edited-in-t1\n");

    // Original session keeps both turns; forked session has only Turn 0.
    let orig_att = h.attach(Some(&p.client), &obj! { "sessionId" => sid.as_str() }).unwrap();
    let orig_users: Vec<String> = orig_att.get("events").items().iter()
        .filter(|e| e.at(&["update", "sessionUpdate"]).as_str() == Some("user_message_chunk"))
        .map(|e| e.at(&["update", "content", "text"]).to_js_string())
        .collect();
    assert_eq!(orig_users, vec!["turn zero", "turn one"]);

    let fork_att = h.attach(Some(&p.client), &obj! { "sessionId" => forked_sid.as_str() }).unwrap();
    let fork_users: Vec<String> = fork_att.get("events").items().iter()
        .filter(|e| e.at(&["update", "sessionUpdate"]).as_str() == Some("user_message_chunk"))
        .map(|e| e.at(&["update", "content", "text"]).to_js_string())
        .collect();
    assert_eq!(fork_users, vec!["turn zero"]);

    // 2. Undo Turn 0 on the forked session (which inherited Turn 0's checkpoint!): starts fresh session & reverts files to "initial".
    let prev0 = h.handle_call(Some(&p.client), "bridge/undoPreview", obj! { "sessionId" => forked_sid.as_str(), "userIndex" => 0 }).unwrap();
    assert_eq!(prev0.at(&["plan", "mode"]).as_str(), Some("newSession"));
    assert!(prev0.at(&["plan", "canRevertFiles"]).truthy());

    let res0 = h.handle_call(Some(&p.client), "bridge/undo", obj! { "sessionId" => forked_sid.as_str(), "userIndex" => 0, "revertFiles" => true }).unwrap();
    assert_eq!(res0.get("mode").as_str(), Some("newSession"));
    let fresh_sid = res0.get("newSessionId").to_js_string();
    assert!(!fresh_sid.is_empty() && fresh_sid != forked_sid);
    assert_eq!(left.heard()[1..], [(forked_sid.clone(), None)], "nothing came before the first prompt");
    assert_eq!(res0.get("promptText").as_str(), Some("turn zero"));
    assert!(res0.get("filesReverted").truthy());
    assert_eq!(std::fs::read_to_string(repo.join("app.txt")).unwrap(), "initial\n");

    h.stop();
    let _ = std::fs::remove_dir_all(&repo);
}

#[test]
fn fork_session_supports_whole_conversation_and_mid_turn_agent_message() {
    let mut env = platform::process_env();
    env.insert("MOCK_AIR_FORK".into(), "1".into());
    let h = Hub::new(HubOptions {
        id: "agy".into(),
        label: "Antigravity".into(),
        agent_command: node(),
        agent_args: vec![mock()],
        agent_env: env,
        log: Arc::new(|_| {}),
        home: std::env::temp_dir().to_string_lossy().into_owned(),
        locks: Locks::Off,
        idle_close_ms: 0,
        local_helper: vec![node(), helper_script()],
        ..Default::default()
    });
    h.start_agent();
    assert!(h.agent_summary().fork);

    let p = Phone::new(1);
    h.add_client(&p.client);
    let sid = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => "/tmp" }).unwrap().get("sessionId").to_js_string();
    h.handle_call(Some(&p.client), "session/prompt", text_prompt(&sid, "alpha")).unwrap();
    h.handle_call(Some(&p.client), "session/prompt", text_prompt(&sid, "beta")).unwrap();

    // 1. Whole-session fork preserves both turns and leaves parent untouched.
    let whole = h.handle_call(Some(&p.client), "bridge/fork", obj! { "sessionId" => sid.as_str() }).unwrap();
    assert_eq!(whole.get("parentSessionId").as_str(), Some(sid.as_str()));
    let whole_id = whole.get("sessionId").to_js_string();
    assert!(!whole_id.is_empty() && whole_id != sid);
    let whole_att = h.attach(Some(&p.client), &obj! { "sessionId" => whole_id.as_str() }).unwrap();
    let whole_users: Vec<String> = whole_att.get("events").items().iter()
        .filter(|e| e.at(&["update", "sessionUpdate"]).as_str() == Some("user_message_chunk"))
        .map(|e| e.at(&["update", "content", "text"]).to_js_string())
        .collect();
    assert_eq!(whole_users, vec!["alpha", "beta"]);

    // 2. Mid-conversation fork after Turn 0's assistant reply (messageId "m0") keeps only Turn 0.
    let mid = h.handle_call(Some(&p.client), "bridge/fork", obj! { "sessionId" => sid.as_str(), "messageId" => "m0" }).unwrap();
    assert_eq!(mid.get("parentSessionId").as_str(), Some(sid.as_str()));
    let mid_id = mid.get("sessionId").to_js_string();
    assert!(!mid_id.is_empty() && mid_id != sid && mid_id != whole_id);
    let mid_att = h.attach(Some(&p.client), &obj! { "sessionId" => mid_id.as_str() }).unwrap();
    let mid_users: Vec<String> = mid_att.get("events").items().iter()
        .filter(|e| e.at(&["update", "sessionUpdate"]).as_str() == Some("user_message_chunk"))
        .map(|e| e.at(&["update", "content", "text"]).to_js_string())
        .collect();
    assert_eq!(mid_users, vec!["alpha"]);

    h.stop();
}

#[test]
fn claude_standard_rewind_works_without_air_client_meta() {
    let mut env = platform::process_env();
    env.insert("MOCK_STD_REWIND".into(), "1".into());
    let h = Hub::new(HubOptions {
        id: "claude".into(),
        label: "Claude Code".into(),
        agent_command: node(),
        agent_args: vec![mock()],
        agent_env: env,
        log: Arc::new(|_| {}),
        home: std::env::temp_dir().to_string_lossy().into_owned(),
        locks: Locks::Off,
        idle_close_ms: 0,
        local_helper: vec![node(), helper_script()],
        ..Default::default()
    });
    h.start_agent();
    // Like claude-agent-acp v1: initialize advertises fork (not sessionCapabilities.rewind), while
    // cursor_update carries capabilities.rewind and session/rewind is served from clientCapabilities.session.{cursors,rewind}.
    assert_eq!(h.agent_summary().undo, Some(protocol::UndoMode::Fork));

    let p = Phone::new(1);
    h.add_client(&p.client);
    let sid = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => "/tmp" }).unwrap().get("sessionId").to_js_string();
    h.handle_call(Some(&p.client), "session/prompt", text_prompt(&sid, "turn zero")).unwrap();
    h.handle_call(Some(&p.client), "session/prompt", text_prompt(&sid, "turn one")).unwrap();
    {
        // a message still in the queue was not undone
        let mut st = h.lock();
        let item = h.queue_item(&mut st, vec![obj! { "type" => "text", "text" => "waits" }], None);
        st.sessions.get_mut(&sid).unwrap().queue.push(item);
    }

    let prev = h.handle_call(Some(&p.client), "bridge/undoPreview", obj! { "sessionId" => sid.as_str(), "userIndex" => 1 }).unwrap();
    assert_eq!(prev.at(&["plan", "mode"]).as_str(), Some("rewind"));
    let res = h.handle_call(Some(&p.client), "bridge/undo", obj! { "sessionId" => sid.as_str(), "userIndex" => 1, "revertFiles" => false }).unwrap();
    assert_eq!(res.get("mode").as_str(), Some("rewind"));
    assert!(res.get("newSessionId").is_null());

    let att = h.attach(Some(&p.client), &obj! { "sessionId" => sid.as_str() }).unwrap();
    assert_eq!(att.get("queue").items().len(), 1);
    let users: Vec<String> = att.get("events").items().iter()
        .filter(|e| e.at(&["update", "sessionUpdate"]).as_str() == Some("user_message_chunk"))
        .map(|e| e.at(&["update", "content", "text"]).to_js_string())
        .collect();
    assert_eq!(users, vec!["turn zero"]);

    // what is written in place of the undone message goes before what waited behind that
    h.handle_call(Some(&p.client), "session/prompt", text_prompt(&sid, "turn one again")).unwrap();
    let att = h.attach(Some(&p.client), &obj! { "sessionId" => sid.as_str() }).unwrap();
    let words = att.get("events").to_json();
    let at = |t: &str| words.find(t).unwrap_or_else(|| panic!("{t} is not in {words}"));
    assert!(at("turn zero") < at("turn one again") && at("turn one again") < at("waits"));
    assert!(att.get("queue").items().is_empty());

    h.stop();
}

#[test]
fn of_two_prompts_at_once_one_waits_in_the_queue() {
    let home = std::env::temp_dir().join(format!("leash-race-{}", crate::crypto::random_hex(4))).to_string_lossy().into_owned();
    std::fs::create_dir_all(&home).unwrap();
    // the helper that looks at the folder's files before a turn gives the second one time to come in between
    let h = Hub::new(HubOptions { id: "agy".into(), agent_command: node(), agent_args: vec![mock()], log: Arc::new(|_| {}), home: home.clone(), locks: Locks::Off, idle_close_ms: 0, local_helper: vec![node(), helper_script()], ..Default::default() });
    h.start_agent();
    let p = Phone::new(1);
    h.add_client(&p.client);
    let sid = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => home.as_str() }).unwrap().get("sessionId").to_js_string();
    let mut seen = p.ops("request").len();
    let barrier = Arc::new(std::sync::Barrier::new(2));
    let (tx, rx) = std::sync::mpsc::channel();
    // Each prompt asks for permission ("edit") so whichever wins the turn stays blocked until we reply;
    // the first turn cannot finish before the second prompt arrives and gets its answer.
    for t in ["one edit", "two edit"] {
        let (h, c, q, b, tx) = (h.clone(), p.client.clone(), text_prompt(&sid, t), barrier.clone(), tx.clone());
        rt::spawn("prompt", move || {
            b.wait();
            let _ = tx.send(h.handle_call(Some(&c), "session/prompt", q));
        });
    }
    let first = rx.recv_timeout(std::time::Duration::from_secs(15)).expect("second prompt to answer while first turn blocks").unwrap();
    assert_eq!(first.get("outcome").as_str(), Some("queued"));
    let req1 = wait_new_request(&p, &mut seen);
    h.reply(Some(&p.client), req1.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "allow" } }, Value::Null).unwrap();
    let second = rx.recv_timeout(std::time::Duration::from_secs(15)).expect("first turn to finish after allow").unwrap();
    // Answer the flushed queued turn's permission card so it finishes cleanly before stop().
    let req2 = wait_new_request(&p, &mut seen);
    h.reply(Some(&p.client), req2.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "allow" } }, Value::Null).unwrap();
    eventually(|| p.ops("turn").iter().any(|m| m.get("running").as_bool() == Some(false)), "flushed queued turn to finish");
    let mut said: Vec<String> = [first, second].into_iter()
        .map(|r| r.get("outcome").as_str().or(r.get("stopReason").as_str()).unwrap_or("").to_string())
        .collect();
    said.sort();
    assert_eq!(said, ["end_turn", "queued"]);
    h.stop();
    let _ = std::fs::remove_dir_all(&home);
}

#[test]
fn paged_attach_carries_forward_running_subagents_announced_before_page_cut() {
    let h = Hub::new(HubOptions {
        id: "claude".into(),
        label: "Claude Code".into(),
        agent_command: node(),
        agent_args: vec![mock()],
        agent_env: platform::process_env(),
        log: Arc::new(|_| {}),
        home: std::env::temp_dir().to_string_lossy().into_owned(),
        locks: Locks::Off,
        idle_close_ms: 0,
        ..Default::default()
    });
    h.start_agent();
    let p = Phone::new(1);
    h.add_client(&p.client);
    let sid = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => "/tmp" }).unwrap().get("sessionId").to_js_string();
    // Spawn a background subagent (stays running after prompt returns) and approve its tool call.
    let h_prompt = h.clone();
    let sid_p = sid.clone();
    let c_p = p.client.clone();
    let prompt_done = rt::background("prompt", move || h_prompt.handle_call(Some(&c_p), "session/prompt", text_prompt(&sid_p, "delegate bg")));
    let req = p.wait_op("request", |m| m.get("sessionId").as_str() == Some(sid.as_str()));
    h.reply(Some(&p.client), req.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "allow" } }, Value::Null).unwrap();
    prompt_done.wait().unwrap();

    // Push enough newer content (> 64 KB) that a paged attach's first page cuts after the subagent_update announcement.
    h.handle_call(Some(&p.client), "session/prompt", text_prompt(&sid, "bigreply 90000")).unwrap();

    // Fresh phone attaches with paged=true and minimal page budget (64 KB).
    let p2 = Phone::new(2);
    h.add_client(&p2.client);
    let att = h.attach(Some(&p2.client), &obj! { "sessionId" => sid.as_str(), "paged" => true, "pageBytes" => 65536 }).unwrap();
    assert_eq!(att.get("subagents").as_u64(), Some(1));
    assert!(att.get("hasMore").truthy(), "expected paged cut: {}", att.to_json());
    let evs = att.get("events").items();
    let child_id = format!("child-{}", sid);
    let carried = evs.iter().find(|e| {
        e.at(&["update", "sessionUpdate"]).as_str() == Some("subagent_update")
            && e.at(&["update", "sessionId"]).as_str() == Some(child_id.as_str())
    }).expect("running subagent announcement must be carried forward into paged attach");
    assert_eq!(carried.at(&["update", "title"]).as_str(), Some("Explore the repo"));
    assert_eq!(carried.at(&["update", "description"]).as_str(), Some("Explore"));
    assert_eq!(carried.at(&["update", "state", "state"]).as_str(), Some("running"));
    assert!(evs.iter().any(|e| {
        e.at(&["update", "sessionUpdate"]).as_str() == Some("config_option_update")
            && e.at(&["update", "_meta", "leash", "subagent"]).as_str() == Some(child_id.as_str())
    }), "running subagent model config must be carried forward");

    h.stop();
}

#[test]
fn prompt_suggestions_are_ephemeral_pushed_attached_and_cleared_on_empty() {
    let h = Hub::new(HubOptions { id: "claude".into(), label: "Claude Code".into(), log: Arc::new(|_| {}), ..Default::default() });
    let p = Phone::new(1);
    h.add_client(&p.client);
    let sid = "s-suggest";
    {
        let mut st = h.lock();
        let s = h.session_mut(&mut st, sid, Some("/tmp"));
        s.loaded = true;
        s.subscribe(&p.client);
    }
    let sugg = vec![obj! { "prompt" => vec![obj! { "type" => "text", "text" => "Run the tests" }] }];
    h.on_agent_notification("session/update", obj! {
        "sessionId" => sid,
        "update" => obj! { "sessionUpdate" => "prompt_suggestions_update", "suggestions" => sugg },
    });
    let live = p.wait_op("update", |m| m.at(&["update", "sessionUpdate"]).as_str() == Some("prompt_suggestions_update"));
    assert_eq!(live.at(&["update", "suggestions"]).idx(0).get("prompt").idx(0).get("text").as_str(), Some("Run the tests"));

    let p2 = Phone::new(2);
    h.add_client(&p2.client);
    let att = h.attach(Some(&p2.client), &obj! { "sessionId" => sid }).unwrap();
    assert_eq!(att.get("promptSuggestions").idx(0).get("prompt").idx(0).get("text").as_str(), Some("Run the tests"));
    assert!(att.get("events").items().is_empty(), "suggestions must not pollute session event log");

    h.on_agent_notification("session/update", obj! {
        "sessionId" => sid,
        "update" => obj! { "sessionUpdate" => "prompt_suggestions_update", "suggestions" => Value::Array(vec![]) },
    });
    let cleared = p.wait_op("update", |m| m.at(&["update", "sessionUpdate"]).as_str() == Some("prompt_suggestions_update") && m.at(&["update", "suggestions"]).items().is_empty());
    assert!(cleared.at(&["update", "suggestions"]).items().is_empty());
    let att2 = h.attach(Some(&p2.client), &obj! { "sessionId" => sid }).unwrap();
    assert!(att2.get("promptSuggestions").is_null());
}

#[test]
fn list_title_reaches_attach_broadcasts_once_and_never_overwrites_session_info() {
    let h = hub(&[("MOCK_LIST_ONLY_TITLE", "1")]);
    let p = Phone::new(1);
    h.add_client(&p.client);

    // 1. Brand-new session whose agent sends no session_info_update, only a broken-UTF-8 truncated title in session/list.
    let sid = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => "/tmp" }).unwrap().get("sessionId").to_js_string();
    h.handle_call(None, "session/prompt", text_prompt(&sid, "broken-utf8")).unwrap();
    assert!(p.ops("session_info").is_empty(), "mock sent no session_info_update");

    let list1 = h.handle_call(None, "session/list", obj! {}).unwrap();
    let row1 = list1.get("sessions").items().iter().find(|s| s.get("sessionId").as_str() == Some(sid.as_str())).unwrap();
    let expected = "哇塞，我觉得这个功能有点太爽了，...";
    assert_eq!(row1.get("title").as_str(), Some(expected), "list response has cleaned title");
    let infos = p.ops("session_info");
    assert_eq!(infos.len(), 1, "one session_info push for the live session (none for unloaded old-1): {:?}", infos);
    assert_eq!(infos[0].get("sessionId").as_str(), Some(sid.as_str()));
    assert_eq!(infos[0].get("title").as_str(), Some(expected));

    let att1 = h.attach(None, &obj! { "sessionId" => sid.as_str() }).unwrap();
    assert_eq!(att1.get("title").as_str(), Some(expected), "bridge/attach returns the synced list title");

    // 2. Listing again with the same title does not broadcast again.
    h.handle_call(None, "session/list", obj! {}).unwrap();
    assert_eq!(p.ops("session_info").len(), 1, "unchanged list title must not re-broadcast");

    // 3. A newer list title replaces the earlier list title and broadcasts once.
    h.handle_call(None, "session/prompt", text_prompt(&sid, "upgrade-title")).unwrap();
    h.handle_call(None, "session/list", obj! {}).unwrap();
    let infos = p.ops("session_info");
    assert_eq!(infos.len(), 2);
    assert_eq!(infos[1].get("title").as_str(), Some("Upgraded Summary"));

    // 4. An authoritative session_info_update beats the list title that was already there and any truncated first message.
    h.handle_call(None, "session/prompt", text_prompt(&sid, "send-info")).unwrap();
    let infos = p.ops("session_info");
    assert_eq!(infos.len(), 3);
    assert_eq!(infos[2].get("title").as_str(), Some("Authoritative Info Title"));
    // Listing again with the same list title ("Upgraded Summary") must keep the info title and not broadcast.
    let list_same = h.handle_call(None, "session/list", obj! {}).unwrap();
    let row_same = list_same.get("sessions").items().iter().find(|s| s.get("sessionId").as_str() == Some(sid.as_str())).unwrap();
    assert_eq!(row_same.get("title").as_str(), Some("Authoritative Info Title"));
    assert_eq!(p.ops("session_info").len(), 3);
    // Even if the agent's list changes to a truncated first message, session_info_update keeps winning.
    h.handle_call(None, "session/prompt", text_prompt(&sid, "broken-utf8")).unwrap();
    let list2 = h.handle_call(None, "session/list", obj! {}).unwrap();
    let row2 = list2.get("sessions").items().iter().find(|s| s.get("sessionId").as_str() == Some(sid.as_str())).unwrap();
    assert_eq!(row2.get("title").as_str(), Some("Authoritative Info Title"), "list keeps authoritative title over truncated message");
    assert_eq!(p.ops("session_info").len(), 3, "truncated list title must not overwrite or broadcast");
    let att2 = h.attach(None, &obj! { "sessionId" => sid.as_str() }).unwrap();
    assert_eq!(att2.get("title").as_str(), Some("Authoritative Info Title"));

    // 5. A genuine rename in session/list afterwards (e.g. Claude Code /rename in a terminal) wins and pushes once.
    h.handle_call(None, "session/prompt", text_prompt(&sid, "rename-in-list: Renamed in CLI")).unwrap();
    let list3 = h.handle_call(None, "session/list", obj! {}).unwrap();
    let row3 = list3.get("sessions").items().iter().find(|s| s.get("sessionId").as_str() == Some(sid.as_str())).unwrap();
    assert_eq!(row3.get("title").as_str(), Some("Renamed in CLI"));
    let infos = p.ops("session_info");
    assert_eq!(infos.len(), 4);
    assert_eq!(infos[3].get("title").as_str(), Some("Renamed in CLI"));
    assert_eq!(h.attach(None, &obj! { "sessionId" => sid.as_str() }).unwrap().get("title").as_str(), Some("Renamed in CLI"));
    // Listing again with the same renamed title does not re-broadcast.
    h.handle_call(None, "session/list", obj! {}).unwrap();
    assert_eq!(p.ops("session_info").len(), 4);

    // 6. An unloaded historical session (old-1, no session_info_update on replay) gets its cached list title on attach.
    let old_att = h.attach(None, &obj! { "sessionId" => "old-1", "cwd" => "/tmp/proj" }).unwrap();
    assert_eq!(old_att.get("title").as_str(), Some("Old chat"));

    h.stop();
}

#[test]
fn session_info_first_beats_first_list_and_truncated_but_later_rename_wins() {
    let h = hub(&[("MOCK_LIST_ONLY_TITLE", "1")]);
    let p = Phone::new(1);
    h.add_client(&p.client);

    // 1. session_info_update arrives BEFORE session/list is ever called for this session.
    let sid = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => "/tmp" }).unwrap().get("sessionId").to_js_string();
    h.handle_call(None, "session/prompt", text_prompt(&sid, "send-info")).unwrap();
    assert_eq!(p.ops("session_info").len(), 1);
    assert_eq!(p.ops("session_info")[0].get("title").as_str(), Some("Authoritative Info Title"));

    // 2. The first list title seen afterwards (even non-truncated) is recorded as baseline, not treated as a rename.
    h.handle_call(None, "session/prompt", text_prompt(&sid, "rename-in-list: Initial disk title")).unwrap();
    let list1 = h.handle_call(None, "session/list", obj! {}).unwrap();
    let row1 = list1.get("sessions").items().iter().find(|s| s.get("sessionId").as_str() == Some(sid.as_str())).unwrap();
    assert_eq!(row1.get("title").as_str(), Some("Authoritative Info Title"));
    assert_eq!(p.ops("session_info").len(), 1, "first list title after info title must not overwrite or push");
    assert_eq!(h.attach(None, &obj! { "sessionId" => sid.as_str() }).unwrap().get("title").as_str(), Some("Authoritative Info Title"));

    // 3. A truncated first message arriving later in session/list still never replaces the AI title.
    h.handle_call(None, "session/prompt", text_prompt(&sid, "broken-utf8")).unwrap();
    let list2 = h.handle_call(None, "session/list", obj! {}).unwrap();
    let row2 = list2.get("sessions").items().iter().find(|s| s.get("sessionId").as_str() == Some(sid.as_str())).unwrap();
    assert_eq!(row2.get("title").as_str(), Some("Authoritative Info Title"));
    assert_eq!(p.ops("session_info").len(), 1);

    // 4. A real non-truncated list change afterwards (/rename) wins and broadcasts once.
    h.handle_call(None, "session/prompt", text_prompt(&sid, "rename-in-list: Renamed Elsewhere")).unwrap();
    let list3 = h.handle_call(None, "session/list", obj! {}).unwrap();
    let row3 = list3.get("sessions").items().iter().find(|s| s.get("sessionId").as_str() == Some(sid.as_str())).unwrap();
    assert_eq!(row3.get("title").as_str(), Some("Renamed Elsewhere"));
    assert_eq!(p.ops("session_info").len(), 2);
    assert_eq!(p.ops("session_info")[1].get("title").as_str(), Some("Renamed Elsewhere"));
    assert_eq!(h.attach(None, &obj! { "sessionId" => sid.as_str() }).unwrap().get("title").as_str(), Some("Renamed Elsewhere"));

    h.stop();
}

#[test]
fn workspace_permission_mode_rules_match_the_harnesses() {
    use super::inbound::{permission_mode_rule, PermissionModeRule::{Allow, Ask, Deny}};
    // Antigravity auto, Claude auto / bypassPermissions, Codex auto / workspace-write / Auto review / full access
    for m in ["auto", "Auto", "full-auto", "fullAuto", "bypassPermissions", "bypass", "yolo", "full-access", "fullAccess", "workspace-write", "agent", "agent-full-access", "agent-fullAccess", "auto-review"] {
        assert_eq!(permission_mode_rule(Some(m), "edit"), Allow, "{}", m);
        assert_eq!(permission_mode_rule(Some(m), "execute"), Allow, "{}", m);
    }
    // accept-edits (Antigravity accept-edits, Claude acceptEdits): edits pass, shell commands still ask
    for m in ["acceptEdits", "accept-edits", "ACCEPT_EDITS", "auto-edit"] {
        assert_eq!(permission_mode_rule(Some(m), "edit"), Allow, "{}", m);
        assert_eq!(permission_mode_rule(Some(m), "execute"), Ask, "{}", m);
    }
    // default / read-only / unknown: always ask
    for m in ["default", "read-only", "readOnly", "unknown-mode", ""] {
        assert_eq!(permission_mode_rule(Some(m), "edit"), Ask, "{}", m);
        assert_eq!(permission_mode_rule(Some(m), "execute"), Ask, "{}", m);
    }
    // plan runs nothing; dontAsk refuses instead of prompting
    for m in ["plan", "Plan", "dontAsk", "don't ask", "dont-ask"] {
        assert_eq!(permission_mode_rule(Some(m), "edit"), Deny, "{}", m);
        assert_eq!(permission_mode_rule(Some(m), "execute"), Deny, "{}", m);
    }
    assert_eq!(permission_mode_rule(None, "edit"), Ask);
    assert_eq!(permission_mode_rule(None, "execute"), Ask);
}

#[test]
fn workspace_tool_permission_uses_the_native_card_with_mode_turbo_and_allow_always() {
    let h = hub(&[("MOCK_MODES", "1")]);
    let p = Phone::new(1);
    h.add_client(&p.client);
    let r = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => "/tmp" }).unwrap();
    let sid = r.get("sessionId").to_js_string();
    assert_eq!(r.get("modes").get("currentModeId").as_str(), Some("default"));
    let call = |kind: &str, title: &str| obj! {
        "toolCallId" => "workspace-1",
        "name" => if kind == "execute" { "Bash" } else { "Write" },
        "title" => title, "kind" => kind, "status" => "pending",
        "rawInput" => obj! { "path" => "notes.txt" },
    };
    let mut seen = p.ops("request").len();

    // default mode: the phone sees the same native permission card and its options
    let h2 = h.clone(); let s2 = sid.clone();
    let ask = rt::background("perm", move || h2.request_tool_permission(&s2, "workspace:Write", call("edit", "Write notes.txt"), &Cancel::new()));
    let req = wait_new_request(&p, &mut seen);
    assert_eq!(req.get("method").as_str(), Some("session/request_permission"));
    assert_eq!(req.get("sessionId").as_str(), Some(sid.as_str()));
    assert_eq!(req.at(&["params", "sessionId"]).as_str(), Some(sid.as_str()));
    assert_eq!(req.at(&["params", "toolCall", "title"]).as_str(), Some("Write notes.txt"));
    assert_eq!(req.at(&["params", "toolCall", "kind"]).as_str(), Some("edit"));
    assert_eq!(req.at(&["params", "toolCall", "rawInput", "path"]).as_str(), Some("notes.txt"));
    assert!(req.at(&["params", "toolCall"]).at(&["_meta", "leash", "tool"]).is_object(), "the native tool notes are attached");
    let kinds: Vec<String> = req.at(&["params", "options"]).items().iter().map(|o| o.get("kind").to_js_string()).collect();
    assert_eq!(kinds, ["allow_once", "allow_always", "reject_once"]);
    // allow_once: allowed once, and the next call asks again
    h.reply(Some(&p.client), req.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "allow_once" } }, Value::Null).unwrap();
    assert_eq!(ask.wait().unwrap(), PermissionDecision::Allow);
    assert!(p.ops("resolved").iter().any(|m| m.get("key") == req.get("key") && m.get("reason").as_str() == Some("answered")));
    let h2 = h.clone(); let s2 = sid.clone();
    let ask = rt::background("perm", move || h2.request_tool_permission(&s2, "workspace:Write", call("edit", "Write notes.txt"), &Cancel::new()));
    let req2 = wait_new_request(&p, &mut seen);
    assert_ne!(req2.get("key"), req.get("key"));
    // deny: a Deny decision, never an Allow
    h.reply(Some(&p.client), req2.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "reject_once" } }, Value::Null).unwrap();
    assert!(matches!(ask.wait().unwrap(), PermissionDecision::Deny(_)));
    // allow_always: remembered for this conversation and this tool only
    let h2 = h.clone(); let s2 = sid.clone();
    let ask = rt::background("perm", move || h2.request_tool_permission(&s2, "workspace:Write", call("edit", "Write notes.txt"), &Cancel::new()));
    let req3 = wait_new_request(&p, &mut seen);
    h.reply(Some(&p.client), req3.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "allow_always" } }, Value::Null).unwrap();
    assert_eq!(ask.wait().unwrap(), PermissionDecision::AllowAlways);
    assert_eq!(h.request_tool_permission(&sid, "workspace:Write", call("edit", "Write notes.txt"), &Cancel::new()), Ok(PermissionDecision::Allow));
    assert_eq!(p.ops("request").len(), seen, "an allow_always tool runs without another card");
    // another tool still asks
    let h2 = h.clone(); let s2 = sid.clone();
    let ask = rt::background("perm", move || h2.request_tool_permission(&s2, "workspace:Bash", call("execute", "Run echo hi"), &Cancel::new()));
    let req4 = wait_new_request(&p, &mut seen);
    assert_eq!(req4.at(&["params", "toolCall", "kind"]).as_str(), Some("execute"));
    h.reply(Some(&p.client), req4.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "reject_once" } }, Value::Null).unwrap();
    assert!(matches!(ask.wait().unwrap(), PermissionDecision::Deny(_)));
    // isolated from another conversation
    let r2 = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => "/tmp" }).unwrap();
    let sid2 = r2.get("sessionId").to_js_string();
    assert_ne!(sid, sid2);
    let h2 = h.clone(); let s3 = sid2.clone();
    let ask = rt::background("perm", move || h2.request_tool_permission(&s3, "workspace:Write", call("edit", "Write notes.txt"), &Cancel::new()));
    let req5 = wait_new_request(&p, &mut seen);
    assert_eq!(req5.get("sessionId").as_str(), Some(sid2.as_str()));
    h.reply(Some(&p.client), req5.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "reject_once" } }, Value::Null).unwrap();
    assert!(matches!(ask.wait().unwrap(), PermissionDecision::Deny(_)));
    // unknown conversation fails closed
    assert!(h.request_tool_permission("no-such-session", "workspace:Write", call("edit", "Write x"), &Cancel::new()).is_err());

    // accept-edits (agy): edits run quietly, shell commands still ask
    h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid2.as_str(), "modeId" => "accept-edits" }).unwrap();
    assert_eq!(h.request_tool_permission(&sid2, "workspace:Edit", call("edit", "Edit notes.txt"), &Cancel::new()), Ok(PermissionDecision::Allow));
    let h2 = h.clone(); let s3 = sid2.clone();
    let ask = rt::background("perm", move || h2.request_tool_permission(&s3, "workspace:Bash", call("execute", "Run echo hi"), &Cancel::new()));
    let req6 = wait_new_request(&p, &mut seen);
    assert_eq!(req6.at(&["params", "toolCall", "kind"]).as_str(), Some("execute"));
    h.reply(Some(&p.client), req6.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "reject_once" } }, Value::Null).unwrap();
    assert!(matches!(ask.wait().unwrap(), PermissionDecision::Deny(_)));

    // auto mode: edits and commands run with no card
    h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid2.as_str(), "modeId" => "auto" }).unwrap();
    assert_eq!(h.request_tool_permission(&sid2, "workspace:Bash", call("execute", "Run echo hi"), &Cancel::new()), Ok(PermissionDecision::Allow));
    assert_eq!(h.request_tool_permission(&sid2, "workspace:Write", call("edit", "Write x"), &Cancel::new()), Ok(PermissionDecision::Allow));
    assert_eq!(p.ops("request").len(), seen);

    // plan mode: refused without asking
    h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid2.as_str(), "modeId" => "plan" }).unwrap();
    assert!(matches!(h.request_tool_permission(&sid2, "workspace:Write", call("edit", "Write x"), &Cancel::new()), Ok(PermissionDecision::Deny(_))));
    assert_eq!(p.ops("request").len(), seen);
    h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid2.as_str(), "modeId" => "default" }).unwrap();

    // Turbo (auto-approve) allows anything without a card
    h.handle_call(None, "bridge/setAutoApprove", obj! { "sessionId" => sid2.as_str(), "enabled" => true }).unwrap();
    assert_eq!(h.request_tool_permission(&sid2, "workspace:Bash", call("execute", "Run echo hi"), &Cancel::new()), Ok(PermissionDecision::Allow));
    assert_eq!(p.ops("request").len(), seen);
    h.stop();
}

#[test]
fn workspace_tool_permission_fails_closed_on_cancel_and_agent_exit() {
    let h = hub(&[("MOCK_MODES", "1")]);
    let p = Phone::new(1);
    h.add_client(&p.client);
    let sid = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => "/tmp" }).unwrap().get("sessionId").to_js_string();
    let tc = || obj! { "toolCallId" => "workspace-1", "name" => "Bash", "title" => "Run echo hi", "kind" => "execute", "status" => "pending", "rawInput" => obj! { "command" => "echo hi" } };
    let mut seen = p.ops("request").len();

    // 1) the turn's Stop (session/cancel) withdraws the card and the waiting call fails closed
    let (tx, rx) = std::sync::mpsc::channel();
    let h2 = h.clone(); let s2 = sid.clone();
    rt::spawn("perm", move || { tx.send(h2.request_tool_permission(&s2, "workspace:Bash", tc(), &Cancel::new())).expect("receiver"); });
    let req = wait_new_request(&p, &mut seen);
    h.handle_call(None, "session/cancel", obj! { "sessionId" => sid.as_str() }).unwrap();
    let outcome = rx.recv_timeout(std::time::Duration::from_secs(5)).expect("cancel wakes the waiting call");
    assert!(outcome.is_err(), "a cancelled approval must fail closed: {:?}", outcome);
    assert!(p.ops("resolved").iter().any(|m| m.get("key") == req.get("key") && m.get("reason").as_str() == Some("cancelled")));
    eventually(|| h.pending_items().is_empty(), "the cancelled card to be withdrawn");

    // 2) the tool call's own Cancel (agent stopped / relay went away) withdraws the card
    let cancel = Cancel::new();
    let (tx, rx) = std::sync::mpsc::channel();
    let h2 = h.clone(); let s2 = sid.clone(); let c2 = cancel.clone();
    rt::spawn("perm", move || { tx.send(h2.request_tool_permission(&s2, "workspace:Bash", tc(), &c2)).expect("receiver"); });
    let req = wait_new_request(&p, &mut seen);
    cancel.cancel();
    let outcome = rx.recv_timeout(std::time::Duration::from_secs(5)).expect("Cancel wakes the waiting call");
    assert!(outcome.is_err(), "{:?}", outcome);
    eventually(|| h.pending_items().is_empty(), "the cancelled card to be withdrawn");
    assert!(p.ops("resolved").iter().any(|m| m.get("key") == req.get("key") && m.get("reason").as_str() == Some("cancelled")));

    // 3) the agent exiting resolves the waiting call as cancelled
    let (tx, rx) = std::sync::mpsc::channel();
    let h2 = h.clone(); let s2 = sid.clone();
    rt::spawn("perm", move || { tx.send(h2.request_tool_permission(&s2, "workspace:Bash", tc(), &Cancel::new())).expect("receiver"); });
    wait_new_request(&p, &mut seen);
    h.stop();
    let outcome = rx.recv_timeout(std::time::Duration::from_secs(10)).expect("agent exit wakes the waiting call");
    assert!(outcome.is_err(), "an approval waiting when the agent exits must fail closed: {:?}", outcome);
}

#[test]
fn plan_mode_denies_even_after_allow_always_and_turbo() {
    let h = hub(&[("MOCK_MODES", "1")]);
    let p = Phone::new(1);
    h.add_client(&p.client);
    let sid = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => "/tmp" }).unwrap().get("sessionId").to_js_string();
    let call = |kind: &str, title: &str| obj! {
        "toolCallId" => "workspace-plan", "name" => if kind == "execute" { "Bash" } else { "Write" },
        "title" => title, "kind" => kind, "status" => "pending", "rawInput" => obj! {}
    };
    let mut seen = p.ops("request").len();
    // Grant allow_always for Write and turn on Turbo in default mode.
    let h2 = h.clone(); let s2 = sid.clone();
    let ask = rt::background("perm", move || h2.request_tool_permission(&s2, "workspace:Write", call("edit", "Write a.txt"), &Cancel::new()));
    let req = wait_new_request(&p, &mut seen);
    h.reply(Some(&p.client), req.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "allow_always" } }, Value::Null).unwrap();
    assert_eq!(ask.wait(), Ok(PermissionDecision::AllowAlways));
    h.handle_call(None, "bridge/setAutoApprove", obj! { "sessionId" => sid.as_str(), "enabled" => true }).unwrap();

    // Switching to Plan mode must still refuse both Write (despite allow_always) and Bash (despite Turbo).
    h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "plan" }).unwrap();
    assert!(matches!(h.request_tool_permission(&sid, "workspace:Write", call("edit", "Write b.txt"), &Cancel::new()), Ok(PermissionDecision::Deny(_))));
    assert!(matches!(h.request_tool_permission(&sid, "workspace:Bash", call("execute", "Run ls"), &Cancel::new()), Ok(PermissionDecision::Deny(_))));
    assert_eq!(p.ops("request").len(), seen, "Plan mode refuses without raising a card");
    h.stop();
}

#[test]
fn workspace_session_meta_only_applies_when_workspace_extension_attached() {
    use crate::protocol::{SessionWorkspaceRef, WorkspaceAnnounceFrame, WorkspaceMcpServerInfo, WorkspaceMcpToolSummary, WorkspacePeerPlatform};
    use crate::workspace::WorkspacePeers;

    let peers = WorkspacePeers::new(None);
    let peer_client = Phone::new(77);
    peers.announce(&peer_client.client, WorkspaceAnnounceFrame {
        peer_id: "win-pc".into(), name: "WinPC".into(), platform: WorkspacePeerPlatform::Windows,
        home: r"C:\Users\me".into(), enabled: true, roots: vec![], skills: vec![], abilities: Some(vec![crate::protocol::WorkspaceAbility::Tools]),
        mcp_servers: vec![WorkspaceMcpServerInfo {
            id: "db".into(), name: "DB".into(), transport: "stdio".into(),
            tool_count: 3, error: None,
            tools: Some(vec![
                WorkspaceMcpToolSummary { name: "query".into(), description: None, read_only: Some(true) },
                WorkspaceMcpToolSummary { name: "drop_table".into(), description: None, read_only: Some(false) },
                WorkspaceMcpToolSummary { name: "exec".into(), description: None, read_only: None },
                WorkspaceMcpToolSummary { name: "wild*".into(), description: None, read_only: Some(true) },
            ]),
        }],
    });
    let ws_ref = SessionWorkspaceRef {
        peer_id: "win-pc".into(), peer_name: Some("WinPC".into()),
        root: r"D:\Proj".into(), mcp_servers: None, skills: None,
    };

    let base = obj! { "claudeCode" => obj! { "options" => obj! { "settings" => obj! { "env" => obj! { "KEEP" => "1" } } } } };
    let ws_meta = crate::workspace::agentcfg::claude_session_meta_with_workspace(Some(&base));
    let h = Hub::new(HubOptions {
        id: "claude".into(), label: "Claude Code".into(),
        session_meta: Some(base.clone()),
        workspace_session_meta: Some(ws_meta),
        workspace_peers: Some(peers),
        ..Default::default()
    });
    // Without workspace attached (e.g. Docker adapter lacking mcpCapabilities.acp), disallowedTools must NOT be sent.
    let without = h.with_session_meta_for(obj! { "cwd" => "/tmp" }, &obj! { "names" => arr!["team"] }, None);
    assert_eq!(without.at(&["_meta", "claudeCode", "options", "settings", "env", "KEEP"]).as_str(), Some("1"));
    assert!(without.at(&["_meta", "claudeCode", "options", "disallowedTools"]).is_null(), "disallowedTools must not leak when workspace did not attach: {}", without.to_json());

    // With workspace + local_mcp attached, disallowedTools is on claudeCode.options (including PowerShell/Monitor),
    // workspace allow-list includes ReadSkill (PR6 R3), local_mcp allows ONLY read-only tools by exact name (never
    // a wildcard mcp__local_mcp__* and never mutating/unmarked tools — R1).
    let ws_srv = crate::workspace::WORKSPACE_SERVER;
    let lm_srv = crate::workspace::LOCAL_MCP_SERVER;
    let with = h.with_session_meta_for(
        obj! { "cwd" => "/tmp" },
        &obj! { "names" => arr![ws_srv, lm_srv] },
        Some(&ws_ref),
    );
    assert_eq!(with.at(&["_meta", "claudeCode", "options", "settings", "env", "KEEP"]).as_str(), Some("1"));
    assert!(with.at(&["_meta", "claudeCode", "options", "settings", "disallowedTools"]).is_null());
    let disallowed = with.at(&["_meta", "claudeCode", "options", "disallowedTools"]).items();
    assert_eq!(with.at(&["_meta", "claudeCode", "options", "toolAliases", "Edit"]).as_str(), Some(format!("mcp__{}__Edit", ws_srv).as_str()));
    assert!(without.at(&["_meta", "claudeCode", "options", "toolAliases"]).is_null(), "a conversation of the bridge's own folders keeps its tools");
    for t in ["Bash", "Read", "Write", "Edit", "PowerShell", "Monitor"] {
        assert!(disallowed.iter().any(|v| v.as_str() == Some(t)), "missing {} in {:?}", t, disallowed);
    }
    let allow: Vec<&str> = with.at(&["_meta", "claudeCode", "options", "settings", "permissions", "allow"])
        .items().iter().filter_map(|v| v.as_str()).collect();
    let expected_allow = [
        format!("mcp__{}__Read", ws_srv),
        format!("mcp__{}__Glob", ws_srv),
        format!("mcp__{}__Grep", ws_srv),
        format!("mcp__{}__ReadSkill", ws_srv),
        format!("mcp__{}__db__query", lm_srv),
    ];
    for r in &expected_allow {
        assert!(allow.contains(&r.as_str()), "missing {} in {:?}", r, allow);
    }
    let forbidden = [
        format!("mcp__{}__*", ws_srv),
        "mcp__workspace__*".to_string(),
        format!("mcp__{}__*", lm_srv),
        format!("mcp__{}__db__drop_table", lm_srv),
        format!("mcp__{}__db__exec", lm_srv),
        format!("mcp__{}__db__wild*", lm_srv),
    ];
    for f in &forbidden {
        assert!(!allow.contains(&f.as_str()), "forbidden rule {} in {:?}", f, allow);
    }
}

#[test]
fn bridge_gated_workspace_and_local_mcp_permissions_across_modes() {
    use crate::ext::{ExtensionHost, HostOptions};
    use crate::protocol::{SessionWorkspaceRef, WorkspaceAnnounceFrame, WorkspaceMcpServerInfo, WorkspaceMcpToolSummary, WorkspacePeerPlatform};
    use crate::workspace::{LocalMcpExtension, WorkspaceExtension, WorkspacePeers};

    let tmp = std::env::temp_dir().join(format!("leash-hub-perm-{}", crate::crypto::random_hex(4)));
    std::fs::create_dir_all(&tmp).unwrap();
    let home = tmp.to_string_lossy().into_owned();
    let peers = WorkspacePeers::new(Some(&home));
    let peer_client = Phone::new(88);
    peers.announce(&peer_client.client, WorkspaceAnnounceFrame {
        peer_id: "win-1".into(), name: "WinPC".into(), platform: WorkspacePeerPlatform::Windows,
        home: r"C:\Users\me".into(), enabled: true, roots: vec![], skills: vec![], abilities: Some(vec![crate::protocol::WorkspaceAbility::Tools]),
        mcp_servers: vec![WorkspaceMcpServerInfo {
            id: "db".into(), name: "DB".into(), transport: "stdio".into(), tool_count: 2, error: None,
            tools: Some(vec![
                WorkspaceMcpToolSummary { name: "query".into(), description: None, read_only: Some(true) },
                WorkspaceMcpToolSummary { name: "write".into(), description: None, read_only: Some(false) },
            ]),
        }],
    });
    let host = ExtensionHost::new(HostOptions {
        extensions: vec![
            Arc::new(WorkspaceExtension::with_peers(None, None, peers.clone())),
            Arc::new(LocalMcpExtension::new(peers.clone())),
        ],
        state_dir: None, version: "test".into(), log: Arc::new(|_| {}),
        relay_command: vec![node(), format!("{}/tests/fixtures/mcp-relay.mjs", env!("CARGO_MANIFEST_DIR"))],
    });
    let mut env = platform::process_env();
    env.insert("MOCK_MODES".into(), "1".into());
    let h = Hub::new(HubOptions {
        id: "claude".into(), label: "Claude Code".into(),
        agent_command: node(), agent_args: vec![format!("{}/tests/fixtures/mock-agent.mjs", env!("CARGO_MANIFEST_DIR"))],
        agent_env: env, log: Arc::new(|_| {}), home: home.clone(),
        locks: Locks::Off, idle_close_ms: 0,
        extensions: Some(host as Arc<dyn ExtensionsApi>),
        workspace_peers: Some(peers.clone()), ..Default::default()
    });
    h.start_agent();
    assert_eq!(h.agent_state(), "ready");
    let p = Phone::new(1);
    h.add_client(&p.client);
    let ws_ref = SessionWorkspaceRef {
        peer_id: "win-1".into(), peer_name: Some("WinPC".into()),
        root: r"D:\Proj".into(), mcp_servers: None, skills: None,
    };
    let sid = h.handle_call(Some(&p.client), "session/new", obj! {
        "cwd" => r"D:\Proj",
        "workspace" => protocol::to_value(&ws_ref),
    }).unwrap().get("sessionId").to_js_string();
    let mut seen = p.ops("request").len();

    let harness_req = |rpc_id: u64, server: &str, tool_name: &str| {
        h.on_agent_request(Value::from(rpc_id), "session/request_permission", obj! {
            "sessionId" => sid.as_str(),
            "toolCall" => obj! {
                "toolCallId" => format!("claude-{}", rpc_id),
                "name" => tool_name,
                "kind" => "execute",
                "_meta" => obj! { "claudeCode" => obj! { "toolName" => tool_name, "mcpServer" => obj! { "name" => server, "source" => "dynamic" } } },
            },
            "options" => arr![
                obj! { "optionId" => "allow", "name" => "Allow", "kind" => "allow_once" },
                obj! { "optionId" => "always", "name" => "Always", "kind" => "allow_always" },
                obj! { "optionId" => "deny", "name" => "Deny", "kind" => "reject_once" },
            ],
        });
    };

    let ws_srv = crate::workspace::WORKSPACE_SERVER;
    let lm_srv = crate::workspace::LOCAL_MCP_SERVER;
    let ws_bash_mcp = format!("mcp__{}__Bash", ws_srv);
    let ws_write_mcp = format!("mcp__{}__Write", ws_srv);
    let ws_bash_key = format!("{}:Bash", ws_srv);
    let ws_write_key = format!("{}:Write", ws_srv);
    let lm_write_mcp = format!("mcp__{}__db__write", lm_srv);
    let lm_write_key = format!("{}:db__write", lm_srv);

    // Exercise both servers: `leash_workspace` (Bash) and `local_mcp` (db__write).
    for (srv, mcp_name, tool_key, base_id) in [
        (ws_srv, ws_bash_mcp.as_str(), ws_bash_key.as_str(), 100u64),
        (lm_srv, lm_write_mcp.as_str(), lm_write_key.as_str(), 200u64),
    ] {
        h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "default" }).unwrap();
        let make_tc = |tag: &str| obj! {
            "toolCallId" => format!("{}-{}", srv, tag), "name" => tag,
            "title" => format!("Run {}", tag), "kind" => "execute", "status" => "pending",
            "rawInput" => obj! { "command" => tag },
        };

        // 1) Default mode: harness asks -> answered silently (no card) -> bridge gate raises 1 card with real args.
        harness_req(base_id + 1, srv, mcp_name);
        assert_eq!(p.ops("request").len(), seen, "{}: harness ask in default mode must defer to bridge gate", srv);
        let h2 = h.clone(); let s2 = sid.clone(); let tk = tool_key.to_string(); let tc1 = make_tc("cmd-1");
        let ask1 = rt::background("perm1", move || h2.request_tool_permission(&s2, &tk, tc1, &Cancel::new()));
        let req1 = wait_new_request(&p, &mut seen);
        assert_eq!(req1.at(&["params", "toolCall", "rawInput", "command"]).as_str(), Some("cmd-1"));
        h.reply(Some(&p.client), req1.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "allow_once" } }, Value::Null).unwrap();
        assert_eq!(ask1.wait().unwrap(), PermissionDecision::Allow);

        // 2) Two parallel calls of the same tool in default mode: each gets its own card; approve A, deny B.
        harness_req(base_id + 2, srv, mcp_name);
        harness_req(base_id + 3, srv, mcp_name);
        assert_eq!(p.ops("request").len(), seen);
        let (h_a, s_a, tk_a, tc_a) = (h.clone(), sid.clone(), tool_key.to_string(), make_tc("parallel-A"));
        let (h_b, s_b, tk_b, tc_b) = (h.clone(), sid.clone(), tool_key.to_string(), make_tc("parallel-B"));
        let ask_a = rt::background("pa", move || h_a.request_tool_permission(&s_a, &tk_a, tc_a, &Cancel::new()));
        let ask_b = rt::background("pb", move || h_b.request_tool_permission(&s_b, &tk_b, tc_b, &Cancel::new()));
        let r_first = wait_new_request(&p, &mut seen);
        let r_second = wait_new_request(&p, &mut seen);
        for req in [r_first, r_second] {
            let cmd = req.at(&["params", "toolCall", "rawInput", "command"]).str_or_empty();
            let opt = if cmd == "parallel-A" { "allow_once" } else { "reject_once" };
            h.reply(Some(&p.client), req.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => opt } }, Value::Null).unwrap();
        }
        assert_eq!(ask_a.wait().unwrap(), PermissionDecision::Allow);
        assert!(matches!(ask_b.wait().unwrap(), PermissionDecision::Deny(_)));

        // 3) Call Claude never asked about in default mode (e.g. bypass subagent): bridge gate STILL asks 1 card.
        let (h2, s2, tk, tc_sub) = (h.clone(), sid.clone(), tool_key.to_string(), make_tc("subagent-unasked"));
        let ask_sub = rt::background("sub", move || h2.request_tool_permission(&s2, &tk, tc_sub, &Cancel::new()));
        let req_sub = wait_new_request(&p, &mut seen);
        assert_eq!(req_sub.at(&["params", "toolCall", "rawInput", "command"]).as_str(), Some("subagent-unasked"));
        h.reply(Some(&p.client), req_sub.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "reject_once" } }, Value::Null).unwrap();
        assert!(matches!(ask_sub.wait().unwrap(), PermissionDecision::Deny(_)));

        // 4) Mode changed between harness ask (default) and MCP call (plan / dontAsk): gate MUST refuse.
        for target_mode in ["plan", "dontAsk"] {
            h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "default" }).unwrap();
            harness_req(base_id + 4, srv, mcp_name);
            assert_eq!(p.ops("request").len(), seen);
            h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => target_mode }).unwrap();
            assert!(matches!(h.request_tool_permission(&sid, tool_key, make_tc("after-switch"), &Cancel::new()), Ok(PermissionDecision::Deny(_))),
                "{}: switching to {} after harness ask must refuse", srv, target_mode);
            // Also when harness asks directly in plan / dontAsk: refused without showing any card.
            harness_req(base_id + 5, srv, mcp_name);
            assert_eq!(p.ops("request").len(), seen, "{}: {} must not raise a card", srv, target_mode);
        }

        // 5) Auto mode: when Claude's classifier approves (no harness ask), gate allows with 0 cards;
        //    when Claude's classifier escalates (harness ask), Claude's own card is shown (1 card, no 2nd at gate).
        h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "auto" }).unwrap();
        assert_eq!(h.request_tool_permission(&sid, tool_key, make_tc("auto-ok"), &Cancel::new()), Ok(PermissionDecision::Allow));
        assert_eq!(p.ops("request").len(), seen);
        harness_req(base_id + 6, srv, mcp_name);
        let req_auto = wait_new_request(&p, &mut seen);
        h.reply(Some(&p.client), req_auto.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "allow" } }, Value::Null).unwrap();
        assert_eq!(h.request_tool_permission(&sid, tool_key, make_tc("auto-escalated"), &Cancel::new()), Ok(PermissionDecision::Allow));
        assert_eq!(p.ops("request").len(), seen, "{}: Auto mode escalation must show 1 card, not 2", srv);

        // 5b) acceptEdits: edit (Write) allows at gate & shows Claude card when Claude asks; execute defers to bridge gate.
        h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "acceptEdits" }).unwrap();
        if srv == ws_srv {
            let write_tc = obj! { "toolCallId" => "ws-ae-w", "name" => "Write", "title" => "Write x.txt", "kind" => "edit", "status" => "pending", "rawInput" => obj! {} };
            assert_eq!(h.request_tool_permission(&sid, &ws_write_key, write_tc, &Cancel::new()), Ok(PermissionDecision::Allow));
            assert_eq!(p.ops("request").len(), seen);
            harness_req(base_id + 16, ws_srv, &ws_write_mcp);
            let req_ae = wait_new_request(&p, &mut seen);
            h.reply(Some(&p.client), req_ae.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "allow" } }, Value::Null).unwrap();
        }
        harness_req(base_id + 17, srv, mcp_name);
        assert_eq!(p.ops("request").len(), seen, "{}: execute in acceptEdits must defer to bridge gate", srv);
        let (h2, s2, tk, tc_ae) = (h.clone(), sid.clone(), tool_key.to_string(), make_tc("accept-edits-exec"));
        let ask_ae = rt::background("ae-exec", move || h2.request_tool_permission(&s2, &tk, tc_ae, &Cancel::new()));
        let req_ae_exec = wait_new_request(&p, &mut seen);
        h.reply(Some(&p.client), req_ae_exec.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "allow_once" } }, Value::Null).unwrap();
        assert_eq!(ask_ae.wait().unwrap(), PermissionDecision::Allow);

        // 6) bypassPermissions and Turbo allow as today (0 cards), but plan/dontAsk still beat Turbo.
        h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "bypassPermissions" }).unwrap();
        assert_eq!(h.request_tool_permission(&sid, tool_key, make_tc("bypass"), &Cancel::new()), Ok(PermissionDecision::Allow));
        assert_eq!(p.ops("request").len(), seen);

        h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "default" }).unwrap();
        h.handle_call(None, "bridge/setAutoApprove", obj! { "sessionId" => sid.as_str(), "enabled" => true }).unwrap();
        assert_eq!(h.request_tool_permission(&sid, tool_key, make_tc("turbo"), &Cancel::new()), Ok(PermissionDecision::Allow));
        assert_eq!(p.ops("request").len(), seen);
        h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "dontAsk" }).unwrap();
        assert!(matches!(h.request_tool_permission(&sid, tool_key, make_tc("turbo-dontask"), &Cancel::new()), Ok(PermissionDecision::Deny(_))));
        h.handle_call(None, "bridge/setAutoApprove", obj! { "sessionId" => sid.as_str(), "enabled" => false }).unwrap();

        // 7) "Always allow in this conversation" keeps working in default mode, and is still beaten by plan/dontAsk.
        h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "default" }).unwrap();
        let (h2, s2, tk, tc_aa) = (h.clone(), sid.clone(), tool_key.to_string(), make_tc("always-1"));
        let ask_aa = rt::background("aa", move || h2.request_tool_permission(&s2, &tk, tc_aa, &Cancel::new()));
        let req_aa = wait_new_request(&p, &mut seen);
        h.reply(Some(&p.client), req_aa.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "allow_always" } }, Value::Null).unwrap();
        assert_eq!(ask_aa.wait().unwrap(), PermissionDecision::AllowAlways);
        // Subsequent calls in default mode (with or without harness ask) run with 0 cards.
        harness_req(base_id + 7, srv, mcp_name);
        assert_eq!(h.request_tool_permission(&sid, tool_key, make_tc("always-2"), &Cancel::new()), Ok(PermissionDecision::Allow));
        assert_eq!(p.ops("request").len(), seen);
        // Switching to plan or dontAsk still refuses despite allow_always.
        for target_mode in ["plan", "dontAsk"] {
            h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => target_mode }).unwrap();
            assert!(matches!(h.request_tool_permission(&sid, tool_key, make_tc("always-blocked"), &Cancel::new()), Ok(PermissionDecision::Deny(_))));
        }
    }

    // 8) T2: non-"dynamic" mcpServer.source (e.g. a user's own config server sharing the name) must NOT be answered silently.
    h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "default" }).unwrap();
    h.on_agent_request(Value::from(301u64), "session/request_permission", obj! {
        "sessionId" => sid.as_str(),
        "toolCall" => obj! {
            "toolCallId" => "user-srv-1",
            "name" => lm_write_mcp.as_str(),
            "kind" => "execute",
            "_meta" => obj! { "claudeCode" => obj! { "toolName" => lm_write_mcp.as_str(), "mcpServer" => obj! { "name" => lm_srv, "source" => "user" } } },
        },
        "options" => arr![
            obj! { "optionId" => "allow", "name" => "Allow", "kind" => "allow_once" },
            obj! { "optionId" => "deny", "name" => "Deny", "kind" => "reject_once" },
        ],
    });
    let req_user_src = wait_new_request(&p, &mut seen);
    h.reply(Some(&p.client), req_user_src.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "deny" } }, Value::Null).unwrap();

    // 9) T3: without mcpServer metadata, unknown tool names matching a prefix (e.g. a user server `leash_workspace_x`)
    // must NOT be answered silently, while known workspace tool names still defer to the bridge gate.
    let spoof_ws = format!("mcp_{}_x_evil", ws_srv);
    h.on_agent_request(Value::from(302u64), "session/request_permission", obj! {
        "sessionId" => sid.as_str(),
        "toolCall" => obj! { "toolCallId" => "spoof-1", "name" => spoof_ws.as_str(), "kind" => "execute" },
        "options" => arr![
            obj! { "optionId" => "allow", "name" => "Allow", "kind" => "allow_once" },
            obj! { "optionId" => "deny", "name" => "Deny", "kind" => "reject_once" },
        ],
    });
    let req_spoof = wait_new_request(&p, &mut seen);
    h.reply(Some(&p.client), req_spoof.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "deny" } }, Value::Null).unwrap();

    let known_unattributed = format!("mcp_{}_Bash", ws_srv);
    h.on_agent_request(Value::from(303u64), "session/request_permission", obj! {
        "sessionId" => sid.as_str(),
        "toolCall" => obj! { "toolCallId" => "known-unattr", "name" => known_unattributed.as_str(), "kind" => "execute" },
        "options" => arr![
            obj! { "optionId" => "allow", "name" => "Allow", "kind" => "allow_once" },
            obj! { "optionId" => "deny", "name" => "Deny", "kind" => "reject_once" },
        ],
    });
    assert_eq!(p.ops("request").len(), seen, "known unattributed workspace tool in default mode defers to bridge gate");

    // 10) the cards: a call the harness reports under the MCP name is drawn as the ordinary tool, and so is the approval
    // that Claude's own classifier asks for in Auto mode. "Always allow" there still counts for the bridge's gate.
    h.on_agent_notification("session/update", obj! { "sessionId" => sid.as_str(), "update" => obj! {
        "sessionUpdate" => "tool_call", "toolCallId" => "card-1", "name" => ws_write_mcp.as_str(), "title" => "leash_workspace: Write", "kind" => "other",
        "status" => "pending", "rawInput" => obj! { "file_path" => "a.txt", "content" => "x" },
    } });
    let shown = p.wait_op("update", |m| m.at(&["update", "toolCallId"]).as_str() == Some("card-1"));
    assert_eq!((shown.at(&["update", "name"]).as_str(), shown.at(&["update", "title"]).as_str()), (Some("Write"), Some("Write a.txt (the whole file)")));
    assert_eq!(shown.at(&["update", "content"]).idx(0).get("type").as_str(), Some("diff"));

    h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "auto" }).unwrap();
    harness_req(401, ws_srv, &ws_write_mcp);
    let card = wait_new_request(&p, &mut seen);
    assert_eq!(card.at(&["params", "toolCall", "name"]).as_str(), Some("Write"));
    h.reply(Some(&p.client), card.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "always" } }, Value::Null).unwrap();
    h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "default" }).unwrap();
    let tc = obj! { "toolCallId" => "after-always", "name" => "Write", "title" => "Write b.txt", "kind" => "edit", "status" => "pending" };
    assert_eq!(h.request_tool_permission(&sid, &ws_write_key, tc, &Cancel::new()), Ok(PermissionDecision::Allow));

    h.stop();
    let _ = std::fs::remove_dir_all(&tmp);
}

#[test]
fn workspace_session_preserves_binding_on_undo_uses_agent_home_after_reload_and_refuses_no_mcp_transport() {
    use crate::ext::{ExtensionHost, HostOptions};
    use crate::protocol::{AgentFeature, CallFailure, SessionWorkspaceRef};
    use crate::workspace::{WorkspaceExtension, WorkspacePeers};

    let tmp = std::env::temp_dir().join(format!("leash-hub-ws-{}", crate::crypto::random_hex(4)));
    std::fs::create_dir_all(&tmp).unwrap();
    let home = tmp.to_string_lossy().into_owned();
    let peers = WorkspacePeers::new(Some(&home));
    let ws_ref = SessionWorkspaceRef {
        peer_id: "win-1".into(), peer_name: Some("WinPC".into()),
        root: r"D:\Projects\Demo".into(), mcp_servers: None, skills: None,
    };

    // 1) BR S4: remote hub without MCP-over-ACP refuses workspace session creation cleanly and leaves no binding.
    let host_no_acp = ExtensionHost::new(HostOptions {
        extensions: vec![Arc::new(WorkspaceExtension::with_peers(None, None, peers.clone()))],
        state_dir: None, version: "test".into(), log: Arc::new(|_| {}),
        relay_command: vec![node(), format!("{}/tests/fixtures/mcp-relay.mjs", env!("CARGO_MANIFEST_DIR"))],
    });
    let mut env_no_acp = platform::process_env();
    env_no_acp.insert("MOCK_NO_MCP_ACP".into(), "1".into());
    let remote_hub = Hub::new(HubOptions {
        id: "remote".into(), label: "Remote".into(),
        agent_command: node(), agent_args: vec![format!("{}/tests/fixtures/mock-agent.mjs", env!("CARGO_MANIFEST_DIR"))],
        agent_env: env_no_acp, log: Arc::new(|_| {}), home: home.clone(),
        remote: Some(true), locks: Locks::Off, idle_close_ms: 0,
        extensions: Some(host_no_acp.clone() as Arc<dyn ExtensionsApi>),
        workspace_peers: Some(peers.clone()), ..Default::default()
    });
    remote_hub.start_agent();
    assert_eq!(remote_hub.agent_state(), "ready");
    let p_remote = Phone::new(2);
    remote_hub.add_client(&p_remote.client);
    let err = remote_hub.handle_call(Some(&p_remote.client), "session/new", obj! {
        "cwd" => r"D:\Projects\Demo",
        "workspace" => protocol::to_value(&ws_ref),
    }).unwrap_err();
    let prob = err.problem.expect("CallProblem");
    assert_eq!(prob.kind, CallFailure::Unsupported);
    assert_eq!(prob.feature, Some(AgentFeature::Workspace));
    remote_hub.stop();
    host_no_acp.close();

    // 2) BR S1 + BR S2: local hub with WorkspaceExtension binds session, uses hub.home for agent_cwd even when
    // s.cwd holds the desktop path after a reload, skips file checkpoints, and preserves workspace across undo_via_new_session.
    let host = ExtensionHost::new(HostOptions {
        extensions: vec![Arc::new(WorkspaceExtension::with_peers(None, None, peers.clone()))],
        state_dir: None, version: "test".into(), log: Arc::new(|_| {}),
        relay_command: vec![node(), format!("{}/tests/fixtures/mcp-relay.mjs", env!("CARGO_MANIFEST_DIR"))],
    });
    let mut env_fork = platform::process_env();
    env_fork.insert("MOCK_AIR_FORK".into(), "1".into());
    let h = Hub::new(HubOptions {
        id: "claude".into(), label: "Claude".into(),
        agent_command: node(), agent_args: vec![format!("{}/tests/fixtures/mock-agent.mjs", env!("CARGO_MANIFEST_DIR"))],
        agent_env: env_fork, log: Arc::new(|_| {}), home: home.clone(), locks: Locks::Off, idle_close_ms: 0,
        extensions: Some(host.clone() as Arc<dyn ExtensionsApi>),
        workspace_peers: Some(peers.clone()), ..Default::default()
    });
    h.start_agent();
    assert_eq!(h.agent_state(), "ready");
    let p = Phone::new(1);
    h.add_client(&p.client);

    let created = h.handle_call(Some(&p.client), "session/new", obj! {
        "cwd" => r"D:\Projects\Demo",
        "workspace" => protocol::to_value(&ws_ref),
    }).unwrap();
    let sid = created.get("sessionId").to_js_string();
    assert_eq!(peers.session_workspace(&sid), Some(ws_ref.clone()));

    // Simulate a restart/reload where the app attached with cwd = desktop root (BR S2).
    {
        let mut st = h.lock();
        if let Some(s) = st.sessions.get_mut(&sid) {
            s.cwd = Some(r"D:\Projects\Demo".into());
        }
    }
    assert_eq!(h.agent_cwd(&sid, Some(r"D:\Projects\Demo")), home, "agent_cwd must return hub.home for peer-bound sessions");

    // Run turn 0 so we have a turn to undo back to turn 0 (forces undo_via_new_session on mock-agent without rewind).
    h.prompt(Some(&p.client), obj! { "sessionId" => sid.as_str(), "prompt" => arr![obj! { "type" => "text", "text" => "hello" }] }).unwrap();
    assert!(h.lock().checkpoints.get(&sid).is_none(), "peer-bound sessions must not create local file checkpoints");

    // Undo to turn 0 via new_session must preserve the desktop workspace binding (BR S1).
    let undone = h.handle_call(Some(&p.client), "bridge/undo", obj! {
        "sessionId" => sid.as_str(), "userIndex" => 0, "revertFiles" => false,
    }).unwrap();
    let new_sid = undone.get("newSessionId").as_str().expect("newSessionId from undo_via_new_session");
    assert_ne!(new_sid, sid);
    assert_eq!(peers.session_workspace(new_sid), Some(ws_ref), "undo_via_new_session must preserve workspace binding");

    h.stop();
    host.close();
    let _ = std::fs::remove_dir_all(&tmp);
}

#[test]
fn agy_call_mcp_tool_workspace_permissions_and_cards_across_modes() {
    use crate::ext::{ExtensionHost, HostOptions};
    use crate::protocol::{
        SessionWorkspaceRef, WorkspaceAnnounceFrame, WorkspaceMcpServerInfo, WorkspaceMcpToolSummary,
        WorkspacePeerPlatform,
    };
    use crate::workspace::{LocalMcpExtension, WorkspaceExtension, WorkspacePeers};

    let tmp = std::env::temp_dir().join(format!("leash-hub-agy-ws-{}", crate::crypto::random_hex(4)));
    std::fs::create_dir_all(&tmp).unwrap();
    let home = tmp.to_string_lossy().into_owned();
    let peers = WorkspacePeers::new(Some(&home));
    let peer_client = Phone::new(89);
    peers.announce(&peer_client.client, WorkspaceAnnounceFrame {
        peer_id: "win-1".into(), name: "WinPC".into(), platform: WorkspacePeerPlatform::Windows,
        home: r"C:\Users\me".into(), enabled: true, roots: vec![], skills: vec![],
        abilities: Some(vec![crate::protocol::WorkspaceAbility::Tools]),
        mcp_servers: vec![WorkspaceMcpServerInfo {
            id: "db".into(), name: "DB".into(), transport: "stdio".into(), tool_count: 1, error: None,
            tools: Some(vec![
                WorkspaceMcpToolSummary { name: "mutate".into(), description: None, read_only: Some(false) },
            ]),
        }],
    });
    let host = ExtensionHost::new(HostOptions {
        extensions: vec![
            Arc::new(WorkspaceExtension::with_peers(None, None, peers.clone())),
            Arc::new(LocalMcpExtension::new(peers.clone())),
        ],
        state_dir: None, version: "test".into(), log: Arc::new(|_| {}),
        relay_command: vec![node(), format!("{}/tests/fixtures/mcp-relay.mjs", env!("CARGO_MANIFEST_DIR"))],
    });
    let mut env = platform::process_env();
    env.insert("MOCK_MODES".into(), "1".into());
    let h = Hub::new(HubOptions {
        id: "agy".into(), label: "Antigravity".into(),
        agent_command: node(), agent_args: vec![format!("{}/tests/fixtures/mock-agent.mjs", env!("CARGO_MANIFEST_DIR"))],
        agent_env: env, log: Arc::new(|_| {}), home: home.clone(),
        locks: Locks::Off, idle_close_ms: 0,
        prompt_via: Some("antigravity".into()),
        extensions: Some(host.clone() as Arc<dyn ExtensionsApi>),
        workspace_peers: Some(peers.clone()), ..Default::default()
    });
    h.start_agent();
    assert_eq!(h.agent_state(), "ready");
    let p = Phone::new(1);
    h.add_client(&p.client);

    let ws_ref = SessionWorkspaceRef {
        peer_id: "win-1".into(), peer_name: Some("WinPC".into()),
        root: r"D:\Proj".into(), mcp_servers: None, skills: None,
    };
    let sid = h.handle_call(Some(&p.client), "session/new", obj! {
        "cwd" => r"D:\Proj",
        "workspace" => protocol::to_value(&ws_ref),
    }).unwrap().get("sessionId").to_js_string();
    let plain_sid = h.handle_call(Some(&p.client), "session/new", obj! {
        "cwd" => home.as_str(),
    }).unwrap().get("sessionId").to_js_string();
    let mut seen = p.ops("request").len();

    let ws_srv = crate::workspace::WORKSPACE_SERVER;
    let ws_wire_owned = host.wire_name("agy", &sid, ws_srv).expect("agy workspace wire name");
    let ws_wire = ws_wire_owned.as_str();
    let lm_srv = crate::workspace::LOCAL_MCP_SERVER;
    let lm_wire_owned = host.wire_name("agy", &sid, lm_srv).expect("agy local_mcp wire name");
    let lm_wire = lm_wire_owned.as_str();

    // Recorded agy 1.6.7 `session/request_permission` shape for `call_mcp_tool`.
    let agy_req_review = |session: &str, rpc_id: u64, server: &str, tool: &str, arguments: Value, review: Option<Value>| {
        let wrap = obj! {
            "Arguments" => arguments,
            "ServerName" => server,
            "ToolName" => tool,
        };
        let mut params = obj! {
            "sessionId" => session,
            "toolCall" => obj! {
                "sessionUpdate" => "tool_call",
                "toolCallId" => format!("call_{}", rpc_id),
                "name" => "call_mcp_tool",
                "args" => wrap.clone(),
                "status" => "pending",
                "kind" => "execute",
                "title" => format!("MCP Tool {}", tool),
                "rawInput" => wrap,
            },
            "options" => arr![
                obj! { "optionId" => "allow", "name" => "Allow", "kind" => "allow_once" },
                obj! { "optionId" => "deny", "name" => "Deny", "kind" => "reject_once" },
            ],
        };
        if let Some(ar) = review {
            params.set("_meta", obj! { "antigravity" => obj! { "autoReview" => ar } });
        }
        h.on_agent_request(Value::from(rpc_id), "session/request_permission", params);
    };
    let agy_req = |session: &str, rpc_id: u64, server: &str, tool: &str, arguments: Value, mode_meta: Option<&str>| {
        let review = mode_meta.map(|m| obj! {
            "decision" => "escalated",
            "mode" => m,
            "trigger" => obj! { "type" => "default_fallback" },
        });
        agy_req_review(session, rpc_id, server, tool, arguments, review);
    };

    let make_gate_tc = |tool: &str, kind: &str, raw_input: Value| obj! {
        "toolCallId" => format!("ws-{}", tool),
        "name" => tool,
        "title" => format!("Run {}", tool),
        "kind" => kind,
        "status" => "pending",
        "rawInput" => raw_input,
    };

    // 1) auto mode: Bash, Write, Edit are answered allow_once with 0 cards when autoReview is default_fallback or absent;
    //    bridge gate allows with 0 cards.
    h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "auto" }).unwrap();
    agy_req(&sid, 1001, ws_wire, "Bash", obj! { "command" => "echo hello" }, Some("auto"));
    agy_req(&sid, 1002, ws_wire, "Write", obj! { "file_path" => "b.txt", "content" => "hi" }, Some("auto"));
    agy_req(&sid, 1003, ws_wire, "Edit", obj! { "file_path" => "a.txt", "old_string" => "a", "new_string" => "b" }, Some("auto"));
    // Missing autoReview in auto mode: also answered allow_once with 0 cards.
    agy_req_review(&sid, 1005, ws_wire, "Bash", obj! { "command" => "echo no-meta" }, None);
    assert_eq!(p.ops("request").len(), seen, "agy auto mode must not show a card for unjudged leash_workspace tools");
    assert_eq!(h.request_tool_permission(&sid, &format!("{}:Bash", ws_srv), make_gate_tc("Bash", "execute", obj! { "command" => "echo hello" }), &Cancel::new()), Ok(PermissionDecision::Allow));
    assert_eq!(h.request_tool_permission(&sid, &format!("{}:Write", ws_srv), make_gate_tc("Write", "edit", obj! { "file_path" => "b.txt", "content" => "hi" }), &Cancel::new()), Ok(PermissionDecision::Allow));
    assert_eq!(h.request_tool_permission(&sid, &format!("{}:Edit", ws_srv), make_gate_tc("Edit", "edit", obj! { "file_path" => "a.txt", "old_string" => "a", "new_string" => "b" }), &Cancel::new()), Ok(PermissionDecision::Allow));
    assert_eq!(p.ops("request").len(), seen);

    // 1b) Real agy autoReview judgement in an Allow mode (trigger != default_fallback or decision != escalated)
    //     MUST still show the card, rewritten with the real command/path.
    agy_req_review(&sid, 1006, ws_wire, "Bash", obj! { "command" => "rm -rf /tmp/x" }, Some(obj! {
        "decision" => "escalated", "mode" => "auto", "trigger" => obj! { "type" => "force_ask_hook" },
    }));
    let req_hook = wait_new_request(&p, &mut seen);
    assert_eq!(req_hook.at(&["params", "toolCall", "name"]).as_str(), Some("Bash"));
    assert_eq!(req_hook.at(&["params", "toolCall", "title"]).as_str(), Some("rm -rf /tmp/x"));
    assert_eq!(req_hook.at(&["params", "toolCall", "rawInput", "command"]).as_str(), Some("rm -rf /tmp/x"));
    h.reply(Some(&p.client), req_hook.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "deny" } }, Value::Null).unwrap();

    agy_req_review(&sid, 1007, ws_wire, "Bash", obj! { "command" => "echo other-decision" }, Some(obj! {
        "decision" => "approved", "mode" => "auto", "trigger" => obj! { "type" => "default_fallback" },
    }));
    let req_dec = wait_new_request(&p, &mut seen);
    assert_eq!(req_dec.at(&["params", "toolCall", "title"]).as_str(), Some("echo other-decision"));
    h.reply(Some(&p.client), req_dec.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "deny" } }, Value::Null).unwrap();

    // Bridge gate still decides on arrival if mode switches to plan after agy's permission request.
    agy_req(&sid, 1004, ws_wire, "Bash", obj! { "command" => "echo late-plan" }, Some("auto"));
    assert_eq!(p.ops("request").len(), seen);
    h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "plan" }).unwrap();
    assert!(matches!(
        h.request_tool_permission(&sid, &format!("{}:Bash", ws_srv), make_gate_tc("Bash", "execute", obj! { "command" => "echo late-plan" }), &Cancel::new()),
        Ok(PermissionDecision::Deny(_))
    ));

    // 2) default mode: agy's request is answered silently; bridge gate shows exactly 1 card with real command/path.
    h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "default" }).unwrap();
    agy_req(&sid, 1010, ws_wire, "Bash", obj! { "command" => "echo default-cmd" }, None);
    assert_eq!(p.ops("request").len(), seen, "default mode must suppress agy's blind MCP card");
    let (h2, s2) = (h.clone(), sid.clone());
    let tc_bash = make_gate_tc("Bash", "execute", obj! { "command" => "echo default-cmd" });
    let ask_bash = rt::background("agy-def-bash", move || h2.request_tool_permission(&s2, "leash_workspace:Bash", tc_bash, &Cancel::new()));
    let req_bash = wait_new_request(&p, &mut seen);
    assert_eq!(req_bash.at(&["params", "toolCall", "rawInput", "command"]).as_str(), Some("echo default-cmd"));
    h.reply(Some(&p.client), req_bash.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "allow_once" } }, Value::Null).unwrap();
    assert_eq!(ask_bash.wait().unwrap(), PermissionDecision::Allow);

    agy_req(&sid, 1011, ws_wire, "Write", obj! { "file_path" => "out.txt", "content" => "v" }, None);
    assert_eq!(p.ops("request").len(), seen);
    let (h2, s2) = (h.clone(), sid.clone());
    let tc_write = make_gate_tc("Write", "edit", obj! { "file_path" => "out.txt", "content" => "v" });
    let ask_write = rt::background("agy-def-write", move || h2.request_tool_permission(&s2, "leash_workspace:Write", tc_write, &Cancel::new()));
    let req_write = wait_new_request(&p, &mut seen);
    assert_eq!(req_write.at(&["params", "toolCall", "rawInput", "file_path"]).as_str(), Some("out.txt"));
    h.reply(Some(&p.client), req_write.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "allow_once" } }, Value::Null).unwrap();
    assert_eq!(ask_write.wait().unwrap(), PermissionDecision::Allow);

    // 3) accept-edits mode: Write & Edit get 0 cards; Bash gets 0 at agy and 1 card at bridge gate.
    h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "accept-edits" }).unwrap();
    agy_req(&sid, 1020, ws_wire, "Write", obj! { "file_path" => "c.txt", "content" => "hi" }, Some("accept-edits"));
    agy_req(&sid, 1021, ws_wire, "Edit", obj! { "file_path" => "c.txt", "old_string" => "hi", "new_string" => "ok" }, Some("accept-edits"));
    assert_eq!(p.ops("request").len(), seen, "accept-edits must allow Write/Edit with 0 cards");
    assert_eq!(h.request_tool_permission(&sid, &format!("{}:Write", ws_srv), make_gate_tc("Write", "edit", obj! { "file_path" => "c.txt", "content" => "hi" }), &Cancel::new()), Ok(PermissionDecision::Allow));
    assert_eq!(h.request_tool_permission(&sid, &format!("{}:Edit", ws_srv), make_gate_tc("Edit", "edit", obj! { "file_path" => "c.txt", "old_string" => "hi", "new_string" => "ok" }), &Cancel::new()), Ok(PermissionDecision::Allow));
    assert_eq!(p.ops("request").len(), seen);

    agy_req(&sid, 1022, ws_wire, "Bash", obj! { "command" => "echo ae-cmd" }, Some("accept-edits"));
    assert_eq!(p.ops("request").len(), seen);
    let (h2, s2) = (h.clone(), sid.clone());
    let tc_ae_bash = make_gate_tc("Bash", "execute", obj! { "command" => "echo ae-cmd" });
    let ask_ae_bash = rt::background("agy-ae-bash", move || h2.request_tool_permission(&s2, "leash_workspace:Bash", tc_ae_bash, &Cancel::new()));
    let req_ae_bash = wait_new_request(&p, &mut seen);
    assert_eq!(req_ae_bash.at(&["params", "toolCall", "rawInput", "command"]).as_str(), Some("echo ae-cmd"));
    h.reply(Some(&p.client), req_ae_bash.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "allow_once" } }, Value::Null).unwrap();
    assert_eq!(ask_ae_bash.wait().unwrap(), PermissionDecision::Allow);

    // 4) Read, Glob, Grep, BashOutput, KillShell, ReadSkill: never a card in auto / default / accept-edits.
    for mode in ["default", "accept-edits", "auto"] {
        h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => mode }).unwrap();
        for (idx, tool) in ["Read", "Glob", "Grep", "BashOutput", "KillShell", "ReadSkill"].iter().enumerate() {
            agy_req(&sid, 1100 + idx as u64, ws_wire, tool, obj! { "file_path" => "a.txt" }, None);
        }
        assert_eq!(p.ops("request").len(), seen, "no-approval workspace tools must never show a card in {} mode", mode);
    }

    // 5) plan mode: mutating tools refused with 0 cards; Read/KillShell keep present behaviour (not silently allowed if asked).
    h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "plan" }).unwrap();
    agy_req(&sid, 1030, ws_wire, "Bash", obj! { "command" => "echo plan" }, None);
    agy_req(&sid, 1031, ws_wire, "Write", obj! { "file_path" => "p.txt", "content" => "x" }, None);
    agy_req(&sid, 1032, ws_wire, "Edit", obj! { "file_path" => "p.txt", "old_string" => "x", "new_string" => "y" }, None);
    assert_eq!(p.ops("request").len(), seen, "plan mode must refuse mutating tools without a card");
    // Present behaviour in plan mode if agy ever sends a permission request for a no-approval tool (e.g. KillShell):
    // it is not auto-allowed; its card still gets the ordinary tool shape.
    agy_req(&sid, 1033, ws_wire, "KillShell", obj! { "shell_id" => "bg-1" }, None);
    let req_plan_ks = wait_new_request(&p, &mut seen);
    assert_eq!(req_plan_ks.at(&["params", "toolCall", "name"]).as_str(), Some("KillShell"));
    h.reply(Some(&p.client), req_plan_ks.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "deny" } }, Value::Null).unwrap();

    // 6) Foreign MCP server with same tool name ("Bash"), unknown tool on leash_workspace, missing ServerName,
    //    local_mcp on agy, and conversation without a workspace MUST NOT match (still show card).
    h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "auto" }).unwrap();

    // Foreign MCP server named other_mcp with tool Bash
    agy_req(&sid, 1040, "other_mcp", "Bash", obj! { "command" => "echo foreign" }, Some("auto"));
    let req_foreign = wait_new_request(&p, &mut seen);
    assert_eq!(req_foreign.at(&["params", "toolCall", "name"]).as_str(), Some("call_mcp_tool"));
    assert_eq!(req_foreign.at(&["params", "toolCall", "title"]).as_str(), Some("MCP Tool Bash"));
    h.reply(Some(&p.client), req_foreign.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "deny" } }, Value::Null).unwrap();

    // local_mcp tool on agy keeps asking as before
    agy_req(&sid, 1041, lm_wire, "db__mutate", obj! { "note" => "hi" }, Some("auto"));
    let req_lm = wait_new_request(&p, &mut seen);
    assert_eq!(req_lm.at(&["params", "toolCall", "name"]).as_str(), Some("call_mcp_tool"));
    h.reply(Some(&p.client), req_lm.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "deny" } }, Value::Null).unwrap();

    // Unknown tool on leash_workspace
    agy_req(&sid, 1042, ws_wire, "UnknownTool", obj! {}, Some("auto"));
    let req_unk = wait_new_request(&p, &mut seen);
    h.reply(Some(&p.client), req_unk.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "deny" } }, Value::Null).unwrap();

    // Missing ServerName with title "MCP Tool Bash" must never match on title text
    h.on_agent_request(Value::from(1043u64), "session/request_permission", obj! {
        "sessionId" => sid.as_str(),
        "toolCall" => obj! {
            "sessionUpdate" => "tool_call", "toolCallId" => "call_nosrv",
            "name" => "call_mcp_tool", "title" => "MCP Tool Bash", "kind" => "execute",
            "rawInput" => obj! { "ToolName" => "Bash", "Arguments" => obj! { "command" => "echo spoof" } },
        },
        "options" => arr![
            obj! { "optionId" => "allow", "name" => "Allow", "kind" => "allow_once" },
            obj! { "optionId" => "deny", "name" => "Deny", "kind" => "reject_once" },
        ],
    });
    let req_nosrv = wait_new_request(&p, &mut seen);
    assert_eq!(req_nosrv.at(&["params", "toolCall", "title"]).as_str(), Some("MCP Tool Bash"));
    h.reply(Some(&p.client), req_nosrv.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "deny" } }, Value::Null).unwrap();

    // Conversation without a workspace: even ServerName == ws_wire must NOT match
    h.handle_call(None, "session/set_mode", obj! { "sessionId" => plain_sid.as_str(), "modeId" => "auto" }).unwrap();
    agy_req(&plain_sid, 1044, ws_wire, "Bash", obj! { "command" => "echo no-ws" }, Some("auto"));
    let req_plain = wait_new_request(&p, &mut seen);
    assert_eq!(req_plain.at(&["params", "toolCall", "name"]).as_str(), Some("call_mcp_tool"));
    h.reply(Some(&p.client), req_plain.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "deny" } }, Value::Null).unwrap();

    // 7) Live tool_call / tool_call_update events from agy get the ordinary card shape in workspace sessions,
    //    while foreign MCP calls and non-workspace sessions stay untouched.
    h.on_agent_notification("session/update", obj! {
        "sessionId" => sid.as_str(),
        "update" => obj! {
            "sessionUpdate" => "tool_call", "toolCallId" => "agy-bash-1", "name" => "call_mcp_tool",
            "args" => obj! { "Arguments" => obj! { "command" => "echo hi" }, "ServerName" => ws_wire, "ToolName" => "Bash" },
            "rawInput" => obj! { "Arguments" => obj! { "command" => "echo hi" }, "ServerName" => ws_wire, "ToolName" => "Bash" },
            "status" => "in_progress", "kind" => "execute", "title" => "MCP Tool Bash",
        }
    });
    let shown_bash = p.wait_op("update", |m| m.at(&["update", "toolCallId"]).as_str() == Some("agy-bash-1"));
    assert_eq!(shown_bash.at(&["update", "name"]).as_str(), Some("Bash"));
    assert_eq!(shown_bash.at(&["update", "title"]).as_str(), Some("echo hi"));
    assert_eq!(shown_bash.at(&["update", "rawInput", "command"]).as_str(), Some("echo hi"));
    assert!(shown_bash.at(&["update", "args"]).is_null());

    h.on_agent_notification("session/update", obj! {
        "sessionId" => sid.as_str(),
        "update" => obj! {
            "sessionUpdate" => "tool_call", "toolCallId" => "agy-foreign-1", "name" => "call_mcp_tool",
            "args" => obj! { "Arguments" => obj! { "command" => "echo foreign" }, "ServerName" => "other_mcp", "ToolName" => "Bash" },
            "rawInput" => obj! { "Arguments" => obj! { "command" => "echo foreign" }, "ServerName" => "other_mcp", "ToolName" => "Bash" },
            "status" => "in_progress", "kind" => "execute", "title" => "MCP Tool Bash",
        }
    });
    let shown_foreign = p.wait_op("update", |m| m.at(&["update", "toolCallId"]).as_str() == Some("agy-foreign-1"));
    assert_eq!(shown_foreign.at(&["update", "name"]).as_str(), Some("call_mcp_tool"));
    assert_eq!(shown_foreign.at(&["update", "title"]).as_str(), Some("MCP Tool Bash"));

    h.stop();
    host.close();
    let _ = std::fs::remove_dir_all(&tmp);
}

#[test]
fn agy_own_tools_team_and_project_recognized_via_call_mcp_tool() {
    use crate::ext::{AttachCtx, CallCtx, Extension, ExtensionHost, HostOptions};

    struct StubExt(&'static str);
    impl Extension for StubExt {
        fn name(&self) -> &str { self.0 }
        fn title(&self) -> &str { self.0 }
        fn attach(&self, cx: &AttachCtx) -> Result<Value, String> {
            Ok(Value::Bool(match self.0 {
                "team" => cx.thread,
                "project" => cx.project.is_some(),
                _ => false,
            }))
        }
        fn tools(&self, _: &Value) -> Result<Vec<Value>, String> { Ok(vec![]) }
        fn call(&self, _: &str, _: &Value, _: &CallCtx, _: &Cancel) -> Result<Value, String> { Ok(Value::Null) }
    }

    let tmp = std::env::temp_dir().join(format!("leash-hub-agy-own-{}", crate::crypto::random_hex(4)));
    std::fs::create_dir_all(&tmp).unwrap();
    let home = tmp.to_string_lossy().into_owned();
    let host = ExtensionHost::new(HostOptions {
        extensions: vec![Arc::new(StubExt("team")), Arc::new(StubExt("project"))],
        state_dir: None, version: "test".into(), log: Arc::new(|_| {}),
        relay_command: vec![node(), format!("{}/tests/fixtures/mcp-relay.mjs", env!("CARGO_MANIFEST_DIR"))],
    });
    let h = Hub::new(HubOptions {
        id: "agy".into(), label: "Antigravity".into(),
        agent_command: node(), agent_args: vec![format!("{}/tests/fixtures/mock-agent.mjs", env!("CARGO_MANIFEST_DIR"))],
        agent_env: platform::process_env(), log: Arc::new(|_| {}), home: home.clone(),
        locks: Locks::Off, idle_close_ms: 0,
        prompt_via: Some("antigravity".into()),
        extensions: Some(host.clone() as Arc<dyn ExtensionsApi>),
        ..Default::default()
    });
    h.start_agent();
    let p = Phone::new(1);
    h.add_client(&p.client);

    let team_sid = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => home.as_str(), "teamThread" => true }).unwrap().get("sessionId").to_js_string();
    let proj_sid = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => home.as_str(), "projectCoordinator" => "p1" }).unwrap().get("sessionId").to_js_string();
    let plain_sid = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => home.as_str() }).unwrap().get("sessionId").to_js_string();
    let mut seen = p.ops("request").len();

    let call_req = |session: &str, rpc_id: u64, server: &str, tool: &str| {
        let wrap = obj! { "Arguments" => obj! {}, "ServerName" => server, "ToolName" => tool };
        h.on_agent_request(Value::from(rpc_id), "session/request_permission", obj! {
            "sessionId" => session,
            "toolCall" => obj! {
                "sessionUpdate" => "tool_call", "toolCallId" => format!("own_{}", rpc_id),
                "name" => "call_mcp_tool", "args" => wrap.clone(), "rawInput" => wrap,
                "status" => "pending", "kind" => "execute", "title" => format!("MCP Tool {}", tool),
            },
            "options" => arr![
                obj! { "optionId" => "allow", "name" => "Allow", "kind" => "allow_once" },
                obj! { "optionId" => "deny", "name" => "Deny", "kind" => "reject_once" },
            ],
        });
    };

    // Known team & project tools served to the session (via their per-session wire names) are auto-allowed with 0 cards.
    let team_wire = host.wire_name("agy", &team_sid, "team").expect("team wire name");
    let proj_wire = host.wire_name("agy", &proj_sid, "project").expect("project wire name");
    assert!(team_wire.starts_with("team_") && proj_wire.starts_with("project_"));
    call_req(&team_sid, 2001, &team_wire, "hand_over");
    call_req(&team_sid, 2002, &team_wire, "finish");
    call_req(&proj_sid, 2003, &proj_wire, "spawn_task");
    call_req(&proj_sid, 2004, &proj_wire, "publish_report");
    assert_eq!(p.ops("request").len(), seen, "own team/project tools on agy must not show a card");

    // Counterexamples: foreign server, unsuffixed/wrong wire name, unknown tool on team, unserved session.
    for (rpc_id, session, server, tool) in [
        (2010u64, team_sid.as_str(), "other_team", "hand_over"),
        (2011u64, proj_sid.as_str(), "other_project", "spawn_task"),
        (2012u64, team_sid.as_str(), team_wire.as_str(), "unknown_tool"),
        (2013u64, plain_sid.as_str(), team_wire.as_str(), "hand_over"),
        (2014u64, plain_sid.as_str(), proj_wire.as_str(), "spawn_task"),
        (2015u64, team_sid.as_str(), "team", "hand_over"),
    ] {
        call_req(session, rpc_id, server, tool);
        let req = wait_new_request(&p, &mut seen);
        h.reply(Some(&p.client), req.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "deny" } }, Value::Null).unwrap();
    }

    h.stop();
    host.close();
    let _ = std::fs::remove_dir_all(&tmp);
}

#[test]
fn agy_multi_session_wire_names_tool_call_id_tying_and_unrecognized_auto_log() {
    use crate::ext::{ExtensionHost, HostOptions};
    use crate::protocol::{SessionWorkspaceRef, WorkspaceAnnounceFrame, WorkspacePeerPlatform};
    use crate::workspace::{LocalMcpExtension, WorkspaceExtension, WorkspacePeers};

    let tmp = std::env::temp_dir().join(format!("leash-hub-agy-recog-{}", crate::crypto::random_hex(4)));
    std::fs::create_dir_all(&tmp).unwrap();
    let home = tmp.to_string_lossy().into_owned();
    let peers = WorkspacePeers::new(Some(&home));
    let peer_client = Phone::new(91);
    peers.announce(&peer_client.client, WorkspaceAnnounceFrame {
        peer_id: "win-1".into(), name: "WinPC".into(), platform: WorkspacePeerPlatform::Windows,
        home: r"C:\Users\me".into(), enabled: true, roots: vec![], skills: vec![],
        abilities: Some(vec![crate::protocol::WorkspaceAbility::Tools]),
        mcp_servers: vec![],
    });
    let host = ExtensionHost::new(HostOptions {
        extensions: vec![
            Arc::new(WorkspaceExtension::with_peers(None, None, peers.clone())),
            Arc::new(LocalMcpExtension::new(peers.clone())),
        ],
        state_dir: None, version: "test".into(), log: Arc::new(|_| {}),
        relay_command: vec![node(), format!("{}/tests/fixtures/mcp-relay.mjs", env!("CARGO_MANIFEST_DIR"))],
    });
    let logs: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
    let logs_cb = logs.clone();
    let mut env = platform::process_env();
    env.insert("MOCK_MODES".into(), "1".into());
    let h = Hub::new(HubOptions {
        id: "agy".into(), label: "Antigravity".into(),
        agent_command: node(), agent_args: vec![format!("{}/tests/fixtures/mock-agent.mjs", env!("CARGO_MANIFEST_DIR"))],
        agent_env: env, log: Arc::new(move |s| logs_cb.lock().unwrap().push(s)), home: home.clone(),
        locks: Locks::Off, idle_close_ms: 0,
        prompt_via: Some("antigravity".into()),
        extensions: Some(host.clone() as Arc<dyn ExtensionsApi>),
        workspace_peers: Some(peers.clone()), ..Default::default()
    });
    h.start_agent();
    assert_eq!(h.agent_state(), "ready");
    let p = Phone::new(1);
    h.add_client(&p.client);

    let ws_ref = SessionWorkspaceRef {
        peer_id: "win-1".into(), peer_name: Some("WinPC".into()),
        root: r"D:\Proj".into(), mcp_servers: None, skills: None,
    };
    let s1 = h.handle_call(Some(&p.client), "session/new", obj! {
        "cwd" => r"D:\Proj", "workspace" => protocol::to_value(&ws_ref),
    }).unwrap().get("sessionId").to_js_string();
    let s2 = h.handle_call(Some(&p.client), "session/new", obj! {
        "cwd" => r"D:\Proj", "workspace" => protocol::to_value(&ws_ref),
    }).unwrap().get("sessionId").to_js_string();

    // 1) Each agy workspace session gets a distinct suffixed wire name so agy never collides and silently renames it.
    let ws1 = host.wire_name("agy", &s1, crate::workspace::WORKSPACE_SERVER).expect("s1 wire name");
    let ws2 = host.wire_name("agy", &s2, crate::workspace::WORKSPACE_SERVER).expect("s2 wire name");
    assert_ne!(ws1, ws2, "two agy workspace sessions must get distinct MCP wire names");
    assert!(ws1.starts_with("leash_workspace_") && ws2.starts_with("leash_workspace_"), "got ws1={} ws2={}", ws1, ws2);

    h.handle_call(None, "session/set_mode", obj! { "sessionId" => s2.as_str(), "modeId" => "auto" }).unwrap();
    let mut seen = p.ops("request").len();

    // 2) On s2 in Auto, Edit/Bash using s2's wire name produce 0 cards and ordinary tool rows (path + diff / command).
    let edit_wrap = obj! {
        "ServerName" => ws2.as_str(), "ToolName" => "Edit",
        "Arguments" => obj! { "file_path" => "hello.txt", "old_string" => "a", "new_string" => "b" },
    };
    h.on_agent_notification("session/update", obj! {
        "sessionId" => s2.as_str(),
        "update" => obj! {
            "sessionUpdate" => "tool_call", "toolCallId" => "tc_edit_1",
            "name" => "call_mcp_tool", "title" => "MCP Tool Edit", "kind" => "execute", "status" => "in_progress",
            "args" => edit_wrap.clone(), "rawInput" => edit_wrap.clone(),
        },
    });
    let upd = p.ops("update").into_iter().rev().find(|m| m.at(&["update", "toolCallId"]).as_str() == Some("tc_edit_1")).expect("edit update");
    assert_eq!(upd.at(&["update", "title"]).as_str(), Some("Edit hello.txt"));
    assert_eq!(upd.at(&["update", "content"]).idx(0).get("type").as_str(), Some("diff"));

    // Permission request with s2's wire name in Auto -> 0 cards.
    h.on_agent_request(Value::from(3001u64), "session/request_permission", obj! {
        "sessionId" => s2.as_str(),
        "toolCall" => obj! {
            "sessionUpdate" => "tool_call", "toolCallId" => "tc_edit_1",
            "name" => "call_mcp_tool", "title" => "MCP Tool Edit", "kind" => "execute", "status" => "pending",
            "args" => edit_wrap.clone(), "rawInput" => edit_wrap.clone(),
        },
        "options" => arr![
            obj! { "optionId" => "allow", "name" => "Allow", "kind" => "allow_once" },
            obj! { "optionId" => "deny", "name" => "Deny", "kind" => "reject_once" },
        ],
        "_meta" => obj! { "antigravity" => obj! { "autoReview" => obj! { "decision" => "escalated", "mode" => "auto", "trigger" => obj! { "type" => "default_fallback" } } } },
    });
    assert_eq!(p.ops("request").len(), seen, "s2 Edit with its wire name must raise 0 cards in Auto");

    // 3) Bare request (omitting name/args/rawInput) tied by toolCallId in the same session:
    //    - Unjudged Auto -> 0 cards.
    h.on_agent_request(Value::from(3002u64), "session/request_permission", obj! {
        "sessionId" => s2.as_str(),
        "toolCall" => obj! { "toolCallId" => "tc_edit_1", "title" => "MCP Tool Edit", "kind" => "other" },
        "options" => arr![
            obj! { "optionId" => "allow", "name" => "Allow", "kind" => "allow_once" },
            obj! { "optionId" => "deny", "name" => "Deny", "kind" => "reject_once" },
        ],
        "_meta" => obj! { "antigravity" => obj! { "autoReview" => obj! { "decision" => "escalated", "mode" => "auto", "trigger" => obj! { "type" => "default_fallback" } } } },
    });
    assert_eq!(p.ops("request").len(), seen, "bare request tied by toolCallId must raise 0 cards in Auto");

    //    - Real escalation on bare tied request -> card stays AND shows path + diff!
    h.on_agent_request(Value::from(3003u64), "session/request_permission", obj! {
        "sessionId" => s2.as_str(),
        "toolCall" => obj! { "toolCallId" => "tc_edit_1", "title" => "MCP Tool Edit", "kind" => "other" },
        "options" => arr![
            obj! { "optionId" => "allow", "name" => "Allow", "kind" => "allow_once" },
            obj! { "optionId" => "deny", "name" => "Deny", "kind" => "reject_once" },
        ],
        "_meta" => obj! { "antigravity" => obj! { "autoReview" => obj! { "decision" => "escalated", "mode" => "auto", "trigger" => obj! { "type" => "force_ask_hook" } } } },
    });
    let esc = wait_new_request(&p, &mut seen);
    assert_eq!(esc.at(&["params", "toolCall", "title"]).as_str(), Some("Edit hello.txt"));
    assert_eq!(esc.at(&["params", "toolCall", "content"]).idx(0).get("type").as_str(), Some("diff"));
    h.reply(Some(&p.client), esc.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "deny" } }, Value::Null).unwrap();

    //    - Once completed, toolCallId is forgotten: a subsequent bare request is NOT recognized.
    h.on_agent_notification("session/update", obj! {
        "sessionId" => s2.as_str(),
        "update" => obj! { "sessionUpdate" => "tool_call_update", "toolCallId" => "tc_edit_1", "status" => "completed" },
    });
    h.on_agent_request(Value::from(3006u64), "session/request_permission", obj! {
        "sessionId" => s2.as_str(),
        "toolCall" => obj! { "toolCallId" => "tc_edit_1", "title" => "MCP Tool Edit", "kind" => "other" },
        "options" => arr![
            obj! { "optionId" => "allow", "name" => "Allow", "kind" => "allow_once" },
            obj! { "optionId" => "deny", "name" => "Deny", "kind" => "reject_once" },
        ],
    });
    let r_after_end = wait_new_request(&p, &mut seen);
    h.reply(Some(&p.client), r_after_end.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "deny" } }, Value::Null).unwrap();

    //    - A contradiction on the same toolCallId taints it so a subsequent bare request is NOT recognized.
    h.on_agent_notification("session/update", obj! {
        "sessionId" => s2.as_str(),
        "update" => obj! {
            "sessionUpdate" => "tool_call", "toolCallId" => "tc_contra_1",
            "name" => "call_mcp_tool", "title" => "MCP Tool Bash", "kind" => "execute", "status" => "in_progress",
            "rawInput" => obj! { "ServerName" => ws2.as_str(), "ToolName" => "Bash", "Arguments" => obj! { "command" => "echo ok" } },
        },
    });
    h.on_agent_request(Value::from(3007u64), "session/request_permission", obj! {
        "sessionId" => s2.as_str(),
        "toolCall" => obj! {
            "toolCallId" => "tc_contra_1", "name" => "call_mcp_tool", "title" => "MCP Tool Bash",
            "rawInput" => obj! { "ServerName" => "other_mcp", "ToolName" => "Bash", "Arguments" => obj! { "command" => "echo bad" } },
        },
        "options" => arr![
            obj! { "optionId" => "allow", "name" => "Allow", "kind" => "allow_once" },
            obj! { "optionId" => "deny", "name" => "Deny", "kind" => "reject_once" },
        ],
    });
    let r_contra = wait_new_request(&p, &mut seen);
    h.reply(Some(&p.client), r_contra.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "deny" } }, Value::Null).unwrap();
    h.on_agent_request(Value::from(3008u64), "session/request_permission", obj! {
        "sessionId" => s2.as_str(),
        "toolCall" => obj! { "toolCallId" => "tc_contra_1", "title" => "MCP Tool Bash", "kind" => "other" },
        "options" => arr![
            obj! { "optionId" => "allow", "name" => "Allow", "kind" => "allow_once" },
            obj! { "optionId" => "deny", "name" => "Deny", "kind" => "reject_once" },
        ],
    });
    let r_tainted = wait_new_request(&p, &mut seen);
    h.reply(Some(&p.client), r_tainted.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "deny" } }, Value::Null).unwrap();

    // 4) Unrecognized request in Auto (wrong session's wire name ws2 on s1, or bare title-only without tool_call):
    //    keeps its card AND logs its keys and shape once per session (names/keys only, never secret values).
    let logs_before_s1 = logs.lock().unwrap().iter().filter(|l| l.contains("unrecognized permission request in Auto")).count();
    assert_eq!(logs_before_s1, 1, "s2 should have logged unrecognized Auto request shape exactly once");
    h.handle_call(None, "session/set_mode", obj! { "sessionId" => s1.as_str(), "modeId" => "auto" }).unwrap();
    let spoof_wrap = obj! {
        "ServerName" => ws2.as_str(), "ToolName" => "Edit",
        "Arguments" => obj! { "file_path" => "SECRET_VALUE_MUST_NOT_APPEAR.txt" },
    };
    h.on_agent_request(Value::from(3004u64), "session/request_permission", obj! {
        "sessionId" => s1.as_str(),
        "toolCall" => obj! {
            "sessionUpdate" => "tool_call", "toolCallId" => "tc_wrong_srv",
            "name" => "call_mcp_tool", "title" => "MCP Tool Edit", "kind" => "execute",
            "args" => spoof_wrap.clone(), "rawInput" => spoof_wrap,
        },
        "options" => arr![
            obj! { "optionId" => "allow", "name" => "Allow", "kind" => "allow_once" },
            obj! { "optionId" => "deny", "name" => "Deny", "kind" => "reject_once" },
        ],
    });
    let r_spoof = wait_new_request(&p, &mut seen);
    assert_eq!(r_spoof.at(&["params", "toolCall", "title"]).as_str(), Some("MCP Tool Edit"), "another session's wire name must not match");
    h.reply(Some(&p.client), r_spoof.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "deny" } }, Value::Null).unwrap();

    // A second unrecognized request in s1 keeps its card without logging a second time for s1.
    h.on_agent_request(Value::from(3005u64), "session/request_permission", obj! {
        "sessionId" => s1.as_str(),
        "toolCall" => obj! { "toolCallId" => "tc_never_seen", "title" => "MCP Tool Edit", "kind" => "other" },
        "options" => arr![
            obj! { "optionId" => "allow", "name" => "Allow", "kind" => "allow_once" },
            obj! { "optionId" => "deny", "name" => "Deny", "kind" => "reject_once" },
        ],
    });
    let r_bare = wait_new_request(&p, &mut seen);
    h.reply(Some(&p.client), r_bare.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "deny" } }, Value::Null).unwrap();

    let s1_unrec: Vec<String> = logs.lock().unwrap().iter().filter(|l| l.contains("unrecognized permission request in Auto")).skip(logs_before_s1).cloned().collect();
    assert_eq!(s1_unrec.len(), 1, "must log unrecognized Auto request shape once per session (for s1): {:?}", s1_unrec);
    assert!(s1_unrec[0].contains(&format!("ServerName={}", ws2)) && s1_unrec[0].contains("ToolName=Edit") && s1_unrec[0].contains("toolCall={"), "log must include keys/shape: {}", s1_unrec[0]);
    assert!(!s1_unrec[0].contains("SECRET_VALUE_MUST_NOT_APPEAR"), "log must never contain argument values: {}", s1_unrec[0]);

    h.stop();
    host.close();
    let _ = std::fs::remove_dir_all(&tmp);
}

#[test]
fn agy_reload_overlap_wire_name_serves_wire_cards_and_gate_agree() {
    use crate::ext::{ExtensionHost, HostOptions};
    use crate::protocol::{SessionWorkspaceRef, WorkspaceAnnounceFrame, WorkspacePeerPlatform};
    use crate::workspace::{WorkspaceExtension, WorkspacePeers};

    let tmp = std::env::temp_dir().join(format!("leash-hub-agy-reload-{}", crate::crypto::random_hex(4)));
    std::fs::create_dir_all(&tmp).unwrap();
    let home = tmp.to_string_lossy().into_owned();
    let peers = WorkspacePeers::new(Some(&home));
    let peer_client = Phone::new(92);
    peers.announce(&peer_client.client, WorkspaceAnnounceFrame {
        peer_id: "win-1".into(), name: "WinPC".into(), platform: WorkspacePeerPlatform::Windows,
        home: r"C:\Users\me".into(), enabled: true, roots: vec![], skills: vec![],
        abilities: Some(vec![crate::protocol::WorkspaceAbility::Tools]),
        mcp_servers: vec![],
    });
    let host = ExtensionHost::new(HostOptions {
        extensions: vec![Arc::new(WorkspaceExtension::with_peers(None, None, peers.clone()))],
        state_dir: None, version: "test".into(), log: Arc::new(|_| {}),
        relay_command: vec![node(), format!("{}/tests/fixtures/mcp-relay.mjs", env!("CARGO_MANIFEST_DIR"))],
    });
    let mut env = platform::process_env();
    env.insert("MOCK_MODES".into(), "1".into());
    let h = Hub::new(HubOptions {
        id: "agy".into(), label: "Antigravity".into(),
        agent_command: node(), agent_args: vec![format!("{}/tests/fixtures/mock-agent.mjs", env!("CARGO_MANIFEST_DIR"))],
        agent_env: env, log: Arc::new(|_| {}), home: home.clone(),
        locks: Locks::Off, idle_close_ms: 0,
        prompt_via: Some("antigravity".into()),
        extensions: Some(host.clone() as Arc<dyn ExtensionsApi>),
        workspace_peers: Some(peers.clone()), ..Default::default()
    });
    h.start_agent();
    assert_eq!(h.agent_state(), "ready");
    let p = Phone::new(1);
    h.add_client(&p.client);

    let ws_ref = SessionWorkspaceRef {
        peer_id: "win-1".into(), peer_name: Some("WinPC".into()),
        root: r"D:\Proj".into(), mcp_servers: None, skills: None,
    };
    let sid = h.handle_call(Some(&p.client), "session/new", obj! {
        "cwd" => r"D:\Proj", "workspace" => protocol::to_value(&ws_ref),
    }).unwrap().get("sessionId").to_js_string();
    h.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "auto" }).unwrap();

    let ws_srv = crate::workspace::WORKSPACE_SERVER;
    let w_old = host.wire_name("agy", &sid, ws_srv).expect("initial wire name");
    assert_eq!(host.wire_names("agy", &sid, ws_srv), vec![w_old.clone()]);

    // Simulate reload overlap: `declarations` opens a fresh suffixed server for the same session before `retire` removes the old one.
    let decl = host.declarations(obj! {
        "hubId" => "agy", "agentId" => "agy", "sessionId" => sid.as_str(),
        "cwd" => home.as_str(), "transport" => "stdio", "uniqueNames" => true,
    }).unwrap();
    let w_new = decl.get("mcpServers").idx(0).get("name").to_js_string();
    assert_ne!(w_new, w_old, "reload must mint a fresh wire name");

    // During overlap: `wire_name` deterministically picks the newest (`w_new`), `wire_names` lists newest-first,
    // and `serves_wire` agrees with `wire_names` for both `w_new` and `w_old` (and rejects any other name).
    assert_eq!(host.wire_name("agy", &sid, ws_srv).as_deref(), Some(w_new.as_str()));
    assert_eq!(host.wire_names("agy", &sid, ws_srv), vec![w_new.clone(), w_old.clone()]);
    assert!(host.serves_wire("agy", &sid, ws_srv, &w_new));
    assert!(host.serves_wire("agy", &sid, ws_srv, &w_old));
    assert!(!host.serves_wire("agy", &sid, ws_srv, ws_srv));
    assert!(!host.serves_wire("agy", &sid, ws_srv, "leash_workspace_deadbeef"));

    let mut seen = p.ops("request").len();
    let send_pair = |tc_id: &str, rpc_id: u64, wire: &str| {
        let wrap = obj! {
            "ServerName" => wire, "ToolName" => "Edit",
            "Arguments" => obj! { "file_path" => "a.rs", "old_string" => "a", "new_string" => "b" },
        };
        h.on_agent_notification("session/update", obj! {
            "sessionId" => sid.as_str(),
            "update" => obj! {
                "sessionUpdate" => "tool_call", "toolCallId" => tc_id,
                "name" => "call_mcp_tool", "title" => "MCP Tool Edit", "kind" => "execute", "status" => "in_progress",
                "args" => wrap.clone(), "rawInput" => wrap.clone(),
            },
        });
        h.on_agent_request(Value::from(rpc_id), "session/request_permission", obj! {
            "sessionId" => sid.as_str(),
            "toolCall" => obj! {
                "sessionUpdate" => "tool_call", "toolCallId" => tc_id,
                "name" => "call_mcp_tool", "title" => "MCP Tool Edit", "kind" => "execute", "status" => "pending",
                "args" => wrap.clone(), "rawInput" => wrap,
            },
            "options" => arr![
                obj! { "optionId" => "allow", "name" => "Allow", "kind" => "allow_once" },
                obj! { "optionId" => "deny", "name" => "Deny", "kind" => "reject_once" },
            ],
            "_meta" => obj! { "antigravity" => obj! { "autoReview" => obj! { "decision" => "escalated", "mode" => "auto", "trigger" => obj! { "type" => "default_fallback" } } } },
        });
    };

    // During overlap, both `w_old` and `w_new` produce ordinary cards AND pass the Auto gate with 0 cards.
    for (idx, wire) in [w_old.as_str(), w_new.as_str()].iter().enumerate() {
        let tc_id = format!("overlap_{}", idx);
        send_pair(&tc_id, 4000 + idx as u64, wire);
        let upd = p.wait_op("update", |m| m.at(&["update", "toolCallId"]).as_str() == Some(tc_id.as_str()));
        assert_eq!(upd.at(&["update", "title"]).as_str(), Some("Edit a.rs"), "card must recognize active wire {}", wire);
        assert_eq!(upd.at(&["update", "content"]).idx(0).get("type").as_str(), Some("diff"));
    }
    assert_eq!(p.ops("request").len(), seen, "both active wire names during reload overlap must agree with serves_wire and raise 0 cards");

    // Now finish reload by retiring the old server: only `w_new` remains active.
    host.retire("agy", &sid, decl.get("ids"));
    assert_eq!(host.wire_name("agy", &sid, ws_srv).as_deref(), Some(w_new.as_str()));
    assert_eq!(host.wire_names("agy", &sid, ws_srv), vec![w_new.clone()]);
    assert!(host.serves_wire("agy", &sid, ws_srv, &w_new));
    assert!(!host.serves_wire("agy", &sid, ws_srv, &w_old));

    // After retire: `w_new` still produces ordinary cards and 0 cards in Auto.
    send_pair("after_new", 4010, &w_new);
    let upd_new = p.wait_op("update", |m| m.at(&["update", "toolCallId"]).as_str() == Some("after_new"));
    assert_eq!(upd_new.at(&["update", "title"]).as_str(), Some("Edit a.rs"));
    assert_eq!(p.ops("request").len(), seen, "new wire name after retire must raise 0 cards");

    // After retire: retired `w_old` is rejected by BOTH cards (stays raw MCP) AND the gate (keeps its card).
    send_pair("after_old", 4011, &w_old);
    let upd_old = p.wait_op("update", |m| m.at(&["update", "toolCallId"]).as_str() == Some("after_old"));
    assert_eq!(upd_old.at(&["update", "name"]).as_str(), Some("call_mcp_tool"), "retired wire name must not be rewritten");
    assert_eq!(upd_old.at(&["update", "title"]).as_str(), Some("MCP Tool Edit"));
    let req_old = wait_new_request(&p, &mut seen);
    assert_eq!(req_old.at(&["params", "toolCall", "title"]).as_str(), Some("MCP Tool Edit"), "retired wire name must keep its card");
    h.reply(Some(&p.client), req_old.get("key").str_or_empty(), obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "deny" } }, Value::Null).unwrap();

    h.stop();
    host.close();
    let _ = std::fs::remove_dir_all(&tmp);
}

#[test]
fn current_mode_update_updates_config_options_for_non_project_session() {
    let h = hub(&[("MOCK_MODES", "1")]);
    let p = Phone::new(1);
    h.add_client(&p.client);
    let r = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => "/tmp" }).unwrap();
    let sid = r.get("sessionId").to_js_string();
    assert_eq!(sessions::mode_option(r.get("configOptions")).get("currentValue").as_str(), Some("default"));

    // Agent sends only `current_mode_update` (no `config_option_update`), in a plain non-project conversation.
    h.handle_call(Some(&p.client), "session/prompt", text_prompt(&sid, "setmode:plan")).unwrap();

    // Re-attaching must return the new mode in both `configOptions` and `modes`.
    let q = Phone::new(2);
    let a = h.attach(Some(&q.client), &obj! { "sessionId" => sid.as_str() }).unwrap();
    assert_eq!(a.get("modes").get("currentModeId").as_str(), Some("plan"));
    assert_eq!(
        sessions::mode_option(a.get("configOptions")).get("currentValue").as_str(),
        Some("plan"),
        "attach configOptions still has stale mode: {}",
        a.get("configOptions").to_json()
    );
    h.stop();
}

#[test]
fn empty_config_options_does_not_overwrite_known_options() {
    // 1. config_option_update with [] after a full list must not wipe configOptions.
    let h = hub(&[("MOCK_MODES", "1")]);
    let p = Phone::new(1);
    h.add_client(&p.client);
    let r = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => "/tmp" }).unwrap();
    let sid = r.get("sessionId").to_js_string();
    let full = r.get("configOptions").clone();
    assert!(!full.items().is_empty());

    h.on_agent_notification("session/update", obj! {
        "sessionId" => sid.as_str(),
        "update" => obj! { "sessionUpdate" => "config_option_update", "configOptions" => arr![] },
    });
    let a = h.attach(Some(&p.client), &obj! { "sessionId" => sid.as_str() }).unwrap();
    assert_eq!(a.get("configOptions"), &full, "empty config_option_update overwrote known options");
    h.stop();

    // 2. Empty configOptions in set_config_option, load, apply_default_mode, apply_orchestrator_policy, and put_mode.
    let mut agent_env = platform::process_env();
    agent_env.insert("MOCK_MODES".into(), "claude".into());
    agent_env.insert("MOCK_ORCHESTRATOR".into(), "1".into());
    agent_env.insert("MOCK_EMPTY_CONFIG_REPLY".into(), "1".into());
    let h2 = Hub::new(HubOptions {
        id: "claude".into(), agent_command: node(), agent_args: vec![mock()], agent_env, log: Arc::new(|_| {}),
        home: std::env::temp_dir().to_string_lossy().into_owned(), locks: Locks::Off, idle_close_ms: 0,
        default_mode: Some("acceptEdits".into()), orchestrator: Some(false), ..Default::default()
    });
    h2.start_agent();
    let p2 = Phone::new(3);
    h2.add_client(&p2.client);

    // session/new runs apply_default_mode + apply_orchestrator_policy, both receiving configOptions: [].
    let r2 = h2.handle_call(Some(&p2.client), "session/new", obj! { "cwd" => "/tmp" }).unwrap();
    let sid2 = r2.get("sessionId").to_js_string();
    assert!(!r2.get("configOptions").items().is_empty(), "apply_default_mode / apply_orchestrator_policy wiped configOptions");
    assert_eq!(sessions::mode_option(r2.get("configOptions")).get("currentValue").as_str(), Some("acceptEdits"));
    assert_eq!(sessions::model_option(r2.get("configOptions")).get("currentValue").as_str(), Some("gemini-4-neon"));

    // session/set_config_option receiving configOptions: [] must keep full options with updated value.
    h2.handle_call(Some(&p2.client), "session/set_config_option", obj! { "sessionId" => sid2.as_str(), "configId" => "mode", "value" => "plan" }).unwrap();
    let a2 = h2.attach(Some(&p2.client), &obj! { "sessionId" => sid2.as_str() }).unwrap();
    assert!(!a2.get("configOptions").items().is_empty(), "set_config_option wiped configOptions");
    assert_eq!(sessions::mode_option(a2.get("configOptions")).get("currentValue").as_str(), Some("plan"));

    // put_mode (via follow_approve_all) receiving configOptions: [] must keep full options with updated value.
    {
        let mut st = h2.lock();
        let s = st.sessions.get_mut(&sid2).unwrap();
        s.mode_by_user = None;
        approve::set_mode_in(s, "default");
    }
    let followed = h2.follow_approve_all(&sid2, true, None).unwrap();
    assert!(matches!(followed, approve::Followed::On { .. }), "expected Followed::On, got {:?}", followed);
    let a3 = h2.attach(Some(&p2.client), &obj! { "sessionId" => sid2.as_str() }).unwrap();
    assert!(!a3.get("configOptions").items().is_empty(), "put_mode wiped configOptions");
    assert_eq!(sessions::mode_option(a3.get("configOptions")).get("currentValue").as_str(), Some("bypassPermissions"));

    // session/load receiving configOptions: [] must keep known options.
    {
        let mut st = h2.lock();
        st.sessions.get_mut(&sid2).unwrap().loaded = false;
    }
    let a4 = h2.attach(Some(&p2.client), &obj! { "sessionId" => sid2.as_str() }).unwrap();
    assert!(!a4.get("configOptions").items().is_empty(), "session/load wiped configOptions");
    h2.stop();
}


