//! The bridge's own extension "workspace": provides remote workspace tools (`Read`, `Write`, `Edit`, `Glob`, `Grep`,
//! `Bash`, plus `ReadSkill` when local Skills are enabled) through `ExtensionHost`.
//!
//! Two backing modes are supported cleanly without conflicting with cloud/bridge sessions:
//! 1. **Per-session desktop peer (`mode: "peer"`)**: chosen explicitly when a conversation is created on a connected
//!    desktop client (`session/new` with `workspace: { peerId, root, ... }`). Calls are forwarded over that desktop's
//!    existing authenticated WebSocket via [`WorkspacePeers`]. Cloud conversations have no `workspace` binding and
//!    never attach this extension.
//! 2. **Static bridge workspace (`mode: "static"`)**: legacy/headless PR #6 mode configured via `config.json`
//!    `"workspace": {"url", "token", ...}` backed by [`RemoteWorkspaceClient`].
//!
//! Mutating workspace tools (`Write`, `Edit`, `Bash`) ask the hub's native approval gate before reaching the remote
//! machine; read-only tools (`Read`, `Glob`, `Grep`, `ReadSkill`) run directly, except that Antigravity's Auto asks before
//! credentials are read (risk/mod.rs).

use super::agentcfg::prompt_appendix_for;
use super::args::{self, ToolCall};
use super::brief;
use super::cards;
use super::client::RemoteWorkspaceClient;
use super::kept::KeptTexts;
use super::peer::{filter_skills, peer_workspace_instructions, read_skill_tool_schema, PeerCallError, WorkspacePeers};
use super::render;
use super::risk;
use super::schema::{self, tool_definitions};
use super::{CONTEXT_METHOD, WORKSPACE_SERVER};
use crate::ext::{patience, text_result, AttachCtx, CallCtx, Extension, InstructionsCtx, PermissionAsk, PermissionDecision};
use crate::json::Value;
use crate::protocol::{self, WorkspaceAbility, WorkspaceContext, WorkspaceContextArgs, WorkspaceInstructionSet, WorkspaceRequestKind, WorkspaceShellKind};
use crate::rt::{self, Cancel};
use std::collections::{HashMap, VecDeque};
use std::sync::{Arc, Mutex};

/// Longest non-command string kept in a permission request's `rawInput` (the full arguments still go to the remote machine).
const MAX_PERMISSION_STRING: usize = 2000;
/// Maximum Bash command length accepted for an approval card: commands are never clipped in the card so a tail
/// action cannot be hidden, and oversized commands are refused before asking.
const MAX_BASH_APPROVAL_CHARS: usize = 65_536;
/// Longest side of the diff a card shows; a longer one says how much is missing.
const MAX_CARD_DIFF_CHARS: usize = 16_000;
/// Longest command/path preview in a permission request's `title`.
const MAX_TITLE_CHARS: usize = 120;
const PEER_TOOL_TIMEOUT_MS: u64 = 120_000;
/// On top of a command's own time: the way to the computer and back, and stopping what it started.
const PEER_BASH_SLACK_MS: u64 = 10_000;
/// A conversation waits this long at most for the project's context. A slow git gives up earlier on that computer.
const CONTEXT_TIMEOUT_MS: u64 = 15_000;
/// Background commands the bridge remembers to stop when nobody goes on with their conversation.
const MAX_STARTED: usize = 200;
const STOP_TIMEOUT_MS: u64 = 20_000;
/// A command is not started for less than this: it would only be stopped halfway.
const LEAST_COMMAND_MS: u64 = 10_000;

pub struct WorkspaceExtension {
    client: Option<Arc<RemoteWorkspaceClient>>,
    /// Agent ids allowed for the static `client`; None allows every agent.
    agents: Option<Vec<String>>,
    /// Dynamic WebSocket desktop peers (always available on a running bridge).
    peers: Option<Arc<WorkspacePeers>>,
    kept: KeptTexts,
    /// Commands that went into the background since the bridge started, oldest first; some have ended long ago.
    started: Mutex<VecDeque<Started>>,
    /// The shell of each computer (its peer id, "" for the static one) that has told about its project since the bridge
    /// started.
    shells: Mutex<HashMap<String, WorkspaceShellKind>>,
}

/// A command in the background. Its computer knows it under the conversation that started it (`owner`), also after an undo
/// has handed it to another one (`conversation`).
#[derive(Clone)]
struct Started { conversation: String, owner: String, binding: Value, id: String, file: String }

