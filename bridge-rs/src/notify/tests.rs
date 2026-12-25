//! A port of the Node bridge's notify.test.mjs (the parts that are the notifier's own).

use super::*;
use crate::client::Client;
use crate::json::{self, Map};
use crate::net::HttpResponse;
use std::collections::HashMap;
use std::sync::Mutex;

// wide enough that a slow CI runner (macOS) does not cross a grace while the test checks that nothing went yet
const AWAY: u64 = 500;
const GRACE: u64 = 200;
/// what a wait past a grace adds, for the timer and the push's own thread
const SLACK: u64 = 100;

#[derive(Default)]
struct FakeHub { sessions: Mutex<HashMap<String, SessionView>>, pending: Mutex<HashMap<String, Option<u64>>> }

impl Watched for FakeHub {
    fn id(&self) -> String { "claude".into() }
    fn label(&self) -> String { "Claude Code".into() }
    fn session(&self, id: &str) -> Option<SessionView> { self.sessions.lock().unwrap().get(id).cloned() }
    fn pending_noticed(&self, key: &str) -> Option<Option<u64>> { self.pending.lock().unwrap().get(key).cloned() }
}

struct Rig { n: Arc<BarkNotifier>, hub: Arc<FakeHub>, sent: Arc<Mutex<Vec<Value>>>, logs: Arc<Mutex<Vec<String>>> }

fn client(seen: u64, background: bool, desk: bool) -> ClientRef {
    let c = Client::new(1, Box::new(|_| {}), Map::new());
    c.set_prop("lastSeen", seen); c.set_prop("background", background); c.set_prop("desk", desk);
    c
}

fn rig(bark: Value, clients: Vec<ClientRef>, status: u16) -> Rig {
    let sent = Arc::new(Mutex::new(Vec::new()));
    let logs = Arc::new(Mutex::new(Vec::new()));
    let s2 = sent.clone();
    let fetch: FetchFn = Arc::new(move |r: HttpRequest| {
        let mut m = json::parse(r.body.as_deref().unwrap()).unwrap();
        m.set("endpoint", r.url.as_str());
        s2.lock().unwrap().push(m);
        Ok(HttpResponse { status, ..Default::default() })
    });
    let mut raw = obj! { "key" => "SECRETKEY" };
    raw.obj_mut().extend(bark.as_object().unwrap());
    let l2 = logs.clone();
    let n = BarkNotifier::with_timing(bark_settings(&raw).unwrap().unwrap(), Arc::new(move || clients.clone()), fetch, Arc::new(move |m| l2.lock().unwrap().push(m)), AWAY, GRACE, 1000);
    let hub = Arc::new(FakeHub::default());
    hub.sessions.lock().unwrap().insert("s1".into(), SessionView { session_id: "s1".into(), cwd: Some("/x/proj".into()), title: "Fix the parser".into(), running: false, last_stop_reason: None, turn_start: 0, turn_ended_at: None, end_noticed_at: None, turn_seq: 0, loaded: true, queue_ids: vec![], error: None, agent_gone: false, last_seq: 0 });
    Rig { n, hub, sent, logs }
}

impl Rig {
    fn watched(&self) -> Arc<dyn Watched> { self.hub.clone() }
    fn ask(&self, key: &str) {
        self.hub.pending.lock().unwrap().insert(key.into(), None);
        let p = obj! { "key" => key, "method" => "session/request_permission", "sessionId" => "s1", "params" => obj! { "toolCall" => obj! { "title" => "rm -rf build" } } };
        self.n.on_event(&self.watched(), &HubEvent::Attention(p));
    }
    fn end_turn(&self, reason: &str, ms: u64) {
        let s = {
            let mut m = self.hub.sessions.lock().unwrap();
            let s = m.get_mut("s1").unwrap();
            s.last_stop_reason = Some(reason.into()); s.turn_start = 1000; s.turn_ended_at = Some(1000 + ms); s.running = false;
            s.clone()
        };
        self.n.on_event(&self.watched(), &HubEvent::TurnEnd(s));
    }
    fn sent(&self) -> Vec<Value> { rt::sleep_ms(50); self.sent.lock().unwrap().clone() }
}

