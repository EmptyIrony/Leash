//! Remote workspace MCP server (Phase 1): a standalone Streamable HTTP MCP
//! endpoint exposing six path-confined workspace tools (`Read`, `Write`,
//! `Edit`, `Glob`, `Grep`, `Bash`) for one `--root` directory.
//!
//! The listener and JSON-RPC framing reuse the bridge's small std-only stack
//! (`ws::read_request`, `json::Value`, `rt::spawn`, `crypto`), so this module
//! adds no dependency to `Cargo.toml`.

use crate::crypto;
use crate::ext::text_result;
use crate::json::Value;
use crate::protocol::{
    to_value, WorkspaceBashArgs, WorkspaceBashResult, WorkspaceChangeResult, WorkspaceEditArgs, WorkspaceGlobArgs,
    WorkspaceGlobResult, WorkspaceGrepArgs, WorkspaceGrepFile, WorkspaceGrepLine, WorkspaceGrepMode, WorkspaceGrepResult,
    WorkspaceReadArgs, WorkspaceReadResult, WorkspaceToolKind, WorkspaceToolPayload, WorkspaceWriteArgs,
};
use crate::rt;
use std::collections::{HashMap, VecDeque};
use std::ffi::OsStr;
use std::fs;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{Shutdown, TcpListener, TcpStream};
use std::path::{Component, Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

pub mod agentcfg;
pub mod agycall;
mod args;
mod brief;
pub(crate) mod cards;
pub mod client;
mod commands;
mod context;
mod gitstate;
mod glob;
mod inside;
mod kept;
pub mod own;
pub mod peer;
mod regex;
mod render;
pub mod risk;
mod schema;
pub mod settings;
mod shell;
mod subagents;
pub mod ext;
pub mod tunnel;
#[cfg(test)]
mod tests;

pub use client::RemoteWorkspaceClient;
pub use ext::WorkspaceExtension;
pub use peer::{LocalMcpExtension, NotHere, PeerCallError, WorkspacePeers, LOCAL_MCP_SERVER};
pub use server::WorkspaceServer;
pub use settings::{agent_enabled, workspace_setting, TunnelConfig, WorkspaceConfig, WorkspaceSetting};

/// Locks a mutex without ever panicking on poisoning (our critical sections hold no panicking code).
pub(super) fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// The MCP server name agents and the bridge's configuration use for the remote workspace.
/// Must not be `"workspace"` — Claude Code >= 2.1.128 reserves `"workspace"` and silently skips it (T1).
pub const WORKSPACE_SERVER: &str = "leash_workspace";

/// The key in a tools/call's `_meta` that tells `leash-bridge workspace` which conversation the call is from: its
/// background commands belong to it.
pub(super) const CONVERSATION_META: &str = "leash/conversation";

/// The method that asks `leash-bridge workspace` for the project's context (a `WorkspaceContextArgs`, answered with
/// `WorkspaceContext`). Not part of MCP, and not a tool: only the bridge asks.
pub(super) const CONTEXT_METHOD: &str = "leash/context";

mod server {
    use super::*;

    const MAX_BODY: usize = 16 * 1024 * 1024;
    const PROTOCOL_VERSIONS: [&str; 3] = ["2025-06-18", "2025-03-26", "2024-11-05"];

    pub struct WorkspaceServer {
        addr: std::net::SocketAddr,
        url: String,
        token: String,
        root: PathBuf,
        closed: Arc<AtomicBool>,
        workspace: Arc<Workspace>,
    }

    impl WorkspaceServer {
        pub fn start(root: impl AsRef<Path>, bind: &str, token: Option<String>) -> Result<WorkspaceServer, String> {
            let workspace = Workspace::new(root)?;
            let token = match token {
                Some(t) if !tunnel::valid_token(&t) => return Err("token must be non-empty and must not contain control characters or newlines".into()),
                Some(t) => t,
                None => crypto::random_b64url(32),
            };
            let listener = TcpListener::bind(bind).map_err(|e| format!("cannot bind {}: {}", bind, e))?;
            let addr = listener.local_addr().map_err(|e| format!("cannot read listener address: {}", e))?;
            let url = format!("http://{}/mcp", addr);
            let closed = Arc::new(AtomicBool::new(false));
            let root = workspace.root().to_path_buf();
            let ws = Arc::new(workspace);
            let token_arc = Arc::new(token.clone());
            let closed_thread = closed.clone();
            let workspace = ws.clone();
            rt::spawn("workspace-mcp", move || {
                for stream in listener.incoming() {
                    if closed_thread.load(Ordering::SeqCst) { break; }
                    let Ok(stream) = stream else { continue };
                    let ws = ws.clone();
                    let token = token_arc.clone();
                    rt::spawn("workspace-http", move || serve_connection(&ws, &token, stream));
                }
            });
            Ok(WorkspaceServer { addr, url, token, root, closed, workspace })
        }

        pub fn addr(&self) -> std::net::SocketAddr { self.addr }
        pub fn url(&self) -> &str { &self.url }
        pub fn token(&self) -> &str { &self.token }
        pub fn root(&self) -> &Path { &self.root }
        /// Stops every command that still runs, in the background too: this program is about to end.
        pub fn stop_commands(&self) { self.workspace.stop_commands(); }

        pub fn close(&self) {
            self.closed.store(true, Ordering::SeqCst);
            let _ = TcpStream::connect(tunnel::loopback_wake_addr(self.addr)); // wakes the accept loop
        }
    }

    impl Drop for WorkspaceServer {
        fn drop(&mut self) { self.close(); }
    }

    fn reason(status: u16) -> &'static str {
        match status {
            200 => "OK",
            202 => "Accepted",
            400 => "Bad Request",
            401 => "Unauthorized",
            404 => "Not Found",
            405 => "Method Not Allowed",
            413 => "Payload Too Large",
            _ => "Internal Server Error",
        }
    }

    fn reply(stream: &mut TcpStream, status: u16, body: Option<&Value>, extra_headers: &str) {
        let text = body.map(Value::to_json).unwrap_or_default();
        let content_type = if body.is_some() { "content-type: application/json\r\n" } else { "" };
        let raw = format!(
            "HTTP/1.1 {} {}\r\n{}content-length: {}\r\nconnection: close\r\n{}\r\n{}",
            status, reason(status), content_type, text.len(), extra_headers, text
        );
        let _ = stream.write_all(raw.as_bytes());
        let _ = stream.flush();
        let _ = stream.shutdown(Shutdown::Write);
    }

    fn drain(r: &mut BufReader<TcpStream>, len: usize) {
        if len > 0 { let _ = std::io::copy(&mut r.by_ref().take(len as u64), &mut std::io::sink()); }
    }

    fn jsonrpc_error(id: Value, code: i64, message: &str) -> Value {
        obj! { "jsonrpc" => "2.0", "id" => id, "error" => obj! { "code" => code, "message" => message } }
    }

    fn jsonrpc_result(id: Value, result: Value) -> Value {
        obj! { "jsonrpc" => "2.0", "id" => id, "result" => result }
    }

    fn handle_message(ws: &Workspace, msg: &Value, extra_cancel: Option<&rt::Cancel>) -> Result<Option<Value>, (i16, Value)> {
        if !msg.is_object() { return Err((400, jsonrpc_error(Value::Null, -32600, "Invalid Request"))); }
        let Some(method) = msg.get("method").as_str() else {
            // A response or other non-request JSON-RPC object: nothing to answer.
            return Ok(None);
        };
        let has_id = msg.has("id") && !msg.get("id").is_null();
        if !has_id {
            if method == "notifications/cancelled" {
                let req_id = msg.get("params").get("requestId");
                if !req_id.is_null() { ws.cancel_request(&req_id.to_json()); }
            }
            return Ok(None);
        }
        let id = msg.get("id").clone();
        let params = if msg.get("params").is_object() { msg.get("params").clone() } else { Value::object() };
        let result = match method {
            "initialize" => {
                let asked = params.get("protocolVersion").as_str();
                let version = asked.filter(|v| PROTOCOL_VERSIONS.contains(v)).unwrap_or(PROTOCOL_VERSIONS[0]);
                obj! {
                    "protocolVersion" => version,
                    "capabilities" => obj! { "tools" => Value::object() },
                    "serverInfo" => obj! { "name" => "leash-workspace", "title" => "Leash Remote Workspace", "version" => env!("CARGO_PKG_VERSION") },
                    "instructions" => ws.instructions()
                }
            }
            "ping" => Value::object(),
            "tools/list" => obj! { "tools" => schema::tool_definitions() },
            CONTEXT_METHOD => match crate::protocol::from_value(&params) {
                Ok(a) => to_value(&context::gather(ws.root(), Path::new(&crate::platform::home_dir()), &a)),
                Err(e) => return Ok(Some(jsonrpc_error(id, -32602, &format!("Invalid params: {}", e)))),
            },
            "tools/call" => {
                let name = params.get("name").as_str().unwrap_or("");
                if !Workspace::has_tool(name) {
                    return Ok(Some(jsonrpc_error(id, -32602, &format!("Unknown tool: {}", name))));
                }
                let args = if params.get("arguments").is_object() { params.get("arguments").clone() } else { Value::object() };
                let (cancel, _guard) = ws.track_request(id.to_json());
                if let Some(ext) = extra_cancel {
                    let c = cancel.clone();
                    ext.on_cancel(move || c.cancel());
                }
                match ws.invoke_with_cancel(name, &args, params.at(&["_meta", CONVERSATION_META]).as_str(), &cancel) {
                    Some(answer) => answer,
                    None => return Ok(Some(jsonrpc_error(id, -32602, &format!("Unknown tool: {}", name)))),
                }
            }
            other => return Ok(Some(jsonrpc_error(id, -32601, &format!("Method not found: {}", other)))),
        };
        Ok(Some(jsonrpc_result(id, result)))
    }

    /// Handles one raw MCP JSON-RPC body exactly like `POST /mcp` does after its auth check, for the
    /// reverse tunnel (where the transport auth happened at the WebSocket upgrade). When `cancel` fires
    /// (e.g. tunnel session disconnect), any in-flight tool call is aborted promptly.
    pub(super) fn handle_body_cancellable(ws: &Workspace, body: &str, cancel: Option<&rt::Cancel>) -> (u16, String, &'static str) {
        if body.len() > MAX_BODY { return (413, String::new(), ""); }
        if body.is_empty() { return (400, jsonrpc_error(Value::Null, -32700, "Parse error").to_json(), "application/json"); }
        let parsed = crate::json::parse(body);
        let Ok(msg) = parsed else { return (400, jsonrpc_error(Value::Null, -32700, "Parse error").to_json(), "application/json"); };
        match handle_message(ws, &msg, cancel) {
            Ok(Some(answer)) => (200, answer.to_json(), "application/json"),
            Ok(None) => (202, String::new(), ""),
            Err((status, answer)) => (status as u16, answer.to_json(), "application/json"),
        }
    }

    fn serve_connection(ws: &Workspace, token: &str, stream: TcpStream) {
        // an idle peer must not hold a connection thread forever (per-read timeout, reset by each read)
        let _ = stream.set_read_timeout(Some(Duration::from_secs(30)));
        let Ok(rs) = stream.try_clone() else { return };
        let mut r = BufReader::new(rs);
        let mut w = stream;
        let Ok(Some(req)) = crate::ws::read_request(&mut r) else { return };
        let len: usize = req.header("content-length").and_then(|v| v.trim().parse().ok()).unwrap_or(0);
        if len > MAX_BODY { return reply(&mut w, 413, None, ""); }
        if req.path() != "/mcp" {
            drain(&mut r, len);
            return reply(&mut w, 404, None, "");
        }
        if req.method != "POST" {
            drain(&mut r, len);
            return reply(&mut w, 405, None, "allow: POST\r\n");
        }
        let auth = req.header("authorization").unwrap_or("").trim();
        let given = auth.split_once(' ').filter(|(scheme, _)| scheme.eq_ignore_ascii_case("Bearer")).map(|(_, value)| value.trim()).unwrap_or("");
        if given.is_empty() || !crypto::timing_safe_eq(given.as_bytes(), token.as_bytes()) {
            drain(&mut r, len);
            return reply(&mut w, 401, None, "www-authenticate: Bearer\r\n");
        }
        if len == 0 { return reply(&mut w, 400, Some(&jsonrpc_error(Value::Null, -32700, "Parse error")), ""); }
        let mut body = vec![0u8; len];
        if r.read_exact(&mut body).is_err() { return; }
        let parsed = crate::json::parse(&String::from_utf8_lossy(&body));
        let Ok(msg) = parsed else {
            return reply(&mut w, 400, Some(&jsonrpc_error(Value::Null, -32700, "Parse error")), "");
        };
        match handle_message(ws, &msg, None) {
            Ok(Some(answer)) => reply(&mut w, 200, Some(&answer), ""),
            Ok(None) => reply(&mut w, 202, None, ""),
            Err((status, answer)) => reply(&mut w, status as u16, Some(&answer), ""),
        }
    }
}

