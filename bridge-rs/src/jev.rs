//! Jev (TypeSafe's System One model) for Phone Use: the judgments the operate loop needs, in one place. Jev answers;
//! operate decides what to do with the answers.

use crate::json::{self, Value};
use crate::net::{FetchFn, HttpRequest};
use crate::platform::Env;
use crate::rt::{self, Cancel};

pub const JEV_URL: &str = "https://api.typesafe.ai/v1/systemone";
pub const JEV_MODEL: &str = "jev-1.14.0";

/// Above it a Noul reads as yes.
pub const YES: f64 = 0.7;

#[derive(Clone, Debug, PartialEq)]
pub struct JevSettings { pub key: String, pub model: String, pub url: String }

/// The bridge's Jev settings: config.json "typesafe": {"key", "model"}, else TYPESAFE_API_KEY. None: no operate tool.
pub fn jev_settings(cfg: &Value, env: &Env) -> Option<JevSettings> {
    let t = cfg.get("typesafe");
    let t = if t.is_object() { t } else { &Value::Null };
    if t.get("enabled") == &Value::Bool(false) { return None; }
    let own = t.get("key").as_str().map(str::trim).filter(|k| !k.is_empty());
    let key = own.map(String::from).or_else(|| env.get("TYPESAFE_API_KEY").map(|k| k.trim().to_string())).filter(|k| !k.is_empty())?;
    let pick = |k: &str, d: &str| t.get(k).as_str().filter(|s| !s.is_empty()).unwrap_or(d).to_string();
    Some(JevSettings { key, model: pick("model", JEV_MODEL), url: pick("url", JEV_URL) })
}

/// What Jev reads about the phone: the goal, what was done, and the screen as text (no values of secure fields).
pub fn screen_state(goal: &str, screen: &Value, done: &[String]) -> Value {
    let app = if screen.get("appName").truthy() { screen.get("appName") } else { screen.get("app") };
    let title = if screen.get("title").truthy() { screen.get("title").clone() } else { Value::from("(no title)") };
    let controls: Vec<Value> = screen.get("items").items().iter().map(|c| {
        let mut s = c.get("label").to_js_string();
        if c.get("value").truthy() { s += &format!(" ({})", c.get("value").to_js_string()); }
        if c.get("selected").truthy() { s += " [selected]"; }
        if c.get("disabled").truthy() { s += " [disabled]"; }
        Value::from(s)
    }).collect();
    let mut sc = obj! { "title" => title };
    if screen.get("alert").truthy() { sc.set("alert_shown", true); }
    sc.set("text", screen.get("texts").clone());
    sc.set("controls", controls);
    let steps: Vec<Value> = if done.is_empty() { vec![Value::from("none yet")] } else { done.iter().map(|s| Value::from(s.as_str())).collect() };
    obj! { "goal" => goal, "app" => app.clone(), "steps_done" => steps, "screen" => sc }
}

/// One step's questions: is the goal reached, and for each action (its `what`), is it the one to take now.
pub fn step_questions(whats: &[String]) -> Value {
    let mut q = obj! {
        "arrived" => obj! { "type" => "noul", "instructions" => "Has `goal` been fully achieved, as `screen` shows?",
            "criteria" => obj! { "true" => "The screen shows that what the goal asks for is done, or is already the way the goal wants it.",
                "false" => "More has to be done on the phone before the goal is achieved." } },
    };
    for (i, w) in whats.iter().enumerate() {
        q.set(format!("a{}", i), obj! { "type" => "noul", "instructions" => format!("Is this the best action to take right now to achieve `goal`: {}?", w) });
    }
    q
}

/// A failure of Jev: an error, never an answer.
#[derive(Debug, Clone)]
pub struct JevError(pub String);

impl std::fmt::Display for JevError { fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result { f.write_str(&self.0) } }

fn clip(s: &str, n: usize) -> String { s.chars().take(n).collect() }

/// One System One request: (answers, input tokens).
pub fn ask_jev(settings: &JevSettings, state: &Value, questions: &Value, cancel: Option<&Cancel>, fetch: &FetchFn) -> Result<(Value, u64), JevError> {
    let body = obj! { "model" => settings.model.as_str(), "state" => state.clone(), "questions" => questions.clone() }.to_json();
    let mut attempt = 0;
    loop {
        let req = HttpRequest::post(&settings.url, body.clone()).timeout(20000)
            .header("Authorization", format!("Bearer {}", settings.key)).header("Content-Type", "application/json");
        let res = fetch(req).map_err(|e| JevError(if cancel.is_some_and(Cancel::is_cancelled) { "stopped".into() } else { format!("Jev could not be reached: {}", e) }))?;
        if (res.status == 429 || res.status == 529) && attempt < 2 { rt::sleep_ms(400 << attempt); attempt += 1; continue; }
        if !res.ok() {
            let more = if res.status == 401 { " (check the TypeSafe key in the bridge config)".to_string() } else { format!(": {}", clip(&res.body, 200)) };
            return Err(JevError(format!("Jev answered HTTP {}{}", res.status, more)));
        }
        let j = json::parse(&res.body).map_err(|_| JevError("Jev answered something that is not JSON".into()))?;
        if !j.get("answers").truthy() { return Err(JevError("Jev answered without answers".into())); }
        return Ok((j.get("answers").clone(), j.at(&["usage", "input_tokens"]).as_u64().unwrap_or(0)));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn operate_is_offered_only_with_a_typesafe_key() {
        let env = |k: &str| -> Env { let mut e = Env::new(); if !k.is_empty() { e.insert("TYPESAFE_API_KEY".into(), k.into()); } e };
        assert_eq!(jev_settings(&Value::object(), &env("")), None);
        assert_eq!(jev_settings(&json::parse(r#"{"typesafe":{"key":"a","enabled":false}}"#).unwrap(), &env("b")), None);
        assert_eq!(jev_settings(&Value::object(), &env(" b ")).unwrap().key, "b");
        let s = jev_settings(&json::parse(r#"{"typesafe":{"key":"a","model":"m"}}"#).unwrap(), &env("b")).unwrap();
        assert_eq!((s.key.as_str(), s.model.as_str(), s.url.as_str()), ("a", "m", JEV_URL));
    }
}
