//! Remote workspace MCP server (Phase 1): a standalone Streamable HTTP MCP
//! endpoint exposing six path-confined workspace tools (`Read`, `Write`,
//! `Edit`, `Glob`, `Grep`, `Bash`) for one `--root` directory.
//!
//! The listener and JSON-RPC framing reuse the bridge's small std-only stack
//! (`ws::read_request`, `json::Value`, `rt::spawn`, `crypto`), so this module
//! adds no dependency to `Cargo.toml`.

use crate::crypto;
use crate::json::Value;
use crate::rt;
use std::collections::HashMap;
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
pub mod client;
mod glob;
pub mod peer;
mod regex;
pub mod settings;
pub mod ext;
pub mod tunnel;
#[cfg(test)]
mod tests;

pub use client::RemoteWorkspaceClient;
pub use ext::WorkspaceExtension;
pub use peer::{LocalMcpExtension, PeerCallError, WorkspacePeers, LOCAL_MCP_SERVER};
pub use server::WorkspaceServer;
pub use settings::{agent_enabled, workspace_setting, TunnelConfig, WorkspaceConfig, WorkspaceSetting};

/// Locks a mutex without ever panicking on poisoning (our critical sections hold no panicking code).
pub(super) fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// The MCP server name agents and the bridge's configuration use for the remote workspace.
/// Must not be `"workspace"` — Claude Code >= 2.1.128 reserves `"workspace"` and silently skips it (T1).
pub const WORKSPACE_SERVER: &str = "leash_workspace";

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
            rt::spawn("workspace-mcp", move || {
                for stream in listener.incoming() {
                    if closed_thread.load(Ordering::SeqCst) { break; }
                    let Ok(stream) = stream else { continue };
                    let ws = ws.clone();
                    let token = token_arc.clone();
                    rt::spawn("workspace-http", move || serve_connection(&ws, &token, stream));
                }
            });
            Ok(WorkspaceServer { addr, url, token, root, closed })
        }

        pub fn addr(&self) -> std::net::SocketAddr { self.addr }
        pub fn url(&self) -> &str { &self.url }
        pub fn token(&self) -> &str { &self.token }
        pub fn root(&self) -> &Path { &self.root }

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

    fn mcp_text(text: &str, is_error: bool) -> Value {
        obj! { "content" => arr![obj! { "type" => "text", "text" => text }], "isError" => is_error }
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
            "tools/list" => obj! { "tools" => tool_definitions() },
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
                match ws.invoke_with_cancel(name, &args, &cancel) {
                    Some(Ok(text)) => mcp_text(&text, false),
                    Some(Err(text)) => mcp_text(&text, true),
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

const MAX_READ_BYTES: usize = 128 * 1024;
/// Largest file Read and Edit will load whole (Grep skips larger files and says so); keeps one
/// oversized log from exhausting the bridge's memory.
const MAX_FILE_BYTES: usize = 16 * 1024 * 1024;
const MAX_GREP_BYTES: usize = 128 * 1024;
/// Longest line Grep keeps for matching (the rest of a longer line is drained, not buffered).
const MAX_GREP_LINE_BYTES: usize = 64 * 1024;
const MAX_GLOB_BYTES: usize = 128 * 1024;
const MAX_BASH_BYTES: usize = 128 * 1024;
const DEFAULT_READ_LIMIT: usize = 500;
const MAX_READ_LIMIT: usize = 2000;
const DEFAULT_GLOB_LIMIT: usize = 500;
const DEFAULT_GREP_LIMIT: usize = 200;
const MAX_RESULT_LIMIT: usize = 2000;
const DEFAULT_BASH_TIMEOUT_MS: u64 = 30_000;
const MIN_BASH_TIMEOUT_MS: u64 = 100;
const MAX_BASH_TIMEOUT_MS: u64 = 300_000;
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
}

impl Workspace {
    fn new(root: impl AsRef<Path>) -> Result<Workspace, String> {
        let canonical = fs::canonicalize(root.as_ref()).map_err(|e| format!("cannot open workspace root {}: {}", root.as_ref().display(), e))?;
        let metadata = fs::metadata(&canonical).map_err(|e| format!("cannot stat workspace root {}: {}", canonical.display(), e))?;
        if !metadata.is_dir() { return Err(format!("workspace root is not a directory: {}", canonical.display())); }
        Ok(Workspace { root: canonical, locks: Arc::new(PathLocks::default()), inflight: Arc::new(Mutex::new(HashMap::new())) })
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

    fn instructions(&self) -> String {
        format!(
            "Controls the remote workspace directory {} on the machine running leash-bridge. Use these workspace MCP tools (Read, Write, Edit, Glob, Grep, Bash) for files and shell commands there; paths are relative to that root. Bash runs as the bridge user's OS account with the workspace root as its working directory unless cwd is given.",
            self.root.display()
        )
    }

    fn has_tool(name: &str) -> bool {
        matches!(name, "Read" | "Write" | "Edit" | "Glob" | "Grep" | "Bash")
    }

    #[cfg(test)]
    fn invoke(&self, name: &str, args: &Value) -> Option<Result<String, String>> {
        self.invoke_with_cancel(name, args, &rt::Cancel::new())
    }

    fn invoke_with_cancel(&self, name: &str, args: &Value, cancel: &rt::Cancel) -> Option<Result<String, String>> {
        Some(match name {
            "Read" => self.read(args),
            "Write" => self.write(args),
            "Edit" => self.edit(args),
            "Glob" => self.glob(args, cancel, Duration::from_millis(SEARCH_DEADLINE_MS)),
            "Grep" => self.grep(args, cancel, Duration::from_millis(SEARCH_DEADLINE_MS)),
            "Bash" => self.bash(args, cancel),
            _ => return None,
        })
    }

    // ---------- path confinement ----------

    fn normalize_relative(input: &str) -> Result<PathBuf, String> {
        if input.is_empty() { return Err("path must not be empty".into()); }
        if input.contains('\0') { return Err("path must not contain a NUL byte".into()); }
        let path = Path::new(input);
        if path.is_absolute() { return Err(format!("path must be relative to the workspace root: {}", input)); }
        let mut out = PathBuf::new();
        for component in path.components() {
            match component {
                Component::CurDir => {}
                Component::Normal(part) => out.push(part),
                Component::ParentDir => {
                    if !out.pop() { return Err(format!("path escapes workspace root: {}", input)); }
                }
                Component::RootDir | Component::Prefix(_) => {
                    return Err(format!("path must be relative to the workspace root: {}", input));
                }
            }
        }
        Ok(out)
    }

    /// Resolves a workspace-relative path, canonicalizing the nearest existing
    /// ancestor and rejecting `..`, absolute paths, and symlink escapes.
    fn resolve(&self, input: &str) -> Result<PathBuf, String> {
        let rel = Self::normalize_relative(input)?;
        let candidate = self.root.join(rel);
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

    fn is_skipped_dir(name: &OsStr) -> bool {
        name.to_str().is_some_and(|s| s.eq_ignore_ascii_case(".git") || s.eq_ignore_ascii_case("target") || s.eq_ignore_ascii_case("node_modules"))
    }

    fn check_search_budget(cancel: &rt::Cancel, deadline: Instant) -> Result<(), String> {
        if cancel.is_cancelled() { return Err("cancelled: true".into()); }
        if Instant::now() >= deadline { return Err("search timed out".into()); }
        Ok(())
    }

    fn walk_files(&self, base: &Path, out: &mut Vec<PathBuf>, cancel: &rt::Cancel, deadline: Instant) -> Result<(), String> {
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
                    if Self::is_skipped_dir(&entry.file_name()) { continue; }
                    stack.push(path);
                } else if file_type.is_file() {
                    out.push(path);
                }
            }
        }
        Ok(())
    }

    // ---------- argument helpers ----------

    fn string_arg<'a>(args: &'a Value, key: &str) -> Result<&'a str, String> {
        args.get(key).as_str().ok_or_else(|| format!("missing or invalid string argument '{}'", key))
    }

    fn non_empty_arg<'a>(args: &'a Value, key: &str) -> Result<&'a str, String> {
        let s = Self::string_arg(args, key)?;
        if s.is_empty() { return Err(format!("argument '{}' must not be empty", key)); }
        Ok(s)
    }

    fn optional_path<'a>(args: &'a Value, key: &str) -> Result<&'a str, String> {
        match args.get(key) {
            Value::Null => Ok("."),
            Value::String(s) if !s.is_empty() => Ok(s),
            Value::String(_) => Err(format!("argument '{}' must not be empty", key)),
            _ => Err(format!("argument '{}' must be a string", key)),
        }
    }

    fn int_arg(args: &Value, key: &str, default: u64, min: u64, max: u64) -> Result<u64, String> {
        let value = args.get(key);
        if value.is_null() { return Ok(default); }
        let n = value.as_f64().ok_or_else(|| format!("argument '{}' must be a number", key))?;
        if !n.is_finite() || n.fract() != 0.0 || n < min as f64 || n > max as f64 {
            return Err(format!("argument '{}' must be an integer between {} and {}", key, min, max));
        }
        Ok(n as u64)
    }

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

    fn read(&self, args: &Value) -> Result<String, String> {
        let input = Self::non_empty_arg(args, "path")?;
        let target = self.resolve(input)?;
        let metadata = fs::metadata(&target).map_err(|e| format!("cannot read {}: {}", input, e))?;
        if metadata.is_dir() { return Err(format!("Cannot read directory as file: {}", input)); }
        if !metadata.is_file() { return Err(format!("Cannot read {}: not a regular file", input)); }
        if metadata.len() > MAX_FILE_BYTES as u64 {
            return Err(format!("File is too large to read ({} bytes; limit {} bytes)", metadata.len(), MAX_FILE_BYTES));
        }
        let offset = Self::int_arg(args, "offset", 1, 1, 100_000_000)? as usize;
        let limit = Self::int_arg(args, "limit", DEFAULT_READ_LIMIT as u64, 1, MAX_READ_LIMIT as u64)? as usize;
        let mut file = fs::File::open(&target).map_err(|e| format!("cannot read {}: {}", input, e))?;
        // binary check on the first 8192 bytes, then stream the rest line by line (never loading the whole file)
        let mut prefix = Vec::with_capacity(8192);
        let mut chunk = [0u8; 8192];
        while prefix.len() < 8192 {
            let want = 8192 - prefix.len();
            let n = file.read(&mut chunk[..want]).map_err(|e| format!("cannot read {}: {}", input, e))?;
            if n == 0 { break; }
            prefix.extend_from_slice(&chunk[..n]);
        }
        if prefix.iter().any(|&b| b == 0) { return Err(format!("Refusing to read binary file: {}", input)); }
        let mut reader = BufReader::with_capacity(8192, std::io::Cursor::new(prefix).chain(file));
        let mut total_bytes: u64 = 0;
        let mut line_no: usize = 0;
        let mut out = String::new();
        let mut shown = 0usize;
        let mut more_lines = false;
        let mut stopped_at: Option<usize> = None;
        let mut line: Vec<u8> = Vec::new();
        loop {
            let got = Self::read_line_bounded(&mut reader, &mut line, MAX_READ_BYTES, &mut total_bytes, MAX_FILE_BYTES as u64)
                .map_err(|e| format!("cannot read {}: {}", input, e))?;
            let Some(line_truncated) = got else { break; };
            line_no += 1;
            if line_no < offset { continue; }
            // Check truncation before UTF-8 decoding: a multi-byte UTF-8 character cut at MAX_READ_BYTES
            // is still a valid UTF-8 file, just one whose line exceeded the output byte cap.
            if line_truncated {
                stopped_at = Some(line_no);
                break;
            }
            let text = std::str::from_utf8(&line).map_err(|_| format!("File is not valid UTF-8 text: {}", input))?;
            let formatted = format!("{}\t{}", line_no, text);
            if out.len() + formatted.len() + 1 > MAX_READ_BYTES {
                stopped_at = Some(line_no);
                break;
            }
            if shown > 0 { out.push('\n'); }
            out.push_str(&formatted);
            shown += 1;
            if shown >= limit {
                // peek one more line so a file that ends right at `limit` is not reported as truncated
                let more = Self::read_line_bounded(&mut reader, &mut line, MAX_READ_BYTES, &mut total_bytes, MAX_FILE_BYTES as u64)
                    .map_err(|e| format!("cannot read {}: {}", input, e))?;
                more_lines = more.is_some();
                break;
            }
        }
        let note = if let Some(before) = stopped_at {
            if shown == 0 {
                Some(format!("[truncated: output byte cap reached before line {}]", before))
            } else {
                Some(format!("[truncated: showed lines {}-{}; more lines follow]", offset, offset.saturating_add(shown).saturating_sub(1)))
            }
        } else if more_lines {
            Some(format!("[truncated: showed lines {}-{}; more lines follow]", offset, offset.saturating_add(shown).saturating_sub(1)))
        } else if shown == 0 && offset > line_no && line_no > 0 {
            Some(format!("[truncated: offset {} is past the last line ({})]", offset, line_no))
        } else {
            None
        };
        if let Some(note) = note {
            if !out.is_empty() { out.push('\n'); }
            out.push_str(&note);
        }
        Ok(out)
    }

    fn write(&self, args: &Value) -> Result<String, String> {
        let input = Self::non_empty_arg(args, "path")?;
        let content = Self::string_arg(args, "content")?;
        let initial = self.resolve(input)?;
        self.locks.with_lock(&initial, || {
            // Re-resolve inside the lock so a concurrent symlink swap between initial resolve and I/O is caught.
            let target = self.resolve(input)?;
            if let Ok(metadata) = fs::metadata(&target) {
                if metadata.is_dir() { return Err(format!("Cannot write to a directory: {}", input)); }
            }
            if let Some(parent) = target.parent() {
                fs::create_dir_all(parent).map_err(|e| format!("cannot create parent directory for {}: {}", input, e))?;
            }
            let target = self.resolve(input)?;
            let note = Self::atomic_write(&target, content.as_bytes())?;
            Ok(format!("Wrote {} bytes to {}{}", content.len(), self.rel_string(&target), note.map(|n| format!(" ({})", n)).unwrap_or_default()))
        })
    }

    /// Finds `needle` in `haystack` where every `\n` in `needle` matches either `\n` or `\r\n` in `haystack`
    /// (so an Edit written from `Read`'s LF output matches a CRLF file). Returns (match count, first byte range).
    fn find_newline_flexible(haystack: &str, needle: &str) -> (usize, Option<(usize, usize)>) {
        let hb = haystack.as_bytes();
        let nb = needle.as_bytes();
        let (n, m) = (hb.len(), nb.len());
        if m == 0 { return (0, None); }
        let mut count = 0usize;
        let mut first = None;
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
                    count += 1;
                    if first.is_none() { first = Some((i, hi)); }
                    i = hi.max(i + 1);
                    continue;
                }
            }
            i += 1;
        }
        (count, first)
    }

    fn edit(&self, args: &Value) -> Result<String, String> {
        let input = Self::non_empty_arg(args, "path")?;
        let old_string = Self::non_empty_arg(args, "old_string")?;
        let new_string = Self::string_arg(args, "new_string")?;
        let initial = self.resolve(input)?;
        self.locks.with_lock(&initial, || {
            let target = self.resolve(input)?;
            let metadata = fs::metadata(&target).map_err(|e| format!("cannot edit {}: {}", input, e))?;
            if metadata.is_dir() { return Err(format!("Cannot edit directory as file: {}", input)); }
            if !metadata.is_file() { return Err(format!("Cannot edit {}: not a regular file", input)); }
            if metadata.len() > MAX_FILE_BYTES as u64 {
                return Err(format!("Cannot edit {}: file is too large ({} bytes; limit {} bytes)", input, metadata.len(), MAX_FILE_BYTES));
            }
            let raw = fs::read(&target).map_err(|e| format!("cannot edit {}: {}", input, e))?;
            let original = Self::decode_text(&raw, input)?;
            let exact = original.matches(old_string).count();
            let (line, updated) = if exact == 1 {
                let pos = original.find(old_string).unwrap_or(0);
                let line = 1 + original[..pos].matches('\n').count();
                // Keep CRLF consistent when replacing a single-line match with multi-line LF text.
                let replacement = if original.contains("\r\n") && new_string.contains('\n') && !new_string.contains("\r\n") {
                    std::borrow::Cow::Owned(new_string.replace('\n', "\r\n"))
                } else {
                    std::borrow::Cow::Borrowed(new_string)
                };
                (line, original.replacen(old_string, &replacement, 1))
            } else if exact == 0 && old_string.contains('\n') && !old_string.contains("\r\n") && original.contains("\r\n") {
                // Read shows a CRLF file's lines without the \r, so multi-line edits written from that output
                // use \n. Match newline-flexibly and replace only the exact byte range, keeping every other
                // CRLF in the file untouched; the replacement text gets this file's \r\n line endings.
                match Self::find_newline_flexible(&original, old_string) {
                    (0, _) => return Err(format!("old_string not found in {}", input)),
                    (1, Some((start, end))) => {
                        let line = 1 + original[..start].matches('\n').count();
                        let new_crlf = new_string.replace("\r\n", "\n").replace('\n', "\r\n");
                        let mut updated = String::with_capacity(original.len() + new_crlf.len());
                        updated.push_str(&original[..start]);
                        updated.push_str(&new_crlf);
                        updated.push_str(&original[end..]);
                        (line, updated)
                    }
                    (n, _) => return Err(format!("old_string matched {} times in {}; provide more surrounding context so it is unique", n, input)),
                }
            } else if exact > 1 {
                return Err(format!("old_string matched {} times in {}; provide more surrounding context so it is unique", exact, input));
            } else {
                return Err(format!("old_string not found in {}", input));
            };
            let note = Self::atomic_write(&target, updated.as_bytes())?;
            Ok(format!("Edited {} (line {}){}", self.rel_string(&target), line, note.map(|n| format!(" ({})", n)).unwrap_or_default()))
        })
    }

    fn glob(&self, args: &Value, cancel: &rt::Cancel, budget: Duration) -> Result<String, String> {
        let deadline = Instant::now() + budget;
        Self::check_search_budget(cancel, deadline)?;
        let pattern = Self::non_empty_arg(args, "pattern")?;
        let compiled = glob::CompiledGlob::new(pattern).map_err(|e| format!("invalid glob '{}': {}", pattern, e))?;
        let base_arg = Self::optional_path(args, "path")?;
        let base = self.resolve(base_arg)?;
        let metadata = fs::metadata(&base).map_err(|e| format!("cannot stat {}: {}", base_arg, e))?;
        if !metadata.is_dir() { return Err(format!("Glob base path is not a directory: {}", base_arg)); }
        let limit = Self::int_arg(args, "limit", DEFAULT_GLOB_LIMIT as u64, 1, MAX_RESULT_LIMIT as u64)? as usize;
        let mut files = Vec::new();
        self.walk_files(&base, &mut files, cancel, deadline)?;
        let mut matches = Vec::new();
        for file in files {
            Self::check_search_budget(cancel, deadline)?;
            let rel_base = Self::rel_to(&base, &file);
            if rel_base.is_empty() { continue; }
            if compiled.matches(&rel_base) {
                matches.push(self.rel_string(&file));
            }
        }
        matches.sort();
        let total = matches.len();
        let mut out: Vec<String> = Vec::new();
        let mut bytes = 0usize;
        let mut truncated = false;
        for (i, rel) in matches.into_iter().enumerate() {
            if i >= limit || bytes + rel.len() + 1 > MAX_GLOB_BYTES { truncated = true; break; }
            bytes += rel.len() + 1;
            out.push(rel);
        }
        if truncated { out.push(format!("[truncated: showed {} of {} matches]", out.len(), total)); }
        Ok(out.join("\n"))
    }

    fn grep(&self, args: &Value, cancel: &rt::Cancel, budget: Duration) -> Result<String, String> {
        let deadline = Instant::now() + budget;
        Self::check_search_budget(cancel, deadline)?;
        let pattern = Self::non_empty_arg(args, "pattern")?;
        let case_insensitive = args.get("case_insensitive").as_bool().unwrap_or(false);
        let re = regex::Regex::new(pattern, case_insensitive).map_err(|e| format!("invalid regex '{}': {}", pattern, e))?;
        let base_arg = Self::optional_path(args, "path")?;
        let base = self.resolve(base_arg)?;
        let metadata = fs::metadata(&base).map_err(|e| format!("cannot stat {}: {}", base_arg, e))?;
        let base_is_dir = metadata.is_dir();
        if !base_is_dir && !metadata.is_file() { return Err(format!("not a regular file or directory: {}", base_arg)); }
        let filter = match args.get("glob") {
            Value::Null => None,
            Value::String(s) if !s.is_empty() => Some((s.as_str(), glob::CompiledGlob::new(s).map_err(|e| format!("invalid glob '{}': {}", s, e))?)),
            Value::String(_) => return Err("argument 'glob' must not be empty".into()),
            _ => return Err("argument 'glob' must be a string".into()),
        };
        let limit = Self::int_arg(args, "limit", DEFAULT_GREP_LIMIT as u64, 1, MAX_RESULT_LIMIT as u64)? as usize;
        let mut files = Vec::new();
        self.walk_files(&base, &mut files, cancel, deadline)?;
        files.sort();
        let mut hits: Vec<String> = Vec::new();
        let mut total_bytes = 0usize;
        let mut truncated = false;
        let mut skipped_large = 0usize;
        'files: for file in files {
            Self::check_search_budget(cancel, deadline)?;
            if let Some((raw, ref compiled)) = filter {
                let rel_base = Self::rel_to(&base, &file);
                let target = if raw.contains('/') { rel_base } else { file.file_name().and_then(|s| s.to_str()).unwrap_or("").to_string() };
                if !compiled.matches(&target) { continue; }
            }
            let Ok(meta) = fs::metadata(&file) else { continue };
            if meta.len() > MAX_FILE_BYTES as u64 { skipped_large += 1; continue; }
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
            if prefix.iter().any(|&b| b == 0) { continue; }
            let mut reader = BufReader::with_capacity(8192, std::io::Cursor::new(prefix).chain(f));
            let mut total_read: u64 = 0;
            let mut line: Vec<u8> = Vec::new();
            let rel_root = self.rel_string(&file);
            let mut index = 0usize;
            loop {
                Self::check_search_budget(cancel, deadline)?;
                let got = match Self::read_line_bounded(&mut reader, &mut line, MAX_GREP_LINE_BYTES, &mut total_read, MAX_FILE_BYTES as u64) {
                    Ok(g) => g,
                    Err(_) => break, // file grew past the limit or a read error: stop this file, keep going
                };
                let Some(line_truncated) = got else { break };
                index += 1;
                let text = String::from_utf8_lossy(&line);
                if !re.is_match_checked(&text, || Self::check_search_budget(cancel, deadline))? { continue; }
                let entry = if line_truncated { format!("{}:{}:{} …[line truncated]", rel_root, index, text) } else { format!("{}:{}:{}", rel_root, index, text) };
                if hits.len() >= limit || total_bytes + entry.len() + 1 > MAX_GREP_BYTES {
                    truncated = true;
                    break 'files;
                }
                total_bytes += entry.len() + 1;
                hits.push(entry);
            }
        }
        if truncated { hits.push(format!("[truncated: showed {} lines]", hits.len().min(limit))); }
        if skipped_large > 0 { hits.push(format!("[skipped {} file(s) larger than {} MiB]", skipped_large, MAX_FILE_BYTES / (1024 * 1024))); }
        Ok(hits.join("\n"))
    }

    fn bash(&self, args: &Value, cancel: &rt::Cancel) -> Result<String, String> {
        if cancel.is_cancelled() { return Err("cancelled: true".into()); }
        let command = Self::non_empty_arg(args, "command")?;
        let cwd_arg = Self::optional_path(args, "cwd")?;
        let cwd = self.resolve(cwd_arg)?;
        let metadata = fs::metadata(&cwd).map_err(|e| format!("cannot stat Bash cwd {}: {}", cwd_arg, e))?;
        if !metadata.is_dir() { return Err(format!("Bash cwd is not a directory: {}", cwd_arg)); }
        let timeout_ms = Self::int_arg(args, "timeout_ms", DEFAULT_BASH_TIMEOUT_MS, MIN_BASH_TIMEOUT_MS, MAX_BASH_TIMEOUT_MS)?;
        let run = run_shell(command, &cwd, timeout_ms, cancel)?;
        let mut parts = vec![format!("exitCode: {}", run.exit_code.map(|c| c.to_string()).unwrap_or_else(|| "null".into()))];
        if run.timed_out { parts.push("timedOut: true".into()); }
        if run.cancelled { parts.push("cancelled: true".into()); }
        for note in &run.notes { parts.push(format!("note: {}", note)); }
        if !run.stdout.is_empty() { parts.push(format!("stdout:\n{}", run.stdout)); }
        if !run.stderr.is_empty() { parts.push(format!("stderr:\n{}", run.stderr)); }
        let text = parts.join("\n");
        if run.timed_out || run.cancelled || run.exit_code != Some(0) { Err(text) } else { Ok(text) }
    }
}