// ---------------------------------------------------------------- workspace tools

/// Largest file Read and Edit will load whole (Grep skips larger files and says so); keeps one
/// oversized log from exhausting the bridge's memory.
const MAX_FILE_BYTES: usize = 16 * 1024 * 1024;
/// Longest line Grep keeps for matching (the rest of a longer line is drained, not buffered).
const MAX_GREP_LINE_BYTES: usize = 64 * 1024;
/// Longest line Grep shows.
const MAX_SHOWN_LINE_CHARS: usize = 2000;
/// Maximum wall-clock time a Glob or Grep walk/scan may run before returning a timeout error.
const SEARCH_DEADLINE_MS: u64 = 30_000;

/// Key used by `PathLocks`: case-folded on Windows and macOS so concurrent writes to `src/Foo.rs` and
/// `src/foo.rs` before the file exists serialize on the same mutex rather than racing on the same inode.
fn lock_key(path: &Path) -> PathBuf {
    #[cfg(any(windows, target_os = "macos"))]
    { PathBuf::from(path.to_string_lossy().to_lowercase()) }
    #[cfg(not(any(windows, target_os = "macos")))]
    { path.to_path_buf() }
}

/// Per-file locks so concurrent `Write` and `Edit` requests on the same path serialize their whole
/// read/validate/replace section (a lost-update race otherwise lets two edits overwrite each other). The
/// table lock is only held to look up or prune an entry, never during disk I/O; an entry is removed
/// once no other thread holds or waits for it.
#[derive(Default)]
struct PathLocks { map: Mutex<HashMap<PathBuf, Arc<Mutex<()>>>> }

impl PathLocks {
    fn with_lock<R>(&self, path: &Path, f: impl FnOnce() -> R) -> R {
        let key = lock_key(path);
        let arc: Arc<Mutex<()>> = {
            let mut g = lock(&self.map);
            g.entry(key.clone()).or_insert_with(|| Arc::new(Mutex::new(()))).clone()
        };
        let out = { let _guard = lock(&arc); f() };
        {
            let mut g = lock(&self.map);
            // map + our local `arc` only: nobody else is waiting on or using this entry
            if Arc::strong_count(&arc) == 2 && g.get(&key).is_some_and(|cur| Arc::ptr_eq(cur, &arc)) {
                g.remove(&key);
            }
        }
        out
    }
}

struct RequestGuard {
    map: Arc<Mutex<HashMap<String, rt::Cancel>>>,
    key: String,
    cancel: rt::Cancel,
}

impl Drop for RequestGuard {
    fn drop(&mut self) {
        let mut g = lock(&self.map);
        if g.get(&self.key).is_some_and(|c| c.same(&self.cancel)) {
            g.remove(&self.key);
        }
    }
}

#[derive(Clone)]
struct Workspace {
    root: PathBuf,
    locks: Arc<PathLocks>,
    inflight: Arc<Mutex<HashMap<String, rt::Cancel>>>,
    commands: Arc<commands::Commands>,
}

impl Workspace {
    fn new(root: impl AsRef<Path>) -> Result<Workspace, String> {
        let canonical = fs::canonicalize(root.as_ref()).map_err(|e| format!("cannot open workspace root {}: {}", root.as_ref().display(), e))?;
        let metadata = fs::metadata(&canonical).map_err(|e| format!("cannot stat workspace root {}: {}", canonical.display(), e))?;
        if !metadata.is_dir() { return Err(format!("workspace root is not a directory: {}", canonical.display())); }
        let commands_dir = Path::new(&crate::platform::home_dir()).join(".leash").join("commands");
        Ok(Workspace { root: canonical, locks: Arc::new(PathLocks::default()), inflight: Arc::new(Mutex::new(HashMap::new())), commands: Arc::new(commands::Commands::new(commands_dir)) })
    }

    fn root(&self) -> &Path { &self.root }

    fn track_request(&self, id_key: String) -> (rt::Cancel, RequestGuard) {
        let cancel = rt::Cancel::new();
        lock(&self.inflight).insert(id_key.clone(), cancel.clone());
        (cancel.clone(), RequestGuard { map: self.inflight.clone(), key: id_key, cancel })
    }

    fn cancel_request(&self, id_key: &str) {
        if let Some(c) = lock(&self.inflight).get(id_key).cloned() {
            c.cancel();
        }
    }

    fn stop_commands(&self) {
        for c in lock(&self.inflight).values().cloned().collect::<Vec<_>>() { c.cancel(); }
        self.commands.stop_all();
    }

