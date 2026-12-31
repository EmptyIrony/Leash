//! The user's own Claude subagents in a workspace conversation. One without a `tools:` line has every tool and just works.
//! One that lists built-in tools ("tools: Read, Bash") would get none: those are switched off (agentcfg.rs), and Claude
//! Code does not look through `toolAliases` when it reads the list. So the bridge hands Claude the same subagent again
//! (SDK option `agents`, which goes before the file), with the workspace's name beside each built-in one.
//!
//! Only the tools change. A definition with anything in it that is not understood here is left as it is: the subagent then
//! says that it has no tools, which is better than one that lost a restriction on the way.

use super::args::kind_of;
use super::WORKSPACE_SERVER;
use crate::json::{Map, Value};

const MAX_AGENTS: usize = 100;
const MAX_FILE_BYTES: u64 = 256 * 1024;

/// `~/.claude/agents/*.md` as the SDK option `agents`: only those that have to change.
pub fn rewritten(claude_dir: &str) -> Map {
    let mut out = Map::new();
    let Ok(dir) = std::fs::read_dir(std::path::Path::new(claude_dir).join("agents")) else { return out };
    let mut files: Vec<std::path::PathBuf> = dir.flatten().map(|e| e.path()).filter(|p| p.extension().is_some_and(|x| x == "md")).collect();
    files.sort();
    for f in files.into_iter().take(MAX_AGENTS) {
        if !std::fs::metadata(&f).is_ok_and(|m| m.is_file() && m.len() <= MAX_FILE_BYTES) { continue; }
        let Ok(text) = std::fs::read_to_string(&f) else { continue };
        if let Some((name, agent)) = definition(&text) { out.insert(name, agent); }
    }
    out
}

/// One plain value of the front matter. None for what needs a real YAML reader (blocks, anchors, comments).
fn scalar(raw: &str) -> Option<String> {
    let s = raw.trim();
    if s.len() >= 2 && s.starts_with('"') && s.ends_with('"') {
        return match crate::json::parse(s) { Ok(Value::String(t)) => Some(t), _ => None };
    }
    if s.len() >= 2 && s.starts_with('\'') && s.ends_with('\'') { return Some(s[1..s.len() - 1].replace("''", "'")); }
    if s.starts_with(['|', '>', '&', '*', '!', '{', '[', '"', '\'', '#']) || s.contains(" #") { return None; }
    Some(s.to_string())
}

/// `Read, Bash(git *)` or `[Read, "Bash"]`: the names, commas inside parentheses left alone.
fn names(raw: &str) -> Vec<String> {
    let s = raw.trim();
    let s = s.strip_prefix('[').and_then(|x| x.strip_suffix(']')).unwrap_or(s);
    let (mut out, mut cur, mut depth) = (Vec::new(), String::new(), 0i32);
    for c in s.chars() {
        match c {
            '(' => depth += 1,
            ')' => depth -= 1,
            ',' if depth <= 0 => { out.push(std::mem::take(&mut cur)); continue; }
            _ => {}
        }
        cur.push(c);
    }
    out.push(cur);
    out.iter().map(|t| t.trim().trim_matches(['"', '\'']).to_string()).filter(|t| !t.is_empty()).collect()
}

