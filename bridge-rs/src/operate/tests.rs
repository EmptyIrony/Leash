//! operate's decisions, with a scripted phone and a scripted Jev (as bridge/test/operate.test.mjs).

use super::*;
use crate::net::{HttpRequest, HttpResponse};
use std::sync::{Arc, Mutex};

fn settings() -> JevSettings { JevSettings { key: "k".into(), model: "jev-test".into(), url: "http://jev.invalid/v1/systemone".into() } }

fn screen(title: &str, labels: &[Value], extra: Value) -> Value {
    let items: Vec<Value> = labels.iter().map(|l| match l { Value::String(s) => obj! { "label" => s.as_str(), "y" => 0 }, v => v.clone() }).collect();
    let mut s = obj! { "app" => "com.apple.Preferences", "appName" => "Settings", "title" => title, "alert" => false, "texts" => Vec::<Value>::new(),
        "leash" => vec!["app.leash"], "actMs" => 5, "readMs" => 10, "items" => items };
    if let Some(m) = extra.as_object() { s.obj_mut().extend(m); }
    s
}
fn sc(title: &str, labels: &[&str]) -> Value { screen(title, &labels.iter().map(|l| Value::from(*l)).collect::<Vec<_>>(), Value::Null) }

/// A phone that answers the given screens in turn, and records each step it was asked to take.
struct Phone { screens: Mutex<Vec<Value>>, steps: Mutex<Vec<Value>> }
impl Phone {
    fn new(s: Vec<Value>) -> Phone { Phone { screens: Mutex::new(s), steps: Mutex::new(Vec::new()) } }
    fn js(&self, code: &str, _: u64) -> Result<String, OpError> {
        let rest = &code[code.find("const STEP = ").unwrap() + 13..];
        self.steps.lock().unwrap().push(json::parse(&rest[..rest.find("};").unwrap() + 1]).unwrap());
        let mut s = self.screens.lock().unwrap();
        if s.is_empty() { return Err(OpError::Other("no more screens".into())); }
        Ok(Value::from(s.remove(0).to_json()).to_json())
    }
    fn steps(&self) -> Vec<String> { self.steps.lock().unwrap().iter().map(Value::to_json).collect() }
}

/// A Jev that answers yes to the actions named in yes (by label) and to arrived when arrived(title) says so.
struct Jev { asked: Arc<Mutex<Vec<Value>>>, fetch: FetchFn }
fn jev(yes: &[(&str, f64)], arrived: fn(&str) -> f64, fail: Option<u16>) -> Jev {
    let asked = Arc::new(Mutex::new(Vec::new()));
    let (a2, yes): (_, Vec<(String, f64)>) = (asked.clone(), yes.iter().map(|(k, v)| (k.to_string(), *v)).collect());
    let fetch: FetchFn = Arc::new(move |r: HttpRequest| {
        let b = json::parse(r.body.as_deref().unwrap()).unwrap();
        a2.lock().unwrap().push(b.clone());
        if let Some(status) = fail { return Ok(HttpResponse { status, body: "nope".into(), ..Default::default() }); }
        let mut answers = Value::object();
        for (id, q) in b.get("questions").as_object().unwrap().iter() {
            if id == "arrived" { answers.set(id.clone(), obj! { "type" => "noul", "noul" => arrived(b.at(&["state", "screen", "title"]).str_or_empty()) }); continue; }
            let ins = q.get("instructions").to_js_string();
            let hit = yes.iter().find(|(l, _)| ins.contains(&format!("\"{}\"", l)) || (l == "scroll" && ins.contains("scroll down")));
            answers.set(id.clone(), obj! { "type" => "noul", "noul" => hit.map(|h| h.1).unwrap_or(0.05) });
        }
        Ok(HttpResponse { status: 200, body: obj! { "answers" => answers, "usage" => obj! { "input_tokens" => 100 } }.to_json(), ..Default::default() })
    });
    Jev { asked, fetch }
}
fn never(_: &str) -> f64 { 0.02 }

fn run_with(args: Value, phone: &Phone, j: &Jev, memory: &mut Memory, cancel: Option<&Cancel>) -> Result<Value, OpError> {
    let js = |c: &str, t: u64| phone.js(c, t);
    operate(&args, Ctx { js: &js, jev: &settings(), memory, cancel, fetch: &j.fetch, log: &|_| {} })
}
fn why(r: &Value) -> String { r.get("why").to_js_string() }

