//! The conversation list as it goes out (protocol::SessionEntry). Inside, a list item stays what the agent sent with
//! the bridge's `_leash` marks added (hub's session/list, then Team's and the read marks); here it becomes the wire type.

use crate::json::Value;
use crate::protocol::{SessionEntry, SessionProjectRef, SessionThreadRef};

/// A listed item as the apps get it; None for one without a sessionId (the agent's mistake: left out).
pub fn session_entry(item: &Value) -> Option<SessionEntry> {
    let sid = item.get("sessionId").as_str().filter(|s| !s.is_empty())?;
    let l = item.get("_leash");
    let text = |v: &Value| v.as_str().map(String::from);
    let t = l.get("thread");
    let thread = t.get("id").as_str().map(|id| SessionThreadRef {
        id: id.to_string(), title: t.get("title").as_str().unwrap_or("").to_string(), done: t.get("done").truthy(), earlier: t.get("earlier").truthy(),
    });
    let p = l.get("project");
    let project = p.get("id").as_str().map(|id| SessionProjectRef {
        id: id.to_string(), name: p.get("name").as_str().unwrap_or("").to_string(), task_id: text(p.get("taskId")),
        earlier: p.get("earlier").truthy(), archived: p.get("archived").truthy(),
    });
    let workspace = if l.get("workspace").is_object() {
        crate::protocol::from_value(l.get("workspace")).ok()
    } else {
        None
    };
    Some(SessionEntry {
        session_id: sid.to_string(),
        agent: l.get("agent").as_str().unwrap_or("").to_string(),
        cwd: text(item.get("cwd")).filter(|c| !c.is_empty()),
        title: text(item.get("title")),
        updated_at: text(item.get("updatedAt")),
        running: l.get("running").truthy(),
        subagents: l.get("subagents").as_u64().unwrap_or(0),
        loaded: l.get("loaded").truthy(),
        pending: l.get("pending").as_u64().unwrap_or(0),
        locked_by: text(l.get("lockedBy")),
        stop_reason: text(l.get("stopReason")),
        turn_ended_at: l.get("turnEndedAt").as_u64(),
        seen_at: l.get("seenAt").as_u64(),
        marked_unread: l.get("markedUnread").truthy(),
        thread,
        project,
        workspace,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_listed_item_becomes_the_wire_entry() {
        let item = obj! {
            "sessionId" => "s1", "cwd" => "/w", "title" => Value::Null, "updatedAt" => "2026-12-13T11:10:00.000Z", "_meta" => obj! { "x" => 1 },
            "_leash" => obj! { "agent" => "claude", "running" => false, "subagents" => 2, "loaded" => true, "lockedBy" => Value::Null, "pending" => 1,
                "stopReason" => "end_turn", "turnEndedAt" => 1797300000000u64, "seenAt" => Value::Null, "markedUnread" => true,
                "thread" => obj! { "id" => "t1", "title" => "Fix it", "done" => false } },
        };
        let e = session_entry(&item).unwrap();
        assert_eq!(e.agent, "claude");
        assert_eq!(e.title, None);
        assert_eq!((e.subagents, e.pending, e.turn_ended_at, e.seen_at), (2, 1, Some(1797300000000), None));
        assert_eq!(e.thread, Some(SessionThreadRef { id: "t1".into(), title: "Fix it".into(), done: false, earlier: false }));
        assert!(e.marked_unread && e.loaded && !e.running);
        assert!(session_entry(&obj! { "cwd" => "/w" }).is_none());
    }
}
