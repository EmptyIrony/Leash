use super::{parse_cli_args, read_capped, CliParse, Workspace, WorkspaceServer};
use crate::crypto;
use crate::json::Value;
use std::fs;
use std::io::{Read, Write};
use std::net::TcpStream;
use std::path::PathBuf;
use std::time::{Duration, Instant};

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
        let write_error = tool(&ws, "Write", obj! { "path" => "link_dir/new.txt", "content" => "nope" }).unwrap_err();
        assert!(write_error.contains("escapes workspace root"), "{}", write_error);
        assert!(!outside.path.join("new.txt").exists());
    }
}

#[test]
fn read_write_and_edit_work_and_enforce_limits() {
    let dir = TempDir::new("files");
    let ws = workspace(&dir);
    let wrote = tool(&ws, "Write", obj! { "path" => "notes/hello.txt", "content" => "first\nsecond\nthird\n" }).unwrap();
    assert!(wrote.contains("Wrote 19 bytes to notes/hello.txt"), "{}", wrote);
    assert_eq!(fs::read_to_string(ws.root().join("notes/hello.txt")).unwrap(), "first\nsecond\nthird\n");

    let read = tool(&ws, "Read", obj! { "path" => "notes/hello.txt", "offset" => 2, "limit" => 2 }).unwrap();
    assert!(read.contains("2\tsecond"), "{}", read);
    assert!(read.contains("3\tthird"), "{}", read);
    assert!(!read.contains("1\tfirst"), "{}", read);

    assert!(tool(&ws, "Read", obj! { "path" => "../secret" }).is_err());
    assert!(tool(&ws, "Read", obj! { "path" => "notes" }).unwrap_err().contains("directory"));

    let edited = tool(&ws, "Edit", obj! { "path" => "notes/hello.txt", "old_string" => "second", "new_string" => "SECOND" }).unwrap();
    assert!(edited.contains("Edited notes/hello.txt"), "{}", edited);
    assert_eq!(fs::read_to_string(ws.root().join("notes/hello.txt")).unwrap(), "first\nSECOND\nthird\n");

    let missing = tool(&ws, "Edit", obj! { "path" => "notes/hello.txt", "old_string" => "absent", "new_string" => "x" }).unwrap_err();
    assert!(missing.contains("not found"), "{}", missing);

    fs::write(ws.root().join("dup.txt"), "dup dup").unwrap();
    let duplicated = tool(&ws, "Edit", obj! { "path" => "dup.txt", "old_string" => "dup", "new_string" => "x" }).unwrap_err();
    assert!(duplicated.contains("matched 2 times"), "{}", duplicated);

    fs::write(ws.root().join("binary.bin"), [0u8, 1, 2, 3]).unwrap();
    let binary = tool(&ws, "Read", obj! { "path" => "binary.bin" }).unwrap_err();
    assert!(binary.contains("binary"), "{}", binary);

    let many = (1..=30).map(|i| format!("line {}", i)).collect::<Vec<_>>().join("\n");
    tool(&ws, "Write", obj! { "path" => "many.txt", "content" => many }).unwrap();
    let truncated = tool(&ws, "Read", obj! { "path" => "many.txt", "limit" => 10 }).unwrap();
    assert!(truncated.contains("[truncated: showed lines 1-10 of 30]"), "{}", truncated);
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
    assert_eq!(found, "src/a.rs\nsrc/nested/b.rs");

    let root_glob = tool(&ws, "Glob", obj! { "pattern" => "*.md" }).unwrap();
    assert_eq!(root_glob, "README.md");

    let from_src = tool(&ws, "Glob", obj! { "pattern" => "*.rs", "path" => "src" }).unwrap();
    assert_eq!(from_src, "src/a.rs");

    let limited = tool(&ws, "Glob", obj! { "pattern" => "**/*.rs", "limit" => 1 }).unwrap();
    assert!(limited.starts_with("src/a.rs"), "{}", limited);
    assert!(limited.contains("[truncated: showed 1 of 2 matches]"), "{}", limited);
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
    let rs = tool(&ws, "Grep", obj! { "pattern" => "fn\\s+main", "glob" => "*.rs" }).unwrap();
    assert_eq!(rs, "src/a.rs:1:fn main() {");

    let ci = tool(&ws, "Grep", obj! { "pattern" => "hello", "case_insensitive" => true, "glob" => "*.ts" }).unwrap();
    assert_eq!(ci, "src/b.ts:1:function hello() {}");

    let from_src = tool(&ws, "Grep", obj! { "pattern" => "hello", "path" => "src", "case_insensitive" => true }).unwrap();
    assert!(from_src.contains("src/a.rs:2:    println!(\"hello world\");"), "{}", from_src);
    assert!(from_src.contains("src/b.ts:1:function hello() {}"), "{}", from_src);
    assert!(!from_src.contains("target/") && !from_src.contains("node_modules/"), "{}", from_src);

    let limit = tool(&ws, "Grep", obj! { "pattern" => "hello", "case_insensitive" => true, "limit" => 1 }).unwrap();
    assert!(limit.contains("[truncated: showed 1 lines]"), "{}", limit);

    let invalid = tool(&ws, "Grep", obj! { "pattern" => "(" }).unwrap_err();
    assert!(invalid.contains("invalid regex"), "{}", invalid);
}

