//! What a phone does beside talking to the agent: "!" shell commands, /btw, uploads, and
//! browsing and reading files (read-only, under $HOME).

use super::util::{escape_tag, shell_transcript};
use super::calls::params_of;
use super::{Core, Hub, MAX_UPLOAD};
use crate::acp::{RpcError, RpcResult};
use crate::client::ClientRef;
use crate::crypto;
use crate::json::Value;
use crate::platform::{self, Platform};
use crate::protocol::{self, AgentFeature, CallFailure, CallProblem, LeashMeta, BrowseParams, BrowseResult, BtwAnswer, BtwParams, FileChunk, FileData, FileText, ReadFileChunkParams, ReadFileMode, ReadFileParams, ShellParams, ShellPush, ShellResult, UploadParams, UploadResult, UsageChangedPush};
use crate::rt;
use crate::text::{js_slice, js_trim};
use std::io::{Read, Seek, SeekFrom};

fn str_arg(v: &Value) -> String { if v.is_null() { String::new() } else { v.to_js_string() } }

/// What the fork for a /btw side question is told (as its system prompt), and what goes before the question.
const BTW_SYSTEM_PROMPT: &str = "This is a side question (/btw) from the user, asked while the main task may still be running elsewhere. \
Answer it directly in one concise response from what you already know of this conversation. \
Do not call any tools, do not edit files, and do not continue or restart the main task.";
const BTW_PROMPT_PREFIX: &str = "<system-reminder>This is a side question (/btw) from the user, asked while the main task may still be \
running elsewhere. Answer it directly in one concise response from what you already know of this conversation. \
Do not call tools and do not continue or restart the main task.</system-reminder>\n\n";
/// Appended to a "!" shell prompt so the model knows the command already ran and how to respond (hidden by UserSegment).
pub(crate) const SHELL_PROMPT_REMINDER: &str = "<system-reminder>The user ran the shell command above directly in the terminal and shared its output with you. \
Do not re-run it unless needed. If it succeeded cleanly with no issues, respond briefly; \
if it failed or hit an error or conflict, explain what went wrong and offer to help resolve it.</system-reminder>";

/// A session's current model: its config option with category or id "model".
fn model_of(config_options: &Value) -> Value {
    config_options.items().iter().find(|o| o.get("category").as_str() == Some("model") || o.get("id").as_str() == Some("model")).map(|o| o.get("currentValue").clone()).unwrap_or(Value::Null)
}

impl Hub {
    /// The helper that runs on the agent's host: this hub's own, else the local one.
    pub(crate) fn helper_or_local(&self) -> Vec<String> { self.helper.clone().unwrap_or_else(|| self.local_helper.clone()) }

