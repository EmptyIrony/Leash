//! What an agent writes when it calls a workspace tool, checked and translated into the plain values a computer gets
//! (protocol/workspace_tools.rs). The names and shapes are those of Claude Code's own tools, for every agent: Claude calls
//! the workspace by the names of its built-in tools (agentcfg.rs, `toolAliases`), so its skills, subagents and habits
//! must fit, and one set of tools is enough for the others too.
//!
//! What cannot be done here is refused in a sentence that says what to do instead, before anyone is asked to approve it.

use crate::json::Value;
use crate::protocol::{
    WorkspaceBashArgs, WorkspaceCommandArgs, WorkspaceEditArgs, WorkspaceGlobArgs, WorkspaceGrepArgs, WorkspaceGrepMode, WorkspaceReadArgs,
    WorkspaceToolKind, WorkspaceToolPayload, WorkspaceWriteArgs,
};

/// Lines of a Read without a `limit`, as Claude Code reads them.
const READ_LINES: u64 = 2000;
const MAX_READ_LINES: u64 = 100_000;
/// Text of one Read, and with `allow_large`. Both stay under the 200,000 characters schema.rs lets a result have.
const READ_BYTES: u64 = 100_000;
const LARGE_READ_BYTES: u64 = 180_000;
const GLOB_FILES: u64 = 100;
const GREP_ENTRIES: u64 = 250;
const GREP_BYTES: u64 = 100_000;
const MAX_CONTEXT_LINES: u64 = 1000;
const BASH_BYTES: u64 = 30_000;
const BASH_TIMEOUT_MS: u64 = 120_000;
pub const MAX_BASH_TIMEOUT_MS: u64 = 600_000;
const BACKGROUND_TIMEOUT_MS: u64 = 1_800_000;
const MAX_BACKGROUND_TIMEOUT_MS: u64 = 7_200_000;
/// The end of a background command's output that comes with its state; the rest is in its file.
const COMMAND_TAIL_BYTES: u64 = 8_000;
const MAX_WAIT_MS: u64 = 600_000;

/// What Antigravity writes into the arguments of any tool, for its own cards.
pub(super) const AGY_NOTES: [&str; 3] = ["toolSummary", "toolAction", "waitForPreviousTools"];

/// A checked call: what the computer gets, and what only the wording of the answer needs.
#[derive(Clone, Debug, PartialEq)]
pub struct ToolCall {
    pub payload: WorkspaceToolPayload,
    /// Grep's `-n`.
    pub line_numbers: bool,
}

pub fn kind_of(tool: &str) -> Option<WorkspaceToolKind> {
    Some(match tool {
        "Read" => WorkspaceToolKind::Read,
        "Write" => WorkspaceToolKind::Write,
        "Edit" => WorkspaceToolKind::Edit,
        "Glob" => WorkspaceToolKind::Glob,
        "Grep" => WorkspaceToolKind::Grep,
        "Bash" => WorkspaceToolKind::Bash,
        "BashOutput" => WorkspaceToolKind::CommandOutput,
        "KillShell" => WorkspaceToolKind::StopCommand,
        _ => return None,
    })
}

/// Shortens a call to what is left of the time its agent waits: a command is stopped then, a wait for one ends. Returns the
/// arguments to match, for the CLI, which reads them itself.
pub fn within(call: &mut ToolCall, args: &Value, left_ms: u64) -> Value {
    let mut args = args.clone();
    if let Some(b) = call.payload.bash.as_mut().filter(|b| !b.background && b.timeout_ms > left_ms) {
        b.timeout_ms = left_ms;
        args.set("timeout", left_ms);
    }
    if let Some(c) = call.payload.command.as_mut().filter(|c| c.wait_ms > left_ms) {
        c.wait_ms = left_ms;
        args.set("wait", left_ms);
    }
    args
}

fn empty(tool: WorkspaceToolKind) -> WorkspaceToolPayload {
    WorkspaceToolPayload { tool, read: None, write: None, edit: None, glob: None, grep: None, bash: None, command: None, conversation: None }
}

/// The arguments of one call, read by name. A model now and then writes a number or a switch as text: that is read too.
struct Args<'a> { tool: &'a str, args: &'a Value }