/// Tools that run without an approval card: those that only read, and the one that stops a command which the same
/// conversation started with approval. Everything else (mutating Write/Edit/Bash, and any unknown tool) is gated, so a new
/// tool cannot slip through ungated by default.
pub(crate) fn needs_no_approval(tool: &str) -> bool { matches!(tool, "Read" | "Glob" | "Grep" | "ReadSkill" | "BashOutput" | "KillShell") }

/// Known mutating tools served by `WORKSPACE_SERVER` (used to validate unattributed `mcp_<server>_<tool>` names).
pub(crate) fn is_known_mutating_tool(tool: &str) -> bool { matches!(tool, "Write" | "Edit" | "Bash") }

fn clip_chars(s: &str, max: usize) -> String {
    if s.chars().count() <= max { return s.to_string(); }
    let mut out: String = s.chars().take(max).collect();
    out.push('…');
    out
}

/// A long path keeps its start and, more important, its file name.
fn clip_path(path: &str, max: usize) -> String {
    let chars: Vec<char> = path.chars().collect();
    if chars.len() <= max { return path.to_string(); }
    let name = chars.iter().rev().take_while(|c| !matches!(c, '/' | '\\')).count();
    let end = (name + 1).max(max / 2).min(max - 1);
    let start = max - 1 - end;
    format!("{}…{}", chars[..start].iter().collect::<String>(), chars[chars.len() - end..].iter().collect::<String>())
}

/// `Tools` of the CLI before it took Claude Code's argument names: its Read asks for `path`.
fn is_old_cli(tools: &[Value]) -> bool {
    tools.iter().find(|t| t.get("name").as_str() == Some("Read")).is_some_and(|t| {
        let p = t.at(&["inputSchema", "properties"]);
        p.has("path") && !p.has("file_path")
    })
}

fn command_preview(command: &str) -> String {
    let one_line = command.split_whitespace().collect::<Vec<_>>().join(" ");
    if one_line.is_empty() { "(empty command)".into() } else { clip_chars(&one_line, MAX_TITLE_CHARS) }
}

impl WorkspaceExtension {
    /// Static remote workspace (PR #6 CLI/config mode).
    pub fn new(client: Arc<RemoteWorkspaceClient>, agents: Option<Vec<String>>) -> WorkspaceExtension {
        WorkspaceExtension { client: Some(client), agents, peers: None, kept: KeptTexts::default(), started: Mutex::default(), shells: Mutex::default() }
    }

    /// Full workspace extension: supports per-session desktop peers over WebSocket, plus an optional static fallback.
    pub fn with_peers(
        client: Option<Arc<RemoteWorkspaceClient>>,
        agents: Option<Vec<String>>,
        peers: Arc<WorkspacePeers>,
    ) -> WorkspaceExtension {
        WorkspaceExtension { client, agents, peers: Some(peers), kept: KeptTexts::default(), started: Mutex::default(), shells: Mutex::default() }
    }

    /// Remember in `dir` what each conversation was told when it was opened (kept.rs).
    pub fn keeping_texts_in(mut self, dir: std::path::PathBuf) -> WorkspaceExtension {
        self.kept = KeptTexts(Some(dir));
        self
    }

    /// The project's context as its computer reads it now, or why there is none.
    fn read_context(&self, binding: &Value, asked: &WorkspaceContextArgs) -> Result<WorkspaceContext, String> {
        let asked = protocol::to_value(asked);
        let v = if Self::is_peer_binding(binding) {
            let id = binding.get("peerId").str_or_empty();
            let peers = self.peers.as_ref().ok_or("it is not connected")?;
            if peers.lacks(id, WorkspaceAbility::ProjectContext) { return Err("the Leash app there cannot do that; an update may help".into()); }
            peers.call_peer_typed(id, WorkspaceRequestKind::ProjectContext, binding.get("root").as_str(), asked, CONTEXT_TIMEOUT_MS, None).map_err(|e| match e {
                PeerCallError::Offline { .. } => "it is offline".to_string(),
                PeerCallError::TimedOut { .. } => "it did not answer in time".to_string(),
                e => e.to_string(),
            })?
        } else {
            let client = self.client.as_ref().ok_or("it is not configured")?;
            client.request(CONTEXT_METHOD, asked, CONTEXT_TIMEOUT_MS, None).map_err(|e| e.0)?
        };
        protocol::from_value(&v)
    }

