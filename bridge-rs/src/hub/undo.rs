//! "Undo to this point": per-turn conversation rollback (native ACP rewind, per-turn session/fork, or Turn-0 fresh
//! session) combined with optional git-backed workspace file checkpoints captured before each turn.

use super::snapshot::{append_compacted, CompactedEv};
use super::state::*;
use super::util::{spread, subagent_of};
use super::calls::params_of;
use super::{subagents_running, Core, Hub, HubEvent};
use crate::acp::{AcpProcess, RpcError, RpcResult};
use crate::client::ClientRef;
use crate::json::Value;
use crate::platform;
use crate::protocol::{self, AgentFeature, CallFailure, CallProblem, RewindRefusal, FileRevertUnavailable, ForkParams, ForkResult, SessionCreatedPush, SessionRewoundPush, UndoKind, UndoParams, UndoPlan, UndoPreview, UndoPreviewParams, UndoResult, UndoUnavailable};
use crate::rt;
use crate::text::js_trim;
use std::collections::{HashMap, HashSet};
use std::sync::Arc;

const MAX_CHECKPOINT_SESSIONS: usize = 200;
const MAX_CHECKPOINTS_PER_SESSION: usize = 40;
const CHECKPOINT_CREATE_TIMEOUT_MS: u64 = 5000;
const CHECKPOINT_DIFF_TIMEOUT_MS: u64 = 10000;
const CHECKPOINT_RESTORE_TIMEOUT_MS: u64 = 30000;

/// A visible top-level user turn extracted from a session's event history.
#[derive(Clone, Debug)]
pub(crate) struct ResolvedTurn {
    pub index: usize,
    pub first_seq: u64,
    pub last_seq: u64,
    pub message_id: Option<String>,
    pub prompt_text: String,
    pub prev_agent_message_id: Option<String>,
    pub cursor_id: Option<String>,
    pub cursor_can_rewind: bool,
    pub cursor_can_fork: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum UndoStrategy {
    Rewind { method: &'static str, cursor_id: String },
    ForkCursor { cursor_id: String },
    ForkAirMessage { message_id: String },
    NewSession,
}

impl UndoStrategy {
    pub fn kind(&self) -> UndoKind {
        match self {
            UndoStrategy::Rewind { .. } => UndoKind::Rewind,
            UndoStrategy::ForkCursor { .. } | UndoStrategy::ForkAirMessage { .. } => UndoKind::Fork,
            UndoStrategy::NewSession => UndoKind::NewSession,
        }
    }
}

/// Deterministic FNV-1a 64-bit hex hash of normalized prompt text (first 512 chars) for matching checkpoints across reloads.
pub(crate) fn prompt_hash(text: &str) -> String {
    let norm: String = text.split_whitespace().collect::<Vec<_>>().join(" ");
    let mut h: u64 = 0xcbf29ce484222325;
    for b in norm.bytes().take(512) {
        h ^= b as u64;
        h = h.wrapping_mul(0x100000001b3);
    }
    format!("{:016x}", h)
}

fn is_continuation_or_shell_user_text(text: &str) -> bool {
    let t = text.trim_start();
    t.starts_with("<bash-stdout>")
        || t.starts_with("<local-command-stdout>")
        || t.starts_with("<bash-stderr>")
        || t.starts_with("<local-command-stderr>")
        || t.starts_with("<bash-input>")
        || t.starts_with("<leash-continue>")
}

/// Extract text representation of a user_message_chunk content block (for prompt restoration & hashing).
fn user_block_text(u: &Value) -> String {
    let c = u.get("content");
    match c.get("type").as_str() {
        Some("text") => c.get("text").as_str().unwrap_or("").to_string(),
        Some("resource_link") => super::util::link_text(c),
        _ => String::new(),
    }
}

/// Scan the full event history (`archive` + `events`) of a session and extract every undoable top-level user turn,
/// together with its preceding agent messageId (for agy AIR fork) and any attached `cursor_update`.
pub(crate) fn extract_turns(s: &Session) -> Vec<ResolvedTurn> {
    let mut turns: Vec<ResolvedTurn> = Vec::new();
    let mut last_agent_msg_id: Option<String> = None;
    let mut in_user_turn = false;
    let mut turn_has_agent_activity = false;
    let mut pending_after_cursor: Option<(String, bool, bool)> = None;

    let mut visit = |first_seq: u64, seq: u64, u: &Value| {
        if subagent_of(u).truthy() {
            return;
        }
        let kind = u.get("sessionUpdate").as_str().unwrap_or("");
        match kind {
            "user_message_chunk" => {
                let text = user_block_text(u);
                if is_continuation_or_shell_user_text(&text) {
                    in_user_turn = false;
                    return;
                }
                let mid = u.get("messageId").as_str().filter(|m| !m.is_empty()).map(String::from);
                let synthetic = u.at(&["_meta", "leash", "synthetic"]).truthy();
                let merge_with_prev = in_user_turn
                    && turns.last().is_some_and(|prev| {
                        match (&prev.message_id, &mid) {
                            (Some(a), Some(b)) => a == b,
                            (None, None) => true,
                            _ => false,
                        }
                    });
                if merge_with_prev {
                    let prev = turns.last_mut().unwrap();
                    prev.last_seq = prev.last_seq.max(seq);
                    if !text.is_empty() {
                        if synthetic && !prev.prompt_text.is_empty() {
                            prev.prompt_text.push('\n');
                        }
                        prev.prompt_text.push_str(&text);
                    }
                } else {
                    let (cursor_id, cursor_can_rewind, cursor_can_fork) = match pending_after_cursor.take() {
                        Some((cid, rw, fk)) => (Some(cid), rw, fk),
                        None => (None, false, false),
                    };
                    turns.push(ResolvedTurn {
                        index: turns.len(),
                        first_seq,
                        last_seq: seq,
                        message_id: mid,
                        prompt_text: text,
                        prev_agent_message_id: last_agent_msg_id.clone(),
                        cursor_id,
                        cursor_can_rewind,
                        cursor_can_fork,
                    });
                    in_user_turn = true;
                    turn_has_agent_activity = false;
                }
            }
            "agent_message_chunk" | "agent_thought_chunk" => {
                in_user_turn = false;
                turn_has_agent_activity = true;
                if let Some(mid) = u.get("messageId").as_str().filter(|m| !m.is_empty()) {
                    last_agent_msg_id = Some(mid.to_string());
                }
            }
            "tool_call" | "tool_call_update" => {
                in_user_turn = false;
                turn_has_agent_activity = true;
            }
            "cursor_update" => {
                let Some(cid) = u.get("cursorId").as_str().filter(|c| !c.is_empty()) else { return };
                let caps = u.get("capabilities");
                let can_rewind = caps.get("rewind").truthy();
                let can_fork = caps.get("fork").truthy();
                let anchor = u.get("anchor");
                let a_type = anchor.get("type").as_str().unwrap_or("");
                let a_pos = anchor.get("position").as_str().unwrap_or("");
                if a_type == "user_message" && a_pos == "before" {
                    let a_mid = anchor.get("messageId").as_str().filter(|m| !m.is_empty());
                    let idx = a_mid
                        .and_then(|m| turns.iter().rposition(|t| t.message_id.as_deref() == Some(m)))
                        .or_else(|| turns.len().checked_sub(1));
                    if let Some(i) = idx {
                        let t = &mut turns[i];
                        t.cursor_id = Some(cid.to_string());
                        t.cursor_can_rewind = can_rewind;
                        t.cursor_can_fork = can_fork;
                    }
                } else if a_pos == "after" {
                    // Live codex-acp emits cursor_update(position: "after" prev turn's last entity) right after the
                    // synthetic user_message_chunk of the new turn. If the current turn hasn't produced agent output
                    // yet, attach directly to it; otherwise hold it for the upcoming user turn.
                    if !turn_has_agent_activity && turns.last().is_some_and(|t| t.cursor_id.is_none()) {
                        let t = turns.last_mut().unwrap();
                        t.cursor_id = Some(cid.to_string());
                        t.cursor_can_rewind = can_rewind;
                        t.cursor_can_fork = can_fork;
                    } else {
                        pending_after_cursor = Some((cid.to_string(), can_rewind, can_fork));
                    }
                }
            }
            _ => {}
        }
    };

    for item in &s.archive {
        visit(item.first_seq, item.ev.seq, &item.ev.update);
    }
    for e in &s.events {
        visit(e.seq, e.seq, &e.update);
    }
    turns
}

fn find_target_turn<'a>(turns: &'a [ResolvedTurn], seq: Option<u64>, message_id: Option<&str>, user_index: Option<u64>) -> Option<&'a ResolvedTurn> {
    if let Some(seq) = seq.filter(|&n| n > 0) {
        if let Some(t) = turns.iter().find(|t| t.first_seq <= seq && seq <= t.last_seq) {
            return Some(t);
        }
    }
    if let Some(mid) = message_id.filter(|m| !m.is_empty()) {
        if let Some(t) = turns.iter().rev().find(|t| t.message_id.as_deref() == Some(mid)) {
            return Some(t);
        }
    }
    if let Some(idx) = user_index {
        if let Some(t) = turns.get(idx as usize) {
            return Some(t);
        }
    }
    None
}

