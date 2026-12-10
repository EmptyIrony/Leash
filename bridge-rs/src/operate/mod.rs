//! operate: Phone Use's fast path. The agent names a goal; a loop taps through the front app toward it, with Jev
//! (jev.rs) judging each step and this code deciding: act on a clear yes, stop and hand back on anything else. One
//! js call per step (phone.js) does the last action, waits for the screen to settle and reads it.

use crate::jev::{self, JevError, JevSettings, YES};
use crate::json::{self, Value};
use crate::net::FetchFn;
use crate::phone::PhoneError;
use crate::rt::{self, Cancel};
use std::collections::HashSet;
use std::sync::LazyLock;

const MAX_STEPS: u64 = 12;
const HARD_MAX: u64 = 30;
/// The runner-up has to be this far behind: a close call (0.77 against 0.63) is a guess, and a wrong turn costs more than asking.
const MARGIN: f64 = 0.2;
const SAME_GOAL_MS: u64 = 10 * 60 * 1000;

pub static OPERATE_TOOL: LazyLock<Value> = LazyLock::new(|| obj! {
    "name" => "operate",
    "title" => "Operate the phone toward a goal (fast)",
    "description" => concat!(
        "Taps through the front app toward a plain-language goal, with a fast decision model (TypeSafe Jev) choosing each step: about a second a step instead of a turn of yours. ",
        "It stops and hands back when the goal is reached (done), when it is unsure (need_help, with the screen and the options it weighed), at a control that deletes, sends, pays, confirms or allows (risky: yours to decide), ",
        "on a switch, on an alert, when another app comes forward, or after maxSteps. It only taps and scrolls: launch the app, type text, flip switches and finish with js. Call it again after helping, with the same goal. ",
        "It knows labels better than where things are: name the way when you know it, e.g. \"Open Back Tap: Settings › Accessibility › Touch › Back Tap\", in the language of the screen or with it in brackets. ",
        "When the way is not known, give search words if the app has a search field (Settings does): they go in first and it picks from what they find. ",
        "The goal and the labels on the screen go to TypeSafe."),
    "inputSchema" => obj! { "type" => "object", "additionalProperties" => false, "required" => vec!["goal"], "properties" => obj! {
        "goal" => obj! { "type" => "string", "description" => "What should be true when it is done, in plain words, e.g. \"Turn off Back Tap in Settings\"" },
        "maxSteps" => obj! { "type" => "number", "description" => "At most this many taps (default 12, at most 30)" },
        "search" => obj! { "type" => "string", "description" => "Words to type into the search field on the screen first, e.g. \"Back Tap\" in Settings: the quickest way to a setting whose place is not known" },
    } },
    "annotations" => obj! { "destructiveHint" => true, "openWorldHint" => true },
});

/// Runs on the phone, inside Swipt's js session: the last action, a settled screen, and what can be done on it.
fn phone_script() -> &'static str {
    static S: LazyLock<&'static str> = LazyLock::new(|| { let s = include_str!("phone.js"); &s[s.find("\nconst RISKY").unwrap_or(0)..] });
    &S
}

/// Why the loop could not go on: the phone could not be used, Jev failed, or something else broke.
#[derive(Debug)]
pub enum OpError { Phone(PhoneError), Jev(JevError), Other(String) }

impl std::fmt::Display for OpError {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        match self { OpError::Phone(e) => write!(f, "{}", e), OpError::Jev(e) => write!(f, "{}", e), OpError::Other(s) => f.write_str(s) }
    }
}

/// What an earlier call with the same goal did (kept by the caller per conversation).
#[derive(Default, Clone, Debug)]
pub struct Memory { pub goal: String, pub done: Vec<String>, pub at: u64 }

pub struct Ctx<'a> {
    /// runs code on the phone and answers the js tool's text
    pub js: &'a dyn Fn(&str, u64) -> Result<String, OpError>,
    pub jev: &'a JevSettings,
    pub memory: &'a mut Memory,
    pub cancel: Option<&'a Cancel>,
    pub fetch: &'a FetchFn,
    pub log: &'a dyn Fn(String),
}

struct Action { tap: Option<usize>, scroll: bool, label: String, what: String, risky: bool, disabled: bool, field: bool, toggle: bool, choice: bool }

/// The actions Jev weighs on a screen: each control, and scrolling.
fn actions_of(screen: &Value) -> Vec<Action> {
    let mut list: Vec<Action> = screen.get("items").items().iter().enumerate().map(|(i, c)| {
        let label = c.get("label").to_js_string();
        let (field, choice, toggle) = (c.get("field").truthy(), c.get("choice").truthy(), c.get("toggle").truthy());
        let what = if field { format!("tap the text field \"{}\"", label) }
            else if choice { format!("choose \"{}\"{}", label, if c.get("selected").truthy() { " (already chosen)" } else { "" }) }
            else if toggle { format!("turn {} the switch \"{}\"", if c.get("on").truthy() { "off" } else { "on" }, label) }
            else { format!("tap \"{}\"", label) };
        Action { tap: Some(i), scroll: false, label, what, risky: c.get("risky").truthy(), disabled: c.get("disabled").truthy(), field, toggle, choice }
    }).collect();
    list.push(Action { tap: None, scroll: true, label: "(scroll down)".into(), what: "scroll down to show more of the screen".into(), risky: false, disabled: false, field: false, toggle: false, choice: false });
    list
}