    pub fn client(&self) -> Option<&Arc<RemoteWorkspaceClient>> { self.client.as_ref() }

    fn serves_static(&self, agent_id: &str) -> bool {
        if self.client.is_none() { return false; }
        match &self.agents {
            None => false,
            Some(list) => list.iter().any(|a| a == agent_id),
        }
    }

    fn redact(&self, s: &str) -> String {
        match &self.client {
            Some(c) => c.redact(s),
            None => s.to_string(),
        }
    }

    fn allowed_skills(binding: &Value) -> Option<Vec<String>> {
        let arr = binding.get("skills").as_array()?;
        Some(arr.iter().filter_map(|v| v.as_str().map(String::from)).collect())
    }

    /// The `toolCall` a native approval card shows: a descriptive title, the ACP kind (`edit` or `execute`), and the
    /// arguments redacted of any static workspace token and bounded in size.
    fn permission_tool_call(&self, tool: &str, args: &Value) -> Value {
        let kind = cards::kind(tool);
        let path = args.get("file_path").as_str().map(str::trim).filter(|p| !p.is_empty())
            .map(|p| clip_path(&self.redact(p), MAX_TITLE_CHARS));
        // The title is the tool call's own English text, as every harness writes it (claude-agent-acp: "Read a.rs (from line
        // 5)"), and the apps show it as it comes. It is no message of Leash's that they would word themselves.
        let title = match tool {
            "Write" | "Edit" => cards::change_title(tool, path.as_deref().unwrap_or("(unknown path)"), args),
            "Bash" if cards::in_background(args) => format!("Run in the background: {}", command_preview(&self.redact(args.get("command").as_str().unwrap_or("")))),
            "Bash" => format!("Run {}", command_preview(&self.redact(args.get("command").as_str().unwrap_or("")))),
            _ if needs_no_approval(tool) => clip_chars(&cards::title(tool, &self.redact_capped(args)), MAX_TITLE_CHARS),
            _ => format!("Run {}", tool),
        };
        let raw_input = if tool == "Bash" {
            self.redact_bash_input(args)
        } else {
            self.redact_capped(args)
        };
        let mut tc = obj! {
            "toolCallId" => format!("workspace-{}", crate::crypto::uuid()),
            "name" => tool,
            "title" => title,
            "kind" => kind,
            "status" => "pending",
            "rawInput" => raw_input,
        };
        if let (Some(p), true) = (path, matches!(tool, "Write" | "Edit" | "Read")) {
            tc.set("locations", arr![obj! { "path" => p }]);
        }
        if let Some(mut d) = cards::diff_of(tool, args) {
            for k in ["path", "oldText", "newText"] {
                if let Some(t) = d.get(k).as_str().map(|t| self.redact(t)) {
                    let total = t.chars().count();
                    let t = if total > MAX_CARD_DIFF_CHARS { format!("{}\n… [{} characters in all]", clip_chars(&t, MAX_CARD_DIFF_CHARS), total) } else { t };
                    d.set(k, t);
                }
            }
            tc.set("content", arr![d]);
        }
        tc
    }

    /// Redacts Bash `rawInput` without clipping `"command"` so the user always sees the full shell command they approve.
    fn redact_bash_input(&self, args: &Value) -> Value {
        let Value::Object(map) = args else { return self.redact_capped(args); };
        let mut out = crate::json::Map::new();
        for (k, x) in map.iter() {
            let rk = self.redact(k);
            let rv = if k == "command" {
                match x {
                    Value::String(s) => Value::from(self.redact(s)),
                    other => self.redact_capped(other),
                }
            } else {
                self.redact_capped(x)
            };
            out.insert(rk, rv);
        }
        Value::Object(out)
    }

    fn redact_capped(&self, v: &Value) -> Value {
        match v {
            Value::Null => Value::Null,
            Value::Bool(b) => Value::Bool(*b),
            Value::Number(n) => Value::Number(*n),
            Value::String(s) => {
                let redacted = self.redact(s);
                let total = redacted.chars().count();
                if total > MAX_PERMISSION_STRING {
                    let mut kept: String = redacted.chars().take(MAX_PERMISSION_STRING).collect();
                    kept.push_str(&format!("\n… [truncated; {} characters total]", total));
                    Value::from(kept)
                } else {
                    Value::from(redacted)
                }
            }
            Value::Array(items) => Value::Array(items.iter().map(|x| self.redact_capped(x)).collect()),
            Value::Object(map) => {
                let mut out = crate::json::Map::new();
                for (k, x) in map.iter() { out.insert(self.redact(k), self.redact_capped(x)); }
                Value::Object(out)
            }
        }
    }