fn choose_strategy(turn: &ResolvedTurn, rewind_method: Option<&'static str>, can_fork: bool) -> Option<UndoStrategy> {
    // claude-agent-acp v1 enables session/rewind when clientCapabilities.session.{cursors,rewind} is declared
    // and marks cursors with capabilities.rewind without advertising sessionCapabilities.rewind in initialize.
    if let Some(cid) = turn.cursor_id.as_ref() {
        if turn.cursor_can_rewind {
            return Some(UndoStrategy::Rewind {
                method: rewind_method.unwrap_or("session/rewind"),
                cursor_id: cid.clone(),
            });
        }
    }
    if turn.index > 0 && can_fork {
        if let Some(cid) = turn.cursor_id.as_ref() {
            if turn.cursor_can_fork {
                return Some(UndoStrategy::ForkCursor { cursor_id: cid.clone() });
            }
        }
        if let Some(mid) = turn.prev_agent_message_id.as_ref() {
            return Some(UndoStrategy::ForkAirMessage { message_id: mid.clone() });
        }
    }
    if turn.index == 0 && (rewind_method.is_some() || can_fork) {
        return Some(UndoStrategy::NewSession);
    }
    None
}

fn match_checkpoint<'a>(list: &'a [FileCheckpoint], turn: &ResolvedTurn) -> Option<&'a FileCheckpoint> {
    if let Some(cp) = list.iter().rev().find(|c| c.first_seq > 0 && c.first_seq >= turn.first_seq && c.first_seq <= turn.last_seq) {
        return Some(cp);
    }
    if let Some(mid) = turn.message_id.as_deref() {
        if let Some(cp) = list.iter().rev().find(|c| c.message_id.as_deref() == Some(mid)) {
            return Some(cp);
        }
    }
    let hash = prompt_hash(&turn.prompt_text);
    list.iter().rev().find(|c| c.turn_index == turn.index && c.prompt_hash == hash)
}

pub(crate) fn load_checkpoints(state_dir: Option<&str>, id: &str) -> HashMap<String, Vec<FileCheckpoint>> {
    let Some(dir) = state_dir else { return HashMap::new() };
    let path = platform::join(platform::Platform::current(), &[dir, &format!("checkpoints-{}.json", id)]);
    let Ok(raw) = std::fs::read_to_string(&path) else { return HashMap::new() };
    let Ok(v) = crate::json::parse(&raw) else { return HashMap::new() };
    let mut out = HashMap::new();
    let Some(obj) = v.as_object() else { return out };
    for (sid, arr) in obj.iter() {
        let mut list = Vec::new();
        for item in arr.items() {
            let tree = item.get("tree").str_or_empty();
            let root = item.get("root").str_or_empty();
            if tree.is_empty() || root.is_empty() { continue; }
            list.push(FileCheckpoint {
                turn_index: item.get("turnIndex").as_u64().unwrap_or(0) as usize,
                prompt_hash: item.get("promptHash").str_or_empty().to_string(),
                first_seq: 0, // seq numbers are session-load-scoped; match by turnIndex + promptHash after restart
                message_id: item.get("messageId").as_str().filter(|s| !s.is_empty()).map(String::from),
                tree: tree.to_string(),
                root: root.to_string(),
                head: item.get("head").as_str().filter(|s| !s.is_empty()).map(String::from),
                at: item.get("at").as_u64().unwrap_or(0),
            });
        }
        if !list.is_empty() {
            out.insert(sid.clone(), list);
        }
    }
    out
}