struct ShellRun { stdout: String, stderr: String, exit_code: Option<i32>, timed_out: bool, cancelled: bool, notes: Vec<String> }

/// How long to wait for a timed-out shell to exit after the kill request (never an unbounded wait).
const REAP_AFTER_KILL_MS: u64 = 2_000;
/// How long the external kill tool (`taskkill`) may take before it is abandoned.
#[cfg(windows)]
const KILL_TOOL_TIMEOUT_MS: u64 = 1_500;

struct CappedRead { bytes: Vec<u8>, truncated: bool }

/// Reads `reader` on its own thread up to `cap` bytes (keeping draining after the cap so the child never blocks on a
/// full pipe). The buffer is shared so a still-running reader can be read without joining it forever.
fn read_capped<R: Read + Send + 'static>(mut reader: R, cap: usize) -> (Arc<Mutex<CappedRead>>, std::thread::JoinHandle<()>) {
    let shared = Arc::new(Mutex::new(CappedRead { bytes: Vec::new(), truncated: false }));
    let out = shared.clone();
    let handle = std::thread::spawn(move || {
        let mut buf = [0u8; 8192];
        loop {
            match reader.read(&mut buf) {
                Ok(0) => break,
                Ok(n) => {
                    let mut g = out.lock().unwrap();
                    if g.bytes.len() < cap {
                        let take = (cap - g.bytes.len()).min(n);
                        g.bytes.extend_from_slice(&buf[..take]);
                        if take < n { g.truncated = true; }
                    } else {
                        g.truncated = true;
                    }
                }
                Err(_) => break,
            }
        }
    });
    (shared, handle)
}