    /// "!" shell mode from the phone: run one command in the conversation's folder on the agent's host, log it in
    /// Claude Code's transcript format, and hand it straight to the model as a turn so it can respond (e.g. help resolve
    /// a failed command or git conflict).
    pub fn shell(&self, client: Option<&ClientRef>, params: &Value) -> RpcResult {
        let p: ShellParams = params_of(params)?;
        let cmd = js_trim(&p.command).to_string();
        if cmd.is_empty() { return Err(RpcError::new(-32602, "command required")); }
        let sid = p.session_id;
        {
            let st = self.lock();
            match st.sessions.get(&sid) {
                Some(s) if !s.loaded && s.released_elsewhere => return Err(RpcError::of(-32021, CallFailure::ChangedElsewhere, "conversation changed on another device; reload it before running commands")),
                Some(s) if s.loaded => {
                    if s.running { return Err(RpcError::of(-32022, CallFailure::AgentWorking, "the agent is working; run shell commands between turns")); }
                    if s.shell_running { return Err(RpcError::of(-32023, CallFailure::ShellRunning, "a shell command is already running in this conversation")); }
                }
                _ => return Err(RpcError::of(-32004, CallFailure::NotAttached, "attach to the session before running commands")),
            }
        }
        self.check_lock(&sid, true, self.locks_max_age_ms)?;
        let (n, meta, cwd) = {
            let mut st = self.lock();
            st.interrupted_on_restart.remove(&sid);
            match st.sessions.get(&sid) {
                Some(s) if !s.loaded && s.released_elsewhere => return Err(RpcError::of(-32021, CallFailure::ChangedElsewhere, "conversation changed on another device; reload it before running commands")),
                Some(s) if s.loaded => {
                    if s.running { return Err(RpcError::of(-32022, CallFailure::AgentWorking, "the agent is working; run shell commands between turns")); }
                    if s.shell_running { return Err(RpcError::of(-32023, CallFailure::ShellRunning, "a shell command is already running in this conversation")); }
                }
                _ => return Err(RpcError::of(-32004, CallFailure::NotAttached, "attach to the session before running commands")),
            }
            let cwd = st.sessions.get(&sid).unwrap().cwd.clone().filter(|c| !c.is_empty()).unwrap_or_else(|| self.home.clone());
            // its messages' ids are this run's own: the log may hold ones from before a restart
            let n = self.next_key(&mut st, 's');
            let meta = LeashMeta { synthetic: Some(true), shell: Some(true), client_id: client.map(|c| c.wire_id()), prompt_id: Some(p.id.clone()), ..Default::default() }.meta();
            let input = format!("<bash-input>{}</bash-input>", escape_tag(&cmd));
            self.record(&mut st, &sid, obj! { "sessionUpdate" => "user_message_chunk", "messageId" => format!("leash-sh{}-in", n), "content" => obj! { "type" => "text", "text" => input }, "_meta" => meta.clone() });
            let s = st.sessions.get_mut(&sid).unwrap();
            s.shell_running = true;
            s.wrote(super::sent::device_of(client));
            self.sent_set(&mut st, &p.id, protocol::PromptState::Running);
            (n, meta, cwd)
        };
        self.save_sent();
        self.broadcast(protocol::push("shell", &ShellPush { agent_id: self.id.clone(), session_id: sid.clone(), running: true }));
        let r = if let Some((peers, ws)) = self.workspace_peers.as_ref().and_then(|p| p.session_workspace(&sid).map(|w| (p, w))) {
            peers.call_peer(&ws.peer_id, protocol::WorkspaceRequestKind::Shell, Some(&ws.root), obj! { "command" => cmd.as_str() }, 140000, None)
                .unwrap_or_else(|e| obj! { "stdout" => "", "stderr" => e, "exitCode" => 1 })
        } else {
            self.run_helper(&["exec".into(), cwd, cmd.clone()], 140000, Some(&self.helper_or_local()), None)
                .unwrap_or_else(|e| obj! { "stdout" => "", "stderr" => e.message, "exitCode" => 1 })
        };
        let (input, output) = shell_transcript(&cmd, &r);
        let turn = {
            let mut st = self.lock();
            if let Some(s) = st.sessions.get_mut(&sid) { s.shell_running = false; }
            self.sent_set(&mut st, &p.id, protocol::PromptState::Done);
            self.record(&mut st, &sid, obj! { "sessionUpdate" => "user_message_chunk", "messageId" => format!("leash-sh{}-out", n), "content" => obj! { "type" => "text", "text" => output.as_str() }, "_meta" => meta });
            if let Some(s) = st.sessions.get_mut(&sid) { s.shell_context.push(input); s.shell_context.push(output); }
            self.broadcast(protocol::push("shell", &ShellPush { agent_id: self.id.clone(), session_id: sid.clone(), running: false }));
            let can_prompt = st.sessions.get(&sid).is_some_and(|s| s.loaded && !s.running) && self.require_agent(&st).is_ok();
            if can_prompt {
                let items = self.take_queue(&mut st, &sid);
                if items.is_empty() {
                    if let Some(s) = st.sessions.get_mut(&sid) {
                        if let Some(u) = &mut s.unlisted {
                            if u.title.is_null() {
                                let line = js_slice(cmd.split('\n').next().unwrap_or(""), 0, Some(98));
                                u.title = Value::from(format!("! {}", line));
                            }
                        }
                        s.shell_context.push(SHELL_PROMPT_REMINDER.to_string());
                    }
                }
                self.prepare_turn_locked(&mut st, &sid, items, false, None).ok()
            } else {
                None
            }
        };
        self.save_sent();
        let prompted = turn.is_some();
        if let Some((agent, mut prompt)) = turn {
            let h = self.clone();
            let sid_bg = sid.clone();
            rt::spawn("shell-prompt", move || {
                let notes = h.attach_project_prompt(&sid_bg, &mut prompt);
                if let Err(e) = h.exec_turn_call(&sid_bg, agent, prompt, obj! { "sessionId" => sid_bg.as_str() }, notes) {
                    h.log(format!("shell prompt failed: {}", e.message));
                }
            });
        }
        Ok(protocol::to_value(&ShellResult { exit_code: r.get("exitCode").as_u64(), timed_out: r.get("timedOut").truthy(), truncated: r.get("truncated").truthy(), prompted }))
    }

