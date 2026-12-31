//! Extensions served to conversations the bridge creates: over ACP to an agent that takes MCP that way, and through the
//! stdio relay to one that does not (a port of the Node bridge's extensions.test.mjs, against its mock agent).

use super::*;
use crate::client::{Client, ClientRef};
use crate::hub::{ExtensionsApi, Hub, HubOptions, Locks};
use crate::json::{self, Map};
use crate::{platform, rt};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

/// Serves nobody and notes which conversations it heard nobody goes on with: (session, whether each of these texts was in the part that
/// was undone; None for all of it).
pub(crate) struct Left { pub texts: [&'static str; 2], pub heard: Mutex<Vec<(String, Option<[bool; 2]>)>>, pub heirs: Mutex<Vec<Option<String>>> }

impl Left {
    pub fn host(texts: [&'static str; 2]) -> (Arc<Left>, Arc<dyn ExtensionsApi>) {
        let left = Arc::new(Left { texts, heard: Mutex::default(), heirs: Mutex::default() });
        let host = ExtensionHost::new(HostOptions { extensions: vec![left.clone()], state_dir: None, version: "test".into(), log: Arc::new(|_| {}), relay_command: vec![] });
        (left, host)
    }
    pub fn heard(&self) -> Vec<(String, Option<[bool; 2]>)> { self.heard.lock().unwrap().clone() }
}

impl Extension for Left {
    fn name(&self) -> &str { "left" }
    fn title(&self) -> &str { "Left" }
    fn attach(&self, _cx: &AttachCtx) -> Result<Value, String> { Ok(Value::Null) }
    fn tools(&self, _b: &Value) -> Result<Vec<Value>, String> { Ok(vec![]) }
    fn call(&self, _tool: &str, _args: &Value, _cx: &CallCtx, _cancel: &Cancel) -> Result<Value, String> { Err("no tools".into()) }
    fn abandoned(&self, _hub_id: &str, session_id: &str, gone: Option<&dyn Fn(&str) -> bool>, heir: Option<&str>) {
        self.heirs.lock().unwrap().push(heir.map(String::from));
        self.heard.lock().unwrap().push((session_id.to_string(), gone.map(|g| self.texts.map(g))));
    }
}

fn node() -> String { std::env::var("LEASH_NODE").unwrap_or_else(|_| if platform::exists("/opt/node22/bin/node") { "/opt/node22/bin/node".into() } else { "node".into() }) }
fn fixture(f: &str) -> String { format!("{}/tests/fixtures/{}", env!("CARGO_MANIFEST_DIR"), f) }

/// An extension as a user would write one: a role per agent, tools by role, a skill text naming the role.
#[derive(Default)]
struct Demo { aborted: Mutex<Vec<String>>, edited: AtomicBool }

impl Extension for Demo {
    fn name(&self) -> &str { "demo" }
    fn title(&self) -> &str { "Demo" }
    fn attach(&self, cx: &AttachCtx) -> Result<Value, String> {
        if cx.cwd.ends_with("-skip") { return Ok(Value::Null); }
        Ok(obj! { "role" => match cx.agent_id { "codex" => "reviewer", "agy" => "designer", _ => "guest" } })
    }
    fn instructions(&self, b: &Value) -> Result<Option<String>, String> {
        let r = b.get("role").to_js_string();
        Ok(Some(format!("You are the {}. Only do {} work.{}", r, r, if self.edited.load(Ordering::SeqCst) { " (edited)" } else { "" })))
    }
    fn tools(&self, b: &Value) -> Result<Vec<Value>, String> {
        let mut t = vec![obj! { "name" => "whoami", "description" => "who is calling", "inputSchema" => obj! { "type" => "object", "properties" => Value::object() }, "ignored" => "not an MCP key" }];
        if b.get("role").as_str() == Some("reviewer") { t.push(obj! { "name" => "merge", "description" => "merge a PR" }); }
        t.push(obj! { "name" => "wait", "description" => "until cancelled" });
        t.push(obj! { "name" => "boom", "description" => "throws" });
        Ok(t)
    }
    fn call(&self, tool: &str, args: &Value, cx: &CallCtx, cancel: &Cancel) -> Result<Value, String> {
        match tool {
            "whoami" => Ok(obj! { "role" => cx.binding.get("role").clone(), "agentId" => cx.agent_id, "sessionId" => cx.session_id.unwrap_or(""), "cwd" => cx.cwd, "args" => args.clone() }.to_json().into()),
            "merge" => Ok(obj! { "content" => arr![obj! { "type" => "text", "text" => format!("merged #{}", args.get("number").to_js_string()) }] }),
            "boom" => Err("kaboom".into()),
            _ => {
                while !cancel.is_cancelled() { rt::sleep_ms(10); }
                self.aborted.lock().unwrap().push(cx.session_id.unwrap_or("").into());
                Ok("stopped".into())
            }
        }
    }
}

struct Phone { client: ClientRef, got: Arc<Mutex<Vec<Value>>> }

struct T { hub: Hub, host: Arc<ExtensionHost>, demo: Arc<Demo>, p: Phone, home: String, state_dir: String, logs: Arc<Mutex<Vec<String>>> }

impl Drop for T { fn drop(&mut self) { self.hub.stop(); self.host.close(); } }

struct Setup<'a> { id: &'a str, env: &'a [(&'a str, &'a str)], prompt_via: Option<&'a str>, remote: bool }

fn setup(o: Setup) -> T {
    let home = std::env::temp_dir().join(format!("leash-ext-{}", crate::crypto::random_hex(6))).to_string_lossy().into_owned();
    let state_dir = format!("{}/.leash", home);
    std::fs::create_dir_all(&state_dir).unwrap();
    let logs = Arc::new(Mutex::new(Vec::new()));
    let l2 = logs.clone();
    let log: crate::hub::LogFn = Arc::new(move |s: String| { if std::env::var("EXT_DEBUG").is_ok() { eprintln!("{}", s); } l2.lock().unwrap().push(s) });
    let demo = Arc::new(Demo::default());
    let host = ExtensionHost::new(HostOptions { extensions: vec![demo.clone()], state_dir: Some(state_dir.clone()), version: "0".into(), log: log.clone(),
        relay_command: vec![node(), fixture("mcp-relay.mjs")] });
    let mut agent_env = platform::process_env();
    for (k, v) in [("MOCK_MCP_ACP", ""), ("MOCK_SYSPROMPT", "")].iter().chain(o.env) { agent_env.insert(k.to_string(), v.to_string()); }
    let hub = Hub::new(HubOptions {
        id: o.id.into(), agent_command: node(), agent_args: vec![fixture("mock-agent.mjs")], agent_env, log, home: home.clone(), state_dir: Some(state_dir.clone()),
        extensions: Some(host.clone()), prompt_via: o.prompt_via.map(String::from), remote: Some(o.remote), locks: Locks::Off, idle_close_ms: 0,
        phone: Some(crate::phone::PhoneUse::factory(None, None)), ..Default::default()
    });
    hub.start_agent();
    assert_eq!(hub.agent_state(), "ready");
    let got = Arc::new(Mutex::new(Vec::new()));
    let g = got.clone();
    let p = Phone { client: Client::new(1, Box::new(move |v| g.lock().unwrap().push(v)), Map::new()), got };
    crate::server::Front::add_client(&hub, &p.client);
    T { hub, host, demo, p, home, state_dir, logs }
}

impl T {
    fn call(&self, method: &str, params: Value) -> Value { self.hub.handle_call(Some(&self.p.client), method, params).unwrap() }
    fn new_session(&self, cwd: &str) -> (String, Value) { let r = self.call("session/new", obj! { "cwd" => cwd }); (r.get("sessionId").to_js_string(), r.get("extensions").clone()) }
    /// Have the mock call a tool of one of its MCP servers; what it saw (setup, call, prompts it was given).
    fn ext_turn(&self, sid: &str, line: &str) -> Value {
        let from = self.p.got.lock().unwrap().len();
        self.call("session/prompt", obj! { "id" => crate::crypto::uuid(), "sessionId" => sid, "prompt" => arr![obj! { "type" => "text", "text" => line }] });
        for _ in 0..800 {
            let got = self.p.got.lock().unwrap();
            if let Some(m) = got[from..].iter().find(|m| m.get("op").as_str() == Some("update") && m.get("sessionId").as_str() == Some(sid) && m.at(&["update", "_meta", "mockPrompt"]).as_str() == Some(line)) {
                return m.at(&["update", "_meta", "mockExt"]).clone();
            }
            drop(got);
            rt::sleep_ms(10);
        }
        panic!("no answer to {}", line);
    }
    fn reload(&self, sid: &str) -> Value {
        self.call("bridge/detach", obj! { "sessionId" => sid });
        assert_eq!(self.hub.close_idle_sessions(rt::now_ms() + 3_600_000), vec![sid.to_string()]);
        self.call("bridge/attach", obj! { "sessionId" => sid })
    }
    fn logged(&self, s: &str) -> bool { self.logs.lock().unwrap().iter().any(|l| l.contains(s)) }
}

fn text_of(call: &Value) -> String { call.at(&["result", "content"]).items().iter().map(|b| b.get("text").str_or_empty().to_string()).collect() }
fn names(v: &Value) -> Vec<String> { v.items().iter().map(|x| x.to_js_string()).collect() }
fn tool_names(r: &Value) -> Vec<String> { r.at(&["setup", "list", "result", "tools"]).items().iter().map(|t| t.get("name").to_js_string()).collect() }
fn appended(t: &str) -> Value { obj! { "mode" => "append", "content" => arr![obj! { "type" => "text", "text" => t }] } }

#[test]
fn over_acp_the_extension_attaches_its_skill_text_goes_into_the_system_prompt_its_tools_are_the_bindings() {
    let t = setup(Setup { id: "codex", env: &[("MOCK_MCP_ACP", "1"), ("MOCK_SYSPROMPT", "1")], prompt_via: None, remote: true });
    let (sid, ext) = t.new_session(&t.home);
    assert_eq!(names(&ext), ["demo"]);
    let r = t.ext_turn(&sid, "ext: demo whoami {\"x\":1}");
    assert_eq!(r.get("servers").items().len(), 1);
    assert_eq!(r.get("servers").idx(0).get("type").as_str(), Some("acp"));
    assert_eq!(r.get("servers").idx(0).get("name").as_str(), Some("demo"));
    assert_eq!(r.get("systemPrompt"), &appended("You are the reviewer. Only do reviewer work."));
    // the skill text is in the system prompt, so not again in the MCP instructions
    assert!(!r.at(&["setup", "discover", "result"]).has("instructions"));
    assert_eq!(r.at(&["setup", "discover", "result", "_meta", "io.modelcontextprotocol/serverInfo", "title"]).as_str(), Some("Demo"));
    assert_eq!(tool_names(&r), ["whoami", "merge", "wait", "boom"]);
    let tools = r.at(&["setup", "list", "result", "tools"]);
    assert!(!tools.idx(0).has("ignored"), "only MCP keys reach the agent");
    assert_eq!(tools.idx(1).get("inputSchema"), &obj! { "type" => "object", "properties" => Value::object() }, "a tool without a schema gets an empty one");
    assert_eq!(json::parse(&text_of(r.get("call"))).unwrap(), obj! { "role" => "reviewer", "agentId" => "codex", "sessionId" => sid.as_str(), "cwd" => t.home.as_str(), "args" => obj! { "x" => 1 } });
    assert_eq!(text_of(t.ext_turn(&sid, "ext: demo merge {\"number\":7}").get("call")), "merged #7");
    let boom = t.ext_turn(&sid, "ext: demo boom").get("call").clone();
    assert_eq!(boom.at(&["result", "isError"]).as_bool(), Some(true));
    assert_eq!(text_of(&boom), "boom failed: kaboom");
    assert_eq!(t.ext_turn(&sid, "ext: demo nope").at(&["call", "error", "code"]).as_i64(), Some(-32602));
    // Stop: the harness cancels its request and the tool's Stop fires
    t.ext_turn(&sid, "ext: demo wait giveup");
    assert_eq!(*t.demo.aborted.lock().unwrap(), vec![sid.clone()]);
    // a directory the extension does not want: nothing declared, nothing added to the prompt
    let skip = format!("{}/x-skip", t.home);
    std::fs::create_dir_all(&skip).unwrap();
    let (other, ext) = t.new_session(&skip);
    assert!(ext.items().is_empty());
    assert!(t.ext_turn(&other, "ext: demo whoami").get("servers").items().is_empty());
}

#[test]
fn over_acp_a_call_that_takes_long_shows_progress_until_it_ends() {
    let t = setup(Setup { id: "claude", env: &[("MOCK_MCP_ACP", "1")], prompt_via: None, remote: true });
    let (sid, _) = t.new_session(&t.home);
    // a call that gave no token gets none
    assert!(t.ext_turn(&sid, "ext: demo wait giveup").get("notes").items().is_empty());
    let r = t.ext_turn(&sid, "ext: demo wait progress giveup");
    let notes = r.get("notes").items();
    assert!(!notes.is_empty(), "nothing was said while the call went on");
    for (i, n) in notes.iter().enumerate() {
        assert_eq!(n.get("serverId"), r.get("servers").idx(0).get("serverId"));
        assert_eq!(n.get("requestId").as_str(), Some(format!("mock-mcp-{}", r.get("requests").as_u64().unwrap()).as_str()));
        assert_eq!(n.get("method").as_str(), Some("notifications/progress"));
        assert_eq!(n.at(&["params", "progressToken"]).as_str(), Some("token-1"));
        assert_eq!(n.at(&["params", "progress"]).as_u64(), Some(i as u64 + 1), "it grows");
    }
    assert_eq!(t.demo.aborted.lock().unwrap().len(), 2, "a cancel still ends the call");
    let said = notes.len();
    rt::sleep_ms(300);
    let after = t.ext_turn(&sid, "ext: demo whoami").get("notes").items().len();
    assert!(after <= said + 1, "it goes on after the call: {} then {}", said, after);   // one may have been on its way
}

#[test]
fn a_reload_keeps_the_binding_with_new_server_ids_the_old_ones_stop_working_and_a_later_bridge_remembers() {
    let t = setup(Setup { id: "codex", env: &[("MOCK_MCP_ACP", "1"), ("MOCK_SYSPROMPT", "1")], prompt_via: None, remote: true });
    let (sid, _) = t.new_session(&t.home);
    let first = t.ext_turn(&sid, "ext: demo whoami");
    let att = t.reload(&sid);
    assert_eq!(names(att.get("extensions")), ["demo"]);
    let again = t.ext_turn(&sid, "ext: demo whoami");
    assert_eq!(again.get("loads").as_i64(), Some(1));
    assert_eq!(again.get("loadSystemPrompt"), first.get("systemPrompt"), "the same skill text on load");
    let old_id = first.get("servers").idx(0).get("serverId").to_js_string();
    assert_ne!(again.get("servers").idx(0).get("serverId").to_js_string(), old_id);
    assert_eq!(json::parse(&text_of(again.get("call"))).unwrap().get("role").as_str(), Some("reviewer"));
    assert!(!t.host.owns(&old_id));
    let stale = t.ext_turn(&sid, "ext: demo whoami stale");
    assert!(stale.at(&["call", "rpcError", "message"]).str_or_empty().starts_with("no MCP server leash-ext-demo-"), "{}", stale.get("call").to_json());
    let later = ExtensionHost::new(HostOptions { extensions: vec![t.demo.clone()], state_dir: Some(t.state_dir.clone()), version: "0".into(), log: Arc::new(|_| {}), relay_command: vec![] });
    assert_eq!(later.names("codex", &sid), ["demo"]);
    assert!(later.names("agy", &sid).is_empty(), "kept per agent");
}

#[test]
fn an_agent_that_refuses_a_changed_skill_text_on_load_still_opens_the_conversation() {
    let t = setup(Setup { id: "codex", env: &[("MOCK_MCP_ACP", "1"), ("MOCK_SYSPROMPT", "1"), ("MOCK_SYSPROMPT_STRICT", "1")], prompt_via: None, remote: true });
    let (sid, _) = t.new_session(&t.home);
    t.ext_turn(&sid, "ext: demo whoami");
    t.demo.edited.store(true, Ordering::SeqCst);
    t.reload(&sid);
    let r = t.ext_turn(&sid, "ext: demo whoami");
    assert!(r.get("loadSystemPrompt").is_null(), "loaded without it");
    assert_eq!(json::parse(&text_of(r.get("call"))).unwrap().get("role").as_str(), Some("reviewer"), "the tools are there");
    assert!(t.logged("without the extensions' skill text"));
}

#[test]
fn an_agent_on_this_computer_gets_a_stdio_relay_the_skill_text_in_its_meta_only_a_key_in_its_env() {
    let t = setup(Setup { id: "agy", env: &[("MOCK_STDIO_DISCOVER", "1")], prompt_via: Some("antigravity"), remote: false });
    let (sid, ext) = t.new_session(&t.home);
    assert_eq!(names(&ext), ["demo"]);
    let r = t.ext_turn(&sid, "ext: demo whoami");
    let decl = r.get("servers").idx(0).clone();
    assert_eq!(decl.get("command").as_str(), Some(node().as_str()));
    assert_eq!(names(decl.get("args")), [fixture("mcp-relay.mjs")]);
    let env: Vec<String> = decl.get("env").items().iter().map(|e| e.get("name").to_js_string()).collect();
    assert_eq!(env, ["LEASH_MCP_URL", "LEASH_MCP_KEY"]);
    let (url, key) = (decl.get("env").idx(0).get("value").to_js_string(), decl.get("env").idx(1).get("value").to_js_string());
    assert!(url.starts_with("http://127.0.0.1:") && url.ends_with("/mcp"));
    assert_eq!(r.at(&["meta", "antigravity", "systemPrompt", "append"]).as_str(), Some("You are the designer. Only do designer work."));
    assert!(r.get("systemPrompt").is_null());
    // agy asks server/discover first (MCP 2026-07-28) and goes on from its answer, no initialize
    assert!(r.at(&["setup", "init"]).is_null());
    assert_eq!(names(r.at(&["setup", "discover", "result", "supportedVersions"])), ["2026-07-28"]);
    assert_eq!(r.at(&["setup", "discover", "result", "ttlMs"]).as_i64(), Some(0));
    assert_eq!(r.at(&["setup", "discover", "result", "cacheScope"]).as_str(), Some("private"));
    assert!(!r.at(&["setup", "discover", "result"]).has("instructions"));
    assert_eq!(r.at(&["setup", "discover", "result", "_meta", "io.modelcontextprotocol/serverInfo", "name"]).as_str(), Some("leash-demo"));
    assert_eq!(tool_names(&r), ["whoami", "wait", "boom"], "no merge for the designer");
    assert_eq!(json::parse(&text_of(r.get("call"))).unwrap(), obj! { "role" => "designer", "agentId" => "agy", "sessionId" => sid.as_str(), "cwd" => t.home.as_str(), "args" => Value::object() });
    assert_eq!(t.ext_turn(&sid, "ext: demo merge {\"number\":1}").at(&["call", "error", "code"]).as_i64(), Some(-32602), "a tool the binding does not list cannot be called");
    t.ext_turn(&sid, "ext: demo wait giveup");
    assert_eq!(*t.demo.aborted.lock().unwrap(), vec![sid.clone()], "notifications/cancelled reaches the tool");
    // the bridge's own relay: a key it does not know, a client that opens with initialize, junk
    let lines = relay_lines(&url, "not-a-key", &[r#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#]);
    assert_eq!(lines[0].get("id").as_i64(), Some(1));
    assert!(lines[0].at(&["error", "message"]).str_or_empty().contains("no longer knows this conversation's key"));
    let init = r#"{"jsonrpc":"2.0","id":"i","method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"t","version":"0"}}}"#;
    let lines = relay_lines(&url, &key, &[init, "{not json", r#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#]);
    let init = lines.iter().find(|m| m.get("id").as_str() == Some("i")).unwrap();
    assert_eq!(init.at(&["result", "protocolVersion"]).as_str(), Some("2025-03-26"));
    assert_eq!(init.at(&["result", "serverInfo", "name"]).as_str(), Some("leash-demo"));
    assert_eq!(init.at(&["result", "capabilities"]), &obj! { "tools" => Value::object() });
    assert!(lines.iter().any(|m| m.at(&["error", "code"]).as_i64() == Some(-32700)));
    assert_eq!(lines.len(), 2, "a notification gets no answer");
    // after a reload the old key no longer works either
    t.reload(&sid);
    let again = t.ext_turn(&sid, "ext: demo whoami");
    assert_ne!(again.get("servers").idx(0).get("env").idx(1).get("value").to_js_string(), key);
    assert_eq!(again.at(&["loadMeta", "antigravity", "systemPrompt", "append"]).as_str(), Some("You are the designer. Only do designer work."));
    assert_eq!(relay::post(&url, &key, r#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#).unwrap().0, 401);
    // even a larger rejected body must get a clean 401 rather than a TCP reset (Windows WSAECONNRESET)
    assert_eq!(relay::post(&url, &key, &"x".repeat(131072)).unwrap().0, 401);
}

/// What the bridge's own relay writes for these lines.
fn relay_lines(url: &str, key: &str, input: &[&str]) -> Vec<Value> {
    let buf: Arc<Mutex<Vec<u8>>> = Arc::new(Mutex::new(Vec::new()));
    struct W(Arc<Mutex<Vec<u8>>>);
    impl std::io::Write for W {
        fn write(&mut self, b: &[u8]) -> std::io::Result<usize> { self.0.lock().unwrap().extend_from_slice(b); Ok(b.len()) }
        fn flush(&mut self) -> std::io::Result<()> { Ok(()) }
    }
    let text = input.join("\n") + "\n";
    relay::run(url, key, std::io::Cursor::new(text), Arc::new(Mutex::new(W(buf.clone()))));
    let out = String::from_utf8(buf.lock().unwrap().clone()).unwrap();
    out.lines().map(|l| json::parse(l).unwrap()).collect()
}

#[test]
fn no_way_into_the_system_prompt_the_skill_text_rides_in_the_mcp_instructions() {
    let t = setup(Setup { id: "agy", env: &[], prompt_via: None, remote: false });
    let (sid, _) = t.new_session(&t.home);
    let r = t.ext_turn(&sid, "ext: demo whoami");
    assert_eq!(r.at(&["setup", "init", "result", "instructions"]).as_str(), Some("You are the designer. Only do designer work."));
    assert!(r.get("meta").is_null());
}

#[test]
fn an_agent_on_this_computer_with_mcp_over_acp_still_gets_the_stdio_relay() {
    let t = setup(Setup { id: "codex", env: &[("MOCK_MCP_ACP", "1"), ("MOCK_SYSPROMPT", "1")], prompt_via: None, remote: false });
    let (sid, _) = t.new_session(&t.home);
    let r = t.ext_turn(&sid, "ext: demo whoami");
    assert_eq!(r.get("servers").idx(0).get("command").as_str(), Some(node().as_str()));
    assert_eq!(r.at(&["setup", "init", "result", "serverInfo", "name"]).as_str(), Some("leash-demo"));
    assert_eq!(r.get("systemPrompt"), &appended("You are the reviewer. Only do reviewer work."));
    assert_eq!(json::parse(&text_of(r.get("call"))).unwrap().get("role").as_str(), Some("reviewer"));
}

#[test]
fn an_agent_on_another_computer_without_mcp_over_acp_gets_no_extension_and_the_log_says_why() {
    let t = setup(Setup { id: "remote", env: &[], prompt_via: None, remote: true });
    let (_, ext) = t.new_session(&t.home);
    assert!(ext.items().is_empty());
    assert!(t.logged("remote takes no MCP server from the bridge"));
}

#[test]
fn the_team_extension_is_for_threads_and_says_so_when_there_is_no_board() {
    let team = TeamExtension::new();
    let cx = |thread| AttachCtx { agent_id: "codex", agent_label: "Codex", cwd: "/", thread, project: None, client_id: None, forked_from: None, workspace: None };
    assert!(team.attach(&cx(false)).unwrap().is_null());
    assert_eq!(team.attach(&cx(true)).unwrap(), obj! { "agent" => "codex" });
    assert!(team.instructions(&Value::Null).unwrap().unwrap().starts_with("This is a thread of the Leash team."));
    assert!(team.tools(&Value::Null).unwrap().is_empty());
    let b = Value::Null;
    let e = team.call("finish", &Value::object(), &CallCtx { binding: &b, agent_id: "codex", session_id: Some("s"), cwd: "/", hub_id: "codex", permission: None }, &Cancel::new()).unwrap_err();
    assert_eq!(e, "the Team board is not running");
}

#[test]
fn tool_answers_become_mcp_results() {
    assert_eq!(to_result(&"hi".into()), text_result("hi", false));
    let own = obj! { "content" => arr![obj! { "type" => "text", "text" => "x" }], "structuredContent" => obj! { "a" => 1 }, "isError" => true, "extra" => 1 };
    assert_eq!(to_result(&own).to_json(), r#"{"resultType":"complete","content":[{"type":"text","text":"x"}],"structuredContent":{"a":1},"isError":true}"#);
    assert_eq!(to_result(&obj! { "a" => 1 }), text_result("{\n \"a\": 1\n}", false));
    assert_eq!(to_result(&Value::Null), text_result("null", false));
}

/// The extension the Node bridge's tests use, as the user's own ES module.
const DEMO_JS: &str = r#"
export default async function create(options, { name, log }) {
  log('hello from', name);
  return {
    title: 'Demo',
    attach({ agentId, cwd, thread }) { return cwd.endsWith('-skip') ? null : { role: options.roles?.[agentId] ?? 'guest', thread }; },
    instructions(b) { return 'You are the ' + b.role + '.'; },
    tools(b) { return [{ name: 'whoami' }, { name: 'wait' }, { name: 'boom' }]; },
    async call(tool, args, ctx) {
      if (tool === 'whoami') return JSON.stringify({ role: ctx.binding.role, agentId: ctx.agentId, sessionId: ctx.sessionId, cwd: ctx.cwd, args });
      if (tool === 'boom') throw new Error('kaboom');
      if (tool === 'wait') return new Promise(res => ctx.signal.addEventListener('abort', () => res('stopped'), { once: true }));
      return { content: [{ type: 'text', text: 'other' }] };
    },
  };
}
"#;

#[test]
fn the_sidecar_loads_the_users_extensions_runs_them_and_fetches() {
    let dir = std::env::temp_dir().join(format!("leash-sidecar-{}", crate::crypto::random_hex(6))).to_string_lossy().into_owned();
    std::fs::create_dir_all(format!("{}/demo", dir)).unwrap();
    std::fs::create_dir_all(format!("{}/half", dir)).unwrap();
    std::fs::write(format!("{}/demo/index.mjs", dir), DEMO_JS).unwrap();
    std::fs::write(format!("{}/half/index.mjs", dir), "export default () => ({ attach() {}, tools() { return []; } });").unwrap();
    std::fs::write(format!("{}/other.mjs", dir), "export function create(o) { return { attach: () => o.x, tools: () => [], call: () => '' }; }").unwrap();
    let logs = Arc::new(Mutex::new(Vec::<String>::new()));
    let l2 = logs.clone();
    let sc = Sidecar::start(&crate::runtime::test_bun(), &platform::process_env(), Arc::new(move |s| l2.lock().unwrap().push(s)));
    let config = json::parse(r#"{"bad name!":{},"missing":{},"half":{},"off":{"enabled":false},"team":{},"mine":{"path":"other.mjs","x":1},"demo":{"roles":{"codex":"reviewer"}}}"#).unwrap();
    let exts = sc.load(&config, &dir, "9");
    assert_eq!(exts.iter().map(|e| e.name().to_string()).collect::<Vec<_>>(), ["mine", "demo"]);
    assert_eq!(exts[0].title(), "mine");
    let logged = |s: &str| logs.lock().unwrap().iter().any(|l| l.contains(s));
    for s in ["\"bad name!\" not loaded", "missing not loaded", "half not loaded: it has no call()", "\"team\" not loaded: the bridge uses that name itself", "[demo] hello from demo"] { assert!(logged(s), "{}", s); }
    assert!(!logged("off"));
    let demo = &exts[1];
    let b = demo.attach(&AttachCtx { agent_id: "codex", agent_label: "Codex", cwd: "/w", thread: true, project: None, client_id: None, forked_from: None, workspace: None }).unwrap();
    assert_eq!(b, obj! { "role" => "reviewer", "thread" => true });
    assert!(demo.attach(&AttachCtx { agent_id: "codex", agent_label: "Codex", cwd: "/w-skip", thread: false, project: None, client_id: None, forked_from: None, workspace: None }).unwrap().is_null());
    assert_eq!(exts[0].attach(&AttachCtx { agent_id: "codex", agent_label: "Codex", cwd: "/w", thread: false, project: None, client_id: None, forked_from: None, workspace: None }).unwrap(), 1.into());
    assert_eq!(demo.instructions(&b).unwrap().as_deref(), Some("You are the reviewer."));
    assert_eq!(exts[0].instructions(&b).unwrap(), None);
    assert_eq!(demo.tools(&b).unwrap().len(), 3);
    let cx = CallCtx { binding: &b, agent_id: "codex", session_id: Some("s1"), cwd: "/w", hub_id: "codex", permission: None };
    let who = demo.call("whoami", &obj! { "y" => 2 }, &cx, &Cancel::new()).unwrap();
    assert_eq!(json::parse(who.as_str().unwrap()).unwrap(), obj! { "role" => "reviewer", "agentId" => "codex", "sessionId" => "s1", "cwd" => "/w", "args" => obj! { "y" => 2 } });
    assert_eq!(demo.call("boom", &Value::object(), &cx, &Cancel::new()).unwrap_err(), "kaboom");
    let stop = Cancel::new();
    let s2 = stop.clone();
    rt::set_timeout(150, move || s2.cancel());
    assert_eq!(demo.call("wait", &Value::object(), &cx, &stop).unwrap(), "stopped".into());
    // outbound HTTPS goes through the sidecar's fetch (a plain loopback server here)
    let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    rt::spawn("http-test", move || {
        use std::io::{BufRead, Read, Write};
        let (s, _) = l.accept().unwrap();
        let mut r = std::io::BufReader::new(s.try_clone().unwrap());
        let req = crate::ws::read_request(&mut r).unwrap().unwrap();
        let mut body = vec![0u8; req.header("content-length").unwrap().parse().unwrap()];
        r.read_exact(&mut body).unwrap();
        let echo = format!("{} {} {} {}", req.method, req.target, req.header("x-test").unwrap_or(""), String::from_utf8_lossy(&body));
        let mut w = s;
        let _ = write!(w, "HTTP/1.1 201 Created\r\nX-Back: yes\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{}", echo.len(), echo);
        let _ = r.fill_buf();
    });
    let fetch = sc.fetch_fn();
    let res = fetch(crate::net::HttpRequest::post(&format!("http://127.0.0.1:{}/x?q=1", port), "{\"a\":1}".into()).header("x-test", "t")).unwrap();
    assert_eq!(res.status, 201);
    assert_eq!(res.headers.get("x-back").and_then(|v| v.as_str()), Some("yes"));
    assert_eq!(res.body, "POST /x?q=1 t {\"a\":1}");
    assert!(fetch(crate::net::HttpRequest::get(&format!("http://127.0.0.1:{}/", port)).timeout(2000)).is_err(), "nobody listens any more");
    sc.close_extensions();
    sc.stop();
}

/// Pure hook extension (no MCP methods) and hybrid extension (start + MCP) talking full-duplex with a real Router + mock agent.
#[test]
fn extensions_with_start_can_drive_sessions_subscribe_to_events_reply_to_permissions_and_filter_by_client_id() {
    use crate::router::{Router, RouterOptions};
    use crate::server::Front;

    let home = std::env::temp_dir().join(format!("leash-ext-bridge-{}", crate::crypto::random_hex(6))).to_string_lossy().into_owned();
    let state_dir = format!("{}/.leash", home);
    let ext_dir = format!("{}/extensions", state_dir);
    std::fs::create_dir_all(format!("{}/bot", ext_dir)).unwrap();
    std::fs::create_dir_all(format!("{}/hybrid", ext_dir)).unwrap();
    std::fs::create_dir_all(format!("{}/broken", ext_dir)).unwrap();
    std::fs::create_dir_all(format!("{}/empty", ext_dir)).unwrap();

    // Pure hook extension: drives a session, denies write permission via bridge.reply(), captures streamed text, and records an RPC error.
    let bot_out = format!("{}/bot-out.json", home);
    let bot_js = r#"
import fs from 'node:fs';
export default function create(options, { log }) {
  let closed = false;
  return {
    async start(bridge) {
      let sawReady = false;
      const chunks = [];
      let deniedKey = null;
      bridge.on('ready', () => { sawReady = true; });
      bridge.on('update', ev => {
        if (ev.update?.sessionUpdate === 'agent_message_chunk' && ev.update?.content?.type === 'text') {
          chunks.push(ev.update.content.text);
        }
      });
      bridge.on('request', async ev => {
        deniedKey = ev.key;
        const deny = ev.params?.options?.find(o => o.kind === 'reject_once');
        await bridge.reply(ev.key, { outcome: { outcome: 'selected', optionId: deny?.optionId ?? 'deny' } });
      });
      const info = await bridge.call('bridge/info');
      const created = await bridge.call('session/new', { agent: 'codex', cwd: options.cwd });
      await bridge.call('session/prompt', {
        sessionId: created.sessionId,
        prompt: [{ type: 'text', text: 'please edit README' }],
      });
      let rpcErr = null;
      try { await bridge.call('bridge/noSuchMethod'); } catch (e) { rpcErr = { code: e.code, message: e.message }; }
      fs.writeFileSync(options.outFile, JSON.stringify({
        clientId: bridge.clientId,
        sawReady,
        hadReadyProp: bridge.ready?.op === 'ready',
        agentCount: info.agents?.length ?? 0,
        sessionId: created.sessionId,
        extensions: created.extensions,
        text: chunks.join(''),
        deniedKey,
        rpcErr,
      }));
      log('bot done');
    },
    close() {
      closed = true;
      fs.writeFileSync(options.closedFile, String(closed));
    },
  };
}
"#;
    let bot_closed = format!("{}/bot-closed.txt", home);
    std::fs::write(format!("{}/bot/index.mjs", ext_dir), bot_js).unwrap();

    // Hybrid extension: attaches MCP tools ONLY to sessions created by itself (clientId === 'ext:hybrid'),
    // and triggers a turn that calls its own MCP tool while start() awaits session/prompt (proving full-duplex non-blocking RPC).
    let hybrid_out = format!("{}/hybrid-out.json", home);
    let hybrid_js = r#"
import fs from 'node:fs';
export default function create(options) {
  let seenClientIds = [];
  return {
    title: 'Hybrid QA',
    attach({ clientId }) {
      seenClientIds.push(clientId);
      return clientId === 'ext:hybrid' ? { qa: true } : null;
    },
    instructions() { return 'Read-only QA mode.'; },
    tools() { return [{ name: 'doc_lookup', description: 'lookup doc' }]; },
    call(tool, args, ctx) {
      return JSON.stringify({ tool, args, qa: ctx.binding.qa, sessionId: ctx.sessionId });
    },
    async start(bridge) {
      let mcpOut = null;
      bridge.on('update', ev => {
        if (ev.update?._meta?.mockExt) mcpOut = ev.update._meta.mockExt;
      });
      const s = await bridge.call('session/new', { agent: 'codex', cwd: options.cwd });
      await bridge.call('session/prompt', {
        sessionId: s.sessionId,
        prompt: [{ type: 'text', text: 'ext: hybrid doc_lookup {"q":"arch"}' }],
      });
      fs.writeFileSync(options.outFile, JSON.stringify({
        sessionId: s.sessionId,
        extensions: s.extensions,
        seenClientIds,
        mcpOut,
      }));
    },
  };
}
"#;
    std::fs::write(format!("{}/hybrid/index.mjs", ext_dir), hybrid_js).unwrap();
    std::fs::write(format!("{}/broken/index.mjs", ext_dir), "export default () => ({ start() { throw new Error('start boom'); } });").unwrap();
    std::fs::write(format!("{}/empty/index.mjs", ext_dir), "export default () => ({});").unwrap();

    let logs = Arc::new(Mutex::new(Vec::<String>::new()));
    let l2 = logs.clone();
    let log: crate::hub::LogFn = Arc::new(move |s: String| {
        if std::env::var("EXT_DEBUG").is_ok() { eprintln!("{}", s); }
        l2.lock().unwrap().push(s);
    });

    let sc = Sidecar::start(&crate::runtime::test_bun(), &platform::process_env(), log.clone());
    let cfg = obj! {
        "bot" => obj! { "cwd" => home.as_str(), "outFile" => bot_out.as_str(), "closedFile" => bot_closed.as_str() },
        "hybrid" => obj! { "cwd" => home.as_str(), "outFile" => hybrid_out.as_str() },
        "broken" => Value::object(),
        "empty" => Value::object(),
    };
    let loaded = sc.load(&cfg, &ext_dir, "1");
    // Only hybrid exposes MCP tools; bot and broken are pure hook extensions; empty is rejected.
    assert_eq!(loaded.iter().map(|e| e.name().to_string()).collect::<Vec<_>>(), ["hybrid"]);
    assert!(logs.lock().unwrap().iter().any(|l| l.contains("empty not loaded: it has no attach()/tools()/call() or start()")));

    let host = ExtensionHost::new(HostOptions {
        extensions: loaded,
        state_dir: Some(state_dir.clone()),
        version: "1".into(),
        log: log.clone(),
        relay_command: vec![node(), fixture("mcp-relay.mjs")],
    });
    let mut agent_env = platform::process_env();
    agent_env.insert("MOCK_MCP_ACP".into(), "1".into());
    agent_env.insert("MOCK_SYSPROMPT".into(), "1".into());
    let hub = Hub::new(HubOptions {
        id: "codex".into(),
        label: "Codex".into(),
        agent_command: node(),
        agent_args: vec![fixture("mock-agent.mjs")],
        agent_env,
        log: log.clone(),
        home: home.clone(),
        state_dir: Some(state_dir.clone()),
        extensions: Some(host.clone()),
        remote: Some(true),
        locks: Locks::Off,
        idle_close_ms: 0,
        ..Default::default()
    });
    hub.start_agent();
    assert_eq!(hub.agent_state(), "ready");

    let router = Router::new(RouterOptions { log: log.clone(), session_sync_ms: 0, ..RouterOptions::new(vec![hub.clone()]) }).unwrap();
    sc.attach_bridge(Arc::new(router.clone()));
    // 3 starters registered before start_extensions()
    assert_eq!(router.clients.len(), 3);
    sc.start_extensions();

    // broken failed start and got detached; bot + hybrid remain attached
    assert!(logs.lock().unwrap().iter().any(|l| l.contains("extension broken: start failed: start boom")));
    assert_eq!(router.clients.len(), 2);

    let bot_res = json::parse(&std::fs::read_to_string(&bot_out).unwrap()).unwrap();
    assert_eq!(bot_res.get("clientId").as_str(), Some("ext:bot"));
    assert_eq!(bot_res.get("sawReady").as_bool(), Some(true));
    assert_eq!(bot_res.get("hadReadyProp").as_bool(), Some(true));
    assert_eq!(bot_res.get("agentCount").as_i64(), Some(1));
    assert!(bot_res.get("extensions").items().is_empty(), "hybrid did not attach to bot's session");
    assert_eq!(bot_res.get("text").as_str(), Some("Sure, editing the file. Skipped."));
    assert!(bot_res.get("deniedKey").as_str().is_some_and(|k| k.starts_with("codex:r")));
    assert_eq!(bot_res.at(&["rpcErr", "code"]).as_i64(), Some(-32601));

    let hybrid_res = json::parse(&std::fs::read_to_string(&hybrid_out).unwrap()).unwrap();
    assert_eq!(names(hybrid_res.get("extensions")), ["hybrid"]);
    assert_eq!(hybrid_res.at(&["mcpOut", "systemPrompt"]), &appended("Read-only QA mode."));
    let tool_payload = json::parse(&text_of(hybrid_res.at(&["mcpOut", "call"]))).unwrap();
    assert_eq!(tool_payload.get("tool").as_str(), Some("doc_lookup"));
    assert_eq!(tool_payload.get("qa").as_bool(), Some(true));
    assert_eq!(tool_payload.at(&["args", "q"]).as_str(), Some("arch"));
    assert_eq!(tool_payload.get("sessionId").as_str(), hybrid_res.get("sessionId").as_str());

    // A regular phone client creating a session in the same cwd does NOT get hybrid attached.
    let phone = Client::new(42, Box::new(|_| {}), Map::new());
    router.add_client(&phone);
    let phone_sess = router.handle_call(&phone, "session/new", obj! { "agent" => "codex", "cwd" => home.as_str() }).unwrap();
    assert!(phone_sess.get("extensions").items().is_empty());
    router.remove_client(&phone);

    sc.close_extensions();
    assert_eq!(std::fs::read_to_string(&bot_closed).unwrap(), "true");
    assert_eq!(router.clients.len(), 0, "all extension clients detached on close");

    router.stop();
    host.close();
    sc.stop();
}