    fn instructions(&self) -> String {
        format!(
            "Controls the remote workspace directory {} on the machine running leash-bridge. Use these workspace MCP tools (Read, Write, Edit, Glob, Grep, Bash) for files and shell commands there; paths are relative to that root, or absolute inside it. Bash runs as the bridge user's OS account, and each command starts in the workspace root.",
            self.root.display()
        )
    }

    fn has_tool(name: &str) -> bool { args::kind_of(name).is_some() }

    /// The answer in one text, as a test reads it.
    #[cfg(test)]
    fn invoke(&self, name: &str, args: &Value) -> Option<Result<String, String>> {
        let r = self.invoke_with_cancel(name, args, Some("test"), &rt::Cancel::new())?;
        let text = r.get("content").idx(0).get("text").str_or_empty().to_string();
        Some(if r.get("isError").as_bool() == Some(true) { Err(text) } else { Ok(text) })
    }

    /// Runs one tools/call of `conversation` as an agent wrote it; None for a tool that does not exist.
    fn invoke_with_cancel(&self, name: &str, args: &Value, conversation: Option<&str>, cancel: &rt::Cancel) -> Option<Value> {
        args::kind_of(name)?;
        let answer = args::parse(name, args).and_then(|mut call| {
            call.payload.conversation = conversation.map(String::from);
            render::answer(&call, &self.run(&call.payload, cancel)?)
        });
        Some(answer.unwrap_or_else(|e| text_result(&e, true)))
    }

    /// Runs a checked call, answered the way a desktop app answers the bridge.
    fn run(&self, p: &WorkspaceToolPayload, cancel: &rt::Cancel) -> Result<Value, String> {
        fn given<T>(args: &Option<T>) -> Result<&T, String> { args.as_ref().ok_or_else(|| "the call has no arguments".to_string()) }
        let search = Duration::from_millis(SEARCH_DEADLINE_MS);
        let conversation = p.conversation.as_deref().unwrap_or_default();
        Ok(match p.tool {
            WorkspaceToolKind::Read => {
                let a = given(&p.read)?;
                let target = match self.commands.file_of(conversation, &a.file_path) { Some(f) => f, None => self.resolve(&a.file_path)? };
                to_value(&self.read(&target, a)?)
            }
            WorkspaceToolKind::Write => to_value(&self.write(given(&p.write)?)?),
            WorkspaceToolKind::Edit => to_value(&self.edit(given(&p.edit)?)?),
            WorkspaceToolKind::Glob => to_value(&self.glob(given(&p.glob)?, cancel, search)?),
            WorkspaceToolKind::Grep => to_value(&self.grep(given(&p.grep)?, cancel, search)?),
            WorkspaceToolKind::Bash => {
                let a = given(&p.bash)?;
                if a.background { to_value(&self.commands.start(conversation, &a.command, &self.root, a.timeout_ms, cancel)?) } else { to_value(&self.bash(a, cancel)?) }
            }
            WorkspaceToolKind::CommandOutput => {
                let a = given(&p.command)?;
                to_value(&self.commands.look(conversation, &a.id, a.wait_ms, a.max_bytes as usize, cancel)?)
            }
            WorkspaceToolKind::StopCommand => {
                let a = given(&p.command)?;
                to_value(&self.commands.stop(conversation, &a.id, a.max_bytes as usize)?)
            }
        })
    }

    // ---------- path confinement ----------

    fn normalize_relative(input: &str) -> Result<PathBuf, String> {
        if input.is_empty() { return Err("path must not be empty".into()); }
        if input.contains('\0') { return Err("path must not contain a NUL byte".into()); }
        let path = Path::new(input);
        let mut out = PathBuf::new();
        for component in path.components() {
            match component {
                Component::CurDir => {}
                Component::Normal(part) => out.push(part),
                Component::ParentDir => {
                    if !out.pop() { return Err(format!("path escapes workspace root: {}", input)); }
                }
                Component::RootDir | Component::Prefix(_) => {
                    return Err(format!("path escapes workspace root: {}", input));
                }
            }
        }
        Ok(out)
    }

    /// Whether `path` names another computer (`\\server\share`). Only looking at such a path already sends this user's
    /// Windows sign-in there.
    fn is_network(path: &Path) -> bool {
        matches!(path.components().next(), Some(Component::Prefix(p)) if matches!(p.kind(), std::path::Prefix::UNC(..) | std::path::Prefix::VerbatimUNC(..)))
    }

    /// Where `input` leads by its spelling alone: from the root, or absolute. Nothing is touched on disk.
    fn locate(&self, input: &str) -> Result<PathBuf, String> {
        let native = if cfg!(windows) { native_drive(input) } else { None };
        let input = native.as_deref().unwrap_or(input);
        let path = Path::new(input);
        if !path.is_absolute() || input.contains('\0') { return Ok(self.root.join(Self::normalize_relative(input)?)); }
        let escapes = || format!("path escapes workspace root: {}", input);
        if Self::is_network(path) && !Self::is_network(&self.root) { return Err(escapes()); }
        let mut out = PathBuf::new();
        for component in path.components() {
            match component {
                Component::CurDir => {}
                Component::ParentDir => if !out.pop() { return Err(escapes()); },
                other => out.push(other.as_os_str()),
            }
        }
        Ok(out)
    }

    /// Resolves a path relative to the root or absolute, canonicalizing the nearest existing
    /// ancestor and rejecting whatever ends up outside the root, by `..`, by an absolute path or by a symlink. A link is
    /// read before anything follows it: it could lead to another computer (inside.rs).
    fn resolve(&self, input: &str) -> Result<PathBuf, String> {
        let candidate = inside::without_links(&self.locate(input)?).ok_or_else(|| format!("path escapes workspace root: {}", input))?;
        let mut probe = candidate.clone();
        let mut missing: Vec<std::ffi::OsString> = Vec::new();
        loop {
            if fs::symlink_metadata(&probe).is_ok() { break; }
            let Some(name) = probe.file_name().map(|s| s.to_os_string()) else {
                return Err(format!("path escapes workspace root: {}", input));
            };
            missing.push(name);
            if !probe.pop() { return Err(format!("path escapes workspace root: {}", input)); }
        }
        let canonical = fs::canonicalize(&probe).map_err(|e| format!("cannot resolve path '{}': {}", input, e))?;
        if !canonical.starts_with(&self.root) {
            return Err(format!("path escapes workspace root: {}", input));
        }
        let mut resolved = canonical;
        for part in missing.iter().rev() { resolved.push(part); }
        if !resolved.starts_with(&self.root) {
            return Err(format!("path escapes workspace root: {}", input));
        }
        Ok(resolved)
    }

    fn rel_string(&self, path: &Path) -> String {
        let rel = path.strip_prefix(&self.root).unwrap_or(path);
        let parts: Vec<String> = rel.components().filter_map(|c| match c {
            Component::Normal(s) => Some(s.to_string_lossy().into_owned()),
            _ => None,
        }).collect();
        if parts.is_empty() { ".".into() } else { parts.join("/") }
    }

    fn rel_to(base: &Path, path: &Path) -> String {
        let rel = path.strip_prefix(base).unwrap_or(path);
        let parts: Vec<String> = rel.components().filter_map(|c| match c {
            Component::Normal(s) => Some(s.to_string_lossy().into_owned()),
            _ => None,
        }).collect();
        parts.join("/")
    }

    /// Folders of files nobody wrote, left out of a search unless its pattern (`asked`) names them.
    fn is_skipped_dir(name: &OsStr, asked: &str) -> bool {
        name.to_str().is_some_and(|s| [".git", "target", "node_modules"].iter().any(|d| s.eq_ignore_ascii_case(d)) && !asked.contains(s))
    }

    fn check_search_budget(cancel: &rt::Cancel, deadline: Instant) -> Result<(), String> {
        if cancel.is_cancelled() { return Err("cancelled: true".into()); }
        if Instant::now() >= deadline { return Err("search timed out".into()); }
        Ok(())
    }

    fn walk_files(&self, base: &Path, asked: &str, out: &mut Vec<PathBuf>, cancel: &rt::Cancel, deadline: Instant) -> Result<(), String> {
        Self::check_search_budget(cancel, deadline)?;
        let metadata = fs::metadata(base).map_err(|e| format!("cannot stat {}: {}", base.display(), e))?;
        if metadata.is_file() { out.push(base.to_path_buf()); return Ok(()); }
        if !metadata.is_dir() { return Err(format!("not a regular file or directory: {}", base.display())); }
        let mut stack = vec![base.to_path_buf()];
        while let Some(dir) = stack.pop() {
            Self::check_search_budget(cancel, deadline)?;
            let rd = match fs::read_dir(&dir) {
                Ok(rd) => rd,
                Err(e) => if dir == base { return Err(format!("cannot read directory {}: {}", dir.display(), e)); } else { continue },
            };
            for entry in rd.flatten() {
                Self::check_search_budget(cancel, deadline)?;
                let Ok(file_type) = entry.file_type() else { continue };
                if file_type.is_symlink() { continue; } // never follow symlinks while walking
                let path = entry.path();
                if file_type.is_dir() {
                    if Self::is_skipped_dir(&entry.file_name(), asked) { continue; }
                    stack.push(path);
                } else if file_type.is_file() {
                    out.push(path);
                }
            }
        }
        Ok(())
    }