    /// /btw: a side question about a conversation, answered from its context by a throwaway fork: helper.mjs btw
    /// (`claude -p --fork-session`) on Claude Code's host, or ACP session/fork for agents that have it (agy 1.5.23+).
    /// Allowed mid-turn; nothing is recorded in the session or sent to other devices, and the conversation itself is
    /// never touched.
    pub fn btw(&self, params: &Value) -> RpcResult {
        let can = { let st = self.lock(); self.side_questions(&st) && (self.helper.is_some() || Core::can_fork_btw(&st)) };
        if !can { return Err(RpcError::of(-32601, CallProblem::unsupported(&self.id, AgentFeature::SideQuestions), format!("{} has no side questions", self.label))); }
        let p: BtwParams = params_of(params)?;
        let q = js_trim(&p.question).to_string();
        if q.is_empty() { return Err(RpcError::new(-32602, "question required")); }
        let sid_s = p.session_id;
        let (cwd, model) = {
            let st = self.lock();
            let s = st.sessions.get(&sid_s);
            let cwd = s.and_then(|s| s.cwd.clone()).or_else(|| st.known_cwds.get(&sid_s).cloned());
            if s.is_none() && cwd.is_none() { return Err(RpcError::of(-32004, CallFailure::UnknownSession, "unknown session")); }
            (cwd, s.map(|s| model_of(&s.config_options)).unwrap_or(Value::Null))
        };
        let agent_cwd = self.agent_cwd(&sid_s, cwd.as_deref());
        if self.helper.is_none() { return self.btw_via_fork(&sid_s, &q, Some(agent_cwd), cwd, model); }
        let env = self.session_meta.as_ref().map(|m| m.at(&["claudeCode", "options", "settings", "env"]).clone()).unwrap_or(Value::Null);
        let input = obj! { "sessionId" => sid_s.as_str(), "cwd" => agent_cwd.as_str(), "question" => q, "model" => model.clone(), "env" => env }.to_json();
        let r = self.run_helper(&["btw".into()], 170000, None, Some(input))?;
        if let Some(store) = &self.usage {
            let fallback_model = model.as_str().unwrap_or("");
            let (models, cost_usd) = crate::usage::extract_btw_helper_usage(&r, fallback_model);
            if !models.is_empty() {
                let rec = crate::usage::UsageRecord {
                    ts: rt::now_ms(),
                    agent: self.id.clone(),
                    session_id: sid_s,
                    cwd,
                    kind: "btw".into(),
                    models,
                    reported_cost_usd: cost_usd,
                    session_cost_usd: None,
                    duration_ms: r.get("durationMs").as_u64(),
                };
                if store.record(rec).is_some() {
                    self.broadcast(protocol::push("usage_changed", &UsageChangedPush {}));
                }
            }
        }
        Ok(protocol::to_value(&BtwAnswer { text: str_arg(r.get("text")), duration_ms: r.get("durationMs").as_u64().unwrap_or(0), model: r.get("model").as_str().map(String::from) }))
    }