impl<'a> Args<'a> {
    fn new(tool: &'a str, args: &'a Value, known: &[&str]) -> Result<Args<'a>, String> {
        if let Some(map) = args.as_object() {
            if let Some(odd) = map.keys().find(|k| !known.contains(&k.as_str()) && !AGY_NOTES.contains(&k.as_str())) {
                return Err(format!("{} takes no `{}` here. It takes: {}.", tool, odd, known.join(", ")));
            }
        }
        Ok(Args { tool, args })
    }

    fn text(&self, key: &str) -> Result<Option<&'a str>, String> {
        match self.args.get(key) {
            Value::Null => Ok(None),
            Value::String(s) => Ok(Some(s.as_str())),
            _ => Err(format!("{}: `{}` must be text", self.tool, key)),
        }
    }

    fn required(&self, key: &str) -> Result<&'a str, String> {
        self.text(key)?.ok_or_else(|| format!("{}: `{}` is missing", self.tool, key))
    }

    fn filled(&self, key: &str) -> Result<&'a str, String> {
        let s = self.required(key)?;
        if s.trim().is_empty() { return Err(format!("{}: `{}` must not be empty", self.tool, key)); }
        Ok(s)
    }

    /// A path that may be left out. Models also write the words a schema warns them about.
    fn path(&self, key: &str) -> Result<Option<String>, String> {
        Ok(self.text(key)?.filter(|s| !s.trim().is_empty() && *s != "undefined" && *s != "null").map(String::from))
    }

    fn number(&self, key: &str) -> Result<Option<u64>, String> {
        let n = match self.args.get(key) {
            Value::Null => return Ok(None),
            Value::Number(n) => Some(*n),
            Value::String(s) => s.trim().parse::<f64>().ok(),
            _ => None,
        };
        match n {
            Some(n) if n.is_finite() && n >= 0.0 && n.fract() == 0.0 && n < 9e15 => Ok(Some(n as u64)),
            _ => Err(format!("{}: `{}` must be a whole number, 0 or more", self.tool, key)),
        }
    }

    fn switch(&self, key: &str) -> Result<Option<bool>, String> {
        match self.args.get(key) {
            Value::Null => Ok(None),
            Value::Bool(b) => Ok(Some(*b)),
            Value::String(s) if s == "true" => Ok(Some(true)),
            Value::String(s) if s == "false" => Ok(Some(false)),
            _ => Err(format!("{}: `{}` must be true or false", self.tool, key)),
        }
    }
}

/// Reads one call of `tool` (one of the names `kind_of` knows).
pub fn parse(tool: &str, args: &Value) -> Result<ToolCall, String> {
    let kind = kind_of(tool).ok_or_else(|| format!("unknown workspace tool: {}", tool))?;
    let mut p = empty(kind);
    let mut line_numbers = true;
    match kind {
        WorkspaceToolKind::Read => p.read = Some(read(tool, args)?),
        WorkspaceToolKind::Write => {
            let a = Args::new(tool, args, &["file_path", "content"])?;
            p.write = Some(WorkspaceWriteArgs { file_path: a.filled("file_path")?.into(), content: a.required("content")?.into() });
        }
        WorkspaceToolKind::Edit => {
            let a = Args::new(tool, args, &["file_path", "old_string", "new_string", "replace_all"])?;
            let e = WorkspaceEditArgs {
                file_path: a.filled("file_path")?.into(),
                old_string: a.required("old_string")?.into(),
                new_string: a.required("new_string")?.into(),
                replace_all: a.switch("replace_all")?.unwrap_or(false),
            };
            if e.old_string == e.new_string { return Err("No changes to make: old_string and new_string are exactly the same.".into()); }
            p.edit = Some(e);
        }
        WorkspaceToolKind::Glob => {
            let a = Args::new(tool, args, &["pattern", "path"])?;
            let (folder, pattern) = split_absolute(a.filled("pattern")?);
            p.glob = Some(WorkspaceGlobArgs { pattern, path: folder.or(a.path("path")?), limit: GLOB_FILES });
        }
        WorkspaceToolKind::Grep => {
            let (g, numbers) = grep(tool, args)?;
            line_numbers = numbers;
            p.grep = Some(g);
        }
        WorkspaceToolKind::Bash => p.bash = Some(bash(tool, args)?),
        WorkspaceToolKind::CommandOutput | WorkspaceToolKind::StopCommand => {
            // models know these tools by several parameter names
            let ids = ["bash_id", "shell_id", "task_id"];
            let a = Args::new(tool, args, &["bash_id", "shell_id", "task_id", "wait"])?;
            let given = ids.iter().copied().find(|k| args.has_val(k)).unwrap_or(if tool == "KillShell" { "shell_id" } else { "bash_id" });
            let wait_ms = a.number("wait")?.unwrap_or(0).min(MAX_WAIT_MS);
            p.command = Some(WorkspaceCommandArgs { id: a.filled(given)?.trim().to_string(), wait_ms, max_bytes: COMMAND_TAIL_BYTES });
        }
    }
    Ok(ToolCall { payload: p, line_numbers })
}

