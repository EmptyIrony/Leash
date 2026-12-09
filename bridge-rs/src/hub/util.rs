//! Small pure helpers of the hub: transcript texts, agy tool-call normalizing, names.

use crate::json::{Map, Value};
use crate::text::{js_trim, upper_first};

pub const CHUNK_KINDS: [&str; 3] = ["agent_message_chunk", "agent_thought_chunk", "user_message_chunk"];
pub const BLOCKED_METHODS: [&str; 3] = ["initialize", "authenticate", "logout"];
/// Child-session updates about state the phone keeps only for the root session.
pub const CHILD_DROPPED: [&str; 4] = ["available_commands_update", "usage_update", "current_mode_update", "session_info_update"];

/// How claude-agent-acp writes a resource_link into the transcript: "[@name](file:///…)" (its formatUriAsLink).
pub fn link_text(b: &Value) -> String {
    match b.get("uri").as_str() {
        Some(u) if u.starts_with("file://") => format!("[@{}]({})", u[7..].rsplit('/').next().unwrap_or(""), u),
        _ => if b.get("uri").is_null() { String::new() } else { b.get("uri").to_js_string() },
    }
}

/// Claude Code's "!" transcript format escapes the tag bodies; the app unescapes them.
pub fn escape_tag(s: &str) -> String { s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;") }

fn js_str(v: &Value) -> String { if v.is_null() { String::new() } else { v.to_js_string() } }

/// "<bash-input>…</bash-input>" + "<bash-stdout>…</bash-stdout><bash-stderr>…</bash-stderr>", as Claude Code writes them.
pub fn shell_transcript(command: &str, r: &Value) -> (String, String) {
    let mut err = js_str(r.get("stderr"));
    let sep = |e: &String| if !e.is_empty() && !e.ends_with('\n') { "\n" } else { "" };
    if r.get("timedOut").truthy() { err = format!("{}{}Command timed out after 120 s", err, sep(&err)); }
    if r.get("truncated").truthy() { err = format!("{}{}[output truncated]", err, sep(&err)); }
    let code = if r.get("exitCode").is_null() { if r.get("signal").truthy() { Value::from(128) } else { Value::Null } } else { r.get("exitCode").clone() };
    let input = format!("<bash-input>{}</bash-input>", escape_tag(command));
    let mut output = format!("<bash-stdout>{}</bash-stdout><bash-stderr>{}</bash-stderr>", escape_tag(&js_str(r.get("stdout"))), escape_tag(&err));
    if code.truthy() { output += &format!("<bash-exit-code>{}</bash-exit-code>", code.to_js_string()); }
    (input, output)
}

/// The child session a recorded update came from (the bridge tags subagent updates it files under their root).
pub fn subagent_of(u: &Value) -> &Value { u.get("_meta").get("leash").get("subagent") }

pub fn is_tool(u: &Value) -> bool { matches!(u.get("sessionUpdate").as_str(), Some("tool_call" | "tool_call_update")) }

/// A subagent still has work in flight (its turn can outlive the parent's prompt).
pub fn child_busy(state: &Value) -> bool { matches!(state.get("state").as_str(), Some("running" | "requires_action")) }

/// JS `typeof v === 'object' && v` (arrays included).
pub fn is_obj(v: &Value) -> bool { v.is_object() || v.is_array() }

/// agy sends tool calls as {name, args:{CommandLine, toolSummary, ...}}; map them onto ACP's title/rawInput.
pub fn normalize_update(u: &Value) -> Value {
    let k = u.get("sessionUpdate").as_str();
    if k != Some("tool_call") && k != Some("tool_call_update") { return u.clone(); }
    let mut u = u.clone();
    // Claude Code's result again (screenshots included): the phone reads rawOutput only when there is no content
    if !u.get("content").items().is_empty() && !u.get("rawOutput").is_null() { u.remove("rawOutput"); }
    let tool_name = if !u.get("name").is_null() { u.get("name").clone() } else { u.get("_meta").get("claudeCode").get("toolName").clone() };
    if tool_name.as_str() == Some("REPL") && is_obj(u.get("rawInput")) {
        if !u.get("title").truthy() || u.get("title").as_str() == Some("REPL") {
            let d = u.get("rawInput").get("description");
            let t = if d.truthy() { d.clone() } else { Value::from("Run script") };
            u.set("title", t);
        }
        if !u.get("kind").truthy() || u.get("kind").as_str() == Some("other") { u.set("kind", "execute"); }
        return u;
    }
    let args = if is_obj(u.get("args")) { Some(u.get("args").clone()) } else { None };
    if args.is_none() && u.get("title").truthy() { return u; }
    if let Some(a) = &args { if !u.has("rawInput") { u.set("rawInput", a.clone()); } }
    if !u.get("title").truthy() {
        let t = args.as_ref().map(|a| [a.get("toolSummary"), a.get("Summary"), a.get("summary")].into_iter().find(|v| v.truthy()).cloned().unwrap_or_else(|| a.get("summary").clone())).unwrap_or(Value::Null);
        if t.truthy() || u.get("name").truthy() {
            let title = if t.truthy() { t } else { Value::from(humanize(&u.get("name").to_js_string())) };
            u.set("title", title);
        }
    }
    if !u.get("kind").truthy() && u.get("name").truthy() { let g = guess_kind(&u.get("name").to_js_string()); u.set("kind", g); }
    u
}

/// Plain text from a tool call's content blocks or rawOutput (synthetic subagent output/errors).
pub fn extract_tool_text(u: &Value) -> Option<String> {
    if let Some(a) = u.get("content").as_array() {
        let texts: Vec<&str> = a.iter().filter(|b| b.get("type").as_str() == Some("content") && b.get("content").get("type").as_str() == Some("text"))
            .filter_map(|b| b.get("content").get("text").as_str()).filter(|t| !js_trim(t).is_empty()).collect();
        if !texts.is_empty() { return Some(texts.join("\n")); }
    }
    let ro = u.get("rawOutput");
    if let Some(s) = ro.as_str() { if !js_trim(s).is_empty() { return Some(s.to_string()); } }
    if ro.is_object() {
        for k in ["error", "message", "output", "text"] {
            if let Some(s) = ro.get(k).as_str() { if !js_trim(s).is_empty() { return Some(s.to_string()); } }
        }
    }
    None
}

pub fn describe_holder(h: &Value) -> String {
    let e = h.get("entrypoint");
    let where_ = match e.as_str() {
        Some("cli") => "Claude Code in a terminal".to_string(),
        Some("claude-desktop") => "the Claude desktop app".to_string(),
        _ => if e.truthy() { e.to_js_string() } else { "another client".into() },
    };
    if h.get("pid").truthy() { format!("{} (pid {})", where_, h.get("pid").to_js_string()) } else { where_ }
}

pub fn humanize(name: &str) -> String {
    let mut out = String::new();
    let mut run = false;
    for c in name.chars() {
        if c == '_' || c == '-' { if !run { out.push(' '); } run = true; } else { out.push(c); run = false; }
    }
    upper_first(&out)
}

pub fn guess_kind(name: &str) -> &'static str {
    let n = name.to_lowercase();
    let any = |ws: &[&str]| ws.iter().any(|w| n.contains(w));
    if any(&["command", "terminal", "exec", "shell", "bash"]) { "execute" }
    else if any(&["write", "edit", "replace", "patch", "create_file"]) { "edit" }
    else if any(&["delete", "remove"]) { "delete" }
    else if any(&["grep", "search", "find", "glob"]) { "search" }
    else if any(&["read", "view", "open", "list_dir", "ls"]) { "read" }
    else if any(&["fetch", "browse", "url", "web"]) { "fetch" }
    else { "other" }
}