    /// /btw over ACP: fork the conversation (told by system prompt to only answer), ask there, collect the reply.
    /// The fork's permission and form requests are refused (inbound.rs), it is never listed, and afterwards it is
    /// closed and removed from the agent's storage.
    fn btw_via_fork(&self, sid: &str, question: &str, agent_cwd: Option<String>, cwd_for_usage: Option<String>, parent_model: Value) -> RpcResult {
        let started = rt::now_ms();
        let (agent, fork_params) = {
            let st = self.lock();
            let agent = self.require_agent(&st)?;
            let p = obj! { "sessionId" => sid, "cwd" => agent_cwd.filter(|c| !c.is_empty()).unwrap_or_else(|| self.home.clone()), "mcpServers" => arr![] };
            (agent, self.with_session_meta(self.with_prompts(&st, p, &arr![BTW_SYSTEM_PROMPT])))
        };
        let forked = agent.call("session/fork", fork_params, 30000)?;
        if !forked.get("sessionId").truthy() { return Err(RpcError::internal("btw: session/fork returned no sessionId")); }
        let fork_id = forked.get("sessionId").to_js_string();
        {
            let mut st = self.lock();
            st.hidden_sessions.insert(fork_id.clone());
            st.sessions.remove(&fork_id);
            st.btw_forks.insert(fork_id.clone(), String::new());
        }
        let fork_model = forked.get("configOptions").items().iter().find(|o| o.get("category").as_str() == Some("model") || o.get("id").as_str() == Some("model")).cloned();
        let mut model = match &fork_model { Some(o) if !o.get("currentValue").is_null() => o.get("currentValue").clone(), _ => parent_model.clone() };
        let asked = (|| {
            if let Some(o) = fork_model.as_ref().filter(|o| parent_model.truthy() && *o.get("currentValue") != parent_model) {
                let set = obj! { "sessionId" => fork_id.as_str(), "configId" => o.get("id").clone(), "value" => parent_model.clone() };
                if agent.call("session/set_config_option", set, 10000).is_ok() { model = parent_model.clone(); }
            }
            let prompt = obj! { "sessionId" => fork_id.as_str(), "prompt" => vec![obj! { "type" => "text", "text" => format!("{}{}", BTW_PROMPT_PREFIX, question) }] };
            agent.call("session/prompt", prompt, 165000)
        })();
        let (text, same, close) = {
            let mut st = self.lock();
            let same = Self::same_agent(&st, &agent);
            (st.btw_forks.remove(&fork_id).unwrap_or_default(), same, same && Core::caps(&st).at(&["sessionCapabilities", "close"]).truthy())
        };
        if asked.is_err() && same { let _ = agent.notify("session/cancel", obj! { "sessionId" => fork_id.as_str() }); }
        if close { let _ = agent.call("session/close", obj! { "sessionId" => fork_id.as_str() }, 10000); }
        let cleaned = match &self.cleanup_fork {
            Some(f) => match f(&fork_id) {
                Ok(()) => true,
                Err(e) => { self.log(format!("btw fork cleanup failed for {}: {}", fork_id, e)); false }
            },
            None => false,
        };
        if !cleaned { self.persist_hidden_session(&fork_id); }
        let prompt_res = asked?;
        let duration_ms = rt::now_ms().saturating_sub(started);
        if let Some(store) = &self.usage {
            let fallback_model = model.as_str().unwrap_or("");
            let models = crate::usage::extract_prompt_usage(&prompt_res, None, fallback_model);
            if !models.is_empty() {
                let rec = crate::usage::UsageRecord {
                    ts: rt::now_ms(),
                    agent: self.id.clone(),
                    session_id: sid.to_string(),
                    cwd: cwd_for_usage,
                    kind: "btw".into(),
                    models,
                    reported_cost_usd: None,
                    session_cost_usd: None,
                    duration_ms: Some(duration_ms),
                };
                if store.record(rec).is_some() {
                    self.broadcast(protocol::push("usage_changed", &UsageChangedPush {}));
                }
            }
        }
        Ok(protocol::to_value(&BtwAnswer { text: js_trim(&text).to_string(), duration_ms, model: model.as_str().map(String::from) }))
    }