    // ---------- file helpers ----------

    fn decode_text(bytes: &[u8], display: &str) -> Result<String, String> {
        if bytes.iter().take(8192).any(|&b| b == 0) {
            return Err(format!("Refusing to read binary file: {}", display));
        }
        String::from_utf8(bytes.to_vec()).map_err(|_| format!("File is not valid UTF-8 text: {}", display))
    }

    fn remove_quietly(path: &Path) -> Option<String> {
        match fs::remove_file(path) {
            Ok(()) => None,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
            Err(e) => Some(format!("could not remove temporary file {}: {}", path.display(), e)),
        }
    }

    /// Replaces `target` with `tmp` without ever deleting the original before the new file is in place.
    /// A plain rename is used where the OS replaces atomically (Unix). Where that fails because a target
    /// exists (Windows refuses to rename onto an existing file), the original is moved to a backup beside
    /// it first; if the new file still cannot be moved into place the backup is moved back untouched. The
    /// backup is only removed after the new file is in place; if restoring or cleaning up fails, the error
    /// names the backup path and the backup is kept.
    fn replace_file(tmp: &Path, target: &Path, rename: &dyn Fn(&Path, &Path) -> std::io::Result<()>) -> Result<Option<String>, String> {
        let first = match rename(tmp, target) {
            Ok(()) => return Ok(None),
            Err(e) => e,
        };
        let had_target = match fs::symlink_metadata(target) {
            Ok(m) => !m.is_dir(),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => false,
            Err(e) => {
                let cleanup = Self::remove_quietly(tmp);
                return Err(format!("cannot write {}: {} (could not check the existing file: {}{})", target.display(), first, e, cleanup.map(|c| format!("; {}", c)).unwrap_or_default()));
            }
        };
        if !had_target {
            let cleanup = Self::remove_quietly(tmp);
            return Err(format!("cannot write {}: {}{}", target.display(), first, cleanup.map(|c| format!("; {}", c)).unwrap_or_default()));
        }
        let dir = target.parent().unwrap_or_else(|| Path::new("."));
        let name = target.file_name().map(|s| s.to_string_lossy().into_owned()).unwrap_or_else(|| "file".into());
        let bak = dir.join(format!(".{}.{}.bak", name, crypto::random_hex(6)));
        if let Err(e) = rename(target, &bak) {
            let cleanup = Self::remove_quietly(tmp);
            return Err(format!("cannot write {}: could not move the existing file aside: {} (rename into place failed: {}{})", target.display(), e, first, cleanup.map(|c| format!("; {}", c)).unwrap_or_default()));
        }
        match rename(tmp, target) {
            Ok(()) => match fs::remove_file(&bak) {
                Ok(()) => Ok(None),
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
                // the new file is in place; surface the leftover backup rather than hiding it
                Err(e) => Ok(Some(format!("backup left at {}: could not remove it: {}", bak.display(), e))),
            },
            Err(e) => {
                let cleanup = Self::remove_quietly(tmp);
                let extra = cleanup.map(|c| format!("; {}", c)).unwrap_or_default();
                match rename(&bak, target) {
                    Ok(()) => Err(format!("cannot write {}: {}{}", target.display(), e, extra)),
                    Err(re) => Err(format!("cannot write {}: {}; the original file was left at {} because restoring it failed: {}{}", target.display(), e, bak.display(), re, extra)),
                }
            }
        }
    }

    /// Writes through an exclusively created temporary file (synced before it replaces the target),
    /// preserving any existing file's permissions (e.g. executable or 0600 mode on Unix). The `Ok` note
    /// carries a warning when a leftover backup could not be removed after a successful write.
    fn atomic_write(target: &Path, bytes: &[u8]) -> Result<Option<String>, String> {
        let existing_perms = match fs::symlink_metadata(target) {
            Ok(meta) => {
                if meta.is_dir() { return Err(format!("cannot write {}: it is a directory", target.display())); }
                Some(meta.permissions())
            }
            Err(_) => None,
        };
        let dir = target.parent().ok_or_else(|| format!("cannot write {}: no parent directory", target.display()))?;
        let name = target.file_name().map(|s| s.to_string_lossy().into_owned()).unwrap_or_else(|| "file".into());
        let tmp = dir.join(format!(".{}.{}.tmp", name, crypto::random_hex(6)));
        let written = (|| -> Result<(), String> {
            let mut f = fs::OpenOptions::new().write(true).create_new(true).open(&tmp)
                .map_err(|e| format!("cannot create temporary file {}: {}", tmp.display(), e))?;
            if let Some(perms) = existing_perms {
                fs::set_permissions(&tmp, perms)
                    .map_err(|e| format!("cannot preserve permissions on {}: {}", tmp.display(), e))?;
            }
            f.write_all(bytes).map_err(|e| format!("cannot write {}: {}", tmp.display(), e))?;
            f.sync_all().map_err(|e| format!("cannot sync {}: {}", tmp.display(), e))
        })();
        if let Err(e) = written {
            let cleanup = Self::remove_quietly(&tmp);
            return Err(match cleanup { Some(c) => format!("{} (also: {})", e, c), None => e });
        }
        Self::replace_file(&tmp, target, &|from, to| fs::rename(from, to))
    }

    // ---------- tools ----------

    /// Reads one line from `reader` keeping at most `cap` bytes in `line` (the rest of that line is drained and
    /// counted in `total`), so a gigantic single-line file cannot exhaust memory. Returns `Ok(None)` at EOF (no
    /// bytes read) or `Ok(Some(line_truncated))`. A trailing `\r` of a CRLF line is stripped like `Read` always did.
    fn read_line_bounded<R: BufRead>(reader: &mut R, line: &mut Vec<u8>, cap: usize, total: &mut u64, max_total: u64) -> Result<Option<bool>, String> {
        line.clear();
        let mut truncated = false;
        let mut read_any = false;
        loop {
            let (take, newline) = {
                let chunk = reader.fill_buf().map_err(|e| format!("read failed: {}", e))?;
                if chunk.is_empty() { break; }
                read_any = true;
                let (take, newline) = match chunk.iter().position(|&b| b == b'\n') {
                    Some(i) => (i + 1, true),
                    None => (chunk.len(), false),
                };
                *total = total.saturating_add(take as u64);
                if *total > max_total { return Err(format!("file grew past the {} byte limit while reading", max_total)); }
                let body_len = if newline { take - 1 } else { take };
                if line.len() < cap {
                    let room = cap - line.len();
                    let copy = room.min(body_len);
                    line.extend_from_slice(&chunk[..copy]);
                    if copy < body_len { truncated = true; }
                } else if body_len > 0 {
                    truncated = true;
                }
                (take, newline)
            };
            reader.consume(take);
            if newline { break; }
        }
        if !read_any { return Ok(None); }
        if !truncated && line.last() == Some(&b'\r') { line.pop(); }
        Ok(Some(truncated))
    }

    fn read(&self, target: &Path, a: &WorkspaceReadArgs) -> Result<WorkspaceReadResult, String> {
        let input = a.file_path.as_str();
        let metadata = fs::metadata(target).map_err(|e| missing_or(input, &e, "read"))?;
        if metadata.is_dir() { return Err(format!("{} is a directory, not a file. Use Glob, or ls through Bash, to see what is in it.", input)); }
        if !metadata.is_file() { return Err(format!("Cannot read {}: not a regular file", input)); }
        if metadata.len() > MAX_FILE_BYTES as u64 {
            return Err(format!("File is too large to read ({} bytes; limit {} bytes). Use Grep, or a command that prints a part of it.", metadata.len(), MAX_FILE_BYTES));
        }
        let max_bytes = a.max_bytes as usize;
        let mut file = fs::File::open(target).map_err(|e| format!("cannot read {}: {}", input, e))?;
        // binary check on the first 8192 bytes, then stream the rest line by line (never loading the whole file)
        let mut prefix = Vec::with_capacity(8192);
        let mut chunk = [0u8; 8192];
        while prefix.len() < 8192 {
            let want = 8192 - prefix.len();
            let n = file.read(&mut chunk[..want]).map_err(|e| format!("cannot read {}: {}", input, e))?;
            if n == 0 { break; }
            prefix.extend_from_slice(&chunk[..n]);
        }
        if prefix.contains(&0) { return Err(format!("Refusing to read binary file: {}", input)); }
        let mut reader = BufReader::with_capacity(8192, std::io::Cursor::new(prefix).chain(file));
        let mut total_bytes: u64 = 0;
        let mut line_no: u64 = 0;
        let mut out = WorkspaceReadResult { text: String::new(), lines: 0, total_lines: None, more: false, image: None };
        let mut line: Vec<u8> = Vec::new();
        loop {
            let got = Self::read_line_bounded(&mut reader, &mut line, max_bytes, &mut total_bytes, MAX_FILE_BYTES as u64)
                .map_err(|e| format!("cannot read {}: {}", input, e))?;
            let Some(line_truncated) = got else {
                out.total_lines = Some(line_no);
                break;
            };
            line_no += 1;
            if line_no < a.offset { continue; }
            // Truncation comes before decoding: a character cut at the limit does not make the file invalid.
            if out.lines >= a.limit || line_truncated || out.text.len() + line.len() + 1 > max_bytes {
                out.more = true;
                break;
            }
            let text = std::str::from_utf8(&line).map_err(|_| format!("File is not valid UTF-8 text: {}", input))?;
            if out.lines > 0 { out.text.push('\n'); }
            out.text.push_str(text);
            out.lines += 1;
        }
        Ok(out)
    }

