//! Antigravity MCP call recognition and `toolCallId` tracking.
//!
//! Antigravity reaches an MCP server's tool through `call_mcp_tool {ServerName, ToolName, Arguments}` (since 1.5.26;
//! older / eager servers may use `mcp_<wire_server>_<tool>`). Because `agy` shares one process-wide MCP server map
//! across all sessions, each Antigravity stdio session gets a unique wire name (`<ext>_<8-hex>`, e.g.
//! `leash_workspace_a1d74c2f`, `team_12345678`, `project_89abcdef`) from `ExtensionHost`.
//!
//! This module is the single recognizer for Antigravity MCP calls across tool rows, cards, `own_tool`, and permission
//! gating:
//! - `mcp_call(u)` parses structured `call_mcp_tool` wrappers (accepting object or JSON-string `Arguments`, rejecting
//!   contradicting `args`/`rawInput` and never trusting `title`).
//! - `Calls::resolve(session, u, ws_wires)` additionally ties bare `session/request_permission` or `tool_call_update`
//!   frames lacking names/args to their prior `tool_call` in the same session by `toolCallId` (tainting the id on any
//!   contradiction), and matches eager `mcp_<wire>_<tool>` names only against the session's exact active `ws_wires`
//!   (no prefix matching on `"leash_workspace"`).
//! - `shape(call)` formats names and keys only for safe diagnostic logging.

use super::args;
use crate::json::{self, Value};
use std::collections::VecDeque;

const LAZY: &str = "call_mcp_tool";
/// Calls that are kept in mind until they end; one that never ends makes room some day.
const MAX_CALLS: usize = 200;

/// Structured fields of an Antigravity `call_mcp_tool` event or permission `toolCall` (any MCP server).
/// Never inspects `title`, rejects contradicting `args` / `rawInput`, and accepts JSON-string `Arguments`.
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct McpCall {
    pub server: String,
    pub tool: String,
    pub input: Option<Value>,
}

#[derive(Clone, Debug, PartialEq)]
enum Said {
    /// A recognized MCP call with exact server name, tool name, and arguments as far as present.
    Call { server: String, tool: String, input: Option<Value> },
    /// Another tool, or contradicting / invalid fields (taints the `toolCallId`).
    Other,
    /// No structured identifying fields on this frame (may inherit from an earlier `tool_call`).
    Nothing,
}

/// Active Antigravity MCP calls tracked by `(session, toolCallId)`.
#[derive(Default)]
pub struct Calls {
    known: VecDeque<(String, Said)>,
    /// The log has the shape of the first Auto workspace request handled by the gate (one is enough).
    pub logged: bool,
}

/// A resolved Antigravity MCP call, with `call` normalized to `call_mcp_tool` carrying the exact wire `ServerName`.
pub(crate) struct Resolved {
    pub server: String,
    pub tool: String,
    pub input: Option<Value>,
    pub call: Value,
}

pub(crate) fn known_workspace_tool(t: &str) -> bool { args::kind_of(t).is_some() || t == "ReadSkill" }

/// Recognizes an Antigravity `call_mcp_tool` wrapper (with `name == "call_mcp_tool"`, or missing `name` when the
/// wrapper object contains only `ServerName` / `ToolName` / `Arguments` / `AGY_NOTES`). Returns `None` on missing
/// server/tool names, unknown wrapper keys, or contradictions between `args` and `rawInput`.
pub(crate) fn mcp_call(u: &Value) -> Option<McpCall> {
    let name = u.get("name");
    let named_lazy = match name.as_str() {
        Some(LAZY) => true,
        None if name.is_null() => false,
        _ => return None,
    };
    let inputs = non_empty_inputs(u);
    if inputs.is_empty() { return None; }
    let mut parsed = inputs.into_iter().map(|v| parse_wrapper(named_lazy, v));
    let first = parsed.next()??;
    parsed.all(|next| next.as_ref() == Some(&first)).then_some(first)
}