    /// Gate a mutating tool through the hub's native approval flow. Every non-allow answer fails closed with a clear
    /// tool error, so the remote workspace is never called without approval.
    fn approve(&self, tool: &str, args: &Value, cx: &CallCtx, cancel: &Cancel) -> Result<(), String> {
        let reads = needs_no_approval(tool);
        let shell = super::lock(&self.shells).get(cx.binding.get("peerId").str_or_empty()).copied();
        let call = risk::Call::new(tool, args, shell, cx.binding.get("root").str_or_empty());
        // only the path is looked at: a command is no reading tool
        if reads && call.risk().is_none() { return Ok(()); }
        if tool == "Bash" {
            if let Some(cmd) = args.get("command").as_str() && cmd.chars().count() > MAX_BASH_APPROVAL_CHARS {
                return Err(format!(
                    "Bash was not run: command is {} characters, exceeding the {} character limit for approval review",
                    cmd.chars().count(), MAX_BASH_APPROVAL_CHARS
                ));
            }
        }
        let Some(permission) = cx.permission.clone() else {
            return Err(format!("{} was not run: the bridge has no approval gate wired for this conversation", tool));
        };
        if cancel.is_cancelled() { return Err(format!("{} was not run: the call was cancelled before approval", tool)); }
        let ask = PermissionAsk {
            hub_id: cx.hub_id.to_string(),
            agent_id: cx.agent_id.to_string(),
            session_id: cx.session_id.map(String::from),
            tool_key: format!("{}:{}", WORKSPACE_SERVER, tool),
            tool_call: self.permission_tool_call(tool, args),
            call: Some(call),
            reads,
            cancel: cancel.clone(),
        };
        match permission(ask) {
            Ok(PermissionDecision::Allow) | Ok(PermissionDecision::AllowAlways) => Ok(()),
            Ok(PermissionDecision::Deny(reason)) => Err(format!("{} was not run: {}", tool, reason)),
            Err(e) => Err(format!("{} was not run: {}", tool, e)),
        }
    }

    /// One call on the desktop computer of this conversation. What it refuses or fails at is the tool's answer, in its own
    /// words; `Err` is for a call that did not get there.
    fn call_peer(&self, call: &ToolCall, cx: &CallCtx, cancel: &Cancel) -> Result<Value, String> {
        let peers = self.peers.as_ref().ok_or("workspace peer relay is not wired on this bridge")?;
        let peer_id = cx.binding.get("peerId").str_or_empty();
        let p = &call.payload;
        let waits = p.bash.as_ref().filter(|b| !b.background).map(|b| b.timeout_ms).or(p.command.as_ref().map(|c| c.wait_ms));
        let timeout_ms = waits.map(|ms| ms + PEER_BASH_SLACK_MS).unwrap_or(PEER_TOOL_TIMEOUT_MS);
        let r = peers.call_peer_typed(
            peer_id, WorkspaceRequestKind::WorkspaceTool, cx.binding.get("root").as_str(), protocol::to_value(&call.payload), timeout_ms, Some(cancel),
        );
        match r {
            Ok(v) => render::answer(call, &v),
            Err(PeerCallError::Other(said)) => Ok(text_result(&said, true)),
            Err(e) => Err(e.to_string()),
        }
    }

    /// Who background commands and their output belong to. Session ids are only unique within one agent.
    fn conversation(cx: &CallCtx) -> Option<String> { cx.session_id.map(|s| format!("{}:{}", cx.hub_id, s)) }

    fn note_started(&self, call: &ToolCall, cx: &CallCtx, answer: &Value) {
        if !call.payload.bash.as_ref().is_some_and(|b| b.background) { return; }
        let (Some(conversation), Some((id, file))) = (Self::conversation(cx), render::started_command(answer)) else { return };
        let mut all = super::lock(&self.started);
        all.push_back(Started { owner: conversation.clone(), conversation, binding: cx.binding.clone(), id: id.to_string(), file: file.to_string() });
        if all.len() > MAX_STARTED { all.pop_front(); }
    }