    fn safe_path(&self, p: &str, cwd: &str) -> RpcResult<String> {
        platform::safe_path(p, cwd, &self.home, Platform::current()).ok_or_else(|| RpcError::of(-32005, CallProblem { path: Some(p.to_string()), ..CallFailure::OutsideHome.into() }, "path outside home directory"))
    }

    /// A file attached on the phone: stored on the agent's host in ~/.leash/uploads/<sessionId>/ (helper.mjs upload), so
    /// the prompt can carry it as a `resource_link` the agent opens with its own tools — any type, any agent.
    pub fn upload(&self, params: &Value) -> RpcResult {
        let p: UploadParams = params_of(params)?;
        if p.data.is_empty() { return Err(RpcError::new(-32602, "data (base64) required")); }
        let bytes = crypto::base64_decoded_len(&p.data);
        if bytes > MAX_UPLOAD {
            return Err(too_large(bytes as u64, MAX_UPLOAD as u64, MAX_UPLOAD as u64 / 1048576));
        }
        let sid = p.session_id.filter(|s| !s.is_empty()).unwrap_or_else(|| "misc".into());
        let name = p.name.filter(|n| !n.is_empty()).unwrap_or_else(|| "file".into());
        let r = self.run_helper(&["upload".into(), sid, name, bytes.to_string()], 180000, Some(&self.helper_or_local()), Some(p.data))?;
        let stored: HelperUpload = helper_answer(&r, "upload")?;
        let uri = platform::file_uri(&stored.path, Platform::current());
        Ok(protocol::to_value(&UploadResult { path: stored.path, uri, name: stored.name, size: stored.size, mime_type: stored.mime_type }))
    }

    /// Removes expired or over-budget uploaded copies in `~/.leash/uploads/` on this agent's host.
    pub fn prune_uploads(&self) -> RpcResult {
        self.run_helper(&["prune-uploads".into()], 60000, Some(&self.helper_or_local()), None)
    }

    /// Identity of the helper command used for filesystem/upload ops (for deduplicating periodic sweeps per host).
    pub fn helper_key(&self) -> Vec<String> { self.helper_or_local() }

