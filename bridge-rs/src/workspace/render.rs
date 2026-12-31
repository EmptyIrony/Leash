//! What an agent reads after a workspace tool ran: the computer's plain answer (protocol/workspace_tools.rs) in the words
//! of Claude Code's own tools, which Claude, its skills and claude-agent-acp's tool cards expect. Written here once, for the
//! desktop apps and for `leash-bridge workspace`.

use super::args::ToolCall;
use crate::ext::text_result;
use crate::json::Value;
use crate::protocol::{
    from_value, WorkspaceBashResult, WorkspaceChangeResult, WorkspaceCommandState, WorkspaceGlobResult, WorkspaceGrepArgs, WorkspaceGrepMode,
    WorkspaceGrepResult, WorkspaceReadArgs, WorkspaceReadResult, WorkspaceToolKind,
};
use std::fmt::Write;

/// The answer of a computer to `call`, as the MCP result the agent gets.
pub fn answer(call: &ToolCall, result: &Value) -> Result<Value, String> {
    let p = &call.payload;
    let bad = |e: String| format!("the workspace computer sent an answer this bridge does not understand ({}): update Leash there and restart it", e);
    Ok(match p.tool {
        WorkspaceToolKind::Read => read(p.read.as_ref().ok_or("no read arguments")?, &from_value(result).map_err(bad)?),
        WorkspaceToolKind::Write => {
            let path = p.write.as_ref().map(|a| a.file_path.as_str()).unwrap_or_default();
            text_result(&changed(path, true, false, &from_value(result).map_err(bad)?), false)
        }
        WorkspaceToolKind::Edit => {
            let (path, all) = p.edit.as_ref().map(|a| (a.file_path.as_str(), a.replace_all)).unwrap_or_default();
            text_result(&changed(path, false, all, &from_value(result).map_err(bad)?), false)
        }
        WorkspaceToolKind::Glob => text_result(&glob(&from_value(result).map_err(bad)?), false),
        WorkspaceToolKind::Grep => text_result(&grep(p.grep.as_ref().ok_or("no grep arguments")?, call.line_numbers, &from_value(result).map_err(bad)?), false),
        WorkspaceToolKind::Bash if p.bash.as_ref().is_some_and(|a| a.background) => text_result(&started(&from_value(result).map_err(bad)?), false),
        WorkspaceToolKind::CommandOutput => text_result(&standing(&from_value(result).map_err(bad)?), false),
        WorkspaceToolKind::StopCommand => text_result(&stopped(&from_value(result).map_err(bad)?), false),
        WorkspaceToolKind::Bash => {
            let timeout_ms = p.bash.as_ref().map(|a| a.timeout_ms).unwrap_or_default();
            bash(timeout_ms, &from_value(result).map_err(bad)?)
        }
    })
}

fn read(a: &WorkspaceReadArgs, r: &WorkspaceReadResult) -> Value {
    if let Some(i) = &r.image {
        return obj! { "content" => arr![obj! { "type" => "image", "data" => i.data.as_str(), "mimeType" => i.mime_type.as_str() }], "isError" => false };
    }
    if r.lines == 0 {
        let note = match (r.total_lines, r.more) {
            (Some(0), _) => "The file exists, but it is empty.".to_string(),
            (Some(n), _) => format!("The file is shorter than the given offset ({}): it has {} lines.", a.offset, n),
            (None, _) => format!("Line {} alone is longer than one Read may show. Use Grep, or a command that cuts it.", a.offset),
        };
        return text_result(&note, false);
    }
    let mut out = String::with_capacity(r.text.len() + r.lines as usize * 6);
    for (i, line) in r.text.split('\n').enumerate() {
        if i > 0 { out.push('\n'); }
        let _ = write!(out, "{}\t{}", a.offset + i as u64, line);
    }
    if r.more {
        let last = a.offset + r.lines - 1;
        let _ = write!(out, "\n\n[Lines {}-{} are shown and the file goes on: read further with offset {}]", a.offset, last, last + 1);
    }
    text_result(&out, false)
}

fn changed(path: &str, whole: bool, all: bool, r: &WorkspaceChangeResult) -> String {
    let mut out = if r.created {
        format!("File created successfully at: {}", path)
    } else if whole || !all {
        format!("The file {} has been updated successfully.", path)
    } else {
        format!("The file {} has been updated. All {} occurrences were successfully replaced.", path, r.replaced)
    };
    if let Some(w) = &r.warning { let _ = write!(out, "\nNote: {}", w); }
    out
}

const UNFINISHED: &str = "(The folder is too large: not every file was looked at. Give a narrower path.)";