#[test]
fn taps_through_to_the_goal_one_step_script_and_one_jev_request_a_step() {
    let p = Phone::new(vec![sc("Settings", &["General", "Accessibility"]), sc("Accessibility", &["Touch", "Zoom"]), sc("Touch", &["Back Tap"])]);
    let j = jev(&[("Accessibility", 0.95), ("Touch", 0.9)], |t| if t == "Touch" { 0.9 } else { 0.02 }, None);
    let r = run_with(obj! { "goal" => "Open Touch: Settings › Accessibility › Touch" }, &p, &j, &mut Memory::default(), None).unwrap();
    assert_eq!(r.get("status").as_str(), Some("done"));
    let actions: Vec<String> = r.get("steps").items().iter().map(|s| s.get("action").to_js_string()).collect();
    assert_eq!(actions, ["tap \"Accessibility\"", "tap \"Touch\""]);
    assert_eq!(p.steps(), [r#"{"first":true}"#, r#"{"tap":1,"first":false}"#, r#"{"tap":0,"first":false}"#]);
    let asked = j.asked.lock().unwrap();
    assert_eq!(asked.len(), 3);
    assert_eq!(r.get("jevTokens").as_u64(), Some(300));
    assert_eq!(asked[0].get("model").as_str(), Some("jev-test"));
    assert_eq!(asked[1].at(&["state", "steps_done"]).to_json(), r#"["tap \"Accessibility\" on Settings"]"#);
    let ms = r.get("steps").idx(0).get("ms");
    assert!(ms.get("jev").as_f64().is_some() && ms.get("read").as_u64() == Some(10));
}

#[test]
fn hands_back_whatever_is_not_a_clear_safe_tap() {
    let run = |screens: Vec<Value>, yes: &[(&str, f64)], extra: Value| {
        let mut args = obj! { "goal" => "g" };
        if let Some(m) = extra.as_object() { args.obj_mut().extend(m); }
        run_with(args, &Phone::new(screens), &jev(yes, never, None), &mut Memory::default(), None).unwrap()
    };
    let item = |v: Value| screen("S", &[v], Value::Null);
    let r = run(vec![sc("S", &["A", "B"])], &[("A", 0.5)], Value::Null);
    assert_eq!(r.get("status").as_str(), Some("need_help"));
    assert!(why(&r).contains("no action is a clear"));
    assert_eq!(r.get("options").idx(0).get("action").as_str(), Some("tap \"A\""));
    assert!(why(&run(vec![sc("S", &["A", "B"])], &[("A", 0.9), ("B", 0.8)], Value::Null)).contains("more than one action"));
    assert!(why(&run(vec![sc("S", &["A", "B"])], &[("A", 0.77), ("B", 0.63)], Value::Null)).contains("more than one action"), "a close call");
    let r = run(vec![item(obj! { "label" => "Delete Account", "risky" => true, "y" => 0 })], &[("Delete Account", 0.95)], Value::Null);
    assert!(why(&r).contains("risky"));
    assert_eq!(r.get("options").idx(0).get("risky"), &Value::Bool(true));
    let r = run(vec![item(obj! { "label" => "Airplane Mode", "toggle" => true, "on" => false, "y" => 0 })], &[("Airplane Mode", 0.95)], Value::Null);
    assert!(why(&r).contains("turn on the switch \"Airplane Mode\"") && why(&r).contains("never flipped"));
    let r = run(vec![screen("S", &[obj! { "label" => "None", "choice" => true, "y" => 0 }, obj! { "label" => "Screenshot", "choice" => true, "selected" => true, "y" => 1 }], Value::Null)], &[("None", 0.95)], Value::Null);
    assert!(why(&r).contains("choose \"None\"") && why(&r).contains("changes a setting"));
    assert!(why(&run(vec![item(obj! { "label" => "Search", "field" => true, "y" => 0 })], &[("Search", 0.95)], Value::Null)).contains("typing into \"Search\""));
    let unchanged = screen("S", &[Value::from("A")], obj! { "unchanged" => true });
    assert!(why(&run(vec![sc("S", &["A"]), unchanged], &[("A", 0.95)], Value::Null)).contains("changed nothing"));
    let other = screen("T", &[Value::from("B")], obj! { "app" => "com.other" });
    assert!(why(&run(vec![sc("S", &["A"]), other], &[("A", 0.95)], Value::Null)).contains("another app"));
    assert!(why(&run(vec![screen("S", &[Value::from("A")], obj! { "app" => "app.leash" })], &[], Value::Null)).contains("Leash is in front"));
    assert!(why(&run(vec![screen("S", &[Value::from("A")], obj! { "alert" => true })], &[], Value::Null)).contains("alert"));
    let r = run(vec![obj! { "locked" => true }], &[], Value::Null);
    assert_eq!(r.get("status").as_str(), Some("stopped"));
    assert!(why(&r).contains("locked"));
    let r = run(vec![sc("S", &["A"]), sc("S2", &["A"]), sc("S3", &["A"])], &[("A", 0.95)], obj! { "maxSteps" => 2 });
    assert_eq!(r.get("status").as_str(), Some("stopped"));
    assert!(why(&r).contains("maxSteps (2)"));
    assert_eq!(r.get("steps").items().len(), 2);
    assert!(why(&run(vec![sc("S", &["A"]), sc("S", &["A", "x"]), sc("S", &["A"])], &[("A", 0.95)], Value::Null)).contains("circles"));
}

#[test]
fn a_failed_jev_call_is_an_error_stop_ends_the_loop_and_the_same_goal_goes_on() {
    let e = run_with(obj! { "goal" => "g" }, &Phone::new(vec![sc("S", &["A"])]), &jev(&[], never, Some(401)), &mut Memory::default(), None).unwrap_err();
    assert!(matches!(&e, OpError::Jev(j) if j.0.contains("401") && j.0.contains("key")), "{}", e);
    let stop = Cancel::new();
    stop.cancel();
    let r = run_with(obj! { "goal" => "g" }, &Phone::new(vec![]), &jev(&[], never, None), &mut Memory::default(), Some(&stop)).unwrap();
    assert_eq!(r.get("status").as_str(), Some("stopped"));
    let mut memory = Memory::default();
    run_with(obj! { "goal" => "g" }, &Phone::new(vec![sc("S", &["A"]), sc("T", &["B"])]), &jev(&[("A", 0.95)], never, None), &mut memory, None).unwrap();
    let j = jev(&[], never, None);
    run_with(obj! { "goal" => "g" }, &Phone::new(vec![sc("T", &["B"])]), &j, &mut memory, None).unwrap();
    assert_eq!(j.asked.lock().unwrap()[0].at(&["state", "steps_done"]).to_json(), r#"["tap \"A\" on S"]"#);
    let k = jev(&[], never, None);
    run_with(obj! { "goal" => "other" }, &Phone::new(vec![sc("T", &["B"])]), &k, &mut memory, None).unwrap();
    assert_eq!(k.asked.lock().unwrap()[0].at(&["state", "steps_done"]).to_json(), r#"["none yet"]"#);
    let r = run_with(obj! { "goal" => " " }, &Phone::new(vec![]), &jev(&[], never, None), &mut Memory::default(), None).unwrap();
    assert_eq!(r.get("status").as_str(), Some("refused"));
}

#[test]
fn types_the_search_words_first_then_picks_from_what_they_found() {
    let p = Phone::new(vec![screen("Settings", &[Value::from("General"), obj! { "label" => "Search", "field" => true, "y" => 0 }], Value::Null),
        sc("Settings", &["Back Tap", "Cancel"]), sc("Back Tap", &["Double Tap"])]);
    let j = jev(&[("Back Tap", 0.95)], |t| if t == "Back Tap" { 0.9 } else { 0.02 }, None);
    let r = run_with(obj! { "goal" => "Open Back Tap", "search" => "Back Tap" }, &p, &j, &mut Memory::default(), None).unwrap();
    assert_eq!(r.get("status").as_str(), Some("done"));
    assert_eq!(p.steps()[1], r#"{"search":{"tap":1,"text":"Back Tap"},"first":false}"#);
    let none = run_with(obj! { "goal" => "g", "search" => "x" }, &Phone::new(vec![sc("S", &["A"])]), &j, &mut Memory::default(), None).unwrap();
    assert!(why(&none).contains("no search field"));
    assert_eq!(j.asked.lock().unwrap().len(), 2, "no Jev request for the search itself");
    let actions: Vec<String> = r.get("steps").items().iter().map(|s| s.get("action").to_js_string()).collect();
    assert_eq!(actions, ["search for \"Back Tap\"", "tap \"Back Tap\""]);
}

#[test]
fn the_step_script_is_the_node_bridges() {
    let s = phone_script();
    assert!(s.starts_with("\nconst RISKY") && s.contains("const STEP = __STEP__;") && s.trim_end().ends_with("readMs: Date.now() - t0 - actMs });"));
    assert_eq!(OPERATE_TOOL.at(&["inputSchema", "required"]).idx(0).as_str(), Some("goal"));
}
