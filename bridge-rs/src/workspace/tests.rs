use super::{finish_reader, parse_cli_args, read_captured, CliParse, Workspace, WorkspaceServer};
use super::agentcfg::{self, AgentFamily};
use super::client::RemoteWorkspaceClient;
use super::ext::WorkspaceExtension;
use super::settings::{workspace_setting, WorkspaceSetting};
use super::tunnel::{self, TunnelClient, TunnelServer, TUNNEL_PATH};
use crate::crypto;
use crate::ext::{ExtensionHost, HostOptions};
use crate::hub::{ExtensionsApi, LogFn};
use crate::json::Value;
use crate::net::{HttpRequest, HttpResponse};
use crate::rt::Cancel;
use std::collections::HashMap;
use std::fs;
use std::io::{Read, Write};
use std::net::{SocketAddr, TcpStream};
use std::path::PathBuf;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{mpsc, Arc, Barrier, Mutex};
use std::time::{Duration, Instant};
use tungstenite::protocol::{Role, WebSocket, WebSocketConfig};
use tungstenite::Message;

mod agy;

struct TempDir { path: PathBuf }

impl TempDir {
    fn new(tag: &str) -> TempDir {
        let path = std::env::temp_dir().join(format!("leash-workspace-{}-{}-{}", tag, std::process::id(), crypto::random_hex(4)));
        fs::create_dir_all(&path).unwrap();
        TempDir { path }
    }
}

impl Drop for TempDir {
    fn drop(&mut self) { let _ = fs::remove_dir_all(&self.path); }
}

fn workspace(dir: &TempDir) -> Workspace {
    Workspace::new(&dir.path).unwrap()
}

fn tool(ws: &Workspace, name: &str, args: Value) -> Result<String, String> {
    ws.invoke(name, &args).unwrap()
}

fn bash_text(ws: &Workspace, args: Value) -> String {
    match tool(ws, "Bash", args) {
        Ok(s) | Err(s) => s,
    }
}

#[test]
fn path_confinement_rejects_escapes_and_symlinks() {
    let dir = TempDir::new("confine");
    let ws = workspace(&dir);
    assert!(ws.resolve("../outside").is_err());
    assert!(ws.resolve("a/../../outside").is_err());
    assert!(ws.resolve("/etc/passwd").is_err());
    let inside = ws.root().join("sub/a.txt");
    assert_eq!(ws.resolve(&inside.to_string_lossy()).unwrap(), inside, "an absolute path in the root is as good as a relative one");
    assert!(ws.resolve(&ws.root().join("../outside").to_string_lossy()).is_err());
    assert_eq!(super::native_drive("/d/work/a").as_deref(), Some("d:/work/a"));
    assert_eq!(super::native_drive("/cygdrive/c").as_deref(), Some("c:/"));
    assert_eq!(super::native_drive("/dev/null"), None);
    assert!(ws.resolve("a/../b.txt").is_ok());
    assert_eq!(ws.resolve("a/../b.txt").unwrap(), ws.root().join("b.txt"));
    assert_eq!(ws.resolve(".").unwrap(), ws.root());
    fs::write(ws.root().join("existing.txt"), "ok").unwrap();
    assert!(ws.resolve("existing.txt").is_ok());

    #[cfg(unix)]
    {
        use std::os::unix::fs::symlink;
        let outside = TempDir::new("outside");
        fs::write(outside.path.join("secret.txt"), "secret").unwrap();
        symlink(&outside.path, ws.root().join("link_dir")).unwrap();
        symlink(outside.path.join("secret.txt"), ws.root().join("link_file")).unwrap();
        symlink(outside.path.join("dangling.txt"), ws.root().join("dangling")).unwrap();
        assert!(ws.resolve("link_dir").is_err());
        assert!(ws.resolve("link_dir/secret.txt").is_err());
        assert!(ws.resolve("link_file").is_err());
        assert!(ws.resolve("dangling").is_err());
        let write_error = tool(&ws, "Write", obj! { "file_path" => "link_dir/new.txt", "content" => "nope" }).unwrap_err();
        assert!(write_error.contains("escapes workspace root"), "{}", write_error);
        assert!(!outside.path.join("new.txt").exists());

        // what a link says decides, before anything follows it; one that stays inside is as good as a folder
        fs::create_dir_all(ws.root().join("docs")).unwrap();
        fs::write(ws.root().join("docs/a.txt"), "a").unwrap();
        symlink("docs", ws.root().join("good")).unwrap();
        symlink("//host.invalid/share", ws.root().join("net")).unwrap();
        assert_eq!(ws.resolve("good/a.txt").unwrap(), ws.root().join("docs/a.txt"));
        assert_eq!(ws.resolve("good/new/b.txt").unwrap(), ws.root().join("docs/new/b.txt"));
        for name in ["net", "net/x.txt"] { assert!(ws.resolve(name).unwrap_err().contains("escapes workspace root"), "{}", name); }
    }
}

#[test]
fn read_write_and_edit_work_and_enforce_limits() {
    let dir = TempDir::new("files");
    let ws = workspace(&dir);
    let wrote = tool(&ws, "Write", obj! { "file_path" => "notes/hello.txt", "content" => "first\nsecond\nthird\n" }).unwrap();
    assert!(wrote == "File created successfully at: notes/hello.txt", "{}", wrote);
    assert_eq!(fs::read_to_string(ws.root().join("notes/hello.txt")).unwrap(), "first\nsecond\nthird\n");

    let read = tool(&ws, "Read", obj! { "file_path" => "notes/hello.txt", "offset" => 2, "limit" => 2 }).unwrap();
    assert!(read.contains("2\tsecond"), "{}", read);
    assert!(read.contains("3\tthird"), "{}", read);
    assert!(!read.contains("1\tfirst"), "{}", read);

    assert!(tool(&ws, "Read", obj! { "file_path" => "../secret" }).is_err());
    assert!(tool(&ws, "Read", obj! { "file_path" => "notes" }).unwrap_err().contains("directory"));

    let edited = tool(&ws, "Edit", obj! { "file_path" => "notes/hello.txt", "old_string" => "second", "new_string" => "SECOND" }).unwrap();
    assert!(edited == "The file notes/hello.txt has been updated successfully.", "{}", edited);
    assert_eq!(fs::read_to_string(ws.root().join("notes/hello.txt")).unwrap(), "first\nSECOND\nthird\n");

    let missing = tool(&ws, "Edit", obj! { "file_path" => "notes/hello.txt", "old_string" => "absent", "new_string" => "x" }).unwrap_err();
    assert!(missing.contains("String to replace not found in file"), "{}", missing);

    fs::write(ws.root().join("dup.txt"), "dup dup").unwrap();
    let duplicated = tool(&ws, "Edit", obj! { "file_path" => "dup.txt", "old_string" => "dup", "new_string" => "x" }).unwrap_err();
    assert!(duplicated.contains("Found 2 matches"), "{}", duplicated);
    let all = tool(&ws, "Edit", obj! { "file_path" => "dup.txt", "old_string" => "dup", "new_string" => "x", "replace_all" => true }).unwrap();
    assert!(all.contains("All 2 occurrences"), "{}", all);
    assert_eq!(fs::read_to_string(ws.root().join("dup.txt")).unwrap(), "x x");

    // an empty old_string creates a file, and only creates
    tool(&ws, "Edit", obj! { "file_path" => "new/made.txt", "old_string" => "", "new_string" => "hi" }).unwrap();
    assert_eq!(fs::read_to_string(ws.root().join("new/made.txt")).unwrap(), "hi");
    assert!(tool(&ws, "Edit", obj! { "file_path" => "new/made.txt", "old_string" => "", "new_string" => "again" }).unwrap_err().contains("already exists"));

    // the absolute path Claude Code would write is the same file
    let absolute = ws.root().join("new/made.txt").to_string_lossy().into_owned();
    assert_eq!(tool(&ws, "Read", obj! { "file_path" => absolute }).unwrap(), "1\thi");

    fs::write(ws.root().join("binary.bin"), [0u8, 1, 2, 3]).unwrap();
    let binary = tool(&ws, "Read", obj! { "file_path" => "binary.bin" }).unwrap_err();
    assert!(binary.contains("binary"), "{}", binary);

    let many = (1..=30).map(|i| format!("line {}", i)).collect::<Vec<_>>().join("\n");
    tool(&ws, "Write", obj! { "file_path" => "many.txt", "content" => many }).unwrap();
    let truncated = tool(&ws, "Read", obj! { "file_path" => "many.txt", "limit" => 10 }).unwrap();
    assert!(truncated.contains("[Lines 1-10 are shown and the file goes on: read further with offset 11]"), "{}", truncated);
}

#[test]
fn glob_finds_files_and_skips_default_dirs() {
    let dir = TempDir::new("glob");
    let ws = workspace(&dir);
    for path in [".git/config", "target/x.rs", "node_modules/pkg/index.js", "src/a.rs", "src/nested/b.rs", "src/a.ts", "README.md"] {
        let full = ws.root().join(path);
        fs::create_dir_all(full.parent().unwrap()).unwrap();
        fs::write(full, "x").unwrap();
    }
    let found = tool(&ws, "Glob", obj! { "pattern" => "**/*.rs" }).unwrap();
    let mut found: Vec<&str> = found.lines().collect();
    found.sort(); // newest first, and these are of one moment
    assert_eq!(found, ["src/a.rs", "src/nested/b.rs"]);

    let root_glob = tool(&ws, "Glob", obj! { "pattern" => "*.md" }).unwrap();
    assert_eq!(root_glob, "README.md");

    let from_src = tool(&ws, "Glob", obj! { "pattern" => "*.rs", "path" => "src" }).unwrap();
    assert_eq!(from_src.lines().count(), 2, "a pattern without / is about the name, at any depth: {}", from_src);
    assert_eq!(tool(&ws, "Glob", obj! { "pattern" => "src/*.rs" }).unwrap(), "src/a.rs");

    let named = tool(&ws, "Glob", obj! { "pattern" => "node_modules/**/*.js" }).unwrap();
    assert_eq!(named, "node_modules/pkg/index.js", "a folder left out by default is searched when it is named");
    assert_eq!(tool(&ws, "Glob", obj! { "pattern" => "*.zig" }).unwrap(), "No files found");

    for i in 0..101 { fs::write(ws.root().join(format!("src/n{}.log", i)), "x").unwrap(); }
    let limited = tool(&ws, "Glob", obj! { "pattern" => "**/*.log" }).unwrap();
    assert!(limited.contains("Results are truncated") && limited.lines().count() == 101, "{}", limited);
}

#[test]
fn grep_supports_regex_filters_and_skips_default_dirs() {
    let dir = TempDir::new("grep");
    let ws = workspace(&dir);
    for (path, content) in [
        ("src/a.rs", "fn main() {\n    println!(\"hello world\");\n}\n"),
        ("src/b.ts", "function hello() {}\n"),
        ("target/gen.rs", "fn main() {}\n"),
        ("node_modules/pkg/index.js", "hello\n"),
        ("README.md", "Hello World\n"),
    ] {
        let full = ws.root().join(path);
        fs::create_dir_all(full.parent().unwrap()).unwrap();
        fs::write(full, content).unwrap();
    }
    let rs = tool(&ws, "Grep", obj! { "pattern" => "fn\\s+main", "glob" => "*.rs", "output_mode" => "content" }).unwrap();
    assert_eq!(rs, "src/a.rs:1:fn main() {");

    let ci = tool(&ws, "Grep", obj! { "pattern" => "hello", "-i" => true, "glob" => "*.ts", "output_mode" => "content" }).unwrap();
    assert_eq!(ci, "src/b.ts:1:function hello() {}");

    let from_src = tool(&ws, "Grep", obj! { "pattern" => "hello", "path" => "src", "-i" => true, "output_mode" => "content" }).unwrap();
    assert!(from_src.contains("src/a.rs:2:    println!(\"hello world\");"), "{}", from_src);
    assert!(from_src.contains("src/b.ts:1:function hello() {}"), "{}", from_src);
    assert!(!from_src.contains("target/") && !from_src.contains("node_modules/"), "{}", from_src);

    let limit = tool(&ws, "Grep", obj! { "pattern" => "hello", "-i" => true, "head_limit" => 1, "output_mode" => "content" }).unwrap();
    assert!(limit.starts_with("README.md:1:Hello World\n") && limit.contains("[There is more: 1 shown."), "{}", limit);
    let next = tool(&ws, "Grep", obj! { "pattern" => "hello", "-i" => true, "head_limit" => 1, "offset" => 1, "output_mode" => "content" }).unwrap();
    assert!(next.starts_with("src/a.rs:2:"), "{}", next);

    let files = tool(&ws, "Grep", obj! { "pattern" => "hello", "path" => "src" }).unwrap();
    assert!(files.starts_with("Found 2 files\n") && files.contains("src/a.rs") && files.contains("src/b.ts"), "{}", files);
    let count = tool(&ws, "Grep", obj! { "pattern" => "hello|main", "output_mode" => "count", "type" => "rust" }).unwrap();
    assert_eq!(count, "src/a.rs:2\n\nFound 2 total occurrences across 1 file.");
    let around = tool(&ws, "Grep", obj! { "pattern" => "println", "output_mode" => "content", "-C" => 1 }).unwrap();
    assert_eq!(around, "src/a.rs-1-fn main() {\nsrc/a.rs:2:    println!(\"hello world\");\nsrc/a.rs-3-}");
    assert!(tool(&ws, "Grep", obj! { "pattern" => "a", "multiline" => true }).unwrap_err().contains("multiline"));

    let invalid = tool(&ws, "Grep", obj! { "pattern" => "(" }).unwrap_err();
    assert!(invalid.contains("invalid regex"), "{}", invalid);
}

#[test]
fn bash_runs_reports_exit_codes_timeouts_and_truncation() {
    let dir = TempDir::new("bash");
    let ws = workspace(&dir);

    let ok = bash_text(&ws, obj! { "command" => "echo hello" });
    assert_eq!(ok, "hello");

    let failing = if cfg!(windows) { "exit /b 3" } else { "exit 3" };
    let failed = bash_text(&ws, obj! { "command" => failing });
    assert!(failed.starts_with("Exit code 3"), "{}", failed);

    let slow = if cfg!(windows) { "ping -n 10 127.0.0.1 > nul" } else { "sleep 5" };
    let started = Instant::now();
    let timed_out = bash_text(&ws, obj! { "command" => slow, "timeout" => 150 });
    assert!(timed_out.starts_with("Command timed out after 1s"), "{}", timed_out);
    assert!(started.elapsed() < Duration::from_secs(4), "timeout took {:?}", started.elapsed());

    let big = if cfg!(windows) {
        "for /L %i in (1,1,6000) do @echo aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa".to_string()
    } else {
        "yes a | head -c 140000".to_string()
    };
    let truncated = bash_text(&ws, obj! { "command" => big, "timeout" => 20000 });
    assert!(truncated.contains("bytes left out]") && truncated.len() < 31_000, "{}", truncated.len());
    assert!(!truncated.starts_with("Exit code"), "{}", &truncated[..100]);
}

#[test]
fn a_captured_stream_keeps_its_start_and_its_end_and_is_drained() {
    let mut data = vec![b'a'; 25_000];
    data.extend(vec![b'z'; 25_000]);
    let (shared, handle) = read_captured(std::io::Cursor::new(data), 1024);
    let r = finish_reader(&shared, handle, 5000).into_result(Some(0), false);
    assert_eq!((r.output.as_str(), r.tail.as_deref(), r.left_out), ("a".repeat(512).as_str(), Some("z".repeat(512).as_str()), 50_000 - 1024));

    // what fits is whole, and a character is never cut in two
    let (shared, handle) = read_captured(std::io::Cursor::new("中文".as_bytes().to_vec()), 1024);
    let r = finish_reader(&shared, handle, 5000).into_result(Some(0), false);
    assert_eq!((r.output.as_str(), r.tail, r.left_out), ("中文", None, 0));
    let (shared, handle) = read_captured(std::io::Cursor::new("中".repeat(100).into_bytes()), 20);
    let r = finish_reader(&shared, handle, 5000).into_result(Some(0), false);
    assert_eq!((r.output.as_str(), r.tail.as_deref(), r.left_out), ("中中中", Some("中中中"), 300 - 18));

    // a reader that never ends (a background process still holding the pipe) does not hang the caller
    let (pipe_read, pipe_write) = std::io::pipe().unwrap();
    let (shared, handle) = read_captured(pipe_read, 1024);
    let started = Instant::now();
    let r = finish_reader(&shared, handle, 150).into_result(None, true);
    assert!(started.elapsed() < Duration::from_secs(2));
    assert!(r.output.is_empty() && r.timed_out);
    drop(pipe_write);
}

// ---------------------------------------------------------------- HTTP MCP

