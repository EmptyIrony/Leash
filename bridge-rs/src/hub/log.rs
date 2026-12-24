//! Recording what happens in a session: the log, what phones get of it, its pictures.

use super::snapshot::{self, CompactedEv, Ev};
use super::state::*;
use super::util::subagent_of;
use super::calls::params_of;
use super::{Hub, Locked};
use crate::acp::{RpcError, RpcResult};
use crate::json::Value;
use crate::media::{self, MEDIA_CHUNK};
use crate::protocol::{self, MediaChunk, MediaParams};
use crate::rt;
use crate::text::{js_len, js_slice};
use std::sync::Arc;

impl Hub {
    /// The session, made when first heard of (its cwd from session/list when known).
    pub(crate) fn session_mut<'a>(&self, st: &'a mut Locked<'_>, sid: &str, cwd: Option<&str>) -> &'a mut Session {
        if !st.sessions.has(sid) {
            let cwd = cwd.map(String::from).or_else(|| st.known_cwds.get(sid).cloned());
            st.sessions.insert(sid.to_string(), Session::new(sid, cwd));
        } else if let Some(c) = cwd.filter(|c| !c.is_empty()) {
            let s = st.sessions.get_mut(sid).unwrap();
            if s.cwd.as_deref().is_none_or(str::is_empty) { s.cwd = Some(c.to_string()); }
        }
        st.sessions.get_mut(sid).unwrap()
    }

    /// Log an update and send it to the session's phones (not during a load: its replay goes in the attach result).
    /// A tool event is logged cleaned and with the bridge's notes on the tool (toolnotes.rs).
    pub(crate) fn record(&self, st: &mut Locked<'_>, sid: &str, update: Value) {
        let project = st.project_sessions.contains_key(sid).then(|| st.project_key.clone());
        let Some(s) = st.sessions.get_mut(sid) else { return };
        s.last_active = rt::now_ms();
        // the latest command list outlives the event log's trim (attach returns it)
        if update.get("sessionUpdate").as_str() == Some("available_commands_update") && !subagent_of(&update).truthy() {
            let c = update.get("availableCommands");
            s.commands = Some(if c.is_null() { Value::Array(vec![]) } else { c.clone() });
        }
        match project {
            Some(key) => for u in s.project_notes.annotate(&key, update) { self.log_update(s, u); },
            None => self.log_update(s, update),
        }
    }

    /// A load is through: what the replay ended on.
    pub(crate) fn replayed(&self, s: &mut Session) { for u in s.project_notes.flush() { self.log_update(s, u); } }

    fn log_update(&self, s: &mut Session, update: Value) {
        let max = self.max_events;
        let update = s.tool_notes.annotate(update);
        s.seq += 1;
        let seq = s.seq;
        let entry = log_entry(s, seq, update);
        let phone = entry.phone.clone();
        s.events.push_back(entry);
        if s.events.len() > max { trim(s, max); }
        if s.loading.is_some() { return; }
        let msg = crate::protocol::UpdatePush { agent_id: self.id.clone(), session_id: s.session_id.clone(), epoch: s.epoch.clone(), seq }.frame((*phone).clone());
        for c in &s.subscribers { c.send(msg.clone()); }
    }

    /// Push a transient ACP update (not part of `s.events` or `s.archive`, e.g. `prompt_suggestions_update`)
    /// to attached subscribers with the next monotonic `seq`.
    pub(crate) fn push_ephemeral_update(&self, s: &mut Session, update: Value) {
        s.last_active = rt::now_ms();
        if s.loading.is_some() { return; }
        s.seq += 1;
        let msg = crate::protocol::UpdatePush { agent_id: self.id.clone(), session_id: s.session_id.clone(), epoch: s.epoch.clone(), seq: s.seq }.frame(update);
        for c in &s.subscribers { c.send(msg.clone()); }
    }

    /// One slice of a picture's base64, from character `offset`; the phone asks on until it has `total` characters.
    pub fn media(&self, params: &Value) -> RpcResult {
        let p: MediaParams = params_of(params)?;
        if p.session_id.is_empty() { return Err(RpcError::new(-32602, "sessionId required")); }
        if p.media_ref.is_empty() { return Err(RpcError::new(-32602, "ref required")); }
        let (sid, r) = (p.session_id.as_str(), p.media_ref.as_str());
        let offset = p.offset.unwrap_or(0) as usize;
        // a reload empties the log and the replay fills it again
        let wait = { let st = self.lock(); st.sessions.get(sid).and_then(|s| if s.media.contains_key(r) { None } else { s.loading.clone() }) };
        if let Some(d) = wait { let _ = d.wait(); }
        let st = self.lock();
        let m = st.sessions.get(sid).and_then(|s| s.media.get(r)).ok_or_else(|| RpcError::of(-32004, protocol::CallFailure::ImageNotAvailable, "image not available"))?;
        let total = js_len(&m.data);
        if offset >= total { return Err(RpcError::new(-32602, "offset out of range")); }
        Ok(protocol::to_value(&MediaChunk {
            media_ref: r.to_string(), mime_type: m.mime_type.clone(), offset: offset as u64, total: total as u64,
            data: js_slice(&m.data, offset, Some(offset + MEDIA_CHUNK)).to_string(),
        }))
    }
}

/// The update is logged whole; what phones get is made once, here, and its pictures filed for bridge/media.
fn log_entry(s: &mut Session, seq: u64, update: Value) -> LogEntry {
    let update = Arc::new(update);
    let (phone, images) = match media::phone_update_changed(&update) { Some((p, i)) => (Arc::new(p), i), None => (update.clone(), Vec::new()) };
    let refs: Vec<String> = images.iter().map(|i| i.r#ref.clone()).collect();
    for img in images {
        match s.media.get_mut(&img.r#ref) {
            Some(m) => m.uses += 1,
            None => { s.media.insert(img.r#ref, MediaItem { mime_type: img.mime_type, data: Arc::new(img.data), uses: 1 }); }
        }
    }
    LogEntry { seq, update, phone, refs }
}

const MAX_ARCHIVE_EVENTS: usize = 50_000;
const ARCHIVE_DROP_BATCH: usize = 1_000;

/// Cut the live log to `max` (evicted entries are compacted into `s.archive` for paged history);
/// a picture goes with the last live event that held it.
fn trim(s: &mut Session, max: usize) {
    while s.events.len() > max {
        let e = s.events.pop_front().unwrap();
        snapshot::append_compacted(
            &mut s.archive,
            &mut s.archive_tools,
            CompactedEv { first_seq: e.seq, ev: Ev { seq: e.seq, update: (*e.phone).clone() } },
        );
        if s.archive.len() > MAX_ARCHIVE_EVENTS {
            let drop_n = ARCHIVE_DROP_BATCH.min(s.archive.len());
            s.archive.drain(..drop_n);
            s.archive_tools.retain(|_, idx| {
                if *idx < drop_n { false } else { *idx -= drop_n; true }
            });
            s.archive_trimmed = true;
        }
        for r in e.refs {
            if let Some(m) = s.media.get_mut(&r) { m.uses -= 1; if m.uses == 0 { s.media.remove(&r); } }
        }
    }
    s.trimmed = true;
}
