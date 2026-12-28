use super::{finish_reader, parse_cli_args, read_capped, CliParse, Workspace, WorkspaceServer};
use super::agentcfg;
use super::client::RemoteWorkspaceClient;
use super::ext::WorkspaceExtension;
use super::settings::{workspace_setting, WorkspaceSetting};
use crate::crypto;
use crate::ext::{ExtensionHost, HostOptions};
use crate::hub::ExtensionsApi;
use crate::json::Value;
use crate::net::{HttpRequest, HttpResponse};
use crate::rt::Cancel;
use std::collections::HashMap;
use std::fs;
use std::io::{Read, Write};
use std::net::TcpStream;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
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
        "for /L %i in (1,1,6000) do @echo aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa".to_string()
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
    let (shared, handle) = read_capped(std::io::Cursor::new(data), 1024);
    let capped = finish_reader(&shared, handle, 5000);
    assert_eq!(capped.bytes.len(), 1024);
    assert!(capped.truncated);
    // a reader that never ends (a background process still holding the pipe) does not hang the caller
    let (pipe_read, pipe_write) = std::io::pipe().unwrap();
    let (shared, handle) = read_capped(pipe_read, 1024);
    let started = Instant::now();
    let capped = finish_reader(&shared, handle, 150);
    assert!(started.elapsed() < Duration::from_secs(2));
    assert!(capped.bytes.is_empty() && capped.truncated);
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
        WorkspaceSetting::On(ws) => {
            assert_eq!(ws.url, "http://100.64.0.2:7345/mcp");
            assert_eq!(ws.token, "tok");
            assert!(ws.agents.is_none());
        }
        _ => panic!("env URL + token must turn the workspace on"),
    }
    let cfg = obj! { "workspace" => obj! { "url" => " http://100.64.0.2:7345/mcp ", "token" => "cfg-token", "agents" => arr!["claude", " ", "codex"] } };
    match workspace_setting(&cfg, &env(&[("LEASH_WORKSPACE_TOKEN", "env-token")])) {
        WorkspaceSetting::On(ws) => {
            assert_eq!(ws.url, "http://100.64.0.2:7345/mcp");
            assert_eq!(ws.token, "cfg-token", "config.json wins over the environment");
            assert_eq!(ws.agents, Some(vec!["claude".to_string(), "codex".to_string()]));
        }
        _ => panic!("config entry must turn the workspace on"),
    }
    assert!(matches!(workspace_setting(&obj! { "workspace" => obj! { "enabled" => false, "url" => "http://x/mcp", "token" => "t" } }, &env(&[("LEASH_WORKSPACE_URL", "http://x/mcp"), ("LEASH_WORKSPACE_TOKEN", "t")])), WorkspaceSetting::Off));
}