fn read(tool: &str, args: &Value) -> Result<WorkspaceReadArgs, String> {
    let a = Args::new(tool, args, &["file_path", "offset", "limit", "pages", "allow_large"])?;
    let file_path = a.filled("file_path")?.to_string();
    if a.text("pages")?.is_some_and(|p| !p.trim().is_empty()) {
        return Err("PDF pages cannot be read in this workspace. Turn the PDF into text with a command there (for example pdftotext) and read that.".into());
    }
    let large = a.switch("allow_large")?.unwrap_or(false);
    Ok(WorkspaceReadArgs {
        file_path,
        offset: a.number("offset")?.unwrap_or(1).max(1),
        limit: a.number("limit")?.filter(|n| *n > 0).unwrap_or(if large { MAX_READ_LINES } else { READ_LINES }).min(MAX_READ_LINES),
        max_bytes: if large { LARGE_READ_BYTES } else { READ_BYTES },
    })
}

fn grep(tool: &str, args: &Value) -> Result<(WorkspaceGrepArgs, bool), String> {
    let a = Args::new(tool, args, &[
        "pattern", "path", "glob", "output_mode", "-B", "-A", "-C", "context", "-n", "-i", "-o", "type", "head_limit", "offset", "multiline",
    ])?;
    let pattern = a.required("pattern")?.to_string();
    if pattern.is_empty() { return Err("Grep: `pattern` must not be empty".into()); }
    let mode = match a.text("output_mode")? {
        None | Some("" | "files_with_matches") => WorkspaceGrepMode::Files,
        Some("content") => WorkspaceGrepMode::Content,
        Some("count") => WorkspaceGrepMode::Count,
        Some(m) => return Err(format!("Grep: `output_mode` is content, files_with_matches or count, not \"{}\"", m)),
    };
    let mut globs = a.text("glob")?.map(split_globs).unwrap_or_default();
    if let Some(t) = a.text("type")?.map(str::trim).filter(|t| !t.is_empty()) {
        let of_type = type_globs(t).ok_or_else(|| {
            format!("Grep: file type \"{}\" is not known here. Use `glob` instead, for example \"*.{}\".", t, t)
        })?;
        // both must hold: `glob` narrows, so the type only counts when nothing narrower was asked for
        if globs.iter().any(|g| !g.starts_with('!')) {
            return Err("Grep: give either `type` or `glob` here, not both.".into());
        }
        globs.extend(of_type.iter().map(|g| g.to_string()));
    }
    let around = match a.number("context")? { Some(n) => Some(n), None => a.number("-C")? }.unwrap_or(0);
    let content = mode == WorkspaceGrepMode::Content;
    let only_matching = content && a.switch("-o")?.unwrap_or(false);
    let lines = |n: Option<u64>| if content && !only_matching { n.unwrap_or(around).min(MAX_CONTEXT_LINES) } else { 0 };
    let (before, after) = (lines(a.number("-B")?), lines(a.number("-A")?));
    let g = WorkspaceGrepArgs {
        pattern,
        path: a.path("path")?,
        globs,
        mode,
        ignore_case: a.switch("-i")?.unwrap_or(false),
        multiline: a.switch("multiline")?.unwrap_or(false),
        only_matching,
        before,
        after,
        skip: a.number("offset")?.unwrap_or(0),
        limit: a.number("head_limit")?.unwrap_or(GREP_ENTRIES),
        max_bytes: GREP_BYTES,
    };
    Ok((g, a.switch("-n")?.unwrap_or(true)))
}