/// Waits up to `grace_ms` for the reader thread to finish, then takes what it has. A background process the shell
/// left behind can keep the pipe open after the shell exits; the thread is then detached and its output marked
/// truncated instead of hanging the whole call.
fn finish_reader(shared: &Arc<Mutex<CappedRead>>, handle: std::thread::JoinHandle<()>, grace_ms: u64) -> CappedRead {
    let start = Instant::now();
    while !handle.is_finished() && start.elapsed() < Duration::from_millis(grace_ms) { rt::sleep_ms(5); }
    let finished = handle.is_finished();
    if finished { let _ = handle.join(); }
    let g = shared.lock().unwrap();
    CappedRead { bytes: g.bytes.clone(), truncated: g.truncated || !finished }
}

fn capped_text(capped: CappedRead, label: &str) -> String {
    let mut text = String::from_utf8_lossy(&capped.bytes).into_owned();
    if capped.truncated { text.push_str(&format!("\n...[{} truncated]", label)); }
    text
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

fn run_shell(command: &str, cwd: &Path, timeout_ms: u64, cancel: &rt::Cancel) -> Result<ShellRun, String> {
    run_shell_with_extra_env(command, cwd, timeout_ms, cancel, &[])
}

fn run_shell_with_extra_env(
    command: &str,
    cwd: &Path,
    timeout_ms: u64,
    cancel: &rt::Cancel,
    extra_env: &[(&std::ffi::OsStr, &std::ffi::OsStr)],
) -> Result<ShellRun, String> {
    #[cfg(windows)]
    let mut cmd = {
        use std::os::windows::process::CommandExt;
        let mut c = Command::new("cmd");
        // /S unconditionally strips only the outer quotes so embedded quotes (e.g. git commit -m "fix")
        // are passed verbatim instead of being mangled with MSVC \" escaping by std::process::Command::arg.
        c.arg("/S").arg("/C").raw_arg(format!("\"{}\"", command)).creation_flags(0x0800_0000);
        c
    };
    #[cfg(not(windows))]
    let mut cmd = {
        use std::os::unix::process::CommandExt;
        let mut c = Command::new("sh");
        c.arg("-c").arg(command);
        c.process_group(0);
        c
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
    cmd.current_dir(cwd).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped());
    let mut child = cmd.spawn().map_err(|e| format!("failed to start shell: {}", e))?;
    let stdout = child.stdout.take().ok_or_else(|| "failed to capture stdout".to_string())?;
    let stderr = child.stderr.take().ok_or_else(|| "failed to capture stderr".to_string())?;
    let (stdout_shared, stdout_thread) = read_capped(stdout, MAX_BASH_BYTES);
    let (stderr_shared, stderr_thread) = read_capped(stderr, MAX_BASH_BYTES);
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
                    notes.extend(kill_process_tree(&mut child));
                    match wait_exit_bounded(&mut child, REAP_AFTER_KILL_MS) {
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
                rt::sleep_ms(10);
            }
            Err(e) => {
                notes.extend(kill_process_tree(&mut child));
                match wait_exit_bounded(&mut child, REAP_AFTER_KILL_MS) {
                    Ok(Some(_)) => {}
                    Ok(None) => notes.push(format!("the shell process did not exit within {} ms after the kill request", REAP_AFTER_KILL_MS)),
                    Err(we) => notes.push(format!("could not check the shell process after the kill request: {}", we)),
                }
                return Err(format!("failed to wait for command: {}{}", e, if notes.is_empty() { String::new() } else { format!(" ({})", notes.join("; ")) }));
            }
        }
    };
    let stdout = finish_reader(&stdout_shared, stdout_thread, 1000);
    let stderr = finish_reader(&stderr_shared, stderr_thread, 1000);
    Ok(ShellRun {
        stdout: capped_text(stdout, "stdout"),
        stderr: capped_text(stderr, "stderr"),
        exit_code: if timed_out || cancelled { None } else { status.and_then(|s| s.code()) },
        timed_out,
        cancelled,
        notes,
    })
}

