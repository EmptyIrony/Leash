//! Phone Use end to end: a hub with the mock agent (MOCK_MCP_ACP=1), a phone that relays its posts, and a Swipt that
//! answers them in-process (as bridge/test/phone.test.mjs).

use super::*;
use crate::client::{relay_answer, relay_closed, Client, ClientRef};
use crate::hub::{Hub, HubOptions, Locks};
use crate::json::Map;
use crate::platform;
use std::collections::HashSet;
use std::sync::OnceLock;

fn node() -> String { std::env::var("LEASH_NODE").unwrap_or_else(|_| if platform::exists("/opt/node22/bin/node") { "/opt/node22/bin/node".into() } else { "node".into() }) }
fn mock() -> String { format!("{}/tests/fixtures/mock-agent.mjs", env!("CARGO_MANIFEST_DIR")) }
const SWIPT_TOKEN: &str = "swipt-secret";

/// Swipt's MCP endpoint as far as the bridge uses it: sessions, a bearer token, answers as JSON or as an event stream.
#[derive(Default)]
struct Swipt { inits: u64, sessions: HashSet<String>, seen: Vec<(String, Option<String>, Option<String>)>, calls: Vec<String>, hanging: HashMap<u64, rt::Deferred<Value>> }

type Res = (u16, Value, String);

fn sse(msgs: &[Value]) -> String { msgs.iter().map(|m| format!("event: message\ndata: {}\n\n", m.to_json())).collect() }

fn swipt_answer(sw: &Arc<Mutex<Swipt>>, headers: &Value, body: &str, token: &str) -> Res {
    let ev = obj! { "content-type" => "text/event-stream" };
    if token != SWIPT_TOKEN { return (401, obj! { "www-authenticate" => "Basic realm=\"swipt\"" }, "Unauthorized\n".into()); }
    let m = json::parse(body).unwrap();
    let method = m.get("method").to_js_string();
    let sid = headers.get("mcp-session-id").as_str().map(String::from);
    let mut s = sw.lock().unwrap();
    s.seen.push((method.clone(), sid.clone(), headers.get("mcp-protocol-version").as_str().map(String::from)));
    if method == "initialize" {
        s.inits += 1;
        let id = format!("swipt-session-{}", s.inits);
        s.sessions.insert(id.clone());
        let r = obj! { "jsonrpc" => "2.0", "id" => m.get("id").clone(), "result" => obj! { "protocolVersion" => "2025-06-18", "capabilities" => obj! { "tools" => Value::object() } } };
        return (200, obj! { "content-type" => "text/event-stream", "mcp-session-id" => id }, sse(&[r]));
    }
    if !sid.as_ref().is_some_and(|x| s.sessions.contains(x)) { return (404, Value::object(), "session not found\n".into()); }
    if method == "notifications/initialized" { return (202, Value::object(), String::new()); }
    if method == "notifications/cancelled" {
        let rid = m.at(&["params", "requestId"]).as_u64().unwrap();
        if let Some(d) = s.hanging.remove(&rid) {
            d.resolve(obj! { "jsonrpc" => "2.0", "id" => rid, "result" => obj! { "content" => vec![obj! { "type" => "text", "text" => "the call was cancelled" }], "isError" => true } });
        }
        return (202, Value::object(), String::new());
    }
    if method == "tools/list" {
        let tools = vec![
            obj! { "name" => "js", "title" => "Control the device", "description" => "Run JavaScript on the fake device", "inputSchema" => obj! { "type" => "object" },
                "_meta" => obj! { "anthropic/alwaysLoad" => true }, "execution" => obj! { "taskSupport" => "optional" } },
            obj! { "name" => "js_api", "description" => "declarations", "inputSchema" => obj! { "type" => "object" } },
        ];
        return (200, obj! { "content-type" => "application/json" }, obj! { "jsonrpc" => "2.0", "id" => m.get("id").clone(), "result" => obj! { "tools" => tools } }.to_json());
    }
    if method == "tools/call" {
        let code = m.at(&["params", "arguments", "code"]).to_js_string();
        s.calls.push(code.clone());
        let id = m.get("id").as_u64().unwrap();
        if code.contains("hang") {   // a script that never ends by itself
            let d = rt::Deferred::new();
            s.hanging.insert(id, d.clone());
            drop(s);
            return (200, ev, sse(&[d.wait()]));
        }
        let sid = sid.unwrap();
        let result = if code.contains("boom") { obj! { "content" => vec![obj! { "type" => "text", "text" => "ReferenceError: boom" }], "isError" => true } }
            else { obj! { "content" => vec![obj! { "type" => "text", "text" => format!("ran {} in {}", code, sid) }] } };
        // a progress notification first, as for a long script
        let progress = obj! { "jsonrpc" => "2.0", "method" => "notifications/progress", "params" => obj! { "progressToken" => 1, "progress" => 1 } };
        return (200, ev, sse(&[progress, obj! { "jsonrpc" => "2.0", "id" => id, "result" => result }]));
    }
    (200, obj! { "content-type" => "application/json" }, obj! { "jsonrpc" => "2.0", "id" => m.get("id").clone(), "error" => obj! { "code" => -32601, "message" => "Method not found" } }.to_json())
}