fn bash(tool: &str, args: &Value) -> Result<WorkspaceBashArgs, String> {
    // `description` is for the card; there is no sandbox here that the last two could open
    let a = Args::new(tool, args, &["command", "timeout", "description", "run_in_background", "dangerouslyDisableSandbox", "allowed_domains"])?;
    let command = a.filled("command")?.to_string();
    if command.contains('\0') { return Err("Bash: `command` must not contain a NUL character".into()); }
    let background = a.switch("run_in_background")?.unwrap_or(false);
    let (usual, most) = if background { (BACKGROUND_TIMEOUT_MS, MAX_BACKGROUND_TIMEOUT_MS) } else { (BASH_TIMEOUT_MS, MAX_BASH_TIMEOUT_MS) };
    let timeout_ms = a.number("timeout")?.filter(|n| *n > 0).unwrap_or(usual).min(most);
    Ok(WorkspaceBashArgs { command, timeout_ms, max_bytes: BASH_BYTES, background })
}

/// An absolute pattern (`D:\App\src\**\*.ts`) is a folder and a pattern in it.
fn split_absolute(pattern: &str) -> (Option<String>, String) {
    let p = pattern.replace('\\', "/");
    let bytes = p.as_bytes();
    let absolute = p.starts_with('/') || (bytes.len() > 2 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':' && bytes[2] == b'/');
    if !absolute { return (None, p); }
    let glob_at = p.find(['*', '?', '[', '{']).unwrap_or(p.len());
    let cut = p[..glob_at].rfind('/').unwrap_or(0);
    // the slash of a drive or of the whole disk belongs to the folder
    let folder = if cut == 0 || p[..cut].ends_with(':') { &p[..cut + 1] } else { &p[..cut] };
    (Some(folder.to_string()), p[cut + 1..].to_string())
}

/// `*.ts, *.tsx` or `*.ts *.tsx`: spaces, and commas outside braces, separate patterns.
fn split_globs(s: &str) -> Vec<String> {
    let mut out = vec![];
    let mut word = String::new();
    let mut depth = 0usize;
    for c in s.chars() {
        match c {
            '{' => { depth += 1; word.push(c); }
            '}' => { depth = depth.saturating_sub(1); word.push(c); }
            c if c.is_whitespace() || (c == ',' && depth == 0) => {
                if !word.is_empty() { out.push(std::mem::take(&mut word)); }
            }
            c => word.push(c),
        }
    }
    if !word.is_empty() { out.push(word); }
    out
}