#[test]
fn bash_runs_reports_exit_codes_timeouts_and_truncation() {
    let dir = TempDir::new("bash");
    let ws = workspace(&dir);

    let ok = bash_text(&ws, obj! { "command" => "echo hello" });
    assert!(ok.contains("exitCode: 0"), "{}", ok);
    assert!(ok.contains("hello"), "{}", ok);

    let failing = if cfg!(windows) { "exit /b 3" } else { "exit 3" };
    let failed = bash_text(&ws, obj! { "command" => failing });
    assert!(failed.contains("exitCode: 3"), "{}", failed);

    let slow = if cfg!(windows) { "ping -n 10 127.0.0.1 > nul" } else { "sleep 5" };
    let started = Instant::now();
    let timed_out = bash_text(&ws, obj! { "command" => slow, "timeout_ms" => 150 });
    assert!(timed_out.contains("timedOut: true"), "{}", timed_out);
    assert!(started.elapsed() < Duration::from_secs(4), "timeout took {:?}", started.elapsed());

    let big = if cfg!(windows) {
        r#"powershell -NoProfile -Command "[Console]::Out.Write('a' * 140000)""#.to_string()
    } else {
        "yes a | head -c 140000".to_string()
    };
    let truncated = bash_text(&ws, obj! { "command" => big, "timeout_ms" => 20000 });
    assert!(truncated.contains("[stdout truncated]"), "{}", truncated);
    assert!(truncated.contains("exitCode: 0"), "{}", truncated);
}

#[test]
fn read_capped_truncates_streams_and_keeps_draining() {
    let data = vec![b'x'; 50_000];
    let capped = read_capped(std::io::Cursor::new(data), 1024).join().unwrap();
    assert_eq!(capped.bytes.len(), 1024);
    assert!(capped.truncated);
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
    assert_eq!(names, vec!["Read".to_string(), "Write".to_string(), "Edit".to_string(), "Glob".to_string(), "Grep".to_string(), "Bash".to_string()]);

    let write = r#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"Write","arguments":{"path":"mcp/hello.txt","content":"from mcp\n"}}}"#;
    let (status, body) = http_post(server.addr(), Some("secret-token"), write);
    assert_eq!(status, 200, "{}", body);
    let parsed = crate::json::parse(&body).unwrap();
    assert_eq!(parsed.at(&["result", "isError"]).as_bool(), Some(false));
    assert!(parsed.at(&["result", "content"]).idx(0).get("text").as_str().unwrap_or("").contains("Wrote 9 bytes to mcp/hello.txt"));
    assert_eq!(fs::read_to_string(server.root().join("mcp/hello.txt")).unwrap(), "from mcp\n");

    let read = r#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"Read","arguments":{"path":"mcp/hello.txt"}}}"#;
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