    fn write(&self, a: &WorkspaceWriteArgs) -> Result<WorkspaceChangeResult, String> {
        let input = a.file_path.as_str();
        let initial = self.resolve(input)?;
        self.locks.with_lock(&initial, || {
            // Re-resolve inside the lock so a concurrent symlink swap between initial resolve and I/O is caught.
            let target = self.resolve(input)?;
            let before = fs::metadata(&target);
            if before.as_ref().is_ok_and(|m| m.is_dir()) { return Err(format!("Cannot write to a directory: {}", input)); }
            if let Some(parent) = target.parent() {
                fs::create_dir_all(parent).map_err(|e| format!("cannot create parent directory for {}: {}", input, e))?;
            }
            let target = self.resolve(input)?;
            let warning = Self::atomic_write(&target, a.content.as_bytes())?;
            Ok(WorkspaceChangeResult { created: before.is_err(), replaced: 0, warning })
        })
    }

    /// The places of `needle` in `haystack`, where every `\n` in `needle` matches either `\n` or `\r\n` in `haystack`
    /// (so an Edit written from `Read`'s LF output matches a CRLF file).
    fn find_newline_flexible(haystack: &str, needle: &str) -> Vec<(usize, usize)> {
        let hb = haystack.as_bytes();
        let nb = needle.as_bytes();
        let (n, m) = (hb.len(), nb.len());
        let mut places = Vec::new();
        if m == 0 { return places; }
        let mut i = 0usize;
        while i < n {
            let starts = hb[i] == nb[0] || (nb[0] == b'\n' && hb[i] == b'\r' && i + 1 < n && hb[i + 1] == b'\n');
            if starts {
                let (mut hi, mut ni) = (i, 0usize);
                while ni < m {
                    if nb[ni] == b'\n' {
                        if hi + 1 < n && hb[hi] == b'\r' && hb[hi + 1] == b'\n' { hi += 2; }
                        else if hi < n && hb[hi] == b'\n' { hi += 1; }
                        else { break; }
                        ni += 1;
                    } else if hi < n && hb[hi] == nb[ni] {
                        hi += 1;
                        ni += 1;
                    } else {
                        break;
                    }
                }
                if ni == m {
                    places.push((i, hi));
                    i = hi.max(i + 1);
                    continue;
                }
            }
            i += 1;
        }
        places
    }

    fn edit(&self, a: &WorkspaceEditArgs) -> Result<WorkspaceChangeResult, String> {
        let input = a.file_path.as_str();
        if a.old_string.is_empty() { return self.create_by_edit(a); }
        let initial = self.resolve(input)?;
        self.locks.with_lock(&initial, || {
            let target = self.resolve(input)?;
            let metadata = fs::metadata(&target).map_err(|e| missing_or(input, &e, "edit"))?;
            if metadata.is_dir() { return Err(format!("Cannot edit directory as file: {}", input)); }
            if !metadata.is_file() { return Err(format!("Cannot edit {}: not a regular file", input)); }
            if metadata.len() > MAX_FILE_BYTES as u64 {
                return Err(format!("Cannot edit {}: file is too large ({} bytes; limit {} bytes)", input, metadata.len(), MAX_FILE_BYTES));
            }
            let raw = fs::read(&target).map_err(|e| format!("cannot edit {}: {}", input, e))?;
            let original = Self::decode_text(&raw, input)?;
            // Read shows a CRLF file's lines without the \r, so an edit written from that output says \n: such a break
            // matches either kind, only the exact places are replaced, and the new text gets the file's own line ends.
            let crlf = original.contains("\r\n");
            let places: Vec<(usize, usize)> = if original.contains(&a.old_string) || !crlf || a.old_string.contains("\r\n") {
                original.match_indices(&a.old_string).map(|(i, s)| (i, i + s.len())).collect()
            } else {
                Self::find_newline_flexible(&original, &a.old_string)
            };
            if places.is_empty() { return Err(format!("String to replace not found in file.\nString: {}", a.old_string)); }
            if places.len() > 1 && !a.replace_all {
                return Err(format!("Found {} matches of the string to replace, but replace_all is false. To replace all occurrences, set replace_all to true. To replace only one occurrence, please provide more context to uniquely identify the instance.\nString: {}", places.len(), a.old_string));
            }
            let new = if crlf { a.new_string.replace("\r\n", "\n").replace('\n', "\r\n") } else { a.new_string.clone() };
            let mut updated = String::with_capacity(original.len() + new.len());
            let mut from = 0;
            for (start, end) in &places {
                updated.push_str(&original[from..*start]);
                updated.push_str(&new);
                from = *end;
            }
            updated.push_str(&original[from..]);
            let warning = Self::atomic_write(&target, updated.as_bytes())?;
            Ok(WorkspaceChangeResult { created: false, replaced: places.len() as u64, warning })
        })
    }

    /// An Edit without an `old_string` creates the file, as Claude Code's does.
    fn create_by_edit(&self, a: &WorkspaceEditArgs) -> Result<WorkspaceChangeResult, String> {
        let target = self.resolve(&a.file_path)?;
        if fs::metadata(&target).is_ok_and(|m| m.len() > 0 || m.is_dir()) { return Err("Cannot create new file - file already exists.".into()); }
        self.write(&WorkspaceWriteArgs { file_path: a.file_path.clone(), content: a.new_string.clone() })
    }

    /// The files under `base` that the search asks for, each with its path from there.
    fn searched(&self, base: &Path, asked: &str, cancel: &rt::Cancel, deadline: Instant, keep: impl Fn(&str) -> bool) -> Result<Vec<PathBuf>, String> {
        let mut files = Vec::new();
        self.walk_files(base, asked, &mut files, cancel, deadline)?;
        let mut kept = Vec::new();
        for file in files {
            Self::check_search_budget(cancel, deadline)?;
            let rel = Self::rel_to(base, &file);
            // the base is a file itself: it was asked for by name
            if rel.is_empty() || keep(&rel) { kept.push(file); }
        }
        Ok(kept)
    }