fn non_empty_inputs(u: &Value) -> Vec<&Value> {
    ["rawInput", "args"].into_iter()
        .map(|k| u.get(k))
        .filter(|v| v.truthy() && !v.as_object().is_some_and(|m| m.is_empty()))
        .collect()
}

fn parse_wrapper(named_lazy: bool, raw: &Value) -> Option<McpCall> {
    let obj = object(raw)?;
    if !named_lazy {
        let exact = obj.as_object().is_some_and(|m| {
            m.keys().all(|k| matches!(k.as_str(), "ServerName" | "ToolName" | "Arguments") || args::AGY_NOTES.contains(&k.as_str()))
        });
        if !exact { return None; }
    }
    let server = obj.get("ServerName").as_str().filter(|s| !s.is_empty())?;
    let tool = obj.get("ToolName").as_str().filter(|t| !t.is_empty())?;
    let input = object(obj.get("Arguments"));
    Some(McpCall { server: server.to_string(), tool: tool.to_string(), input })
}

impl Calls {
    /// Inspects an Antigravity tool event or permission `toolCall`. Returns `Some(Resolved)` whenever the call is
    /// identified as an MCP call (directly or via an earlier `tool_call` with the same `(session, toolCallId)`).
    /// `ws_wires` are the session's exact active workspace wire names from `ExtensionHost` (used only to recognize
    /// eager `mcp_<wire>_<tool>` names without any prefix guessing).
    pub(crate) fn resolve(&mut self, session: &str, u: &Value, ws_wires: &[String]) -> Option<Resolved> {
        let Said::Call { server, tool, input } = self.follow(session, u, ws_wires) else { return None };
        let mut call = u.clone();
        // an update that only adds output says nothing about the call, and the clients keep what they have
        let shows = ["args", "rawInput", "title", "name"].iter().any(|k| u.has(k)) || ended(u) || u.get("sessionUpdate").is_null();
        if !shows { return Some(Resolved { server, tool, input, call }); }
        call.set("name", LAZY);
        call.remove("args");
        call.set("rawInput", obj! {
            "ServerName" => server.as_str(),
            "ToolName" => tool.as_str(),
            "Arguments" => input.clone().unwrap_or_else(Value::object),
        });
        Some(Resolved { server, tool, input, call })
    }

    fn follow(&mut self, session: &str, u: &Value, ws_wires: &[String]) -> Said {
        let now = said(u, ws_wires);
        let Some(id) = u.get("toolCallId").as_str().filter(|i| !i.is_empty()) else { return now };
        let key = format!("{}\n{}", session, id);
        let before = self.known.iter().position(|(k, _)| *k == key).and_then(|i| self.known.remove(i)).map(|(_, s)| s);
        // a call that starts is a new one, also under an id that was there before
        let before = before.filter(|_| u.get("sessionUpdate").as_str() != Some("tool_call"));
        let both = match (before, now) {
            (Some(b), Said::Nothing) => b,
            (Some(Said::Call { server: bs, tool: bt, input: had }), Said::Call { server, tool, input })
                if bs == server && bt == tool =>
            {
                let input = match input {
                    Some(ref v) if !v.as_object().is_some_and(|m| m.is_empty()) => input,
                    _ => had.or(input),
                };
                Said::Call { server, tool, input }
            }
            (Some(Said::Call { .. } | Said::Other), _) => Said::Other,
            (_, n) => n,
        };
        if !ended(u) && both != Said::Nothing {
            self.known.push_back((key, both.clone()));
            if self.known.len() > MAX_CALLS { self.known.pop_front(); }
        }
        both
    }

    /// The turn is over, and with it every call of the conversation.
    pub(crate) fn forget(&mut self, session: &str) {
        self.known.retain(|(k, _)| k.split('\n').next() != Some(session));
    }
}

fn ended(u: &Value) -> bool { matches!(u.get("status").as_str(), Some("completed" | "failed" | "cancelled")) }