/// `{...a, ...b}` for objects.
pub fn spread(a: &Value, b: &Value) -> Value {
    let mut m = a.as_object().cloned().unwrap_or_default();
    if let Some(bm) = b.as_object() { m.extend(bm); }
    Value::Object(m)
}

/// _meta.leash merged with `extra` keys, as `{...u, _meta: {...meta, leash: {...meta.leash, ...extra}}}`.
pub fn with_leash(u: &Value, extra: Map) -> Value {
    let meta = if u.get("_meta").is_object() { u.get("_meta").clone() } else { Value::object() };
    let leash = spread(meta.get("leash"), &Value::Object(extra));
    let mut meta = meta;
    meta.set("leash", leash);
    let mut out = u.clone();
    if !out.is_object() { out = Value::object(); }
    out.set("_meta", meta);
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn golden() {
        for (i, c) in crate::golden::fixture("hub_normalize_update").iter().enumerate() {
            crate::golden::same(&normalize_update(c.get("in")), c.get("out"), &format!("normalize {}", i));
        }
        for (i, c) in crate::golden::fixture("hub_shell_transcript").iter().enumerate() {
            let (input, output) = shell_transcript(c.get("command").as_str().unwrap(), c.get("r"));
            crate::golden::same(&obj! { "input" => input, "output" => output }, c.get("out"), &format!("shell {}", i));
        }
    }
    #[test]
    fn names() {
        assert_eq!(humanize("run__command-x"), "Run command x");
        assert_eq!(guess_kind("list_dir"), "read");
        assert_eq!(describe_holder(&obj! { "entrypoint" => "cli", "pid" => 7 }), "Claude Code in a terminal (pid 7)");
        assert_eq!(link_text(&obj! { "uri" => "file:///a/b c.png" }), "[@b c.png](file:///a/b c.png)");
    }
}