fn http_post(addr: std::net::SocketAddr, token: Option<&str>, body: &str) -> (u16, String) {
    let mut stream = TcpStream::connect(addr).unwrap();
    stream.set_read_timeout(Some(Duration::from_secs(15))).unwrap();
    let mut req = format!(
        "POST /mcp HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nAccept: application/json, text/event-stream\r\nContent-Length: {}\r\nConnection: close\r\n",
        body.len()
    );
    if let Some(t) = token { req.push_str(&format!("Authorization: Bearer {}\r\n", t)); }
    req.push_str("\r\n");
    req.push_str(body);
    stream.write_all(req.as_bytes()).unwrap();
    let mut response = Vec::new();
    stream.read_to_end(&mut response).unwrap();
    let text = String::from_utf8_lossy(&response).into_owned();
    let status = text.lines().next().and_then(|l| l.split_whitespace().nth(1)).and_then(|s| s.parse().ok()).unwrap_or(0);
    let body = text.split_once("\r\n\r\n").map(|(_, b)| b.to_string()).unwrap_or_default();
    (status, body)
}

#[test]
fn http_mcp_enforces_auth_and_serves_initialize_list_and_call() {
    let dir = TempDir::new("http");
    let server = WorkspaceServer::start(&dir.path, "127.0.0.1:0", Some("secret-token".into())).unwrap();
    let init = r#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#;

    let (status, _) = http_post(server.addr(), None, init);
    assert_eq!(status, 401);
    let (status, _) = http_post(server.addr(), Some("wrong-token"), init);
    assert_eq!(status, 401);

    let (status, body) = http_post(server.addr(), Some("secret-token"), init);
    assert_eq!(status, 200, "{}", body);
    assert!(body.contains("\"protocolVersion\":\"2025-06-18\""), "{}", body);
    assert!(body.contains("leash-workspace"), "{}", body);

    let note = r#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#;
    let (status, body) = http_post(server.addr(), Some("secret-token"), note);
    assert_eq!(status, 202);
    assert!(body.is_empty());

    let list = r#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#;
    let (status, body) = http_post(server.addr(), Some("secret-token"), list);
    assert_eq!(status, 200, "{}", body);
    let parsed = crate::json::parse(&body).unwrap();
    let names: Vec<String> = parsed.at(&["result", "tools"]).items().iter().filter_map(|t| t.get("name").as_str().map(String::from)).collect();
    assert_eq!(names, vec!["Read".to_string(), "Write".to_string(), "Edit".to_string(), "Glob".to_string(), "Grep".to_string(), "Bash".to_string(), "BashOutput".to_string(), "KillShell".to_string()]);

    let write = r#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"Write","arguments":{"file_path":"mcp/hello.txt","content":"from mcp\n"}}}"#;
    let (status, body) = http_post(server.addr(), Some("secret-token"), write);
    assert_eq!(status, 200, "{}", body);
    let parsed = crate::json::parse(&body).unwrap();
    assert_eq!(parsed.at(&["result", "isError"]).as_bool(), Some(false));
    assert!(parsed.at(&["result", "content"]).idx(0).get("text").as_str().unwrap_or("").contains("File created successfully at: mcp/hello.txt"));
    assert_eq!(fs::read_to_string(server.root().join("mcp/hello.txt")).unwrap(), "from mcp\n");

    let read = r#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"Read","arguments":{"file_path":"mcp/hello.txt"}}}"#;
    let (_, body) = http_post(server.addr(), Some("secret-token"), read);
    assert!(body.contains("1\\tfrom mcp"), "{}", body);

    let unknown = r#"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"Nope","arguments":{}}}"#;
    let (status, body) = http_post(server.addr(), Some("secret-token"), unknown);
    assert_eq!(status, 200, "{}", body);
    assert!(body.contains("Unknown tool: Nope"), "{}", body);
}

#[test]
fn cli_parses_workspace_options() {
    let args: Vec<String> = ["--root", "D:\\work", "--bind", "100.64.0.2:7345", "--token", "abc"].iter().map(|s| s.to_string()).collect();
    match parse_cli_args(&args).unwrap() {
        CliParse::Run(o) => {
            assert_eq!(o.root, "D:\\work");
            assert_eq!(o.bind, "100.64.0.2:7345");
            assert_eq!(o.token.as_deref(), Some("abc"));
        }
        CliParse::Help => panic!("expected run"),
    }
    assert!(parse_cli_args(&[]).is_err());
    assert!(matches!(parse_cli_args(&["--help".to_string()]).unwrap(), CliParse::Help));

    let dir = TempDir::new("token");
    let generated = WorkspaceServer::start(&dir.path, "127.0.0.1:0", None).unwrap();
    assert!(!generated.token().is_empty());
    assert!(generated.url().ends_with("/mcp"));
}

// ---------------------------------------------------------------- Phase 2: remote workspace extension

/// A FetchFn that does a real loopback HTTP POST (the test stand-in for the sidecar's Bun fetch).
fn loopback_post(req: HttpRequest) -> Result<HttpResponse, String> {
    let rest = req.url.strip_prefix("http://").ok_or_else(|| "only http:// in tests".to_string())?;
    let (addr, path) = rest.split_once('/').map(|(a, p)| (a.to_string(), format!("/{}", p))).unwrap_or((rest.to_string(), "/".into()));
    let mut stream = TcpStream::connect(&addr).map_err(|e| e.to_string())?;
    let _ = stream.set_read_timeout(Some(Duration::from_secs(30)));
    let body = req.body.clone().unwrap_or_default();
    let mut raw = format!("{} {} HTTP/1.1\r\nhost: {}\r\ncontent-length: {}\r\nconnection: close\r\n", req.method, path, addr, body.len());
    for (k, v) in &req.headers { raw.push_str(&format!("{}: {}\r\n", k, v)); }
    raw.push_str("\r\n");
    raw.push_str(&body);
    stream.write_all(raw.as_bytes()).map_err(|e| e.to_string())?;
    let mut reader = std::io::BufReader::new(stream);
    let (status, headers) = crate::ws::read_response(&mut reader).map_err(|e| e.to_string())?;
    let mut text = String::new();
    let _ = reader.read_to_string(&mut text);
    let mut map = crate::json::Map::new();
    for (k, v) in headers { map.insert(k.to_lowercase(), v); }
    Ok(HttpResponse { status, headers: map, body: text })
}

fn recording_fetch(seen: Arc<Mutex<Vec<HttpRequest>>>) -> crate::net::FetchFn {
    Arc::new(move |req: HttpRequest| { seen.lock().unwrap().push(req.clone()); loopback_post(req) })
}

/// The hub's approval gate for tests that only exercise forwarding: allow every tool call without a prompt.
fn allow_all_permissions(host: &ExtensionHost) {
    host.set_permission(Arc::new(|_| Ok(crate::ext::PermissionDecision::Allow)));
}

#[test]
fn workspace_settings_come_from_config_or_env_and_stay_off_without_both() {
    let env = |pairs: &[(&str, &str)]| -> HashMap<String, String> { pairs.iter().map(|(k, v)| (k.to_string(), v.to_string())).collect() };
    assert!(matches!(workspace_setting(&Value::object(), &env(&[])), WorkspaceSetting::Off));
    assert!(matches!(workspace_setting(&obj! { "port" => 8787 }, &env(&[])), WorkspaceSetting::Off));
    match workspace_setting(&Value::object(), &env(&[("LEASH_WORKSPACE_URL", "http://100.64.0.2:7345/mcp")])) {
        WorkspaceSetting::Invalid(why) => assert!(why.contains("token"), "{}", why),
        _ => panic!("only a URL must stay off as invalid"),
    }
    match workspace_setting(&obj! { "workspace" => obj! { "url" => "ftp://box/mcp", "token" => "t" } }, &env(&[])) {
        WorkspaceSetting::Invalid(why) => assert!(why.contains("http://"), "{}", why),
        _ => panic!("a non-HTTP URL must be invalid"),
    }
    match workspace_setting(&Value::object(), &env(&[("LEASH_WORKSPACE_URL", "http://100.64.0.2:7345/mcp"), ("LEASH_WORKSPACE_TOKEN", "tok")])) {
        WorkspaceSetting::Invalid(why) => assert!(why.contains("agents"), "{}", why),
        _ => panic!("missing agents must be invalid so static workspace never attaches unexpectedly"),
    }
    match workspace_setting(&Value::object(), &env(&[("LEASH_WORKSPACE_URL", "http://100.64.0.2:7345/mcp"), ("LEASH_WORKSPACE_TOKEN", "tok"), ("LEASH_WORKSPACE_AGENTS", "claude, codex")])) {
        WorkspaceSetting::On(ws) => {
            assert_eq!(ws.url, "http://100.64.0.2:7345/mcp");
            assert_eq!(ws.token, "tok");
            assert_eq!(ws.agents, vec!["claude".to_string(), "codex".to_string()]);
        }
        _ => panic!("env URL + token + LEASH_WORKSPACE_AGENTS must turn the workspace on"),
    }
    let cfg = obj! { "workspace" => obj! { "url" => " http://100.64.0.2:7345/mcp ", "token" => "cfg-token", "agents" => arr!["claude", " codex "] } };
    match workspace_setting(&cfg, &env(&[("LEASH_WORKSPACE_TOKEN", "env-token")])) {
        WorkspaceSetting::On(ws) => {
            assert_eq!(ws.url, "http://100.64.0.2:7345/mcp");
            assert_eq!(ws.token, "cfg-token", "config.json wins over the environment");
            assert_eq!(ws.agents, vec!["claude".to_string(), "codex".to_string()]);
            assert!(ws.tunnel.is_none(), "no tunnel listener unless workspace.tunnel.listen is configured");
            assert!(!ws.antigravity_agent, "Antigravity --agent wiring is opt-in");
        }
        _ => panic!("config entry must turn the workspace on"),
    }
    assert!(matches!(workspace_setting(&obj! { "workspace" => obj! { "enabled" => false, "url" => "http://x/mcp", "token" => "t" } }, &env(&[("LEASH_WORKSPACE_URL", "http://x/mcp"), ("LEASH_WORKSPACE_TOKEN", "t")])), WorkspaceSetting::Off));
}

