//! A prompt runs once per id, whatever happens to the connection or the bridge between two sends of it (hub/sent.rs).

use super::*;

const TMP: &str = "/tmp";

fn phone(id: u64, device: &str) -> Phone { let p = Phone::new(id); p.client.set_prop("device", device); p }

fn msg(sid: &str, id: &str, text: &str) -> Value { obj! { "sessionId" => sid, "id" => id, "prompt" => vec![obj! { "type" => "text", "text" => text }] } }

fn send(h: &Hub, p: &Phone, m: Value) -> Value { h.handle_call(Some(&p.client), "session/prompt", m).unwrap() }

fn session(h: &Hub, p: &Phone) -> String { h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => TMP }).unwrap().get("sessionId").to_js_string() }

/// `alreadySent` and what became of the first.
fn became(r: &Value) -> String { assert_eq!(r.get("outcome").as_str(), Some("alreadySent"), "{}", r.to_json()); r.get("state").to_js_string() }

/// How often the message of this id is in the conversation.
fn shown(h: &Hub, sid: &str, id: &str) -> usize {
    h.events_after(sid, 0).iter().filter(|(_, u)| u.at(&["_meta", "leash", "promptId"]).as_str() == Some(id)).count()
}

fn asked(h: &Hub, p: &Phone, sid: &str, ids: &[&str]) -> Vec<String> {
    let a = h.attach(Some(&p.client), &obj! { "sessionId" => sid, "outbox" => ids.iter().map(|s| Value::from(*s)).collect::<Vec<_>>() }).unwrap();
    a.get("outbox").items().iter().map(|s| s.get("state").to_js_string()).collect()
}

fn restartable(dir: &str) -> Hub {
    let h = Hub::new(HubOptions {
        id: "agy".into(), agent_command: node(), agent_args: vec![mock()], log: Arc::new(|_| {}), home: TMP.into(),
        state_dir: Some(dir.into()), locks: Locks::Off, idle_close_ms: 0, ..Default::default()
    });
    h.start_agent();
    h
}