// ---------------------------------------------------------------- tool schemas

pub(super) fn default_tool_definitions() -> Vec<Value> { tool_definitions() }

fn tool_definitions() -> Vec<Value> {
    vec![
        obj! {
            "name" => "Read",
            "title" => "Read workspace file",
            "description" => "Read a UTF-8 text file within the workspace with 1-based line numbers.",
            "inputSchema" => obj! {
                "type" => "object",
                "properties" => obj! {
                    "path" => obj! { "type" => "string", "description" => "File path relative to the workspace root" },
                    "offset" => obj! { "type" => "integer", "minimum" => 1, "description" => "1-based starting line number (default 1)" },
                    "limit" => obj! { "type" => "integer", "minimum" => 1, "maximum" => 2000, "description" => "Maximum number of lines to return (default 500)" }
                },
                "required" => arr!["path"],
                "additionalProperties" => false
            },
            "annotations" => obj! { "readOnlyHint" => true, "idempotentHint" => true }
        },
        obj! {
            "name" => "Write",
            "title" => "Write workspace file",
            "description" => "Create or overwrite a UTF-8 file inside the workspace, creating parent directories as needed.",
            "inputSchema" => obj! {
                "type" => "object",
                "properties" => obj! {
                    "path" => obj! { "type" => "string", "description" => "File path relative to the workspace root" },
                    "content" => obj! { "type" => "string", "description" => "Full UTF-8 file contents to write" }
                },
                "required" => arr!["path", "content"],
                "additionalProperties" => false
            },
            "annotations" => obj! { "readOnlyHint" => false, "destructiveHint" => true }
        },
        obj! {
            "name" => "Edit",
            "title" => "Edit workspace file",
            "description" => "Replace one exact, unique occurrence of old_string with new_string in a UTF-8 workspace file.",
            "inputSchema" => obj! {
                "type" => "object",
                "properties" => obj! {
                    "path" => obj! { "type" => "string", "description" => "File path relative to the workspace root" },
                    "old_string" => obj! { "type" => "string", "description" => "Exact substring to replace; must occur exactly once" },
                    "new_string" => obj! { "type" => "string", "description" => "Replacement substring" }
                },
                "required" => arr!["path", "old_string", "new_string"],
                "additionalProperties" => false
            },
            "annotations" => obj! { "readOnlyHint" => false, "destructiveHint" => true }
        },
        obj! {
            "name" => "Glob",
            "title" => "Find workspace files",
            "description" => "Find files matching a glob pattern inside the workspace. Skipped by default: .git, target, node_modules; symlinks are not followed.",
            "inputSchema" => obj! {
                "type" => "object",
                "properties" => obj! {
                    "pattern" => obj! { "type" => "string", "description" => "Glob pattern relative to path, e.g. **/*.rs or src/*.ts" },
                    "path" => obj! { "type" => "string", "description" => "Optional subdirectory relative to the workspace root (default .)" },
                    "limit" => obj! { "type" => "integer", "minimum" => 1, "maximum" => 2000, "description" => "Maximum number of paths to return (default 500)" }
                },
                "required" => arr!["pattern"],
                "additionalProperties" => false
            },
            "annotations" => obj! { "readOnlyHint" => true, "idempotentHint" => true }
        },
        obj! {
            "name" => "Grep",
            "title" => "Search workspace files",
            "description" => "Search text files inside the workspace with a small regular expression (literals, ., ^, $, \\b, \\B, *, +, ?, {m,n}, (...), |, [classes], \\d \\w \\s). Returns path:line:text.",
            "inputSchema" => obj! {
                "type" => "object",
                "properties" => obj! {
                    "pattern" => obj! { "type" => "string", "description" => "Regular expression to search for within each line" },
                    "path" => obj! { "type" => "string", "description" => "Optional file or directory relative to the workspace root (default .)" },
                    "glob" => obj! { "type" => "string", "description" => "Optional file glob filter; without / it matches basenames, with / it matches paths relative to path" },
                    "case_insensitive" => obj! { "type" => "boolean", "description" => "Case-insensitive search (default false)" },
                    "limit" => obj! { "type" => "integer", "minimum" => 1, "maximum" => 2000, "description" => "Maximum number of matching lines to return (default 200)" }
                },
                "required" => arr!["pattern"],
                "additionalProperties" => false
            },
            "annotations" => obj! { "readOnlyHint" => true }
        },
        obj! {
            "name" => "Bash",
            "title" => "Run workspace shell command",
            "description" => "Execute a shell command in the workspace (sh -c on Unix, cmd /S /C on Windows). Truncates stdout/stderr at 128 KiB and reports the exit code.",
            "inputSchema" => obj! {
                "type" => "object",
                "properties" => obj! {
                    "command" => obj! { "type" => "string", "description" => "Shell command to execute" },
                    "cwd" => obj! { "type" => "string", "description" => "Working directory relative to the workspace root (default .)" },
                    "timeout_ms" => obj! { "type" => "integer", "minimum" => 100, "maximum" => 300000, "description" => "Execution timeout in milliseconds (default 30000)" }
                },
                "required" => arr!["command"],
                "additionalProperties" => false
            },
            "annotations" => obj! { "readOnlyHint" => false, "destructiveHint" => true }
        },
    ]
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
        loop { std::thread::park(); }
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
    loop { std::thread::park(); }
}
