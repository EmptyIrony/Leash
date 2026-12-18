//! Threads and schedules as the apps get them (protocol/team.rs), built from what the bridge keeps (team.json's
//! objects). What is kept was written by this bridge, or by an earlier one: a field that is missing or of another
//! type is left out (or 0) here rather than failing the whole board.

use crate::json::Value;
use crate::protocol::*;
use std::collections::BTreeMap;

fn opt(v: &Value) -> Option<String> { v.as_str().map(String::from) }
fn text(v: &Value) -> String { v.as_str().unwrap_or("").to_string() }
fn ms(v: &Value) -> Millis { v.as_u64().unwrap_or(0) }
/// true, or absent
fn flag(v: &Value) -> Option<bool> { v.truthy().then_some(true) }

/// {key: text} (other values are left out)
pub fn strings(m: &Value) -> BTreeMap<String, String> {
    m.as_object().map(|m| m.iter().filter_map(|(k, v)| v.as_str().map(|s| (k.clone(), s.to_string()))).collect()).unwrap_or_default()
}

fn problem(v: &Value) -> Option<BoardProblem> {
    if !v.truthy() { return None; }
    Some(BoardProblem { text: text(v.get("text")), at: ms(v.get("at")) })
}

fn files(v: &Value) -> Option<Vec<BoardFile>> {
    if !v.is_array() { return None; }
    Some(v.items().iter().filter_map(|f| Some(BoardFile { name: opt(f.get("name"))?, uri: opt(f.get("uri"))?, size: f.get("size").as_u64() })).collect())
}

fn event(word: &str) -> Option<BoardEvent> {
    Some(match word {
        "done" => BoardEvent::Done,
        "reopened" => BoardEvent::Reopened,
        "stopped" => BoardEvent::Stopped,
        "approved" => BoardEvent::Approved,
        "declined" => BoardEvent::Declined,
        "finished" => BoardEvent::Finished,
        _ => return None,
    })
}

/// A timeline entry; None for a kind this bridge does not write.
fn entry(e: &Value) -> Option<BoardEntry> {
    let kind = match e.get("kind").as_str()? {
        "you" => BoardEntryKind::You,
        "agent" => BoardEntryKind::Agent,
        "handoff" => BoardEntryKind::Handoff,
        "event" => BoardEntryKind::Event,
        _ => return None,
    };
    let error = flag(e.get("error"));
    // an event's text is one of the words for what happened (BoardEvent), or what went wrong
    let ev = if kind == BoardEntryKind::Event && error.is_none() { e.get("text").as_str().and_then(event) } else { None };
    let work = e.get("work");
    Some(BoardEntry {
        id: text(e.get("id")), at: ms(e.get("at")), kind,
        agent: opt(e.get("agent")),
        text: if ev.is_some() { None } else { opt(e.get("text")) },
        event: ev,
        detail: opt(e.get("detail")),
        error,
        note: flag(e.get("note")),
        work: work.is_object().then(|| BoardWork { ms: ms(work.get("ms")), tools: work.get("tools").as_u64().unwrap_or(0) }),
        from: opt(e.get("from")),
        to: opt(e.get("to")),
        question: opt(e.get("question")),
        fresh: flag(e.get("fresh")),
        auto: flag(e.get("auto")),
        files: files(e.get("files")),
        images: e.get("images").as_u64(),
    })
}

fn handoff(h: &Value) -> Option<BoardHandoff> {
    if !h.truthy() { return None; }
    Some(BoardHandoff { from: opt(h.get("from"))?, to: opt(h.get("to"))?, question: text(h.get("question")), started_at: ms(h.get("startedAt")), fresh: h.get("fresh").truthy() })
}

fn approval(a: &Value) -> Option<BoardApproval> {
    if !a.truthy() { return None; }
    let reason = match a.get("reason").as_str()? {
        "limit" => ApprovalReason::Limit,
        "offline" => ApprovalReason::Offline,
        "folder" => ApprovalReason::Folder,
        _ => return None,
    };
    Some(BoardApproval {
        from: opt(a.get("from"))?, to: opt(a.get("to"))?, note: text(a.get("note")), question: text(a.get("question")),
        fresh: a.get("fresh").truthy(), reason, at: ms(a.get("at")),
    })
}

fn next(n: &Value) -> Option<BoardNext> {
    if !n.truthy() { return None; }
    if n.get("finish").truthy() { return Some(BoardNext { kind: BoardNextKind::Finish, to: None, at: ms(n.get("at")) }); }
    Some(BoardNext { kind: BoardNextKind::HandOver, to: Some(opt(n.get("to"))?), at: ms(n.get("at")) })
}

fn run(s: &Value) -> Option<BoardRun> {
    if !s.truthy() { return None; }
    Some(BoardRun { id: opt(s.get("id"))?, at: ms(s.get("at")), manual: s.get("manual").truthy() })
}