    fn newest_first(files: Vec<PathBuf>) -> Vec<PathBuf> {
        let mut dated: Vec<_> = files.into_iter().map(|f| (fs::metadata(&f).and_then(|m| m.modified()).ok(), f)).collect();
        dated.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.cmp(&b.1)));
        dated.into_iter().map(|(_, f)| f).collect()
    }

    fn glob(&self, a: &WorkspaceGlobArgs, cancel: &rt::Cancel, budget: Duration) -> Result<WorkspaceGlobResult, String> {
        let deadline = Instant::now() + budget;
        Self::check_search_budget(cancel, deadline)?;
        let filter = FileFilter::new(std::slice::from_ref(&a.pattern))?;
        let base_arg = a.path.as_deref().unwrap_or(".");
        let base = self.resolve(base_arg)?;
        let metadata = fs::metadata(&base).map_err(|e| missing_or(base_arg, &e, "search"))?;
        if !metadata.is_dir() { return Err(format!("Path is not a directory: {}", base_arg)); }
        let found = Self::newest_first(self.searched(&base, &a.pattern, cancel, deadline, |rel| filter.takes(rel))?);
        let limit = a.limit as usize;
        Ok(WorkspaceGlobResult { files: found.iter().take(limit).map(|f| self.rel_string(f)).collect(), more: found.len() > limit, unfinished: false })
    }

    fn grep(&self, a: &WorkspaceGrepArgs, cancel: &rt::Cancel, budget: Duration) -> Result<WorkspaceGrepResult, String> {
        let deadline = Instant::now() + budget;
        Self::check_search_budget(cancel, deadline)?;
        if a.multiline || a.only_matching {
            return Err("This workspace runs in leash-bridge workspace, whose Grep has neither `multiline` nor `-o`. Search line by line, or use a command through Bash.".into());
        }
        let re = regex::Regex::new(&a.pattern, a.ignore_case).map_err(|e| format!("invalid regex '{}': {}", a.pattern, e))?;
        let base_arg = a.path.as_deref().unwrap_or(".");
        let base = self.resolve(base_arg)?;
        let metadata = fs::metadata(&base).map_err(|e| missing_or(base_arg, &e, "search"))?;
        if !metadata.is_dir() && !metadata.is_file() { return Err(format!("not a regular file or directory: {}", base_arg)); }
        let filter = FileFilter::new(&a.globs)?;
        let content = a.mode == WorkspaceGrepMode::Content;
        let mut files = self.searched(&base, &a.globs.join(" "), cancel, deadline, |rel| filter.takes(rel))?;
        if a.mode == WorkspaceGrepMode::Files { files = Self::newest_first(files); } else { files.sort(); }
        let mut out = WorkspaceGrepResult { lines: vec![], files: vec![], more: false, too_large: 0, unfinished: false };
        let mut page = Page { skip: a.skip, left: if a.limit == 0 { u64::MAX } else { a.limit }, bytes_left: a.max_bytes as usize };
        for file in files {
            Self::check_search_budget(cancel, deadline)?;
            let Ok(meta) = fs::metadata(&file) else { continue };
            if meta.len() > MAX_FILE_BYTES as u64 { out.too_large += 1; continue; }
            let Ok(mut f) = fs::File::open(&file) else { continue };
            // binary check on the first 8192 bytes, then stream the file line by line
            let mut prefix = Vec::with_capacity(8192);
            let mut buf = [0u8; 8192];
            while prefix.len() < 8192 {
                let want = 8192 - prefix.len();
                let Ok(n) = f.read(&mut buf[..want]) else { break };
                if n == 0 { break; }
                prefix.extend_from_slice(&buf[..n]);
            }
            if prefix.contains(&0) { continue; }
            let mut reader = BufReader::with_capacity(8192, std::io::Cursor::new(prefix).chain(f));
            let mut total_read: u64 = 0;
            let mut line: Vec<u8> = Vec::new();
            let name = self.rel_string(&file);
            let mut index = 0u64;
            let mut count = 0u64;
            // lines that may turn out to stand before a match, and how many after the last match are still to show
            let mut before: VecDeque<(u64, String)> = VecDeque::new();
            let mut after = 0u64;
            // Err: the file grew past the limit or cannot be read further; stop this file, keep going with the next
            while let Ok(Some(cut)) = Self::read_line_bounded(&mut reader, &mut line, MAX_GREP_LINE_BYTES, &mut total_read, MAX_FILE_BYTES as u64) {
                Self::check_search_budget(cancel, deadline)?;
                index += 1;
                let text = String::from_utf8_lossy(&line);
                let matched = re.is_match_checked(&text, || Self::check_search_budget(cancel, deadline))?;
                if matched { count += 1; }
                if matched && a.mode == WorkspaceGrepMode::Files { break; }
                if !content { continue; }
                if !matched && after == 0 {
                    if a.before > 0 {
                        if before.len() as u64 >= a.before { before.pop_front(); }
                        before.push_back((index, shown_line(&text, cut)));
                    }
                    continue;
                }
                let mut show = |line: u64, text: String, matched: bool| {
                    let fits = page.take(name.len() + text.len() + 8);
                    if fits == Fit::Yes { out.lines.push(WorkspaceGrepLine { file: name.clone(), line, text, matched }); }
                    fits != Fit::Full
                };
                let room = before.drain(..).all(|(n, t)| show(n, t, false)) && show(index, shown_line(&text, cut), matched);
                if !room { out.more = true; return Ok(out); }
                after = if matched { a.after } else { after - 1 };
            }
            if content || count == 0 { continue; }
            match page.take(name.len() + 8) {
                Fit::Yes => out.files.push(WorkspaceGrepFile { file: name, count }),
                Fit::Skipped => {}
                Fit::Full => { out.more = true; return Ok(out); }
            }
        }
        Ok(out)
    }

    fn bash(&self, a: &WorkspaceBashArgs, cancel: &rt::Cancel) -> Result<WorkspaceBashResult, String> {
        if cancel.is_cancelled() { return Err("cancelled".into()); }
        let run = run_shell(&a.command, &self.root, a.timeout_ms, a.max_bytes as usize, cancel)?;
        if run.cancelled { return Err("cancelled".into()); }
        let mut result = run.output.into_result(run.exit_code, run.timed_out);
        for note in &run.notes { result.output.push_str(&format!("\n[{}]", note)); }
        Ok(result)
    }
}

/// `/d/work` and `/cygdrive/d/work`, as Git Bash writes a Windows path: `d:/work`.
fn native_drive(input: &str) -> Option<String> {
    let rest = input.strip_prefix("/cygdrive/").or_else(|| input.strip_prefix('/'))?;
    let mut chars = rest.chars();
    let drive = chars.next().filter(|c| c.is_ascii_alphabetic())?;
    let tail = chars.as_str();
    (tail.is_empty() || tail.starts_with('/')).then(|| format!("{}:{}", drive, if tail.is_empty() { "/" } else { tail }))
}

fn missing_or(input: &str, e: &std::io::Error, verb: &str) -> String {
    if e.kind() == std::io::ErrorKind::NotFound { format!("File does not exist: {}", input) } else { format!("cannot {} {}: {}", verb, input, e) }
}

fn shown_line(text: &str, cut: bool) -> String {
    let mut out: String = text.chars().take(MAX_SHOWN_LINE_CHARS).collect();
    if cut || out.len() < text.len() { out.push_str(" …[line truncated]"); }
    out
}

/// Which files a search takes: one of the patterns must fit, and none of those with a `!` before them. A pattern without
/// a `/` is about the name alone, as ripgrep has it.
struct FileFilter { take: Vec<(bool, glob::CompiledGlob)>, leave: Vec<(bool, glob::CompiledGlob)> }

impl FileFilter {
    fn new(globs: &[String]) -> Result<FileFilter, String> {
        let mut f = FileFilter { take: vec![], leave: vec![] };
        for g in globs {
            let g = g.replace('\\', "/");
            let (list, pattern) = match g.strip_prefix('!') { Some(p) => (&mut f.leave, p), None => (&mut f.take, g.as_str()) };
            let pattern = pattern.strip_prefix("./").or_else(|| pattern.strip_prefix('/')).unwrap_or(pattern);
            let compiled = glob::CompiledGlob::new(pattern).map_err(|e| format!("invalid glob '{}': {}", pattern, e))?;
            list.push((pattern.contains('/'), compiled));
        }
        Ok(f)
    }

