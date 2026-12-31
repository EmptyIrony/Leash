//! The workspace tools as an agent sees them (MCP `tools/list`). Names, parameters and their meaning are those of Claude
//! Code's own tools; args.rs reads what comes back.

use crate::json::Value;

fn text(description: &str) -> Value { obj! { "type" => "string", "description" => description } }
fn number(description: &str) -> Value { obj! { "type" => "integer", "minimum" => 0, "description" => description } }
fn switch(description: &str) -> Value { obj! { "type" => "boolean", "description" => description } }

fn tool(name: &str, title: &str, description: &str, properties: Value, required: Value, read_only: bool) -> Value {
    let annotations = if read_only { obj! { "readOnlyHint" => true, "idempotentHint" => true } } else { obj! { "readOnlyHint" => false, "destructiveHint" => true } };
    obj! {
        "name" => name,
        "title" => title,
        "description" => description,
        "inputSchema" => obj! { "type" => "object", "properties" => properties, "required" => required, "additionalProperties" => false },
        "annotations" => annotations,
        // Claude Code: in the prompt from the start instead of behind its tool search, and a long result comes back whole. It
        // would otherwise save the result to a file of the bridge's computer, where the agent cannot read it.
        "_meta" => obj! { "anthropic/alwaysLoad" => true, "anthropic/maxResultSizeChars" => 200_000 }
    }
}

const FILE_PATH: &str = "Path of the file: absolute, or relative to the workspace folder";
const FOLDER: &str = "Folder to search in: absolute, or relative to the workspace folder. Leave it out for the whole workspace";

pub fn tool_definitions() -> Vec<Value> {
    // it ends only what the agent itself started
    let mut stop = tool("KillShell", "Stop background command",
        "Stop a command that Bash started in the background, with everything it started.",
        obj! { "shell_id" => text("The ID that Bash gave") }, arr!["shell_id"], false);
    stop.set("annotations", obj! { "readOnlyHint" => false, "destructiveHint" => false });
    vec![
        tool("Read", "Read workspace file",
            "Read a text file (with line numbers) or an image of the workspace. Shows up to 2000 lines from the start; read a long file in parts with offset and limit.",
            obj! {
                "file_path" => text(FILE_PATH),
                "offset" => number("Line to start at, from 1"),
                "limit" => number("Number of lines to read"),
                "allow_large" => switch("Show more of a large file at once. Prefer offset and limit, or Grep")
            },
            arr!["file_path"], true),
        tool("Write", "Write workspace file",
            "Create a file of the workspace, or replace all of its content. Folders on the way are created. Prefer Edit for a file that exists.",
            obj! { "file_path" => text(FILE_PATH), "content" => text("The whole content of the file") },
            arr!["file_path", "content"], false),
        tool("Edit", "Edit workspace file",
            "Replace exact text in a file of the workspace. Read the file first and leave out the line numbers. old_string must occur exactly once unless replace_all is set; give more of the text around it to make it unique.",
            obj! {
                "file_path" => text(FILE_PATH),
                "old_string" => text("The text to replace. Empty to create a new file"),
                "new_string" => text("The text to put in its place"),
                "replace_all" => switch("Replace every occurrence (default false)")
            },
            arr!["file_path", "old_string", "new_string"], false),
        tool("Glob", "Find workspace files",
            "Find files of the workspace by name, newest first, at most 100. .git, node_modules and folders of build output are left out unless the pattern names them.",
            obj! { "pattern" => text("Glob pattern, for example **/*.rs or src/**/*.{ts,tsx}"), "path" => text(FOLDER) },
            arr!["pattern"], true),
        tool("Grep", "Search workspace files",
            "Search the content of the workspace's files with a regular expression. Prefer it to grep or rg through Bash. .git, node_modules and folders of build output are left out unless path or glob names them.",
            obj! {
                "pattern" => text("Regular expression to search for"),
                "path" => text("File or folder to search in: absolute, or relative to the workspace folder. Leave it out for the whole workspace"),
                "glob" => text("Only files that match, for example \"*.js\" or \"src/**/*.{ts,tsx}\""),
                "type" => text("Only files of a type: js, ts, py, rust, go, java, kotlin, swift, cs, cpp, …"),
                "output_mode" => obj! {
                    "type" => "string", "enum" => arr!["content", "files_with_matches", "count"],
                    "description" => "content: the matching lines. files_with_matches: the files (default). count: matching lines per file"
                },
                "-A" => number("content: lines to show after each match"),
                "-B" => number("content: lines to show before each match"),
                "-C" => number("content: lines to show before and after each match"),
                "context" => number("Same as -C"),
                "-n" => switch("content: show line numbers (default true)"),
                "-i" => switch("Ignore case"),
                "-o" => switch("content: show only the matching parts"),
                "multiline" => switch("Let the pattern match across lines, and . match a line break (default false)"),
                "head_limit" => number("Show at most this many lines or files (default 250, 0 for all)"),
                "offset" => number("Leave out this many lines or files first")
            },
            arr!["pattern"], true),
        tool("Bash", "Run workspace command",
            "Run a command in the shell of the workspace's computer and get its output (stdout and stderr together; of a long output the start and the end). The instructions of this conversation name the system and the shell: write the command for them. Every command starts in the workspace folder, so join steps that depend on a cd with &&. For what takes long or does not end by itself (a build, a full test run, a server) set run_in_background: the call returns at once with an ID and the path of a file that the output goes to. Read that file while it grows, wait for the end with BashOutput, stop the command with KillShell. It goes on after your turn ends, and is stopped when the user switches the workspace off or quits Leash there. Do not use & or nohup instead.",
            obj! {
                "command" => text("The command to run"),
                "timeout" => number("Milliseconds before the command is stopped (default 120000, at most 600000; in the background default 1800000, at most 7200000)"),
                "run_in_background" => switch("Return at once and let the command run on"),
                "description" => text("What the command does, in a few plain words, for the person who reads along")
            },
            arr!["command"], false),
        tool("BashOutput", "Look at background command",
            "How a command that Bash started in the background stands: whether it still runs, its exit code, the last lines of its output. Set wait to answer only when it has ended, instead of asking again and again. Its whole output is in its file.",
            obj! {
                "bash_id" => text("The ID that Bash gave"),
                "wait" => number("Milliseconds to wait for the command to end (default 0, at most 600000)")
            },
            arr!["bash_id"], true),
        stop,
    ]
}