/// What Leash on the iPhone does: POST what the bridge hands over to Swipt, adding its own token (None: Swipt is unreachable).
#[derive(Clone)]
struct Relay { swipt: Arc<Mutex<Swipt>>, token: Arc<Mutex<Option<String>>>, posts: Arc<Mutex<Vec<Value>>> }

struct Phone { client: ClientRef, got: Arc<Mutex<Vec<Value>>>, relay: Relay }

impl Phone {
    fn new(id: u64, swipt: &Arc<Mutex<Swipt>>) -> Phone {
        let got = Arc::new(Mutex::new(Vec::new()));
        let relay = Relay { swipt: swipt.clone(), token: Arc::new(Mutex::new(Some(SWIPT_TOKEN.into()))), posts: Arc::new(Mutex::new(Vec::new())) };
        let me: Arc<OnceLock<ClientRef>> = Arc::new(OnceLock::new());
        let (g, r, me2) = (got.clone(), relay.clone(), me.clone());
        let client = Client::new(id, Box::new(move |m: Value| {
            if m.get("op").as_str() == Some("phone_request") {
                r.posts.lock().unwrap().push(m.clone());
                let (r, me, m) = (r.clone(), me2.clone(), m.clone());
                rt::spawn("leash-relay", move || {
                    let token = r.token.lock().unwrap().clone();
                    let frame = match token {
                        None => obj! { "id" => m.get("id").clone(), "error" => "ECONNREFUSED" },
                        Some(t) => {
                            let (status, headers, body) = swipt_answer(&r.swipt, m.get("headers"), m.get("body").str_or_empty(), &t);
                            obj! { "id" => m.get("id").clone(), "status" => status, "headers" => headers, "body" => body }
                        }
                    };
                    if let Some(c) = me.get() { relay_answer(c, crate::protocol::from_value(&frame).unwrap()); }
                });
            }
            g.lock().unwrap().push(m);
        }), Map::new());
        let _ = me.set(client.clone());
        Phone { client, got, relay }
    }
    fn relaying(&self, on: bool) { self.client.set_prop("phoneRelay", on); }
    fn wait_op(&self, op: &str, pred: impl Fn(&Value) -> bool) -> Value {
        for _ in 0..800 {
            if let Some(m) = self.got.lock().unwrap().iter().find(|m| m.get("op").as_str() == Some(op) && pred(m)).cloned() { return m; }
            rt::sleep_ms(10);
        }
        panic!("no {} message", op);
    }
}

fn setup(home: &str, acp: bool) -> Hub {
    let mut env = platform::process_env();
    env.insert("MOCK_MCP_ACP".into(), if acp { "1".into() } else { String::new() });
    let h = Hub::new(HubOptions {
        id: "agy".into(), agent_command: node(), agent_args: vec![mock()], agent_env: env, log: Arc::new(|_| {}), home: home.into(),
        state_dir: Some(format!("{}/.leash", home)), locks: Locks::Off, idle_close_ms: 0, phone: Some(PhoneUse::factory(None, None)), ..Default::default()
    });
    h.start_agent();
    h
}