#[test]
fn settings_are_off_unless_a_key_is_set_with_defaults() {
    for raw in ["null", "\"x\"", "42", "{}", "{\"key\":\"\"}", "{\"key\":5}"] { assert!(bark_settings(&json::parse(raw).unwrap()).unwrap().is_none()); }
    let s = bark_settings(&obj! { "key" => " k ", "server" => "https://bark.example/" }).unwrap().unwrap();
    assert_eq!((s.key.as_str(), s.server.as_str(), s.always, s.detail, s.url.is_none()), ("k", "https://bark.example", false, false, true));
    assert_eq!(bark_settings(&obj! { "key" => "k", "url" => "leash://custom" }).unwrap().unwrap().url.as_deref(), Some("leash://custom"));
    assert_eq!(bark_settings(&obj! { "key" => "k" }).unwrap().unwrap().server, "https://api.day.app");
}

#[test]
fn parse_bark_arg_takes_a_key_or_the_bark_app_url() {
    assert_eq!(parse_bark_arg("abc", None).unwrap(), ("abc".into(), None));
    assert_eq!(parse_bark_arg("https://api.day.app/abc/", None).unwrap(), ("abc".into(), Some("https://api.day.app".into())));
    assert_eq!(parse_bark_arg("https://api.day.app/abc/title/body", Some("https://mine")).unwrap(), ("abc".into(), Some("https://mine".into())));
    assert!(parse_bark_arg("", None).is_err());
    assert!(parse_bark_arg("https://api.day.app/", None).is_err());
}

#[test]
fn a_request_with_nobody_connected_pushes_at_once_without_titles_by_default() {
    let r = rig(obj! {}, vec![], 200);
    r.ask("claude:r1");
    let sent = r.sent();
    assert_eq!(sent.len(), 1);
    let m = &sent[0];
    assert_eq!(m.get("endpoint").as_str(), Some("https://api.day.app/push"));
    assert_eq!(m.get("url").as_str(), Some("leash://open"));
    assert_eq!(m.get("device_key").as_str(), Some("SECRETKEY"));
    assert_eq!(m.get("title").as_str(), Some("Claude Code 需要批准"));
    assert_eq!(m.get("level").as_str(), Some("timeSensitive"));
    assert_eq!(m.get("group").as_str(), Some("Claude Code"));
    assert!(!m.to_json().contains("rm -rf") && !m.to_json().contains("Fix the parser"));
}

#[test]
fn with_detail_the_payload_carries_the_conversation_and_the_titles() {
    let r = rig(obj! { "detail" => true }, vec![], 200);
    r.ask("claude:r1");
    r.end_turn("end_turn", 1000);
    let sent = r.sent();
    assert_eq!(sent.len(), 2);
    // each push goes out on a thread of its own, so they can arrive in either order
    let ask = sent.iter().find(|m| m.get("body").str_or_empty().contains("rm -rf")).expect("the request's push");
    assert_eq!(ask.get("body").as_str(), Some("Fix the parser · rm -rf build"));
    for m in &sent { assert_eq!(m.get("url").as_str(), Some("leash://session?id=s1&agent=claude")); }
    let fixed = rig(obj! { "detail" => true, "url" => "leash://open" }, vec![], 200);
    fixed.ask("claude:r1");
    assert_eq!(fixed.sent()[0].get("url").as_str(), Some("leash://open"));
    assert!(r.n.test());
    assert_eq!(r.sent.lock().unwrap().last().unwrap().get("url").as_str(), Some("leash://open"));
}

#[test]
fn phone_on_screen_no_push_while_it_pings_a_push_once_it_goes_quiet() {
    let live = client(rt::now_ms(), false, false);
    let r = rig(obj! {}, vec![live.clone()], 200);
    r.ask("claude:r1");
    let l2 = live.clone();
    let ping = rt::set_interval(10, move || l2.set_prop("lastSeen", rt::now_ms()));
    rt::sleep_ms(AWAY + SLACK);
    rt::clear_timer(ping);
    assert!(r.sent().is_empty(), "app was in the foreground");
    live.set_prop("lastSeen", rt::now_ms());
    r.ask("claude:r2");
    assert!(r.sent().is_empty());
    rt::sleep_ms(AWAY + SLACK);
    assert_eq!(r.sent().len(), 1);
}

