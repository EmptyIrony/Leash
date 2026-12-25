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
    let row = |id: &str, prev: Option<&str>| { let mut v = obj! { "id" => id, "session" => "old-1", "state" => "running", "at" => rt::now_ms(), "text" => words.as_str() }; if let Some(p) = prev { v.set("prev", p); } v };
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