fn home() -> String {
    let d = std::env::temp_dir().join(format!("leash-phone-{}", crate::crypto::random_hex(6)));
    std::fs::create_dir_all(&d).unwrap();
    d.to_string_lossy().into_owned()
}

/// Prompt the mock to call js with the code and return what its "phone" server told it.
fn phone_turn(h: &Hub, p: &Phone, sid: &str, code: &str, extra: &str) -> Value {
    let text = format!("{}phone: {}", extra, code);
    h.handle_call(Some(&p.client), "session/prompt", obj! { "id" => crate::crypto::uuid(), "sessionId" => sid, "prompt" => vec![obj! { "type" => "text", "text" => text.as_str() }] }).unwrap();
    p.wait_op("update", |m| m.get("sessionId").as_str() == Some(sid) && m.at(&["update", "_meta", "mockPrompt"]).as_str() == Some(text.as_str()))
        .at(&["update", "_meta", "mockMcp"]).clone()
}
fn text_of(call: &Value) -> String { call.at(&["result", "content"]).items().iter().map(|b| b.get("text").str_or_empty().to_string()).collect() }

#[test]
fn a_conversation_with_phone_use_lists_swipts_tools_and_runs_js_through_leash() {
    let (dir, sw) = (home(), Arc::new(Mutex::new(Swipt::default())));
    let h = setup(&dir, true);
    let (phone, mac) = (Phone::new(1, &sw), Phone::new(2, &sw));
    h.attach_client(&phone.client);
    h.attach_client(&mac.client);
    assert!(h.agent_summary().phone_use);
    phone.relaying(true);

    let ns = h.handle_call(Some(&phone.client), "session/new", obj! { "cwd" => dir.as_str(), "phoneUse" => true }).unwrap();
    assert_eq!(ns.get("phoneUse"), &Value::Bool(true));
    let sid = ns.get("sessionId").to_js_string();
    let mcp = phone_turn(&h, &phone, &sid, "6 * 7", "");
    let servers = mcp.get("servers").items();
    assert_eq!(servers.len(), 1);
    assert_eq!((servers[0].get("type").as_str(), servers[0].get("name").as_str()), (Some("acp"), Some("phone")));
    assert!(servers[0].get("serverId").str_or_empty().starts_with("leash-phone-"));
    let d = mcp.at(&["setup", "discover", "result"]);
    assert_eq!(d.get("supportedVersions").to_json(), r#"["2026-07-28"]"#);
    assert_eq!(d.get("ttlMs").as_i64(), Some(0));
    assert_eq!(d.get("cacheScope").as_str(), Some("private"));
    assert_eq!(d.at(&["_meta", "io.modelcontextprotocol/serverInfo", "name"]).as_str(), Some("leash-phone"));
    assert!(d.get("instructions").str_or_empty().contains("Never operate Leash itself"));
    let tools = mcp.at(&["setup", "list", "result", "tools"]).items();
    assert_eq!(tools.iter().map(|t| t.get("name").to_js_string()).collect::<Vec<_>>(), ["js", "js_api"]);
    assert_eq!(tools[1].at(&["inputSchema", "properties", "modules", "type"]).as_str(), Some("array"));
    assert!(tools[0].get("execution").is_null(), "only the fields of a tool definition pass");
    assert_eq!(mcp.at(&["call", "result", "isError"]), &Value::Bool(false));
    assert_eq!(text_of(mcp.get("call")), "ran 6 * 7 in swipt-session-1");
    {
        let s = sw.lock().unwrap();
        assert_eq!(s.seen.iter().map(|x| x.0.as_str()).collect::<Vec<_>>(), ["initialize", "notifications/initialized", "tools/list", "tools/call"]);
        assert!(s.seen[1..].iter().all(|x| x.1.as_deref() == Some("swipt-session-1") && x.2.as_deref() == Some("2025-06-18")));
    }
    // the phone was handed bodies and MCP headers only; the Mac got none of it
    let posts = phone.relay.posts.lock().unwrap().clone();
    let mut keys: Vec<String> = posts.last().unwrap().get("headers").as_object().unwrap().keys().cloned().collect();
    keys.sort();
    assert_eq!(keys, ["accept", "content-type", "mcp-protocol-version", "mcp-session-id"]);
    assert!(mac.relay.posts.lock().unwrap().is_empty());
    let boom = phone_turn(&h, &phone, &sid, "boom()", "");
    assert_eq!(boom.at(&["call", "result", "isError"]), &Value::Bool(true));
    assert_eq!(text_of(boom.get("call")), "ReferenceError: boom");
    // an unknown tool is the agent's mistake (an MCP error), a server it never declared a failure of the binding
    assert_eq!(phone_turn(&h, &phone, &sid, "a", "strangetool ").at(&["call", "error", "code"]).as_f64(), Some(-32602.0));
    assert_eq!(phone_turn(&h, &phone, &sid, "b", "strayserver ").at(&["call", "rpcError", "code"]).as_f64(), Some(-33001.0));
    // Stop: the agent cancels its request, the script on the phone is ended, and Swipt's word on it is the result
    let stopped = phone_turn(&h, &phone, &sid, "hang forever", "giveup ");
    assert_eq!(text_of(stopped.get("call")), "the call was cancelled");
    assert_eq!(sw.lock().unwrap().seen.last().unwrap().0, "notifications/cancelled");
    assert_eq!(h.handle_call(Some(&mac.client), "bridge/attach", obj! { "sessionId" => sid.as_str() }).unwrap().get("phoneUse"), &Value::Bool(true));
    let plain = h.handle_call(Some(&mac.client), "session/new", obj! { "cwd" => dir.as_str() }).unwrap();
    assert_eq!(plain.get("phoneUse"), &Value::Bool(false));
    h.stop();
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn a_phone_that_cannot_be_used_is_a_tool_result_and_phone_use_is_remembered() {
    let (dir, sw) = (home(), Arc::new(Mutex::new(Swipt::default())));
    let h = setup(&dir, true);
    let phone = Phone::new(1, &sw);
    h.attach_client(&phone.client);
    // no Leash with Phone Use is connected: the harness still gets its tool list (the built-in copy)
    let sid = h.handle_call(Some(&phone.client), "session/new", obj! { "cwd" => dir.as_str(), "phoneUse" => true }).unwrap().get("sessionId").to_js_string();
    let none = phone_turn(&h, &phone, &sid, "nobody", "");
    let names: Vec<String> = none.at(&["setup", "list", "result", "tools"]).items().iter().map(|t| t.get("name").to_js_string()).collect();
    assert_eq!(names, FALLBACK_TOOLS.iter().map(|t| t.get("name").to_js_string()).collect::<Vec<_>>());
    assert!(text_of(none.get("call")).contains("Leash is not connected on an iPhone with Phone Use set up"));
    phone.relaying(true);
    *phone.relay.token.lock().unwrap() = Some("wrong-token".into());
    assert!(text_of(phone_turn(&h, &phone, &sid, "token", "").get("call")).contains("Swipt refused the token"));
    *phone.relay.token.lock().unwrap() = None;
    assert!(text_of(phone_turn(&h, &phone, &sid, "refused", "").get("call")).contains("Leash could not reach Swipt on the phone (ECONNREFUSED). Swipt has to be running"));
    *phone.relay.token.lock().unwrap() = Some(SWIPT_TOKEN.into());
    assert_eq!(text_of(phone_turn(&h, &phone, &sid, "ok", "").get("call")), "ran ok in swipt-session-1");
    // Swipt forgot the session (idle for an hour, or restarted): a new one, and the call goes through
    sw.lock().unwrap().sessions.clear();
    assert_eq!(text_of(phone_turn(&h, &phone, &sid, "three", "").get("call")), "ran three in swipt-session-2");
    // Leash goes away in the middle of a call (iOS suspended it)
    let (h2, c2, s2) = (h.clone(), phone.client.clone(), sid.clone());
    rt::spawn("hang", move || { let _ = h2.handle_call(Some(&c2), "session/prompt", obj! { "id" => crate::crypto::uuid(), "sessionId" => s2.as_str(), "prompt" => vec![obj! { "type" => "text", "text" => "phone: hang" }] }); });
    for _ in 0..300 { if sw.lock().unwrap().calls.iter().any(|c| c == "hang") { break; } rt::sleep_ms(10); }
    relay_closed(&phone.client);
    let gone = phone.wait_op("update", |m| m.at(&["update", "_meta", "mockPrompt"]).as_str() == Some("phone: hang"));
    assert!(text_of(gone.at(&["update", "_meta", "mockMcp", "call"])).contains("Leash lost its connection to the bridge during the call"));
    // a bridge started later knows which conversations have the phone
    let file = format!("{}/.leash/phone-use-agy.json", dir);
    let saved = json::parse(&std::fs::read_to_string(&file).unwrap()).unwrap();
    assert_eq!(saved.get("sessions").as_object().unwrap().keys().cloned().collect::<Vec<_>>(), [sid.clone()]);
    let later = PhoneUse::new(PhoneCtx { clients: Clients::new(), state_file: Some(file), version: "0", log: Arc::new(|_| {}) }, None, None);
    assert!(later.has(&sid));
    assert_eq!(later.declarations(&sid)[0].get("serverId"), saved.get("sessions").get(&sid));
    assert!(later.declarations("some-other-session").is_empty());
    h.stop();
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn an_agent_without_mcp_over_acp_is_refused_phone_use() {
    let dir = home();
    let h = setup(&dir, false);
    assert!(!h.agent_summary().phone_use);
    let e = h.handle_call(None, "session/new", obj! { "cwd" => dir.as_str(), "phoneUse" => true }).unwrap_err();
    assert!(e.code == -32601 && e.message.contains("no MCP over ACP"));
    assert_eq!(h.handle_call(None, "session/new", obj! { "cwd" => dir.as_str() }).unwrap().get("phoneUse"), &Value::Bool(false));
    h.stop();
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn operate_is_listed_only_with_jev_and_a_missing_phone_is_a_tool_result() {
    let ctx = || PhoneCtx { clients: Clients::new(), state_file: None, version: "0", log: Arc::new(|_| {}) };
    let off = PhoneUse::new(ctx(), None, None);
    let id = off.declare().get("serverId").to_js_string();
    let list = off.handle(obj! { "serverId" => id.as_str(), "method" => "tools/list", "params" => Value::object() }, Cancel::new()).unwrap();
    assert!(!list.at(&["result", "tools"]).items().iter().any(|t| t.get("name").as_str() == Some("operate")));
    let jev = JevSettings { key: "k".into(), model: "m".into(), url: "http://jev.invalid".into() };
    let on = PhoneUse::new(ctx(), Some(jev), None);
    let id = on.declare().get("serverId").to_js_string();
    let list = on.handle(obj! { "serverId" => id.as_str(), "method" => "tools/list", "params" => Value::object() }, Cancel::new()).unwrap();
    assert!(list.at(&["result", "tools"]).items().iter().any(|t| t.get("name").as_str() == Some("operate")));
    let r = on.handle(obj! { "serverId" => id.as_str(), "method" => "tools/call", "params" => obj! { "name" => "operate", "arguments" => obj! { "goal" => "g" } } }, Cancel::new()).unwrap();
    assert_eq!(r.at(&["result", "isError"]), &Value::Bool(true));
    assert!(text_of(&r).contains("Leash is not connected"));
    assert_eq!(on.handle(obj! { "serverId" => "nope", "method" => "tools/list" }, Cancel::new()).unwrap_err().code, -33001);
}