#[test]
fn a_leash_in_the_background_gets_a_short_grace_unless_it_alerted_itself() {
    let bg = client(0, true, false);
    let r = rig(obj! {}, vec![bg.clone()], 200);
    r.ask("claude:r1");
    assert!(r.sent().is_empty(), "waits for bridge/noticed");
    rt::sleep_ms(GRACE + SLACK);
    assert_eq!(r.sent().len(), 1);
    r.ask("claude:r2");
    r.hub.pending.lock().unwrap().insert("claude:r2".into(), Some(rt::now_ms()));
    rt::sleep_ms(GRACE + SLACK);
    assert_eq!(r.sent().len(), 1, "the phone alerted itself");
    r.end_turn("end_turn", 1000);
    rt::sleep_ms(GRACE + SLACK);
    assert_eq!(r.sent().len(), 2, "turn end still reaches Bark");
    bg.set_prop("lastSeen", rt::now_ms());   // a stale lastSeen on a background client never counts as on screen
    r.end_turn("end_turn", 1000);
    rt::sleep_ms(GRACE + SLACK);
    assert_eq!(r.sent().len(), 3);
    // the phone posted this turn end itself
    let now = rt::now_ms();
    r.end_turn("end_turn", 1000);
    { let mut m = r.hub.sessions.lock().unwrap(); let s = m.get_mut("s1").unwrap(); s.turn_ended_at = Some(now); s.end_noticed_at = Some(now + 1); }
    rt::sleep_ms(GRACE + SLACK);
    assert_eq!(r.sent().len(), 3, "noticed turn end is not pushed again");
}

#[test]
fn a_request_answered_meanwhile_or_noticed_is_not_pushed_and_always_pushes_anyway() {
    let r = rig(obj! {}, vec![client(rt::now_ms(), false, false)], 200);
    r.ask("a");
    r.hub.pending.lock().unwrap().remove("a");
    r.ask("b");
    r.hub.pending.lock().unwrap().insert("b".into(), Some(rt::now_ms()));
    rt::sleep_ms(AWAY + SLACK);
    assert!(r.sent().is_empty());
    let always = rig(obj! { "when" => "always" }, vec![client(rt::now_ms(), false, false)], 200);
    always.ask("a");
    assert_eq!(always.sent().len(), 1);
}

#[test]
fn turn_end_finished_or_error_pushed_with_duration_stop_and_continued_turns_are_not() {
    let r = rig(obj! {}, vec![], 200);
    r.end_turn("end_turn", 125000);
    let s = r.sent();
    assert_eq!(s[0].get("title").as_str(), Some("Claude Code 完成了"));
    assert_eq!(s[0].get("body").as_str(), Some("用时 2 分 5 秒"));
    assert_eq!(s[0].get("level").as_str(), Some("active"));
    r.end_turn("error", 4000);
    assert_eq!(r.sent()[1].get("title").as_str(), Some("Claude Code 出错了"));
    r.end_turn("cancelled", 1000);
    assert_eq!(r.sent().len(), 2);
    // a queued message went on right after (the hub has flushed it by the time the notifier looks)
    let view = r.hub.session("s1").unwrap();
    r.hub.sessions.lock().unwrap().get_mut("s1").unwrap().running = true;
    r.n.on_event(&r.watched(), &HubEvent::TurnEnd(view));
    assert_eq!(r.sent().len(), 2);
    r.end_turn("max_tokens", 1000);
    let s = r.sent();
    assert_eq!(s[2].get("title").as_str(), Some("Claude Code 停下了"));
    assert!(s[2].get("body").str_or_empty().contains("max_tokens"));
    let en = rig(obj! { "lang" => "en" }, vec![], 200);
    en.ask("x");
    assert_eq!(en.sent()[0].get("title").as_str(), Some("Claude Code needs approval"));
}

#[test]
fn push_failures_are_false_and_logged_without_the_key() {
    let r500 = rig(obj! {}, vec![], 500);
    assert!(!r500.n.push("t", "b", "active", "Leash", None));
    let logs = Arc::new(Mutex::new(Vec::<String>::new()));
    let l2 = logs.clone();
    let n = BarkNotifier::new(bark_settings(&obj! { "key" => "SECRETKEY" }).unwrap().unwrap(), Arc::new(Vec::new), Arc::new(|_| Err("getaddrinfo ENOTFOUND".into())), Arc::new(move |m| l2.lock().unwrap().push(m)));
    assert!(!n.push("t", "b", "active", "Leash", None));
    let all: Vec<String> = logs.lock().unwrap().iter().chain(r500.logs.lock().unwrap().iter()).cloned().collect();
    assert!(all.iter().any(|l| l.contains("HTTP 500")) && all.iter().any(|l| l.contains("ENOTFOUND")));
    assert!(!all.iter().any(|l| l.contains("SECRETKEY")));
}

