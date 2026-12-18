//! Which conversations each person has read, kept here so every Leash (phone, Mac) shows the same unread dots:
//! opening a conversation on one clears the dot on the others. Times are this bridge's clock, the same one that
//! stamps a turn's end (`turnEndedAt`), so a client compares them without any skew between devices.

use crate::json::{self, Map, Value};
use crate::protocol::SessionRead;
use crate::rt;
use std::collections::HashMap;
use std::sync::Mutex;

/// At most this many conversations are remembered (the ones read longest ago go first).
const MAX_ENTRIES: usize = 2000;

#[derive(Clone, Copy, Default, PartialEq, Debug)]
pub struct ReadMark {
    /// when it was last read (on screen, or marked read), bridge ms; 0: never
    pub seen_at: u64,
    /// marked unread by hand, whatever its turns say
    pub unread: bool,
}

pub struct Reads {
    file: Option<String>,
    marks: Mutex<HashMap<String, ReadMark>>,
}

impl Reads {
    pub fn new(file: Option<String>) -> Reads {
        let marks = file.as_deref().map(load).unwrap_or_default();
        Reads { file, marks: Mutex::new(marks) }
    }

    pub fn get(&self, sid: &str) -> ReadMark { self.marks.lock().unwrap().get(sid).copied().unwrap_or_default() }

    /// unread false: read now (clears a hand-made unread mark too); true: marked unread.
    pub fn set(&self, sid: &str, unread: bool) -> ReadMark {
        let mut m = self.marks.lock().unwrap();
        let e = m.entry(sid.to_string()).or_default();
        if unread { e.unread = true; } else { e.seen_at = e.seen_at.max(rt::now_ms()); e.unread = false; }
        let out = *e;
        if m.len() > MAX_ENTRIES {
            let mut by_age: Vec<(String, u64)> = m.iter().map(|(k, v)| (k.clone(), v.seen_at)).collect();
            by_age.sort_by_key(|(_, t)| *t);
            for (k, _) in by_age.into_iter().take(m.len() - MAX_ENTRIES) { if k != sid { m.remove(&k); } }
        }
        let snapshot = to_json(&m);
        drop(m);
        if let Some(f) = &self.file {
            if let Some(dir) = std::path::Path::new(f).parent() { let _ = std::fs::create_dir_all(dir); }
            let _ = crate::config::write_private(f, &snapshot);
        }
        out
    }

    /// A conversation's read state as the apps get it (the `read` push, the `bridge/read` result).
    pub fn wire(sid: &str, r: ReadMark) -> SessionRead {
        SessionRead { session_id: sid.to_string(), seen_at: (r.seen_at > 0).then_some(r.seen_at), marked_unread: r.unread }
    }

    /// Adds `_leash.seenAt` and `_leash.markedUnread` to each listed session.
    pub fn mark(&self, sessions: &mut Value) {
        let m = self.marks.lock().unwrap();
        let Some(list) = sessions.as_array_mut() else { return };
        for s in list.iter_mut() {
            let r = m.get(s.get("sessionId").str_or_empty()).copied().unwrap_or_default();
            let mut l = if s.get("_leash").is_object() { s.get("_leash").clone() } else { Value::object() };
            l.set("seenAt", seen_value(r));
            l.set("markedUnread", r.unread);
            s.set("_leash", l);
        }
    }
}

fn seen_value(r: ReadMark) -> Value { if r.seen_at > 0 { Value::from(r.seen_at) } else { Value::Null } }

fn to_json(m: &HashMap<String, ReadMark>) -> String {
    let mut out = Map::new();
    for (k, r) in m { out.insert(k.clone(), obj! { "seenAt" => r.seen_at, "unread" => r.unread }); }
    Value::Object(out).to_json()
}

fn load(file: &str) -> HashMap<String, ReadMark> {
    let Ok(raw) = std::fs::read_to_string(file) else { return HashMap::new() };
    let Ok(v) = json::parse(&raw) else { return HashMap::new() };
    let Some(o) = v.as_object() else { return HashMap::new() };
    o.iter().filter(|(k, _)| !k.is_empty())
        .map(|(k, r)| (k.clone(), ReadMark { seen_at: r.get("seenAt").as_u64().unwrap_or(0), unread: r.get("unread").as_bool().unwrap_or(false) }))
        .collect()
}
