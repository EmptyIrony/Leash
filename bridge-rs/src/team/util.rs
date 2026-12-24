//! The Team's small pieces: days and times and the words agents are given (with what it shares, handoff/words.rs).

pub use crate::handoff::words::*;
use crate::json::Value;
use crate::localtime::{self, Local};
use crate::protocol::BoardSnapshot;
use crate::text::js_trim;

/// The longest standing instructions of one agent.
pub const MAX_STANDING: usize = 4000;
pub const WEEKDAYS: [&str; 7] = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
/// The bridge's own MCP server in thread conversations.
pub const TEAM_SERVER: &str = "team";

fn pad(n: u32) -> String { format!("{:02}", n) }

/// "2026-12-08" in local time
pub fn day_key(ms: u64) -> String { let d = localtime::local(ms); format!("{}-{}-{}", d.year, pad(d.month + 1), pad(d.day)) }

/// "8:30" or "08:30" -> "08:30"; None when it is not a time of day
pub fn parse_time(s: &Value) -> Option<String> {
    let s = if s.is_null() { String::new() } else { s.to_js_string() };
    let t = js_trim(&s);
    let (h, m) = t.split_once(':')?;
    if h.is_empty() || h.len() > 2 || m.len() != 2 || !h.bytes().all(|b| b.is_ascii_digit()) || !m.bytes().all(|b| b.is_ascii_digit()) { return None; }
    let (hn, mn): (u32, u32) = (h.parse().ok()?, m.parse().ok()?);
    // [01]?\d|2[0-3]: "24" or "3x" with two digits are not hours
    if hn > 23 || (h.len() == 2 && h.as_bytes()[0] > b'2') || mn > 59 { return None; }
    Some(format!("{}:{}", pad(hn), m))
}

/// The schedule's time on the day of ms (local), as ms.
pub fn slot_on(s: &Value, ms: u64) -> u64 {
    let time = s.get("time").str_or_empty();
    let (h, m) = time.split_once(':').unwrap_or(("0", "0"));
    localtime::at_local(ms, 0, h.parse().unwrap_or(0), m.parse().unwrap_or(0))
}

pub fn runs_on(s: &Value, ms: u64) -> bool {
    let days = s.get("days");
    if !days.truthy() { return true; }
    let wd = localtime::local(ms).weekday as f64;
    days.items().iter().any(|d| d.as_f64() == Some(wd))
}

/// Who works on a board: members' and threads' running flags, as one comparable string.
pub fn busy_of(b: &BoardSnapshot) -> String {
    let members: Vec<String> = b.members.iter().map(|m| format!("{}={}", m.id, m.working)).collect();
    let threads: Vec<String> = b.threads.iter().map(|t| format!("{}={}", t.id, t.running)).collect();
    format!("{}|{}", members.join(","), threads.join(","))
}

/// What goes before a schedule's message, so the agent knows when it runs and that the user is probably not watching.
pub fn schedule_preface(s: &Value, at: u64, manual: bool) -> String {
    let d: Local = localtime::local(at);
    let days = s.get("days");
    let days = if !days.truthy() { "every day".to_string() } else {
        let key = days.items().iter().map(|x| x.to_js_string()).collect::<Vec<_>>().join(",");
        match key.as_str() {
            "1,2,3,4,5" => "every weekday".into(),
            "0,6" => "every weekend day".into(),
            _ => format!("every {}", days.items().iter().map(|n| n.as_u64().and_then(|i| WEEKDAYS.get(i as usize)).copied().unwrap_or("undefined")).collect::<Vec<_>>().join(", ")),
        }
    };
    let tz = localtime::zone_name();
    let mut lines = vec![
        format!("[Leash] {}: \"{}\", {} at {}.", if manual { "The user started this run of a schedule by hand" } else { "A schedule the user set up started this thread" },
            s.get("title").to_js_string(), days, s.get("time").to_js_string()),
        format!("It is now {} {} {}:{}{} on this computer.", WEEKDAYS[d.weekday as usize], day_key(at), pad(d.hour), pad(d.minute), if tz.is_empty() { String::new() } else { format!(" ({})", tz) }),
    ];
    if !manual { lines.push("The user is probably not watching as it starts and reads your answer in the thread later: work on your own, and ask only what you cannot decide yourself.".into()); }
    lines.join("\n")
}