fn state_dir() -> String {
    let dir = std::env::temp_dir().join(format!("leash-sent-{}", crate::crypto::random_hex(6))).to_string_lossy().into_owned();
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

#[test]
fn the_same_id_runs_once() {
    let h = hub(&[]);
    let p = phone(1, "a");
    h.add_client(&p.client);
    let sid = session(&h, &p);
    assert_eq!(send(&h, &p, msg(&sid, "m1", "hello")).get("stopReason").as_str(), Some("end_turn"));
    assert_eq!(became(&send(&h, &p, msg(&sid, "m1", "hello"))), "done");
    // the same words under another id are another message
    assert_eq!(send(&h, &p, msg(&sid, "m2", "hello")).get("stopReason").as_str(), Some("end_turn"));
    assert_eq!((shown(&h, &sid, "m1"), shown(&h, &sid, "m2")), (1, 1));
    assert!(h.handle_call(Some(&p.client), "session/prompt", obj! { "sessionId" => sid.as_str(), "prompt" => arr![] }).is_err(), "an app's prompt has an id");
    h.stop();
}

#[test]
fn a_repeat_during_the_turn_and_from_the_queue() {
    let h = hub(&[]);
    let (p, other) = (phone(1, "a"), phone(2, "b"));
    h.add_client(&p.client);
    h.add_client(&other.client);
    let sid = session(&h, &p);
    let (h2, c2, m) = (h.clone(), p.client.clone(), msg(&sid, "m1", "slow one"));
    let first = rt::background("turn", move || h2.handle_call(Some(&c2), "session/prompt", m));
    p.wait_op("turn", |m| m.get("running").truthy());
    assert_eq!(became(&send(&h, &p, msg(&sid, "m1", "slow one"))), "running");
    assert_eq!(send(&h, &p, msg(&sid, "m2", "second")).get("outcome").as_str(), Some("queued"));
    // from whichever connection: the id is the message
    assert_eq!(became(&send(&h, &other, msg(&sid, "m2", "second"))), "queued");
    assert_eq!(p.wait_op("queue", |m| m.get("items").items().len() == 1).get("items").idx(0).get("promptId").as_str(), Some("m2"));
    assert_eq!(asked(&h, &other, &sid, &["m1", "m2", "m3"]), ["running", "queued", "unknown"]);
    first.wait().unwrap();
    p.wait_op("turn", |m| !m.get("running").truthy());
    assert_eq!(asked(&h, &p, &sid, &["m1", "m2"]), ["done", "done"]);
    assert_eq!((shown(&h, &sid, "m1"), shown(&h, &sid, "m2")), (1, 1));
    h.stop();
}

#[test]
fn a_steered_message_runs_once() {
    for agent in ["MOCK_STEERING", "MOCK_AGY_STEER"] {
        let h = hub(&[(agent, "1")]);
        let p = phone(1, "a");
        h.add_client(&p.client);
        let sid = session(&h, &p);
        let (h2, c2, m) = (h.clone(), p.client.clone(), msg(&sid, "m1", "slow one"));
        let first = rt::background("turn", move || h2.handle_call(Some(&c2), "session/prompt", m));
        p.wait_op("turn", |m| m.get("running").truthy());
        let mut steer = msg(&sid, "m2", "and this");
        steer.set("steer", true);
        assert_eq!(send(&h, &p, steer.clone()).get("outcome").as_str(), Some("steered"), "{agent}");
        became(&send(&h, &p, steer));
        first.wait().unwrap();
        p.wait_op("turn", |m| !m.get("running").truthy());
        assert_eq!((shown(&h, &sid, "m2"), asked(&h, &p, &sid, &["m2"])), (1, vec!["done".to_string()]), "{agent}");
        h.stop();
    }
}

#[test]
fn two_sends_at_once_are_one_message() {
    let h = hub(&[]);
    let (p, q) = (phone(1, "a"), phone(2, "a"));
    h.add_client(&p.client);
    h.add_client(&q.client);
    let sid = session(&h, &p);
    let both: Vec<_> = [&p, &q].into_iter().map(|x| {
        let (h, c, m) = (h.clone(), x.client.clone(), msg(&sid, "m1", "slow one"));
        rt::background("prompt", move || h.handle_call(Some(&c), "session/prompt", m).unwrap())
    }).collect();
    let got: Vec<Value> = both.into_iter().map(|d| d.wait()).collect();
    assert_eq!(got.iter().filter(|r| r.get("stopReason").as_str() == Some("end_turn")).count(), 1);
    assert_eq!(got.iter().filter(|r| r.get("outcome").as_str() == Some("alreadySent")).count(), 1);
    assert_eq!(shown(&h, &sid, "m1"), 1);
    h.stop();
}

#[test]
fn a_refused_message_may_be_sent_again() {
    let h = hub(&[]);
    let p = phone(1, "a");
    h.add_client(&p.client);
    assert_eq!(h.handle_call(Some(&p.client), "session/prompt", msg("old-1", "m1", "hi")).unwrap_err().code, -32004);
    assert_eq!(asked(&h, &p, "old-1", &["m1"]), ["unknown"]);
    assert_eq!(send(&h, &p, msg("old-1", "m1", "hi")).get("stopReason").as_str(), Some("end_turn"));
    h.stop();
}

#[test]
fn a_restart_between_two_sends() {
    let dir = state_dir();
    let h = restartable(&dir);
    let p = phone(1, "a");
    h.add_client(&p.client);
    h.attach(Some(&p.client), &obj! { "sessionId" => "old-1" }).unwrap();
    send(&h, &p, msg("old-1", "m1", "over"));
    let (h2, c2) = (h.clone(), p.client.clone());
    let turn = rt::background("turn", move || h2.handle_call(Some(&c2), "session/prompt", msg("old-1", "m2", "slow one")));
    p.wait_op("update", |m| m.at(&["update", "_meta", "leash", "promptId"]).as_str() == Some("m2"));
    send(&h, &p, msg("old-1", "m3", "waits"));
    rt::sleep_ms(200);
    // killed, not stopped: only what is on disk by now counts
    let kept = std::fs::read_to_string(h.sent_file().unwrap()).unwrap();
    h.stop();
    let _ = turn.wait();
    std::fs::write(h.sent_file().unwrap(), kept).unwrap();

    let h = restartable(&dir);
    let p = phone(2, "a");
    h.add_client(&p.client);
    // the mock agent keeps nothing across its restart, so nobody can say whether m2 got there: it is not run again
    assert_eq!(asked(&h, &p, "old-1", &["m1", "m2", "m3"]), ["done", "unsure", "unknown"]);
    assert_eq!(became(&send(&h, &p, msg("old-1", "m2", "slow one"))), "unsure");
    assert_eq!(send(&h, &p, msg("old-1", "m3", "waits")).get("stopReason").as_str(), Some("end_turn"));
    assert_eq!((shown(&h, "old-1", "m2"), shown(&h, "old-1", "m3")), (0, 1));
    h.stop();

    // and one that is in the conversation the agent kept did arrive
    let words = crate::hub::undo::prompt_hash("hello from the desktop");
    let row = |id: &str, prev: Option<&str>| { let mut v = obj! { "id" => id, "session" => "old-1", "state" => "running", "at" => rt::now_ms(), "text" => words.as_str(), "turns" => prev.map_or(0, |_| 1), "same" => 0 }; if let Some(p) = prev { v.set("prev", p); } v };
    std::fs::write(h.sent_file().unwrap(), Value::Array(vec![row("m4", None), row("m5", Some("another"))]).to_json()).unwrap();
    let h = restartable(&dir);
    h.add_client(&p.client);
    assert_eq!(asked(&h, &p, "old-1", &["m4", "m5"]), ["done", "unsure"], "the same words after another turn are not it");
    h.stop();
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn a_message_sent_late_only_fits_the_conversation_its_user_saw() {
    let h = hub(&[]);
    let (p, other) = (phone(1, "a"), phone(2, "b"));
    h.add_client(&p.client);
    h.add_client(&other.client);
    let basis = |a: &Value| obj! { "epoch" => a.get("epoch").clone(), "seq" => a.get("lastSeq").clone() };
    let late = |id: &str, after: &Value| { let mut m = msg("old-1", id, "late"); m.set("after", after.clone()); m };
    let ran = |r: Value| r.get("stopReason").as_str() == Some("end_turn");
    let moved = |r: Value| r.get("outcome").as_str() == Some("movedOn");
    let attach = || h.attach(Some(&p.client), &obj! { "sessionId" => "old-1" }).unwrap();
    // closed for being idle and loaded again: another log, the same conversation
    let seen = basis(&attach());
    h.lock().sessions.get_mut("old-1").unwrap().loaded = false;
    assert_ne!(attach().get("epoch"), seen.get("epoch"));
    assert!(ran(send(&h, &p, late("m1", &seen))));
    // the user's own next message does not count, someone else's does
    let seen = basis(&attach());
    assert!(ran(send(&h, &p, late("m2", &seen))));
    assert!(ran(send(&h, &p, late("m3", &seen))));
    assert!(ran(send(&h, &other, msg("old-1", "m4", "from the other one"))));
    assert!(moved(send(&h, &p, late("m5", &seen))));
    assert_eq!((asked(&h, &p, "old-1", &["m5"]), shown(&h, "old-1", "m5")), (vec!["unknown".to_string()], 0));
    // sent by the user, who has seen it now
    assert!(ran(send(&h, &p, msg("old-1", "m5", "late"))));
    // a log the bridge does not know (it restarted, say): it cannot tell
    assert!(moved(send(&h, &p, late("m6", &obj! { "epoch" => "gone", "seq" => 3 }))));
    // nor can it for one written before the app had seen anything of the conversation
    assert!(moved(send(&h, &p, late("m6", &obj! { "epoch" => "", "seq" => 0 }))));
    h.stop();
}

#[test]
fn a_discarded_message_never_runs() {
    let h = hub(&[]);
    let p = phone(1, "a");
    h.add_client(&p.client);
    let sid = session(&h, &p);
    let unsend = |id: &str| h.handle_call(Some(&p.client), "bridge/unsend", obj! { "sessionId" => sid.as_str(), "id" => id }).unwrap().get("state").to_js_string();
    // discarded before a slow connection brought it
    assert_eq!(unsend("m1"), "dropped");
    assert_eq!(became(&send(&h, &p, msg(&sid, "m1", "no"))), "dropped");
    let (h2, c2, m) = (h.clone(), p.client.clone(), msg(&sid, "m2", "slow one"));
    let turn = rt::background("turn", move || h2.handle_call(Some(&c2), "session/prompt", m));
    p.wait_op("turn", |m| m.get("running").truthy());
    send(&h, &p, msg(&sid, "m3", "waits"));
    assert_eq!((unsend("m2"), unsend("m3")), ("running".to_string(), "dropped".to_string()));
    // taken back from the queue, and put in again
    let q = send(&h, &p, msg(&sid, "m4", "waits too"));
    let it = h.unqueue(&obj! { "sessionId" => sid.as_str(), "id" => q.get("id").clone() }).unwrap();
    assert_eq!(became(&send(&h, &p, msg(&sid, "m4", "waits too"))), "dropped");
    h.requeue(Some(&p.client), &obj! { "sessionId" => sid.as_str(), "id" => it.get("id").clone(), "prompt" => it.get("prompt").clone() }).unwrap();
    assert_eq!(became(&send(&h, &p, msg(&sid, "m4", "waits too"))), "queued");
    turn.wait().unwrap();
    p.wait_op("turn", |m| !m.get("running").truthy());
    assert_eq!((shown(&h, &sid, "m1"), shown(&h, &sid, "m3"), shown(&h, &sid, "m4")), (0, 0, 1));
    h.stop();
}

#[test]
fn a_command_runs_once_and_a_late_stop_stops_nothing() {
    let h = hub(&[]);
    let p = phone(1, "a");
    h.add_client(&p.client);
    let sid = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => std::env::temp_dir().to_string_lossy().into_owned() }).unwrap().get("sessionId").to_js_string();
    let run = || h.handle_call(Some(&p.client), "bridge/shell", obj! { "sessionId" => sid.as_str(), "id" => "c1", "command" => "echo once" });
    run().unwrap();
    assert_eq!(run().unwrap_err().code, -32024);
    assert_eq!(asked(&h, &p, &sid, &["c1"]), ["done"]);
    p.wait_op("turn", |m| !m.get("running").truthy());
    let (h2, c2, m) = (h.clone(), p.client.clone(), msg(&sid, "m1", "slow one"));
    let turn = rt::background("turn", move || h2.handle_call(Some(&c2), "session/prompt", m));
    p.wait_op("update", |m| m.at(&["update", "_meta", "leash", "promptId"]).as_str() == Some("m1"));
    let started = p.wait_op("turn", |m| m.get("running").truthy() && m.get("startedAt").as_u64() == Some(h.session_view(&sid).unwrap().turn_start));
    h.handle_call(Some(&p.client), "session/cancel", obj! { "sessionId" => sid.as_str(), "turnStartedAt" => 1 }).unwrap();
    assert!(h.is_busy(&sid));
    h.handle_call(Some(&p.client), "session/cancel", obj! { "sessionId" => sid.as_str(), "turnStartedAt" => started.get("startedAt").clone() }).unwrap();
    assert_eq!(turn.wait().unwrap().get("stopReason").as_str(), Some("cancelled"));
    h.stop();
}