fn serialize_checkpoints(map: &HashMap<String, Vec<FileCheckpoint>>) -> Value {
    // Keep most recently updated sessions within cap.
    let mut entries: Vec<(&String, &Vec<FileCheckpoint>, u64)> = map
        .iter()
        .filter(|(_, v)| !v.is_empty())
        .map(|(k, v)| (k, v, v.iter().map(|c| c.at).max().unwrap_or(0)))
        .collect();
    entries.sort_by(|a, b| b.2.cmp(&a.2));
    entries.truncate(MAX_CHECKPOINT_SESSIONS);

    let mut out = Value::object();
    for (sid, list, _) in entries {
        let start = list.len().saturating_sub(MAX_CHECKPOINTS_PER_SESSION);
        let arr: Vec<Value> = list[start..]
            .iter()
            .map(|c| {
                obj! {
                    "turnIndex" => c.turn_index,
                    "promptHash" => c.prompt_hash.as_str(),
                    "messageId" => c.message_id.clone(),
                    "tree" => c.tree.as_str(),
                    "root" => c.root.as_str(),
                    "head" => c.head.clone(),
                    "at" => c.at,
                }
            })
            .collect();
        out.set(sid.as_str(), Value::Array(arr));
    }
    out
}

impl Core {
    pub(crate) fn checkpoints_file(&self) -> Option<String> {
        self.state_dir.as_ref().map(|d| platform::join(platform::Platform::current(), &[d, &format!("checkpoints-{}.json", self.id)]))
    }

    pub(crate) fn persist_checkpoints_snapshot(&self, snapshot: Value) {
        let Some(path) = self.checkpoints_file() else { return };
        if let Some(dir) = std::path::Path::new(&path).parent() {
            let _ = std::fs::create_dir_all(dir);
        }
        if let Err(e) = crate::config::write_private(&path, &snapshot.to_json()) {
            self.log(format!("failed to persist checkpoints: {}", e));
        }
    }
}

impl Hub {
    /// Capture a git working-tree snapshot via helper.mjs before a turn runs. Never blocks or fails a turn.
    pub(crate) fn capture_checkpoint(&self, cwd: &str) -> Option<(String, String, Option<String>)> {
        if cwd.is_empty() { return None; }
        let helper = self.helper_or_local();
        let r = self.run_helper(
            &["checkpoint-create".into(), cwd.to_string()],
            CHECKPOINT_CREATE_TIMEOUT_MS,
            Some(&helper),
            None,
        ).ok()?;
        if !r.get("supported").truthy() { return None; }
        let tree = r.get("tree").as_str().filter(|s| !s.is_empty())?.to_string();
        let root = r.get("root").as_str().filter(|s| !s.is_empty())?.to_string();
        let head = r.get("head").as_str().filter(|s| !s.is_empty()).map(String::from);
        Some((tree, root, head))
    }

    /// Record a captured checkpoint for a freshly echoed user turn and persist in the background.
    pub(crate) fn record_turn_checkpoint(
        &self,
        st: &mut State,
        sid: &str,
        turn_index: usize,
        first_seq: u64,
        prompt_text: &str,
        captured: (String, String, Option<String>),
    ) {
        let (tree, root, head) = captured;
        let cp = FileCheckpoint {
            turn_index,
            prompt_hash: prompt_hash(prompt_text),
            first_seq,
            message_id: None,
            tree,
            root,
            head,
            at: rt::now_ms(),
        };
        let list = st.checkpoints.entry(sid.to_string()).or_default();
        list.retain(|c| c.turn_index < turn_index);
        list.push(cp);
        if list.len() > MAX_CHECKPOINTS_PER_SESSION {
            let drop_n = list.len() - MAX_CHECKPOINTS_PER_SESSION;
            list.drain(..drop_n);
        }
        let snapshot = serialize_checkpoints(&st.checkpoints);
        let h = self.clone();
        rt::spawn("save-checkpoints", move || h.persist_checkpoints_snapshot(snapshot));
    }

    /// Preview what "Undo to this point" will do for a target user message (mode, removed turns, modified files).
    pub fn undo_preview(&self, params: &Value) -> RpcResult {
        let p: UndoPreviewParams = params_of(params)?;
        let sid = p.session_id.as_str();
        if sid.is_empty() { return Err(RpcError::new(-32602, "sessionId required")); }
        let unavailable = |why| Ok(protocol::to_value(&UndoPreview { plan: None, unavailable: Some(why) }));
        let (turn, turns_removed, strategy, checkpoint) = {
            let st = self.lock();
            self.require_agent(&st)?;
            let s = st.sessions.get(sid).ok_or_else(|| RpcError::of(-32004, CallFailure::UnknownSession, "unknown session"))?;
            if !s.loaded {
                return Err(RpcError::of(-32004, CallFailure::NotAttached, "attach to the session before undoing"));
            }
            if s.running || s.shell_running || subagents_running(&st, sid) > 0 {
                return unavailable(UndoUnavailable::Busy);
            }
            let turns = extract_turns(s);
            let Some(target) = find_target_turn(&turns, p.seq, p.message_id.as_deref(), p.user_index).cloned() else {
                return unavailable(UndoUnavailable::MessageNotFound);
            };
            let rewind_method = Core::rewind_method(&st);
            let can_fork = Core::can_fork_btw(&st);
            let Some(strategy) = choose_strategy(&target, rewind_method, can_fork) else {
                return unavailable(UndoUnavailable::Unsupported);
            };
            let turns_removed = turns.len().saturating_sub(target.index);
            let cp = st.checkpoints.get(sid).and_then(|l| match_checkpoint(l, &target)).cloned();
            (target, turns_removed, strategy, cp)
        };

        let mut can_revert_files = false;
        let mut changed_files: Vec<String> = Vec::new();
        let mut changed_file_count: u64 = 0;
        let mut head_changed = false;
        let mut file_revert_unavailable = Some(FileRevertUnavailable::NoCheckpoint);

        if let Some(cp) = checkpoint {
            let helper = self.helper_or_local();
            let mut args = vec!["checkpoint-diff".into(), cp.root.clone(), cp.tree.clone()];
            if let Some(head) = &cp.head { args.push(head.clone()); }
            match self.run_helper(&args, CHECKPOINT_DIFF_TIMEOUT_MS, Some(&helper), None) {
                Ok(diff) if diff.get("supported").truthy() => {
                    can_revert_files = true;
                    file_revert_unavailable = None;
                    changed_file_count = diff.get("changedFileCount").as_u64().unwrap_or(0);
                    changed_files = diff.get("files").items().iter().filter_map(|f| f.as_str().map(String::from)).collect();
                    head_changed = diff.get("headChanged").truthy();
                }
                // helper.mjs checkpointDiff's reasons
                Ok(diff) => {
                    file_revert_unavailable = Some(match diff.get("reason").as_str() {
                        Some("not_git") => FileRevertUnavailable::NotGit,
                        Some("missing_tree") | Some("invalid_tree") => FileRevertUnavailable::MissingTree,
                        _ => FileRevertUnavailable::DiffFailed,
                    });
                }
                Err(_) => {
                    file_revert_unavailable = Some(FileRevertUnavailable::DiffFailed);
                }
            }
        }

        Ok(protocol::to_value(&UndoPreview {
            plan: Some(UndoPlan {
                mode: strategy.kind(),
                prompt_text: turn.prompt_text,
                turn_index: turn.index as u64,
                turns_removed: turns_removed as u64,
                can_revert_files,
                changed_file_count,
                changed_files,
                head_changed,
                file_revert_unavailable,
            }),
            unavailable: None,
        }))
    }