    fn takes(&self, rel: &str) -> bool {
        let name = rel.rsplit('/').next().unwrap_or(rel);
        let fits = |list: &[(bool, glob::CompiledGlob)]| list.iter().any(|(whole, g)| g.matches(if *whole { rel } else { name }));
        (self.take.is_empty() || fits(&self.take)) && !fits(&self.leave)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Fit { Yes, Skipped, Full }

/// The part of a Grep's entries that is asked for and fits.
struct Page { skip: u64, left: u64, bytes_left: usize }

impl Page {
    fn take(&mut self, bytes: usize) -> Fit {
        if self.skip > 0 { self.skip -= 1; return Fit::Skipped; }
        if self.left == 0 || bytes > self.bytes_left { return Fit::Full; }
        self.left -= 1;
        self.bytes_left -= bytes;
        Fit::Yes
    }
}

struct ShellRun { output: Captured, exit_code: Option<i32>, timed_out: bool, cancelled: bool, notes: Vec<String> }

/// How long to wait for a timed-out shell to exit after the kill request (never an unbounded wait).
const REAP_AFTER_KILL_MS: u64 = 2_000;
/// How long the external kill tool (`taskkill`) may take before it is abandoned.
#[cfg(windows)]
const KILL_TOOL_TIMEOUT_MS: u64 = 1_500;

/// The start and the end of what a command wrote, at most `cap` bytes in all.
#[derive(Clone)]
struct Captured { cap: usize, head: Vec<u8>, tail: VecDeque<u8>, total: u64 }

impl Captured {
    fn new(cap: usize) -> Captured { Captured { cap, head: Vec::new(), tail: VecDeque::new(), total: 0 } }

    fn add(&mut self, mut bytes: &[u8]) {
        self.total += bytes.len() as u64;
        let first = self.cap / 2;
        if self.head.len() < first {
            let take = (first - self.head.len()).min(bytes.len());
            self.head.extend_from_slice(&bytes[..take]);
            bytes = &bytes[take..];
        }
        self.tail.extend(bytes);
        let over = self.tail.len().saturating_sub(self.cap - first);
        self.tail.drain(..over);
    }

    fn into_result(self, exit_code: Option<i32>, timed_out: bool) -> WorkspaceBashResult {
        let kept = (self.head.len() + self.tail.len()) as u64;
        let (mut head, mut tail) = (self.head, Vec::from(self.tail));
        if kept == self.total {
            head.append(&mut tail);
            return WorkspaceBashResult { output: String::from_utf8_lossy(&head).into_owned(), tail: None, left_out: 0, exit_code, timed_out };
        }
        // a character cut in two at either end of the gap is left out whole
        let whole = match std::str::from_utf8(&head) { Err(e) if e.error_len().is_none() => e.valid_up_to(), _ => head.len() };
        head.truncate(whole);
        let torn = tail.iter().take(3).take_while(|b| **b & 0xC0 == 0x80).count();
        tail.drain(..torn);
        WorkspaceBashResult {
            left_out: self.total - (head.len() + tail.len()) as u64,
            output: String::from_utf8_lossy(&head).into_owned(),
            tail: Some(String::from_utf8_lossy(&tail).into_owned()),
            exit_code,
            timed_out,
        }
    }
}

/// Reads `reader` on its own thread to its end, keeping at most `cap` bytes (so the child never blocks on a full pipe).
/// The buffer is shared so a still-running reader can be read without joining it forever.
fn read_captured<R: Read + Send + 'static>(mut reader: R, cap: usize) -> (Arc<Mutex<Captured>>, std::thread::JoinHandle<()>) {
    let shared = Arc::new(Mutex::new(Captured::new(cap)));
    let out = shared.clone();
    let handle = std::thread::spawn(move || {
        let mut buf = [0u8; 8192];
        loop {
            match reader.read(&mut buf) {
                Ok(0) => break,
                Ok(n) => lock(&out).add(&buf[..n]),
                Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
                Err(_) => break,
            }
        }
    });
    (shared, handle)
}

/// Waits up to `grace_ms` for the reader thread to finish, then takes what it has. A background process the shell
/// left behind can keep the pipe open after the shell exits; the thread is then detached instead of hanging the whole call.
fn finish_reader(shared: &Arc<Mutex<Captured>>, handle: std::thread::JoinHandle<()>, grace_ms: u64) -> Captured {
    let start = Instant::now();
    while !handle.is_finished() && start.elapsed() < Duration::from_millis(grace_ms) { rt::sleep_ms(5); }
    if handle.is_finished() { let _ = handle.join(); }
    lock(shared).clone()
}

#[cfg(windows)]
fn kill_process_tree(child: &mut Child) -> Vec<String> {
    use std::os::windows::process::CommandExt;
    let mut notes = Vec::new();
    match child.try_wait() {
        Ok(Some(_)) => return notes,
        Ok(None) => {}
        Err(e) => notes.push(format!("could not check whether the shell already exited: {}", e)),
    }
    let pid = child.id().to_string();
    let mut cmd = Command::new("taskkill");
    cmd.args(["/PID", &pid, "/T", "/F"]).creation_flags(0x0800_0000);
    run_kill_tool(&mut cmd, &format!("taskkill for pid {}", pid), &mut notes);
    match child.try_wait() {
        Ok(Some(_)) => {}
        Ok(None) => if let Err(e) = child.kill() { notes.push(format!("could not kill the shell process directly: {}", e)); },
        Err(e) => notes.push(format!("could not check the shell process after taskkill: {}", e)),
    }
    notes
}

#[cfg(not(windows))]
fn kill_process_tree(child: &mut Child) -> Vec<String> {
    // The shell runs in its own process group (see run_shell), so signaling the
    // process group stops the shell and any children it spawned while waiting on pipes.
    let mut notes = Vec::new();
    match child.try_wait() {
        Ok(Some(_)) => return notes,
        Ok(None) => {}
        Err(e) => notes.push(format!("could not check whether the shell already exited: {}", e)),
    }
    let pid = child.id();
    if !crate::platform::signal(pid, crate::platform::SIGKILL, true) {
        notes.push(format!("could not signal process group -{}", pid));
    }
    match child.try_wait() {
        Ok(Some(_)) => {}
        Ok(None) => if let Err(e) = child.kill() { notes.push(format!("could not kill the shell process directly: {}", e)); },
        Err(e) => notes.push(format!("could not check the shell process after kill: {}", e)),
    }
    notes
}

/// Waits up to `timeout_ms` for `child` to exit: Ok(Some(status)) exited, Ok(None) still running, Err(io error).
fn wait_exit_bounded(child: &mut Child, timeout_ms: u64) -> std::io::Result<Option<std::process::ExitStatus>> {
    let deadline = Instant::now() + Duration::from_millis(timeout_ms);
    loop {
        if let Some(status) = child.try_wait()? { return Ok(Some(status)); }
        if Instant::now() >= deadline { return Ok(None); }
        rt::sleep_ms(10);
    }
}

/// Runs the external kill tool with a bounded wait and reports every way it failed.
#[cfg(windows)]
fn run_kill_tool(cmd: &mut Command, what: &str, notes: &mut Vec<String>) {
    cmd.stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null());
    match cmd.spawn() {
        Ok(mut tool) => match wait_exit_bounded(&mut tool, KILL_TOOL_TIMEOUT_MS) {
            Ok(Some(status)) => {
                if !status.success() { notes.push(format!("{} exited with {}", what, status.code().map(|c| c.to_string()).unwrap_or_else(|| "no exit code".into()))); }
            }
            Ok(None) => {
                notes.push(format!("{} did not finish within {} ms", what, KILL_TOOL_TIMEOUT_MS));
                if let Err(e) = tool.kill() { notes.push(format!("could not stop {}: {}", what, e)); }
                if let Err(e) = tool.try_wait() { notes.push(format!("could not reap {}: {}", what, e)); }
            }
            Err(e) => notes.push(format!("could not wait for {}: {}", what, e)),
        },
        Err(e) => notes.push(format!("could not start {}: {}", what, e)),
    }
}

fn is_workspace_env_key_mode(key: &std::ffi::OsStr, case_insensitive: bool) -> bool {
    let lossy = key.to_string_lossy();
    let bytes = lossy.as_bytes();
    const PREFIX: &[u8] = b"LEASH_WORKSPACE";
    if case_insensitive {
        bytes.get(..PREFIX.len()).is_some_and(|p| p.eq_ignore_ascii_case(PREFIX))
    } else {
        bytes.starts_with(PREFIX)
    }
}

fn is_workspace_env_key(key: &std::ffi::OsStr) -> bool {
    is_workspace_env_key_mode(key, cfg!(windows))
}

fn run_shell(command: &str, cwd: &Path, timeout_ms: u64, max_bytes: usize, cancel: &rt::Cancel) -> Result<ShellRun, String> {
    run_shell_with_extra_env(command, cwd, timeout_ms, max_bytes, cancel, &[])
}

fn run_shell_with_extra_env(
    command: &str,
    cwd: &Path,
    timeout_ms: u64,
    max_bytes: usize,
    cancel: &rt::Cancel,
    extra_env: &[(&std::ffi::OsStr, &std::ffi::OsStr)],
) -> Result<ShellRun, String> {
    let (reader, mut child, _script) = spawn_shell(command, cwd, extra_env)?;
    let (shared, thread) = read_captured(reader, max_bytes);
    let end = wait_for_end(&mut child, timeout_ms, cancel, 10)?;
    Ok(ShellRun { output: finish_reader(&shared, thread, 1000), exit_code: end.exit_code(), timed_out: end.timed_out, cancelled: end.cancelled, notes: end.notes })
}

/// How a command ended. `notes` say what went wrong while it was stopped.
struct End { status: Option<std::process::ExitStatus>, timed_out: bool, cancelled: bool, notes: Vec<String> }

impl End {
    /// None for a command that was stopped.
    fn exit_code(&self) -> Option<i32> { if self.timed_out || self.cancelled { None } else { self.status.and_then(|s| s.code()) } }
}

/// Waits for `child`, looking every `every_ms`, and stops it with all it started at its time limit or on `cancel`.
fn wait_for_end(child: &mut Child, timeout_ms: u64, cancel: &rt::Cancel, every_ms: u64) -> Result<End, String> {
    let start = Instant::now();
    let mut timed_out = false;
    let mut cancelled = false;
    let mut notes: Vec<String> = Vec::new();
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break Some(status),
            Ok(None) => {
                let hit_cancel = cancel.is_cancelled();
                let hit_timeout = !hit_cancel && start.elapsed() >= Duration::from_millis(timeout_ms);
                if hit_cancel || hit_timeout {
                    if hit_cancel { cancelled = true; } else { timed_out = true; }
                    notes.extend(kill_process_tree(child));
                    match wait_exit_bounded(child, REAP_AFTER_KILL_MS) {
                        Ok(Some(status)) => break Some(status),
                        Ok(None) => {
                            notes.push(format!("the shell process did not exit within {} ms after the kill request", REAP_AFTER_KILL_MS));
                            break None;
                        }
                        Err(e) => {
                            notes.push(format!("could not check the shell process after the kill request: {}", e));
                            break None;
                        }
                    }
                }
                rt::sleep_ms(every_ms);
            }
            Err(e) => {
                notes.extend(kill_process_tree(child));
                match wait_exit_bounded(child, REAP_AFTER_KILL_MS) {
                    Ok(Some(_)) => {}
                    Ok(None) => notes.push(format!("the shell process did not exit within {} ms after the kill request", REAP_AFTER_KILL_MS)),
                    Err(we) => notes.push(format!("could not check the shell process after the kill request: {}", we)),
                }
                return Err(format!("failed to wait for command: {}{}", e, if notes.is_empty() { String::new() } else { format!(" ({})", notes.join("; ")) }));
            }
        }
    };
    Ok(End { status, timed_out, cancelled, notes })
}

