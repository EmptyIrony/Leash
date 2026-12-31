//! Antigravity reaches an MCP server's tool through one of its own: `call_mcp_tool {ServerName, ToolName, Arguments}` (since
//! 1.5.26; before, and for servers it loads at once, the tool is named `mcp_<server>_<tool>`). Its cards then say "MCP Tool
//! Edit" and nothing else. Here such a call gets the name and the input of the workspace tool it is for, so that the rest of
//! the bridge (cards.rs, the approval gate) sees the same call from either form.
//!
//! An update or an approval request that names no server is tied to the call it belongs to by its toolCallId. A title never
//! is proof of anything, and neither is a call that says two different things.

use super::{args, WORKSPACE_SERVER};
use crate::json::{self, Value};
use std::collections::VecDeque;

const LAZY: &str = "call_mcp_tool";
/// Calls that are kept in mind until they end; one that never ends makes room some day.
const MAX_CALLS: usize = 200;

#[derive(Clone, Debug, PartialEq)]
enum Said {
    /// A tool of the workspace, with its input as far as it is there.
    Ours { tool: String, input: Option<Value> },
    /// Another tool, or not clear.
    Other,
    Nothing,
}

/// The calls that run now, by conversation and toolCallId.
#[derive(Default)]
pub struct Calls {
    known: VecDeque<(String, Said)>,
    /// The log has the shape of a request that was tied to the workspace (one is enough).
    pub logged: bool,
}

/// A call of a workspace tool, in the shape that names the tool itself.
pub(crate) struct Plain { pub tool: String, pub call: Value }