    /// Execute "Undo to this point": optionally restore workspace files, then rewind in-place or branch via session/fork / session/new.
    pub fn undo(&self, client: Option<&ClientRef>, params: &Value) -> RpcResult {
        let p: UndoParams = params_of(params)?;
        if p.session_id.is_empty() { return Err(RpcError::new(-32602, "sessionId required")); }
        let sid = p.session_id.clone();
        let revert_files = p.revert_files;
        self.check_lock(&sid, true, self.locks_max_age_ms)?;

        let (agent, target, strategy, checkpoint, cwd, phone_use) = {
            let st = self.lock();
            let agent = self.require_agent(&st)?;
            let s = st.sessions.get(&sid).ok_or_else(|| RpcError::of(-32004, CallFailure::UnknownSession, "unknown session"))?;
            if !s.loaded {
                if s.released_elsewhere {
                    return Err(RpcError::of(-32021, CallFailure::ChangedElsewhere, "conversation changed on another device; reload it before undoing"));
                }
                return Err(RpcError::of(-32004, CallFailure::NotAttached, "attach to the session before undoing"));
            }
            if s.running || s.shell_running || subagents_running(&st, &sid) > 0 {
                return Err(RpcError::of(-32022, CallFailure::AgentWorking, "wait until the current turn finishes before undoing"));
            }
            if st.pending.values().any(|p| p.session_id == sid) {
                return Err(RpcError::of(-32022, CallFailure::RequestsPending, "resolve pending requests before undoing"));
            }
            let turns = extract_turns(s);
            let target = find_target_turn(&turns, p.seq, p.message_id.as_deref(), p.user_index).cloned().ok_or_else(|| RpcError::of(-32004, CallFailure::MessageNotFound, "message not found in session history"))?;
            let rewind_method = Core::rewind_method(&st);
            let can_fork = Core::can_fork_btw(&st);
            let strategy = choose_strategy(&target, rewind_method, can_fork)
                .ok_or_else(|| RpcError::of(-32601, CallProblem::unsupported(&self.id, AgentFeature::UndoHere), format!("{} does not support undoing to this message", self.label)))?;
            let cp = st.checkpoints.get(&sid).and_then(|l| match_checkpoint(l, &target)).cloned();
            let cwd = s.cwd.clone().filter(|c| !c.is_empty()).unwrap_or_else(|| self.home.clone());
            (agent, target, strategy, cp, cwd, self.phone.has(&sid))
        };

        // 1. Optional workspace file rollback (runs before mutating conversation history).
        let mut files_reverted = false;
        let mut reverted_file_count: u64 = 0;
        if revert_files {
            let cp = checkpoint.ok_or_else(|| RpcError::of(-32031, CallFailure::NoCheckpoint, "no file checkpoint recorded for this message"))?;
            let helper = self.helper_or_local();
            let restored = self.run_helper(
                &["checkpoint-restore".into(), cp.root.clone(), cp.tree.clone()],
                CHECKPOINT_RESTORE_TIMEOUT_MS,
                Some(&helper),
                None,
            )?;
            files_reverted = restored.get("restored").truthy();
            reverted_file_count = restored.get("revertedFileCount").as_u64().unwrap_or(0);
        }

        // 2. Conversation rollback according to resolved strategy.
        match strategy {
            UndoStrategy::Rewind { method, cursor_id } => {
                self.undo_via_rewind(&agent, &sid, method, &cursor_id, &target, files_reverted, reverted_file_count)
            }
            UndoStrategy::ForkCursor { cursor_id } => {
                self.undo_via_fork(client, &agent, &sid, &cwd, phone_use, &target, Some(&cursor_id), None, files_reverted, reverted_file_count)
            }
            UndoStrategy::ForkAirMessage { message_id } => {
                self.undo_via_fork(client, &agent, &sid, &cwd, phone_use, &target, None, Some(&message_id), files_reverted, reverted_file_count)
            }
            UndoStrategy::NewSession => {
                self.undo_via_new_session(client, &agent, &sid, &cwd, phone_use, &target, files_reverted, reverted_file_count)
            }
        }
    }