#[test]
fn an_answer_from_before_a_restart_finds_no_request() {
    let key = || {
        let h = hub(&[]);
        let p = phone(1, "a");
        h.add_client(&p.client);
        let sid = session(&h, &p);
        let (h2, c2, m) = (h.clone(), p.client.clone(), msg(&sid, "m1", "please edit it"));
        let turn = rt::background("turn", move || h2.handle_call(Some(&c2), "session/prompt", m));
        let key = p.wait_op("request", |_| true).get("key").to_js_string();
        (h, turn, key)
    };
    let (old, old_turn, first) = key();
    old.stop();
    let _ = old_turn.wait();
    let (h, turn, second) = key();
    assert!(first.starts_with("agy:") && second.starts_with("agy:") && first != second);
    assert_eq!(h.reply(None, &first, obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => "allow" } }, Value::Null).unwrap_err().code, -32002);
    assert_eq!(h.pending_items().len(), 1);
    h.stop();
    let _ = turn.wait();
}

/// `hub` as one that is killed: what it and its `turn` do while stopping does not reach the file.
fn killed(h: Hub, turn: Option<rt::Deferred<RpcResult>>) {
    let file = h.sent_file().unwrap();
    let kept = std::fs::read(&file).ok();
    h.stop();
    if let Some(turn) = turn { let _ = turn.wait(); }
    match kept { Some(k) => std::fs::write(&file, k).unwrap(), None => { let _ = std::fs::remove_file(&file); } }
}