#[test]
fn per_agent_workspace_guidance_matches_each_harness() {
    assert_eq!(agentcfg::claude_disallowed_tools(), vec!["Read", "Write", "Edit", "MultiEdit", "Glob", "Grep", "Bash", "NotebookEdit"]);
    assert_eq!(agentcfg::claude_settings_fragment().to_json(), r#"{"disallowedTools":["Read","Write","Edit","MultiEdit","Glob","Grep","Bash","NotebookEdit"]}"#);
    let fields = agentcfg::antigravity_agent_fields();
    assert_eq!(fields.get("excludeDefaultComponents").as_bool(), Some(false), "the native system prompt stays");
    assert!(fields.get("tools").is_array() && fields.get("tools").items().is_empty(), "no built-in file/shell tools");
    assert_eq!(fields.get("inheritMcp").as_bool(), Some(true));
    let md = agentcfg::antigravity_agent_markdown("workspace");
    assert!(md.starts_with("---\nname: workspace\n"), "{}", md);
    assert!(md.contains("excludeDefaultComponents: false\n") && md.contains("tools: []\n") && md.contains("inheritMcp: true\n"), "{}", md);
    assert!(md.contains(agentcfg::PROMPT_APPENDIX));
    assert_eq!(agentcfg::prompt_appendix_for("claude"), agentcfg::PROMPT_APPENDIX);
    assert_eq!(agentcfg::prompt_appendix_for("agy"), agentcfg::PROMPT_APPENDIX);
    let codex = agentcfg::prompt_appendix_for("codex");
    assert!(codex.starts_with(agentcfg::PROMPT_APPENDIX), "{}", codex);
    assert!(codex.contains("Do not use local file or shell tools") && codex.contains("`workspace` MCP tools"), "{}", codex);
    let claude = agentcfg::guidance_for("claude");
    assert_eq!(claude.get("disallowedTools").items().len(), 8);
    assert_eq!(claude.get("settings").get("disallowedTools").items().len(), 8);
    let agy = agentcfg::guidance_for("agy");
    assert_eq!(agy.at(&["agentFields", "excludeDefaultComponents"]).as_bool(), Some(false));
    let c = agentcfg::guidance_for("codex");
    assert!(c.get("disallowedTools").is_null(), "Codex gets no disallowedTools deny that would hide the workspace tools");
    assert!(c.get("promptAppendix").str_or_empty().contains("`workspace` MCP tools"));
}

#[test]
fn the_workspace_extension_forwards_tools_with_the_bearer_token_and_never_shows_it_to_the_agent() {
    let dir = TempDir::new("remote-ext");
    let server = WorkspaceServer::start(&dir.path, "127.0.0.1:0", Some("workspace-secret-token".into())).unwrap();
    let seen = Arc::new(Mutex::new(Vec::<HttpRequest>::new()));
    let client = Arc::new(RemoteWorkspaceClient::new(server.url().to_string(), "workspace-secret-token".to_string(), recording_fetch(seen.clone())));
    let ext = Arc::new(WorkspaceExtension::new(client, None));
    let logs = Arc::new(Mutex::new(Vec::<String>::new()));
    let l2 = logs.clone();
    let host = ExtensionHost::new(HostOptions { extensions: vec![ext], state_dir: None, version: "0".into(), log: Arc::new(move |s| l2.lock().unwrap().push(s)), relay_command: vec![] });

    let declared = host.declare(obj! { "hubId" => "claude", "agentId" => "claude", "agentLabel" => "Claude Code", "cwd" => "/stub", "transport" => "acp" }).unwrap();
    assert_eq!(declared.get("names").to_json(), r#"["workspace"]"#);
    let servers = declared.get("mcpServers");
    assert_eq!(servers.idx(0).get("type").as_str(), Some("acp"));
    assert_eq!(servers.idx(0).get("name").as_str(), Some("workspace"));
    assert!(!declared.to_json().contains("workspace-secret-token"), "the token is not in what the agent is given");
    assert!(!declared.to_json().contains(server.url()), "nor the remote URL");
    let prompts = declared.get("prompts").items().iter().map(|p| p.to_js_string()).collect::<Vec<_>>().join("\n");
    assert!(prompts.contains("remote workspace via the `workspace` MCP server"), "{}", prompts);
    let server_id = servers.idx(0).get("serverId").to_js_string();
    assert!(seen.lock().unwrap().is_empty(), "declaring a conversation makes no remote call");
    host.bind(&declared.get("ids"), "s1");
    assert_eq!(host.binding("claude", "s1", "workspace"), Some(obj! { "agent" => "claude" }), "the kept binding holds only the agent id");

    // tools/list: initialize + notifications/initialized + tools/list, each with the Bearer token
    let listed = host.handle("claude", obj! { "serverId" => server_id.as_str(), "method" => "tools/list", "params" => Value::object() }, Cancel::new()).unwrap();
    let tools: Vec<String> = listed.at(&["result", "tools"]).items().iter().map(|t| t.get("name").to_js_string()).collect();
    assert_eq!(tools, ["Read", "Write", "Edit", "Glob", "Grep", "Bash"]);
    assert!(!listed.to_json().contains("workspace-secret-token"));
    assert_eq!(seen.lock().unwrap().len(), 3);

    // tools/call: forwarded; the file is written on the remote workspace, not locally
    let write = obj! { "serverId" => server_id.as_str(), "method" => "tools/call", "params" => obj! { "name" => "Write", "arguments" => obj! { "path" => "hello.txt", "content" => "hi from remote\n" } } };
    let wrote = host.handle("claude", write, Cancel::new()).unwrap();
    assert_eq!(wrote.at(&["result", "isError"]).as_bool(), Some(false), "{}", wrote.to_json());
    assert!(wrote.at(&["result", "content"]).idx(0).get("text").str_or_empty().contains("Wrote 15 bytes to hello.txt"), "{}", wrote.to_json());
    assert!(!wrote.to_json().contains("workspace-secret-token"));
    assert_eq!(fs::read_to_string(dir.path.join("hello.txt")).unwrap(), "hi from remote\n");
    let read = obj! { "serverId" => server_id.as_str(), "method" => "tools/call", "params" => obj! { "name" => "Read", "arguments" => obj! { "path" => "hello.txt" } } };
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
    let err = client.call_tool("Read", &obj! { "path" => "x" }, &Cancel::new()).unwrap_err();
    assert!(err.contains("HTTP 401") && !err.contains("wrong-secret-token"), "{}", err);
    // through ExtensionHost the agent gets an empty tool list and the log names the reason (still no token)
    let ext = Arc::new(WorkspaceExtension::new(Arc::new(client), None));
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
    assert_eq!(claude.get("names").to_json(), r#"["workspace"]"#);
    let decl = claude.get("mcpServers").idx(0);
    assert_eq!(decl.get("name").as_str(), Some("workspace"));
    assert_eq!(decl.get("command").as_str(), Some("leash-bridge"));
    let env_names: Vec<String> = decl.get("env").items().iter().map(|e| e.get("name").to_js_string()).collect();
    assert_eq!(env_names, ["LEASH_MCP_URL", "LEASH_MCP_KEY"], "a stdio agent gets the bridge relay key, not the workspace token");
    assert!(!claude.to_json().contains("agent-token"));
    host.bind(&claude.get("ids"), "s1");
    assert_eq!(host.binding("claude", "s1", "workspace"), Some(obj! { "agent" => "claude" }));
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
    let err = tool(&ws, "Read", obj! { "path" => "big.log" }).unwrap_err();
    assert!(err.contains("too large"), "{}", err);
    let err = tool(&ws, "Edit", obj! { "path" => "big.log", "old_string" => "a", "new_string" => "b" }).unwrap_err();
    assert!(err.contains("too large"), "{}", err);
    let grep = tool(&ws, "Grep", obj! { "pattern" => "anything" }).unwrap();
    assert!(grep.contains("skipped 1 file(s) larger than 16 MiB"), "{}", grep);
    fs::write(ws.root().join("small.txt"), "anything here\n").unwrap();
    let grep = tool(&ws, "Grep", obj! { "pattern" => "anything" }).unwrap();
    assert!(grep.contains("small.txt:1:anything here") && grep.contains("skipped 1 file(s)"), "{}", grep);
}
