//! Schedules start a thread on their own: at a time of day (this computer's clock), every day or some weekdays. A check
//! every half minute runs what is due, so a run the computer slept through starts when it wakes (the same day only);
//! each runs at most once a day, and one that cannot start tries again every few minutes until the day is over.

use super::util::*;
use super::{Team, TeamState, SCHEDULE_RETRY_MS};
use crate::acp::{RpcError, RpcResult};
use crate::json::Value;
use crate::localtime;
use crate::text::js_trim;

fn js_string(v: &Value) -> String { if v.is_null() { "null".into() } else { v.to_js_string() } }

impl Team {
    /// Creates a schedule (no id) or changes one: agent, cwd, text, time ("08:30"), days (null: every day; or weekday
    /// numbers, 0 = Sunday), title, enabled. One made (or moved to a time) that has passed today first runs on its next day.
    pub fn schedule(&self, p: &Value) -> RpcResult {
        let mut st = self.lock();
        let now = self.now();
        let id = p.get("id");
        let old = if id.truthy() { st.schedules.get(&id.to_js_string()).cloned() } else { None };
        if id.truthy() && old.is_none() { return Err(RpcError::new(-32049, format!("no schedule {}", id.to_js_string()))); }
        let mut s = old.clone().unwrap_or_else(|| obj! {
            "id" => crate::crypto::random_hex(6), "createdAt" => now, "enabled" => true, "lastRunDay" => Value::Null, "lastRunAt" => Value::Null,
            "lastThreadId" => Value::Null, "error" => Value::Null,
        });
        if p.has("agent") {
            let a = js_string(p.get("agent"));
            if !self.hubs.contains_key(&a) { return Err(RpcError::new(-32010, format!("unknown agent {}", a))); }
            s.set("agent", a);
        }
        if !s.get("agent").truthy() { return Err(RpcError::new(-32602, "agent required")); }
        if p.has("text") { s.set("text", clip(p.get("text"), MAX_TEXT)); }
        if !s.get("text").truthy() { return Err(RpcError::new(-32602, "text required")); }
        if p.has("time") {
            let Some(time) = parse_time(p.get("time")) else { return Err(RpcError::new(-32602, "time must be HH:MM")) };
            s.set("time", time);
        }
        if !s.get("time").truthy() { return Err(RpcError::new(-32602, "time required")); }
        if p.has("days") {
            let days = if p.get("days").is_null() { None } else {
                let mut d: Vec<i64> = Vec::new();
                for x in p.get("days").items() {
                    if let Some(n) = x.as_f64().filter(|n| n.fract() == 0.0 && (0.0..=6.0).contains(n)) { if !d.contains(&(n as i64)) { d.push(n as i64); } }
                }
                d.sort();
                Some(d)
            };
            if days.as_ref().is_some_and(|d| d.is_empty()) { return Err(RpcError::new(-32602, "days must name at least one weekday (0 = Sunday)")); }
            s.set("days", match days { Some(d) if d.len() < 7 => Value::from(d), _ => Value::Null });
        }
        if !s.has("days") { s.set("days", Value::Null); }
        let agent = s.get("agent").to_js_string();
        if p.has("cwd") || old.is_none() {
            let c = if p.get("cwd").is_null() { String::new() } else { p.get("cwd").to_js_string() };
            let c = js_trim(&c);
            s.set("cwd", if c.is_empty() { self.hubs[&agent].home.clone() } else { c.to_string() });
        }
        if p.has("title") || old.is_none() {
            let t = if p.get("title").is_null() { String::new() } else { p.get("title").to_js_string() };
            let t = js_trim(&t);
            s.set("title", clip_str(&if t.is_empty() { first_line(s.get("text").str_or_empty(), 60) } else { t.to_string() }, 120));
        }
        if p.has("enabled") { s.set("enabled", p.get("enabled").truthy()); }
        // from when it may run: a time that has passed already today waits for its next day
        let rearm = match &old {
            None => true,
            Some(o) => s.get("time") != o.get("time") || js_string(s.get("days")) != js_string(o.get("days")) || (s.get("enabled").truthy() && !o.get("enabled").truthy()),
        };
        if rearm { s.set("armedAt", now); }
        if !s.get("enabled").truthy() { s.set("error", Value::Null); }
        s.set("updatedAt", now);
        let sid = s.get("id").to_js_string();
        st.schedules.insert(sid.clone(), s);
        self.changed(&mut st, None);
        let view = self.schedule_view(&st, st.schedules.get(&sid).unwrap(), now);
        Ok(obj! { "schedule" => view })
    }

