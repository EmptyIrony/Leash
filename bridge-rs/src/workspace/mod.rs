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
use std::ffi::OsStr;
use std::fs;
use std::io::{BufReader, Read, Write};
use std::net::{Shutdown, TcpListener, TcpStream};
use std::path::{Component, Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

pub mod agentcfg;
pub mod client;
mod glob;
mod regex;
pub mod settings;
pub mod ext;
#[cfg(test)]
mod tests;

pub use client::RemoteWorkspaceClient;
pub use ext::WorkspaceExtension;
pub use server::WorkspaceServer;
pub use settings::{workspace_setting, WorkspaceConfig, WorkspaceSetting};

/// The MCP server name agents and the bridge's configuration use for the remote workspace.
pub const WORKSPACE_SERVER: &str = "workspace";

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
                Some(t) if t.is_empty() => return Err("token must not be empty".into()),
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
            let _ = TcpStream::connect(self.addr); // wakes the accept loop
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

    fn handle_message(ws: &Workspace, msg: &Value) -> Result<Option<Value>, (i16, Value)> {
        if !msg.is_object() { return Err((400, jsonrpc_error(Value::Null, -32600, "Invalid Request"))); }
        let Some(method) = msg.get("method").as_str() else {
            // A response or other non-request JSON-RPC object: nothing to answer.
            return Ok(None);
        };
        let has_id = msg.has("id") && !msg.get("id").is_null();
        if !has_id { return Ok(None); } // notification (notifications/initialized, notifications/cancelled, ...)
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
                match ws.invoke(name, &args) {
                    Some(Ok(text)) => mcp_text(&text, false),
                    Some(Err(text)) => mcp_text(&text, true),
                    None => return Ok(Some(jsonrpc_error(id, -32602, &format!("Unknown tool: {}", name)))),
                }
            }
            other => return Ok(Some(jsonrpc_error(id, -32601, &format!("Method not found: {}", other)))),
        };
        Ok(Some(jsonrpc_result(id, result)))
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
        match handle_message(ws, &msg) {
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

#[derive(Clone)]
struct Workspace { root: PathBuf }

impl Workspace {
    fn new(root: impl AsRef<Path>) -> Result<Workspace, String> {
        let canonical = fs::canonicalize(root.as_ref()).map_err(|e| format!("cannot open workspace root {}: {}", root.as_ref().display(), e))?;
        let metadata = fs::metadata(&canonical).map_err(|e| format!("cannot stat workspace root {}: {}", canonical.display(), e))?;
        if !metadata.is_dir() { return Err(format!("workspace root is not a directory: {}", canonical.display())); }
        Ok(Workspace { root: canonical })
    }

    fn root(&self) -> &Path { &self.root }

    fn instructions(&self) -> String {
        format!(
            "Controls the remote workspace directory {} on the machine running leash-bridge. Use these workspace MCP tools (Read, Write, Edit, Glob, Grep, Bash) for files and shell commands there; paths are relative to that root. Bash runs as the bridge user's OS account with the workspace root as its working directory unless cwd is given.",
            self.root.display()
        )
    }

    fn has_tool(name: &str) -> bool {
        matches!(name, "Read" | "Write" | "Edit" | "Glob" | "Grep" | "Bash")
    }

    fn invoke(&self, name: &str, args: &Value) -> Option<Result<String, String>> {
        Some(match name {
            "Read" => self.read(args),
            "Write" => self.write(args),
            "Edit" => self.edit(args),
            "Glob" => self.glob(args),
            "Grep" => self.grep(args),
            "Bash" => self.bash(args),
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

    fn walk_files(&self, base: &Path, out: &mut Vec<PathBuf>) -> Result<(), String> {
        let metadata = fs::metadata(base).map_err(|e| format!("cannot stat {}: {}", base.display(), e))?;
        if metadata.is_file() { out.push(base.to_path_buf()); return Ok(()); }
        if !metadata.is_dir() { return Err(format!("not a regular file or directory: {}", base.display())); }
        let mut stack = vec![base.to_path_buf()];
        while let Some(dir) = stack.pop() {
            let rd = match fs::read_dir(&dir) {
                Ok(rd) => rd,
                Err(e) => if dir == base { return Err(format!("cannot read directory {}: {}", dir.display(), e)); } else { continue },
            };
            for entry in rd.flatten() {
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

    fn atomic_write(target: &Path, bytes: &[u8]) -> Result<(), String> {
        let dir = target.parent().ok_or_else(|| format!("cannot write {}: no parent directory", target.display()))?;
        let name = target.file_name().map(|s| s.to_string_lossy().into_owned()).unwrap_or_else(|| "file".into());
        let tmp = dir.join(format!(".{}.{}.tmp", name, crypto::random_hex(6)));
        fs::write(&tmp, bytes).map_err(|e| format!("cannot write {}: {}", tmp.display(), e))?;
        match fs::rename(&tmp, target) {
            Ok(()) => Ok(()),
            Err(first) => {
                if cfg!(windows) {
                    // Windows rename refuses to replace an existing file.
                    let _ = fs::remove_file(target);
                    match fs::rename(&tmp, target) {
                        Ok(()) => Ok(()),
                        Err(e) => {
                            let _ = fs::remove_file(&tmp);
                            Err(format!("cannot write {}: {} (initial rename: {})", target.display(), e, first))
                        }
                    }
                } else {
                    let _ = fs::remove_file(&tmp);
                    Err(format!("cannot write {}: {}", target.display(), first))
                }
            }
        }
    }

    // ---------- tools ----------

    fn read(&self, args: &Value) -> Result<String, String> {
        let input = Self::non_empty_arg(args, "path")?;
        let target = self.resolve(input)?;
        let metadata = fs::metadata(&target).map_err(|e| format!("cannot read {}: {}", input, e))?;
        if metadata.is_dir() { return Err(format!("Cannot read directory as file: {}", input)); }
        if !metadata.is_file() { return Err(format!("Cannot read {}: not a regular file", input)); }
        if metadata.len() > MAX_FILE_BYTES as u64 {
            return Err(format!("File is too large to read ({} bytes; limit {} bytes)", metadata.len(), MAX_FILE_BYTES));
        }
        let raw = fs::read(&target).map_err(|e| format!("cannot read {}: {}", input, e))?;
        let text = Self::decode_text(&raw, input)?;
        let offset = Self::int_arg(args, "offset", 1, 1, 100_000_000)? as usize;
        let limit = Self::int_arg(args, "limit", DEFAULT_READ_LIMIT as u64, 1, MAX_READ_LIMIT as u64)? as usize;
        let lines: Vec<&str> = text.split('\n').map(|line| line.strip_suffix('\r').unwrap_or(line)).collect();
        let start = (offset - 1).min(lines.len());
        let end = start.saturating_add(limit).min(lines.len());
        let mut out = String::new();
        let mut shown = 0usize;
        let mut truncated = false;
        for i in start..end {
            let formatted = format!("{}\t{}", i + 1, lines[i]);
            if out.len() + formatted.len() + 1 > MAX_READ_BYTES {
                truncated = true;
                break;
            }
            if shown > 0 { out.push('\n'); }
            out.push_str(&formatted);
            shown += 1;
        }
        if truncated || end < lines.len() {
            if !out.is_empty() { out.push('\n'); }
            if shown == 0 {
                out.push_str(&format!("[truncated: output byte cap reached before line {} of {}]", start + 1, lines.len()));
            } else {
                out.push_str(&format!("[truncated: showed lines {}-{} of {}]", start + 1, start + shown, lines.len()));
            }
        }
        Ok(out)
    }

    fn write(&self, args: &Value) -> Result<String, String> {
        let input = Self::non_empty_arg(args, "path")?;
        let content = Self::string_arg(args, "content")?;
        let target = self.resolve(input)?;
        if let Ok(metadata) = fs::metadata(&target) {
            if metadata.is_dir() { return Err(format!("Cannot write to a directory: {}", input)); }
        }
        if let Some(parent) = target.parent() {
            fs::create_dir_all(parent).map_err(|e| format!("cannot create parent directory for {}: {}", input, e))?;
        }
        Self::atomic_write(&target, content.as_bytes())?;
        Ok(format!("Wrote {} bytes to {}", content.len(), self.rel_string(&target)))
    }

    fn edit(&self, args: &Value) -> Result<String, String> {
        let input = Self::non_empty_arg(args, "path")?;
        let old_string = Self::non_empty_arg(args, "old_string")?;
        let new_string = Self::string_arg(args, "new_string")?;
        let target = self.resolve(input)?;
        let metadata = fs::metadata(&target).map_err(|e| format!("cannot edit {}: {}", input, e))?;
        if metadata.is_dir() { return Err(format!("Cannot edit directory as file: {}", input)); }
        if !metadata.is_file() { return Err(format!("Cannot edit {}: not a regular file", input)); }
        if metadata.len() > MAX_FILE_BYTES as u64 {
            return Err(format!("Cannot edit {}: file is too large ({} bytes; limit {} bytes)", input, metadata.len(), MAX_FILE_BYTES));
        }
        let raw = fs::read(&target).map_err(|e| format!("cannot edit {}: {}", input, e))?;
        let original = Self::decode_text(&raw, input)?;
        let count = original.matches(old_string).count();
        if count == 0 { return Err(format!("old_string not found in {}", input)); }
        if count > 1 {
            return Err(format!("old_string matched {} times in {}; provide more surrounding context so it is unique", count, input));
        }
        let pos = original.find(old_string).unwrap_or(0);
        let line = 1 + original[..pos].matches('\n').count();
        let updated = original.replacen(old_string, new_string, 1);
        Self::atomic_write(&target, updated.as_bytes())?;
        Ok(format!("Edited {} (line {})", self.rel_string(&target), line))
    }

    fn glob(&self, args: &Value) -> Result<String, String> {
        let pattern = Self::non_empty_arg(args, "pattern")?;
        let base_arg = Self::optional_path(args, "path")?;
        let base = self.resolve(base_arg)?;
        let metadata = fs::metadata(&base).map_err(|e| format!("cannot stat {}: {}", base_arg, e))?;
        if !metadata.is_dir() { return Err(format!("Glob base path is not a directory: {}", base_arg)); }
        let limit = Self::int_arg(args, "limit", DEFAULT_GLOB_LIMIT as u64, 1, MAX_RESULT_LIMIT as u64)? as usize;
        let mut files = Vec::new();
        self.walk_files(&base, &mut files)?;
        let mut matches = Vec::new();
        for file in files {
            let rel_base = Self::rel_to(&base, &file);
            if rel_base.is_empty() { continue; }
            if glob::matches(pattern, &rel_base) {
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

    fn grep(&self, args: &Value) -> Result<String, String> {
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
            Value::String(s) if !s.is_empty() => Some(s.as_str()),
            Value::String(_) => return Err("argument 'glob' must not be empty".into()),
            _ => return Err("argument 'glob' must be a string".into()),
        };
        let limit = Self::int_arg(args, "limit", DEFAULT_GREP_LIMIT as u64, 1, MAX_RESULT_LIMIT as u64)? as usize;
        let mut files = Vec::new();
        self.walk_files(&base, &mut files)?;
        files.sort();
        let mut hits: Vec<String> = Vec::new();
        let mut total_bytes = 0usize;
        let mut truncated = false;
        let mut skipped_large = 0usize;
        'files: for file in files {
            if let Some(g) = filter {
                let rel_base = Self::rel_to(&base, &file);
                let target = if g.contains('/') { rel_base } else { file.file_name().and_then(|s| s.to_str()).unwrap_or("").to_string() };
                if !glob::matches(g, &target) { continue; }
            }
            let size = fs::metadata(&file).map(|m| m.len()).unwrap_or(0);
            if size > MAX_FILE_BYTES as u64 { skipped_large += 1; continue; }
            let Ok(bytes) = fs::read(&file) else { continue };
            if bytes.iter().take(8192).any(|&b| b == 0) { continue; }
            let text = String::from_utf8_lossy(&bytes);
            let rel_root = self.rel_string(&file);
            for (index, raw_line) in text.split('\n').enumerate() {
                let line = raw_line.strip_suffix('\r').unwrap_or(raw_line);
                if !re.is_match(line) { continue; }
                let entry = format!("{}:{}:{}", rel_root, index + 1, line);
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

    fn bash(&self, args: &Value) -> Result<String, String> {
        let command = Self::non_empty_arg(args, "command")?;
        let cwd_arg = Self::optional_path(args, "cwd")?;
        let cwd = self.resolve(cwd_arg)?;
        let metadata = fs::metadata(&cwd).map_err(|e| format!("cannot stat Bash cwd {}: {}", cwd_arg, e))?;
        if !metadata.is_dir() { return Err(format!("Bash cwd is not a directory: {}", cwd_arg)); }
        let timeout_ms = Self::int_arg(args, "timeout_ms", DEFAULT_BASH_TIMEOUT_MS, MIN_BASH_TIMEOUT_MS, MAX_BASH_TIMEOUT_MS)?;
        let run = run_shell(command, &cwd, timeout_ms)?;
        let mut parts = vec![format!("exitCode: {}", run.exit_code.map(|c| c.to_string()).unwrap_or_else(|| "null".into()))];
        if run.timed_out { parts.push("timedOut: true".into()); }
        if !run.stdout.is_empty() { parts.push(format!("stdout:\n{}", run.stdout)); }
        if !run.stderr.is_empty() { parts.push(format!("stderr:\n{}", run.stderr)); }
        let text = parts.join("\n");
        if run.timed_out || run.exit_code != Some(0) { Err(text) } else { Ok(text) }
    }
}

struct ShellRun { stdout: String, stderr: String, exit_code: Option<i32>, timed_out: bool }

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
fn kill_process_tree(child: &mut Child) {
    let pid = child.id().to_string();
    let _ = Command::new("taskkill").args(["/PID", &pid, "/T", "/F"]).stdout(Stdio::null()).stderr(Stdio::null()).status();
    let _ = child.kill();
}

#[cfg(not(windows))]
fn kill_process_tree(child: &mut Child) {
    // The shell runs in its own process group (see run_shell), so a negative
    // pid kills the shell and any children it spawned while waiting on pipes.
    let group = format!("-{}", child.id());
    let killed_group = Command::new("kill").args(["-KILL", &group]).stdout(Stdio::null()).stderr(Stdio::null()).status().map(|s| s.success()).unwrap_or(false);
    if !killed_group { let _ = child.kill(); }
}

fn run_shell(command: &str, cwd: &Path, timeout_ms: u64) -> Result<ShellRun, String> {
    let mut cmd = if cfg!(windows) {
        let mut c = Command::new("cmd");
        c.arg("/C").arg(command);
        c
    } else {
        let mut c = Command::new("sh");
        c.arg("-c").arg(command);
        c
    };
    cmd.current_dir(cwd).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped());
    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;
        cmd.process_group(0);
    }
    let mut child = cmd.spawn().map_err(|e| format!("failed to start shell: {}", e))?;
    let stdout = child.stdout.take().ok_or_else(|| "failed to capture stdout".to_string())?;
    let stderr = child.stderr.take().ok_or_else(|| "failed to capture stderr".to_string())?;
    let (stdout_shared, stdout_thread) = read_capped(stdout, MAX_BASH_BYTES);
    let (stderr_shared, stderr_thread) = read_capped(stderr, MAX_BASH_BYTES);
    let start = Instant::now();
    let mut timed_out = false;
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break Some(status),
            Ok(None) => {
                if start.elapsed() >= Duration::from_millis(timeout_ms) {
                    timed_out = true;
                    kill_process_tree(&mut child);
                    let _ = child.wait();
                    break None;
                }
                rt::sleep_ms(10);
            }
            Err(e) => {
                kill_process_tree(&mut child);
                let _ = child.wait();
                return Err(format!("failed to wait for command: {}", e));
            }
        }
    };
    let stdout = finish_reader(&stdout_shared, stdout_thread, 1000);
    let stderr = finish_reader(&stderr_shared, stderr_thread, 1000);
    Ok(ShellRun {
        stdout: capped_text(stdout, "stdout"),
        stderr: capped_text(stderr, "stderr"),
        exit_code: status.and_then(|s| s.code()),
        timed_out,
    })
}

// ---------------------------------------------------------------- tool schemas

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
            "description" => "Search text files inside the workspace with a small regular expression (literals, ., ^, $, *, +, ?, {m,n}, (...), |, [classes], \\d \\w \\s). Returns path:line:text.",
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
            "description" => "Execute a shell command in the workspace (sh -c on Unix, cmd /C on Windows). Truncates stdout/stderr at 128 KiB and reports the exit code.",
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

const CLI_USAGE: &str = "usage: leash-bridge workspace --root <dir> [--bind 127.0.0.1:0] [--token <token>]";

struct CliOptions { root: String, bind: String, token: Option<String> }

enum CliParse { Help, Run(CliOptions) }

fn parse_cli_args(args: &[String]) -> Result<CliParse, String> {
    let mut root: Option<String> = None;
    let mut bind = "127.0.0.1:0".to_string();
    let mut token: Option<String> = None;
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
            }
            "--token" => {
                i += 1;
                let value = args.get(i).ok_or_else(|| "missing value for --token".to_string())?;
                if value.is_empty() { return Err("--token must not be empty".into()); }
                token = Some(value.clone());
            }
            other => return Err(format!("unknown workspace option: {}", other)),
        }
        i += 1;
    }
    let root = root.ok_or_else(|| "missing required --root <dir>".to_string())?;
    Ok(CliParse::Run(CliOptions { root, bind, token }))
}

/// `leash-bridge workspace --root <dir> [--bind 127.0.0.1:0] [--token <token>]`
pub fn cli_main(args: &[String]) -> i32 {
    let options = match parse_cli_args(args) {
        Ok(CliParse::Help) => { crate::cli::out(CLI_USAGE); return 0; }
        Ok(CliParse::Run(o)) => o,
        Err(e) => { crate::cli::err(format!("{}: {}", CLI_USAGE, e)); return 2; }
    };
    let generated = options.token.is_none();
    let server = match WorkspaceServer::start(&options.root, &options.bind, options.token) {
        Ok(s) => s,
        Err(e) => { crate::cli::err(format!("workspace: {}", e)); return 1; }
    };
    crate::cli::out(format!("workspace root: {}", server.root().display()));
    crate::cli::out(format!("listening on {}", server.url()));
    // a generated token is shown once so it can be configured on the other machine; a supplied one is never echoed
    // (this output may go to a log file)
    if generated { crate::cli::out(format!("token: {}", server.token())); }
    else { crate::cli::out("token: (from --token; not printed)"); }
    loop { std::thread::park(); }
}