    fn undo_via_rewind(
        &self,
        agent: &AcpProcess,
        sid: &str,
        method: &'static str,
        cursor_id: &str,
        target: &ResolvedTurn,
        files_reverted: bool,
        reverted_file_count: u64,
    ) -> RpcResult {
        let req = obj! { "sessionId" => sid, "cursorId" => cursor_id };
        let res = match agent.call(method, req.clone(), 30000) {
            Ok(r) => r,
            Err(e) if method == "session/rewind" && e.code == -32601 => {
                agent.call("_session/rewind", req, 30000)?
            }
            Err(e) => return Err(e),
        };
        if res.get("rewound").as_bool() == Some(false) {
            let reason = res.get("reason").as_str().unwrap_or("refused");
            let (why, msg) = match reason {
                "busy" => (RewindRefusal::Busy, "the agent is busy; wait until the turn finishes"),
                "backgroundWork" => (RewindRefusal::BackgroundWork, "background tasks or subagents are still running"),
                "providerRefused" => (RewindRefusal::ProviderRefused, "the agent refused to rewind this conversation"),
                _ => (RewindRefusal::Refused, "rewind refused by agent"),
            };
            return Err(RpcError::of(-32025, CallProblem { rewind: Some(why), ..CallFailure::RewindRefused.into() }, msg));
        }

        let gone;
        let (epoch, last_seq, cp_snapshot) = {
            let mut st = self.lock();
            if !Self::same_agent(&st, agent) {
                return Err(RpcError::of(-32099, CallFailure::AgentRestarted, "agent restarted during undo"));
            }
            let Some(s) = st.sessions.get_mut(sid) else {
                return Err(RpcError::of(-32004, CallFailure::UnknownSession, "unknown session"));
            };
            gone = updates_from(s, target.first_seq);
            truncate_session_before(s, target.first_seq);
            let epoch = s.epoch.clone();
            let last_seq = s.seq;
            if let Some(list) = st.checkpoints.get_mut(sid) {
                list.retain(|c| c.turn_index < target.index);
            }
            self.forget_cache(&mut st, sid);
            st.outbox.push(HubEvent::Rewound { session_id: sid.to_string() });
            let snap = serialize_checkpoints(&st.checkpoints);
            self.broadcast(protocol::push("session_rewound", &SessionRewoundPush { agent_id: self.id.clone(), session_id: sid.to_string(), epoch: epoch.clone(), last_seq }));
            (epoch, last_seq, snap)
        };
        self.abandoned(sid, Some(&gone), None);

        let h = self.clone();
        rt::spawn("save-checkpoints", move || h.persist_checkpoints_snapshot(cp_snapshot));

        Ok(protocol::to_value(&UndoResult {
            mode: UndoKind::Rewind,
            session_id: sid.to_string(),
            new_session_id: None,
            epoch: Some(epoch),
            last_seq: Some(last_seq),
            prompt_text: target.prompt_text.clone(),
            files_reverted,
            reverted_file_count,
        }))
    }

    /// Fork an existing conversation into a new independent session — either at its latest point (whole session)
    /// or after a specific assistant reply (`seq` / `messageId`), leaving the original session intact.
    pub fn fork_session(&self, client: Option<&ClientRef>, params: &Value) -> RpcResult {
        let fp: ForkParams = params_of(params)?;
        if fp.session_id.is_empty() { return Err(RpcError::new(-32602, "sessionId required")); }
        let sid = fp.session_id.clone();
        self.check_lock(&sid, true, self.locks_max_age_ms)?;

        let (agent, cwd, phone_use, cut_seq, max_cp_turn, cursor_id, air_message_id) = {
            let st = self.lock();
            let agent = self.require_agent(&st)?;
            if !Core::can_fork_btw(&st) {
                return Err(RpcError::of(-32601, CallProblem::unsupported(&self.id, AgentFeature::Fork), format!("{} does not support forking conversations", self.label)));
            }
            let s = st.sessions.get(&sid).ok_or_else(|| RpcError::of(-32004, CallFailure::UnknownSession, "unknown session"))?;
            if !s.loaded {
                if s.released_elsewhere {
                    return Err(RpcError::of(-32021, CallFailure::ChangedElsewhere, "conversation changed on another device; reload it before forking"));
                }
                return Err(RpcError::of(-32004, CallFailure::NotAttached, "attach to the session before forking"));
            }
            if s.running || s.shell_running || subagents_running(&st, &sid) > 0 {
                return Err(RpcError::of(-32022, CallFailure::AgentWorking, "wait until the current turn finishes before forking"));
            }
            if st.pending.values().any(|p| p.session_id == sid) {
                return Err(RpcError::of(-32022, CallFailure::RequestsPending, "resolve pending requests before forking"));
            }

            let req_seq = fp.seq.filter(|&n| n > 0);
            let req_mid = fp.message_id.clone().filter(|m| !m.is_empty());
            let mut cut_seq: Option<u64> = None;
            let mut max_cp_turn: Option<usize> = None;
            let mut cursor_id: Option<String> = None;
            let mut air_message_id: Option<String> = None;

            if req_seq.is_some() || req_mid.is_some() {
                let turns = extract_turns(s);
                let anchor_seq = find_agent_message_seq(s, req_seq, req_mid.as_deref())
                    .ok_or_else(|| RpcError::of(-32004, CallFailure::MessageNotFound, "message not found in session history"))?;
                if let Some(turn_idx) = turns.iter().rposition(|t| t.first_seq <= anchor_seq) {
                    if let Some(next_turn) = turns.get(turn_idx + 1) {
                        cut_seq = Some(next_turn.first_seq);
                        max_cp_turn = Some(next_turn.index);
                        if let Some(cid) = next_turn.cursor_id.as_ref().filter(|_| next_turn.cursor_can_fork) {
                            cursor_id = Some(cid.clone());
                        } else if let Some(mid) = req_mid.or_else(|| next_turn.prev_agent_message_id.clone()) {
                            air_message_id = Some(mid);
                        } else {
                            return Err(RpcError::of(-32601, CallProblem::unsupported(&self.id, AgentFeature::ForkMidway), format!("{} only supports forking from the end of this conversation", self.label)));
                        }
                    }
                }
            }

            let cwd = s.cwd.clone().filter(|c| !c.is_empty()).unwrap_or_else(|| self.home.clone());
            (agent, cwd, self.phone.has(&sid), cut_seq, max_cp_turn, cursor_id, air_message_id)
        };

        let new_sid = self.exec_fork(
            client,
            &agent,
            &sid,
            &cwd,
            phone_use,
            cut_seq,
            max_cp_turn,
            cursor_id.as_deref(),
            air_message_id.as_deref(),
            false,
        )?;

        Ok(protocol::to_value(&ForkResult { session_id: new_sid, parent_session_id: sid, cwd }))
    }

