//! The cards of workspace tools. A harness reports a call of the workspace's MCP server under the server's name
//! ("leash_workspace: Edit", kind "other", its arguments as they came); the clients draw a Read, an Edit with its diff and a
//! Bash with its output from the shape claude-agent-acp gives the built-in ones. The bridge knows what these tools do, so
//! it puts their calls into that shape once, for every harness: updates before they are recorded, and approval requests.
//!
//! Claude's own names for the workspace tools (agentcfg.rs, `toolAliases`) already come in the ordinary shape; only its
//! approval requests, and calls it makes by the MCP name, pass here.

use super::args;
#[cfg(test)]
use super::WORKSPACE_SERVER;
use crate::json::{self, Value};

fn as_object(v: &Value) -> Option<Value> {
    if v.is_object() { return Some(v.clone()); }
    v.as_str().and_then(|s| json::parse(s).ok()).filter(Value::is_object)
}

/// Structured fields of an Antigravity `call_mcp_tool` event or permission `toolCall`:
/// `(ServerName, ToolName, Arguments)`. Never inspects `title`. Rejects contradicting `rawInput` and `args`.
pub(crate) fn agy_mcp_call(u: &Value) -> Option<(String, String, Value)> {
    if u.get("name").as_str() != Some("call_mcp_tool") { return None; }
    let mut parsed: Option<(String, String, Value)> = None;
    for key in ["rawInput", "args"] {
        let v = u.get(key);
        if v.is_null() || v.as_object().is_some_and(|m| m.is_empty()) { continue; }
        let obj = as_object(v)?;
        let srv = obj.get("ServerName").as_str().filter(|s| !s.is_empty())?.to_string();
        let tool = obj.get("ToolName").as_str().filter(|s| !s.is_empty())?.to_string();
        let given = obj.get("Arguments");
        let args = if given.is_null() { Value::object() } else { as_object(given).unwrap_or_else(Value::object) };
        if let Some((ps, pt, pa)) = &parsed {
            if ps != &srv || pt != &tool || pa != &args { return None; }
        } else {
            parsed = Some((srv, tool, args));
        }
    }
    parsed
}

/// Keys and names of an Antigravity permission `toolCall`, for diagnostic logging: never values or arbitrary titles.
pub(crate) fn agy_request_shape(call: &Value) -> String {
    let clip = |s: &str| -> String { s.chars().take(60).map(|c| if c.is_control() { ' ' } else { c }).collect() };
    let keys = |v: &Value| match v {
        Value::Object(m) => format!("{{{}}}", m.keys().take(20).map(|k| clip(k)).collect::<Vec<_>>().join(",")),
        Value::Null => "-".into(),
        Value::String(_) => "text".into(),
        _ => "other".into(),
    };
    let word = |v: &Value| v.as_str().map(clip).unwrap_or_else(|| "-".into());
    let wrapper = |k: &str| {
        ["args", "rawInput"].iter()
            .filter_map(|i| as_object(call.get(i)))
            .map(|o| o.get(k).clone())
            .find(|v| !v.is_null())
            .map(|v| word(&v))
            .unwrap_or_else(|| "-".into())
    };
    let title = call.get("title").as_str().map(|t| {
        if t.starts_with("MCP Tool") || t.starts_with("Run mcp_") { clip(t) } else { "(other)".into() }
    });
    format!(
        "name={} title={} kind={} ServerName={} ToolName={} toolCall={} args={} rawInput={}",
        word(call.get("name")), title.unwrap_or_else(|| "-".into()), word(call.get("kind")),
        wrapper("ServerName"), wrapper("ToolName"),
        keys(call), keys(call.get("args")), keys(call.get("rawInput")),
    )
}

/// The workspace tool a tool event or an approval request is about, when the harness names it as one.
fn tool_of(u: &Value, ws_server: &str) -> Option<String> {
    let known = |t: &str| (args::kind_of(t).is_some()).then(|| t.to_string());
    // agy calls MCP servers via `call_mcp_tool` with `{ServerName, ToolName, Arguments}`
    if let Some((server, tool, _)) = agy_mcp_call(u) {
        return (server == ws_server).then(|| known(&tool)).flatten();
    }
    let cc = u.at(&["_meta", "claudeCode"]);
    let server = cc.at(&["mcpServer", "name"]);
    if !server.is_null() && server.as_str() != Some(ws_server) { return None; }
    let name = u.get("name").as_str().or_else(|| cc.get("toolName").as_str());
    if let Some(n) = name {
        let bare = n.strip_prefix(&format!("mcp__{}__", ws_server)).or_else(|| n.strip_prefix(&format!("mcp_{}_", ws_server)));
        return bare.and_then(known);
    }
    // codex-acp names no tool: its input is {server, tool, arguments}
    let input = u.get("rawInput");
    if input.get("server").as_str() == Some(ws_server) { return input.get("tool").as_str().and_then(known); }
    None
}