/// An input as an object: now and then it comes as JSON in a string.
fn object(v: &Value) -> Option<Value> {
    if v.is_object() { return Some(v.clone()); }
    v.as_str().and_then(|s| json::parse(s).ok()).filter(Value::is_object)
}

fn said(u: &Value, ws_wires: &[String]) -> Said {
    let name = u.get("name");
    let inputs = non_empty_inputs(u);
    if inputs.is_empty() { return one(name, None, ws_wires); }
    let mut all = inputs.into_iter().map(|v| match object(v) {
        Some(o) => one(name, Some(&o), ws_wires),
        None => Said::Other,
    });
    let first = all.next().unwrap_or(Said::Nothing);
    if all.all(|s| s == first) { first } else { Said::Other }
}

fn one(name: &Value, input: Option<&Value>, ws_wires: &[String]) -> Said {
    let wrapped = input.is_some_and(|i| i.has("ServerName") || i.has("ToolName"));
    let Some(n) = name.as_str() else {
        if !name.is_null() { return Said::Other; }
        let Some(i) = input else { return Said::Nothing };
        if !wrapped { return Said::Other; }
        return match parse_wrapper(false, i) {
            Some(c) => Said::Call { server: c.server, tool: c.tool, input: c.input },
            None => Said::Other,
        };
    };
    if n == LAZY {
        let Some(i) = input else { return Said::Nothing };
        return match parse_wrapper(true, i) {
            Some(c) => Said::Call { server: c.server, tool: c.tool, input: c.input },
            None => Said::Other,
        };
    }
    if !wrapped {
        for wire in ws_wires {
            let double = format!("mcp__{}__", wire);
            let single = format!("mcp_{}_", wire);
            if let Some(tool) = n.strip_prefix(double.as_str()).or_else(|| n.strip_prefix(single.as_str()))
                && known_workspace_tool(tool)
            {
                return Said::Call { server: wire.clone(), tool: tool.to_string(), input: input.cloned() };
            }
        }
    }
    Said::Other
}

/// What a request is made of, for the log: names and keys, never what was written into it.
pub(crate) fn shape(call: &Value) -> String {
    let keys = |v: &Value| match v {
        Value::Object(m) => format!("{{{}}}", m.keys().take(20).map(|k| clip(k)).collect::<Vec<_>>().join(",")),
        Value::Null => "-".into(),
        Value::String(_) => "text".into(),
        _ => "other".into(),
    };
    let word = |v: &Value| v.as_str().map(clip).unwrap_or_else(|| "-".into());
    let wrapper = |k: &str| {
        ["args", "rawInput"].iter()
            .filter_map(|i| object(call.get(i)))
            .map(|o| o.get(k).clone())
            .find(|v| !v.is_null())
            .map(|v| word(&v))
            .unwrap_or_else(|| "-".into())
    };
    let title = call.get("title").as_str().map(|t| if t.starts_with("MCP Tool") || t.starts_with("Run mcp_") { clip(t) } else { "(other)".into() });
    format!(
        "name={} title={} kind={} ServerName={} ToolName={} toolCall={} args={} rawInput={}",
        word(call.get("name")), title.unwrap_or_else(|| "-".into()), word(call.get("kind")), wrapper("ServerName"), wrapper("ToolName"),
        keys(call), keys(call.get("args")), keys(call.get("rawInput")),
    )
}

fn clip(s: &str) -> String { s.chars().take(60).map(|c| if c.is_control() { ' ' } else { c }).collect() }

#[cfg(test)]
mod tests {
    use super::*;

    fn v(j: &str) -> Value { json::parse(j).unwrap() }
    fn ws(wires: &[&str]) -> Vec<String> { wires.iter().map(|s| s.to_string()).collect() }
    fn ws_tool(c: &mut Calls, wires: &[String], j: &str) -> Option<String> {
        c.resolve("s", &v(j), wires)
            .filter(|r| wires.contains(&r.server) && known_workspace_tool(&r.tool))
            .map(|r| r.tool)
    }