/// Your standing instructions for an agent as they go out with its work ("" when there are none).
pub fn standing_text(text: Option<&str>) -> String {
    let words = js_trim(text.unwrap_or(""));
    if words.is_empty() { String::new() } else { format!("[Leash] Standing instructions from the user, written in Leash's Team settings for you and sent with your work in every thread:\n{}", words) }
}

/// What a thread conversation with the team tools is told (its first prompt, every hand-over, its system prompt).
pub const TEAM_HINT: &str = "[Leash] This is a thread of the Leash team. When your part is done and the user's instructions (or the thread so far) say who takes it on, pass it on with the hand_over tool of the \"team\" server; when the whole work is done, end it with finish. Otherwise end your turn and the user decides.";

pub fn team_hint_bare() -> &'static str { TEAM_HINT.strip_prefix("[Leash] ").unwrap_or(TEAM_HINT) }

/// What the agent taking a thread over is given. auto: the agent that had it passed it on (not the user); tools: this
/// conversation has the team tools.
pub struct Packet<'a> {
    pub title: &'a str, pub from: Option<&'a str>, pub note: Option<&'a str>, pub question: &'a str, pub back: bool,
    pub same_computer: bool, pub self_: bool, pub auto: bool, pub tools: bool,
}

impl Default for Packet<'_> {
    fn default() -> Self { Packet { title: "", from: None, note: None, question: "", back: false, same_computer: true, self_: false, auto: false, tools: false } }
}

pub fn packet(p: &Packet) -> String {
    let mut lines: Vec<String> = Vec::new();
    let hint: Vec<String> = if p.tools { vec![String::new(), team_hint_bare().into()] } else { vec![] };
    let note = p.note.filter(|n| !n.is_empty());
    let question = p.question;
    if p.self_ {
        lines.push(if p.auto { format!("[Leash] You passed this work on to a fresh conversation of yours, to carry on with a clean context: {}.", p.title) }
            else { format!("[Leash] You are carrying on this work in a fresh conversation (the user started over with a clean context): {}.", p.title) });
        if !question.is_empty() { lines.push(format!("{}{}", if p.auto { "What you meant to do next: " } else { "What the user wants from you: " }, question)); }
        if let Some(n) = note { lines.extend(["".into(), "The handoff note you wrote in your earlier conversation:".into(), n.to_string()]); }
        lines.extend(hint);
        lines.extend(["".into(), "Carry on from here.".into()]);
        return lines.join("\n");
    }
    let from = p.from.filter(|f| !f.is_empty());
    let asker = if p.auto { from.unwrap_or("null") } else { "the user" };
    match from {
        None => lines.push(format!("[Leash] The user gave you this work: {}.", p.title)),
        Some(f) if p.back => lines.push(format!("[Leash] {} worked on this after you, and {}: {}.", f, if p.auto { "hands it back to you" } else { "the user hands it back to you" }, p.title)),
        Some(f) => lines.push(if p.auto { format!("[Leash] {} handed you this work: {}.", f, p.title) } else { format!("[Leash] The user handed you this work from {}: {}.", f, p.title) }),
    }
    if !question.is_empty() { lines.push(format!("What {} wants from you: {}", asker, question)); }
    if let Some(n) = note { lines.extend(["".into(), format!("{}'s handoff note:", from.unwrap_or("null")), n.to_string()]); }
    if let Some(f) = from { if !p.same_computer { lines.extend(["".into(), format!("{} works on another computer: fetch the branch its note names before you start.", f)]); } }
    lines.extend(hint);
    lines.extend(["".into(), "Carry on from here.".into()]);
    lines.join("\n")
}