    /// The tools as this computer has them.
    fn offered(&self, binding: &Value) -> Result<Vec<Value>, String> {
        if Self::is_peer_binding(binding) {
            let mut tools = tool_definitions();
            let peer_id = binding.get("peerId").str_or_empty();
            let has_skills = self.peers.as_ref()
                .and_then(|p| p.peer_or_cached(peer_id))
                .map(|p| !filter_skills(&p.skills, Self::allowed_skills(binding).as_deref()).is_empty())
                .unwrap_or(false);
            if has_skills {
                tools.push(read_skill_tool_schema());
            }
            return Ok(tools);
        }
        let Some(ref client) = self.client else { return Ok(vec![]); };
        match client.list_tools() {
            Ok(tools) if !tools.is_empty() && !is_old_cli(&tools) => Ok(tools),
            // Auth rejections fail closed so ExtensionHost logs the misconfiguration and exposes no tools.
            Err(e) if e.contains("refused the bridge's token") || e.contains("HTTP 401") || e.contains("HTTP 403") => Err(e),
            // Transient cold-start unreachability (Windows asleep / tunnel peer not yet connected) falls back
            // to the built-in schemas so the agent does not cache an empty tool list; tools/call still reports
            // the live error until the peer connects.
            Ok(_) | Err(_) => Ok(tool_definitions()),
        }
    }

    /// The conversation to name to the computer: for a command or its output file the one that started it.
    fn owner(&self, call: &ToolCall, cx: &CallCtx) -> Option<String> {
        let conversation = Self::conversation(cx)?;
        let (id, file) = (call.payload.command.as_ref().map(|c| &c.id), call.payload.read.as_ref().map(|r| &r.file_path));
        let all = super::lock(&self.started);
        let its = all.iter().find(|s| s.conversation == conversation && (Some(&s.id) == id || Some(&s.file) == file));
        Some(its.map(|s| s.owner.clone()).unwrap_or(conversation))
    }

    /// Why a call about a background command cannot work on this conversation's computer.
    fn no_background(&self, call: &ToolCall, cx: &CallCtx) -> Option<String> {
        if !call.payload.bash.as_ref().is_some_and(|b| b.background) && call.payload.command.is_none() { return None; }
        let id = cx.binding.get("peerId").str_or_empty();
        self.peers.as_ref().filter(|p| Self::is_peer_binding(cx.binding) && p.lacks(id, WorkspaceAbility::BackgroundCommands))?;
        Some("The Leash app on that computer cannot run commands in the background. Run the command without run_in_background and with a longer timeout (at most 600000), or tell the user to update Leash there.".into())
    }

    /// Why this conversation's computer cannot take a call at all, before anyone is asked to approve one.
    fn too_old(&self, cx: &CallCtx) -> Option<String> {
        if Self::is_peer_binding(cx.binding) {
            let id = cx.binding.get("peerId").str_or_empty();
            let peers = self.peers.as_ref().filter(|p| p.lacks(id, WorkspaceAbility::Tools))?;
            let name = peers.peer_or_cached(id).map(|p| p.name).unwrap_or_else(|| id.to_string());
            return Some(format!("the Leash app on {} does not have the workspace tools of this bridge. Tell the user to update Leash on that computer; nothing here can be done until then.", name));
        }
        let old = self.client.as_ref().and_then(|c| c.known_tools()).is_some_and(|t| is_old_cli(&t));
        old.then(|| "the `leash-bridge workspace` program on the workspace computer is older than this bridge. Tell the user to update it and start it again; nothing here can be done until then.".into())
    }

    fn is_peer_binding(binding: &Value) -> bool {
        binding.get("mode").as_str() == Some("peer")
    }
}

impl Extension for WorkspaceExtension {
    fn name(&self) -> &str { WORKSPACE_SERVER }
    fn title(&self) -> &str { "Leash Remote Workspace" }

    fn attach(&self, cx: &AttachCtx) -> Result<Value, String> {
        if let (Some(ws), Some(_)) = (cx.workspace, &self.peers) {
            let mut b = obj! {
                "mode" => "peer",
                "agent" => cx.agent_id,
                "peerId" => ws.peer_id.as_str(),
                "root" => ws.root.as_str(),
            };
            if let Some(ref name) = ws.peer_name {
                b.set("peerName", name.as_str());
            }
            if let Some(ref skills) = ws.skills {
                b.set("skills", Value::Array(skills.iter().map(|s| Value::from(s.as_str())).collect()));
            }
            return Ok(b);
        }
        if !self.serves_static(cx.agent_id) { return Ok(Value::Null); }
        Ok(obj! { "agent" => cx.agent_id })
    }

