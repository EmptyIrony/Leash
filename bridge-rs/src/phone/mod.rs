//! Phone use: an MCP server named "phone" that Leash serves to the agent, backed by Swipt (https://swipt.io) on the
//! iPhone that shows the conversation.
//!
//!   agent's harness ── mcp/message (ACP) ──▶ bridge ── phone_request (WebSocket) ──▶ Leash ── HTTP POST ──▶ Swipt
//!
//! The bridge speaks MCP on both sides. To the harness it is a server of MCP 2026-07-28 carried over the ACP
//! connection ("type": "acp" in mcpServers; no handshake, every request stands alone). To Swipt it is a client of
//! the session-ful Streamable HTTP transport (swipt.rs). Leash on the phone only posts the bodies the bridge hands it
//! to the Swipt URL in its Settings and adds the token, which never leaves the phone.

pub mod api;
pub mod swipt;

use crate::acp::{RpcError, RpcResult};
use crate::client::{relay_client, relay_post, Clients};
use crate::hub::{LogFn, PhoneApi, PhoneCtx, PhoneFactory};
use crate::jev::JevSettings;
use crate::json::{self, Value};
use crate::net::FetchFn;
use crate::operate::{self, Memory, OpError, OPERATE_TOOL};
use crate::rt::{self, Cancel};
use std::collections::{HashMap, VecDeque};
use std::sync::{Arc, LazyLock, Mutex};
use swipt::SwiptClient;

pub const PHONE_SERVER: &str = "phone";
/// What the harness speaks over mcp/message (the only revision of that binding).
pub const MCP_VERSION: &str = "2026-07-28";
const META_SERVER_INFO: &str = "io.modelcontextprotocol/serverInfo";
/// A script with no time limit of its own.
const CALL_TIMEOUT_MS: u64 = 15 * 60 * 1000;
/// On top of a script's own timeoutMs: the way to the phone and back.
const CALL_SLACK_MS: u64 = 30 * 1000;
/// The live tool list is asked for while the harness connects (session/new waits on it).
const LIST_TIMEOUT_MS: u64 = 4000;
const MAX_REMEMBERED: usize = 500;

const INSTRUCTIONS: &str = concat!(
    "Controls the iPhone this conversation is shown on, through Swipt. js runs JavaScript on the phone; read js_api once before the first js call (it gives what operating the phone needs; more by module). ",
    "The conversation is shown by the Leash app on that same phone. Leash goes to the background while you operate other apps, and the user may be watching the screen. ",
    "Never operate Leash itself: do not tap its Allow or Deny buttons, its notifications or its Live Activity, and do not type into it. Approvals are the user's to give. ",
    "When a call says the phone is unavailable, tell the user what it said instead of calling again and again. ",
    "If there is an operate tool, prefer it for getting through an app (navigating, finding a page or a control): it takes many taps per call. Name the way when you know it. Do the rest with js.");

/// Swipt's tools as of its 2026-11 builds, for when the phone cannot be asked (the harness lists tools as it connects).
pub static FALLBACK_TOOLS: LazyLock<Vec<Value>> = LazyLock::new(|| vec![
    obj! { "name" => "js", "title" => "Control the device",
        "description" => "Run JavaScript on the device; import declarations and import() load the modules that js_api describes",
        "inputSchema" => obj! { "type" => "object", "properties" => obj! { "code" => obj! { "type" => "string", "description" => "JavaScript with top-level await" },
            "timeoutMs" => obj! { "type" => "number", "description" => "Time limit in milliseconds" } }, "required" => vec!["code"], "additionalProperties" => false },
        "_meta" => obj! { "anthropic/alwaysLoad" => true } },
    obj! { "name" => "js_api", "title" => "Device JavaScript API", "description" => "TypeScript declarations of the js globals and modules",
        "inputSchema" => obj! { "type" => "object", "properties" => Value::object(), "additionalProperties" => false },
        "annotations" => obj! { "readOnlyHint" => true, "idempotentHint" => true }, "_meta" => obj! { "anthropic/alwaysLoad" => true } },
    obj! { "name" => "js_reset", "title" => "Reset the JavaScript session", "description" => "Reset the js session",
        "inputSchema" => obj! { "type" => "object", "properties" => Value::object(), "additionalProperties" => false } },
]);
const TOOL_KEYS: [&str; 7] = ["name", "title", "description", "inputSchema", "outputSchema", "annotations", "_meta"];

/// Why the phone could not be used; text() is what the agent reads as the tool's result.
#[derive(Debug, Clone, PartialEq)]
pub struct PhoneError { pub kind: String, pub detail: String }