#[test]
fn per_agent_workspace_guidance_matches_each_harness() {
    let srv = super::WORKSPACE_SERVER;
    let allow_json = format!(
        r#"["mcp__{s}__Read","mcp__{s}__Glob","mcp__{s}__Grep","mcp__{s}__ReadSkill","mcp__{s}__BashOutput","mcp__{s}__KillShell"]"#,
        s = srv
    );
    assert_eq!(agentcfg::claude_disallowed_tools(), vec!["Read", "Write", "Edit", "MultiEdit", "Glob", "Grep", "Bash", "NotebookEdit", "PowerShell", "Monitor"]);
    assert_eq!(
        agentcfg::claude_settings_fragment().to_json(),
        format!(r#"{{"permissions":{{"allow":{}}}}}"#, allow_json),
        "Claude settings only allow read-only workspace tools so Auto mode classifier and default prompts still cover mutating tools; disallowedTools is an SDK option, not a settings key"
    );
    for rule in agentcfg::CLAUDE_WORKSPACE_ALLOW_RULES {
        assert!(rule.starts_with(&format!("mcp__{}__", srv)), "{}", rule);
    }
    let fields = agentcfg::antigravity_agent_fields();
    assert_eq!(fields.get("excludeDefaultComponents").as_bool(), Some(false), "the native system prompt stays");
    assert!(fields.get("tools").is_array() && fields.get("tools").items().is_empty(), "no built-in file/shell tools");
    assert_eq!(fields.get("inheritMcp").as_bool(), Some(true));
    let md = agentcfg::antigravity_agent_markdown(srv);
    assert!(md.starts_with(&format!("---\nname: {}\n", srv)), "{}", md);
    assert!(md.contains("excludeDefaultComponents: false\n") && md.contains("tools: []\n") && md.contains("inheritMcp: true\n"), "{}", md);
    assert!(md.contains(agentcfg::PROMPT_APPENDIX));
    assert_eq!(agentcfg::prompt_appendix_for("claude"), agentcfg::PROMPT_APPENDIX);
    assert_eq!(agentcfg::prompt_appendix_for("agy"), agentcfg::PROMPT_APPENDIX);
    let codex = agentcfg::prompt_appendix_for("codex");
    assert!(codex.starts_with(agentcfg::PROMPT_APPENDIX), "{}", codex);
    assert!(codex.contains("Do not use local file or shell tools") && codex.contains(&format!("`{}` MCP tools", srv)), "{}", codex);
    let claude = agentcfg::guidance_for("claude");
    assert_eq!(claude.get("disallowedTools").items().len(), 10);
    assert!(claude.get("settings").get("disallowedTools").is_null(), "disallowedTools is not a Claude settings key");
    assert_eq!(claude.at(&["settings", "permissions", "allow"]).to_json(), allow_json);
    let agy = agentcfg::guidance_for("agy");
    assert_eq!(agy.at(&["agentFields", "excludeDefaultComponents"]).as_bool(), Some(false));
    let c = agentcfg::guidance_for("codex");
    assert!(c.get("disallowedTools").is_null(), "Codex gets no disallowedTools deny that would hide the workspace tools");
    assert!(c.get("promptAppendix").str_or_empty().contains(&format!("`{}` MCP tools", srv)));
}

#[test]
fn bridge_mcp_server_names_avoid_claude_code_reserved_names() {
    // Claude Code >= 2.1.128 reserves "workspace" (and silently skips any MCP server with that name — T1).
    let claude_reserved = ["workspace", "claude", "claude-code", "anthropic"];
    let mut bridge_servers: Vec<&str> = crate::ext::RESERVED.to_vec();
    bridge_servers.push(crate::phone::PHONE_SERVER);
    assert!(bridge_servers.contains(&super::WORKSPACE_SERVER));
    assert!(bridge_servers.contains(&super::LOCAL_MCP_SERVER));
    for name in bridge_servers {
        assert!(
            !claude_reserved.iter().any(|r| r.eq_ignore_ascii_case(name)),
            "bridge MCP server name {:?} collides with a Claude Code reserved name",
            name
        );
    }
}

#[test]
fn the_workspace_extension_forwards_tools_with_the_bearer_token_and_never_shows_it_to_the_agent() {
    let srv = super::WORKSPACE_SERVER;
    let dir = TempDir::new("remote-ext");
    fs::write(dir.path.join("CLAUDE.md"), "Use tabs here.").unwrap();
    let server = WorkspaceServer::start(&dir.path, "127.0.0.1:0", Some("workspace-secret-token".into())).unwrap();
    let seen = Arc::new(Mutex::new(Vec::<HttpRequest>::new()));
    let client = Arc::new(RemoteWorkspaceClient::new(server.url().to_string(), "workspace-secret-token".to_string(), recording_fetch(seen.clone())));
    let ext = Arc::new(WorkspaceExtension::new(client, Some(vec!["claude".to_string()])));
    let logs = Arc::new(Mutex::new(Vec::<String>::new()));
    let l2 = logs.clone();
    let host = ExtensionHost::new(HostOptions { extensions: vec![ext], state_dir: None, version: "0".into(), log: Arc::new(move |s| l2.lock().unwrap().push(s)), relay_command: vec![] });
    allow_all_permissions(&host);

    let declared = host.declare(obj! { "hubId" => "claude", "agentId" => "claude", "agentLabel" => "Claude Code", "cwd" => "/stub", "transport" => "acp" }).unwrap();
    assert_eq!(declared.get("names").to_json(), format!(r#"["{}"]"#, srv));
    let servers = declared.get("mcpServers");
    assert_eq!(servers.idx(0).get("type").as_str(), Some("acp"));
    assert_eq!(servers.idx(0).get("name").as_str(), Some(srv));
    assert!(!declared.to_json().contains("workspace-secret-token"), "the token is not in what the agent is given");
    assert!(!declared.to_json().contains(server.url()), "nor the remote URL");
    let prompts = declared.get("prompts").items().iter().map(|p| p.to_js_string()).collect::<Vec<_>>().join("\n");
    assert!(prompts.contains(&format!("served by the `{}` MCP server", srv)), "{}", prompts);
    let server_id = servers.idx(0).get("serverId").to_js_string();
    assert!(prompts.contains("Use tabs here."), "the project's own instructions are in the prompt: {}", prompts);
    assert_eq!(seen.lock().unwrap().len(), 3, "initialize, initialized and leash/context");
    host.bind(&declared.get("ids"), "s1");
    assert_eq!(host.binding("claude", "s1", srv), Some(obj! { "agent" => "claude" }), "the kept binding holds only the agent id");

    // tools/list: one more request, with the Bearer token too
    let listed = host.handle("claude", obj! { "serverId" => server_id.as_str(), "method" => "tools/list", "params" => Value::object() }, Cancel::new()).unwrap();
    let tools: Vec<String> = listed.at(&["result", "tools"]).items().iter().map(|t| t.get("name").to_js_string()).collect();
    assert_eq!(tools, ["Read", "Write", "Edit", "Glob", "Grep", "Bash", "BashOutput", "KillShell"]);
    assert!(!listed.to_json().contains("workspace-secret-token"));
    assert_eq!(seen.lock().unwrap().len(), 4);

    // tools/call: forwarded; the file is written on the remote workspace, not locally
    let write = obj! { "serverId" => server_id.as_str(), "method" => "tools/call", "params" => obj! { "name" => "Write", "arguments" => obj! { "file_path" => "hello.txt", "content" => "hi from remote\n" } } };
    let wrote = host.handle("claude", write, Cancel::new()).unwrap();
    assert_eq!(wrote.at(&["result", "isError"]).as_bool(), Some(false), "{}", wrote.to_json());
    assert!(wrote.at(&["result", "content"]).idx(0).get("text").str_or_empty().contains("File created successfully at: hello.txt"), "{}", wrote.to_json());
    assert!(!wrote.to_json().contains("workspace-secret-token"));
    assert_eq!(fs::read_to_string(dir.path.join("hello.txt")).unwrap(), "hi from remote\n");
    let read = obj! { "serverId" => server_id.as_str(), "method" => "tools/call", "params" => obj! { "name" => "Read", "arguments" => obj! { "file_path" => "hello.txt" } } };
    let got = host.handle("claude", read, Cancel::new()).unwrap();
    assert!(got.at(&["result", "content"]).idx(0).get("text").str_or_empty().contains("1\thi from remote"), "{}", got.to_json());
    assert!(!got.to_json().contains("workspace-secret-token"));
    // only the remote server's own six tools can be called
    let nope = obj! { "serverId" => server_id.as_str(), "method" => "tools/call", "params" => obj! { "name" => "Nope", "arguments" => Value::object() } };
    assert_eq!(host.handle("claude", nope, Cancel::new()).unwrap().at(&["error", "code"]).as_i64(), Some(-32602));
    // every request that went out carried the Bearer token; the agent-facing answers and the log never did
    for req in seen.lock().unwrap().iter() {
        let auth = req.headers.iter().find(|(k, _)| k.eq_ignore_ascii_case("authorization")).map(|(_, v)| v.as_str());
        assert_eq!(auth, Some("Bearer workspace-secret-token"));
        assert_eq!(req.url, server.url());
    }
    assert!(!logs.lock().unwrap().join("\n").contains("workspace-secret-token"));
    host.close();
}

#[test]
fn a_refused_token_is_reported_without_echoing_it() {
    let dir = TempDir::new("remote-auth");
    let server = WorkspaceServer::start(&dir.path, "127.0.0.1:0", Some("right-token".into())).unwrap();
    let client = RemoteWorkspaceClient::new(server.url().to_string(), "wrong-secret-token".to_string(), Arc::new(loopback_post));
    let err = client.list_tools().unwrap_err();
    assert!(err.contains("HTTP 401"), "{}", err);
    assert!(!err.contains("wrong-secret-token"), "{}", err);
    let err = client.call_tool("Read", &obj! { "file_path" => "x" }, None, &Cancel::new()).unwrap_err();
    assert!(err.contains("HTTP 401") && !err.contains("wrong-secret-token"), "{}", err);
    // through ExtensionHost the agent gets an empty tool list and the log names the reason (still no token)
    let ext = Arc::new(WorkspaceExtension::new(Arc::new(client), Some(vec!["claude".to_string()])));
    let logs = Arc::new(Mutex::new(Vec::<String>::new()));
    let l2 = logs.clone();
    let host = ExtensionHost::new(HostOptions { extensions: vec![ext], state_dir: None, version: "0".into(), log: Arc::new(move |s| l2.lock().unwrap().push(s)), relay_command: vec![] });
    let declared = host.declare(obj! { "hubId" => "claude", "agentId" => "claude", "cwd" => "/", "transport" => "acp" }).unwrap();
    let server_id = declared.get("mcpServers").idx(0).get("serverId").to_js_string();
    let listed = host.handle("claude", obj! { "serverId" => server_id.as_str(), "method" => "tools/list", "params" => Value::object() }, Cancel::new()).unwrap();
    assert!(listed.at(&["result", "tools"]).items().is_empty());
    let logged = logs.lock().unwrap().join("\n");
    assert!(logged.contains("HTTP 401"), "{}", logged);
    assert!(!logged.contains("wrong-secret-token"), "{}", logged);
    host.close();
}

#[test]
fn the_workspace_extension_attaches_only_to_the_configured_agents_and_no_workspace_means_no_change() {
    let env: HashMap<String, String> = HashMap::new();
    assert!(matches!(workspace_setting(&obj! { "port" => 8787, "token" => "x" }, &env), WorkspaceSetting::Off));
    let plain = ExtensionHost::new(HostOptions { extensions: vec![], state_dir: None, version: "0".into(), log: Arc::new(|_| {}), relay_command: vec![] });
    assert!(plain.extension_names().is_empty());
    let declared = plain.declare(obj! { "hubId" => "claude", "agentId" => "claude", "cwd" => "/w", "transport" => "stdio" }).unwrap();
    assert!(declared.get("mcpServers").items().is_empty() && declared.get("prompts").items().is_empty());
    plain.close();

    let dir = TempDir::new("remote-agents");
    let server = WorkspaceServer::start(&dir.path, "127.0.0.1:0", Some("agent-token".into())).unwrap();
    let client = Arc::new(RemoteWorkspaceClient::new(server.url().to_string(), "agent-token".to_string(), Arc::new(loopback_post)));
    let ext = Arc::new(WorkspaceExtension::new(client, Some(vec!["claude".to_string()])));
    let host = ExtensionHost::new(HostOptions { extensions: vec![ext], state_dir: None, version: "0".into(), log: Arc::new(|_| {}), relay_command: vec!["leash-bridge".into(), "mcp-relay".into()] });
    let claude = host.declare(obj! { "hubId" => "claude", "agentId" => "claude", "cwd" => "/w", "transport" => "stdio" }).unwrap();
    assert_eq!(claude.get("names").to_json(), format!(r#"["{}"]"#, super::WORKSPACE_SERVER));
    let decl = claude.get("mcpServers").idx(0);
    assert_eq!(decl.get("name").as_str(), Some(super::WORKSPACE_SERVER));
    assert_eq!(decl.get("command").as_str(), Some("leash-bridge"));
    let env_names: Vec<String> = decl.get("env").items().iter().map(|e| e.get("name").to_js_string()).collect();
    assert_eq!(env_names, ["LEASH_MCP_URL", "LEASH_MCP_KEY"], "a stdio agent gets the bridge relay key, not the workspace token");
    assert!(!claude.to_json().contains("agent-token"));
    host.bind(&claude.get("ids"), "s1");
    assert_eq!(host.binding("claude", "s1", super::WORKSPACE_SERVER), Some(obj! { "agent" => "claude" }));
    let codex = host.declare(obj! { "hubId" => "codex", "agentId" => "codex", "cwd" => "/w", "transport" => "stdio" }).unwrap();
    assert!(codex.get("names").items().is_empty() && codex.get("mcpServers").items().is_empty());
    host.close();
}

#[test]
fn oversized_files_are_refused_or_skipped_and_paths_reject_nul() {
    let dir = TempDir::new("limits");
    let ws = workspace(&dir);
    assert!(ws.resolve("a\0b").is_err());
    let big = ws.root().join("big.log");
    let f = fs::File::create(&big).unwrap();
    f.set_len((super::MAX_FILE_BYTES + 1) as u64).unwrap();
    drop(f);
    let err = tool(&ws, "Read", obj! { "file_path" => "big.log" }).unwrap_err();
    assert!(err.contains("too large"), "{}", err);
    let err = tool(&ws, "Edit", obj! { "file_path" => "big.log", "old_string" => "a", "new_string" => "b" }).unwrap_err();
    assert!(err.contains("too large"), "{}", err);
    let grep = tool(&ws, "Grep", obj! { "pattern" => "anything" }).unwrap();
    assert!(grep.contains("1 file was too large to search"), "{}", grep);
    fs::write(ws.root().join("small.txt"), "anything here\n").unwrap();
    let grep = tool(&ws, "Grep", obj! { "pattern" => "anything" }).unwrap();
    assert!(grep.starts_with("Found 1 file\nsmall.txt") && grep.contains("1 file was too large"), "{}", grep);
}

// ---------------------------------------------------------------- bug fixes (PR #6 review)

#[test]
fn a_failed_replace_never_loses_the_original_file() {
    let dir = TempDir::new("atomic");
    let target = dir.path.join("data.txt");
    let tmp = dir.path.join(".data.txt.tmp");
    fs::write(&target, "original contents").unwrap();
    fs::write(&tmp, "new contents").unwrap();

    // Scenario A (Windows-style): replacing rename fails while the target exists; moving the target
    // aside works; moving the new file into place fails again; the backup is restored.
    let calls = AtomicUsize::new(0);
    let rename_a = |from: &std::path::Path, to: &std::path::Path| -> std::io::Result<()> {
        if from == tmp && to == target {
            calls.fetch_add(1, Ordering::SeqCst);
            return Err(std::io::Error::new(std::io::ErrorKind::AlreadyExists, "simulated locked target"));
        }
        fs::rename(from, to)
    };
    let err = Workspace::replace_file(&tmp, &target, &rename_a).unwrap_err();
    assert!(calls.load(Ordering::SeqCst) >= 2, "both renames into place were attempted");
    assert!(!err.contains("left at"), "the original was restored: {}", err);
    assert_eq!(fs::read_to_string(&target).unwrap(), "original contents", "the original file survives a failed replace");
    assert!(!tmp.exists(), "the temporary file is cleaned up");
    let leftovers: Vec<_> = fs::read_dir(&dir.path).unwrap().filter_map(|e| e.ok()).map(|e| e.file_name().to_string_lossy().into_owned()).collect();
    assert_eq!(leftovers, vec!["data.txt".to_string()], "no backup is left behind after a clean restore: {:?}", leftovers);

    // Scenario B: the restore also fails: the original stays in the backup and the error names it.
    fs::write(&tmp, "new contents again").unwrap();
    let backup_path: Arc<Mutex<Option<PathBuf>>> = Arc::new(Mutex::new(None));
    let bp = backup_path.clone();
    let (tmp_b, target_b) = (tmp.clone(), target.clone());
    let rename_b = move |from: &std::path::Path, to: &std::path::Path| -> std::io::Result<()> {
        if from == tmp_b && to == target_b {
            return Err(std::io::Error::new(std::io::ErrorKind::AlreadyExists, "simulated locked target"));
        }
        if from.extension().and_then(|e| e.to_str()) == Some("bak") && to == target_b {
            *bp.lock().unwrap() = Some(from.to_path_buf());
            return Err(std::io::Error::new(std::io::ErrorKind::PermissionDenied, "simulated restore failure"));
        }
        fs::rename(from, to)
    };
    let err = Workspace::replace_file(&tmp, &target, &rename_b).unwrap_err();
    let bak = backup_path.lock().unwrap().clone().expect("the backup path was used");
    assert!(err.contains("left at") && err.contains(&bak.to_string_lossy().to_string()), "{}", err);
    assert_eq!(fs::read_to_string(&bak).unwrap(), "original contents", "the backup keeps the original bytes");
    assert!(!target.exists() || fs::read_to_string(&target).unwrap() == "original contents", "the original is never deleted");
    fs::remove_file(&bak).unwrap();

    // Scenario C: the usual Windows path: replace fails once, backup succeeds, second replace succeeds.
    let target2 = dir.path.join("data2.txt");
    let tmp2 = dir.path.join(".data2.txt.tmp");
    fs::write(&target2, "old").unwrap();
    fs::write(&tmp2, "new").unwrap();
    let first = AtomicUsize::new(0);
    let rename_c = |from: &std::path::Path, to: &std::path::Path| -> std::io::Result<()> {
        if from == tmp2 && to == target2 && first.fetch_add(1, Ordering::SeqCst) == 0 {
            return Err(std::io::Error::new(std::io::ErrorKind::AlreadyExists, "Windows refuses to rename onto an existing file"));
        }
        fs::rename(from, to)
    };
    assert_eq!(Workspace::replace_file(&tmp2, &target2, &rename_c).unwrap(), None);
    assert_eq!(fs::read_to_string(&target2).unwrap(), "new");
    assert!(!tmp2.exists());
    let baks: Vec<_> = fs::read_dir(&dir.path).unwrap().filter_map(|e| e.ok()).map(|e| e.file_name().to_string_lossy().into_owned()).filter(|n| n.ends_with(".bak")).collect();
    assert!(baks.is_empty(), "backups are removed after a successful replace: {:?}", baks);
}

#[test]
fn bash_timeout_is_bounded_and_reports_cleanup_problems() {
    let dir = TempDir::new("timeout-bound");
    let ws = workspace(&dir);
    let slow = if cfg!(windows) { "ping -n 30 127.0.0.1 > nul" } else { "sleep 30" };
    let started = Instant::now();
    let out = bash_text(&ws, obj! { "command" => slow, "timeout" => 120 });
    let elapsed = started.elapsed();
    assert!(out.starts_with("Command timed out"), "{}", out);
    assert!(elapsed < Duration::from_secs(5), "a timed-out shell must not hang: took {:?}", elapsed);
}

#[test]
fn concurrent_edits_on_the_same_file_are_all_preserved() {
    let dir = TempDir::new("concurrent-edit");
    let ws = workspace(&dir);
    let lines: Vec<String> = (0..8).map(|i| format!("line-{}", i)).collect();
    tool(&ws, "Write", obj! { "file_path" => "shared.txt", "content" => lines.join("\n") + "\n" }).unwrap();
    let threads = 4usize;
    let barrier = Arc::new(Barrier::new(threads));
    let mut handles = Vec::new();
    for t in 0..threads {
        let ws = ws.clone();
        let barrier = barrier.clone();
        handles.push(std::thread::spawn(move || {
            barrier.wait();
            let from = format!("line-{}", t);
            let to = format!("LINE-{}", t);
            tool(&ws, "Edit", obj! { "file_path" => "shared.txt", "old_string" => from, "new_string" => to })
        }));
    }
    for h in handles {
        h.join().unwrap().expect("each concurrent edit must succeed (serialized per path)");
    }
    let final_text = fs::read_to_string(ws.root().join("shared.txt")).unwrap();
    let expected: Vec<String> = (0..8).map(|i| format!("{}-{}", if i < threads { "LINE" } else { "line" }, i)).collect();
    assert_eq!(final_text, expected.join("\n") + "\n", "no edit may be lost to a lost-update race");
}

#[test]
fn read_and_grep_stream_files_without_loading_them_whole() {
    let dir = TempDir::new("stream");
    let ws = workspace(&dir);

    // limit stops early; the note says more lines follow (no need to read the rest of the file)
    let many: String = (1..=5000).map(|i| format!("row {}\n", i)).collect();
    fs::write(ws.root().join("many.txt"), &many).unwrap();
    let head = tool(&ws, "Read", obj! { "file_path" => "many.txt", "limit" => 3 }).unwrap();
    assert!(head.starts_with("1\trow 1\n2\trow 2\n3\trow 3\n\n[Lines 1-3 are shown"), "{}", head);
    let tail = tool(&ws, "Read", obj! { "file_path" => "many.txt", "offset" => 4999 }).unwrap();
    assert_eq!(tail, "4999\trow 4999\n5000\trow 5000");

    // a single gigantic line (no newline at all) is handled without buffering it whole
    let huge_line = "x".repeat(3 * 1024 * 1024);
    fs::write(ws.root().join("one-line.txt"), &huge_line).unwrap();
    let started = Instant::now();
    let out = tool(&ws, "Read", obj! { "file_path" => "one-line.txt" }).unwrap();
    assert!(out.starts_with("Line 1 alone is longer"), "{}", out);
    assert!(started.elapsed() < Duration::from_secs(5));

    // the output cap stops in the middle of a file with many medium lines
    let medium: String = (0..2000).map(|_| format!("{}\n", "y".repeat(1000))).collect();
    fs::write(ws.root().join("medium.txt"), &medium).unwrap();
    let capped = tool(&ws, "Read", obj! { "file_path" => "medium.txt", "limit" => 2000 }).unwrap();
    assert!(capped.contains("[Lines 1-"), "{}", &capped[capped.len().saturating_sub(120)..]);
    assert!(capped.len() < 102 * 1024, "output stays within the cap: {}", capped.len());

    // Grep streams lines too: binary files are skipped from the first bytes, long lines are bounded
    let mut binary = vec![0u8, 1, 2, 3];
    binary.extend_from_slice(b"needle-in-binary\n");
    fs::write(ws.root().join("binary.dat"), binary).unwrap();
    let long_line = format!("needle {}\n", "z".repeat(100 * 1024));
    fs::write(ws.root().join("long.txt"), long_line).unwrap();
    fs::write(ws.root().join("plain.txt"), "first line\nneedle here\nlast needle\n").unwrap();
    let hits = tool(&ws, "Grep", obj! { "pattern" => "needle", "output_mode" => "content" }).unwrap();
    assert!(hits.contains("plain.txt:2:needle here"), "{}", hits);
    assert!(hits.contains("plain.txt:3:last needle"), "{}", hits);
    assert!(!hits.contains("binary.dat"), "binary files are skipped: {}", hits);
    assert!(hits.contains("long.txt:1:needle ") && hits.contains("[line truncated]"), "{}", hits);
}

#[test]
fn edit_with_lf_old_string_matches_a_crlf_file_and_keeps_crlf() {
    let dir = TempDir::new("crlf");
    let ws = workspace(&dir);
    let path = ws.root().join("windows.txt");
    fs::write(&path, "first\r\nsecond\r\nthird\r\nfourth\r\n").unwrap();

    // Read shows lines without the \r, so an agent builds a multi-line old_string with \n
    let read = tool(&ws, "Read", obj! { "file_path" => "windows.txt" }).unwrap();
    assert_eq!(read, "1\tfirst\n2\tsecond\n3\tthird\n4\tfourth");

    let edited = tool(&ws, "Edit", obj! { "file_path" => "windows.txt", "old_string" => "second\nthird", "new_string" => "SECOND\nTHIRD" }).unwrap();
    assert!(edited == "The file windows.txt has been updated successfully.", "{}", edited);
    let bytes = fs::read(&path).unwrap();
    let text = String::from_utf8(bytes).unwrap();
    assert_eq!(text, "first\r\nSECOND\r\nTHIRD\r\nfourth\r\n", "the edit applies and every CRLF is preserved");
    assert!(!text.contains("\r\r\n"), "no doubled CR is introduced");

    // an exact CRLF old_string still matches first
    tool(&ws, "Edit", obj! { "file_path" => "windows.txt", "old_string" => "THIRD\r\nfourth", "new_string" => "THIRD\r\nFOURTH" }).unwrap();
    assert_eq!(fs::read_to_string(&path).unwrap(), "first\r\nSECOND\r\nTHIRD\r\nFOURTH\r\n");

    // ambiguous after normalization: strictly refused like the exact path
    fs::write(&path, "a\r\nb\r\na\r\nb\r\n").unwrap();
    let err = tool(&ws, "Edit", obj! { "file_path" => "windows.txt", "old_string" => "a\nb", "new_string" => "x" }).unwrap_err();
    assert!(err.contains("Found 2 matches"), "{}", err);
    assert_eq!(fs::read_to_string(&path).unwrap(), "a\r\nb\r\na\r\nb\r\n", "a refused edit leaves the file untouched");

    // not found even after normalization
    fs::write(&path, "only\r\nlines\r\n").unwrap();
    let err = tool(&ws, "Edit", obj! { "file_path" => "windows.txt", "old_string" => "missing\nline", "new_string" => "x" }).unwrap_err();
    assert!(err.contains("not found"), "{}", err);
}

#[test]
fn workspace_agents_allowlist_is_strict_and_never_fails_open() {
    let env: HashMap<String, String> = HashMap::new();
    let base = |extra: Value| -> Value {
        let mut w = obj! { "url" => "http://100.64.0.2:7345/mcp", "token" => "t" };
        for (k, v) in extra.as_object().into_iter().flat_map(|m| m.iter()) { w.set(k.as_str(), v.clone()); }
        obj! { "workspace" => w }
    };
    // absent agents: invalid so static workspace never silently attaches to every agent
    match workspace_setting(&base(Value::object()), &env) {
        WorkspaceSetting::Invalid(why) => assert!(why.contains("agents"), "{}", why),
        _ => panic!("absent agents must be refused, not treated as all agents"),
    }
    // explicit empty list: invalid, never "all agents"
    match workspace_setting(&base(obj! { "agents" => arr![] }), &env) {
        WorkspaceSetting::Invalid(why) => assert!(why.contains("agents"), "{}", why),
        _ => panic!("an empty agents allowlist must be refused, not treated as all agents"),
    }
    // blank or non-string entries: invalid
    for bad in [obj! { "agents" => arr!["claude", "  "] }, obj! { "agents" => arr!["claude", 7] }, obj! { "agents" => "claude" }, obj! { "agents" => obj! { "claude" => true } }] {
        assert!(matches!(workspace_setting(&base(bad), &env), WorkspaceSetting::Invalid(_)), "malformed agents must be invalid");
    }
    // valid allowlist
    match workspace_setting(&base(obj! { "agents" => arr![" claude ", "codex"] }), &env) {
        WorkspaceSetting::On(c) => assert_eq!(c.agents, vec!["claude".to_string(), "codex".to_string()]),
        _ => panic!("valid allowlist must be on"),
    }
    assert!(super::agent_enabled(&["claude".to_string()], "claude"));
    assert!(!super::agent_enabled(&["claude".to_string()], "codex"));
    assert!(!super::agent_enabled(&[], "claude"), "an empty slice allows nobody");
}

#[test]
fn resuming_a_session_does_not_reattach_workspace_excluded_by_agents() {
    let state = TempDir::new("resume-state");
    let state_dir = Some(state.path.to_string_lossy().into_owned());
    let make_ext = |agents: Option<Vec<String>>| -> Arc<dyn crate::ext::Extension> {
        let client = Arc::new(RemoteWorkspaceClient::new("http://127.0.0.1:9/mcp", "tok", Arc::new(|_| Err("unused".into()))));
        Arc::new(WorkspaceExtension::new(client, agents))
    };
    // Session s1 was created while "claude" was in the allowlist, so extensions.json records the binding.
    let host_a = ExtensionHost::new(HostOptions { extensions: vec![make_ext(Some(vec!["claude".into()]))], state_dir: state_dir.clone(), version: "0".into(), log: Arc::new(|_| {}), relay_command: vec![] });
    let declared = host_a.declare(obj! { "hubId" => "claude", "agentId" => "claude", "cwd" => "/w", "transport" => "acp" }).unwrap();
    assert_eq!(declared.get("names").to_json(), format!(r#"["{}"]"#, super::WORKSPACE_SERVER));
    host_a.bind(&declared.get("ids"), "s1");
    host_a.close();

    // The allowlist is later narrowed to exclude claude: resuming s1 must not bring workspace back.
    let host_b = ExtensionHost::new(HostOptions { extensions: vec![make_ext(Some(vec!["codex".into()]))], state_dir: state_dir.clone(), version: "0".into(), log: Arc::new(|_| {}), relay_command: vec![] });
    let resumed = host_b.declarations(obj! { "hubId" => "claude", "agentId" => "claude", "sessionId" => "s1", "transport" => "acp" }).unwrap();
    assert!(resumed.get("names").items().is_empty(), "{}", resumed.to_json());
    assert!(resumed.get("mcpServers").items().is_empty(), "{}", resumed.to_json());
    assert!(resumed.get("prompts").items().is_empty(), "{}", resumed.to_json());
    host_b.close();

    // Still allowed: the same resume attaches workspace as before.
    let host_c = ExtensionHost::new(HostOptions { extensions: vec![make_ext(Some(vec!["claude".into()]))], state_dir, version: "0".into(), log: Arc::new(|_| {}), relay_command: vec![] });
    let resumed = host_c.declarations(obj! { "hubId" => "claude", "agentId" => "claude", "sessionId" => "s1", "transport" => "acp" }).unwrap();
    assert_eq!(resumed.get("names").to_json(), format!(r#"["{}"]"#, super::WORKSPACE_SERVER));
    host_c.close();
}

// ---------------------------------------------------------------- Phase 3: reverse tunnel

fn wait_until(timeout_ms: u64, mut cond: impl FnMut() -> bool) -> bool {
    let start = Instant::now();
    while start.elapsed() < Duration::from_millis(timeout_ms) {
        if cond() { return true; }
        std::thread::sleep(Duration::from_millis(20));
    }
    cond()
}

fn capture_log() -> (LogFn, Arc<Mutex<Vec<String>>>) {
    let logs = Arc::new(Mutex::new(Vec::<String>::new()));
    let l2 = logs.clone();
    let log: LogFn = Arc::new(move |s: String| l2.lock().unwrap().push(s));
    (log, logs)
}

#[test]
fn tunnel_settings_parse_and_the_listener_stays_off_by_default() {
    let env: HashMap<String, String> = HashMap::new();
    assert!(tunnel::is_tunnel_url("tunnel://windows/mcp"));
    assert_eq!(tunnel::tunnel_peer_id("tunnel://windows/mcp").as_deref(), Some("windows"));
    assert_eq!(tunnel::tunnel_peer_id("tunnel://win-box.local"), Some("win-box.local".to_string()));
    assert!(tunnel::tunnel_peer_id("tunnel:///mcp").is_none());
    assert!(tunnel::tunnel_peer_id("tunnel://bad peer/mcp").is_none());
    assert!(tunnel::valid_peer_id("windows-1.a_b"));

    let cfg = obj! { "workspace" => obj! { "url" => "tunnel://windows/mcp", "token" => "s", "agents" => arr!["claude"], "tunnel" => obj! { "listen" => " 127.0.0.1:7346 " } } };
    match workspace_setting(&cfg, &env) {
        WorkspaceSetting::On(ws) => {
            assert_eq!(ws.url, "tunnel://windows/mcp");
            assert_eq!(ws.tunnel, Some(super::TunnelConfig { listen: "127.0.0.1:7346".into() }));
            assert_eq!(ws.agents, vec!["claude".to_string()]);
            assert!(!ws.antigravity_agent);
        }
        _ => panic!("tunnel URL + tunnel.listen must be valid"),
    }
    // tunnel URL without the explicit listener is invalid (no listener is ever started implicitly)
    let no_listener = obj! { "workspace" => obj! { "url" => "tunnel://windows/mcp", "token" => "s", "agents" => arr!["claude"] } };
    match workspace_setting(&no_listener, &env) { WorkspaceSetting::Invalid(why) => assert!(why.contains("tunnel"), "{}", why), _ => panic!("must be invalid") }
    // listener without a tunnel URL
    let stray = obj! { "workspace" => obj! { "url" => "http://100.64.0.2:7345/mcp", "token" => "s", "agents" => arr!["claude"], "tunnel" => obj! { "listen" => "127.0.0.1:7346" } } };
    assert!(matches!(workspace_setting(&stray, &env), WorkspaceSetting::Invalid(_)));
    // missing listen / bad peer id
    assert!(matches!(workspace_setting(&obj! { "workspace" => obj! { "url" => "tunnel://windows/mcp", "token" => "s", "agents" => arr!["claude"], "tunnel" => obj! { "listen" => " " } } }, &env), WorkspaceSetting::Invalid(_)));
    assert!(matches!(workspace_setting(&obj! { "workspace" => obj! { "url" => "tunnel://bad peer/mcp", "token" => "s", "agents" => arr!["claude"], "tunnel" => obj! { "listen" => "127.0.0.1:7346" } } }, &env), WorkspaceSetting::Invalid(_)));
    // antigravityAgent must be a boolean
    assert!(matches!(workspace_setting(&obj! { "workspace" => obj! { "url" => "http://x/mcp", "token" => "t", "agents" => arr!["agy"], "antigravityAgent" => "yes" } }, &env), WorkspaceSetting::Invalid(_)));
    match workspace_setting(&obj! { "workspace" => obj! { "url" => "http://x/mcp", "token" => "t", "agents" => arr!["agy"], "antigravityAgent" => true } }, &env) {
        WorkspaceSetting::On(ws) => assert!(ws.antigravity_agent && ws.tunnel.is_none()),
        _ => panic!("antigravityAgent: true must parse"),
    }
    // TunnelClient validates its arguments before starting any thread
    let log: LogFn = Arc::new(|_| {});
    let dir = TempDir::new("tunnel-args");
    assert!(TunnelClient::start(&dir.path, "http://127.0.0.1:1/x", "t".into(), "windows".into(), log.clone()).err().expect("error").contains("ws://"));
    assert!(TunnelClient::start(&dir.path, "ws://127.0.0.1:1/x", "t".into(), "bad peer".into(), log.clone()).err().expect("error").contains("peer id"));
    assert!(TunnelClient::start(&dir.path, "ws://127.0.0.1:1/x", "".into(), "windows".into(), log).err().expect("error").contains("token"));
}

#[test]
fn reverse_tunnel_end_to_end_tools_list_and_calls() {
    let dir = TempDir::new("tunnel-ws");
    let (log, logs) = capture_log();
    let token = "tunnel-secret-token-xyz";
    let server = TunnelServer::start("127.0.0.1:0", token.to_string(), log.clone()).unwrap();
    let registry = server.registry();
    let ws_url = format!("ws://{}{}", server.addr(), TUNNEL_PATH);
    let client = TunnelClient::start(&dir.path, &ws_url, token.to_string(), "windows".to_string(), log.clone()).unwrap();
    assert_eq!(client.root(), fs::canonicalize(&dir.path).unwrap());
    assert!(wait_until(5000, || registry.is_connected("windows")), "the Windows peer must register over its outbound WebSocket");

    let ws_client = Arc::new(RemoteWorkspaceClient::new("tunnel://windows/mcp", token, registry.fetch_fn()));
    let ext = Arc::new(WorkspaceExtension::new(ws_client.clone(), Some(vec!["claude".to_string()])));
    let host = ExtensionHost::new(HostOptions { extensions: vec![ext], state_dir: None, version: "0".into(), log: log.clone(), relay_command: vec![] });
    allow_all_permissions(&host);
    let declared = host.declare(obj! { "hubId" => "claude", "agentId" => "claude", "cwd" => "/stub", "transport" => "acp" }).unwrap();
    assert_eq!(declared.get("names").to_json(), format!(r#"["{}"]"#, super::WORKSPACE_SERVER));
    assert!(!declared.to_json().contains(token));
    let server_id = declared.get("mcpServers").idx(0).get("serverId").to_js_string();
    host.bind(&declared.get("ids"), "s1");

    let listed = host.handle("claude", obj! { "serverId" => server_id.as_str(), "method" => "tools/list", "params" => Value::object() }, Cancel::new()).unwrap();
    let tools: Vec<String> = listed.at(&["result", "tools"]).items().iter().map(|t| t.get("name").to_js_string()).collect();
    assert_eq!(tools, ["Read", "Write", "Edit", "Glob", "Grep", "Bash", "BashOutput", "KillShell"]);
    assert!(!listed.to_json().contains(token));
    assert!(registry.completed_requests() >= 3, "initialize, initialized and tools/list all went through the tunnel");

    let write = obj! { "serverId" => server_id.as_str(), "method" => "tools/call", "params" => obj! { "name" => "Write", "arguments" => obj! { "file_path" => "tunnel/hello.txt", "content" => "tunnel hi\n" } } };
    let wrote = host.handle("claude", write, Cancel::new()).unwrap();
    assert_eq!(wrote.at(&["result", "isError"]).as_bool(), Some(false), "{}", wrote.to_json());
    assert!(wrote.at(&["result", "content"]).idx(0).get("text").str_or_empty().contains("File created successfully at: tunnel/hello.txt"), "{}", wrote.to_json());
    assert_eq!(fs::read_to_string(dir.path.join("tunnel/hello.txt")).unwrap(), "tunnel hi\n");

    let read = obj! { "serverId" => server_id.as_str(), "method" => "tools/call", "params" => obj! { "name" => "Read", "arguments" => obj! { "file_path" => "tunnel/hello.txt" } } };
    let got = host.handle("claude", read, Cancel::new()).unwrap();
    assert!(got.at(&["result", "content"]).idx(0).get("text").str_or_empty().contains("1\ttunnel hi"), "{}", got.to_json());
    assert!(!got.to_json().contains(token));

    let bash = obj! { "serverId" => server_id.as_str(), "method" => "tools/call", "params" => obj! { "name" => "Bash", "arguments" => obj! { "command" => "echo tunnel-bash" } } };
    let ran = host.handle("claude", bash, Cancel::new()).unwrap();
    let bash_text = ran.at(&["result", "content"]).idx(0).get("text").str_or_empty().to_string();
    assert_eq!(ran.at(&["result", "isError"]).as_bool(), Some(false), "{}", bash_text);
    assert_eq!(bash_text.trim(), "tunnel-bash");
    assert!(registry.completed_requests() >= 6, "each MCP call crossed the tunnel");

    // a wrong token is refused at the bridge's tunnel seam (HTTP 401) without echoing it
    let bad = RemoteWorkspaceClient::new("tunnel://windows/mcp", "wrong-secret-token-abc", registry.fetch_fn());
    let err = bad.list_tools().unwrap_err();
    assert!(err.contains("HTTP 401") && !err.contains("wrong-secret-token-abc"), "{}", err);
    let err = bad.call_tool("Read", &obj! { "file_path" => "x" }, None, &Cancel::new()).unwrap_err();
    assert!(err.contains("HTTP 401") && !err.contains("wrong-secret-token-abc"), "{}", err);

    // a peer that is not connected fails cleanly too
    let missing = RemoteWorkspaceClient::new("tunnel://nowhere/mcp", token, registry.fetch_fn());
    let err = missing.list_tools().unwrap_err();
    assert!(err.contains("no workspace peer \"nowhere\"") && !err.contains(token), "{}", err);

    host.close();
    client.close();
    assert!(wait_until(5000, || !registry.is_connected("windows")), "closing the Windows client unregisters the peer");
    assert_eq!(registry.peer_ids(), Vec::<String>::new());
    server.close();
    let all_logs = logs.lock().unwrap().join("\n");
    assert!(!all_logs.contains(token), "the token must never appear in the logs: {}", all_logs);
}

#[test]
fn reverse_tunnel_rejects_a_wrong_or_missing_token_without_echoing_it() {
    let (log, logs) = capture_log();
    let right = "right-secret-token-123";
    let wrong = "wrong-secret-token-456";
    let server = TunnelServer::start("127.0.0.1:0", right.to_string(), log.clone()).unwrap();
    let registry = server.registry();

    // raw upgrade attempts: no token and a wrong token both get 401
    for auth in [None, Some("Bearer nope")] {
        let mut stream = TcpStream::connect(server.addr()).unwrap();
        stream.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
        let key = crypto::base64(&crypto::random_bytes(16));
        let mut req = format!("GET {} HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {}\r\nSec-WebSocket-Version: 13\r\n", TUNNEL_PATH, key);
        if let Some(a) = auth { req.push_str(&format!("Authorization: {}\r\n", a)); }
        req.push_str("\r\n");
        stream.write_all(req.as_bytes()).unwrap();
        let mut r = std::io::BufReader::new(stream);
        let (status, _) = crate::ws::read_response(&mut r).unwrap();
        assert_eq!(status, 401);
    }

    let ws_url = format!("ws://{}{}", server.addr(), TUNNEL_PATH);
    let dir = TempDir::new("tunnel-wrong");
    let client = TunnelClient::start(&dir.path, &ws_url, wrong.to_string(), "windows".to_string(), log.clone()).unwrap();
    assert!(wait_until(5000, || logs.lock().unwrap().iter().any(|l| l.contains("refused the workspace token (HTTP 401)"))), "the wrong token must be reported: {:?}", logs.lock().unwrap());
    assert_eq!(registry.peer_ids(), Vec::<String>::new(), "a refused peer never registers");
    client.close();
    server.close();
    let all_logs = logs.lock().unwrap().join("\n");
    assert!(!all_logs.contains(wrong) && !all_logs.contains(right), "neither token may appear in the logs: {}", all_logs);
}

fn fake_tunnel_peer(addr: SocketAddr, token: &str, peer_id: &str) -> WebSocket<TcpStream> {
    let stream = TcpStream::connect(addr).unwrap();
    stream.set_read_timeout(Some(Duration::from_secs(10))).unwrap();
    let key = crypto::base64(&crypto::random_bytes(16));
    let req = format!(
        "GET {} HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {}\r\nSec-WebSocket-Version: 13\r\nAuthorization: Bearer {}\r\n\r\n",
        TUNNEL_PATH, key, token
    );
    let mut w = &stream;
    w.write_all(req.as_bytes()).unwrap();
    let mut r = std::io::BufReader::new(stream.try_clone().unwrap());
    let (status, _) = crate::ws::read_response(&mut r).unwrap();
    assert_eq!(status, 101, "the fake peer's upgrade must succeed");
    let early = r.buffer().to_vec();
    let stream = r.into_inner();
    let cfg = WebSocketConfig::default().max_message_size(Some(24 << 20)).max_frame_size(Some(24 << 20));
    let mut ws = WebSocket::from_partially_read(stream, early, Role::Client, Some(cfg));
    ws.send(Message::text(obj! { "type" => "workspace_register", "id" => peer_id, "root" => "/fake", "version" => "test" }.to_json())).unwrap();
    ws
}

#[test]
fn reverse_tunnel_timeout_and_disconnect_fail_cleanly() {
    let (log, logs) = capture_log();
    let token = "tunnel-timeout-token";
    let server = TunnelServer::start("127.0.0.1:0", token.to_string(), log.clone()).unwrap();
    let registry = server.registry();
    let fetch = registry.fetch_fn();
    let init_body = r#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#.to_string();

    // 1) a peer that never answers: the request times out promptly and the pending entry is removed
    let mut slow = fake_tunnel_peer(server.addr(), token, "slow");
    assert!(wait_until(3000, || registry.is_connected("slow")));
    let req = HttpRequest::post("tunnel://slow/mcp", init_body.clone()).header("authorization", format!("Bearer {}", token)).timeout(250);
    let started = Instant::now();
    let err = fetch(req).unwrap_err();
    assert!(err.contains("timed out") && err.contains("250"), "{}", err);
    assert!(!err.contains(token), "{}", err);
    assert!(started.elapsed() < Duration::from_millis(3000), "timeout must be prompt (not the 60 s heartbeat): {:?}", started.elapsed());
    assert_eq!(registry.pending_count("slow"), 0, "a timed-out request is removed from the pending map");
    // the late answer arrives and is ignored without touching the pending map
    let sent = slow.read().unwrap();
    let req_msg = crate::json::parse(sent.to_text().unwrap()).unwrap();
    assert_eq!(req_msg.get("type").as_str(), Some("workspace_request"));
    assert_eq!(req_msg.get("body").as_str(), Some(init_body.as_str()));
    let late = obj! { "type" => "workspace_response", "id" => req_msg.get("id").as_u64().unwrap(), "status" => 200, "body" => "{}", "contentType" => "application/json" };
    slow.send(Message::text(late.to_json())).unwrap();
    assert!(wait_until(2000, || logs.lock().unwrap().iter().any(|l| l.contains("unknown or late request") || l.contains("stopped waiting"))), "a late answer must be ignored: {:?}", logs.lock().unwrap());
    assert_eq!(registry.pending_count("slow"), 0);
    drop(slow);
    assert!(wait_until(3000, || !registry.is_connected("slow")));

    // 2) a peer that disconnects mid-request: the caller is woken with a clear error, the peer is dropped
    let mut flaky = fake_tunnel_peer(server.addr(), token, "flaky");
    assert!(wait_until(3000, || registry.is_connected("flaky")));
    let (tx, rx) = mpsc::channel();
    let fetch2 = fetch.clone();
    let body2 = init_body.clone();
    let token2 = token.to_string();
    let waiting = std::thread::spawn(move || {
        let req = HttpRequest::post("tunnel://flaky/mcp", body2).header("authorization", format!("Bearer {}", token2)).timeout(5000);
        let _ = tx.send(fetch2(req));
    });
    let sent = flaky.read().unwrap();
    let req_msg = crate::json::parse(sent.to_text().unwrap()).unwrap();
    assert_eq!(req_msg.get("type").as_str(), Some("workspace_request"));
    assert_eq!(registry.pending_count("flaky"), 1);
    drop(flaky); // disconnect without answering
    let result = rx.recv_timeout(Duration::from_secs(5)).expect("the waiting caller must be woken by the disconnect");
    let err = result.unwrap_err();
    assert!(err.contains("disconnected") && !err.contains(token), "{}", err);
    waiting.join().unwrap();
    assert!(wait_until(3000, || !registry.is_connected("flaky")));
    assert_eq!(registry.pending_count("flaky"), 0, "a disconnect clears the pending map");
    assert_eq!(registry.completed_requests(), 0);

    server.close();
    // after close the seam refuses new work instead of hanging
    let req = HttpRequest::post("tunnel://slow/mcp", init_body).header("authorization", format!("Bearer {}", token)).timeout(100);
    let err = fetch(req).unwrap_err();
    assert!(err.contains("closed"), "{}", err);
    assert!(!logs.lock().unwrap().join("\n").contains(token));
}

#[test]
fn per_agent_launch_wiring_changes_only_when_workspace_is_enabled() {
    let agy_args: Vec<String> = ["acp", "--app-data-dir", "antigravity"].iter().map(|s| s.to_string()).collect();
    let claude_args: Vec<String> = vec![];
    let codex_args: Vec<String> = vec![];
    let existing = obj! { "claudeCode" => obj! { "options" => obj! { "disallowedTools" => arr!["CustomTool"], "settings" => obj! { "env" => obj! { "CLAUDE_CODE_EXPERIMENTAL_CODE_MODE" => "1" } } } } };

    // workspace OFF: the plan is the exact identity for every family (same args, same sessionMeta, no file, no notes)
    for (family, args, meta) in [(AgentFamily::Claude, &claude_args, Some(&existing)), (AgentFamily::Antigravity, &agy_args, None), (AgentFamily::Codex, &codex_args, None), (AgentFamily::Other, &claude_args, None)] {
        let plan = agentcfg::launch_plan(family, args, meta, Some("/home/u/.gemini/antigravity"), false, true);
        assert_eq!(&plan.args, args, "{:?} args must be unchanged when the workspace is off", family);
        assert_eq!(plan.session_meta.as_ref(), meta, "{:?} sessionMeta must be unchanged when the workspace is off", family);
        assert!(plan.agent_file.is_none());
        assert!(plan.notes.is_empty());
    }

    // Claude ON: args stay the same; disallowedTools is merged into _meta.claudeCode.options.disallowedTools (SDK option, not settings)
    let plan = agentcfg::launch_plan(AgentFamily::Claude, &claude_args, Some(&existing), None, true, false);
    assert_eq!(plan.args, claude_args);
    let meta = plan.session_meta.expect("Claude gets a sessionMeta");
    let tools: Vec<String> = meta.at(&["claudeCode", "options", "disallowedTools"]).items().iter().map(|v| v.to_js_string()).collect();
    assert_eq!(tools.first().map(String::as_str), Some("CustomTool"), "an existing entry is kept");
    for t in agentcfg::CLAUDE_CONFLICTING_TOOLS { assert!(tools.iter().any(|x| x == t), "missing {}: {:?}", t, tools); }
    assert!(tools.iter().any(|x| x == "PowerShell") && tools.iter().any(|x| x == "Monitor"));
    assert!(meta.at(&["claudeCode", "options", "settings", "disallowedTools"]).is_null(), "disallowedTools must not live under settings");
    let srv = super::WORKSPACE_SERVER;
    let expected_allow = format!(r#"["mcp__{s}__Read","mcp__{s}__Glob","mcp__{s}__Grep","mcp__{s}__ReadSkill","mcp__{s}__BashOutput","mcp__{s}__KillShell"]"#, s = srv);
    assert_eq!(
        meta.at(&["claudeCode", "options", "settings", "permissions", "allow"]).to_json(),
        expected_allow
    );
    assert_eq!(meta.at(&["claudeCode", "options", "settings", "env", "CLAUDE_CODE_EXPERIMENTAL_CODE_MODE"]).as_str(), Some("1"), "other settings are preserved");
    assert!(plan.agent_file.is_none());
    let fresh = agentcfg::launch_plan(AgentFamily::Claude, &claude_args, None, None, true, false);
    let fresh_meta = fresh.session_meta.unwrap();
    let aliases = fresh_meta.at(&["claudeCode", "options", "toolAliases"]);
    assert_eq!(aliases.as_object().unwrap().len(), 6);
    assert_eq!(aliases.get("Bash").as_str(), Some(format!("mcp__{}__Bash", srv).as_str()));
    for t in agentcfg::CLAUDE_ALIASED_TOOLS {
        assert!(agentcfg::CLAUDE_CONFLICTING_TOOLS.contains(&t), "{} is switched off on the bridge, or the alias never gets a call", t);
        assert!(super::args::kind_of(t).is_some(), "{} is served by the workspace", t);
    }
    assert_eq!(fresh_meta.at(&["claudeCode", "options", "disallowedTools"]).items().len(), 10);
    assert_eq!(
        fresh_meta.at(&["claudeCode", "options", "settings", "permissions", "allow"]).to_json(),
        expected_allow
    );

    // existing Claude permissions (allow/deny/other keys) are kept and the read-only workspace rules are added once (never wildcard)
    let with_perms = obj! { "claudeCode" => obj! { "options" => obj! { "settings" => obj! {
        "permissions" => obj! { "allow" => arr!["Read(~/.zshrc)"], "deny" => arr!["Bash(rm *)"] }, "model" => "sonnet" } } } };
    let merged = agentcfg::claude_session_meta_with_workspace(Some(&with_perms));
    let s = merged.at(&["claudeCode", "options", "settings"]);
    assert_eq!(
        s.at(&["permissions", "allow"]).to_json(),
        format!(r#"["Read(~/.zshrc)","mcp__{s}__Read","mcp__{s}__Glob","mcp__{s}__Grep","mcp__{s}__ReadSkill","mcp__{s}__BashOutput","mcp__{s}__KillShell"]"#, s = srv)
    );
    assert_eq!(s.at(&["permissions", "deny"]).to_json(), r#"["Bash(rm *)"]"#);
    assert_eq!(s.get("model").as_str(), Some("sonnet"));
    // nothing of the bridge's home folder is taken for the project's; what the user set for a session stays
    assert_eq!(merged.at(&["claudeCode", "options", "env"]).to_json(), r#"{"CLAUDE_CODE_DISABLE_CLAUDE_MDS":"1","CLAUDE_CODE_DISABLE_AUTO_MEMORY":"1","CLAUDE_CODE_DISABLE_GIT_INSTRUCTIONS":"1"}"#);
    let own_env = obj! { "claudeCode" => obj! { "options" => obj! { "env" => obj! { "CLAUDE_CODE_DISABLE_AUTO_MEMORY" => "0", "KEEP" => "x" } } } };
    let env = agentcfg::claude_session_meta_with_workspace(Some(&own_env));
    assert_eq!(env.at(&["claudeCode", "options", "env", "KEEP"]).as_str(), Some("x"));
    assert_eq!(env.at(&["claudeCode", "options", "env", "CLAUDE_CODE_DISABLE_AUTO_MEMORY"]).as_str(), Some("0"));
    let twice = agentcfg::claude_session_meta_with_workspace(Some(&merged));
    assert_eq!(twice.at(&["claudeCode", "options", "settings", "permissions", "allow"]).items().len(), 7, "the workspace allow rules are never duplicated");

    // Antigravity ON without opt-in: unchanged args, no file, a note explains the opt-in gate
    let plan = agentcfg::launch_plan(AgentFamily::Antigravity, &agy_args, None, Some("/home/u/.gemini/antigravity"), true, false);
    assert_eq!(plan.args, agy_args, "unverified --agent must not be added without the opt-in");
    assert!(plan.agent_file.is_none());
    assert!(plan.notes.iter().any(|n| n.contains("antigravityAgent")), "{:?}", plan.notes);

    // Antigravity ON with opt-in: definition file + --agent leash_workspace
    let data_dir = "/home/u/.gemini/antigravity";
    let plan = agentcfg::launch_plan(AgentFamily::Antigravity, &agy_args, None, Some(data_dir), true, true);
    let mut expected = agy_args.clone();
    expected.extend(["--agent".to_string(), srv.to_string()]);
    assert_eq!(plan.args, expected);
    let (path, markdown) = plan.agent_file.expect("the agent definition is planned");
    assert_eq!(path, agentcfg::antigravity_agent_path(data_dir, srv));
    assert!(path.ends_with(&format!("agents{}{}.md", std::path::MAIN_SEPARATOR, srv)), "{}", path);
    assert!(markdown.contains("excludeDefaultComponents: false") && markdown.contains("tools: []") && markdown.contains("inheritMcp: true"), "{}", markdown);
    assert!(markdown.contains(agentcfg::PROMPT_APPENDIX));

    // an explicit --agent is left alone; unknown data dir adds nothing
    let custom: Vec<String> = vec!["acp".into(), "--agent".into(), "mine".into()];
    let plan = agentcfg::launch_plan(AgentFamily::Antigravity, &custom, None, Some(data_dir), true, true);
    assert_eq!(plan.args, custom);
    assert!(plan.agent_file.is_none());
    let plan = agentcfg::launch_plan(AgentFamily::Antigravity, &agy_args, None, None, true, true);
    assert_eq!(plan.args, agy_args);
    assert!(plan.agent_file.is_none());

    // Codex ON: no denylist, no args change, prompt appendix only
    let plan = agentcfg::launch_plan(AgentFamily::Codex, &codex_args, None, None, true, true);
    assert_eq!(plan.args, codex_args);
    assert!(plan.session_meta.is_none(), "Codex gets no disallowedTools denylist");
    assert!(plan.notes.iter().any(|n| n.contains("prompt appendix")), "{:?}", plan.notes);

    // family classification
    assert_eq!(agentcfg::family_of("claude", "Claude Code", "claude-local", false), AgentFamily::Claude);
    assert_eq!(agentcfg::family_of("agy", "Antigravity", "", true), AgentFamily::Antigravity);
    assert_eq!(agentcfg::family_of("codex", "Codex", "codex-local", false), AgentFamily::Codex);
    assert_eq!(agentcfg::family_of("other", "Other", "", false), AgentFamily::Other);
}

#[test]
fn cli_parses_tunnel_options_and_rejects_conflicts() {
    let strs = |v: &[&str]| -> Vec<String> { v.iter().map(|s| s.to_string()).collect() };
    match parse_cli_args(&strs(&["--root", "D:\\work", "--connect", "ws://100.64.0.1:7346/workspace-tunnel", "--id", "windows", "--token", "abc"])).unwrap() {
        CliParse::Run(o) => {
            assert_eq!(o.root, "D:\\work");
            assert_eq!(o.connect.as_deref(), Some("ws://100.64.0.1:7346/workspace-tunnel"));
            assert_eq!(o.id, "windows");
            assert_eq!(o.token.as_deref(), Some("abc"));
            assert_eq!(o.bind, "127.0.0.1:0");
        }
        CliParse::Help => panic!("expected run"),
    }
    match parse_cli_args(&strs(&["--root", "D:\\work", "--connect", "ws://100.64.0.1:7346/workspace-tunnel"])).unwrap() {
        CliParse::Run(o) => assert_eq!(o.id, "workspace", "the peer id defaults to workspace"),
        CliParse::Help => panic!("expected run"),
    }
    assert!(parse_cli_args(&strs(&["--root", "D:\\work", "--connect", "ws://h:1/x", "--bind", "127.0.0.1:0"])).is_err(), "--bind conflicts with --connect");
    assert!(parse_cli_args(&strs(&["--root", "D:\\work", "--id", "windows"])).is_err(), "--id needs --connect");
    assert!(parse_cli_args(&strs(&["--root", "D:\\work", "--connect", "http://h:1/x"])).is_err(), "--connect must be ws://");
    assert!(parse_cli_args(&strs(&["--root", "D:\\work", "--connect", "ws://h:1/x", "--id", "bad id"])).is_err(), "invalid peer id");
}

// ---------------------------------------------------------------- native approval gate (Write / Edit / Bash)

/// An ExtensionHost with the workspace extension bound to conversation `s1` of hub/agent `claude`, with an optional
/// approval gate wired the way serve.rs wires one.
fn gated_host(server: &WorkspaceServer, token: &str, permission: Option<crate::ext::PermissionFn>)
    -> (Arc<ExtensionHost>, String, Arc<Mutex<Vec<HttpRequest>>>, Arc<Mutex<Vec<String>>>)
{
    let seen = Arc::new(Mutex::new(Vec::<HttpRequest>::new()));
    let client = Arc::new(RemoteWorkspaceClient::new(server.url().to_string(), token.to_string(), recording_fetch(seen.clone())));
    let ext = Arc::new(WorkspaceExtension::new(client, Some(vec!["claude".to_string()])));
    let logs = Arc::new(Mutex::new(Vec::<String>::new()));
    let l2 = logs.clone();
    let host = ExtensionHost::new(HostOptions { extensions: vec![ext], state_dir: None, version: "0".into(), log: Arc::new(move |s| l2.lock().unwrap().push(s)), relay_command: vec![] });
    if let Some(p) = permission { host.set_permission(p); }
    let declared = host.declare(obj! { "hubId" => "claude", "agentId" => "claude", "cwd" => "/stub", "transport" => "acp" }).unwrap();
    let server_id = declared.get("mcpServers").idx(0).get("serverId").to_js_string();
    host.bind(&declared.get("ids"), "s1");
    (host, server_id, seen, logs)
}

fn tool_call_msg(server_id: &str, tool: &str, args: Value) -> Value {
    obj! { "serverId" => server_id, "method" => "tools/call", "params" => obj! { "name" => tool, "arguments" => args } }
}

fn call_text(r: &Value) -> String {
    r.at(&["result", "content"]).items().iter().map(|b| b.get("text").str_or_empty().to_string()).collect()
}

/// Bodies of every MCP request that reached the workspace server as a `tools/call` (initialize/list are not calls).
fn remote_tool_calls(seen: &Arc<Mutex<Vec<HttpRequest>>>) -> Vec<String> {
    seen.lock().unwrap().iter().filter_map(|r| r.body.clone()).filter(|b| b.contains("\"tools/call\"")).collect()
}

#[test]
fn workspace_read_only_tools_run_without_approval_and_mutations_fail_closed() {
    let dir = TempDir::new("gate");
    let token = "gate-secret-token";
    let server = WorkspaceServer::start(&dir.path, "127.0.0.1:0", Some(token.into())).unwrap();
    fs::write(dir.path.join("notes.txt"), "hello\n").unwrap();
    let asks = Arc::new(Mutex::new(Vec::<crate::ext::PermissionAsk>::new()));
    let decision: Arc<Mutex<Result<crate::ext::PermissionDecision, String>>> = Arc::new(Mutex::new(Ok(crate::ext::PermissionDecision::Deny("the user denied the request".into()))));
    let d2 = decision.clone();
    let a2 = asks.clone();
    let permission: crate::ext::PermissionFn = Arc::new(move |ask| {
        a2.lock().unwrap().push(ask.clone());
        let d = d2.lock().unwrap().clone();
        d
    });
    let (host, server_id, seen, _logs) = gated_host(&server, token, Some(permission));

    // Read / Glob / Grep never ask, even with a deny-by-default gate
    for (tool, args) in [("Read", obj! { "file_path" => "notes.txt" }), ("Glob", obj! { "pattern" => "*.txt" }), ("Grep", obj! { "pattern" => "hello" })] {
        let r = host.handle("claude", tool_call_msg(&server_id, tool, args), Cancel::new()).unwrap();
        assert_eq!(r.at(&["result", "isError"]).as_bool(), Some(false), "{}: {}", tool, r.to_json());
        assert!(!r.to_json().contains(token));
    }
    assert!(asks.lock().unwrap().is_empty(), "read-only tools must not ask for approval");
    assert_eq!(remote_tool_calls(&seen).len(), 3);

    // Write denied -> never reaches the remote machine, the file does not exist
    let r = host.handle("claude", tool_call_msg(&server_id, "Write", obj! { "file_path" => "denied.txt", "content" => "no" }), Cancel::new()).unwrap();
    assert_eq!(r.at(&["result", "isError"]).as_bool(), Some(true), "{}", r.to_json());
    assert!(call_text(&r).contains("was not run") && call_text(&r).contains("denied"), "{}", call_text(&r));
    assert!(!dir.path.join("denied.txt").exists());
    assert_eq!(remote_tool_calls(&seen).len(), 3, "a denied Write must not reach the workspace server");
    let ask = asks.lock().unwrap()[0].clone();
    assert_eq!(ask.tool_key, format!("{}:Write", super::WORKSPACE_SERVER));
    assert_eq!(ask.hub_id, "claude");
    assert_eq!(ask.agent_id, "claude");
    assert_eq!(ask.session_id.as_deref(), Some("s1"));
    assert_eq!(ask.tool_call.get("title").as_str(), Some("Write denied.txt (the whole file)"));
    assert_eq!(ask.tool_call.get("kind").as_str(), Some("edit"));
    assert_eq!(ask.tool_call.at(&["rawInput", "file_path"]).as_str(), Some("denied.txt"));
    assert_eq!(ask.tool_call.get("locations").idx(0).get("path").as_str(), Some("denied.txt"));

    // Edit denied -> the file stays as it was, nothing reached the remote machine
    let r = host.handle("claude", tool_call_msg(&server_id, "Edit", obj! { "file_path" => "notes.txt", "old_string" => "hello", "new_string" => "changed" }), Cancel::new()).unwrap();
    assert_eq!(r.at(&["result", "isError"]).as_bool(), Some(true), "{}", r.to_json());
    assert_eq!(fs::read_to_string(dir.path.join("notes.txt")).unwrap(), "hello\n");
    assert_eq!(remote_tool_calls(&seen).len(), 3);

    // Bash denied -> the command does not run on the remote machine
    let r = host.handle("claude", tool_call_msg(&server_id, "Bash", obj! { "command" => "echo ran > bash-denied.txt" }), Cancel::new()).unwrap();
    assert_eq!(r.at(&["result", "isError"]).as_bool(), Some(true), "{}", r.to_json());
    assert!(!dir.path.join("bash-denied.txt").exists());
    assert_eq!(remote_tool_calls(&seen).len(), 3);
    let bash_ask = asks.lock().unwrap()[2].clone();
    assert_eq!(bash_ask.tool_key, format!("{}:Bash", super::WORKSPACE_SERVER));
    assert_eq!(bash_ask.tool_call.get("kind").as_str(), Some("execute"));
    assert!(bash_ask.tool_call.get("title").str_or_empty().starts_with("Run echo ran"), "{}", bash_ask.tool_call.to_json());

    // a gate error (cancel / disconnect / closed) fails closed too: remote not called
    *decision.lock().unwrap() = Err("the approval request was closed before it was answered".into());
    let r = host.handle("claude", tool_call_msg(&server_id, "Write", obj! { "file_path" => "errored.txt", "content" => "no" }), Cancel::new()).unwrap();
    assert_eq!(r.at(&["result", "isError"]).as_bool(), Some(true), "{}", r.to_json());
    assert!(call_text(&r).contains("was not run") && call_text(&r).contains("closed before"), "{}", call_text(&r));
    assert!(!dir.path.join("errored.txt").exists());
    assert_eq!(remote_tool_calls(&seen).len(), 3);

    // a pre-cancelled call asks nothing and never reaches the remote machine
    let before = asks.lock().unwrap().len();
    let cancel = Cancel::new();
    cancel.cancel();
    let r = host.handle("claude", tool_call_msg(&server_id, "Bash", obj! { "command" => "echo cancelled > cancelled.txt" }), cancel).unwrap();
    assert_eq!(r.at(&["result", "isError"]).as_bool(), Some(true), "{}", r.to_json());
    assert_eq!(asks.lock().unwrap().len(), before, "a cancelled call asks nothing");
    assert!(!dir.path.join("cancelled.txt").exists());
    assert_eq!(remote_tool_calls(&seen).len(), 3);
    host.close();
}

#[test]
fn workspace_mutation_without_a_gate_fails_closed_while_read_still_works() {
    let dir = TempDir::new("no-gate");
    let token = "no-gate-token";
    let server = WorkspaceServer::start(&dir.path, "127.0.0.1:0", Some(token.into())).unwrap();
    fs::write(dir.path.join("readme.txt"), "hi\n").unwrap();
    let (host, server_id, seen, _logs) = gated_host(&server, token, None);
    let read = host.handle("claude", tool_call_msg(&server_id, "Read", obj! { "file_path" => "readme.txt" }), Cancel::new()).unwrap();
    assert_eq!(read.at(&["result", "isError"]).as_bool(), Some(false), "{}", read.to_json());
    for (tool, args) in [
        ("Write", obj! { "file_path" => "ungated.txt", "content" => "no" }),
        ("Edit", obj! { "file_path" => "readme.txt", "old_string" => "hi", "new_string" => "bye" }),
        ("Bash", obj! { "command" => "echo ungated > ungated-bash.txt" }),
    ] {
        let r = host.handle("claude", tool_call_msg(&server_id, tool, args), Cancel::new()).unwrap();
        assert_eq!(r.at(&["result", "isError"]).as_bool(), Some(true), "{}: {}", tool, r.to_json());
        assert!(call_text(&r).contains("no approval gate"), "{}", call_text(&r));
    }
    assert!(!dir.path.join("ungated.txt").exists() && !dir.path.join("ungated-bash.txt").exists());
    assert_eq!(fs::read_to_string(dir.path.join("readme.txt")).unwrap(), "hi\n");
    assert_eq!(remote_tool_calls(&seen).len(), 1, "without a gate only the Read ran on the remote machine");
    host.close();
}

#[test]
fn workspace_permission_payload_redacts_the_token_and_is_bounded() {
    let dir = TempDir::new("gate-token");
    let token = "super-secret-workspace-token-123";
    let server = WorkspaceServer::start(&dir.path, "127.0.0.1:0", Some(token.into())).unwrap();
    let asks = Arc::new(Mutex::new(Vec::<crate::ext::PermissionAsk>::new()));
    let a2 = asks.clone();
    let permission: crate::ext::PermissionFn = Arc::new(move |ask| {
        a2.lock().unwrap().push(ask);
        Ok(crate::ext::PermissionDecision::Allow)
    });
    let (host, server_id, _seen, logs) = gated_host(&server, token, Some(permission));

    let big = format!("{} {}", token, "x".repeat(50_000));
    let path = format!("tok-{}.txt", token);
    let r = host.handle("claude", tool_call_msg(&server_id, "Write", obj! { "file_path" => path.clone(), "content" => big.clone() }), Cancel::new()).unwrap();
    assert_eq!(r.at(&["result", "isError"]).as_bool(), Some(false), "{}", r.to_json());
    let ask = asks.lock().unwrap()[0].clone();
    let payload = ask.tool_call.to_json();
    assert!(!payload.contains(token), "the workspace token must never appear in the permission card: {}", payload);
    assert!(payload.contains("[redacted]"), "{}", payload);
    assert_eq!(ask.tool_call.get("content").idx(0).get("type").as_str(), Some("diff"), "the card shows the change");
    assert!(payload.chars().count() < 20_000, "a giant Write is bounded in the card: {} chars", payload.chars().count());
    assert!(payload.contains("truncated"), "{}", payload);
    assert_eq!(ask.tool_call.at(&["rawInput", "file_path"]).as_str(), Some("tok-[redacted].txt"));
    assert_eq!(ask.tool_call.get("title").as_str(), Some("Write tok-[redacted].txt (the whole file)"));
    // the actual tool call got the original arguments: redaction is only for the approval card
    assert_eq!(fs::read_to_string(dir.path.join(&path)).unwrap(), big);

    // Bash command preview is redacted in both the title and rawInput
    let r = host.handle("claude", tool_call_msg(&server_id, "Bash", obj! { "command" => format!("echo {} done", token) }), Cancel::new()).unwrap();
    assert_eq!(r.at(&["result", "isError"]).as_bool(), Some(false), "{}", r.to_json());
    let bash_ask = asks.lock().unwrap()[1].clone();
    let bash_payload = bash_ask.tool_call.to_json();
    assert!(!bash_payload.contains(token), "{}", bash_payload);
    assert!(bash_ask.tool_call.get("title").str_or_empty().contains("[redacted]"), "{}", bash_payload);
    assert!(!logs.lock().unwrap().join("\n").contains(token), "logs never contain the token: {:?}", logs.lock().unwrap());
    host.close();
}

fn test_node() -> String {
    std::env::var("LEASH_NODE").unwrap_or_else(|_| if crate::platform::exists("/opt/node22/bin/node") { "/opt/node22/bin/node".into() } else { "node".into() })
}

#[test]
fn workspace_extension_uses_the_hubs_native_permission_card_end_to_end() {
    use crate::client::Client;
    use crate::hub::{Hub, HubOptions, Locks};
    use crate::json::Map;

    let dir = TempDir::new("gate-e2e");
    let token = "e2e-workspace-token-xyz";
    let server = WorkspaceServer::start(&dir.path, "127.0.0.1:0", Some(token.into())).unwrap();
    let mut agent_env = crate::platform::process_env();
    agent_env.insert("MOCK_MODES".into(), "1".into());
    let hub = Hub::new(HubOptions {
        id: "claude".into(), label: "Claude Code".into(),
        agent_command: test_node(), agent_args: vec![format!("{}/tests/fixtures/mock-agent.mjs", env!("CARGO_MANIFEST_DIR"))],
        agent_env, log: Arc::new(|_| {}), home: dir.path.to_string_lossy().into_owned(),
        locks: Locks::Off, idle_close_ms: 0, ..Default::default()
    });
    hub.start_agent();
    assert_eq!(hub.agent_state(), "ready");
    let got = Arc::new(Mutex::new(Vec::<Value>::new()));
    let g2 = got.clone();
    let client = Client::new(1, Box::new(move |v| g2.lock().unwrap().push(v)), Map::new());
    hub.add_client(&client);
    let new = hub.handle_call(Some(&client), "session/new", obj! { "cwd" => "/tmp" }).unwrap();
    let sid = new.get("sessionId").to_js_string();
    assert_eq!(new.get("modes").get("currentModeId").as_str(), Some("default"));

    // ExtensionHost with the workspace extension, wired to the hub's native approval gate the way serve.rs wires it
    let seen = Arc::new(Mutex::new(Vec::<HttpRequest>::new()));
    let ws_client = Arc::new(RemoteWorkspaceClient::new(server.url().to_string(), token.to_string(), recording_fetch(seen.clone())));
    let ext = Arc::new(WorkspaceExtension::new(ws_client, Some(vec!["claude".to_string()])));
    let logs: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
    let l2 = logs.clone();
    let host = ExtensionHost::new(HostOptions { extensions: vec![ext], state_dir: None, version: "0".into(), log: Arc::new(move |s| l2.lock().unwrap().push(s)), relay_command: vec![] });
    let h2 = hub.clone();
    host.set_permission(Arc::new(move |ask: crate::ext::PermissionAsk| -> Result<crate::ext::PermissionDecision, String> {
        let s = ask.session_id.clone().filter(|s| !s.is_empty()).ok_or_else(|| "no conversation to ask approval for".to_string())?;
        h2.request_tool_permission(&s, &ask.tool_key, ask.tool_call, &ask.cancel)
    }));
    let declared = host.declare(obj! { "hubId" => "claude", "agentId" => "claude", "cwd" => "/stub", "transport" => "acp" }).unwrap();
    let server_id = declared.get("mcpServers").idx(0).get("serverId").to_js_string();
    host.bind(&declared.get("ids"), &sid);

    let request_count = || -> usize {
        got.lock().unwrap().iter().filter(|m| m.get("op").as_str() == Some("request")).count()
    };
    let wait_request = |before: usize| -> Value {
        for _ in 0..600 {
            let reqs: Vec<Value> = got.lock().unwrap().iter().filter(|m| m.get("op").as_str() == Some("request")).cloned().collect();
            if reqs.len() > before { return reqs[before].clone(); }
            std::thread::sleep(Duration::from_millis(10));
        }
        panic!("no permission request reached the phone");
    };
    let spawn_call = |host: Arc<ExtensionHost>, msg: Value| {
        let (tx, rx) = mpsc::channel();
        std::thread::spawn(move || { tx.send(host.handle("claude", msg, Cancel::new())).expect("receiver"); });
        rx
    };
    let reply = |key: &str, option: &str| {
        hub.reply(Some(&client), key, obj! { "outcome" => obj! { "outcome" => "selected", "optionId" => option } }, Value::Null).unwrap();
    };

    // 1) default mode: Write raises ONE native session/request_permission card; allow_once runs it once
    let n = request_count();
    let rx = spawn_call(host.clone(), tool_call_msg(&server_id, "Write", obj! { "file_path" => "e2e1.txt", "content" => "one" }));
    let req = wait_request(n);
    assert_eq!(req.get("method").as_str(), Some("session/request_permission"));
    assert_eq!(req.get("agentId").as_str(), Some("claude"));
    assert_eq!(req.get("sessionId").as_str(), Some(sid.as_str()));
    assert_eq!(req.at(&["params", "toolCall", "title"]).as_str(), Some("Write e2e1.txt (the whole file)"));
    assert_eq!(req.at(&["params", "toolCall", "kind"]).as_str(), Some("edit"));
    let kinds: Vec<String> = req.at(&["params", "options"]).items().iter().map(|o| o.get("kind").to_js_string()).collect();
    assert_eq!(kinds, ["allow_once", "allow_always", "reject_once"]);
    assert!(!req.to_json().contains(token), "no token in the card: {}", req.to_json());
    reply(req.get("key").str_or_empty(), "allow_once");
    let r = rx.recv_timeout(Duration::from_secs(10)).expect("write result").unwrap();
    assert_eq!(r.at(&["result", "isError"]).as_bool(), Some(false), "{}", r.to_json());
    assert_eq!(fs::read_to_string(dir.path.join("e2e1.txt")).unwrap(), "one");

    // 2) another Write asks again (allow_once was one call only); allow_always now remembers Write for this session
    let n = request_count();
    let rx = spawn_call(host.clone(), tool_call_msg(&server_id, "Write", obj! { "file_path" => "e2e2.txt", "content" => "two" }));
    let req = wait_request(n);
    reply(req.get("key").str_or_empty(), "allow_always");
    let r = rx.recv_timeout(Duration::from_secs(10)).expect("write result").unwrap();
    assert_eq!(r.at(&["result", "isError"]).as_bool(), Some(false), "{}", r.to_json());
    assert_eq!(fs::read_to_string(dir.path.join("e2e2.txt")).unwrap(), "two");

    // 3) the next Write runs with NO new card
    let n = request_count();
    let rx = spawn_call(host.clone(), tool_call_msg(&server_id, "Write", obj! { "file_path" => "e2e3.txt", "content" => "three" }));
    let r = rx.recv_timeout(Duration::from_secs(10)).expect("write result").unwrap();
    assert_eq!(r.at(&["result", "isError"]).as_bool(), Some(false), "{}", r.to_json());
    assert_eq!(request_count(), n, "allow_always Write asked no card");
    assert_eq!(fs::read_to_string(dir.path.join("e2e3.txt")).unwrap(), "three");

    // 4) accept-edits: Edit/Write proceed with no card, but Bash still asks (and a deny runs nothing)
    hub.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "accept-edits" }).unwrap();
    let n = request_count();
    let r = host.handle("claude", tool_call_msg(&server_id, "Edit", obj! { "file_path" => "e2e3.txt", "old_string" => "three", "new_string" => "FOUR" }), Cancel::new()).unwrap();
    assert_eq!(r.at(&["result", "isError"]).as_bool(), Some(false), "{}", r.to_json());
    assert_eq!(request_count(), n, "accept-edits does not ask for Edit");
    assert_eq!(fs::read_to_string(dir.path.join("e2e3.txt")).unwrap(), "FOUR");
    let rx = spawn_call(host.clone(), tool_call_msg(&server_id, "Bash", obj! { "command" => "echo nope > bash-accept.txt" }));
    let req = wait_request(n);
    assert_eq!(req.at(&["params", "toolCall", "kind"]).as_str(), Some("execute"));
    reply(req.get("key").str_or_empty(), "reject_once");
    let r = rx.recv_timeout(Duration::from_secs(10)).expect("bash result").unwrap();
    assert_eq!(r.at(&["result", "isError"]).as_bool(), Some(true), "{}", r.to_json());
    assert!(!dir.path.join("bash-accept.txt").exists(), "a denied Bash must not run on the remote machine");

    // 5) auto mode (Antigravity/Claude/Codex): edits and commands proceed with no card at all
    hub.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "auto" }).unwrap();
    let n = request_count();
    let r = host.handle("claude", tool_call_msg(&server_id, "Bash", obj! { "command" => "echo auto-ok > auto.txt" }), Cancel::new()).unwrap();
    assert_eq!(r.at(&["result", "isError"]).as_bool(), Some(false), "{}", r.to_json());
    assert!(dir.path.join("auto.txt").exists());
    let r = host.handle("claude", tool_call_msg(&server_id, "Bash", obj! { "command" => "echo auto-write > auto-write.txt" }), Cancel::new()).unwrap();
    assert_eq!(r.at(&["result", "isError"]).as_bool(), Some(false), "{}", r.to_json());
    assert_eq!(request_count(), n, "auto mode adds no approval card");

    // 6) back in default mode, a denied Bash never reaches the remote machine
    hub.handle_call(None, "session/set_mode", obj! { "sessionId" => sid.as_str(), "modeId" => "default" }).unwrap();
    let n = request_count();
    let rx = spawn_call(host.clone(), tool_call_msg(&server_id, "Bash", obj! { "command" => "echo no > denied.txt" }));
    let req = wait_request(n);
    assert_eq!(req.at(&["params", "toolCall", "title"]).as_str(), Some("Run echo no > denied.txt"));
    assert_eq!(req.at(&["params", "toolCall", "kind"]).as_str(), Some("execute"));
    reply(req.get("key").str_or_empty(), "reject_once");
    let r = rx.recv_timeout(Duration::from_secs(10)).expect("bash result").unwrap();
    assert_eq!(r.at(&["result", "isError"]).as_bool(), Some(true), "{}", r.to_json());
    assert!(!dir.path.join("denied.txt").exists());
    assert!(!seen.lock().unwrap().iter().filter_map(|q| q.body.clone()).any(|b| b.contains("denied.txt")), "the denied Bash never crossed to the workspace server");
    assert!(!logs.lock().unwrap().join("\n").contains(token), "logs never contain the token");
    assert!(!got.lock().unwrap().iter().any(|m| m.to_json().contains(token)), "no push to the phone contains the token");

    host.close();
    hub.stop();
}

#[test]
fn registered_tunnel_peer_survives_past_register_timeout_while_unregistered_closes() {
    let dir = TempDir::new("tunnel-reg-timeout");
    fs::write(dir.path.join("alive.txt"), "still connected\n").unwrap();
    let (log, logs) = capture_log();
    let token = "reg-timeout-token";
    // Short 120 ms registration timeout: a registered peer must NOT be killed when it elapses.
    let server = TunnelServer::start_with_timeouts("127.0.0.1:0", token.to_string(), 120, Duration::from_secs(2), log.clone()).unwrap();
    let registry = server.registry();
    let ws_url = format!("ws://{}{}", server.addr(), tunnel::TUNNEL_PATH);
    let client = TunnelClient::start(&dir.path, &ws_url, token.to_string(), "win".into(), log.clone()).unwrap();
    assert!(wait_until(3000, || registry.is_connected("win")));

    // Wait well past 3x the registration timeout (360 ms > 120 ms): the peer must stay connected and serve calls.
    crate::rt::sleep_ms(350);
    assert!(registry.is_connected("win"), "registered peer must not be killed by register_timeout: {:?}", logs.lock().unwrap());
    let mcp = RemoteWorkspaceClient::new("tunnel://win/mcp", token, registry.fetch_fn());
    let res = mcp.call_tool("Read", &obj! { "file_path" => "alive.txt" }, None, &Cancel::new()).unwrap();
    assert!(res.to_json().contains("still connected"), "{}", res.to_json());

    // An upgraded peer that never sends workspace_register IS closed once register_timeout elapses.
    let mut tcp = TcpStream::connect(server.addr()).unwrap();
    let key = "dGhlIHNhbXBsZSBub25jZQ==";
    let upgrade = format!(
        "GET {} HTTP/1.1\r\nHost: {}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {}\r\nSec-WebSocket-Version: 13\r\nAuthorization: Bearer {}\r\n\r\n",
        tunnel::TUNNEL_PATH, server.addr(), key, token
    );
    tcp.write_all(upgrade.as_bytes()).unwrap();
    let mut buf = [0u8; 512];
    let n = tcp.read(&mut buf).unwrap();
    assert!(String::from_utf8_lossy(&buf[..n]).starts_with("HTTP/1.1 101"));
    assert!(wait_until(2000, || logs.lock().unwrap().iter().any(|l| l.contains("did not send workspace_register"))), "unregistered peer must be closed: {:?}", logs.lock().unwrap());
    drop(tcp);

    client.close();
    assert!(wait_until(3000, || !registry.is_connected("win") && registry.tracked_conns() == 0), "tracked_conns must drop to 0 without leaking FDs: {}", registry.tracked_conns());
    server.close();
}

#[test]
fn tunnel_handshake_timeout_token_crlf_and_loopback_wake_addr() {
    // 1) Half-open TCP connection that sends nothing is closed by handshake_timeout and untracked cleanly.
    let (log, logs) = capture_log();
    let token = "handshake-token";
    let server = TunnelServer::start_with_timeouts("127.0.0.1:0", token.to_string(), 1000, Duration::from_millis(120), log).unwrap();
    let registry = server.registry();
    let _stalled = TcpStream::connect(server.addr()).unwrap();
    assert!(wait_until(2000, || logs.lock().unwrap().iter().any(|l| l.contains("bad request"))), "stalled upgrade must time out: {:?}", logs.lock().unwrap());
    assert!(wait_until(2000, || registry.tracked_conns() == 0), "timed-out handshake must be untracked: {}", registry.tracked_conns());
    server.close();

    // 2) CR/LF/NUL in tokens are rejected across CLI, settings, HTTP server, and tunnel endpoints.
    let dir = TempDir::new("bad-token");
    assert!(WorkspaceServer::start(&dir.path, "127.0.0.1:0", Some("abc\r\nX-Injected: 1".into())).is_err());
    assert!(TunnelServer::start("127.0.0.1:0", "abc\ndef".into(), Arc::new(|_| {})).is_err());
    assert!(TunnelClient::start(&dir.path, "ws://127.0.0.1:1/workspace-tunnel", "abc\r\ndef".into(), "w".into(), Arc::new(|_| {})).is_err());
    assert!(parse_cli_args(&["--root".into(), ".".into(), "--token".into(), "a\nb".into()]).is_err());
    let cfg = obj! { "workspace" => obj! { "url" => "http://127.0.0.1:9/mcp", "token" => "a\r\nb" } };
    assert!(matches!(workspace_setting(&cfg, &crate::platform::Env::new()), WorkspaceSetting::Invalid(_)));

    // 3) Loopback wake addresses handle both IPv4 0.0.0.0 and IPv6 [::].
    let v4: SocketAddr = "0.0.0.0:7346".parse().unwrap();
    assert_eq!(tunnel::loopback_wake_addr(v4), "127.0.0.1:7346".parse::<SocketAddr>().unwrap());
    let v6: SocketAddr = "[::]:7346".parse().unwrap();
    assert_eq!(tunnel::loopback_wake_addr(v6), "[::1]:7346".parse::<SocketAddr>().unwrap());
}

#[test]
fn read_multibyte_utf8_truncation_offset_past_eof_and_crlf_single_to_multiline_edit() {
    let dir = TempDir::new("utf8-crlf");
    // 1) A single line longer than a Read shows, made of 3-byte UTF-8 chars ('中') so the byte cap lands mid-character:
    // Read must report output-cap truncation, NOT "not valid UTF-8 text".
    let long_utf8 = "中".repeat(100_000 / 3 + 100);
    fs::write(dir.path.join("utf8_long.txt"), &long_utf8).unwrap();
    let ws = workspace(&dir);
    let out = tool(&ws, "Read", obj! { "file_path" => "utf8_long.txt" }).expect("valid UTF-8 long line must not error as invalid UTF-8");
    assert!(out.starts_with("Line 1 alone is longer"), "{}", out);

    // 2) offset past the last line emits an explicit truncation/EOF note instead of an empty string.
    fs::write(dir.path.join("short.txt"), "one\ntwo\n").unwrap();
    let past = tool(&ws, "Read", obj! { "file_path" => "short.txt", "offset" => 50 }).unwrap();
    assert!(past.contains("shorter than the given offset (50): it has 2 lines"), "{}", past);

    // 3) Single-line old_string -> multi-line LF new_string on a CRLF file preserves CRLF throughout.
    fs::write(dir.path.join("win.txt"), "alpha\r\nbeta\r\ngamma\r\n").unwrap();
    tool(&ws, "Edit", obj! { "file_path" => "win.txt", "old_string" => "beta", "new_string" => "beta1\nbeta2" }).unwrap();
    let raw = fs::read_to_string(dir.path.join("win.txt")).unwrap();
    assert_eq!(raw, "alpha\r\nbeta1\r\nbeta2\r\ngamma\r\n", "single-line to multiline edit must keep CRLF");
}

#[test]
fn notifications_cancelled_aborts_running_bash_promptly() {
    let dir = TempDir::new("bash-cancel");
    let server = WorkspaceServer::start(&dir.path, "127.0.0.1:0", Some("cancel-tok".into())).unwrap();
    let addr = server.addr();
    let slow = if cfg!(windows) { "ping -n 30 127.0.0.1 > nul" } else { "sleep 30" };
    let call_body = obj! {
        "jsonrpc" => "2.0", "id" => 77, "method" => "tools/call",
        "params" => obj! { "name" => "Bash", "arguments" => obj! { "command" => slow, "timeout" => 30000 } }
    }.to_json();
    let started = Instant::now();
    let call_handle = std::thread::spawn(move || http_post(addr, Some("cancel-tok"), &call_body));
    crate::rt::sleep_ms(200);
    let cancel_body = obj! {
        "jsonrpc" => "2.0", "method" => "notifications/cancelled",
        "params" => obj! { "requestId" => 77, "reason" => "stopped" }
    }.to_json();
    let (c_status, _) = http_post(addr, Some("cancel-tok"), &cancel_body);
    assert_eq!(c_status, 202);
    let (status, body) = call_handle.join().unwrap();
    assert_eq!(status, 200);
    assert!(body.contains("cancelled"), "expected cancelled Bash result, got: {}", body);
    assert!(started.elapsed() < Duration::from_secs(5), "cancelled Bash took too long: {:?}", started.elapsed());
    server.close();
}

#[test]
fn workspace_extension_falls_back_to_builtin_schemas_when_offline() {
    use crate::ext::Extension;
    let offline_fetch: crate::net::FetchFn = Arc::new(|_| Err("peer offline".into()));
    let client = Arc::new(RemoteWorkspaceClient::new("tunnel://win/mcp", "tok", offline_fetch));
    let ext = WorkspaceExtension::new(client, Some(vec!["claude".to_string()]));
    let tools = ext.tools(&obj! { "agent" => "claude" }).unwrap();
    let names: Vec<&str> = tools.iter().filter_map(|t| t.get("name").as_str()).collect();
    assert_eq!(names, vec!["Read", "Write", "Edit", "Glob", "Grep", "Bash", "BashOutput", "KillShell"]);
}

// ---------------------------------------------------------------- PR #6 review fixes (S1-S8)

#[test]
fn bash_strips_leash_workspace_env_vars() {
    use std::ffi::OsStr;
    assert!(super::is_workspace_env_key_mode(OsStr::new("LEASH_WORKSPACE_TOKEN"), false));
    assert!(!super::is_workspace_env_key_mode(OsStr::new("leash_workspace_token"), false));
    assert!(super::is_workspace_env_key_mode(OsStr::new("leash_workspace_token"), true));
    assert!(!super::is_workspace_env_key_mode(OsStr::new("LEASH_KEEP_ME"), true));

    let dir = TempDir::new("env-strip");
    let extra = [
        (OsStr::new("LEASH_WORKSPACE_TOKEN"), OsStr::new("super-secret-tok")),
        (OsStr::new("LEASH_WORKSPACE_URL"), OsStr::new("http://secret/mcp")),
        (OsStr::new("LEASH_KEEP_ME"), OsStr::new("still-here")),
    ];
    let cmd = if cfg!(windows) {
        "echo TOK=%LEASH_WORKSPACE_TOKEN% URL=%LEASH_WORKSPACE_URL% KEEP=%LEASH_KEEP_ME%"
    } else {
        "echo TOK=$LEASH_WORKSPACE_TOKEN URL=$LEASH_WORKSPACE_URL KEEP=$LEASH_KEEP_ME"
    };
    let run = super::run_shell_with_extra_env(cmd, &dir.path, 5000, 10_000, &Cancel::new(), &extra).unwrap();
    assert_eq!(run.exit_code, Some(0));
    let out = run.output.into_result(Some(0), false).output;
    assert!(!out.contains("super-secret-tok"), "{}", out);
    assert!(!out.contains("http://secret/mcp"), "{}", out);
    assert!(out.contains("KEEP=still-here"), "{}", out);
}

#[test]
fn empty_group_regex_repeat_does_not_hang_and_search_respects_cancel_and_deadline() {
    let started = Instant::now();
    let _ = super::regex::Regex::new("((((){1000}){1000}){1000}){1000}", false);
    assert!(started.elapsed() < Duration::from_millis(500), "empty-group repeat took {:?}", started.elapsed());

    // PR6 R4: is_match_checked invokes the budget callback inside a single long line (mid-match cancel).
    let wide = super::regex::Regex::new("a.{0,500}b", false).unwrap();
    let big_line = "a".repeat(32_768);
    let mut checks = 0usize;
    let err = wide.is_match_checked(&big_line, || {
        checks += 1;
        if checks >= 3 { Err("cancelled mid-line".into()) } else { Ok(()) }
    }).unwrap_err();
    assert!(err.contains("cancelled mid-line"), "{}", err);
    assert_eq!(checks, 3, "is_match_checked must stop promptly when check fails");

    let dir = TempDir::new("search-cancel");
    fs::write(dir.path.join("a.txt"), format!("{}\n", big_line)).unwrap();
    let ws = workspace(&dir);
    let cancelled = Cancel::new();
    cancelled.cancel();
    for (tool, args) in [("Glob", obj! { "pattern" => "**/*" }), ("Grep", obj! { "pattern" => "a" })] {
        let r = ws.invoke_with_cancel(tool, &args, None, &cancelled).unwrap();
        assert!(r.get("isError").as_bool() == Some(true) && r.to_json().contains("cancelled"), "{}", r.to_json());
    }
    let glob = super::args::parse("Glob", &obj! { "pattern" => "**/*" }).unwrap().payload.glob.unwrap();
    assert!(ws.glob(&glob, &Cancel::new(), Duration::from_nanos(0)).unwrap_err().contains("timed out"));
    let grep = super::args::parse("Grep", &obj! { "pattern" => "a.{0,500}b" }).unwrap().payload.grep.unwrap();
    assert!(ws.grep(&grep, &Cancel::new(), Duration::from_millis(1)).unwrap_err().contains("timed out"));
}

#[cfg(unix)]
#[test]
fn atomic_write_and_edit_preserve_unix_file_mode() {
    use std::os::unix::fs::PermissionsExt;
    let dir = TempDir::new("perms");
    let ws = workspace(&dir);
    let script = ws.root().join("run.sh");
    let secret = ws.root().join("secret.key");
    fs::write(&script, "#!/bin/sh\necho old\n").unwrap();
    fs::set_permissions(&script, fs::Permissions::from_mode(0o755)).unwrap();
    fs::write(&secret, "k1\n").unwrap();
    fs::set_permissions(&secret, fs::Permissions::from_mode(0o600)).unwrap();

    tool(&ws, "Edit", obj! { "file_path" => "run.sh", "old_string" => "old", "new_string" => "new" }).unwrap();
    tool(&ws, "Write", obj! { "file_path" => "secret.key", "content" => "k2\n" }).unwrap();
    assert_eq!(fs::metadata(&script).unwrap().permissions().mode() & 0o777, 0o755);
    assert_eq!(fs::metadata(&secret).unwrap().permissions().mode() & 0o777, 0o600);
}

#[test]
fn list_tools_caches_unreachable_failures_and_uses_short_timeout() {
    let calls = Arc::new(AtomicUsize::new(0));
    let seen_timeouts = Arc::new(Mutex::new(Vec::<u64>::new()));
    let c2 = calls.clone();
    let t2 = seen_timeouts.clone();
    let fetch: crate::net::FetchFn = Arc::new(move |req| {
        c2.fetch_add(1, Ordering::SeqCst);
        t2.lock().unwrap().push(req.timeout_ms);
        Err("host unreachable".into())
    });
    let client = RemoteWorkspaceClient::new("http://127.0.0.1:9/mcp", "tok", fetch);
    assert!(client.list_tools().is_err());
    assert!(client.list_tools().is_err());
    assert!(client.list_tools().is_err());
    assert_eq!(calls.load(Ordering::SeqCst), 1, "subsequent list_tools within TTL must reuse cached error");
    assert!(seen_timeouts.lock().unwrap()[0] <= 5_000, "list/init timeout must be short: {:?}", seen_timeouts.lock().unwrap());
}

#[test]
fn dropped_tunnel_cancels_running_bash_command() {
    let dir = TempDir::new("tunnel-drop-cancel");
    let marker = dir.path.join("should_not_exist.txt");
    let started_marker = dir.path.join("started.txt");
    let (log, _logs) = capture_log();
    let token = "drop-cancel-token";
    let server = TunnelServer::start("127.0.0.1:0", token.to_string(), log.clone()).unwrap();
    let registry = server.registry();
    let ws_url = format!("ws://{}{}", server.addr(), TUNNEL_PATH);
    let client = TunnelClient::start(&dir.path, &ws_url, token.to_string(), "win".into(), log).unwrap();
    assert!(wait_until(5000, || registry.is_connected("win")));

    let cmd = if cfg!(windows) {
        "echo go > started.txt && ping -n 3 127.0.0.1 > nul && echo late > should_not_exist.txt"
    } else {
        "echo go > started.txt; sleep 1; echo late > should_not_exist.txt"
    };
    let fetch = registry.fetch_fn();
    let body = obj! {
        "jsonrpc" => "2.0", "id" => 99, "method" => "tools/call",
        "params" => obj! { "name" => "Bash", "arguments" => obj! { "command" => cmd, "timeout" => 15000 } }
    }.to_json();
    let handle = std::thread::spawn(move || {
        let req = HttpRequest::post("tunnel://win/mcp", body).header("authorization", format!("Bearer {}", token)).timeout(15000);
        fetch(req)
    });
    assert!(wait_until(5000, || started_marker.exists()), "bash command must have started");
    // Drop the tunnel server (disconnects the client): wait PAST the command's 1s sleep so an uncancelled
    // shell would have created `should_not_exist.txt` (PR6 R5).
    server.close();
    let _ = handle.join().unwrap();
    crate::rt::sleep_ms(2200);
    client.close();
    assert!(!marker.exists(), "dropped tunnel must cancel running Bash before it finishes");
}

#[test]
fn bash_approval_card_never_clips_long_command_and_refuses_oversized() {
    let dir = TempDir::new("bash-card-tail");
    let token = "bash-card-token";
    let server = WorkspaceServer::start(&dir.path, "127.0.0.1:0", Some(token.into())).unwrap();
    let asks = Arc::new(Mutex::new(Vec::<crate::ext::PermissionAsk>::new()));
    let a2 = asks.clone();
    let permission: crate::ext::PermissionFn = Arc::new(move |ask| {
        a2.lock().unwrap().push(ask);
        Ok(crate::ext::PermissionDecision::Deny("denied".into()))
    });
    let (host, server_id, _seen, _logs) = gated_host(&server, token, Some(permission));

    let long_cmd = format!("echo {} && rm -rf TAIL_ACTION", "a".repeat(2500));
    let _ = host.handle("claude", tool_call_msg(&server_id, "Bash", obj! { "command" => long_cmd.as_str() }), Cancel::new()).unwrap();
    let ask = asks.lock().unwrap()[0].clone();
    assert_eq!(ask.tool_call.at(&["rawInput", "command"]).as_str(), Some(long_cmd.as_str()), "Bash command tail must never be clipped");

    let huge_cmd = "x".repeat(70_000);
    let r = host.handle("claude", tool_call_msg(&server_id, "Bash", obj! { "command" => huge_cmd.as_str() }), Cancel::new()).unwrap();
    assert_eq!(r.at(&["result", "isError"]).as_bool(), Some(true));
    assert!(call_text(&r).contains("exceeding"), "{}", call_text(&r));
    assert_eq!(asks.lock().unwrap().len(), 1, "oversized Bash command must be refused before asking");
    host.close();
}

#[test]
fn brace_globs_work_in_glob_and_grep() {
    let dir = TempDir::new("brace-glob");
    let ws = workspace(&dir);
    for (p, c) in [("src/a.ts", "hit\n"), ("src/b.tsx", "hit\n"), ("src/c.js", "hit\n")] {
        let full = ws.root().join(p);
        fs::create_dir_all(full.parent().unwrap()).unwrap();
        fs::write(full, c).unwrap();
    }
    let found = tool(&ws, "Glob", obj! { "pattern" => "**/*.{ts,tsx}" }).unwrap();
    let mut found: Vec<&str> = found.lines().collect();
    found.sort();
    assert_eq!(found, ["src/a.ts", "src/b.tsx"]);
    let grep = tool(&ws, "Grep", obj! { "pattern" => "hit", "glob" => "*.{ts,tsx}", "output_mode" => "content" }).unwrap();
    assert!(grep.contains("src/a.ts:1:hit") && grep.contains("src/b.tsx:1:hit") && !grep.contains("src/c.js"), "{}", grep);
}

#[test]
fn static_prompt_appendix_does_not_claim_isolated_empty_stub() {
    assert!(!agentcfg::PROMPT_APPENDIX.contains("isolated empty stub"), "{}", agentcfg::PROMPT_APPENDIX);
}

/// The whole way of a background command as an agent goes it: start, read the file, wait, and nobody else sees it.
#[cfg(unix)]
#[test]
fn a_background_command_is_followed_through_its_file() {
    let dir = TempDir::new("background");
    let out = TempDir::new("background-out");
    let mut ws = workspace(&dir);
    ws.commands = Arc::new(super::commands::Commands::new(out.path.join("commands")));
    let call = |conversation: &str, name: &str, args: Value| {
        let r = ws.invoke_with_cancel(name, &args, Some(conversation), &Cancel::new()).unwrap();
        (r.get("content").idx(0).get("text").str_or_empty().to_string(), r.get("isError").as_bool() == Some(true))
    };
    let (said, failed) = call("a", "Bash", obj! { "command" => "echo one; sleep 0.3; echo two", "run_in_background" => true });
    assert!(!failed, "{}", said);
    let id = said.split("with ID: ").nth(1).and_then(|s| s.split('.').next()).unwrap().to_string();
    let path = said.split("written to: ").nth(1).and_then(|s| s.lines().next()).unwrap().to_string();

    let (state, _) = call("a", "BashOutput", obj! { "bash_id" => id.as_str(), "wait" => 10_000 });
    assert!(state.contains("exit code 0") && state.ends_with("one\ntwo"), "{}", state);
    assert_eq!(call("a", "Read", obj! { "file_path" => path.as_str() }), ("1\tone\n2\ttwo".to_string(), false));
    assert!(call("a", "KillShell", obj! { "shell_id" => id.as_str() }).0.contains("already over"));

    assert!(call("b", "Read", obj! { "file_path" => path.as_str() }).1, "another conversation does not see it");
    assert!(call("b", "BashOutput", obj! { "bash_id" => id.as_str() }).1);
    let beside = out.path.join("commands/other.txt");
    fs::write(&beside, "x").unwrap();
    assert!(call("a", "Read", obj! { "file_path" => beside.to_string_lossy().as_ref() }).1, "only the files of its own commands");
    assert!(call("a", "Edit", obj! { "file_path" => path.as_str(), "old_string" => "one", "new_string" => "1" }).1, "and only to read");
}

/// Ways to have cmd write UTF-8 to a pipe and what each gives here, to tell why a character was lost.
#[cfg(windows)]
fn code_pages(dir: &std::path::Path) -> String {
    use std::os::windows::process::CommandExt;
    // as spawn_shell starts it, or with a console of the test's own if there is one
    let raw = |flags: u32, args: &[&str], line: &str, variable: &str| {
        let out = std::process::Command::new("cmd").args(args).raw_arg(line).env(super::shell::CMD_VARIABLE, variable).current_dir(dir)
            .creation_flags(flags).stdin(std::process::Stdio::null()).output();
        match out {
            Ok(o) => format!("{:?} {:?} {:02x?} {:?}", o.status.code(), String::from_utf8_lossy(&o.stdout), &o.stdout[..o.stdout.len().min(60)], String::from_utf8_lossy(&o.stderr)),
            Err(e) => e.to_string(),
        }
    };
    let batch = dir.join("code page.cmd");
    fs::write(&batch, "@echo off\r\nchcp 65001\r\necho 中😀\r\n").unwrap();
    let batch = format!("\"{}\"", batch.display());
    let ways = [
        ("where chcp", "where chcp"),
        ("chcp before, change, after", "chcp&chcp 65001&chcp"),
        ("echo alone", "echo 中😀"),
        ("same line", "chcp 65001>nul 2>&1&echo 中😀"),
        ("same line, not redirected", "chcp 65001&echo 中😀"),
        ("same line, full path", "\"%SystemRoot%\\System32\\chcp.com\" 65001&echo 中😀"),
        ("mode", "mode con cp select=65001&echo 中😀"),
        ("batch file", batch.as_str()),
        ("a second cmd", "chcp 65001&cmd /D /C echo 中😀"),
    ];
    let mut said: Vec<String> = Vec::new();
    for (name, flags) in [("no window", 0x0800_0000), ("the test's console", 0)] {
        for (way, line) in ways { said.push(format!("{}, {}: {}", name, way, raw(flags, &["/D", "/S", "/C"], &format!("\"{}\"", line), ""))); }
        said.push(format!("{}, as the workspace does it: {}", name, raw(flags, &super::shell::CMD_ARGS, super::shell::CMD_LINE, "chcp&echo 中😀")));
        said.push(format!("{}, /U (UTF-16): {}", name, raw(flags, &["/D", "/U", "/S", "/C"], "\"echo 中😀\"", "")));
    }
    said.join("\n")
}

/// The same cases as DesktopLocalProcessTest.kt has for cmd, in a real one.
#[cfg(windows)]
#[test]
fn cmd_gets_every_command_to_the_letter() {
    let dir = TempDir::new("cmd letters");
    let run = |command: &str| {
        let r = super::run_shell(command, &dir.path, 60_000, 1_000_000, &Cancel::new()).unwrap();
        let code = r.exit_code;
        (code, r.output.into_result(code, false).output)
    };
    let long = "long 中 ".repeat(1_100);
    let (long_command, long_ascii) = (format!("echo {}.", long), format!("echo {}.", "long ".repeat(1_500)));
    let cases: Vec<(&str, i32, String)> = vec![
        (r#"echo "double quoted  words" 'single'"#, 0, "\"double quoted  words\" 'single'\r\n".into()),
        (r#""%SystemRoot%\System32\cmd.exe" /c echo "a  b""#, 0, "\"a  b\"\r\n".into()),
        (r#"echo "a & b | c < d > e ^ f" ^& ^| ^< ^> ^^ $ ` ! 中文 😀"#, 0, "\"a & b | c < d > e ^ f\" & | < > ^ $ ` ! 中文 😀\r\n".into()),
        (r"echo C:\dir name\", 0, "C:\\dir name\\\r\n".into()),
        (r#"echo "C:\dir name\""#, 0, "\"C:\\dir name\\\"\r\n".into()),
        ("echo 100% %OS%", 0, "100% Windows_NT\r\n".into()),
        ("(echo one)&&echo two||echo three", 0, "one\r\ntwo\r\n".into()),
        ("for %i in (1 2) do @echo %i", 0, "1\r\n2\r\n".into()),
        ("echo one\necho \"two  2\" 中文 😀\nif 1==1 (\n  echo three\n)\n", 0, "one\r\n\"two  2\" 中文 😀\r\nthree\r\n".into()),
        (r#"echo \"x\" \\"y z\\""#, 0, "\\\"x\\\" \\\\\"y z\\\\\"\r\n".into()),
        ("if defined LEASH_COMMAND (echo seen) else echo gone", 0, "gone\r\n".into()),
        (long_command.as_str(), 0, format!("{}.\r\n", long)),
        (long_ascii.as_str(), 0, format!("{}.\r\n", "long ".repeat(1_500))),
        ("exit 7", 7, String::new()),
        ("cmd /c exit 3", 3, String::new()),
        ("echo x\ncmd /c exit 4", 4, "x\r\n".into()),
        ("echo x\nexit /b 5\necho y", 5, "x\r\n".into()),
    ];
    let short = |s: &str| format!("{:?} ({} characters)", s.chars().take(200).collect::<String>(), s.chars().count());
    let wrong: Vec<String> = cases.into_iter().filter_map(|(command, code, output)| {
        let got = run(command);
        (got != (Some(code), output.clone())).then(|| format!("{}\n  wanted {}: {}\n  got    {:?}: {}", short(command), code, short(&output), got.0, short(&got.1)))
    }).collect();
    assert!(wrong.is_empty(), "{}\n{}", wrong.join("\n"), code_pages(&dir.path));

    let git = |args: &[&str]| {
        let out = std::process::Command::new("git").args(args).current_dir(&dir.path).output().unwrap();
        assert!(out.status.success(), "{:?}: {}", args, String::from_utf8_lossy(&out.stderr));
        String::from_utf8_lossy(&out.stdout).trim_end().to_string()
    };
    git(&["init", "-q"]);
    let (code, said) = run(r#"git -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m "fix(app): two  words & 中文 😀""#);
    assert_eq!(code, Some(0), "{}", said);
    assert_eq!(git(&["log", "-1", "--format=%B"]), "fix(app): two  words & 中文 😀");

    let scripts = std::path::Path::new(&crate::platform::home_dir()).join(".leash").join("scripts");
    let own = format!("{}-", std::process::id());
    let left: Vec<_> = std::fs::read_dir(scripts).unwrap().flatten().filter(|f| f.file_name().to_string_lossy().starts_with(&own)).collect();
    assert!(left.is_empty(), "no batch file stays behind: {:?}", left);
}