/// Structured fields of an Antigravity `call_mcp_tool` event or permission `toolCall` (any MCP server).
/// Never inspects `title`, rejects contradicting `args` / `rawInput`, and accepts JSON-string `Arguments`.
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct McpCall {
    pub server: String,
    pub tool: String,
    pub input: Option<Value>,
}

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
    let inputs: Vec<&Value> = ["args", "rawInput"].into_iter().map(|k| u.get(k)).filter(|v| v.truthy()).collect();
    if inputs.is_empty() { return None; }
    let mut parsed = inputs.into_iter().map(|v| parse_wrapper(named_lazy, v));
    let first = parsed.next()??;
    parsed.all(|next| next.as_ref() == Some(&first)).then_some(first)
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
    /// What `u` (a tool event, or the toolCall of an approval request) is when it is about a tool of the workspace.
    pub(crate) fn plain(&mut self, session: &str, u: &Value) -> Option<Plain> {
        let Said::Ours { tool, input } = self.follow(session, u) else { return None };
        let mut call = u.clone();
        // an update that only adds output says nothing about the call, and the clients keep what they have
        let shows = ["args", "rawInput", "title", "name"].iter().any(|k| u.has(k)) || ended(u) || u.get("sessionUpdate").is_null();
        if !shows { return Some(Plain { tool, call }); }
        call.set("name", format!("mcp_{}_{}", WORKSPACE_SERVER, tool));
        call.remove("args");
        call.remove("rawInput");
        if let Some(i) = input { call.set("rawInput", i); }
        Some(Plain { tool, call })
    }

    fn follow(&mut self, session: &str, u: &Value) -> Said {
        let now = said(u);
        let Some(id) = u.get("toolCallId").as_str().filter(|i| !i.is_empty()) else { return now };
        let key = format!("{}\n{}", session, id);
        let before = self.known.iter().position(|(k, _)| *k == key).and_then(|i| self.known.remove(i)).map(|(_, s)| s);
        // a call that starts is a new one, also under an id that was there before
        let before = before.filter(|_| u.get("sessionUpdate").as_str() != Some("tool_call"));
        let both = match (before, now) {
            (Some(b), Said::Nothing) => b,
            (Some(Said::Ours { tool: b, input: had }), Said::Ours { tool, input }) if b == tool => Said::Ours { tool, input: input.or(had) },
            (Some(Said::Ours { .. } | Said::Other), _) => Said::Other,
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

fn known_tool(t: &str) -> bool { args::kind_of(t).is_some() || t == "ReadSkill" }

/// An input as an object: now and then it comes as JSON in a string.
fn object(v: &Value) -> Option<Value> {
    if v.is_object() { return Some(v.clone()); }
    v.as_str().and_then(|s| json::parse(s).ok()).filter(Value::is_object)
}

fn said(u: &Value) -> Said {
    let name = u.get("name");
    let inputs: Vec<&Value> = ["args", "rawInput"].into_iter().map(|k| u.get(k)).filter(|v| v.truthy()).collect();
    if inputs.is_empty() { return one(name, None); }
    let mut all = inputs.into_iter().map(|v| match object(v) { Some(o) => one(name, Some(&o)), None => Said::Other });
    let first = all.next().unwrap_or(Said::Nothing);
    if all.all(|s| s == first) { first } else { Said::Other }
}

fn one(name: &Value, input: Option<&Value>) -> Said {
    let wrapped = input.is_some_and(|i| i.has("ServerName") || i.has("ToolName"));
    let Some(n) = name.as_str() else {
        if !name.is_null() { return Said::Other; }
        let Some(i) = input.filter(|_| wrapped) else { return Said::Nothing };
        return match parse_wrapper(false, i) {
            Some(c) if c.server == WORKSPACE_SERVER && known_tool(&c.tool) => Said::Ours { tool: c.tool, input: c.input },
            _ => Said::Other,
        };
    };
    if n == LAZY {
        let Some(i) = input.filter(|i| i.as_object().is_some_and(|m| !m.is_empty())) else { return Said::Nothing };
        return match parse_wrapper(true, i) {
            Some(c) if c.server == WORKSPACE_SERVER && known_tool(&c.tool) => Said::Ours { tool: c.tool, input: c.input },
            _ => Said::Other,
        };
    }
    let bare = n.strip_prefix(&format!("mcp__{}__", WORKSPACE_SERVER)).or_else(|| n.strip_prefix(&format!("mcp_{}_", WORKSPACE_SERVER)));
    match bare.filter(|t| known_tool(t) && !wrapped) {
        Some(t) => Said::Ours { tool: t.to_string(), input: input.cloned() },
        None => Said::Other,
    }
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
    let wrapper = |k: &str| ["args", "rawInput"].iter().map(|i| call.get(i).get(k)).find(|v| !v.is_null()).map(word).unwrap_or_else(|| "-".into());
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
    fn tool(c: &mut Calls, j: &str) -> Option<String> { c.plain("s", &v(j)).map(|p| p.tool) }

    #[test]
    fn both_forms_of_a_call_are_the_same_tool() {
        let mut c = Calls::default();
        for j in [
            r#"{"toolCallId":"a","name":"call_mcp_tool","args":{"ServerName":"leash_workspace","ToolName":"Edit","Arguments":{"file_path":"a.rs","old_string":"a","new_string":"b"},"toolSummary":"x"}}"#,
            r#"{"toolCallId":"b","name":"call_mcp_tool","rawInput":{"ServerName":"leash_workspace","ToolName":"Edit","Arguments":"{\"file_path\":\"a.rs\",\"old_string\":\"a\",\"new_string\":\"b\"}"}}"#,
            r#"{"toolCallId":"c","title":"MCP Tool Edit","rawInput":{"ServerName":"leash_workspace","ToolName":"Edit","Arguments":{"file_path":"a.rs","old_string":"a","new_string":"b"}}}"#,
            r#"{"toolCallId":"d","name":"mcp_leash_workspace_Edit","args":{"file_path":"a.rs","old_string":"a","new_string":"b"}}"#,
        ] {
            let p = c.plain("s", &v(j)).expect(j);
            assert_eq!((p.tool.as_str(), p.call.get("name").as_str()), ("Edit", Some("mcp_leash_workspace_Edit")));
            assert_eq!(p.call.get("rawInput").to_json(), r#"{"file_path":"a.rs","old_string":"a","new_string":"b"}"#);
            assert!(!p.call.has("args"));
        }
    }

    #[test]
    fn what_is_not_said_or_said_twice_is_not_tied() {
        let mut c = Calls::default();
        for j in [
            r#"{"toolCallId":"1","title":"MCP Tool Edit","kind":"other"}"#,
            r#"{"toolCallId":"2","title":"Run mcp_leash_workspace_Edit"}"#,
            r#"{"toolCallId":"3","name":"call_mcp_tool","args":{"ServerName":"notion","ToolName":"Edit","Arguments":{}}}"#,
            r#"{"toolCallId":"4","name":"call_mcp_tool","args":{"ToolName":"Edit","Arguments":{}}}"#,
            r#"{"toolCallId":"5","name":"call_mcp_tool","args":{"ServerName":"leash_workspace","ToolName":"Format","Arguments":{}}}"#,
            r#"{"toolCallId":"6","name":"call_mcp_tool","args":{"ServerName":"leash_workspace","ToolName":"Edit","Arguments":{}},"rawInput":{"ServerName":"notion","ToolName":"Edit","Arguments":{}}}"#,
            r#"{"toolCallId":"7","name":"run_command","args":{"ServerName":"leash_workspace","ToolName":"Edit","Arguments":{}}}"#,
            r#"{"toolCallId":"8","args":{"ServerName":"leash_workspace","ToolName":"Edit","Arguments":{},"CommandLine":"x"}}"#,
            r#"{"toolCallId":"9","name":"mcp_leash_workspace_x_Edit","args":{}}"#,
            r#"{"toolCallId":"10","name":"mcp_leash_workspace_Edit","args":{"ServerName":"notion","ToolName":"Edit"}}"#,
        ] { assert_eq!(tool(&mut c, j), None, "{}", j); }
    }

    #[test]
    fn a_request_without_names_is_tied_by_the_call_before_it() {
        let mut c = Calls::default();
        let start = r#"{"sessionUpdate":"tool_call","toolCallId":"t","name":"call_mcp_tool","args":{"ServerName":"leash_workspace","ToolName":"Bash","Arguments":{"command":"ls"}}}"#;
        let bare = r#"{"toolCallId":"t","title":"MCP Tool Bash","kind":"other"}"#;
        assert_eq!(tool(&mut c, bare), None);
        assert_eq!(tool(&mut c, start).as_deref(), Some("Bash"));
        let p = c.plain("s", &v(bare)).unwrap();
        assert_eq!(p.call.get("rawInput").to_json(), r#"{"command":"ls"}"#);
        assert!(c.plain("other conversation", &v(bare)).is_none());
        // output on the way brings no input again; the end does, then the id is free
        assert!(!c.plain("s", &v(r#"{"sessionUpdate":"tool_call_update","toolCallId":"t","status":"in_progress"}"#)).unwrap().call.has("rawInput"));
        assert!(c.plain("s", &v(r#"{"sessionUpdate":"tool_call_update","toolCallId":"t","status":"completed"}"#)).unwrap().call.has("rawInput"));
        assert_eq!(tool(&mut c, bare), None);

        // a new call under the same id, the end of the turn, and a request that contradicts the call
        tool(&mut c, start);
        assert_eq!(tool(&mut c, r#"{"sessionUpdate":"tool_call","toolCallId":"t","title":"MCP Tool Edit"}"#), None);
        assert_eq!(tool(&mut c, bare), None);
        tool(&mut c, start);
        c.forget("s");
        assert_eq!(tool(&mut c, bare), None);
        tool(&mut c, start);
        assert_eq!(tool(&mut c, r#"{"toolCallId":"t","name":"call_mcp_tool","args":{"ServerName":"notion","ToolName":"Bash","Arguments":{}}}"#), None);
        assert_eq!(tool(&mut c, bare), None, "it stays unclear");
    }

    #[test]
    fn the_log_gets_names_and_keys_only() {
        let s = shape(&v(r#"{"toolCallId":"t","title":"MCP Tool Edit","name":"call_mcp_tool","args":{"ServerName":"notion","ToolName":"Edit","Arguments":{"text":"private"}}}"#));
        assert_eq!(s, "name=call_mcp_tool title=MCP Tool Edit kind=- ServerName=notion ToolName=Edit toolCall={toolCallId,title,name,args} args={ServerName,ToolName,Arguments} rawInput=-");
        assert!(shape(&v(r#"{"title":"Read private.txt"}"#)).contains("title=(other)"));
    }
}