fn parse(text: &str) -> Result<Value, OpError> {
    let bad = |_| OpError::Other("the step script answered something that is not JSON".into());
    let v = json::parse(text).map_err(bad)?;
    match v { Value::String(s) => json::parse(&s).map_err(bad), v => Ok(v) }
}

fn round2(p: f64) -> f64 { (p * 100.0).round() / 100.0 }

/// The loop: Ok with what the agent reads ({status, why, steps, screen, jevTokens, ...}), Err when the phone or Jev
/// could not be used.
pub fn operate(args: &Value, cx: Ctx) -> Result<Value, OpError> {
    let goal = if args.get("goal").is_null() { String::new() } else { args.get("goal").to_js_string().trim().to_string() };
    if goal.is_empty() { return Ok(obj! { "status" => "refused", "why" => "no goal" }); }
    let search = args.get("search").as_str().map(str::trim).unwrap_or("").to_string();
    let n_max = args.get("maxSteps").as_f64().or_else(|| args.get("maxSteps").as_str().and_then(|s| s.trim().parse().ok()))
        .filter(|n| n.is_finite() && *n != 0.0).map(|n| n.floor()).unwrap_or(MAX_STEPS as f64);
    let limit = n_max.max(1.0).min(HARD_MAX as f64) as u64;
    let same = cx.memory.goal == goal && rt::now_ms().saturating_sub(cx.memory.at) < SAME_GOAL_MS;
    let mut done: Vec<String> = if same { cx.memory.done.clone() } else { Vec::new() };
    let mut steps: Vec<Value> = Vec::new();
    let (mut tokens, mut step, mut start_app, mut screen, mut searched) = (0u64, Value::object(), None::<Value>, Value::Null, false);
    let mut seen: HashSet<String> = HashSet::new();   // the same action on the same screen twice: going round in circles
    let aborted = || cx.cancel.is_some_and(Cancel::is_cancelled);

    macro_rules! finish { ($status:expr, $why:expr $(, $k:expr => $v:expr)*) => {{
        *cx.memory = Memory { goal: goal.clone(), done: done.clone(), at: rt::now_ms() };
        let mut r = obj! { "status" => $status, "why" => $why, "steps" => steps.clone() };
        if screen.is_object() && !screen.get("locked").truthy() {
            let controls: Vec<Value> = screen.get("items").items().iter().map(|c| Value::from(format!("{}{}{}", c.get("label").to_js_string(),
                if c.get("value").truthy() { format!(" ({})", c.get("value").to_js_string()) } else { String::new() }, if c.get("risky").truthy() { " [risky]" } else { "" }))).collect();
            let app = if screen.get("appName").truthy() { screen.get("appName") } else { screen.get("app") };
            r.set("screen", obj! { "app" => app.clone(), "title" => screen.get("title").clone(), "controls" => controls });
        }
        r.set("jevTokens", tokens);
        $( r.set($k, $v); )*
        return Ok(r);
    }}}

    let mut n = 0u64;
    loop {
        if aborted() { finish!("stopped", "stopped by the user"); }
        let t = rt::now_ms();
        let mut s = step.clone();
        s.set("first", n == 0);
        screen = parse(&(cx.js)(&phone_script().replacen("__STEP__", &s.to_json(), 1), 60000)?)?;
        let num = |k: &str| screen.get(k).as_f64().unwrap_or(0.0);
        let relay_ms = rt::now_ms() as f64 - t as f64 - num("actMs") - num("readMs");
        if let Some(last) = steps.last_mut() {
            let ms = last.get_mut("ms").unwrap();
            ms.set("act", screen.get("actMs").clone());
            ms.set("read", screen.get("readMs").clone());
            ms.set("relay", relay_ms);
        }
        let app = screen.get("app").clone();
        let app_name = if screen.get("appName").truthy() { screen.get("appName").to_js_string() } else { app.to_js_string() };
        if screen.get("locked").truthy() { finish!("stopped", "the phone is locked"); }
        if screen.get("leash").items().contains(&app) { finish!("need_help", "Leash is in front: open the app to operate first (operate never touches Leash)"); }
        let start = start_app.get_or_insert_with(|| app.clone()).clone();
        if app != start { finish!("need_help", format!("another app came forward: {}", app_name)); }
        if screen.get("alert").truthy() { finish!("need_help", "an alert is shown"); }
        if screen.get("unchanged").truthy() && !steps.is_empty() {
            finish!("need_help", format!("\"{}\" changed nothing on the screen", steps.last().unwrap().get("action").to_js_string()));
        }
        if n >= limit { finish!("stopped", format!("reached maxSteps ({})", limit)); }
        let title = screen.get("title").to_js_string();
        let place = |title: &str| if !title.is_empty() { title.to_string() } else { app_name.clone() };

        // the search words go into the search field first, once; Jev then picks from what they found
        if !search.is_empty() && !searched {
            let items = screen.get("items").items();
            let fields: Vec<usize> = (0..items.len()).filter(|&i| items[i].get("field").truthy()).collect();
            let is_search = |l: &str| { let l = l.to_lowercase(); ["search", "搜索", "查找"].iter().any(|w| l.contains(w)) };
            let Some(hit) = fields.iter().copied().find(|&i| is_search(&items[i].get("label").to_js_string())).or(fields.first().copied()) else {
                finish!("need_help", format!("no search field on this screen for \"{}\"", search));
            };
            searched = true;
            let what = format!("search for \"{}\"", search);
            done.push(format!("{} on {}", what, place(&title)));
            steps.push(obj! { "action" => what, "ms" => Value::object() });
            step = obj! { "search" => obj! { "tap" => hit, "text" => search.as_str() } };
            n += 1;
            continue;
        }

        let actions = actions_of(&screen);
        let tj = rt::now_ms();
        let whats: Vec<String> = actions.iter().map(|a| a.what.clone()).collect();
        let answers = match jev::ask_jev(cx.jev, &jev::screen_state(&goal, &screen, &done), &jev::step_questions(&whats), cx.cancel, cx.fetch) {
            Ok((a, t)) => { tokens += t; a }
            Err(e) => { if aborted() { finish!("stopped", "stopped by the user"); } return Err(OpError::Jev(e)); }
        };
        let jev_ms = rt::now_ms() - tj;
        let p = |k: &str| { let a = answers.get(k); a.get("noul").as_f64().or_else(|| a.get("probability").as_f64()).unwrap_or(0.0) };
        let arrived = p("arrived");
        let mut ranked: Vec<(usize, f64)> = (0..actions.len()).map(|i| (i, p(&format!("a{}", i)))).collect();
        ranked.sort_by(|x, y| y.1.partial_cmp(&x.1).unwrap_or(std::cmp::Ordering::Equal));
        let options: Vec<Value> = ranked.iter().take(6).map(|&(i, p)| {
            let mut o = obj! { "action" => actions[i].what.as_str(), "p" => round2(p) };
            if actions[i].risky { o.set("risky", true); }
            o
        }).collect();
        let controls: Vec<String> = screen.get("items").items().iter().map(|c| c.get("label").to_js_string()).collect();
        (cx.log)(format!("operate: {}", obj! { "title" => screen.get("title").clone(), "arrived" => arrived, "top" => options.iter().take(4).cloned().collect::<Vec<_>>(), "controls" => controls.join(" | ") }.to_json()));
        if arrived >= YES { finish!("done", format!("the goal looks achieved (p {:.2})", arrived), "jevMs" => jev_ms); }
        let (bi, bp) = ranked[0];
        let best = &actions[bi];
        if bp < YES {
            finish!("need_help", format!("no action is a clear next step{}", if search.is_empty() { " (search words help when the way is not known)" } else { "" }), "options" => options, "arrived" => round2(arrived));
        }
        if let Some(&(si, sp)) = ranked.get(1) { if sp > bp - MARGIN {
            finish!("need_help", format!("more than one action looks right: \"{}\" and \"{}\"", best.what, actions[si].what), "options" => options);
        } }
        if best.toggle { finish!("need_help", format!("the next step is to {}, which is yours to do (switches are never flipped here)", best.what), "options" => options); }
        if best.choice { finish!("need_help", format!("the next step is to {}, which changes a setting: yours to do", best.what), "options" => options); }
        if best.risky { finish!("need_help", format!("the next step looks like \"{}\", which is yours to decide (risky)", best.label), "options" => options); }
        if best.disabled { finish!("need_help", format!("\"{}\" is the next step but it is disabled", best.label), "options" => options); }
        if best.field { finish!("need_help", format!("the next step is typing into \"{}\": call operate with search, or type with js", best.label), "options" => options); }
        let sig = format!("{}#{}|{}|{}", best.what, app.to_js_string(), title, controls.join("|"));
        if !seen.insert(sig) { finish!("need_help", format!("going round in circles: \"{}\" again", best.what), "options" => options); }
        done.push(format!("{} on {}", best.what, place(&title)));
        steps.push(obj! { "action" => best.what.as_str(), "p" => round2(bp), "ms" => obj! { "jev" => jev_ms } });
        step = if best.scroll { obj! { "scroll" => true } } else { obj! { "tap" => best.tap.unwrap() } };
        n += 1;
    }
}

#[cfg(test)]
mod tests;