    #[allow(clippy::too_many_arguments)]
    fn undo_via_fork(
        &self,
        client: Option<&ClientRef>,
        agent: &AcpProcess,
        sid: &str,
        cwd: &str,
        phone_use: bool,
        target: &ResolvedTurn,
        cursor_id: Option<&str>,
        air_message_id: Option<&str>,
        files_reverted: bool,
        reverted_file_count: u64,
    ) -> RpcResult {
        let new_sid = self.exec_fork(
            client,
            agent,
            sid,
            cwd,
            phone_use,
            Some(target.first_seq),
            Some(target.index),
            cursor_id,
            air_message_id,
            true,
        )?;
        let gone = self.lock().sessions.get(sid).map(|s| updates_from(s, target.first_seq)).unwrap_or_default();
        self.abandoned(sid, Some(&gone), Some(&new_sid));
        Ok(protocol::to_value(&UndoResult {
            mode: UndoKind::Fork,
            session_id: sid.to_string(),
            new_session_id: Some(new_sid),
            epoch: None,
            last_seq: None,
            prompt_text: target.prompt_text.clone(),
            files_reverted,
            reverted_file_count,
        }))
    }

    #[allow(clippy::too_many_arguments)]
    fn exec_fork(
        &self,
        client: Option<&ClientRef>,
        agent: &AcpProcess,
        sid: &str,
        cwd: &str,
        phone_use: bool,
        cut_seq: Option<u64>,
        max_cp_turn: Option<usize>,
        cursor_id: Option<&str>,
        air_message_id: Option<&str>,
        undo: bool,
    ) -> RpcResult<String> {
        let agent_cwd = self.agent_cwd(sid, Some(cwd));
        let phone = if phone_use { Some(self.phone.declare()) } else { None };
        let client_id = client.map(|c| c.wire_id());
        let project = self.lock().project_sessions.get(sid).cloned();
        // the conversation that takes a coordinator's place after an undo has its tools; a copy of it has not
        let coordinator = project.clone().filter(|p| undo && !p.is_empty());
        let ext = self.extensions_for_fork(&agent_cwd, sid, coordinator.as_deref(), client_id.as_deref())?;
        let drop_all = |phone: &Option<Value>, ext: &Value| {
            if let Some(p) = phone { self.phone.drop_server(p.get("serverId").str_or_empty()); }
            if let Some(e) = &self.extensions { if !ext.is_null() { e.drop_ids(ext.get("ids")); } }
        };
        let mut mcp: Vec<Value> = Vec::new();
        if let Some(p) = &phone { mcp.push(p.clone()); }
        mcp.extend(ext.get("mcpServers").items().iter().cloned());

        let mut fork_params = obj! {
            "sessionId" => sid,
            "cwd" => agent_cwd.as_str(),
            "mcpServers" => mcp,
        };
        if let Some(cid) = cursor_id {
            fork_params.set("cursorId", cid);
        }
        if let Some(mid) = air_message_id {
            fork_params.set("_meta", obj! {
                "jetbrains" => obj! {
                    "air" => obj! {
                        "fork" => obj! { "messageId" => mid }
                    }
                }
            });
        }

        let fork_ws = self.workspace_peers.as_ref().and_then(|p| p.session_workspace(&sid));
        let call = {
            let st = self.lock();
            self.with_session_meta_for(self.with_prompts(&st, fork_params, ext.get("prompts")), &ext, fork_ws.as_ref())
        };
        let forked = match agent.call("session/fork", call, 30000) {
            Ok(r) => r,
            Err(e) => {
                drop_all(&phone, &ext);
                return Err(e);
            }
        };
        let new_sid = forked.get("sessionId").as_str().filter(|s| !s.is_empty())
            .ok_or_else(|| RpcError::internal("session/fork returned no sessionId"))?
            .to_string();

        if let Some(p) = &phone { self.phone.bind(p.get("serverId").str_or_empty(), &new_sid); }
        if let Some(e) = &self.extensions { if !ext.is_null() { e.bind(ext.get("ids"), &new_sid); } }

        let cut = cut_seq.unwrap_or(u64::MAX);
        let (parent_config_options, parent_modes, cp_snapshot) = {
            let mut st = self.lock();
            if !Self::same_agent(&st, agent) {
                return Err(RpcError::of(-32099, CallFailure::AgentRestarted, "agent restarted during fork"));
            }
            let (
                copied_archive,
                copied_archive_tools,
                copied_archive_trimmed,
                copied_events,
                copied_media,
                copied_seq,
                copied_trimmed,
                parent_cfg,
                parent_modes,
                parent_chosen_mode,
                parent_auto_approve,
                parent_commands,
                parent_title,
                parent_title_source,
            ) = match st.sessions.get(sid) {
                Some(parent) => {
                    let (arch, tools, evs, med, seq) = clone_history_before(parent, cut);
                    (
                        arch,
                        tools,
                        parent.archive_trimmed,
                        evs,
                        med,
                        seq,
                        parent.trimmed,
                        parent.config_options.clone(),
                        parent.modes.clone(),
                        parent.chosen_mode.clone(),
                        parent.auto_approve,
                        parent.commands.clone(),
                        parent.title.clone(),
                        parent.title_source,
                    )
                }
                None => (
                    Vec::new(),
                    HashMap::new(),
                    false,
                    std::collections::VecDeque::new(),
                    HashMap::new(),
                    0,
                    false,
                    Value::Null,
                    Value::Null,
                    None,
                    false,
                    None,
                    Value::Null,
                    TitleSource::None,
                ),
            };

            let copied_notes = st.sessions.get(sid).map(|p| p.tool_notes.clone()).unwrap_or_default();
            let s = self.session_mut(&mut st, &new_sid, Some(&agent_cwd));
            s.archive = copied_archive;
            s.tool_notes = copied_notes;
            s.archive_tools = copied_archive_tools;
            s.archive_trimmed = copied_archive_trimmed;
            s.events = copied_events;
            s.media = copied_media;
            s.seq = copied_seq;
            s.trimmed = copied_trimmed;
            s.config_options = if !forked.get("configOptions").items().is_empty() {
                forked.get("configOptions").clone()
            } else {
                parent_cfg.clone()
            };
            s.modes = if forked.get("modes").truthy() {
                forked.get("modes").clone()
            } else {
                parent_modes.clone()
            };
            s.chosen_mode = parent_chosen_mode;
            s.auto_approve = parent_auto_approve;
            s.commands = parent_commands;
            s.title = parent_title.clone();
            s.title_source = parent_title_source;
            s.loaded = true;
            s.last_active = rt::now_ms();
            s.last_session_cost_usd = Some(0.0);
            s.unlisted = Some(Unlisted { at: rt::iso_now(), title: parent_title, prompted: true });
            if let Some(c) = client { s.subscribe(c); }
            let view = s.view();
            st.outbox.push(HubEvent::Created(view));
            if project.is_some() { self.forked_project(&mut st, sid, &new_sid, undo); }

            // Carry pre-cut checkpoints onto the new branched session so Undo still has snapshots.
            if let Some(prev_cps) = st.checkpoints.get(sid) {
                let carried: Vec<FileCheckpoint> = match max_cp_turn {
                    Some(max_t) => prev_cps.iter().filter(|c| c.turn_index < max_t).cloned().collect(),
                    None => prev_cps.clone(),
                };
                if !carried.is_empty() {
                    st.checkpoints.insert(new_sid.clone(), carried);
                }
            }
            let snap = serialize_checkpoints(&st.checkpoints);
            (parent_cfg, parent_modes, snap)
        };

        let inherited_ws = self.workspace_peers.as_ref().and_then(|p| p.session_workspace(sid));
        if let (Some(peers), Some(ws)) = (&self.workspace_peers, &inherited_ws) {
            peers.bind_session(&new_sid, ws.clone());
        }
        let display_cwd = inherited_ws.as_ref().map(|w| w.root.clone()).unwrap_or(agent_cwd);
        self.sync_session_options(agent, &new_sid, &parent_config_options, &parent_modes);
        if undo { self.project_up(&new_sid); }
        self.broadcast(protocol::push("session_created", &SessionCreatedPush {
            agent_id: self.id.clone(),
            session_id: new_sid.clone(),
            cwd: Some(display_cwd),
            workspace: inherited_ws,
        }));

        let h = self.clone();
        rt::spawn("save-checkpoints", move || h.persist_checkpoints_snapshot(cp_snapshot));

        Ok(new_sid)
    }