fn glob(r: &WorkspaceGlobResult) -> String {
    let mut out = if r.files.is_empty() { "No files found".to_string() } else { r.files.join("\n") };
    if r.more { out.push_str("\n(Results are truncated. Consider using a more specific path or pattern.)"); }
    if r.unfinished { let _ = write!(out, "\n{}", UNFINISHED); }
    out
}

fn grep(a: &WorkspaceGrepArgs, line_numbers: bool, r: &WorkspaceGrepResult) -> String {
    let mut out = String::new();
    match a.mode {
        WorkspaceGrepMode::Content if r.lines.is_empty() => out.push_str("No matches found"),
        WorkspaceGrepMode::Content => {
            let mut last: Option<(&str, u64)> = None;
            for l in &r.lines {
                // as ripgrep does: a "--" where the lines shown are not next to each other
                let gap = last.is_some_and(|(file, line)| file != l.file || l.line > line + 1);
                if gap && a.before + a.after > 0 { out.push_str("--\n"); }
                let mark = if l.matched { ':' } else { '-' };
                let _ = if line_numbers { writeln!(out, "{}{}{}{}{}", l.file, mark, l.line, mark, l.text) } else { writeln!(out, "{}{}{}", l.file, mark, l.text) };
                last = Some((l.file.as_str(), l.line));
            }
            out.pop();
        }
        WorkspaceGrepMode::Files if r.files.is_empty() => out.push_str("No files found"),
        WorkspaceGrepMode::Files => {
            let _ = write!(out, "Found {} {}", r.files.len(), if r.files.len() == 1 { "file" } else { "files" });
            for f in &r.files { let _ = write!(out, "\n{}", f.file); }
        }
        WorkspaceGrepMode::Count if r.files.is_empty() => out.push_str("No matches found"),
        WorkspaceGrepMode::Count => {
            for f in &r.files { let _ = writeln!(out, "{}:{}", f.file, f.count); }
            let total: u64 = r.files.iter().map(|f| f.count).sum();
            let _ = write!(out, "\nFound {} total {} across {} {}.", total, if total == 1 { "occurrence" } else { "occurrences" },
                r.files.len(), if r.files.len() == 1 { "file" } else { "files" });
        }
    }
    if r.more {
        let shown = r.lines.len().max(r.files.len()) as u64;
        let _ = write!(out, "\n\n[There is more: {} shown. Go on with offset {}, or search for something narrower.]", shown, a.skip + shown);
    }
    if r.too_large > 0 { let _ = write!(out, "\n({} too large to search and left out)", if r.too_large == 1 { "1 file was".to_string() } else { format!("{} files were", r.too_large) }); }
    if r.unfinished { let _ = write!(out, "\n{}", UNFINISHED); }
    out
}

/// `2m 5s`, `45s`.
fn duration(ms: u64) -> String {
    let s = ms.div_ceil(1000);
    if s < 60 { format!("{}s", s) } else { format!("{}m {}s", s / 60, s % 60) }
}

fn bash(timeout_ms: u64, r: &WorkspaceBashResult) -> Value {
    let mut out = r.output.trim_end().to_string();
    if let Some(tail) = &r.tail {
        let _ = write!(out, "\n\n... [{} bytes left out] ...\n\n{}", r.left_out, tail.trim_end());
    }
    // claude-agent-acp reads the exit code of a failed command from this line
    let head = match (r.timed_out, r.exit_code) {
        (true, _) => format!("Command timed out after {}", duration(timeout_ms)),
        (false, Some(0)) => {
            if out.is_empty() { out.push_str("(Bash completed with no output)"); }
            return text_result(&out, false);
        }
        (false, Some(code)) => format!("Exit code {}", code),
        (false, None) => "The command was stopped before it finished".to_string(),
    };
    text_result(&if out.is_empty() { head } else { format!("{}\n{}", head, out) }, true)
}

const STARTED: &str = "Command running in background with ID: ";
const OUTPUT_IS: &str = " Output is being written to: ";

fn started(c: &WorkspaceCommandState) -> String {
    format!(
        "{start}{OUTPUT_IS}{file}\n\
         Read that file at any time to see the output so far. You are not told when the command ends: call BashOutput with bash_id {id}, and with `wait` to wait for the end. KillShell stops it.",
        start = started_line(&c.id), id = c.id, file = c.output_file
    )
}

/// Claude Code's own words. The bridge finds a command it started again by them.
pub(super) fn started_line(id: &str) -> String { format!("{}{}.", STARTED, id) }