pub fn thread(t: &Value, running: bool, waiting: bool) -> BoardThread {
    let done_at = t.get("doneAt");
    BoardThread {
        id: text(t.get("id")), title: text(t.get("title")), created_at: ms(t.get("createdAt")), updated_at: ms(t.get("updatedAt")),
        holder: opt(t.get("holder")), usual: opt(t.get("usual")), from: opt(t.get("from")), held_since: ms(t.get("heldSince")),
        borrowed_from: opt(t.get("borrowedFrom")), handoff: handoff(t.get("handoff")), error: problem(t.get("error")),
        sessions: strings(t.get("sessions")),
        participants: t.get("participants").items().iter().filter_map(|p| opt(p)).collect(),
        retired: t.get("retired").items().iter().filter_map(|r| Some(BoardRetired { agent: opt(r.get("agent"))?, session_id: opt(r.get("sessionId"))?, until: ms(r.get("until")) })).collect(),
        step: text(t.get("step")),
        done_at: done_at.as_u64().filter(|_| done_at.truthy()),
        entries: t.get("entries").items().iter().filter_map(entry).collect(),
        auto: t.get("auto").as_u64().unwrap_or(0),
        approval: approval(t.get("approval")), next: next(t.get("next")), schedule: run(t.get("schedule")),
        running, waiting,
    }
}

pub fn schedule(s: &Value, next: Option<Millis>, starting: bool) -> BoardSchedule {
    let days = s.get("days");
    let last = s.get("lastRunAt");
    BoardSchedule {
        id: text(s.get("id")), agent: text(s.get("agent")), title: text(s.get("title")), text: text(s.get("text")), cwd: text(s.get("cwd")),
        time: text(s.get("time")),
        days: days.is_array().then(|| days.items().iter().filter_map(Value::as_u64).collect()),
        enabled: s.get("enabled").truthy(), next,
        last_run_at: last.as_u64().filter(|_| last.truthy()),
        last_thread_id: opt(s.get("lastThreadId")),
        error: problem(s.get("error")),
        starting,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_is_kept_becomes_the_apps_thread() {
        let t = obj! {
            "id" => "t1", "title" => "T", "createdAt" => 1, "updatedAt" => 2, "holder" => "claude", "usual" => "claude", "from" => Value::Null,
            "heldSince" => 3, "borrowedFrom" => Value::Null, "handoff" => Value::Null, "error" => obj! { "text" => "no", "at" => 4 },
            "sessions" => obj! { "claude" => "s1" }, "cwds" => obj! { "claude" => "/x" }, "participants" => arr!["claude"], "retired" => arr![],
            "step" => "", "doneAt" => Value::Null, "auto" => 1, "unattended" => true, "waiting" => obj! { "agent" => "claude", "at" => 5 },
            "approval" => obj! { "from" => "claude", "to" => "agy", "note" => "n", "question" => "", "fresh" => false, "reason" => "limit", "why" => "6 in a row", "at" => 6 },
            "next" => obj! { "finish" => true, "summary" => "s", "at" => 7 },
            "entries" => arr![
                obj! { "id" => "a", "at" => 1, "kind" => "event", "agent" => Value::Null, "text" => "done" },
                obj! { "id" => "b", "at" => 2, "kind" => "event", "agent" => "claude", "text" => "the agent exited", "error" => true },
                obj! { "id" => "c", "at" => 3, "kind" => "agent", "agent" => "claude", "text" => "hi", "note" => false, "work" => Value::Null },
                obj! { "id" => "d", "at" => 4, "kind" => "someday" },
            ],
        };
        let v = thread(&t, false, true);
        assert_eq!(v.holder.as_deref(), Some("claude"));
        assert!(v.from.is_none() && v.handoff.is_none() && v.done_at.is_none());
        assert_eq!(v.error, Some(BoardProblem { text: "no".into(), at: 4 }));
        assert_eq!(v.approval.as_ref().map(|a| a.reason), Some(ApprovalReason::Limit));
        assert_eq!(v.next.as_ref().map(|n| n.kind), Some(BoardNextKind::Finish));
        assert_eq!(v.entries.len(), 3, "a kind this bridge does not write is left out");
        assert_eq!((v.entries[0].event, v.entries[0].text.as_deref()), (Some(BoardEvent::Done), None));
        assert_eq!((v.entries[1].event, v.entries[1].text.as_deref(), v.entries[1].error), (None, Some("the agent exited"), Some(true)));
        assert_eq!((v.entries[2].note, v.entries[2].work.as_ref()), (None, None));
        let json = crate::protocol::to_value(&v).to_json();
        assert!(!json.contains("null") && !json.contains("cwds") && !json.contains("why") && !json.contains("unattended"), "{}", json);
    }
}