    #[test]
    fn both_forms_of_a_call_are_the_same_tool() {
        let mut c = Calls::default();
        let wires = ws(&["leash_workspace_a1d74c2f"]);
        for j in [
            r#"{"toolCallId":"a","name":"call_mcp_tool","args":{"ServerName":"leash_workspace_a1d74c2f","ToolName":"Edit","Arguments":{"file_path":"a.rs","old_string":"a","new_string":"b"},"toolSummary":"x"}}"#,
            r#"{"toolCallId":"b","name":"call_mcp_tool","rawInput":{"ServerName":"leash_workspace_a1d74c2f","ToolName":"Edit","Arguments":"{\"file_path\":\"a.rs\",\"old_string\":\"a\",\"new_string\":\"b\"}"}}"#,
            r#"{"toolCallId":"c","title":"MCP Tool Edit","rawInput":{"ServerName":"leash_workspace_a1d74c2f","ToolName":"Edit","Arguments":{"file_path":"a.rs","old_string":"a","new_string":"b"}}}"#,
            r#"{"toolCallId":"d","name":"mcp_leash_workspace_a1d74c2f_Edit","args":{"file_path":"a.rs","old_string":"a","new_string":"b"}}"#,
        ] {
            let r = c.resolve("s", &v(j), &wires).expect(j);
            assert_eq!((r.server.as_str(), r.tool.as_str(), r.call.get("name").as_str()), ("leash_workspace_a1d74c2f", "Edit", Some("call_mcp_tool")));
            assert_eq!(r.call.at(&["rawInput", "ServerName"]).as_str(), Some("leash_workspace_a1d74c2f"));
            assert_eq!(r.call.at(&["rawInput", "ToolName"]).as_str(), Some("Edit"));
            assert_eq!(r.call.at(&["rawInput", "Arguments"]).to_json(), r#"{"file_path":"a.rs","old_string":"a","new_string":"b"}"#);
            assert!(!r.call.has("args"));
        }
    }

    #[test]
    fn what_is_not_said_or_said_twice_or_wrong_wire_name_is_not_tied() {
        let mut c = Calls::default();
        let wires = ws(&["leash_workspace_a1d74c2f"]);
        for j in [
            r#"{"toolCallId":"1","title":"MCP Tool Edit","kind":"other"}"#,
            r#"{"toolCallId":"2","title":"Run mcp_leash_workspace_a1d74c2f_Edit"}"#,
            r#"{"toolCallId":"3","name":"call_mcp_tool","args":{"ServerName":"notion","ToolName":"Edit","Arguments":{}}}"#,
            r#"{"toolCallId":"4","name":"call_mcp_tool","args":{"ToolName":"Edit","Arguments":{}}}"#,
            r#"{"toolCallId":"5","name":"call_mcp_tool","args":{"ServerName":"leash_workspace_a1d74c2f","ToolName":"Format","Arguments":{}}}"#,
            r#"{"toolCallId":"6","name":"call_mcp_tool","args":{"ServerName":"leash_workspace_a1d74c2f","ToolName":"Edit","Arguments":{}},"rawInput":{"ServerName":"notion","ToolName":"Edit","Arguments":{}}}"#,
            r#"{"toolCallId":"7","name":"run_command","args":{"ServerName":"leash_workspace_a1d74c2f","ToolName":"Edit","Arguments":{}}}"#,
            r#"{"toolCallId":"8","args":{"ServerName":"leash_workspace_a1d74c2f","ToolName":"Edit","Arguments":{},"CommandLine":"x"}}"#,
            r#"{"toolCallId":"9","name":"mcp_leash_workspace_Edit","args":{}}"#,
            r#"{"toolCallId":"10","name":"mcp_leash_workspace_a1d74c2f_Edit","args":{"ServerName":"notion","ToolName":"Edit"}}"#,
            r#"{"toolCallId":"11","name":"call_mcp_tool","args":{"ServerName":"leash_workspace","ToolName":"Edit","Arguments":{}}}"#,
            r#"{"toolCallId":"12","name":"call_mcp_tool","args":{"ServerName":"leash_workspace_deadbeef","ToolName":"Edit","Arguments":{}}}"#,
        ] { assert_eq!(ws_tool(&mut c, &wires, j), None, "{}", j); }
    }

    #[test]
    fn a_request_without_names_is_tied_by_the_call_before_it() {
        let mut c = Calls::default();
        let wires = ws(&["leash_workspace_a1d74c2f"]);
        let start = r#"{"sessionUpdate":"tool_call","toolCallId":"t","name":"call_mcp_tool","args":{"ServerName":"leash_workspace_a1d74c2f","ToolName":"Bash","Arguments":{"command":"ls"}}}"#;
        let bare = r#"{"toolCallId":"t","title":"MCP Tool Bash","kind":"other"}"#;
        assert_eq!(ws_tool(&mut c, &wires, bare), None);
        assert_eq!(ws_tool(&mut c, &wires, start).as_deref(), Some("Bash"));
        let r = c.resolve("s", &v(bare), &wires).unwrap();
        assert_eq!(r.call.at(&["rawInput", "Arguments"]).to_json(), r#"{"command":"ls"}"#);
        assert!(c.resolve("other conversation", &v(bare), &wires).is_none());
        // output on the way brings no input again; the end does, then the id is free
        assert!(!c.resolve("s", &v(r#"{"sessionUpdate":"tool_call_update","toolCallId":"t","status":"in_progress"}"#), &wires).unwrap().call.has("rawInput"));
        assert!(c.resolve("s", &v(r#"{"sessionUpdate":"tool_call_update","toolCallId":"t","status":"completed"}"#), &wires).unwrap().call.has("rawInput"));
        assert_eq!(ws_tool(&mut c, &wires, bare), None);

        // a new call under the same id, the end of the turn, and a request that contradicts the call
        ws_tool(&mut c, &wires, start);
        assert_eq!(ws_tool(&mut c, &wires, r#"{"sessionUpdate":"tool_call","toolCallId":"t","title":"MCP Tool Edit"}"#), None);
        assert_eq!(ws_tool(&mut c, &wires, bare), None);
        ws_tool(&mut c, &wires, start);
        c.forget("s");
        assert_eq!(ws_tool(&mut c, &wires, bare), None);
        ws_tool(&mut c, &wires, start);
        assert_eq!(ws_tool(&mut c, &wires, r#"{"toolCallId":"t","name":"call_mcp_tool","args":{"ServerName":"notion","ToolName":"Bash","Arguments":{}}}"#), None);
        assert_eq!(ws_tool(&mut c, &wires, bare), None, "it stays unclear");

        // bare request for a suffixed own_tool (team_<hex>) is also tied by toolCallId
        let team_start = r#"{"sessionUpdate":"tool_call","toolCallId":"tm1","name":"call_mcp_tool","args":{"ServerName":"team_12345678","ToolName":"hand_over","Arguments":{}}}"#;
        let team_bare = r#"{"toolCallId":"tm1","title":"MCP Tool hand_over","kind":"other"}"#;
        assert!(c.resolve("s", &v(team_start), &wires).is_some());
        let tr = c.resolve("s", &v(team_bare), &wires).expect("team bare request tied");
        assert_eq!((tr.server.as_str(), tr.tool.as_str()), ("team_12345678", "hand_over"));
    }

    #[test]
    fn the_log_gets_names_and_keys_only() {
        let s = shape(&v(r#"{"toolCallId":"t","title":"MCP Tool Edit","name":"call_mcp_tool","args":{"ServerName":"notion","ToolName":"Edit","Arguments":{"text":"private"}}}"#));
        assert_eq!(s, "name=call_mcp_tool title=MCP Tool Edit kind=- ServerName=notion ToolName=Edit toolCall={toolCallId,title,name,args} args={ServerName,ToolName,Arguments} rawInput=-");
        assert!(!s.contains("private"));
        assert!(shape(&v(r#"{"title":"Read private.txt"}"#)).contains("title=(other)"));
    }
}