    fn instructions(&self, binding: &Value) -> Result<Option<String>, String> {
        if Self::is_peer_binding(binding) {
            let peer_id = binding.get("peerId").str_or_empty();
            let root = binding.get("root").str_or_empty();
            let peer = self.peers.as_ref().and_then(|p| p.peer_or_cached(peer_id));
            let peer_name = peer.as_ref().map(|p| p.name.as_str())
                .or_else(|| binding.get("peerName").as_str())
                .unwrap_or(peer_id);
            let platform = peer.as_ref().map(|p| p.platform.as_str()).unwrap_or("desktop");
            let skills = peer.as_ref()
                .map(|p| filter_skills(&p.skills, Self::allowed_skills(binding).as_deref()))
                .unwrap_or_default();
            return Ok(Some(peer_workspace_instructions(peer_name, platform, root, &skills)));
        }
        Ok(Some(prompt_appendix_for(binding.get("agent").str_or_empty())))
    }

    /// `instructions` and what that computer says about the project. A conversation that is loaded again keeps the text it
    /// has while its prompt cache is alive, and when the computer cannot be asked.
    fn instructions_for(&self, binding: &Value, cx: &InstructionsCtx) -> Result<Option<String>, String> {
        let asked = brief::asked_for(binding.get("agent").str_or_empty());
        let had = cx.session_id.or(cx.forked_from).and_then(|s| self.kept.get(cx.hub_id, s));
        // the bridge may have been started since the computer told its shell
        if let Some(shell) = cx.session_id.or(cx.forked_from).and_then(|s| self.kept.shell(cx.hub_id, s)) {
            super::lock(&self.shells).entry(binding.get("peerId").str_or_empty().to_string()).or_insert(shell);
        }
        // Codex refuses to go on with another text than the one the conversation started with
        if had.is_some() && (cx.cached || asked.instructions == WorkspaceInstructionSet::Codex) { return Ok(had); }
        let about = match self.read_context(binding, &asked) {
            Ok(c) => {
                super::lock(&self.shells).insert(binding.get("peerId").str_or_empty().to_string(), c.shell);
                brief::text(&c, asked.instructions)
            }
            Err(_) if had.is_some() => return Ok(had),
            Err(why) => brief::unread(&why, asked.instructions),
        };
        let text = self.instructions(binding)?.map(|t| format!("{}\n\n{}", t, about));
        if let Some(s) = cx.session_id { self.bound(binding, cx.hub_id, s, text.as_deref()); }
        Ok(text)
    }

    fn bound(&self, binding: &Value, hub_id: &str, session_id: &str, instructions: Option<&str>) {
        // one that says nothing about the project is not worth keeping: the next load asks again
        if let Some(t) = instructions.filter(|t| !t.contains(brief::UNREAD)) {
            let shell = super::lock(&self.shells).get(binding.get("peerId").str_or_empty()).copied();
            self.kept.put(hub_id, session_id, t, shell);
        }
    }

    fn tools(&self, binding: &Value) -> Result<Vec<Value>, String> {
        let tools = self.offered(binding)?;
        Ok(match patience::longest_wait_ms(binding.get("agent").str_or_empty()) {
            Some(most) => schema::within(tools, most),
            None => tools,
        })
    }