fn kind(tool: &str) -> &'static str {
    match tool {
        "Read" => "read",
        "Write" | "Edit" => "edit",
        "Glob" | "Grep" => "search",
        _ => "execute",
    }
}

/// The title a call gets from its input, worded as claude-agent-acp words it: a path, a command, a pattern.
fn title(tool: &str, input: &Value) -> String {
    let path = input.get("file_path").as_str().filter(|p| !p.is_empty());
    match tool {
        "Read" => {
            let Some(p) = path else { return "Read File".into() };
            let (from, count) = (input.get("offset").as_u64().unwrap_or(1).max(1), input.get("limit").as_u64().unwrap_or(0));
            if count > 0 { format!("Read {} ({} - {})", p, from, from.saturating_add(count) - 1) }
            else if from > 1 { format!("Read {} (from line {})", p, from) }
            else { format!("Read {}", p) }
        }
        "Write" | "Edit" => path.map(|p| change_title(tool, p, input)).unwrap_or_else(|| tool.to_string()),
        "Bash" if in_background(input) => format!("Run in the background: {}", input.get("command").as_str().unwrap_or("")),
        "Bash" => input.get("command").as_str().filter(|c| !c.is_empty()).unwrap_or("Terminal").to_string(),
        _ => {
            let pattern = input.get("pattern").as_str().unwrap_or("");
            let mut t = if pattern.is_empty() { tool.to_string() } else { format!("{} `{}`", tool, pattern) };
            if let Some(p) = input.get("path").as_str().filter(|p| !p.is_empty()) { t.push_str(&format!(" in {}", p)); }
            t
        }
    }
}

/// "Edit a.rs (every occurrence)": what the diff of an approval does not show. Whether a file is there is only known on the
/// workspace's computer, so a Write always says that it replaces all of it.
pub(crate) fn change_title(tool: &str, path: &str, input: &Value) -> String {
    let how = match tool {
        "Edit" if input.get("replace_all").to_js_string() == "true" => " (every occurrence)",
        "Write" => " (the whole file)",
        _ => "",
    };
    format!("{} {}{}", tool, path, how)
}

pub(crate) fn in_background(input: &Value) -> bool { input.get("run_in_background").to_js_string() == "true" }

/// The change an Edit or a Write makes, as the diff block the clients draw. None while the input is not complete.
pub(crate) fn diff_of(tool: &str, input: &Value) -> Option<Value> {
    let path = input.get("file_path").as_str()?;
    let (old, new) = match tool {
        "Edit" => (Value::from(input.get("old_string").as_str()?), input.get("new_string").as_str()?),
        "Write" => (Value::Null, input.get("content").as_str()?),
        _ => return None,
    };
    Some(obj! { "type" => "diff", "path" => path, "oldText" => old, "newText" => new })
}

fn text_blocks(content: &Value) -> Vec<String> {
    content.items().iter().filter_map(|b| b.get("text").as_str().map(String::from)).collect()
}

/// Text as a code block, so that no line of a file is drawn as Markdown.
fn fenced(t: &str) -> String {
    let mut longest = 0;
    let mut run = 0;
    for c in t.chars() {
        run = if c == '`' { run + 1 } else { 0 };
        longest = longest.max(run);
    }
    let fence = "`".repeat((longest + 1).max(3));
    format!("{}\n{}\n{}", fence, t, fence)
}

fn text_content(tool: &str, t: &str) -> Value {
    let t = if kind(tool) == "read" { fenced(t) } else { t.to_string() };
    obj! { "type" => "content", "content" => obj! { "type" => "text", "text" => t } }
}

/// A tool event, or the `toolCall` of an approval request, as if the harness had run its own tool of that name. None when
/// it is not about a tool of the workspace; the caller asks whether this conversation has a workspace at all.
#[cfg(test)]
pub(crate) fn ordinary(u: &Value) -> Option<Value> { ordinary_for(u, WORKSPACE_SERVER) }