    /// Starts every schedule that is due. Runs on a timer; tests call it with their own clock.
    pub fn tick(&self) {
        let now = self.now();
        let due: Vec<String> = {
            let mut st = self.lock();
            let ids: Vec<String> = st.schedules.values().filter(|s| Self::due(&st, s, now)).map(|s| s.get("id").to_js_string()).collect();
            for id in &ids { st.firing.insert(id.clone()); }
            ids
        };
        for id in due {
            let t = self.clone();
            crate::rt::spawn("team-schedule", move || { let _ = t.fire(&id, false); });
        }
    }

    fn due(st: &TeamState, s: &Value, now: u64) -> bool {
        let id = s.get("id").to_js_string();
        if !s.get("enabled").truthy() || st.firing.contains(&id) || s.get("lastRunDay").as_str() == Some(day_key(now).as_str()) || !runs_on(s, now) { return false; }
        let slot = slot_on(s, now);
        if now < slot || slot < s.get("armedAt").as_u64().unwrap_or(0) { return false; }
        // a run that could not start tries again a while later
        let e = s.get("error");
        let at = e.get("at").as_u64();
        !(e.truthy() && at.is_some_and(|at| at >= slot && now.saturating_sub(at) < SCHEDULE_RETRY_MS))
    }

    /// When it runs next: today's time while that is still to come or could not start yet, or a coming day's.
    fn next_run(s: &Value, now: u64) -> Option<u64> {
        if !s.get("enabled").truthy() { return None; }
        let time = s.get("time").str_or_empty();
        let (h, m) = time.split_once(':').unwrap_or(("0", "0"));
        let (h, m): (u32, u32) = (h.parse().unwrap_or(0), m.parse().unwrap_or(0));
        let armed = s.get("armedAt").as_u64().unwrap_or(0);
        for i in 0..=7 {
            let slot = localtime::at_local(now, i, h, m);
            if !runs_on(s, slot) || slot < armed { continue; }
            if i == 0 && s.get("lastRunDay").as_str() == Some(day_key(now).as_str()) { continue; }
            return Some(slot);
        }
        None
    }

    pub(crate) fn schedule_view(&self, st: &TeamState, s: &Value, now: u64) -> Value {
        let mut v = s.clone();
        v.set("next", Self::next_run(s, now));
        v.set("starting", st.firing.contains(&s.get("id").to_js_string()));
        v
    }

    /// Starts a schedule's thread (the caller marked it firing). manual (Run Now): an extra run that leaves the day's
    /// own run as it is. Returns the thread, or null when an automatic run could not start.
    pub(crate) fn fire(&self, id: &str, manual: bool) -> RpcResult {
        let at = self.now();
        let Some(s) = self.lock().schedules.get(id).cloned() else { self.lock().firing.remove(id); return Ok(Value::Null) };
        let mut sched = obj! { "id" => id, "at" => at };
        if manual { sched.set("manual", true); }
        let p = obj! {
            "agent" => s.get("agent").clone(), "cwd" => s.get("cwd").clone(), "title" => format!("{} · {}", s.get("title").to_js_string(), day_key(at)),
            "text" => s.get("text").clone(), "schedule" => sched, "preface" => schedule_preface(&s, at, manual),
        };
        let r = self.start(&p);
        let mut st = self.lock();
        let title = s.get("title").to_js_string();
        let out = match r {
            Ok(r) => {
                let thread = r.get("thread").clone();
                if let Some(s) = st.schedules.get_mut(id) {
                    if !manual { s.set("lastRunDay", day_key(at)); }
                    s.set("lastRunAt", at);
                    s.set("lastThreadId", thread.get("id").clone());
                    s.set("error", Value::Null);
                }
                self.log(format!("team: schedule \"{}\" started thread {}", title, thread.get("id").to_js_string()));
                self.changed(&mut st, None);
                Ok(thread)
            }
            Err(e) => {
                let mut again = false;
                if let Some(s) = st.schedules.get_mut(id) {
                    again = s.at(&["error", "text"]).as_str() == Some(e.message.as_str());
                    s.set("error", obj! { "text" => e.message.as_str(), "at" => at });
                }
                // said once, not at every try
                if !again { self.log(format!("team: schedule \"{}\" could not start: {}", title, e.message)); }
                self.changed(&mut st, None);
                if manual { Err(e) } else { Ok(Value::Null) }
            }
        };
        st.firing.remove(id);
        out
    }
}