#[test]
fn bark_encrypt_matches_barks_own_docs_and_bad_keys_fail_closed() {
    let j = r#"{"body": "test", "sound": "birdsong"}"#;
    assert_eq!(bark_encrypt(j, "1234567890123456", "1234567890123456").unwrap(), "+aPt5cwN9GbTLLSFri60l3h1X00u/9j1FENfWiTxhNHVLGU+XoJ15JJG5W/d/yf0");
    assert_eq!(bark_encrypt(j, "1234567890123456", "1111111111111111").unwrap(), "d3QhjQjP5majvNt5CjsvFWwqqj2gKl96RFj5OO+u6ynTt7lkyigDYNA3abnnCLpr");
    for k in [Value::from("short"), "x".repeat(20).into(), "é".repeat(16).into(), "a bcccccccccccccc".into(), 42.into(), Value::object()] {
        assert!(bark_settings(&obj! { "key" => "k", "encrypt" => k }).err().unwrap().contains("16, 24 or 32"));
    }
    let g = new_cipher_key();
    assert_eq!(g.len(), 32);
    assert!(valid_cipher_key(&g.as_str().into()));
    assert!(bark_settings(&obj! { "key" => "k", "encrypt" => g.as_str() }).unwrap().unwrap().detail);
    assert!(!bark_settings(&obj! { "key" => "k", "encrypt" => obj! { "key" => g.as_str() }, "detail" => false }).unwrap().unwrap().detail);
    assert!(bark_settings(&obj! { "key" => "k", "encrypt" => false }).unwrap().unwrap().encrypt.is_none());
}

#[test]
fn an_encrypted_push_carries_only_the_device_key_the_ciphertext_and_a_fresh_iv() {
    let key = new_cipher_key();
    let r = rig(obj! { "encrypt" => key.as_str() }, vec![], 200);
    r.ask("claude:r1");
    r.ask("claude:r2");
    let sent = r.sent();
    assert_eq!(sent.len(), 2);
    let mut keys: Vec<String> = sent[0].as_object().unwrap().keys().cloned().collect();
    keys.sort();
    assert_eq!(keys, ["ciphertext", "device_key", "endpoint", "iv"]);
    let iv = sent[0].get("iv").to_js_string();
    assert_eq!(iv.len(), 16);
    assert_ne!(iv, sent[1].get("iv").to_js_string());
    let inner = obj! { "title" => "Claude Code 需要批准", "body" => "Fix the parser · rm -rf build", "level" => "timeSensitive", "group" => "Claude Code", "url" => "leash://session?id=s1&agent=claude" };
    assert_eq!(sent[0].get("ciphertext").as_str().unwrap(), bark_encrypt(&inner.to_json(), &key, &iv).unwrap());
}

#[test]
fn a_mac_someone_is_at_alerts_itself_locked_the_phone_gets_bark() {
    let mac = client(rt::now_ms(), false, true);
    let r = rig(obj! {}, vec![mac.clone()], 200);
    r.end_turn("end_turn", 1000);
    rt::sleep_ms(SLACK);   // the notifier looks at a turn end on a timer of its own: let it see the Mac on screen first
    mac.set_prop("background", true); mac.set_prop("lastSeen", 0);   // another app in front, someone still at the Mac
    rt::sleep_ms(AWAY + SLACK);
    assert!(r.sent().is_empty(), "it was on screen: seen");
    let mac2 = client(rt::now_ms(), false, true);
    let r2 = rig(obj! {}, vec![mac2.clone()], 200);
    r2.end_turn("end_turn", 1000);
    rt::sleep_ms(SLACK);
    mac2.set_prop("background", true); mac2.set_prop("lastSeen", 0); mac2.set_prop("desk", false);   // locked right after
    rt::sleep_ms(AWAY + SLACK);
    assert_eq!(r2.sent().len(), 1, "locked within the wait: the phone gets it");
    let locked = rig(obj! {}, vec![client(0, true, false)], 200);
    locked.ask("x");
    rt::sleep_ms(GRACE + SLACK);
    assert_eq!(locked.sent().len(), 1, "nobody at the Mac: Bark");
}

#[test]
fn tagged_extension_clients_do_not_suppress_bark() {
    let ext = Client::tagged("ext:feishu", Box::new(|_| {}));
    ext.set_prop("lastSeen", rt::now_ms());
    ext.set_prop("desk", true);
    let r = rig(obj! {}, vec![ext], 200);
    r.ask("x");
    assert_eq!(r.sent().len(), 1, "extension client is ignored by Bark");
}