/// The name and the SDK's definition of a subagent whose tools name one the workspace serves.
fn definition(text: &str) -> Option<(String, Value)> {
    let text = text.replace("\r\n", "\n");
    let (front, prompt) = text.strip_prefix("---\n")?.split_once("\n---")?;
    let prompt = prompt.split_once('\n').map(|(_, p)| p).unwrap_or("");
    let (mut name, mut tools, mut agent) = (None, None, Value::object());
    let mut lines = front.lines().peekable();
    while let Some(line) = lines.next() {
        if line.trim().is_empty() || line.starts_with('#') { continue; }
        let (key, value) = line.split_once(':')?;
        if key.starts_with([' ', '-', '\t']) { return None; }
        match key {
            "name" => name = Some(scalar(value)?),
            "description" | "model" => agent.set(key, scalar(value)?),
            // how it looks in a terminal
            "color" => {}
            "tools" => {
                let mut list = names(value);
                while let Some(item) = lines.peek().and_then(|l| l.trim_start().strip_prefix("- ")) {
                    list.extend(names(item));
                    lines.next();
                }
                tools = Some(list);
            }
            _ => return None,
        }
    }
    let (name, mut tools) = (name.filter(|n| !n.is_empty())?, tools?);
    // a list of commands ("Bash(git *)") cannot be carried over to the workspace's tool
    if tools.iter().any(|t| t.contains('(')) { return None; }
    let mut ours: Vec<&str> = tools.iter().map(String::as_str).filter(|t| kind_of(t).is_some()).collect();
    // a command in the background is of no use without them
    if ours.contains(&"Bash") {
        for t in ["BashOutput", "KillShell"] { if !ours.contains(&t) { ours.push(t); } }
    }
    let ours: Vec<String> = ours.into_iter().map(|t| format!("mcp__{}__{}", WORKSPACE_SERVER, t)).collect();
    if ours.is_empty() || !agent.has("description") { return None; }
    tools.extend(ours);
    agent.set("prompt", prompt.trim());
    agent.set("tools", tools);
    Some((name, agent))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_subagent_with_built_in_tools_gets_the_workspace_ones_too() {
        let (name, a) = definition("---\r\nname: reviewer\r\ndescription: \"Reviews: code\\nwell\"\r\ntools: Read, Grep, WebSearch\r\nmodel: haiku\r\ncolor: red\r\n---\r\n\r\nYou review.\r\n").unwrap();
        assert_eq!(name, "reviewer");
        assert_eq!(a.to_json(), r#"{"description":"Reviews: code\nwell","model":"haiku","prompt":"You review.","tools":["Read","Grep","WebSearch","mcp__leash_workspace__Read","mcp__leash_workspace__Grep"]}"#);
        let (_, listed) = definition("---\nname: x\ntools:\n  - Bash\n  - WebFetch\ndescription: it's fine\n---\nGo").unwrap();
        assert_eq!(listed.get("tools").to_json(), r#"["Bash","WebFetch","mcp__leash_workspace__Bash","mcp__leash_workspace__BashOutput","mcp__leash_workspace__KillShell"]"#);
    }

    #[test]
    fn what_is_not_understood_stays_as_it_is() {
        for t in [
            "no front matter",
            "---\nname: a\ndescription: b\n---\nall tools",
            "---\nname: a\ndescription: b\ntools: WebSearch\n---\nx",
            "---\nname: a\ndescription: b\ntools: Read\npermissionMode: plan\n---\nx",
            "---\nname: a\ndescription: b\ntools: Read, Bash(git log *, git show *)\n---\nx",
            "---\nname: a\ndescription: |\n  b\ntools: Read\n---\nx",
            "---\nname: a\ntools: Read\n---\nx",
        ] {
            assert!(definition(t).is_none(), "{}", t);
        }
    }

    #[test]
    fn the_folder_is_read_and_a_missing_one_is_fine() {
        let dir = std::env::temp_dir().join(format!("leash-agents-{}", crate::crypto::random_hex(6)));
        assert!(rewritten(&dir.to_string_lossy()).is_empty());
        std::fs::create_dir_all(dir.join("agents")).unwrap();
        std::fs::write(dir.join("agents/a.md"), "---\nname: a\ndescription: b\ntools: Read\n---\nx").unwrap();
        std::fs::write(dir.join("agents/b.txt"), "---\nname: b\ndescription: b\ntools: Read\n---\nx").unwrap();
        let got = rewritten(&dir.to_string_lossy());
        let _ = std::fs::remove_dir_all(&dir);
        assert_eq!(got.keys().cloned().collect::<Vec<_>>(), vec!["a".to_string()]);
    }
}