    pub fn browse(&self, params: &Value) -> RpcResult {
        let p: BrowseParams = params_of(params)?;
        if let Some((peers, ws)) = p.session_id.as_deref()
            .and_then(|sid| self.workspace_peers.as_ref().and_then(|wp| wp.session_workspace(sid).map(|w| (wp, w))))
        {
            let payload = match p.path.as_deref().filter(|s| !s.is_empty()) {
                Some(path) => obj! { "path" => path },
                None => obj! { "path" => ws.root.as_str() },
            };
            let raw = peers.call_peer_typed(&ws.peer_id, protocol::WorkspaceRequestKind::Browse, Some(&ws.root), payload, 30000, None)
                .map_err(crate::workspace::PeerCallError::into_rpc_error)?;
            let r: BrowseResult = helper_answer(&raw, "workspace browse")?;
            return Ok(protocol::to_value(&r));
        }
        let p = p.path.unwrap_or_default();
        if self.helper.is_some() {
            let mut args = vec!["browse".to_string()];
            if !p.is_empty() { args.push(p); }
            let r: BrowseResult = helper_answer(&self.run_helper(&args, 60000, None, None)?, "browse")?;
            return Ok(protocol::to_value(&r));
        }
        let abs = self.safe_path(&p, "")?;
        let ents = std::fs::read_dir(&abs).map_err(|e| io_err(&e, &abs))?;
        let (mut dirs, mut files) = (Vec::new(), Vec::new());
        for e in ents.flatten() {
            let name = e.file_name().to_string_lossy().into_owned();
            if name.starts_with('.') { continue; }
            match e.file_type() { Ok(t) if t.is_dir() => dirs.push(name), Ok(t) if t.is_file() => files.push(name), _ => {} }
        }
        dirs.sort_by(|a, b| crate::text::locale_cmp(a, b));
        files.sort_by(|a, b| crate::text::locale_cmp(a, b));
        files.truncate(500);
        let pl = Platform::current();
        let is_git = platform::exists(&platform::join(pl, &[&abs, ".git"]));
        let parent = if platform::is_same_path(&abs, &self.home, pl) { None } else { Some(platform::dirname(pl, &abs)) };
        Ok(protocol::to_value(&BrowseResult { path: abs, parent, is_git, dirs, files }))
    }

    /// The folder a relative path in this conversation is taken from (markdown images and links like `out/a.png`).
    fn cwd_for(&self, sid: Option<&str>) -> String {
        let Some(sid) = sid.filter(|s| !s.is_empty()) else { return String::new() };
        let st = self.lock();
        st.sessions.get(sid).and_then(|s| s.cwd.clone()).filter(|c| !c.is_empty()).or_else(|| st.known_cwds.get(sid).cloned()).unwrap_or_default()
    }

    /// Read a file for the phone. Text mode (default) returns at most maxBytes of text; `mode: "base64"` returns the
    /// whole file as `data` (downloads, inline images, QuickLook) or fails with -32007 past the 32 MB cap.
    pub fn read_file(&self, params: &Value) -> RpcResult {
        let p: ReadFileParams = params_of(params)?;
        if let Some((peers, ws)) = p.session_id.as_deref()
            .and_then(|sid| self.workspace_peers.as_ref().and_then(|wp| wp.session_workspace(sid).map(|w| (wp, w))))
        {
            let raw = peers.call_peer_typed(&ws.peer_id, protocol::WorkspaceRequestKind::ReadFile, Some(&ws.root), protocol::to_value(&p), 120000, None)
                .map_err(crate::workspace::PeerCallError::into_rpc_error)?;
            if p.mode == Some(ReadFileMode::Base64) {
                let r: FileData = helper_answer(&raw, "workspace readFile")?;
                return Ok(protocol::to_value(&r));
            }
            let r: FileText = helper_answer(&raw, "workspace readFile")?;
            return Ok(protocol::to_value(&r));
        }
        let cwd = self.cwd_for(p.session_id.as_deref());
        if p.mode == Some(ReadFileMode::Base64) {
            if self.helper.is_some() {
                let max0 = p.max_bytes.unwrap_or(0).to_string();
                let r: FileData = helper_answer(&self.run_helper(&["read".into(), p.path, max0, "base64".into(), cwd], 120000, None, None)?, "read")?;
                return Ok(protocol::to_value(&r));
            }
            const MAX_DOWNLOAD: u64 = 32 * 1024 * 1024;
            let abs = self.safe_path(&p.path, &cwd)?;
            let meta = std::fs::metadata(&abs).map_err(|e| io_err(&e, &abs))?;
            if !meta.is_file() { return Err(not_a_file(&abs)); }
            let cap = match p.max_bytes { Some(n) if n > 0 => n.min(MAX_DOWNLOAD), _ => MAX_DOWNLOAD };
            if meta.len() > cap {
                return Err(too_large(meta.len(), cap, ((cap as f64 / 1048576.0).round() as u64).max(1)));
            }
            let buf = std::fs::read(&abs).map_err(|e| io_err(&e, &abs))?;
            let binary = buf[..buf.len().min(8000)].contains(&0);
            let mime_type = mime_for(&abs).to_string();
            return Ok(protocol::to_value(&FileData { path: abs, size: buf.len() as u64, mime_type, binary, data: crypto::base64(&buf) }));
        }
        let max = p.max_bytes.unwrap_or(512 * 1024);
        if self.helper.is_some() {
            let r: FileText = helper_answer(&self.run_helper(&["read".into(), p.path, max.to_string(), "text".into(), cwd], 60000, None, None)?, "read")?;
            return Ok(protocol::to_value(&r));
        }
        let abs = self.safe_path(&p.path, &cwd)?;
        let meta = std::fs::metadata(&abs).map_err(|e| io_err(&e, &abs))?;
        if !meta.is_file() { return Err(not_a_file(&abs)); }
        let size = meta.len();
        let cap = max.clamp(1, 4 * 1024 * 1024);
        let n = size.min(cap) as usize;
        let mut buf = vec![0u8; n];
        let mut f = std::fs::File::open(&abs).map_err(|e| io_err(&e, &abs))?;
        let mut got = 0;
        while got < n { match f.read(&mut buf[got..]) { Ok(0) => break, Ok(k) => got += k, Err(e) => return Err(io_err(&e, &abs)) } }
        let binary = buf[..buf.len().min(8000)].contains(&0);
        let text = if binary { None } else { Some(String::from_utf8_lossy(&buf).into_owned()) };
        Ok(protocol::to_value(&FileText { path: abs, size, truncated: size > n as u64, binary, text }))
    }