    fn call(&self, tool: &str, args: &Value, cx: &CallCtx, cancel: &Cancel) -> Result<Value, String> {
        let peer = Self::is_peer_binding(cx.binding);
        if tool == "ReadSkill" && peer {
            let peers = self.peers.as_ref().ok_or("workspace peer relay is not wired on this bridge")?;
            let (peer_id, root) = (cx.binding.get("peerId").str_or_empty(), cx.binding.get("root").as_str());
            return peers.call_peer(peer_id, WorkspaceRequestKind::ReadSkill, root, args.clone(), 30_000, Some(cancel));
        }
        let began = rt::now_ms();
        if let Some(e) = self.too_old(cx) { return Err(e); }
        // a call that cannot work is refused before the user is asked about it
        let mut call = match args::kind_of(tool).map(|_| args::parse(tool, args)) {
            Some(Err(e)) => return Ok(text_result(&e, true)),
            Some(Ok(mut c)) => {
                if let Some(e) = self.no_background(&c, cx) { return Ok(text_result(&e, true)); }
                c.payload.conversation = self.owner(&c, cx);
                Some(c)
            }
            None => None,
        };
        let too_late = || format!("{} was not run: the user did not approve it in time. You cannot wait longer for one call. Tell the user, and ask for it again when they can answer.", tool);
        if let Err(e) = self.approve(tool, args, cx, cancel) {
            // the host counts from a moment earlier
            let over = patience::ends_after_ms(cx.agent_id).is_some_and(|ms| rt::now_ms().saturating_sub(began) + 1000 >= ms);
            return Err(if over { too_late() } else { e });
        }
        let fitted;
        let args = match (patience::longest_wait_ms(cx.agent_id), call.as_mut()) {
            (Some(most), Some(c)) => {
                let left = most.saturating_sub(rt::now_ms().saturating_sub(began));
                if left < LEAST_COMMAND_MS && c.payload.bash.as_ref().is_some_and(|b| !b.background) { return Err(too_late()); }
                fitted = args::within(c, args, left);
                &fitted
            }
            _ => args,
        };
        // the answer to an approval can cross the agent's cancel
        if cancel.is_cancelled() { return Err(format!("{} was not run: the call was cancelled", tool)); }
        let answer = if peer {
            match &call { Some(c) => self.call_peer(c, cx, cancel), None => Err(format!("unknown workspace tool: {}", tool)) }
        } else {
            let client = self.client.as_ref().ok_or("static remote workspace is not configured")?;
            let conversation = call.as_ref().map_or_else(|| Self::conversation(cx), |c| c.payload.conversation.clone());
            client.call_tool(tool, args, conversation.as_deref(), cancel)
        }?;
        if let Some(c) = &call { self.note_started(c, cx, &answer); }
        Ok(answer)
    }

    /// The commands such a conversation left in the background are stopped: no agent can ask about them any more, and the
    /// user does not see them. Those that started before the undone part go on and belong to `heir`. A computer that is
    /// offline is not reached; there they end at their time limit.
    fn abandoned(&self, hub_id: &str, session_id: &str, gone: Option<&dyn Fn(&str) -> bool>, heir: Option<&str>) {
        let conversation = format!("{}:{}", hub_id, session_id);
        let mut chosen = Vec::new();
        super::lock(&self.started).retain_mut(|s| {
            if s.conversation != conversation { return true; }
            let stop = gone.is_none_or(|g| g(&render::started_line(&s.id)));
            if stop { chosen.push(s.clone()); }
            else if let Some(h) = heir { s.conversation = format!("{}:{}", hub_id, h); }
            !stop
        });
        if chosen.is_empty() { return; }
        let (peers, client) = (self.peers.clone(), self.client.clone());
        rt::spawn("stop-commands", move || {
            for s in chosen {
                let args = obj! { "shell_id" => s.id.as_str() };
                if !Self::is_peer_binding(&s.binding) {
                    if let Some(c) = &client { let _ = c.call_tool("KillShell", &args, Some(&s.owner), &Cancel::new()); }
                    continue;
                }
                let (Some(peers), Ok(mut call)) = (&peers, args::parse("KillShell", &args)) else { continue };
                call.payload.conversation = Some(s.owner);
                let (peer_id, root) = (s.binding.get("peerId").str_or_empty(), s.binding.get("root").as_str());
                let _ = peers.call_peer_typed(peer_id, WorkspaceRequestKind::WorkspaceTool, root, protocol::to_value(&call.payload), STOP_TIMEOUT_MS, None);
            }
        });
    }

    fn allows(&self, _hub_id: &str, agent_id: &str, binding: &Value) -> bool {
        if Self::is_peer_binding(binding) {
            return self.peers.is_some();
        }
        self.serves_static(agent_id)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_long_path_keeps_its_file_name() {
        assert_eq!(clip_path("src/a.rs", 120), "src/a.rs");
        let deep = format!("{}/the_file_that_changes.rs", "folder/".repeat(40));
        let short = clip_path(&deep, 120);
        assert_eq!(short.chars().count(), 120);
        assert!(short.starts_with("folder/") && short.contains('…') && short.ends_with("/the_file_that_changes.rs"), "{}", short);
        assert_eq!(clip_path(&format!("a/{}.rs", "n".repeat(300)), 20), format!("…{}.rs", "n".repeat(16)));
    }
}