impl PhoneError {
    pub fn new(kind: &str, detail: impl Into<String>) -> PhoneError { PhoneError { kind: kind.into(), detail: detail.into() } }
    pub fn text(&self) -> String {
        let d = if self.detail.is_empty() { String::new() } else { format!(" ({})", self.detail) };
        match self.kind.as_str() {
            "no-phone" => "The phone is unavailable: Leash is not connected on an iPhone with Phone Use set up (Leash Settings: Phone Use, the Swipt MCP URL).".into(),
            "gone" => format!("The phone is unavailable: Leash lost its connection to the bridge during the call{}. iOS may have suspended Leash in the background; the call may or may not have run.", d),
            "timeout" => format!("The phone did not answer in time{}. iOS may have suspended Leash in the background, or the script is still running in Swipt.", d),
            "unreachable" => format!("Leash could not reach Swipt on the phone{}. Swipt has to be running with its API on (Swipt: Developer, API, Local Network) and its loopback VPN connected, at the URL set in Leash Settings.", d),
            "auth" => format!("Swipt refused the token set in Leash Settings (Phone Use){}.", d),
            "refused" => format!("Swipt refused the request{}. It answers only to a Host it knows: the Swipt URL in Leash Settings has to use 127.0.0.1 as its host.", d),
            "cancelled" => "The call was cancelled before it reached the phone.".into(),
            _ => format!("Swipt did not give a usable answer{}.", d),
        }
    }
}

impl std::fmt::Display for PhoneError {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        if self.detail.is_empty() { f.write_str(&self.kind) } else { write!(f, "{}: {}", self.kind, self.detail) }
    }
}

fn text(t: impl Into<String>, is_error: bool) -> Value {
    obj! { "resultType" => "complete", "content" => vec![obj! { "type" => "text", "text" => t.into() }], "isError" => is_error }
}

struct Server { swipt: SwiptClient, operate: Mutex<Memory> }

#[derive(Default)]
struct State {
    servers: HashMap<String, Arc<Server>>,
    /// sessionId -> serverId, oldest first (persisted)
    by_session: VecDeque<(String, String)>,
    /// Swipt's own list, once a phone gave it
    tools: Option<Vec<Value>>,
}

/// One per hub: which conversations have the phone, and the answers to their mcp/message requests.
pub struct PhoneUse {
    clients: Clients,
    state_file: Option<String>,
    version: String,
    log: LogFn,
    jev: Option<JevSettings>,
    fetch: Option<FetchFn>,
    st: Mutex<State>,
}

impl PhoneUse {
    pub fn new(ctx: PhoneCtx, jev: Option<JevSettings>, fetch: Option<FetchFn>) -> PhoneUse {
        let mut st = State::default();
        if let Some(f) = &ctx.state_file {
            if let Ok(v) = std::fs::read_to_string(f).map_err(|_| ()).and_then(|s| json::parse(&s).map_err(|_| ())) {
                if let Some(m) = v.get("sessions").as_object() { for (sid, id) in m.iter() { st.by_session.push_back((sid.clone(), id.to_js_string())); } }
            }
        }
        PhoneUse { clients: ctx.clients, state_file: ctx.state_file, version: ctx.version.into(), log: ctx.log, jev, fetch, st: Mutex::new(st) }
    }

    /// What a hub takes to make one: Jev (and the way out to it) turn on the operate tool.
    pub fn factory(jev: Option<JevSettings>, fetch: Option<FetchFn>) -> PhoneFactory {
        Arc::new(move |ctx| Arc::new(PhoneUse::new(ctx, jev.clone(), fetch.clone())) as Arc<dyn PhoneApi>)
    }

    fn log(&self, s: impl AsRef<str>) { (self.log)(format!("phone use: {}", s.as_ref())) }

    fn server(&self, st: &mut State, server_id: &str) -> Arc<Server> {
        if let Some(s) = st.servers.get(server_id) { return s.clone(); }
        let clients = self.clients.clone();
        let post: swipt::PostFn = Arc::new(move |body, headers, timeout| relay_post(relay_client(&clients.list()).as_ref(), Value::from(body), headers, timeout));
        let s = Arc::new(Server { swipt: SwiptClient::new(post, &self.version), operate: Mutex::new(Memory::default()) });
        st.servers.insert(server_id.to_string(), s.clone());
        s
    }