    /// Stream a file of any size to the phone in bounded base64 chunks (no 32 MB cap).
    pub fn read_file_chunk(&self, params: &Value) -> RpcResult {
        const DEFAULT_CHUNK: u64 = 1024 * 1024;
        const MAX_CHUNK: u64 = 4 * 1024 * 1024;
        let p: ReadFileChunkParams = params_of(params)?;
        if p.path.is_empty() { return Err(RpcError::new(-32602, "path required")); }
        if let Some((peers, ws)) = p.session_id.as_deref()
            .and_then(|sid| self.workspace_peers.as_ref().and_then(|wp| wp.session_workspace(sid).map(|w| (wp, w))))
        {
            let raw = peers.call_peer_typed(&ws.peer_id, protocol::WorkspaceRequestKind::ReadFileChunk, Some(&ws.root), protocol::to_value(&p), 120000, None)
                .map_err(crate::workspace::PeerCallError::into_rpc_error)?;
            let r: FileChunk = helper_answer(&raw, "workspace readFileChunk")?;
            return Ok(protocol::to_value(&r));
        }
        let offset = p.offset.unwrap_or(0);
        let length = match p.length {
            None => DEFAULT_CHUNK,
            Some(0) => return Err(RpcError::new(-32602, "length must be a positive integer")),
            Some(n) => n.min(MAX_CHUNK),
        };
        let cwd = self.cwd_for(p.session_id.as_deref());
        if self.helper.is_some() {
            let r: FileChunk = helper_answer(&self.run_helper(&["read-chunk".into(), p.path, offset.to_string(), length.to_string(), cwd], 120000, None, None)?, "read-chunk")?;
            return Ok(protocol::to_value(&r));
        }
        let abs = self.safe_path(&p.path, &cwd)?;
        let meta = std::fs::metadata(&abs).map_err(|e| io_err(&e, &abs))?;
        if !meta.is_file() { return Err(not_a_file(&abs)); }
        let size = meta.len();
        if offset > size { return Err(RpcError::new(-32602, "offset out of range")); }
        let to_read = (size - offset).min(length) as usize;
        let mut buf = vec![0u8; to_read];
        let mut got = 0usize;
        if to_read > 0 {
            let mut f = std::fs::File::open(&abs).map_err(|e| io_err(&e, &abs))?;
            if offset > 0 {
                f.seek(SeekFrom::Start(offset)).map_err(|e| io_err(&e, &abs))?;
            }
            while got < to_read {
                match f.read(&mut buf[got..]) {
                    Ok(0) => break,
                    Ok(k) => got += k,
                    Err(e) => return Err(io_err(&e, &abs)),
                }
            }
            buf.truncate(got);
        }
        let binary = offset == 0 && buf[..buf.len().min(8000)].contains(&0);
        let eof = offset.saturating_add(got as u64) >= size || got == 0;
        let mime_type = mime_for(&abs).to_string();
        Ok(protocol::to_value(&FileChunk { path: abs, size, offset, bytes: got as u64, eof, mime_type, binary, data: crypto::base64(&buf) }))
    }
}