/// Starts `command` in the workspace's shell. Its stdout and stderr come out of one pipe, in the order they are written.
/// The script, where there is one, has to stay until the command is over.
fn spawn_shell(command: &str, cwd: &Path, extra_env: &[(&std::ffi::OsStr, &std::ffi::OsStr)]) -> Result<(std::io::PipeReader, Child, Option<shell::Script>), String> {
    #[cfg(windows)]
    let (mut cmd, script) = {
        use std::os::windows::process::CommandExt;
        let mut c = Command::new("cmd");
        let (command, script) = shell::cmd_command(command, &Path::new(&crate::platform::home_dir()).join(".leash").join("scripts"))?;
        // raw: `arg` would escape the quotes in it, as cmd does not read them
        c.args(shell::CMD_ARGS).raw_arg(shell::CMD_LINE).env(shell::CMD_VARIABLE, command).creation_flags(0x0800_0000);
        (c, script)
    };
    #[cfg(not(windows))]
    let (mut cmd, script) = {
        use std::os::unix::process::CommandExt;
        let mut c = Command::new("sh");
        c.arg("-c").arg(command);
        c.process_group(0);
        (c, None)
    };
    // Strip LEASH_WORKSPACE* (e.g. LEASH_WORKSPACE_TOKEN) using vars_os + env_remove so non-UTF-8 vars are never
    // touched (no panic) and a shell command does not inherit the server's workspace env vars (case-insensitive on Windows).
    for (k, _) in std::env::vars_os() {
        if is_workspace_env_key(&k) {
            cmd.env_remove(&k);
        }
    }
    for (k, v) in extra_env {
        if is_workspace_env_key(k) {
            cmd.env_remove(k);
        } else {
            cmd.env(k, v);
        }
    }
    let (reader, writer) = std::io::pipe().map_err(|e| format!("failed to capture the output: {}", e))?;
    let second = writer.try_clone().map_err(|e| format!("failed to capture the output: {}", e))?;
    cmd.current_dir(cwd).stdin(Stdio::null()).stdout(writer).stderr(second);
    let child = cmd.spawn().map_err(|e| format!("failed to start shell: {}", e))?;
    // `cmd` holds the pipe's writing ends: they close with it here, so the reading ends when the command's do
    Ok((reader, child, script))
}

// ---------------------------------------------------------------- CLI

const CLI_USAGE: &str = "usage: leash-bridge workspace --root <dir> [--bind 127.0.0.1:0] [--token <token>]\n       leash-bridge workspace --root <dir> --connect <ws://host:port/workspace-tunnel> [--id <peer-id>] [--token <token>]";

struct CliOptions { root: String, bind: String, token: Option<String>, connect: Option<String>, id: String }

enum CliParse { Help, Run(CliOptions) }

fn parse_cli_args(args: &[String]) -> Result<CliParse, String> {
    let mut root: Option<String> = None;
    let mut bind = "127.0.0.1:0".to_string();
    let mut bind_given = false;
    let mut token: Option<String> = None;
    let mut connect: Option<String> = None;
    let mut id = "workspace".to_string();
    let mut id_given = false;
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "-h" | "--help" => return Ok(CliParse::Help),
            "--root" => {
                i += 1;
                let value = args.get(i).ok_or_else(|| "missing value for --root".to_string())?;
                if value.is_empty() { return Err("--root must not be empty".into()); }
                root = Some(value.clone());
            }
            "--bind" => {
                i += 1;
                let value = args.get(i).ok_or_else(|| "missing value for --bind".to_string())?;
                if value.is_empty() { return Err("--bind must not be empty".into()); }
                bind = value.clone();
                bind_given = true;
            }
            "--token" => {
                i += 1;
                let value = args.get(i).ok_or_else(|| "missing value for --token".to_string())?;
                if value.is_empty() { return Err("--token must not be empty".into()); }
                if !tunnel::valid_token(value) { return Err("--token must not contain control characters or newlines".into()); }
                token = Some(value.clone());
            }
            "--connect" => {
                i += 1;
                let value = args.get(i).ok_or_else(|| "missing value for --connect".to_string())?;
                if value.is_empty() { return Err("--connect must not be empty".into()); }
                if !value.starts_with("ws://") { return Err("--connect must be a ws:// URL (this bridge has no TLS; run it over Tailscale/LAN)".into()); }
                connect = Some(value.clone());
            }
            "--id" => {
                i += 1;
                let value = args.get(i).ok_or_else(|| "missing value for --id".to_string())?;
                if !tunnel::valid_peer_id(value) { return Err("--id must be 1-64 letters, digits, '.', '_' or '-'".into()); }
                id = value.clone();
                id_given = true;
            }
            other => return Err(format!("unknown workspace option: {}", other)),
        }
        i += 1;
    }
    let root = root.ok_or_else(|| "missing required --root <dir>".to_string())?;
    if connect.is_some() && bind_given { return Err("--bind cannot be combined with --connect (tunnel mode opens no inbound listener)".into()); }
    if connect.is_none() && id_given { return Err("--id is only used with --connect".into()); }
    Ok(CliParse::Run(CliOptions { root, bind, token, connect, id }))
}

/// `leash-bridge workspace --root <dir> [--bind 127.0.0.1:0] [--token <token>]` or, with `--connect`,
/// `leash-bridge workspace --root <dir> --connect <ws://host:port/workspace-tunnel> [--id <peer-id>] [--token <token>]`
/// When `--token` is omitted, `LEASH_WORKSPACE_TOKEN` is used if set (avoiding putting the secret in process argv).
pub fn cli_main(args: &[String]) -> i32 {
    let options = match parse_cli_args(args) {
        Ok(CliParse::Help) => { crate::cli::out(CLI_USAGE); return 0; }
        Ok(CliParse::Run(o)) => o,
        Err(e) => { crate::cli::err(format!("{}: {}", CLI_USAGE, e)); return 2; }
    };
    let env_token = if options.token.is_none() {
        std::env::var("LEASH_WORKSPACE_TOKEN").ok().map(|s| s.trim().to_string()).filter(|s| !s.is_empty())
    } else {
        None
    };
    if let Some(t) = &env_token {
        if !tunnel::valid_token(t) {
            crate::cli::err("workspace: LEASH_WORKSPACE_TOKEN must not contain control characters or newlines");
            return 2;
        }
    }
    let token_source = if options.token.is_some() {
        Some("--token")
    } else if env_token.is_some() {
        Some("LEASH_WORKSPACE_TOKEN")
    } else {
        None
    };
    let supplied_token = options.token.or(env_token);
    if let Some(connect) = &options.connect {
        let token = supplied_token.unwrap_or_else(|| crypto::random_b64url(32));
        let log: crate::hub::LogFn = Arc::new(|m: String| crate::cli::out(m));
        let client = match tunnel::TunnelClient::start(&options.root, connect, token.clone(), options.id.clone(), log) {
            Ok(c) => c,
            Err(e) => { crate::cli::err(format!("workspace: {}", e)); return 1; }
        };
        crate::cli::out(format!("workspace root: {}", client.root().display()));
        crate::cli::out(format!("connecting to {} as \"{}\" (reverse tunnel; no inbound listener)", connect, options.id));
        // a generated token is shown once so it can be configured on the bridge; a supplied one is never echoed
        match token_source {
            None => crate::cli::out(format!("token: {}", token)),
            Some(src) => crate::cli::out(format!("token: (from {}; not printed)", src)),
        }
        crate::cli::wait_until_stopped();
        client.stop_commands();
        return 0;
    }
    let server = match WorkspaceServer::start(&options.root, &options.bind, supplied_token) {
        Ok(s) => s,
        Err(e) => { crate::cli::err(format!("workspace: {}", e)); return 1; }
    };
    crate::cli::out(format!("workspace root: {}", server.root().display()));
    crate::cli::out(format!("listening on {}", server.url()));
    // a generated token is shown once so it can be configured on the other machine; a supplied one is never echoed
    // (this output may go to a log file)
    match token_source {
        None => crate::cli::out(format!("token: {}", server.token())),
        Some(src) => crate::cli::out(format!("token: (from {}; not printed)", src)),
    }
    crate::cli::wait_until_stopped();
    server.stop_commands();
    0
}