    #[allow(clippy::too_many_arguments)]
    fn undo_via_new_session(
        &self,
        client: Option<&ClientRef>,
        agent: &AcpProcess,
        sid: &str,
        cwd: &str,
        phone_use: bool,
        target: &ResolvedTurn,
        files_reverted: bool,
        reverted_file_count: u64,
    ) -> RpcResult {
        let project = self.lock().project_sessions.get(sid).cloned();
        let (parent_cfg, parent_modes, parent_auto_approve) = {
            let st = self.lock();
            match st.sessions.get(sid) {
                Some(s) => (s.config_options.clone(), s.modes.clone(), s.auto_approve),
                None => (Value::Null, Value::Null, false),
            }
        };
        let inherited_ws = self.workspace_peers.as_ref().and_then(|p| p.session_workspace(sid));
        let agent_cwd = self.agent_cwd(sid, Some(cwd));
        let mut req = obj! { "cwd" => agent_cwd.as_str(), "phoneUse" => phone_use };
        if let Some(p) = project.as_deref().filter(|p| !p.is_empty()) { req.set("projectCoordinator", p); }
        if let Some(ws) = inherited_ws { req.set("workspace", protocol::to_value(&ws)); }
        let created = self.new_session(client, req)?;
        let new_sid = created.get("sessionId").as_str().filter(|s| !s.is_empty())
            .ok_or_else(|| RpcError::internal("session/new returned no sessionId"))?
            .to_string();
        if project.is_some() { self.forked_project(&mut self.lock(), sid, &new_sid, true); }
        if parent_auto_approve && self.turbo {
            let mut st = self.lock();
            if let Some(s) = st.sessions.get_mut(&new_sid) {
                s.auto_approve = true;
            }
        }
        self.sync_session_options(agent, &new_sid, &parent_cfg, &parent_modes);
        self.project_up(&new_sid);
        // from its first prompt on: the new conversation knows nothing of it
        self.abandoned(sid, None, None);

        Ok(protocol::to_value(&UndoResult {
            mode: UndoKind::NewSession,
            session_id: sid.to_string(),
            new_session_id: Some(new_sid),
            epoch: None,
            last_seq: None,
            prompt_text: target.prompt_text.clone(),
            files_reverted,
            reverted_file_count,
        }))
    }

    /// The extensions hear that nobody goes on with a conversation, or with the part of it that was undone (`gone`); `heir` is
    /// the new conversation that has the rest. A plain fork is none of that: the conversation it came from goes on.
    pub(crate) fn abandoned(&self, sid: &str, gone: Option<&[Arc<Value>]>, heir: Option<&str>) {
        let Some(e) = &self.extensions else { return };
        let undone = |text: &str| gone.unwrap_or_default().iter().any(|u| u.to_json().contains(text));
        e.abandoned(&self.id, sid, gone.map(|_| &undone as &dyn Fn(&str) -> bool), heir);
    }

    /// A conversation branched off a project's one is read the same way; projects/ hears of it.
    fn forked_project(&self, st: &mut State, from: &str, to: &str, undo: bool) {
        let p = st.project_sessions.get(from).filter(|_| undo).cloned().unwrap_or_default();
        if undo && !p.is_empty() { st.project_sessions.insert(from.to_string(), String::new()); }
        st.project_sessions.insert(to.to_string(), p);
        if undo && let Some(s) = st.sessions.get_mut(to) { s.mode_settling = true; }
        st.outbox.push(HubEvent::Forked { from: from.to_string(), to: to.to_string(), undo });
    }