    fn save(&self, st: &mut State) {
        let Some(file) = &self.state_file else { return };
        while st.by_session.len() > MAX_REMEMBERED { st.by_session.pop_front(); }
        let mut sessions = Value::object();
        for (sid, id) in &st.by_session { sessions.set(sid.clone(), id.as_str()); }
        let r = (|| -> std::io::Result<()> {
            if let Some(dir) = std::path::Path::new(file).parent() {
                std::fs::create_dir_all(dir)?;
                #[cfg(unix)]
                { use std::os::unix::fs::PermissionsExt; let _ = std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700)); }
            }
            crate::config::write_private(file, &(obj! { "sessions" => sessions }.to_json_pretty() + "\n"))
        })();
        if let Err(e) = r { self.log(format!("could not save {}: {}", file, e)); }
    }

    /// Swipt's own list when a phone answers quickly, else the last one it gave, else the built-in copy.
    fn list(&self, e: &Server) -> Vec<Value> {
        if relay_client(&self.clients.list()).is_some() {
            match e.swipt.request("tools/list", Value::object(), LIST_TIMEOUT_MS, None) {
                Ok(r) => {
                    let tools: Vec<Value> = r.get("tools").items().iter().filter(|t| t.get("name").is_string()).map(|t| {
                        let mut o = Value::object();
                        for k in TOOL_KEYS { if t.has(k) { o.set(k, t.get(k).clone()); } }
                        o
                    }).collect();
                    if !tools.is_empty() { self.st.lock().unwrap().tools = Some(tools); }
                }
                Err(err) => {
                    let has = self.st.lock().unwrap().tools.is_some();
                    self.log(format!("tools/list from the phone failed ({}); using {}", err, if has { "the last list" } else { "the built-in list" }));
                }
            }
        }
        let mut out: Vec<Value> = self.st.lock().unwrap().tools.clone().unwrap_or_else(|| FALLBACK_TOOLS.clone()).iter().map(api::own_api).collect();
        // operate is the bridge's own (operate/): only with a TypeSafe key in the bridge config
        if self.jev.is_some() { out.push(OPERATE_TOOL.clone()); }
        out
    }

    fn call(&self, e: &Server, params: &Value, cancel: &Cancel) -> Value {
        let name = params.get("name").clone();
        let args = if params.get("arguments").is_object() { params.get("arguments").clone() } else { Value::object() };
        if name.as_str() == Some("operate") && self.jev.is_some() { return self.operate(e, &args, cancel); }
        let known = self.st.lock().unwrap().tools.clone().unwrap_or_else(|| FALLBACK_TOOLS.clone()).iter().any(|t| t.get("name") == &name);
        if !known { return obj! { "error" => obj! { "code" => -32602, "message" => format!("Unknown tool: {}", name.to_js_string()) } }; }
        let name = name.to_js_string();
        let own = args.get("timeoutMs").as_f64().unwrap_or(f64::NAN);
        let timeout_ms = if own > 0.0 { own as u64 + CALL_SLACK_MS } else { CALL_TIMEOUT_MS };
        // js_api takes no arguments in Swipt: modules is ours
        let sent = obj! { "name" => name.as_str(), "arguments" => if name == "js_api" { Value::object() } else { args.clone() } };
        match e.swipt.request("tools/call", sent, timeout_ms, Some(cancel)) {
            Ok(r) => {
                let Some(content) = r.get("content").as_array() else {
                    let shown: String = r.to_json().chars().take(200).collect();
                    return obj! { "result" => text(format!("Swipt did not answer with a tool result ({}).", shown), true) };
                };
                if name == "js_api" && r.get("isError") != &Value::Bool(true) && content.len() == 1 && content[0].get("type").as_str() == Some("text") {
                    return obj! { "result" => text(api::api_digest(content[0].get("text").str_or_empty(), args.get("modules")), false) };
                }
                let mut out = obj! { "resultType" => "complete", "content" => content.clone() };
                if r.has("structuredContent") { out.set("structuredContent", r.get("structuredContent").clone()); }
                out.set("isError", r.get("isError") == &Value::Bool(true));
                obj! { "result" => out }
            }
            Err(err) => {
                self.log(format!("{} failed: {}", name, err));
                obj! { "result" => text(err.text(), true) }
            }
        }
    }

    /// operate: the loop runs here, each step one js call on the phone and one Jev request.
    fn operate(&self, e: &Server, args: &Value, cancel: &Cancel) -> Value {
        let js = |code: &str, timeout_ms: u64| -> Result<String, OpError> {
            let r = e.swipt.request("tools/call", obj! { "name" => "js", "arguments" => obj! { "code" => code, "timeoutMs" => timeout_ms } }, timeout_ms + CALL_SLACK_MS, Some(cancel))
                .map_err(OpError::Phone)?;
            let t: String = r.get("content").items().iter().map(|b| b.get("text").as_str().unwrap_or("")).collect();
            if r.get("isError").truthy() {
                return Err(OpError::Phone(PhoneError::new("protocol", format!("the step script failed on the phone: {}", t.chars().take(300).collect::<String>()))));
            }
            Ok(t)
        };
        let started = rt::now_ms();
        let fetch = self.fetch.clone().unwrap_or_else(|| crate::net::no_fetch("no way out to the internet (the sidecar is not running)"));
        let log = |s: String| self.log(s.chars().take(300).collect::<String>());
        let mut memory = e.operate.lock().unwrap();
        let r = operate::operate(args, operate::Ctx { js: &js, jev: self.jev.as_ref().unwrap(), memory: &mut memory, cancel: Some(cancel), fetch: &fetch, log: &log });
        match r {
            Ok(mut r) => {
                self.log(format!("operate {} after {} steps, {} ms ({})", r.get("status").to_js_string(), r.get("steps").items().len(), rt::now_ms() - started, r.get("why").to_js_string()));
                r.set("ms", rt::now_ms() - started);
                obj! { "result" => text(r.to_json_pretty_indent(1), false) }
            }
            Err(err) => {
                self.log(format!("operate failed: {}", err));
                obj! { "result" => match err {
                    OpError::Phone(p) => text(p.text(), true),
                    OpError::Jev(j) => text(format!("{}. operate did not act on it; carry on with js.", j), true),
                    OpError::Other(s) => text(format!("operate failed: {}", s), true),
                } }
            }
        }
    }
}