/// Same as [`ordinary`], matching a session-specific wire MCP server name (e.g. `leash_workspace_a1d74c2f` on `agy`).
pub(crate) fn ordinary_for(u: &Value, ws_server: &str) -> Option<Value> {
    let tool = tool_of(u, ws_server)?;
    let mut out = u.clone();
    // codex-acp wraps {server, tool, arguments}; agy wraps call_mcp_tool {ServerName, ToolName, Arguments} or passes `args`
    let codex_wrapped = u.at(&["rawInput", "server"]).as_str().is_some();
    let agy_wrapped = agy_mcp_call(u);
    if let Some((_, _, mcp_args)) = &agy_wrapped {
        out.set("rawInput", if mcp_args.is_object() { mcp_args.clone() } else { Value::object() });
        out.remove("args");
    } else if codex_wrapped {
        out.set("rawInput", u.at(&["rawInput", "arguments"]));
    } else if u.get("args").is_object() && !u.has("rawInput") {
        out.set("rawInput", u.get("args"));
    }
    if !u.at(&["_meta", "claudeCode", "toolName"]).is_null() {
        if let Some(cc) = out.get_mut("_meta").and_then(|m| m.get_mut("claudeCode")) { cc.set("toolName", tool.as_str()); }
    }
    if u.has("name") || codex_wrapped || agy_wrapped.is_some() { out.set("name", tool.as_str()); }

    let input = out.get("rawInput").clone();
    let filled = input.as_object().is_some_and(|m| !m.is_empty());
    let ended = matches!(u.get("status").as_str(), Some("completed" | "failed"));
    if filled || u.has("title") { out.set("title", title(&tool, &input)); }
    if u.has("kind") || filled { out.set("kind", kind(&tool)); }
    if filled {
        if let Some(p) = input.get("file_path").as_str() { out.set("locations", arr![obj! { "path" => p }]); }
        if !ended {
            if let Some(d) = diff_of(&tool, &input) { out.set("content", arr![d]); }
        }
    }
    if ended { result_card(&tool, u, &input, &mut out); }
    Some(out)
}