/// The files of ripgrep's more common `--type` names.
fn type_globs(t: &str) -> Option<&'static [&'static str]> {
    let globs: &'static [&'static str] = match t {
        "js" => &["*.js", "*.jsx", "*.mjs", "*.cjs", "*.vue"],
        "ts" | "typescript" => &["*.ts", "*.tsx", "*.mts", "*.cts"],
        "py" | "python" => &["*.py", "*.pyi"],
        "rust" | "rs" => &["*.rs"],
        "go" => &["*.go"],
        "java" => &["*.java"],
        "kotlin" | "kt" => &["*.kt", "*.kts"],
        "swift" => &["*.swift"],
        "c" => &["*.c", "*.h"],
        "cpp" | "c++" => &["*.cpp", "*.cc", "*.cxx", "*.hpp", "*.hh", "*.hxx", "*.h", "*.inl"],
        "cs" | "csharp" => &["*.cs"],
        "objc" => &["*.m", "*.h"],
        "objcpp" => &["*.mm", "*.h"],
        "ruby" | "rb" => &["*.rb", "*.gemspec", "Gemfile", "Rakefile"],
        "php" => &["*.php"],
        "lua" => &["*.lua"],
        "dart" => &["*.dart"],
        "scala" => &["*.scala", "*.sbt"],
        "sh" | "shell" | "bash" => &["*.sh", "*.bash", "*.zsh"],
        "ps" | "powershell" => &["*.ps1", "*.psm1", "*.psd1"],
        "html" => &["*.html", "*.htm"],
        "css" => &["*.css", "*.scss"],
        "json" => &["*.json"],
        "yaml" | "yml" => &["*.yaml", "*.yml"],
        "toml" => &["*.toml", "Cargo.lock"],
        "xml" => &["*.xml", "*.xsd", "*.xsl", "*.csproj", "*.props", "*.targets"],
        "md" | "markdown" => &["*.md", "*.markdown", "*.mdx"],
        "sql" => &["*.sql"],
        "gradle" => &["*.gradle", "*.gradle.kts"],
        "cmake" => &["*.cmake", "CMakeLists.txt"],
        "make" => &["Makefile", "makefile", "*.mk", "*.mak"],
        "proto" | "protobuf" => &["*.proto"],
        "txt" => &["*.txt"],
        "svelte" => &["*.svelte"],
        "vue" => &["*.vue"],
        _ => return None,
    };
    Some(globs)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn grep_args(args: Value) -> WorkspaceGrepArgs { parse("Grep", &args).unwrap().payload.grep.unwrap() }

    #[test]
    fn the_built_in_spelling_is_understood() {
        let r = parse("Read", &obj! { "file_path" => "D:\\App\\a.txt", "offset" => 5, "limit" => "20" }).unwrap().payload.read.unwrap();
        assert_eq!((r.file_path.as_str(), r.offset, r.limit), ("D:\\App\\a.txt", 5, 20));
        let r = parse("Read", &obj! { "file_path" => "a.txt", "allow_large" => true }).unwrap().payload.read.unwrap();
        assert_eq!((r.offset, r.max_bytes), (1, LARGE_READ_BYTES));

        let e = parse("Edit", &obj! { "file_path" => "a.txt", "old_string" => "a", "new_string" => "", "replace_all" => true }).unwrap().payload.edit.unwrap();
        assert!(e.replace_all && e.new_string.is_empty());

        let b = parse("Bash", &obj! { "command" => "npm test", "timeout" => 9_000_000, "description" => "Run the tests", "dangerouslyDisableSandbox" => true }).unwrap();
        assert_eq!(b.payload.tool, WorkspaceToolKind::Bash);
        assert_eq!(b.payload.bash.unwrap().timeout_ms, MAX_BASH_TIMEOUT_MS);
        let b = parse("Bash", &obj! { "command" => "ls" }).unwrap().payload.bash.unwrap();
        assert_eq!((b.timeout_ms, b.background), (BASH_TIMEOUT_MS, false));
    }

    #[test]
    fn a_command_in_the_background_has_more_time() {
        let bash = |args: Value| parse("Bash", &args).unwrap().payload.bash.unwrap();
        let b = bash(obj! { "command" => "npm run build", "run_in_background" => true });
        assert_eq!((b.timeout_ms, b.background), (BACKGROUND_TIMEOUT_MS, true));
        assert_eq!(bash(obj! { "command" => "x", "run_in_background" => true, "timeout" => 9_000_000 }).timeout_ms, MAX_BACKGROUND_TIMEOUT_MS);

        let c = parse("BashOutput", &obj! { "bash_id" => "ab12", "wait" => 9_000_000 }).unwrap().payload;
        assert_eq!((c.tool, c.command.as_ref().map(|c| (c.id.as_str(), c.wait_ms))), (WorkspaceToolKind::CommandOutput, Some(("ab12", MAX_WAIT_MS))));
        let c = parse("KillShell", &obj! { "bash_id" => "ab12" }).unwrap().payload;
        assert_eq!((c.tool, c.command.unwrap().id), (WorkspaceToolKind::StopCommand, "ab12".to_string()));
        assert!(parse("KillShell", &Value::object()).unwrap_err().contains("shell_id"));
    }

    #[test]
    fn a_call_is_shortened_to_what_its_agent_waits() {
        let short = |tool: &str, args: Value| { let mut c = parse(tool, &args).unwrap(); let a = within(&mut c, &args, 30_000); (c.payload, a) };
        let (p, a) = short("Bash", obj! { "command" => "npm test" });
        assert_eq!((p.bash.unwrap().timeout_ms, a.get("timeout").as_u64()), (30_000, Some(30_000)), "its default is longer too");
        let (p, a) = short("Bash", obj! { "command" => "ls", "timeout" => 5_000 });
        assert_eq!((p.bash.unwrap().timeout_ms, a.get("timeout").as_u64()), (5_000, Some(5_000)));
        let (p, a) = short("Bash", obj! { "command" => "npm start", "run_in_background" => true });
        assert_eq!((p.bash.unwrap().timeout_ms, a.has("timeout")), (BACKGROUND_TIMEOUT_MS, false), "nobody waits for that one");
        let (p, a) = short("BashOutput", obj! { "bash_id" => "ab12", "wait" => 600_000 });
        assert_eq!((p.command.unwrap().wait_ms, a.get("wait").as_u64()), (30_000, Some(30_000)));
    }

    #[test]
    fn grep_modes_context_and_filters() {
        let g = grep_args(obj! { "pattern" => "fn main" });
        assert_eq!((g.mode, g.limit, g.before, g.after), (WorkspaceGrepMode::Files, GREP_ENTRIES, 0, 0));
        let g = grep_args(obj! { "pattern" => "x", "output_mode" => "content", "-C" => 2, "-A" => 5, "-i" => true, "head_limit" => 0 });
        assert_eq!((g.mode, g.limit, g.before, g.after, g.ignore_case), (WorkspaceGrepMode::Content, 0, 2, 5, true));
        // context belongs to the matching lines only
        let g = grep_args(obj! { "pattern" => "x", "output_mode" => "count", "context" => 3 });
        assert_eq!((g.before, g.after), (0, 0));
        assert_eq!(grep_args(obj! { "pattern" => "x", "glob" => "*.{ts,tsx}, *.js !dist/**" }).globs, vec!["*.{ts,tsx}", "*.js", "!dist/**"]);
        assert_eq!(grep_args(obj! { "pattern" => "x", "type" => "rust" }).globs, vec!["*.rs"]);
        assert!(!parse("Grep", &obj! { "pattern" => "x", "output_mode" => "content", "-n" => false }).unwrap().line_numbers);
    }

    #[test]
    fn an_absolute_pattern_names_its_folder() {
        let g = |pattern: &str| {
            let g = parse("Glob", &obj! { "pattern" => pattern }).unwrap().payload.glob.unwrap();
            (g.path.unwrap_or_default(), g.pattern)
        };
        assert_eq!(g("src/**/*.ts"), (String::new(), "src/**/*.ts".into()));
        assert_eq!(g("D:\\App\\src\\**\\*.ts"), ("D:/App/src".into(), "**/*.ts".into()));
        assert_eq!(g("D:/*.ts"), ("D:/".into(), "*.ts".into()));
        assert_eq!(g("/home/me/a/b.txt"), ("/home/me/a".into(), "b.txt".into()));
        assert_eq!(g("/*.txt"), ("/".into(), "*.txt".into()));
    }

    #[test]
    fn what_cannot_be_done_is_refused_with_a_way_out() {
        let err = |tool: &str, args: Value| parse(tool, &args).unwrap_err();
        assert!(err("Read", obj! { "file_path" => "a.pdf", "pages" => "1-5" }).contains("pdftotext"));
        assert!(err("Read", obj! { "path" => "a.txt" }).contains("file_path"), "the old name is explained");
        assert!(err("Read", obj! { "file_path" => "a.txt", "offset" => -3 }).contains("offset"));
        assert!(err("Grep", obj! { "pattern" => "x", "type" => "cobol" }).contains("glob"));
        assert!(err("Grep", obj! { "pattern" => "x", "type" => "js", "glob" => "src/**" }).contains("either"));
        assert!(err("Grep", obj! { "pattern" => "x", "output_mode" => "lines" }).contains("files_with_matches"));
        assert!(err("Edit", obj! { "file_path" => "a", "old_string" => "x", "new_string" => "x" }).contains("same"));
        assert!(err("Bash", obj! { "command" => "ls", "cwd" => "src" }).contains("cwd"));
        assert!(err("Bash", obj! { "command" => " " }).contains("empty"));
        assert!(err("Format", obj! {}).contains("unknown"));
    }
}