/// What helper.mjs upload answers (bridge/remote/helper.mjs).
#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct HelperUpload { path: String, name: String, size: u64, mime_type: String }

/// The helper's answer (bridge/remote/helper.mjs) as the protocol type it stands for: one that does not fit is the
/// helper's fault, an internal error, never passed on half-read.
/// -32007: `bytes` is over `limit` (both in the problem; `mb`, the limit rounded, only in the log message).
fn too_large(bytes: u64, limit: u64, mb: u64) -> RpcError {
    let p = CallProblem { size: Some(bytes), limit: Some(limit), ..CallFailure::FileTooLarge.into() };
    RpcError::of(-32007, p, format!("file too large ({:.1} MB; limit {} MB)", bytes as f64 / 1048576.0, mb))
}

/// -32006: `path` is a folder or something else that is not a file.
fn not_a_file(path: &str) -> RpcError {
    RpcError::of(-32006, CallProblem { path: Some(path.to_string()), ..CallFailure::NotAFile.into() }, "not a file")
}

/// A file the bridge could not stat, open, read or list: not there, or the system's code (`EACCES`, …).
fn io_err(e: &std::io::Error, path: &str) -> RpcError {
    let code = crate::acp::io_code(e);
    let p = if e.kind() == std::io::ErrorKind::NotFound {
        CallProblem { path: Some(path.to_string()), ..CallFailure::FileNotFound.into() }
    } else {
        let io = if e.kind() == std::io::ErrorKind::PermissionDenied { code.clone() } else { format!("{:?}", e.kind()) };
        CallProblem { path: Some(path.to_string()), io: Some(io), ..CallFailure::FileUnreadable.into() }
    };
    RpcError::of(-32603, p, format!("{}: {}", code, path))
}

fn helper_answer<T: serde::de::DeserializeOwned>(r: &Value, what: &str) -> RpcResult<T> {
    protocol::from_value(r).map_err(|e| RpcError::internal(format!("helper {}: {}", what, e)))
}

fn mime_for(path: &str) -> &'static str {
    let ext = std::path::Path::new(path).extension().and_then(|e| e.to_str()).unwrap_or("").to_ascii_lowercase();
    match ext.as_str() {
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "heic" => "image/heic",
        "svg" => "image/svg+xml",
        "bmp" => "image/bmp",
        "tif" | "tiff" => "image/tiff",
        "ico" => "image/x-icon",
        "pdf" => "application/pdf",
        "zip" => "application/zip",
        "json" => "application/json",
        "md" => "text/markdown",
        "txt" => "text/plain",
        "csv" => "text/csv",
        "html" | "htm" => "text/html",
        "mp4" => "video/mp4",
        "mov" => "video/quicktime",
        "mp3" => "audio/mpeg",
        "m4a" => "audio/mp4",
        "wav" => "audio/wav",
        "docx" => "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "xlsx" => "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "pptx" => "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        _ => "application/octet-stream",
    }
}