/// What the end of a call shows: the text of its result; for a change that was made, the change itself.
fn result_card(tool: &str, u: &Value, input: &Value, out: &mut Value) {
    let codex = u.at(&["rawOutput", "result", "content"]);
    let mut blocks: Vec<Value> = u.get("content").items().to_vec();
    if blocks.is_empty() && codex.is_array() {
        blocks = text_blocks(codex).iter().map(|t| text_content(tool, t)).collect();
        out.remove("rawOutput");
    } else if blocks.is_empty() && let Some(s) = u.get("rawOutput").as_str().filter(|s| !s.is_empty()) {
        blocks = vec![text_content(tool, s)];
        out.remove("rawOutput");
    } else {
        for b in blocks.iter_mut().filter(|b| b.get("type").as_str() == Some("content")) {
            let Some(t) = b.at(&["content", "text"]).as_str().map(String::from) else { continue };
            if !t.starts_with("```") { *b = text_content(tool, &t); }
        }
    }
    let failed = u.get("status").as_str() == Some("failed") || u.at(&["rawOutput", "result", "isError"]).as_bool() == Some(true);
    if failed || kind(tool) != "edit" {
        if !blocks.is_empty() { out.set("content", Value::Array(blocks)); }
        return;
    }
    // the clients replace a card's content whole: "updated successfully" must not take the diff's place
    match diff_of(tool, input) {
        Some(d) => out.set("content", arr![d]),
        None => { out.remove("content"); }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::json::parse;

    fn card(j: &str) -> Value { ordinary(&parse(j).unwrap()).expect("a workspace tool") }

    #[test]
    fn claude_calls_by_the_mcp_name_look_ordinary() {
        let start = card(r#"{"_meta":{"claudeCode":{"toolName":"mcp__leash_workspace__Edit"}},"toolCallId":"t","sessionUpdate":"tool_call","name":"mcp__leash_workspace__Edit","rawInput":{},"status":"pending","title":"leash_workspace: Edit","kind":"other","content":[]}"#);
        assert_eq!((start.get("name").as_str(), start.get("title").as_str(), start.get("kind").as_str()), (Some("Edit"), Some("Edit"), Some("edit")));
        assert_eq!(start.at(&["_meta", "claudeCode", "toolName"]).as_str(), Some("Edit"));

        let input = card(r#"{"_meta":{"claudeCode":{"toolName":"mcp__leash_workspace__Edit"}},"toolCallId":"t","sessionUpdate":"tool_call_update","rawInput":{"file_path":"a.txt","old_string":"a","new_string":"b"}}"#);
        assert_eq!(input.get("title").as_str(), Some("Edit a.txt"));
        assert_eq!(input.get("content").to_json(), r#"[{"type":"diff","path":"a.txt","oldText":"a","newText":"b"}]"#);
        assert_eq!(input.get("locations").to_json(), r#"[{"path":"a.txt"}]"#);

        let end = card(r#"{"_meta":{"claudeCode":{"toolName":"mcp__leash_workspace__Edit"}},"toolCallId":"t","sessionUpdate":"tool_call_update","status":"completed","content":[{"type":"content","content":{"type":"text","text":"The file a.txt has been updated successfully."}}]}"#);
        assert!(!end.has("content") && !end.has("title"), "the diff of the update before stays: {}", end.to_json());
        let failed = card(r#"{"_meta":{"claudeCode":{"toolName":"mcp__leash_workspace__Edit"}},"toolCallId":"t","sessionUpdate":"tool_call_update","status":"failed","content":[{"type":"content","content":{"type":"text","text":"String to replace not found"}}]}"#);
        assert_eq!(failed.get("content").idx(0).at(&["content", "text"]).as_str(), Some("String to replace not found"));
    }

    #[test]
    fn an_approval_request_shows_the_command() {
        let c = card(r#"{"toolCallId":"t","name":"mcp__leash_workspace__Bash","status":"pending","rawInput":{"command":"ls -la","timeout":5000},"title":"leash_workspace: Bash","kind":"other","content":[],"_meta":{"claudeCode":{"toolName":"mcp__leash_workspace__Bash","mcpServer":{"name":"leash_workspace","source":"dynamic"}}}}"#);
        assert_eq!((c.get("title").as_str(), c.get("kind").as_str(), c.get("name").as_str()), (Some("ls -la"), Some("execute"), Some("Bash")));
        assert_eq!(c.at(&["_meta", "claudeCode", "mcpServer", "name"]).as_str(), Some("leash_workspace"), "who runs it stays known");
    }

    #[test]
    fn codex_and_agy_name_their_calls_differently() {
        let start = card(r#"{"sessionUpdate":"tool_call","toolCallId":"c","title":"leash_workspace: Bash","kind":"execute","status":"in_progress","rawInput":{"server":"leash_workspace","tool":"Bash","arguments":{"command":"dir"}}}"#);
        assert_eq!((start.get("title").as_str(), start.get("name").as_str()), (Some("dir"), Some("Bash")));
        assert_eq!(start.get("rawInput").to_json(), r#"{"command":"dir"}"#);
        let end = card(r#"{"sessionUpdate":"tool_call_update","toolCallId":"c","title":"leash_workspace: Read","status":"completed","rawInput":{"server":"leash_workspace","tool":"Read","arguments":{"file_path":"a.md","offset":5,"limit":2}},"rawOutput":{"result":{"content":[{"type":"text","text":"5\t# x"}]},"error":null}}"#);
        assert_eq!(end.get("title").as_str(), Some("Read a.md (5 - 6)"));
        assert_eq!(end.get("content").idx(0).at(&["content", "text"]).as_str(), Some("```\n5\t# x\n```"));
        assert!(!end.has("rawOutput"));
        let watch = card(r#"{"sessionUpdate":"tool_call","toolCallId":"c","rawInput":{"server":"leash_workspace","tool":"Bash","arguments":{"command":"npm start","run_in_background":true}}}"#);
        assert_eq!(watch.get("title").as_str(), Some("Run in the background: npm start"));
        let every = card(r#"{"sessionUpdate":"tool_call","toolCallId":"c","rawInput":{"server":"leash_workspace","tool":"Edit","arguments":{"file_path":"a.rs","old_string":"a","new_string":"b","replace_all":true}}}"#);
        assert_eq!(every.get("title").as_str(), Some("Edit a.rs (every occurrence)"));
        let wrote = card(r#"{"sessionUpdate":"tool_call_update","toolCallId":"c","status":"completed","rawInput":{"server":"leash_workspace","tool":"Write","arguments":{"file_path":"n.txt","content":"x"}},"rawOutput":{"result":{"content":[{"type":"text","text":"File created successfully at: n.txt"}]},"error":null}}"#);
        assert_eq!(wrote.get("title").as_str(), Some("Write n.txt (the whole file)"));
        assert_eq!(wrote.get("content").to_json(), r#"[{"type":"diff","path":"n.txt","oldText":null,"newText":"x"}]"#);

        let agy = card(r#"{"sessionUpdate":"tool_call","toolCallId":"g","name":"mcp_leash_workspace_Grep","args":{"pattern":"fn main","path":"src"}}"#);
        assert_eq!((agy.get("title").as_str(), agy.get("kind").as_str()), (Some("Grep `fn main` in src"), Some("search")));

        // Recorded agy 1.6.7 `call_mcp_tool` shapes: Bash, Read, Edit, Write
        let agy_bash = card(r#"{"sessionUpdate":"tool_call","toolCallId":"call_1","name":"call_mcp_tool","args":{"Arguments":{"command":"echo hello"},"ServerName":"leash_workspace","ToolName":"Bash"},"status":"in_progress","kind":"execute","title":"MCP Tool Bash","rawInput":{"Arguments":{"command":"echo hello"},"ServerName":"leash_workspace","ToolName":"Bash"}}"#);
        assert_eq!((agy_bash.get("name").as_str(), agy_bash.get("title").as_str(), agy_bash.get("kind").as_str()), (Some("Bash"), Some("echo hello"), Some("execute")));
        assert_eq!(agy_bash.get("rawInput").to_json(), r#"{"command":"echo hello"}"#);
        assert!(!agy_bash.has("args"));

        let agy_read = card(r#"{"sessionUpdate":"tool_call_update","toolCallId":"call_2","name":"call_mcp_tool","args":{"Arguments":{"file_path":"a.txt"},"ServerName":"leash_workspace","ToolName":"Read"},"status":"completed","kind":"execute","title":"MCP Tool Read","rawInput":{"Arguments":{"file_path":"a.txt"},"ServerName":"leash_workspace","ToolName":"Read"},"content":[{"type":"content","content":{"type":"text","text":"1\thello"}}]}"#);
        assert_eq!((agy_read.get("name").as_str(), agy_read.get("title").as_str(), agy_read.get("kind").as_str()), (Some("Read"), Some("Read a.txt"), Some("read")));
        assert_eq!(agy_read.get("locations").to_json(), r#"[{"path":"a.txt"}]"#);
        assert_eq!(agy_read.get("content").idx(0).at(&["content", "text"]).as_str(), Some("```\n1\thello\n```"));
        assert!(!agy_read.has("args"));

        let agy_edit = card(r#"{"sessionUpdate":"tool_call_update","toolCallId":"call_3","name":"call_mcp_tool","args":{"Arguments":{"file_path":"a.txt","old_string":"a","new_string":"b"},"ServerName":"leash_workspace","ToolName":"Edit"},"status":"completed","kind":"execute","title":"MCP Tool Edit","rawInput":{"Arguments":{"file_path":"a.txt","old_string":"a","new_string":"b"},"ServerName":"leash_workspace","ToolName":"Edit"},"content":[{"type":"content","content":{"type":"text","text":"The file a.txt has been updated successfully."}}]}"#);
        assert_eq!((agy_edit.get("name").as_str(), agy_edit.get("title").as_str(), agy_edit.get("kind").as_str()), (Some("Edit"), Some("Edit a.txt"), Some("edit")));
        assert_eq!(agy_edit.get("content").to_json(), r#"[{"type":"diff","path":"a.txt","oldText":"a","newText":"b"}]"#);
        assert_eq!(agy_edit.get("locations").to_json(), r#"[{"path":"a.txt"}]"#);

        let agy_write = card(r#"{"sessionUpdate":"tool_call","toolCallId":"call_4","name":"call_mcp_tool","args":{"Arguments":{"file_path":"b.txt","content":"hi"},"ServerName":"leash_workspace","ToolName":"Write"},"status":"pending","kind":"execute","title":"MCP Tool Write","rawInput":{"Arguments":{"file_path":"b.txt","content":"hi"},"ServerName":"leash_workspace","ToolName":"Write"}}"#);
        assert_eq!((agy_write.get("name").as_str(), agy_write.get("title").as_str(), agy_write.get("kind").as_str()), (Some("Write"), Some("Write b.txt (the whole file)"), Some("edit")));
        assert_eq!(agy_write.get("content").to_json(), r#"[{"type":"diff","path":"b.txt","oldText":null,"newText":"hi"}]"#);
    }

    #[test]
    fn other_tools_are_left_alone() {
        for j in [
            r#"{"sessionUpdate":"tool_call","name":"Bash","rawInput":{"command":"ls"}}"#,
            r#"{"sessionUpdate":"tool_call","name":"mcp__leash_workspace__ReadSkill","rawInput":{}}"#,
            r#"{"sessionUpdate":"tool_call","name":"mcp__other__Bash","rawInput":{}}"#,
            r#"{"name":"mcp__leash_workspace__Bash","_meta":{"claudeCode":{"mcpServer":{"name":"other","source":"user"}}}}"#,
            r#"{"sessionUpdate":"tool_call","rawInput":{"server":"other","tool":"Bash","arguments":{}}}"#,
            r#"{"sessionUpdate":"tool_call","name":"call_mcp_tool","title":"MCP Tool Bash","rawInput":{"ServerName":"other_mcp","ToolName":"Bash","Arguments":{"command":"echo foreign"}}}"#,
            r#"{"sessionUpdate":"tool_call","name":"call_mcp_tool","title":"MCP Tool demo__mutate","rawInput":{"ServerName":"local_mcp","ToolName":"demo__mutate","Arguments":{"note":"hi"}}}"#,
            r#"{"sessionUpdate":"tool_call","name":"call_mcp_tool","title":"MCP Tool ReadSkill","rawInput":{"ServerName":"leash_workspace","ToolName":"ReadSkill","Arguments":{"name":"s"}}}"#,
            r#"{"sessionUpdate":"tool_call","name":"call_mcp_tool","title":"MCP Tool Bash","rawInput":{"ToolName":"Bash","Arguments":{"command":"echo no-server"}}}"#,
            r#"{"sessionUpdate":"tool_call","name":"call_mcp_tool","title":"MCP Tool Edit","args":{"ServerName":"leash_workspace","ToolName":"Edit","Arguments":{}},"rawInput":{"ServerName":"other","ToolName":"Edit","Arguments":{}}}"#,
        ] {
            assert!(ordinary(&parse(j).unwrap()).is_none(), "{}", j);
        }
        assert_eq!(fenced("a````b"), "`````\na````b\n`````");
    }

    #[test]
    fn ordinary_for_matches_session_wire_name_and_string_arguments() {
        let u = parse(r#"{"sessionUpdate":"tool_call","toolCallId":"c1","name":"call_mcp_tool","title":"MCP Tool Edit","kind":"execute","rawInput":{"ServerName":"leash_workspace_a1d74c2f","ToolName":"Edit","Arguments":"{\"file_path\":\"a.rs\",\"old_string\":\"a\",\"new_string\":\"b\"}"}}"#).unwrap();
        assert!(ordinary(&u).is_none(), "suffixed server must not match default name");
        let card = ordinary_for(&u, "leash_workspace_a1d74c2f").expect("exact wire name matches");
        assert_eq!((card.get("name").as_str(), card.get("title").as_str(), card.get("kind").as_str()), (Some("Edit"), Some("Edit a.rs"), Some("edit")));
        assert_eq!(card.get("content").idx(0).get("type").as_str(), Some("diff"));
        assert!(ordinary_for(&u, "leash_workspace_deadbeef").is_none());

        let s = agy_request_shape(&parse(r#"{"toolCallId":"t","title":"MCP Tool Edit","name":"call_mcp_tool","args":{"ServerName":"other","ToolName":"Edit","Arguments":{"text":"secret_val"}}}"#).unwrap());
        assert_eq!(s, "name=call_mcp_tool title=MCP Tool Edit kind=- ServerName=other ToolName=Edit toolCall={toolCallId,title,name,args} args={ServerName,ToolName,Arguments} rawInput=-");
        assert!(!s.contains("secret_val"));
        assert!(agy_request_shape(&parse(r#"{"title":"Read private.txt"}"#).unwrap()).contains("title=(other)"));
    }
}