#[test]
fn a_message_put_back_in_the_queue_is_not_dropped_after_a_restart() {
    let dir = state_dir();
    let h = restartable(&dir);
    let p = phone(1, "a");
    h.add_client(&p.client);
    h.attach(Some(&p.client), &obj! { "sessionId" => "old-1" }).unwrap();
    let (h2, c2) = (h.clone(), p.client.clone());
    let turn = rt::background("turn", move || h2.handle_call(Some(&c2), "session/prompt", msg("old-1", "m1", "slow one")));
    p.wait_op("turn", |m| m.get("running").truthy());
    let q = send(&h, &p, msg("old-1", "m2", "waits"));
    let it = h.unqueue(&obj! { "sessionId" => "old-1", "id" => q.get("id").clone() }).unwrap();
    h.requeue(Some(&p.client), &obj! { "sessionId" => "old-1", "id" => it.get("id").clone(), "prompt" => it.get("prompt").clone() }).unwrap();
    killed(h, Some(turn));
    let h = restartable(&dir);
    h.add_client(&p.client);
    // it never ran: the app that kept it sends it again
    assert_eq!(asked(&h, &p, "old-1", &["m2"]), ["unknown"]);
    h.stop();
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn a_lost_record_never_says_that_a_message_did_not_run() {
    let dir = state_dir();
    let start = || { let h = restartable(&dir); let p = phone(1, "a"); h.add_client(&p.client); (h, p) };
    let file = { let (h, p) = start(); let f = h.sent_file().unwrap(); assert_eq!(asked(&h, &p, "old-1", &["m1"]), ["unknown"], "no file yet: nothing was sent"); h.stop(); f };
    for broken in ["", "[{\"id\":\"m1\",\"sess", "{}", "[{\"id\":\"m1\"}]"] {
        std::fs::write(&file, broken).unwrap();
        let (h, p) = start();
        assert_eq!(asked(&h, &p, "old-1", &["m1"]), ["unsure"], "{broken}");
        // what is sent now runs, and the file it makes still says that something is missing
        assert_eq!(send(&h, &p, msg("old-1", "m2", "new")).get("stopReason").as_str(), Some("end_turn"));
        h.stop();
        let (h, p) = start();
        assert_eq!(asked(&h, &p, "old-1", &["m1", "m2"]), ["unsure", "done"], "{broken}");
        h.stop();
    }
    // a file that cannot be written: the old one must not speak for a message it lacks
    std::fs::remove_file(&file).unwrap();
    let (h, p) = start();
    h.attach(Some(&p.client), &obj! { "sessionId" => "old-1" }).unwrap();
    send(&h, &p, msg("old-1", "m3", "written"));
    std::fs::create_dir(format!("{file}.new")).unwrap();
    send(&h, &p, msg("old-1", "m4", "not written"));
    killed(h, None);
    let (h, p) = start();
    assert_eq!(asked(&h, &p, "old-1", &["m4"]), ["unsure"]);
    // written as soon as it can be, with all that is known
    send(&h, &p, msg("old-1", "m5", "not written either"));
    std::fs::remove_dir(format!("{file}.new")).unwrap();
    h.save_sent();
    killed(h, None);
    let (h, p) = start();
    assert_eq!(asked(&h, &p, "old-1", &["m5"]), ["done"]);
    h.stop();
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn the_same_words_twice_are_not_taken_for_an_arrival() {
    let dir = state_dir();
    let hash = crate::hub::undo::prompt_hash("go on");
    let row = |id: &str, turns: u64, same: u64| obj! { "id" => id, "session" => "old-1", "state" => "running", "at" => rt::now_ms(), "text" => hash.as_str(), "prev" => hash.as_str(), "turns" => turns, "same" => same };
    let h = restartable(&dir);
    let file = h.sent_file().unwrap();
    h.stop();
    std::fs::write(&file, Value::Array(vec![row("third", 3, 1), row("fourth", 4, 2)]).to_json()).unwrap();
    let h = restartable(&dir);
    let p = phone(1, "a");
    h.add_client(&p.client);
    h.attach(Some(&p.client), &obj! { "sessionId" => "old-1" }).unwrap();
    // "hello from the desktop", then these: the last two each come after the same words
    for id in ["a", "b"] { send(&h, &p, msg("old-1", id, "go on")); }
    // a conversation so long that its start is in the archive still counts its turns
    let step = |n: u64| obj! { "sessionUpdate" => "tool_call", "toolCallId" => format!("t{n}"), "title" => "step", "status" => "completed" };
    { let mut st = h.lock(); let mut n = 0; while !st.sessions.get("old-1").unwrap().trimmed { h.record(&mut st, "old-1", step(n)); n += 1; } }
    send(&h, &p, msg("old-1", "c", "go on"));
    assert_eq!(asked(&h, &p, "old-1", &["third", "fourth"]), ["done", "unsure"]);
    let saved = crate::json::parse(&std::fs::read_to_string(&file).unwrap()).unwrap();
    let kept = |id: &str| { let v = saved.items().iter().find(|v| v.get("id").as_str() == Some(id)).unwrap().clone(); (v.get("turns").as_u64(), v.get("same").as_u64()) };
    assert_eq!((kept("a"), kept("b"), kept("c")), ((Some(1), Some(0)), (Some(2), Some(0)), (Some(3), Some(1))));
    h.stop();
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn a_message_the_agent_stopped_on_is_not_done() {
    let dir = state_dir();
    let h = restartable(&dir);
    let p = phone(1, "a");
    h.add_client(&p.client);
    h.attach(Some(&p.client), &obj! { "sessionId" => "old-1" }).unwrap();
    let (h2, c2) = (h.clone(), p.client.clone());
    let turn = rt::background("turn", move || h2.handle_call(Some(&c2), "session/prompt", msg("old-1", "m1", "slow one")));
    p.wait_op("update", |m| m.at(&["update", "_meta", "leash", "promptId"]).as_str() == Some("m1"));
    let agent = h.lock().agent.clone().unwrap();
    agent.stop();
    assert!(turn.wait().is_err());
    for _ in 0..600 { if h.agent_state() == "ready" { break; } rt::sleep_ms(100); }
    // the conversation as the agent kept it lacks the message
    assert_eq!(asked(&h, &p, "old-1", &["m1"]), ["unsure"]);
    h.stop();
    let _ = std::fs::remove_dir_all(&dir);
}

/// The bridge knows that the agent is gone before anyone hears it from a call: what a client asks then is not judged by
/// the conversation as it was with that agent.
#[test]
fn nobody_hears_of_the_exit_before_the_bridge_knows() {
    let dir = state_dir();
    let h = restartable(&dir);
    let p = phone(1, "a");
    h.add_client(&p.client);
    h.attach(Some(&p.client), &obj! { "sessionId" => "old-1" }).unwrap();
    let turn: Arc<std::sync::OnceLock<rt::Deferred<RpcResult>>> = Default::default();
    let early: Arc<Mutex<Vec<String>>> = Default::default();
    // the same agent again, with its exit held up on the way to the hub while a client looks
    let (agent, generation) = {
        let mut st = h.lock();
        st.agent_gen += 1;
        let generation = st.agent_gen;
        let (h2, p2, turn2, early2) = (h.clone(), phone(2, "a"), turn.clone(), early.clone());
        let sink: crate::acp::EventSink = Arc::new(move |e| {
            if matches!(e, crate::acp::AcpEvent::Exit { .. }) {
                let agent = h2.lock().agent.clone().unwrap();
                if agent.waiting() == 0 {
                    let _ = turn2.get().unwrap().wait();
                    early2.lock().unwrap().extend(asked(&h2, &p2, "old-1", &["m1"]));
                }
                if agent.notify("x", obj! {}).is_err() { early2.lock().unwrap().push("a call made now fails".into()); }
            }
            h2.on_agent_event(generation, e);
        });
        let agent = crate::acp::AcpProcess::start(crate::acp::AcpSpawn { command: &st.agent_command, args: &st.agent_args, cwd: None, env: &st.agent_env, log: Arc::new(|_| {}) }, sink);
        (st.agent.replace(agent.clone()).unwrap(), generation)
    };
    agent.stop();   // the first one; its exit is of an older start
    let (h2, c2) = (h.clone(), p.client.clone());
    assert!(turn.set(rt::background("turn", move || h2.handle_call(Some(&c2), "session/prompt", msg("old-1", "m1", "slow one")))).is_ok());
    p.wait_op("update", |m| m.at(&["update", "_meta", "leash", "promptId"]).as_str() == Some("m1"));
    let agent = { let st = h.lock(); assert_eq!(st.agent_gen, generation); st.agent.clone().unwrap() };
    while agent.waiting() == 0 { rt::sleep_ms(5); }
    agent.stop();
    assert!(turn.get().unwrap().wait().is_err());
    assert_eq!(*early.lock().unwrap(), Vec::<String>::new(), "told while the hub still had the agent");
    { let st = h.lock(); assert!(st.agent.is_none() && !st.sessions.get("old-1").unwrap().loaded); }
    h.stop();
    let _ = std::fs::remove_dir_all(&dir);
}

/// It goes while it is asked to take a message into a turn, and that turn is over: the message is on screen, but may not
/// have arrived.
#[test]
fn a_message_the_agent_left_with_is_not_running_for_ever() {
    let h = hub(&[]);
    let p = phone(1, "a");
    h.add_client(&p.client);
    let sid = session(&h, &p);
    send(&h, &p, msg(&sid, "m1", "hello"));
    let mut it = { let mut st = h.lock(); h.queue_item(&mut st, msg(&sid, "m2", "and this").get("prompt").items().to_vec(), None) };
    (it.prompt_id, it.echoed) = (Some("m2".into()), true);
    {
        let mut st = h.lock();
        st.sent.insert("m2", &sid, false, protocol::PromptState::Running);
        st.agent_state = "down";
    }
    assert!(h.run_turn(&sid, vec![it], obj! { "sessionId" => sid.as_str() }, false).is_err());
    assert_eq!(h.sent_state(&mut h.lock(), "m2"), protocol::PromptState::Unsure);
    h.stop();
}

#[test]
fn a_prompt_that_is_called_off_leaves_the_queue_alone() {
    let h = hub(&[]);
    let p = phone(1, "a");
    h.add_client(&p.client);
    let sid = session(&h, &p);
    let (h2, c2, m) = (h.clone(), p.client.clone(), msg(&sid, "m0", "slow one"));
    let turn = rt::background("turn", move || h2.handle_call(Some(&c2), "session/prompt", m));
    p.wait_op("update", |m| m.at(&["update", "_meta", "leash", "promptId"]).as_str() == Some("m0"));
    assert_eq!(send(&h, &p, msg(&sid, "m1", "the user's")).get("outcome").as_str(), Some("queued"));
    h.handle_call(None, "session/cancel", obj! { "sessionId" => sid.as_str() }).unwrap();
    turn.wait().unwrap();
    let queued = || h.attach(None, &obj! { "sessionId" => sid.as_str() }).unwrap().get("queue").items().iter().map(|q| q.get("promptId").to_js_string()).collect::<Vec<_>>();
    let own = |text: &str| obj! { "sessionId" => sid.as_str(), "prompt" => vec![obj! { "type" => "text", "text" => text }] };
    assert_eq!(queued(), ["m1"]);
    let cancel = rt::Cancel::new();
    let (h2, own2, cancel2) = (h.clone(), own("a slow project prompt"), cancel.clone());
    let turn = rt::background("project", move || h2.prompt_cancellable(None, own2, Some(&cancel2)));
    p.wait_op("update", |m| m.at(&["update", "content", "text"]).as_str() == Some("a slow project prompt"));
    cancel.cancel();
    assert_eq!(turn.wait().unwrap().get("stopReason").as_str(), Some("cancelled"));
    assert_eq!((queued(), shown(&h, &sid, "m1")), (vec!["m1".to_string()], 0));
    // one that runs is followed by it
    h.prompt_cancellable(None, own("another"), Some(&rt::Cancel::new())).unwrap();
    for _ in 0..100 { if asked(&h, &p, &sid, &["m1"]) == ["done"] { break; } rt::sleep_ms(50); }
    assert_eq!((queued().len(), shown(&h, &sid, "m1")), (0, 1));
    h.stop();
}

#[test]
fn messages_that_waited_wait_again_when_there_is_no_agent() {
    let h = hub(&[]);
    let p = phone(1, "a");
    h.add_client(&p.client);
    let sid = session(&h, &p);
    let (h2, c2, m) = (h.clone(), p.client.clone(), msg(&sid, "m1", "slow one"));
    let turn = rt::background("turn", move || h2.handle_call(Some(&c2), "session/prompt", m));
    p.wait_op("turn", |m| m.get("running").truthy());
    send(&h, &p, msg(&sid, "m2", "waits"));
    h.handle_call(None, "session/cancel", obj! { "sessionId" => sid.as_str() }).unwrap();
    turn.wait().unwrap();
    let items = { let mut st = h.lock(); let items = h.take_queue(&mut st, &sid); st.agent_state = "down"; items };
    assert!(h.run_turn(&sid, items, obj! { "sessionId" => sid.as_str() }, false).is_err());
    let waits: Vec<String> = h.lock().sessions.get(&sid).unwrap().queue.iter().filter_map(|q| q.prompt_id.clone()).collect();
    assert_eq!(waits, ["m2"]);
    h.stop();
}

#[test]
fn the_end_of_a_turn_does_not_vouch_for_a_message_still_on_its_way_into_it() {
    let h = hub(&[("MOCK_STEERING", "1")]);
    let p = phone(1, "a");
    h.add_client(&p.client);
    let sid = session(&h, &p);
    let (h2, c2, m) = (h.clone(), p.client.clone(), msg(&sid, "m1", "slow one"));
    let turn = rt::background("turn", move || h2.handle_call(Some(&c2), "session/prompt", m));
    p.wait_op("turn", |m| m.get("running").truthy());
    let mut steer = msg(&sid, "m2", "and this");
    steer.set("steer", true);
    assert_eq!(send(&h, &p, steer).get("outcome").as_str(), Some("steered"));
    let item = { let mut st = h.lock(); let mut it = h.queue_item(&mut st, vec![], None); it.prompt_id = Some("m2".into()); [it] };
    // as if the agent had not answered yet
    { let mut st = h.lock(); h.sent_steering(&mut st, &item, true); h.sent_done(&mut st, &sid); }
    assert_eq!(asked(&h, &p, &sid, &["m1", "m2"]), ["done", "running"]);
    { let mut st = h.lock(); h.sent_steering(&mut st, &item, false); }
    turn.wait().unwrap();
    assert_eq!(asked(&h, &p, &sid, &["m2"]), ["done"]);
    h.stop();
}