impl PhoneApi for PhoneUse {
    /// The mcpServers entry for a conversation about to be created; bind() once its id is known, drop_server() if it failed.
    fn declare(&self) -> Value {
        let server_id = format!("leash-phone-{}", crate::crypto::uuid());
        self.server(&mut self.st.lock().unwrap(), &server_id);
        obj! { "type" => "acp", "name" => PHONE_SERVER, "serverId" => server_id }
    }

    fn bind(&self, server_id: &str, session_id: &str) {
        let mut st = self.st.lock().unwrap();
        if !st.servers.contains_key(server_id) { return; }
        st.by_session.retain(|(s, _)| s != session_id);
        st.by_session.push_back((session_id.to_string(), server_id.to_string()));
        self.save(&mut st);
    }

    fn drop_server(&self, server_id: &str) { self.st.lock().unwrap().servers.remove(server_id); }

    fn has(&self, session_id: &str) -> bool { self.st.lock().unwrap().by_session.iter().any(|(s, _)| s == session_id) }

    /// mcpServers for loading or resuming a conversation: the same server as when it was created, so its tools stay.
    fn declarations(&self, session_id: &str) -> Vec<Value> {
        let mut st = self.st.lock().unwrap();
        let Some(server_id) = st.by_session.iter().find(|(s, _)| s == session_id).map(|(_, id)| id.clone()) else { return Vec::new() };
        self.server(&mut st, &server_id);
        vec![obj! { "type" => "acp", "name" => PHONE_SERVER, "serverId" => server_id }]
    }

    /// An mcp/message request of the agent: {result} or {error} (an inner MCP answer); an RpcError of the binding when
    /// the server is not one of ours. A phone that cannot be used is a tool result the model reads (isError), never a
    /// failure of the server: the harness would drop its tools for the conversation. Cancelling (the agent gave up on
    /// the request: Stop) ends a script that is running on the phone.
    fn handle(&self, params: Value, cancel: Cancel) -> RpcResult {
        let server_id = params.get("serverId").to_js_string();
        let Some(e) = self.st.lock().unwrap().servers.get(&server_id).cloned() else {
            return Err(RpcError::new(-33001, format!("no MCP server {} on this connection", server_id)));
        };
        let p = if params.get("params").is_object() { params.get("params").clone() } else { Value::object() };
        Ok(match params.get("method").str_or_empty() {
            "server/discover" => {
                let mut meta = Value::object();
                meta.set(META_SERVER_INFO, obj! { "name" => "leash-phone", "title" => "Leash Phone Use", "version" => self.version.as_str() });
                obj! { "result" => obj! { "resultType" => "complete", "supportedVersions" => vec![MCP_VERSION], "capabilities" => obj! { "tools" => Value::object() },
                    "ttlMs" => 0, "cacheScope" => "private", "instructions" => INSTRUCTIONS, "_meta" => meta } }
            }
            "tools/list" => obj! { "result" => obj! { "resultType" => "complete", "tools" => self.list(&e) } },
            "tools/call" => self.call(&e, &p, &cancel),
            m => obj! { "error" => obj! { "code" => -32601, "message" => format!("Method not found: {}", m) } },
        })
    }
}

#[cfg(test)]
mod tests;