fn place(task: bool, by_user: bool) -> PlaceFn {
    Arc::new(move |agent, sid| (agent == "claude" && sid == "s1").then(|| Place { project_id: "p 1".into(), project: "Game".into(), task: task.then(|| ("t1".into(), "Parser".into())), by_user }))
}

#[test]
fn a_projects_conversations_push_coordinator_turns_requests_and_direct_user_task_turns() {
    // a coordinator-driven task's turn ends: silent (coordinator answers for it, or fallback Notice fires)
    let r = rig(obj! { "detail" => true, "lang" => "en" }, vec![], 200);
    r.n.set_place(place(true, false));
    r.end_turn("end_turn", 1000);
    r.end_turn("error", 1000);
    assert!(r.sent().is_empty());
    // a task's permission/question request always alerts directly
    r.ask("claude:r1");
    assert_eq!(r.sent()[0].get("url").as_str(), Some("leash://project?id=p+1&task=t1"));
    // a task conversation the user wrote into directly behaves like an ordinary conversation
    r.n.set_place(place(true, true));
    r.end_turn("end_turn", 1000);
    let sent = r.sent();
    assert_eq!((sent.len(), sent[1].get("url").as_str()), (2, Some("leash://project?id=p+1&task=t1")));
    // the coordinator: every turn end notifies when away, including a short turn woken by task news
    let r = rig(obj! { "detail" => true, "lang" => "en" }, vec![], 200);
    r.n.set_place(place(false, false));
    r.end_turn("end_turn", 500);
    let sent = r.sent();
    assert_eq!((sent.len(), sent[0].get("url").as_str()), (1, Some("leash://project?id=p+1")));
    r.n.set_place(place(false, true));
    r.end_turn("end_turn", 1000);
    let sent = r.sent();
    assert_eq!((sent.len(), sent[1].get("url").as_str()), (2, Some("leash://project?id=p+1")));
    // a coordinator turn end already alerted by Leash in the background (bridge/noticed) is not pushed again
    let bg = client(0, true, false);
    let r = rig(obj! { "detail" => true, "lang" => "en" }, vec![bg], 200);
    r.n.set_place(place(false, false));
    let now = rt::now_ms();
    r.end_turn("end_turn", 500);
    { let mut m = r.hub.sessions.lock().unwrap(); let s = m.get_mut("s1").unwrap(); s.turn_ended_at = Some(now); s.end_noticed_at = Some(now + 1); }
    rt::sleep_ms(GRACE + SLACK);
    assert!(r.sent().is_empty(), "noticed coordinator turn end is not pushed again");
}

#[test]
fn a_task_that_waits_and_a_round_that_is_through_push_once_unless_a_device_alerted() {
    let waiting = || Notice::Waiting { agent_label: "Codex".into(), project_id: "p1".into(), project: "Game".into(), task_id: "t1".into(), title: "Parser".into(), reason: ProjectWaitReason::Failed, detail: Some("out of disk".into()), at: 5 };
    let through = || Notice::Through { project_id: "p1".into(), project: "Game".into(), ready: 2, total: 3, at: 6 };
    let r = rig(obj! { "detail" => true, "lang" => "en" }, vec![], 200);
    r.n.on_notice(waiting(), || true);
    let sent = r.sent();
    assert_eq!((sent[0].get("title").as_str(), sent[0].get("body").as_str(), sent[0].get("url").as_str()), (Some("Codex hit an error"), Some("Game · Parser · out of disk"), Some("leash://project?id=p1&task=t1")));
    r.n.on_notice(through(), || true);
    let sent = r.sent();
    assert_eq!((sent[1].get("title").as_str(), sent[1].get("body").as_str()), (Some("Game: this round of tasks is through"), Some("2 of 3 tasks ready")));
    // no names without detail
    let r = rig(obj! { "lang" => "en" }, vec![], 200);
    r.n.on_notice(waiting(), || true);
    r.n.on_notice(through(), || true);
    let all = Value::from(r.sent()).to_json();
    assert!(!all.contains("Game") && !all.contains("Parser") && !all.contains("p1"), "{}", all);
    // Leash runs in the background and alerted itself
    let r = rig(obj! {}, vec![client(rt::now_ms(), true, false)], 200);
    r.n.on_notice(waiting(), || false);
    rt::sleep_ms(GRACE + SLACK);
    assert!(r.sent().is_empty());
    let r = rig(obj! { "attention" => false, "turnEnd" => false }, vec![], 200);
    r.n.on_notice(waiting(), || true);
    r.n.on_notice(through(), || true);
    assert!(r.sent().is_empty());
}