    /// Best-effort sync of parent session's active model, thought_level, and mode onto a freshly forked/created session.
    fn sync_session_options(&self, agent: &AcpProcess, new_sid: &str, parent_cfg: &Value, parent_modes: &Value) {
        let (new_cfg, new_modes) = {
            let st = self.lock();
            match st.sessions.get(new_sid) {
                Some(s) => (s.config_options.clone(), s.modes.clone()),
                None => return,
            }
        };
        for cat in ["model", "thought_level", "mode"] {
            let p_opt = parent_cfg.items().iter().find(|o| o.get("category").as_str() == Some(cat) || o.get("id").as_str() == Some(cat));
            let n_opt = new_cfg.items().iter().find(|o| o.get("category").as_str() == Some(cat) || o.get("id").as_str() == Some(cat));
            let (Some(p_opt), Some(n_opt)) = (p_opt, n_opt) else { continue };
            let want = p_opt.get("currentValue");
            if want.is_null() || want == n_opt.get("currentValue") { continue; }
            let set = obj! { "sessionId" => new_sid, "configId" => n_opt.get("id").clone(), "value" => want.clone() };
            if let Ok(res) = agent.call("session/set_config_option", set, 10000) {
                let mut st = self.lock();
                if let Some(s) = st.sessions.get_mut(new_sid) {
                    if !res.get("configOptions").items().is_empty() {
                        s.config_options = res.get("configOptions").clone();
                    }
                }
            }
        }
        if let (Some(want_mode), Some(cur_mode)) = (parent_modes.get("currentModeId").as_str(), new_modes.get("currentModeId").as_str()) {
            if !want_mode.is_empty() && want_mode != cur_mode {
                let set = obj! { "sessionId" => new_sid, "modeId" => want_mode };
                if agent.call("session/set_mode", set, 10000).is_ok() {
                    let mut st = self.lock();
                    if let Some(s) = st.sessions.get_mut(new_sid) {
                        if s.modes.is_object() {
                            let mut m = spread(&Value::object(), &s.modes);
                            m.set("currentModeId", want_mode);
                            s.modes = m;
                        }
                        s.chosen_mode = Some(want_mode.to_string());
                    }
                }
            }
        }
    }
}

/// What the conversation got from `first_seq` on.
fn updates_from(s: &Session, first_seq: u64) -> Vec<Arc<Value>> {
    let old = s.archive.iter().filter(|a| a.first_seq >= first_seq).map(|a| Arc::new(a.ev.update.clone()));
    old.chain(s.events.iter().filter(|e| e.seq >= first_seq).map(|e| e.update.clone())).collect()
}

/// Truncate a session's in-memory archive, live event log, and media references strictly before `cut_seq`.
fn truncate_session_before(s: &mut Session, cut_seq: u64) {
    s.epoch = rt_epoch();
    s.events.retain(|e| e.seq < cut_seq);
    let old_archive = std::mem::take(&mut s.archive);
    s.archive_tools.clear();
    for item in old_archive {
        if item.first_seq < cut_seq {
            append_compacted(&mut s.archive, &mut s.archive_tools, item);
        }
    }
    let used_refs: HashSet<String> = s.events.iter().flat_map(|e| e.refs.iter().cloned()).collect();
    s.media.retain(|k, _| used_refs.contains(k));
    s.seq = s.events.back().map(|e| e.seq)
        .or_else(|| s.archive.last().map(|a| a.ev.seq))
        .unwrap_or(0);
    // what waits in the queue was not undone: it stays there, on screen, for the user
    s.queue_rewound = !s.queue.is_empty();
    s.steer_after_pending = false;
    s.hold_queue = false;
    s.last_stop_reason = None;
    s.synth_user_text.clear();
    s.shell_context.clear();
    s.wrote.clear();
    s.prior = None;
}

/// Deep-clone a parent session's archive, live events, and referenced media strictly before `cut_seq`.
#[allow(clippy::type_complexity)]
fn clone_history_before(
    parent: &Session,
    cut_seq: u64,
) -> (
    Vec<CompactedEv>,
    HashMap<String, usize>,
    std::collections::VecDeque<LogEntry>,
    HashMap<String, MediaItem>,
    u64,
) {
    let mut arch = Vec::new();
    let mut arch_tools = HashMap::new();
    for item in &parent.archive {
        if item.first_seq < cut_seq {
            append_compacted(&mut arch, &mut arch_tools, item.clone());
        }
    }
    let mut evs = std::collections::VecDeque::new();
    let mut used_refs: HashMap<String, usize> = HashMap::new();
    for e in &parent.events {
        if e.seq >= cut_seq { continue; }
        for r in &e.refs {
            *used_refs.entry(r.clone()).or_insert(0) += 1;
        }
        evs.push_back(LogEntry {
            seq: e.seq,
            update: e.update.clone(),
            phone: e.phone.clone(),
            refs: e.refs.clone(),
        });
    }
    let mut med = HashMap::new();
    for (r, uses) in used_refs {
        if let Some(m) = parent.media.get(&r) {
            med.insert(r, MediaItem { mime_type: m.mime_type.clone(), data: m.data.clone(), uses });
        }
    }
    let seq = evs.back().map(|e| e.seq)
        .or_else(|| arch.last().map(|a| a.ev.seq))
        .unwrap_or(0);
    (arch, arch_tools, evs, med, seq)
}

/// Check if a turn's queued items consist solely of synthetic continue markers (which shouldn't record a checkpoint).
pub(crate) fn is_continue_only(items: &[QueueItem]) -> bool {
    !items.is_empty() && items.iter().all(|it| js_trim(&it.text) == super::turns::CONTINUE_PROMPT)
}

/// Extract combined visible prompt text from queue items (matching what gets echoed for prompt_hash).
pub(crate) fn queue_items_prompt_text(items: &[QueueItem]) -> String {
    items.iter().map(|it| it.echo_text.as_str()).filter(|s| !s.is_empty()).collect::<Vec<_>>().join("\n")
}

/// Locate the seq of a top-level assistant message (or thought) matching `seq` or `messageId`.
fn find_agent_message_seq(s: &Session, req_seq: Option<u64>, req_mid: Option<&str>) -> Option<u64> {
    if let Some(target_seq) = req_seq {
        for item in &s.archive {
            if item.first_seq <= target_seq && target_seq <= item.ev.seq {
                return Some(item.first_seq);
            }
        }
        if s.events.iter().any(|e| e.seq == target_seq) {
            return Some(target_seq);
        }
    }
    if let Some(mid) = req_mid {
        let mut found = None;
        for item in &s.archive {
            if !subagent_of(&item.ev.update).truthy() && item.ev.update.get("messageId").as_str() == Some(mid) {
                found = Some(item.first_seq);
            }
        }
        for e in &s.events {
            if !subagent_of(&e.update).truthy() && e.update.get("messageId").as_str() == Some(mid) {
                found = Some(e.seq);
            }
        }
        if found.is_some() { return found; }
    }
    None
}

/// Count how many undoable user turns currently exist in a session (before echoing a new prompt).
pub(crate) fn count_turns(s: &Session) -> usize {
    extract_turns(s).len()
}