/// The id and the output file in the answer to a command that went into the background.
pub(super) fn started_command(answer: &Value) -> Option<(&str, &str)> {
    let first = answer.get("content").idx(0).get("text").as_str()?.lines().next()?;
    let (id, file) = first.strip_prefix(STARTED)?.split_once('.')?;
    Some((id, file.strip_prefix(OUTPUT_IS)?))
}

fn how_it_ended(c: &WorkspaceCommandState) -> String {
    match (c.running, c.timed_out, c.stopped, c.exit_code) {
        (true, ..) => format!("running, for {} so far", duration(c.run_ms)),
        (_, true, ..) => format!("stopped at its time limit, after {}", duration(c.run_ms)),
        (_, _, _, Some(code)) => format!("finished after {}, exit code {}", duration(c.run_ms), code),
        (_, _, true, None) => format!("stopped after {}", duration(c.run_ms)),
        (_, _, false, None) => format!("ended after {} without an exit code", duration(c.run_ms)),
    }
}

fn standing(c: &WorkspaceCommandState) -> String {
    let mut out = format!("Command {}: {}\nOutput: {} ({} lines)", c.id, how_it_ended(c), c.output_file, c.lines);
    if c.left_out > 0 { let _ = write!(out, "\nThe output was too long for the file: {} bytes before its end are missing.", c.left_out); }
    let tail = c.tail.trim_end();
    if tail.is_empty() { out.push_str(if c.running { "\n\n(no output yet)" } else { "\n\n(no output)" }); } else { let _ = write!(out, "\n\nThe last of it:\n{}", tail); }
    out
}

fn stopped(c: &WorkspaceCommandState) -> String {
    if c.running { return format!("Command {} was asked to stop and is still running.", c.id); }
    if c.stopped { format!("Command {} was stopped after {}. Its output stays in {}", c.id, duration(c.run_ms), c.output_file) }
    else { format!("Command {} was already over: {}. Its output is in {}", c.id, how_it_ended(c), c.output_file) }
}

#[cfg(test)]
mod tests {
    use super::*;
    use super::super::args::parse;
    use crate::json::parse as json;

    fn said(tool: &str, args: Value, result: &str) -> (String, bool) {
        let r = answer(&parse(tool, &args).unwrap(), &json(result).unwrap()).unwrap();
        (r.get("content").idx(0).get("text").str_or_empty().to_string(), r.get("isError").as_bool() == Some(true))
    }
    fn text(tool: &str, args: Value, result: &str) -> String {
        let (t, failed) = said(tool, args, result);
        assert!(!failed, "{}", t);
        t
    }