/// The same tools for an agent that waits `most_ms` for one call at most (ext/patience.rs).
pub fn within(mut tools: Vec<Value>, most_ms: u64) -> Vec<Value> {
    for t in &mut tools {
        let (key, says) = match t.get("name").str_or_empty() {
            "Bash" => ("timeout", format!("Milliseconds before the command is stopped (default 120000, at most {}: you cannot wait longer for one call, and the time the user takes to approve it counts. Set run_in_background for anything longer; there the default is 1800000, at most 7200000)", most_ms)),
            "BashOutput" => ("wait", format!("Milliseconds to wait for the command to end (default 0, at most {}: you cannot wait longer for one call). When it still runs then, the answer says so: call again to go on waiting", most_ms)),
            _ => continue,
        };
        if let Some(p) = t.get_mut("inputSchema").and_then(|s| s.get_mut("properties")) {
            if p.has(key) { p.set(key, number(&says)); }
        }
    }
    tools
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_agent_with_a_limit_of_its_own_is_told_of_it() {
        let says = |tools: &[Value], tool: &str, key: &str| {
            tools.iter().find(|t| t.get("name").as_str() == Some(tool)).unwrap().at(&["inputSchema", "properties", key, "description"]).to_js_string()
        };
        let (usual, short) = (tool_definitions(), within(tool_definitions(), 160_000));
        for (tool, key) in [("Bash", "timeout"), ("BashOutput", "wait")] {
            assert!(says(&usual, tool, key).contains("at most 600000"), "{}", says(&usual, tool, key));
            assert!(says(&short, tool, key).contains("at most 160000") && !says(&short, tool, key).contains("600000"), "{}", says(&short, tool, key));
        }
        assert_eq!(says(&usual, "Read", "limit"), says(&short, "Read", "limit"));
    }

    #[test]
    fn every_parameter_offered_is_understood() {
        for t in tool_definitions() {
            let name = t.get("name").str_or_empty().to_string();
            assert!(t.at(&["_meta", "anthropic/alwaysLoad"]).as_bool() == Some(true), "{}", name);
            for key in t.at(&["inputSchema", "properties"]).as_object().unwrap().keys() {
                let mut args = Value::object();
                args.set(key.clone(), Value::Bool(true));
                // read or refused for its value, but known by name
                if let Err(e) = super::super::args::parse(&name, &args) { assert!(!e.contains("takes no"), "{}: {}", name, e); }
            }
        }
    }
}