    #[test]
    fn read_numbers_its_lines() {
        let args = || obj! { "file_path" => "a.txt", "offset" => 9 };
        assert_eq!(text("Read", args(), r#"{"text":"a\n\nb","lines":3,"more":false,"totalLines":11}"#), "9\ta\n10\t\n11\tb");
        let t = text("Read", args(), r#"{"text":"a","lines":1,"more":true}"#);
        assert!(t.starts_with("9\ta\n") && t.ends_with("read further with offset 10]"), "{}", t);
        assert!(text("Read", args(), r#"{"text":"","lines":0,"more":false,"totalLines":0}"#).contains("empty"));
        assert!(text("Read", args(), r#"{"text":"","lines":0,"more":false,"totalLines":4}"#).contains("it has 4 lines"));
        assert!(text("Read", args(), r#"{"text":"","lines":0,"more":true}"#).contains("Line 9 alone"));
        let image = answer(&parse("Read", &obj! { "file_path" => "a.png" }).unwrap(),
            &json(r#"{"text":"","lines":0,"more":false,"image":{"mimeType":"image/png","data":"aGk="}}"#).unwrap()).unwrap();
        assert_eq!(image.get("content").idx(0).get("mimeType").as_str(), Some("image/png"));
    }

    #[test]
    fn changes_are_told_as_claude_code_tells_them() {
        let write = || obj! { "file_path" => "a.txt", "content" => "x" };
        assert_eq!(text("Write", write(), r#"{"created":true,"replaced":0}"#), "File created successfully at: a.txt");
        assert_eq!(text("Write", write(), r#"{"created":false,"replaced":0}"#), "The file a.txt has been updated successfully.");
        let edit = |all: bool| obj! { "file_path" => "a.txt", "old_string" => "x", "new_string" => "y", "replace_all" => all };
        assert_eq!(text("Edit", edit(false), r#"{"created":false,"replaced":1}"#), "The file a.txt has been updated successfully.");
        assert_eq!(text("Edit", edit(true), r#"{"created":false,"replaced":3}"#), "The file a.txt has been updated. All 3 occurrences were successfully replaced.");
        assert!(text("Edit", edit(false), r#"{"created":false,"replaced":1,"warning":"backup left"}"#).ends_with("Note: backup left"));
    }

    #[test]
    fn searches_look_like_ripgrep() {
        assert_eq!(text("Glob", obj! { "pattern" => "*.x" }, r#"{"files":[],"more":false,"unfinished":false}"#), "No files found");
        assert!(text("Glob", obj! { "pattern" => "*" }, r#"{"files":["a","b"],"more":true,"unfinished":false}"#).starts_with("a\nb\n(Results are truncated"));

        let lines = r#"{"lines":[{"file":"a.rs","line":3,"text":"x","matched":true},{"file":"a.rs","line":4,"text":"y","matched":false},{"file":"a.rs","line":9,"text":"x2","matched":true}],"files":[],"more":false,"tooLarge":0,"unfinished":false}"#;
        assert_eq!(text("Grep", obj! { "pattern" => "x", "output_mode" => "content", "-A" => 1 }, lines), "a.rs:3:x\na.rs-4-y\n--\na.rs:9:x2");
        assert_eq!(text("Grep", obj! { "pattern" => "x", "output_mode" => "content", "-n" => false }, lines), "a.rs:x\na.rs-y\na.rs:x2");

        let files = r#"{"lines":[],"files":[{"file":"a.rs","count":2},{"file":"b.rs","count":1}],"more":true,"tooLarge":1,"unfinished":false}"#;
        let t = text("Grep", obj! { "pattern" => "x", "offset" => 4 }, files);
        assert!(t.starts_with("Found 2 files\na.rs\nb.rs\n"), "{}", t);
        assert!(t.contains("Go on with offset 6") && t.contains("1 file was too large"), "{}", t);
        assert!(text("Grep", obj! { "pattern" => "x", "output_mode" => "count" }, files).starts_with("a.rs:2\nb.rs:1\n\nFound 3 total occurrences across 2 files."));
    }

    #[test]
    fn a_failed_command_is_an_error_with_its_exit_code() {
        let args = || obj! { "command" => "x", "timeout" => 125_000 };
        assert_eq!(said("Bash", args(), r#"{"output":"ok\n","leftOut":0,"exitCode":0,"timedOut":false}"#), ("ok".into(), false));
        assert_eq!(said("Bash", args(), r#"{"output":"","leftOut":0,"exitCode":0,"timedOut":false}"#), ("(Bash completed with no output)".into(), false));
        assert_eq!(said("Bash", args(), r#"{"output":"no\n","leftOut":0,"exitCode":3,"timedOut":false}"#), ("Exit code 3\nno".into(), true));
        assert_eq!(said("Bash", args(), r#"{"output":"","leftOut":0,"timedOut":true}"#), ("Command timed out after 2m 5s".into(), true));
        let (t, _) = said("Bash", args(), r#"{"output":"start","tail":"end","leftOut":77,"exitCode":0,"timedOut":false}"#);
        assert!(t.starts_with("start\n") && t.contains("[77 bytes left out]") && t.ends_with("end"), "{}", t);
    }

    #[test]
    fn a_background_command_says_how_to_follow_it() {
        let state = |rest: &str| format!(r#"{{"id":"ab12","outputFile":"C:\\o\\ab12.txt","runMs":65000,"lines":2,"tail":"a\nb\n","leftOut":0,{}}}"#, rest);
        let running = state(r#""running":true,"timedOut":false,"stopped":false"#);
        let done = state(r#""running":false,"timedOut":false,"stopped":false,"exitCode":1"#);
        let ended = state(r#""running":false,"timedOut":false,"stopped":true"#);
        let t = text("Bash", obj! { "command" => "npm run build", "run_in_background" => true }, &running);
        assert!(t.starts_with("Command running in background with ID: ab12. Output is being written to: C:\\o\\ab12.txt\n"), "{}", t);
        let look = || obj! { "bash_id" => "ab12" };
        assert_eq!(text("BashOutput", look(), &running), "Command ab12: running, for 1m 5s so far\nOutput: C:\\o\\ab12.txt (2 lines)\n\nThe last of it:\na\nb");
        assert!(text("BashOutput", look(), &done).contains("finished after 1m 5s, exit code 1"));
        assert!(text("KillShell", look(), &ended).starts_with("Command ab12 was stopped"));
        assert!(text("KillShell", look(), &done).contains("was already over: finished"));
    }

    #[test]
    fn an_answer_of_another_shape_says_what_to_do() {
        let e = answer(&parse("Glob", &obj! { "pattern" => "*" }).unwrap(), &json(r#"{"content":[]}"#).unwrap()).unwrap_err();
        assert!(e.contains("update Leash"), "{}", e);
    }
}
