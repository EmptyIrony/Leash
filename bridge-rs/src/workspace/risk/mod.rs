//! What still asks the user in a mode that runs edits and commands on its own (Antigravity's Auto, hub/inbound.rs): the few
//! calls whose effect cannot be taken back or reaches beyond the workspace.
//!
//! This is a guard against accidents, not a security boundary. It reads the text of a call and knows the usual ways to
//! write the usual commands; an agent that wants to hide something from it can (a script it wrote before, code in another
//! language, a name it puts together at run time). What it cannot take apart with confidence asks.
//!
//! `of` is the only way in, and the lists below are the only place where the risky calls are named.

mod parse;
#[cfg(test)]
mod tests;

use super::WORKSPACE_SERVER;
use crate::json::Value;
use crate::protocol::WorkspaceShellKind as Shell;
use parse::{is_posix_keyword, is_power_keyword, parse, Simple, Word, MAX_DEPTH};

/// Characters one command may cost to look through, those that are read several times counted each time. Far above what a
/// command needs; what is above it asks, so that no command can keep the bridge busy.
const MOST_WORK: usize = 1 << 19;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RiskKind {
    /// Pushes, throws work away, or rewrites history.
    Git,
    Delete,
    /// Ends or restarts processes, services, the computer, Leash.
    Process,
    /// Software outside of the project comes or goes.
    Install,
    /// Settings of the system or the user account.
    System,
    /// Something leaves this computer.
    Publish,
    /// Runs code that comes from the network or a pipe.
    Download,
    Elevation,
    Credentials,
    /// What an agent or the bridge may do, and hooks that run by themselves.
    Settings,
    /// Not understood with confidence.
    Unclear,
}

use RiskKind::*;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Risk {
    pub kind: RiskKind,
    /// What "always allow in this conversation" on its card remembers: this very call and nothing else.
    pub key: String,
}

/// A call as the gate gets it. Looking for its risk is left to the gate, which does it only where a risk counts: a command
/// that gives trouble here can then not touch other agents and modes.
#[derive(Clone, Debug)]
pub struct Call {
    tool: String,
    args: Value,
    shells: Vec<Shell>,
    root: String,
}

impl Call {
    pub(crate) fn new(tool: &str, args: &Value, shell: Option<Shell>, root: &str) -> Call {
        Call { tool: tool.to_string(), args: args.clone(), shells: shells(shell, root), root: root.to_string() }
    }
    pub(crate) fn risk(&self) -> Option<Risk> { of(&self.tool, &self.args, &self.shells, &self.root) }
}

/// The shells a command may be meant for: the one the computer named, else what its folder leaves open.
fn shells(known: Option<Shell>, root: &str) -> Vec<Shell> {
    match known {
        Some(s) => vec![s],
        None if root.starts_with('/') => vec![Shell::Posix],
        None => vec![Shell::Posix, Shell::PowerShell, Shell::Cmd],
    }
}

/// Key identifying one exact call for per-call `allow_always` and escalation deduplication.
pub(crate) fn call_key(tool: &str, args: &Value) -> String {
    let what = if tool == "Bash" { args.get("command").as_str().unwrap_or("").to_string() } else { args.to_json() };
    format!("{}:{}\n{}", WORKSPACE_SERVER, tool, what)
}

/// Why a call of a workspace tool asks although the mode would run it, or None. The workspace's computer itself refuses
/// file tools outside of the folder (docs/remote-workspace.md), so that needs no question here.
pub(crate) fn of(tool: &str, args: &Value, shells: &[Shell], root: &str) -> Option<Risk> {
    let text = |k: &str| args.get(k).as_str().unwrap_or("");
    let kind = match tool {
        "Bash" => {
            let c = text("command");
            if shells.is_empty() { Some(Unclear) } else { shells.iter().find_map(|s| Look { root, left: MOST_WORK, ..Look::default() }.all(c, *s)) }
        }
        "Write" | "Edit" => changed(text("file_path")),
        "Read" => secret(text("file_path")).then_some(Credentials),
        "Grep" => {
            let globs = text("glob");
            (secret(text("path")) || globs.split([',', '{', '}', ' ']).any(|g| !g.starts_with('!') && secret(g))).then_some(Credentials)
        }
        "Glob" | "BashOutput" | "KillShell" | "ReadSkill" => None,
        _ => Some(Unclear),
    }?;
    Some(Risk { kind, key: call_key(tool, args) })
}

// MARK: paths

fn slashed(p: &str) -> String { p.trim().trim_matches(['"', '\'']).replace('\\', "/").to_lowercase() }

fn file_name(p: &str) -> String { slashed(p).rsplit('/').next().unwrap_or("").to_string() }

/// Credentials, as far as a path shows it.
fn secret(p: &str) -> bool {
    const FOLDERS: &[&str] = &[".ssh", ".gnupg", ".aws", ".azure", ".kube", ".password-store", "keychains"];
    const FILES: &[&str] = &[
        ".netrc", "_netrc", ".pypirc", ".git-credentials", ".vault-token", ".credentials.json", "credentials.json", "id_rsa", "id_ed25519",
        "id_ecdsa", "id_dsa", "login data", ".pgpass", ".envrc", "application_default_credentials.json",
    ];
    const ENDS: &[&str] = &[".pem", ".p12", ".pfx", ".p8", ".jks", ".keystore", ".kdbx", ".keychain", ".keychain-db", ".ppk"];
    const PATHS: &[&str] = &[".gradle/gradle.properties", ".docker/config.json", ".config/gh/hosts.yml", ".leash/config.json", ".codex/auth.json"];
    let p = slashed(p);
    let last = p.rsplit('/').next().unwrap_or("").trim_matches('*');
    let dotenv = last == ".env" || last.strip_prefix(".env.").is_some_and(|e| !matches!(e, "example" | "sample" | "template" | "dist" | "defaults"));
    dotenv || FILES.contains(&last) || p.split('/').any(|c| FOLDERS.contains(&c)) || ENDS.iter().any(|e| last.ends_with(e)) || PATHS.iter().any(|e| p.ends_with(e))
        || in_home(&p) == Some(".npmrc")
}

/// The path below a home folder; `p` is `slashed`.
fn in_home(p: &str) -> Option<&str> {
    ["~/", "$home/", "${home}/", "$env:userprofile/", "%userprofile%/", "/root/"].iter().find_map(|h| p.strip_prefix(h))
        .or_else(|| ["/home/", "/users/", "c:/users/", "/c/users/"].iter().find_map(|h| p.strip_prefix(h)).and_then(|p| p.split_once('/')).map(|(_, p)| p))
}

/// Files that say what an agent or the bridge may do, or that make git or an editor run something.
fn settings(p: &str) -> bool {
    let p = slashed(p);
    let parts: Vec<&str> = p.split('/').collect();
    let (last, has) = (*parts.last().unwrap_or(&""), |c: &str| parts.contains(&c));
    // the bridge keeps worktrees and the output of commands in its folder too
    let leash = parts.iter().position(|c| *c == ".leash").is_some_and(|i| !matches!(parts.get(i + 1), Some(&("worktrees" | "commands" | "scripts" | "uploads"))));
    has(".git") || has(".gemini") || has(".codex") || has(".husky") || leash
        || (has(".claude") && (last.starts_with("settings") || has("hooks") || last == ".claude"))
        || (has(".vscode") && matches!(last, "settings.json" | "tasks.json"))
        || matches!(last, "hooks.json" | "mcp_config.json" | ".mcp.json" | ".claude.json" | ".gitconfig")
}

/// Folders of the system, and files that every new shell runs.
fn system_place(p: &str) -> bool {
    const FOLDERS: &[&str] = &[
        "/etc/", "/usr/", "/bin/", "/sbin/", "/boot/", "/library/", "/system/", "/private/etc/", "c:/windows", "c:/program files", "c:/programdata",
        "/c/windows", "/c/program files", "/applications/",
    ];
    const FILES: &[&str] = &[".bashrc", ".zshrc", ".profile", ".bash_profile", ".zprofile", ".zshenv", "profile.ps1", "microsoft.powershell_profile.ps1"];
    let p = slashed(p);
    FOLDERS.iter().any(|f| p.starts_with(f)) || FILES.contains(&p.rsplit('/').next().unwrap_or("")) || p.starts_with("$profile") || p.contains("/library/launch")
}

fn changed(p: &str) -> Option<RiskKind> { if secret(p) { Some(Credentials) } else if settings(p) { Some(Settings) } else { None } }

/// Relative, below the folder it starts from, and nothing left to be filled in.
fn plain(w: &Word) -> bool { !w.glob && plain_but_for_wildcards(w) }

fn plain_but_for_wildcards(w: &Word) -> bool {
    let p = slashed(&w.text);
    !w.dynamic && !p.is_empty() && !p.starts_with(['/', '~', '-']) && !p.contains([':', '$', '%', '{']) && !p.split('/').any(|c| c == "..")
}

const WILDCARDS: [char; 4] = ['*', '?', '[', '{'];

/// What a build or a test run makes again. A source folder of that name is not.
fn build_output(w: &Word) -> bool {
    const FOLDERS: &[&str] = &["build", "target", ".gradle", "node_modules", "__pycache__", "dist", ".next", ".nuxt", ".turbo", ".pytest_cache", "coverage"];
    let p = slashed(&w.text);
    // a wildcard only below such a folder
    let mut named = p.split('/').take_while(|c| !c.contains(WILDCARDS));
    plain_but_for_wildcards(w) && (p.ends_with(".pyc") || !through_src(&p) && named.any(|c| FOLDERS.contains(&c)))
}

fn through_src(p: &str) -> bool { p.split('/').any(|c| c == "src") }

/// Something with a name of its own in a folder for temporary files.
fn temporary(w: &Word) -> bool {
    const FOLDERS: &[&str] = &["/tmp/", "/private/tmp/", "$tmpdir/", "${tmpdir}/", "${tmpdir:-/tmp}/", "%temp%/", "%tmp%/", "$env:temp/", "$env:tmp/"];
    let p = slashed(&w.text);
    FOLDERS.iter().find_map(|f| p.strip_prefix(f)).is_some_and(|rest| {
        let name = rest.split('/').next().unwrap_or("");
        !w.hidden && !matches!(name, "" | ".") && !name.contains(WILDCARDS) && !rest.contains("..") && !rest.contains(['$', '%'])
    })
}

/// GITHUB_TOKEN and githubToken, but not MAX_TOKENS or TOKENIZERS_PARALLELISM.
fn secret_name(n: &str) -> bool {
    let mut parts = String::new();
    for c in n.chars() {
        if c.is_uppercase() && parts.ends_with(|p: char| p.is_lowercase()) { parts.push('_'); }
        parts.push(c);
    }
    let parts = parts.to_uppercase();
    ["API_KEY", "PRIVATE_KEY", "ACCESS_KEY", "CREDENTIAL"].iter().any(|k| parts.contains(k))
        || parts.split('_').any(|p| ["TOKEN", "SECRET", "SECRETS", "PASSWORD", "PASSWORDS", "PASSWD", "APIKEY"].iter().any(|e| p.ends_with(e)))
}

/// A variable in the text whose name says that it holds a secret.
fn secret_variable(t: &str) -> bool {
    let name = |s: &str| s.chars().take_while(|c| c.is_ascii_alphanumeric() || *c == '_').collect::<String>();
    let dollar = t.split('$').skip(1).any(|s| {
        let s = s.trim_start_matches('{');
        secret_name(&name(s.get(..4).filter(|e| e.eq_ignore_ascii_case("env:")).map_or(s, |_| &s[4..])))
    });
    dollar || t.split('%').skip(1).step_by(2).any(|s| secret_name(&name(s)))
}

// MARK: words

fn is_option(w: &Word) -> bool { w.text.starts_with('-') && w.text.len() > 1 }
fn is(w: &Word, t: &str) -> bool { w.text.eq_ignore_ascii_case(t) }
fn any(args: &[Word], of: &[&str]) -> bool { args.iter().any(|a| of.iter().any(|t| is(a, t))) }
/// Exactly so: the options of git and curl tell upper from lower case.
fn exact(args: &[Word], of: &[&str]) -> bool { args.iter().any(|a| of.contains(&a.text.as_str())) }
/// One of these letters in a "-rf" of single letters.
fn letters(args: &[Word], of: &str) -> bool {
    args.iter().any(|a| is_option(a) && !a.text.starts_with("--") && a.text[1..].chars().any(|c| of.contains(c)))
}
fn operands(args: &[Word]) -> Vec<&Word> { args.iter().filter(|a| !is_option(a)).collect() }

/// Options whose value is the next word, for programs that run another one or have subcommands. Without them the value
/// would be taken for the program or the subcommand.
fn valued(name: &str) -> &'static [&'static str] {
    match name {
        "timeout" | "gtimeout" => &["-s", "-k", "--signal", "--kill-after"],
        "nice" => &["-n", "--adjustment"],
        "ionice" => &["-c", "-n", "--class", "--classdata"],
        "stdbuf" => &["-i", "-o", "-e"],
        "watch" => &["-n", "--interval"],
        "caffeinate" => &["-t", "-w"],
        "exec" => &["-a"],
        "env" => &["-u", "-C", "--unset", "--chdir"],
        "xargs" => &["-I", "-n", "-P", "-a", "-d", "-L", "-s", "-E", "--arg-file", "--delimiter", "--max-args", "--max-procs", "--max-lines"],
        "parallel" => &["-j", "-a", "-I", "-n", "-N", "--jobs", "--arg-file"],
        "wsl" => &["-d", "-u", "--distribution", "--user", "--cd"],
        "npm" => &["-w", "-C", "--prefix", "--workspace", "--registry", "--loglevel", "--tag", "--otp", "--userconfig", "--cache"],
        "pnpm" | "yarn" | "bun" => &["-C", "-F", "--dir", "--cwd", "--filter", "--registry", "--loglevel", "--tag", "--otp"],
        "npx" => &["-p", "-c", "-w", "--package", "--call", "--workspace", "--prefix", "--from", "--with", "--python", "--spec", "--index-url"],
        "uv" => &["-p", "--project", "--directory", "--python", "--with", "--with-requirements", "--with-editable", "--extra", "--group", "--env-file", "--index-url", "--config-file"],
        "poetry" => &["-C", "-P", "--directory", "--project"],
        "conda" | "mamba" => &["-n", "-p", "--name", "--prefix"],
        "cargo" => &["-C", "-Z", "--manifest-path", "--config", "--color"],
        "docker" | "podman" | "docker-compose" | "podman-compose" => &[
            "-f", "-p", "-H", "-c", "-l", "--file", "--project-name", "--project-directory", "--env-file", "--profile", "--host", "--context", "--config", "--log-level", "--ansi", "--progress", "--parallel",
        ],
        "docker exec" => &["-e", "-u", "-w", "--env", "--env-file", "--user", "--workdir", "--detach-keys", "--index"],
        "gh" | "glab" => &["-R", "--repo", "--hostname"],
        "aws" => &["--profile", "--region", "--output", "--query", "--endpoint-url"],
        "kubectl" | "helm" => &["-n", "-s", "--namespace", "--context", "--cluster", "--kubeconfig", "--kube-context", "--server"],
        "git" => &["-c", "-C", "--config-env", "--git-dir", "--work-tree", "--namespace", "--exec-path"],
        "git restore" => &["-s", "--source"],
        _ => &[],
    }
}
/// Where the next operand of `name` stands: no option and no option's value.
fn next_operand(name: &str, args: &[Word], mut from: usize) -> Option<usize> {
    while let Some(a) = args.get(from) {
        if valued(name).contains(&a.text.as_str()) { from += 2 } else if is_option(a) { from += 1 } else { return Some(from) }
    }
    None
}
fn operands_of<'a>(name: &str, args: &'a [Word]) -> Vec<&'a Word> {
    std::iter::successors(next_operand(name, args, 0), |i| next_operand(name, args, i + 1)).map(|i| &args[i]).collect()
}
fn lower(words: &[&Word], n: usize) -> String { words.get(n).map(|w| w.text.to_lowercase()).unwrap_or_default() }
fn behind(args: &[Word], i: usize) -> &[Word] { args.get(i + 1..).unwrap_or_default() }
/// `-Rec` for `-Recurse`: PowerShell takes a parameter by the start of its name.
fn param(w: &Word, full: &str, min: usize) -> bool {
    let Some(n) = w.text.strip_prefix(['-', '/']) else { return false };
    let n = n.split(':').next().unwrap_or("").to_lowercase();
    n.len() >= min && full.starts_with(&n)
}
/// The value of a parameter: after its colon, or the next word.
fn value(args: &[Word], i: usize) -> Word {
    match args[i].text.split_once([':', '=']) {
        Some((_, v)) if !v.is_empty() => Word { text: v.to_string(), ..args[i].clone() },
        _ => args.get(i + 1).cloned().unwrap_or_default(),
    }
}
fn is_assignment(w: &Word) -> bool {
    w.text.split_once('=').is_some_and(|(n, _)| !n.is_empty() && !n.starts_with(|c: char| c.is_ascii_digit()) && n.trim_end_matches('+').chars().all(|c| c.is_ascii_alphanumeric() || c == '_'))
}
fn joined(args: &[Word]) -> Word {
    Word { text: args.iter().map(|a| a.text.as_str()).collect::<Vec<_>>().join(" "), dynamic: args.iter().any(|a| a.dynamic), ..Word::default() }
}

fn program_name(t: &str) -> String {
    let n = file_name(t.trim_start_matches(['@', ',', ';', '=']));
    for e in [".exe", ".cmd", ".bat", ".com", ".ps1"] { if let Some(b) = n.strip_suffix(e) && !b.is_empty() { return b.to_string(); } }
    n
}

/// Programs that only look at the files they are given.
const READERS: &[&str] = &[
    "cat", "type", "ls", "dir", "tree", "grep", "egrep", "rg", "findstr", "select-string", "sls", "head", "tail", "less", "more", "get-content", "gc",
    "get-childitem", "gci", "get-item", "gi", "get-itemproperty", "gp", "test-path", "resolve-path", "stat", "file", "wc", "diff", "fc", "cmp", "jq", "git",
    "find", "fd", "test", "[", "which", "where", "readlink", "realpath", "basename", "dirname", "cd", "pushd", "set-location", "du", "sha256sum",
];
const COPIERS: &[&str] = &["cp", "mv", "ln", "install", "rsync", "copy", "move", "xcopy", "robocopy", "copy-item", "move-item", "cpi", "mi"];
const WRITERS: &[&str] = &[
    "tee", "touch", "mkdir", "md", "truncate", "new-item", "ni", "set-content", "add-content", "clear-content", "ac", "out-file", "tee-object", "rename-item", "ren", "chmod",
    "rm", "del", "erase", "rd", "ri", "rmdir", "unlink", "remove-item", "curl", "wget", "iwr", "irm", "invoke-webrequest", "invoke-restmethod",
];
/// What npx, uvx and the like may fetch unasked: the usual tools of a project.
const TOOLS: &[&str] = &[
    "tsc", "tsx", "ts-node", "vue-tsc", "svelte-check", "eslint", "prettier", "biome", "@biomejs/biome", "stylelint", "vitest", "jest", "mocha", "playwright", "cypress", "vite", "next", "nuxt", "astro",
    "webpack", "rollup", "esbuild", "turbo", "nx", "lerna", "expo", "prisma", "drizzle-kit", "tailwindcss", "storybook", "rimraf", "ruff", "black", "isort", "flake8", "mypy", "pyright", "pytest", "pre-commit",
];
/// Code for another program that is written into the command: it asks where both words of a line stand in it.
const CODE: &[(&str, &str, RiskKind)] = &[
    ("rmtree", "", Delete), ("rmsync", "", Delete), ("unlink", "", Delete), ("os.remove", "", Delete), ("rmdir", "", Delete), ("removedirs", "", Delete), (".rm(", "", Delete), ("rimraf", "", Delete),
    ("subprocess", "", Unclear), ("child_process", "", Unclear), ("os.system", "", Unclear), ("popen", "", Unclear), ("os.exec", "", Unclear), ("spawn", "", Unclear),
    ("system(", "", Unclear), ("__import__", "", Unclear), ("base64", "", Unclear), ("atob(", "", Unclear), ("ctypes", "", Unclear), ("winreg", "", System), ("os.kill", "", Process), ("process.kill", "", Process),
    ("requests.p", "", Publish), ("requests.delete", "", Publish), (".post(", "", Publish), (".put(", "", Publish), ("urlopen(", "data=", Publish), ("smtplib", "", Publish),
    ("socket", ".connect(", Publish), ("socket", ".send", Publish), (".ssh", "", Credentials), (".netrc", "", Credentials), ("gradle.properties", "", Credentials),
];
/// Settings that such code writes: one of the files and one of the words.
const CODE_SETTINGS: (&[&str], &[&str]) = (
    &[".claude/settings", ".claude.json", ".mcp.json", ".git/hooks", ".git/config", ".gemini/", ".codex/", ".husky/"],
    &["write", "dump(", "'w'", "\"w\"", "'a'", "\"a\"", "copy", "rename", "symlink"],
);
/// Calls of .NET in PowerShell, which are no commands.
const POWER_CALLS: &[(&str, RiskKind)] = &[
    ("::delete", Delete), (".delete(", Delete), (".kill(", Process), ("::setenvironmentvariable", System), ("downloadstring", Download), ("downloadfile", Download),
    ("downloaddata", Download), ("uploadfile", Publish), ("uploadstring", Publish), ("frombase64string", Unclear), ("scriptblock]::create", Unclear),
    ("invokescript", Unclear), ("diagnostics.process]::start", Unclear),
];

/// A name of a script or task that sends the project somewhere.
fn sends(task: &str) -> bool {
    let t = task.to_lowercase();
    t.contains("publish") && !t.contains("mavenlocal") || t.contains("deploy") || t == "release" || t.starts_with("release:")
}
/// The same for the file of a script. What is in it is not read.
fn sending_script(p: &str) -> bool {
    let n = file_name(p);
    sends(n.rsplit_once('.').map_or(&n, |(stem, _)| stem))
}

fn when(yes: bool, k: RiskKind) -> Option<RiskKind> { yes.then_some(k) }

/// One command text on its way through, with what earlier parts of it did.
#[derive(Default)]
struct Look<'a> {
    /// The workspace folder, where the command starts.
    root: &'a str,
    /// It went out of the workspace folder: a relative path says nothing any more.
    moved: bool,
    /// It went into a folder of sources.
    in_src: bool,
    venv: bool,
    /// It has started something in the background.
    background: bool,
    /// The next command shows a few lines of this one that hold no secret.
    filtered: bool,
    /// Names of files it downloads.
    fetched: Vec<String>,
    /// Commands written inside others, and programs that run others.
    depth: usize,
    calls: usize,
    /// What is left of `MOST_WORK`.
    left: usize,
}

impl Look<'_> {
    fn all(&mut self, text: &str, shell: Shell) -> Option<RiskKind> { self.check(text, shell).or(when(self.left == 0, Unclear)) }

    /// False, and nothing left, when it would be too much.
    fn can_afford(&mut self, n: usize) -> bool {
        self.left = self.left.saturating_sub(n);
        self.left > 0
    }

    fn check(&mut self, text: &str, shell: Shell) -> Option<RiskKind> {
        if !self.can_afford(text.len()) { return Some(Unclear); }
        let Ok(all) = parse(text, shell, self.depth) else { return Some(Unclear) };
        if shell == Shell::PowerShell {
            let t = text.to_lowercase();
            if let Some((_, k)) = POWER_CALLS.iter().find(|(w, _)| t.contains(w)) { return Some(*k); }
        }
        let mut outside = Vec::new();
        for (i, s) in all.iter().enumerate() {
            outside.extend(std::iter::repeat_n((self.moved, self.in_src), s.enters));
            self.filtered = all.get(i + 1).is_some_and(shows_no_secret);
            if let Some(k) = self.simple(s) { return Some(k); }
            self.background |= s.background;
            for _ in 0..s.leaves { if let Some(o) = outside.pop() { (self.moved, self.in_src) = o; } }
        }
        None
    }

    /// A command inside another one's argument. What the outer shell still fills in is not known.
    fn inside(&mut self, w: &Word, shell: Shell) -> Option<RiskKind> {
        if self.depth >= MAX_DEPTH { return Some(Unclear); }
        self.depth += 1;
        let k = self.check(&w.text, shell);
        self.depth -= 1;
        k.or(when(w.dynamic, Unclear))
    }

    fn simple(&mut self, s: &Simple) -> Option<RiskKind> {
        for w in &s.writes {
            if matches!(w.text.to_lowercase().as_str(), "/dev/null" | "nul" | "$null") { continue; }
            if let Some(k) = changed(&w.text).or(when(system_place(&w.text), System)) { return Some(k); }
            // "curl … > x.sh" (its own command is looked at below, a later one asks)
            self.fetched_later(s, w);
        }
        if s.reads.iter().any(|w| secret(&w.text)) { return Some(Credentials); }
        match s.shell {
            Shell::Posix => self.posix(s),
            // "$env:X_TOKEN" alone is no command, and prints it
            Shell::PowerShell if s.words.iter().any(|w| w.dynamic && secret_variable(&w.text)) => Some(Credentials),
            Shell::PowerShell => { let w = power_command(&s.words, s.called, MAX_DEPTH); if w.is_empty() { None } else { self.call(&w, s) } }
            Shell::Cmd => self.cmd(s),
        }
    }

    fn fetched_later(&mut self, s: &Simple, to: &Word) {
        let from_net = s.words.first().is_some_and(|w| matches!(program_name(&w.text).as_str(), "curl" | "wget" | "iwr" | "irm" | "invoke-webrequest" | "invoke-restmethod"));
        if from_net { self.fetched.push(file_name(&to.text)); }
    }

    fn posix(&mut self, s: &Simple) -> Option<RiskKind> {
        let mut w = &s.words[..];
        while let Some(f) = w.first() {
            if is_posix_keyword(f) { w = &w[1..]; continue; }
            if f.quoted { break; }
            match f.text.as_str() {
                "function" => w = &w[w.len().min(2)..],
                "for" | "select" | "case" => return when(w.iter().any(|x| secret_variable(&x.text)), Credentials),
                _ => break,
            }
        }
        while let Some(f) = w.first().filter(|f| is_assignment(f)) {
            if secret_name(f.text.split('=').next().unwrap_or("")) || secret_variable(&f.text) { return Some(Credentials); }
            w = &w[1..];
        }
        if w.is_empty() { None } else { self.call(w, s) }
    }

    fn cmd(&mut self, s: &Simple) -> Option<RiskKind> {
        let mut w = &s.words[..];
        loop {
            let first = w.first()?.text.trim_start_matches('@').to_lowercase();
            match first.as_str() {
                "" | "do" | "else" | "call" => w = &w[1..],
                // the condition has no end that could be told from the command
                "if" => return (1..w.len()).find_map(|i| self.call(&w[i..], s).filter(|k| *k != Unclear)).or(when(w.len() > 1 && w[w.len() - 1].dynamic && w.len() < 4, Unclear)),
                "for" | "rem" => return None,
                f if f.starts_with(':') => return None,
                _ => break,
            }
        }
        // "rd/s/q build"
        let mut w = w.to_vec();
        let t = w[0].text.clone();
        if let Some(i) = t.find('/') && matches!(t[..i].to_lowercase().as_str(), "del" | "erase" | "rd" | "rmdir" | "format") {
            w[0].text.truncate(i);
            for (n, f) in t[i + 1..].split('/').enumerate() { w.insert(n + 1, Word::plain(&format!("/{}", f))); }
        }
        self.call(&w, s)
    }

    fn call(&mut self, words: &[Word], s: &Simple) -> Option<RiskKind> {
        // a program that runs a program that runs a program …
        if self.left == 0 || self.calls >= MAX_DEPTH || !self.can_afford(words.iter().map(|w| w.text.len() + 1).sum()) { return Some(Unclear); }
        self.calls += 1;
        let k = self.named(words, s);
        self.calls -= 1;
        k
    }

    fn named(&mut self, words: &[Word], s: &Simple) -> Option<RiskKind> {
        let (p, args) = (&words[0], &words[1..]);
        let file = file_name(&p.text);
        // "$HOME/.cargo/bin/cargo": only its folder is not known
        let named = !p.hidden && !file.is_empty() && !file.contains(['$', '%', '!']);
        if (p.dynamic && !named) || p.text.is_empty() || (p.glob && !matches!(p.text.as_str(), "[" | "?")) { return Some(Unclear); }
        if self.fetched.contains(&file) { return Some(Download); }
        if file.starts_with("activate") { self.venv = true; }
        let name = program_name(&p.text);
        self.program(&name, p, args, s).or_else(|| words_of(&name, args))
    }

    /// A program that runs the one after its own options.
    fn wrapped(&mut self, name: &str, args: &[Word], s: &Simple) -> Option<RiskKind> { self.wrapped_with(name, args, None, s) }

    /// Like `wrapped`, appending `extra` as an argument to the inner call without ever executing `extra` as a program.
    fn wrapped_with(&mut self, name: &str, args: &[Word], extra: Option<Word>, s: &Simple) -> Option<RiskKind> {
        let (mut i, mut after_option) = (0, false);
        while let Some(a) = args.get(i) {
            i += 1;
            if valued(name).contains(&a.text.as_str()) { i += 1; continue; }
            if is_option(a) { after_option = true; continue; }
            if is_assignment(a) || a.text.starts_with(|c: char| c.is_ascii_digit()) || (s.shell == Shell::Cmd && (a.text.starts_with('/') || (i == 1 && a.quoted))) { continue; }
            let k = match &extra {
                Some(x) => {
                    let mut run = args[i - 1..].to_vec();
                    run.push(x.clone());
                    self.call(&run, s)
                }
                None => self.call(&args[i - 1..], s),
            };
            // what follows an unknown option may be its value, and the program the one after it
            if !after_option || k.is_some() { return k; }
            after_option = false;
        }
        None
    }

    /// npx, uvx and the like run what the project has, and fetch what it has not. npm asks first only on a terminal.
    fn fetching(&mut self, name: &str, args: &[Word], s: &Simple) -> Option<RiskKind> {
        let at = next_operand("npx", args, 0).unwrap_or(args.len());
        let (options, run) = args.split_at(at);
        if let Some(i) = options.iter().position(|a| matches!(a.text.as_str(), "-c" | "--call")) { return options.get(i + 1).map_or(Some(Unclear), |w| self.inside(w, Shell::Posix)); }
        let tool = run.first()?;
        if let Some(k) = self.call(run, s) { return Some(k); }
        if any(options, &["--no-install", "--no", "--offline"]) { return None; }
        let elsewhere = options.iter().any(|a| ["--package", "--from", "--spec"].iter().any(|o| a.text.starts_with(o)) || (a.text == "-p" && name != "uvx"));
        let bare = tool.text.rfind('@').filter(|i| *i > 0).map_or(&tool.text[..], |i| &tool.text[..i]);
        when(elsewhere || !TOOLS.contains(&bare), Download)
    }

    fn deletes(&self, what: &[Word]) -> Option<RiskKind> {
        let here = !self.moved && !self.in_src;
        when(what.is_empty() || !what.iter().all(|w| temporary(w) || here && build_output(w)), Delete)
    }

    /// Where a full path leads below the workspace folder, or None: elsewhere, or nobody knows.
    fn below_root(&self, w: &Word) -> Option<String> {
        let (mut p, root) = (slashed(&w.text), slashed(self.root));
        let root = root.trim_end_matches('/');
        if root.is_empty() || w.dynamic || w.glob || p.contains("..") { return None; }
        // D:\App is /d/App in Git Bash
        if let Some((drive, _)) = root.split_once(':') && let Some(rest) = p.strip_prefix(&format!("/{}/", drive)) { p = format!("{}:/{}", drive, rest); }
        p.strip_prefix(root).filter(|rest| rest.is_empty() || rest.starts_with('/')).map(String::from)
    }

    fn go_to(&mut self, to: Option<&Word>) {
        let Some(w) = to else { self.moved = true; return };
        if let Some(rest) = self.below_root(w) { (self.moved, self.in_src) = (false, through_src(&rest)); }
        else if plain(w) { self.in_src |= through_src(&slashed(&w.text)); }
        else { self.moved = true; }
    }

    /// Somewhere outside of the workspace folder, or nobody knows.
    fn outside(&self, w: &Word) -> bool { self.moved || !plain(w) && !temporary(w) && self.below_root(w).is_none() }

    fn program(&mut self, name: &str, p: &Word, args: &[Word], s: &Simple) -> Option<RiskKind> {
        let power = s.shell == Shell::PowerShell;
        let words = operands_of(name, args);
        let (first, second) = (lower(&words, 0), lower(&words, 1));
        let sub = first.as_str();
        // behind the subcommand
        let rest = || next_operand(name, args, 0).map_or(&[][..], |i| behind(args, i));
        if let Some(k) = self.power_cmdlet(name, args) { return Some(k); }
        match name {
            "cd" | "pushd" | "chdir" | "set-location" | "sl" | "push-location" => {
                self.go_to(args.iter().find(|a| !is_option(a) && !is(a, "/d")));
                None
            }
            "popd" | "pop-location" => None,
            "source" | "." => {
                let f = args.first()?;
                if file_name(&f.text).starts_with("activate") { self.venv = true; }
                when(f.text.is_empty(), Unclear).or(when(self.fetched.contains(&file_name(&f.text)), Download))
            }

            // programs that run another
            "sudo" | "su" | "doas" | "runas" | "gsudo" | "pkexec" | "psexec" => Some(Elevation),
            "env" if args.iter().all(|a| is_option(a) || is_assignment(a)) => when(!self.filtered, Credentials),
            "env" if exact(args, &["-S", "--split-string"]) => Some(Unclear),
            "printenv" => when((args.is_empty() && !self.filtered) || args.iter().any(|a| secret_name(&a.text)), Credentials),
            // they list what is set
            "export" | "declare" | "set" if args.is_empty() || (name != "set" && args.iter().all(is_option)) => when(!self.filtered, Credentials),
            "set" if s.shell == Shell::Cmd => when(words.len() == 1 && !words[0].text.contains('=') && secret_name(&words[0].text), Credentials),
            "command" if letters(args, "vV") => None,
            "env" | "nohup" | "nice" | "timeout" | "gtimeout" | "stdbuf" | "command" | "builtin" | "exec" | "winpty" | "setsid" | "ionice" | "caffeinate" | "watch" | "time" | "busybox" => self.wrapped(name, args, s),
            "xargs" | "parallel" => self.wrapped_with(name, args, Some(Word::unknown()), s),
            "uv" | "poetry" | "pipenv" | "pdm" | "hatch" | "conda" | "mamba" if sub == "run" => self.wrapped(name, rest(), s),
            "bundle" | "pnpm" | "yarn" if sub == "exec" => self.wrapped(name, rest(), s),
            "npx" | "bunx" | "uvx" => self.fetching(name, args, s),
            "pipx" if sub == "run" => self.fetching(name, rest(), s),
            "find" | "fd" => self.find(args, s),
            "start" if s.shell == Shell::Cmd => when(any(args, &["runas"]), Elevation).or_else(|| self.wrapped(name, args, s)),
            "start" | "start-process" | "saps" => self.start(args, s),
            "wsl" => {
                let at = args.iter().position(|a| is(a, "-e") || is(a, "--exec") || a.text == "--").map_or(0, |i| i + 1);
                if any(args, &["--shutdown", "-t", "--terminate"]) { return Some(Process); }
                if any(args, &["--unregister", "--install", "--uninstall", "--update", "--import"]) { return Some(Install); }
                if at == 0 && args.iter().all(is_option) { return None; }
                self.wrapped(name, &args[at..], &Simple { shell: Shell::Posix, ..s.clone() })
            }
            "ssh" | "scp" | "sftp" | "ftp" | "nc" | "ncat" | "netcat" | "telnet" | "rclone" | "croc" | "ngrok" | "cloudflared" | "sendmail" | "mail" => Some(Publish),
            "bash" | "sh" | "zsh" | "dash" | "ksh" | "fish" => self.shell(args, s),
            "cmd" => {
                let i = args.iter().position(|a| { let t = a.text.to_lowercase(); let t = t.trim_start_matches('/'); a.text.starts_with('/') && (t.starts_with('c') || t.starts_with('k')) });
                match i {
                    Some(i) => self.inside(&joined(&args[i + 1..]), Shell::Cmd),
                    None => when(s.piped || s.input.is_some(), Unclear),
                }
            }
            "powershell" | "pwsh" => self.powershell(args, s),
            "eval" => self.inside(&joined(args), Shell::Posix),
            "trap" => args.first().and_then(|w| self.inside(w, Shell::Posix)),
            "alias" | "set-alias" | "sal" | "doskey" => when(!args.is_empty(), Unclear),
            "iex" | "invoke-expression" => if args.is_empty() { Some(Download) } else { self.inside(&joined(args), Shell::PowerShell) },
            "osascript" | "mshta" | "rundll32" | "regsvr32" | "installutil" | "wscript" | "cscript" => Some(Unclear),
            "certutil" | "bitsadmin" => Some(Download),
            "manage.py" => when(sub == "flush", Delete),
            _ if is_language(name) => self.language(name, p, args, s),

            // deleting
            "rm" | "remove-item" | "ri" | "del" | "erase" | "rd" | "rmdir" | "unlink" => self.remove(name, args, s, power),
            "rimraf" => self.deletes(&operands(args).into_iter().cloned().collect::<Vec<_>>()),
            "dropdb" => Some(Delete),
            "redis-cli" => when(any(args, &["flushall", "flushdb"]), Delete),
            "prisma" => when(sub == "migrate" && second == "reset", Delete),
            "shred" | "srm" | "diskpart" | "fdisk" | "parted" | "wipefs" | "vssadmin" | "diskutil" => Some(Delete),
            "format" => when(args.iter().any(|a| a.text.len() == 2 && a.text.ends_with(':') || a.dynamic), Delete),
            "dd" => when(args.iter().any(|a| a.text.starts_with("of=/dev") || a.dynamic), Delete),
            n if n.starts_with("mkfs") => Some(Delete),
            "robocopy" => when(any(args, &["/mir", "/purge", "/move"]), Delete),
            "rsync" => {
                if args.iter().any(|a| a.text.starts_with("--del") || a.text == "--remove-source-files") { return Some(Delete); }
                when(args.iter().any(|a| !is_option(a) && a.text.find(':').is_some_and(|i| i > 1)), Publish)
            }

            "git" => self.git(args),

            // processes, services, the computer
            // "kill $!" and "kill %1" end what this command has started itself
            "kill" if !power && self.background && !words.is_empty() && words.iter().all(|w| w.text == "$!" || w.text.starts_with('%')) => None,
            "kill" if !power => when(!exact(args, &["-0", "-l"]), Process),
            "kill-port" | "fkill" | "spps" | "spsv" | "sasv" => Some(Process),
            "fuser" => when(letters(args, "k") || any(args, &["--kill"]), Process),
            "pm2" => when(matches!(sub, "delete" | "del" | "stop" | "kill" | "restart" | "reload"), Process),
            "kill" | "pkill" | "killall" | "taskkill" | "shutdown" | "reboot" | "halt" | "poweroff" | "leash" => Some(Process),
            "leash-bridge" => when(!sub.is_empty() && !matches!(sub, "doctor" | "help"), Process),
            "systemctl" => when(!(sub.is_empty() || sub.starts_with("list-") || sub.starts_with("is-") || matches!(sub, "status" | "show" | "cat")), Process),
            "service" => when(second != "status", Process),
            "launchctl" => when(!matches!(sub, "list" | "print" | ""), Process),
            "sc" if !power || p.text.contains('.') => when(!sub.starts_with("query") && sub != "qc", Process),
            "net" => when(matches!(sub, "start" | "stop" | "user" | "localgroup" | "share" | "use" | "accounts"), Process),
            "wmic" => when(any(args, &["call", "delete", "set", "create"]), Process),
            "tmux" | "screen" => when(args.iter().any(|a| a.text.starts_with("kill-") || is(a, "quit")), Process),

            // software
            "msiexec" | "installer" | "softwareupdate" | "mas" | "xcode-select" | "dism" => Some(Install),
            "code" | "code-insiders" | "cursor" | "codium" => when(args.iter().any(|a| a.text.starts_with("--install-extension") || a.text.starts_with("--uninstall-extension")), Install),
            "winget" | "choco" | "chocolatey" | "scoop" | "brew" | "apt" | "apt-get" | "yum" | "dnf" | "apk" | "zypper" | "snap" | "flatpak" | "port" | "conda" | "mamba" | "pipx" | "rustup"
            | "sdkmanager" | "nvm" | "fnm" | "volta" | "corepack" => {
                const LOOKS: &[&str] = &[
                    "", "list", "ls", "info", "search", "show", "outdated", "deps", "leaves", "config", "doctor", "which", "status", "help", "policy", "home", "log", "desc", "env", "run", "current",
                    "use", "activate", "deactivate", "default",
                ];
                let looks = LOOKS.contains(&sub) || (matches!(sub, "toolchain" | "target" | "component") && second == "list");
                when(!looks || (sub == "config" && any(args, &["set", "--set"])), Install)
            }
            "pacman" => when(!args.first().is_some_and(|a| a.text.starts_with("-Q") || a.text.starts_with("-Ss") || a.text.starts_with("-Si")), Install),
            "dpkg" | "rpm" => when(!args.first().is_some_and(|a| matches!(a.text.get(..2), Some("-l" | "-L" | "-s" | "-S" | "-q"))), Install),
            "npm" | "pnpm" | "yarn" | "bun" => self.packages(name, args, s),
            n if n.strip_prefix("pip").is_some_and(is_version) => self.pip(p, args),
            "uv" => match sub {
                "publish" => Some(Publish),
                "tool" if second == "run" => { let run = rest(); self.fetching("uvx", next_operand(name, run, 0).map_or(&[], |i| behind(run, i)), s) }
                "tool" | "self" | "python" => when(!matches!(second.as_str(), "list" | "dir" | "find" | "version"), Install),
                "pip" => when(any(args, &["--system"]), Install),
                _ => None,
            },
            "cargo" => match if sub.starts_with('+') { second.as_str() } else { sub } {
                "publish" | "yank" | "owner" | "login" | "logout" => Some(Publish),
                "install" | "uninstall" => when(!any(args, &["--list"]), Install),
                _ => None,
            },
            "go" => when(sub == "install", Install).or(when(sub == "run" && second.contains('@'), Download)),
            "gem" => match sub { "push" | "yank" | "owner" => Some(Publish), "install" | "uninstall" | "update" => Some(Install), _ => None },
            "composer" => when(sub == "global", Install),
            "dotnet" => match sub {
                "nuget" => when(matches!(second.as_str(), "push" | "delete"), Publish),
                "tool" => when(any(args, &["-g", "--global"]), Install),
                "workload" => when(!matches!(second.as_str(), "list" | "search"), Install),
                _ => None,
            },
            "adb" => self.adb(args),
            "pm" => when(matches!(sub, "install" | "uninstall" | "clear" | "disable" | "enable" | "grant" | "revoke"), Install),
            "xcrun" => when(any(args, &["install", "uninstall"]), Install).or(when(any(args, &["altool", "notarytool"]), Publish)).or(when(any(args, &["erase", "delete"]), Delete)),
            "make" | "just" | "rake" | "task" | "ninja" => when(args.iter().any(|a| sends(&a.text)), Publish).or(when(any(args, &["install", "uninstall"]), Install)),
            "gradle" | "gradlew" => {
                let tasks = || args.iter().filter(|a| !is_option(a)).map(|a| a.text.rsplit(':').next().unwrap_or("").to_lowercase());
                when(tasks().any(|t| sends(&t) || t.starts_with("upload")), Publish).or(when(tasks().any(|t| t.starts_with("install") && t != "installdist" || t.starts_with("uninstall")), Install))
            }
            "mvn" | "mvnw" => when(args.iter().any(|a| sends(&a.text) || a.text.starts_with("release:")), Publish),

            "gh-pages" | "semantic-release" | "np" => Some(Publish),
            "lerna" | "changeset" => when(sub == "publish", Publish),
            "fastlane" => when(!matches!(sub, "" | "lanes" | "list" | "test" | "tests" | "scan"), Publish),

            // settings of the system
            "tccutil" => Some(System),
            "pmset" => when(!args.is_empty() && !exact(args, &["-g"]), System),
            "chmod" | "xattr" => {
                let (deep, what) = if name == "chmod" { (letters(args, "R") || any(args, &["--recursive"]), words.get(1..).unwrap_or_default()) } else { (letters(args, "cdw"), &words[..]) };
                when(deep && what.iter().any(|w| self.outside(w)), System)
            }
            "reg" => when(sub != "query", System),
            "regedit" | "setx" | "netsh" | "bcdedit" | "icacls" | "takeown" | "chown" | "iptables" | "ufw" | "pfctl" | "passwd" | "useradd" | "usermod" | "userdel" | "visudo" | "at" => Some(System),
            "schtasks" => when(!args.is_empty() && !any(args, &["/query", "//query"]), System),
            "crontab" => when(!exact(args, &["-l"]), System),
            "networksetup" => when(!args.first().is_some_and(|a| a.text.starts_with("-get") || a.text.starts_with("-list")), System),
            "defaults" => when(!sub.starts_with("read") && sub != "domains", System),
            "scutil" => when(any(args, &["--set"]) || args.is_empty(), System),
            "sysctl" => when(any(args, &["-w", "-p"]) || args.iter().any(|a| a.text.contains('=')), System),
            "powercfg" => when(!args.first().is_some_and(|a| { let t = a.text.trim_start_matches(['/', '-']).to_lowercase(); t.starts_with('l') || t.starts_with('q') || t.starts_with("get") || t == "a" }), System),
            "tailscale" => when(!matches!(sub, "" | "status" | "ip" | "version" | "ping" | "netcheck" | "whois"), System),

            // sending
            "gh" | "glab" => self.github(&words, args),
            "curl" | "wget" | "iwr" | "irm" | "invoke-webrequest" | "invoke-restmethod" => {
                let theirs = |a: &Word| ["uri", "outfile", "method", "body", "infile", "headers"].iter().any(|f| a.text.starts_with('-') && !a.text.starts_with("--") && param(a, f, 3));
                if name.contains('-') || matches!(name, "iwr" | "irm") || (power && !p.text.contains('.') && args.iter().any(theirs)) { self.web_request(args) }
                else if name == "wget" { self.wget(args) }
                else { self.curl(args) }
            }
            "kubectl" | "terraform" | "helm" if matches!(sub, "get" | "describe" | "logs" | "top" | "explain" | "plan" | "validate" | "fmt" | "list" | "ls" | "status" | "template") && !names_secret(args) => None,
            "aws" if (second == "ls" || second.starts_with("describe-") || second.starts_with("list-")) && !names_secret(args) => None,
            "twine" | "vercel" | "netlify" | "firebase" | "wrangler" | "heroku" | "fly" | "flyctl" | "aws" | "gcloud" | "az" | "kubectl" | "terraform" | "helm" => {
                when(!args.is_empty() && !args.iter().all(|a| any(std::slice::from_ref(a), &["--version", "version", "--help", "help"])), Publish)
            }
            "poetry" | "hatch" | "flit" | "nuget" => when(any(args, &["publish", "push", "delete"]), Publish),
            "svn" | "hg" => when(matches!(sub, "commit" | "ci" | "push"), Publish),
            "docker" | "podman" | "docker-compose" | "podman-compose" => {
                let grouped = matches!(sub, "compose" | "container" | "image" | "volume" | "system" | "builder" | "network" | "context");
                match if grouped { second.as_str() } else { sub } {
                    "push" | "login" | "logout" => Some(Publish),
                    "rm" | "rmi" | "prune" | "remove" => Some(Delete),
                    "down" => when(any(args, &["-v", "--volumes", "--rmi"]), Delete),
                    "stop" | "kill" | "restart" => Some(Process),
                    "exec" => {
                        let run = args.iter().position(|a| a.text == "exec").map_or(&[][..], |i| behind(args, i));
                        // behind the name of the container
                        next_operand("docker exec", run, 0).and_then(|i| self.wrapped(name, behind(run, i), s))
                    }
                    _ => None,
                }
            }

            // keys
            "security" if sub == "find-identity" => None,
            "ssh-keygen" if letters(args, "l") => None,
            "security" | "cmdkey" | "ssh-add" | "ssh-keygen" | "vault" | "op" | "pass" | "secret-tool" => Some(Credentials),
            "gpg" => when(args.iter().any(|a| a.text.contains("secret") || a.text.starts_with("--delete") || a.text.starts_with("--import")), Credentials),
            "open" | "invoke-item" | "ii" => when(args.iter().any(|a| a.text.to_lowercase().contains("leash")), Process).or(when(args.iter().any(|a| installer_file(&a.text)), Install)),
            _ => when(installer_file(&p.text), Install).or(when(p.text.contains(['/', '\\', '.']) && sending_script(&p.text), Publish)),
        }
    }

    fn power_cmdlet(&self, name: &str, args: &[Word]) -> Option<RiskKind> {
        if any(args, &["runas"]) && name != "runas" && !matches!(name, "echo" | "grep" | "rg" | "git") { return Some(Elevation); }
        let (verb, noun) = name.split_once('-')?;
        match name {
            "stop-process" | "stop-computer" | "restart-computer" => return Some(Process),
            "format-volume" | "clear-disk" | "initialize-disk" | "remove-partition" | "new-partition" | "clear-recyclebin" => return Some(Delete),
            "set-executionpolicy" | "set-acl" => return Some(System),
            "send-mailmessage" | "enter-pssession" | "new-pssession" => return Some(Publish),
            "invoke-command" => return when(args.iter().any(|a| param(a, "computername", 2) || param(a, "session", 2) || param(a, "hostname", 2)), Publish).or(when(args.iter().any(|a| a.dynamic && !a.block), Unclear)),
            "invoke-wmimethod" | "invoke-cimmethod" | "remove-wmiobject" | "remove-ciminstance" | "add-type" => return Some(Unclear),
            "get-credential" | "get-secret" => return Some(Credentials),
            "start-bitstransfer" => return Some(Download),
            _ => {}
        }
        if matches!(verb, "get" | "test" | "find" | "import" | "measure" | "select" | "where") { return None; }
        if noun == "service" { return Some(Process); }
        // it only leaves the session
        if name == "remove-module" { return None; }
        if matches!(noun, "module" | "package" | "packageprovider" | "script" | "psresource") || noun.starts_with("appx") || noun.starts_with("windows") { return when(matches!(verb, "install" | "uninstall" | "update" | "add" | "remove" | "enable" | "disable"), Install); }
        when(["netfirewall", "netip", "dnsclient", "scheduledtask", "localuser", "localgroup", "mppreference", "bitlocker", "netadapter", "netroute", "smbshare", "timezone"].iter().any(|n| noun.starts_with(n)), System)
    }

    fn remove(&self, name: &str, args: &[Word], s: &Simple, power: bool) -> Option<RiskKind> {
        // the options of cmd; Git Bash needs them doubled
        let slash = |a: &Word| a.text.len() > 1 && a.text.starts_with('/') && a.text.split('/').all(|c| c.len() < 2) && (s.shell == Shell::Cmd || matches!(name, "del" | "erase" | "rd"));
        let (mut what, mut deep, mut skip) = (Vec::new(), false, false);
        for a in args {
            if std::mem::take(&mut skip) { continue; }
            if slash(a) { deep |= a.text.contains(['s', 'S']); continue; }
            if is_option(a) {
                if power && s.words.first().is_none_or(|w| !w.text.contains(".exe")) {
                    deep |= param(a, "recurse", 1);
                    // "-ErrorAction SilentlyContinue"
                    skip = param(a, "erroraction", 6) || is(a, "-ea") || param(a, "warningaction", 5);
                } else {
                    deep |= a.text == "--recursive" || a.text == "--dir" || (!a.text.starts_with("--") && a.text.contains(['r', 'R']));
                }
                continue;
            }
            for t in a.text.split(|c: char| power && c == ',').filter(|t| !t.is_empty()) { what.push(a.part(t)); }
            if a.text.is_empty() { what.push(a.clone()); }
        }
        let loose = what.iter().any(|w| w.glob || w.dynamic);
        if deep || loose || (power && s.piped) { self.deletes(&what) } else { None }
    }

    fn find(&mut self, args: &[Word], s: &Simple) -> Option<RiskKind> {
        let found = found_by(args);
        if exact(args, &["-delete"]) { return self.deletes(&found); }
        for (i, a) in args.iter().enumerate() {
            if !matches!(a.text.as_str(), "-exec" | "-execdir" | "-ok" | "-okdir" | "-x" | "-X" | "--exec" | "--exec-batch") { continue; }
            let given = args[i + 1..].iter().take_while(|w| w.text != ";" && w.text != "+");
            let mut run: Vec<Word> = given.clone().filter(|w| w.text != "{}").map(|w| if w.text.contains("{}") { Word::unknown() } else { w.clone() }).collect();
            if run.is_empty() { return Some(Unclear); }
            run.extend(found.iter().cloned());
            if let Some(k) = self.call(&run, s) { return Some(k); }
        }
        None
    }

    fn start(&mut self, args: &[Word], s: &Simple) -> Option<RiskKind> {
        let at = args.iter().position(|a| param(a, "filepath", 1)).map(|i| i + 1).or_else(|| args.iter().position(|a| !is_option(a)))?;
        let p = args.get(at)?;
        // its arguments are a list of their own: not read here
        if matches!(program_name(&p.text).as_str(), "powershell" | "pwsh" | "cmd" | "bash" | "sh" | "wsl") && args.len() > at + 1 { return Some(Unclear); }
        self.call(std::slice::from_ref(p), s).or_else(|| {
            let rest: Vec<Word> = args.iter().enumerate().filter(|(i, a)| *i > at && !is_option(a)).map(|(_, a)| a.clone()).collect();
            let run: Vec<Word> = std::iter::once(p.clone()).chain(rest.iter().flat_map(|a| a.text.split([',', ' ']).filter(|t| !t.is_empty()).map(move |t| a.part(t.trim_matches(['"', '\'']))))).collect();
            self.call(&run, s)
        })
    }

    fn script(&self, file: &str) -> Option<RiskKind> { when(self.fetched.contains(&file_name(file)), Download).or(when(sending_script(file), Publish)) }

    fn shell(&mut self, args: &[Word], s: &Simple) -> Option<RiskKind> {
        let mut i = 0;
        while let Some(a) = args.get(i) {
            i += 1;
            if a.text == "-s" || a.text == "-" { break; }
            if a.text.starts_with(['-', '+']) {
                if !a.text.starts_with("--") && a.text.contains('c') {
                    return args[i..].iter().find(|w| !is_option(w)).map_or(Some(Unclear), |w| self.inside(w, Shell::Posix));
                }
                if matches!(a.text.as_str(), "-o" | "-O" | "+o" | "+O" | "--rcfile" | "--init-file") { i += 1; }
                continue;
            }
            // the output of another command as the script: bash <(curl …)
            return if a.dynamic && a.text.is_empty() { Some(Download) } else { self.script(&a.text) };
        }
        if let Some(w) = &s.input { return self.inside(w, Shell::Posix); }
        if let Some(w) = s.reads.first() { return when(self.fetched.contains(&file_name(&w.text)), Download); }
        when(s.piped || args.iter().any(|a| a.text == "-s"), Download)
    }

    fn powershell(&mut self, args: &[Word], s: &Simple) -> Option<RiskKind> {
        let mut i = 0;
        while let Some(a) = args.get(i) {
            i += 1;
            if a.text == "-" { return Some(Download); }
            if a.text.starts_with(['-', '/']) {
                if param(a, "file", 1) { return args.get(i).and_then(|f| when(f.text == "-", Download).or(self.script(&f.text))); }
                if param(a, "command", 1) { return self.inside(&joined(&args[i..]), Shell::PowerShell); }
                if is(a, "-ec") || (param(a, "encodedcommand", 1) && !is(a, "-ex")) || param(a, "encodedarguments", 8) { return Some(Unclear); }
                let takes = is(a, "-ep") || is(a, "-ex") || param(a, "executionpolicy", 3) || param(a, "windowstyle", 1) || param(a, "version", 1) || param(a, "inputformat", 1)
                    || param(a, "outputformat", 1) || param(a, "configurationname", 6) || param(a, "psconsolefile", 1) || param(a, "workingdirectory", 2) || param(a, "settingsfile", 2);
                if takes { i += 1; }
                continue;
            }
            return self.inside(&joined(&args[i - 1..]), Shell::PowerShell);
        }
        if let Some(w) = &s.input { return self.inside(w, Shell::PowerShell); }
        when(s.piped, Download)
    }

    fn language(&mut self, name: &str, p: &Word, args: &[Word], s: &Simple) -> Option<RiskKind> {
        let mut i = 0;
        while let Some(a) = args.get(i) {
            i += 1;
            let t = a.text.as_str();
            if t == "-m" && name.starts_with("py") {
                let rest = &args[(i + 1).min(args.len())..];
                return match args.get(i).map(|w| w.text.to_lowercase()).unwrap_or_default().as_str() {
                    "pip" => self.pip(p, rest),
                    "twine" => Some(Publish),
                    "" => Some(Unclear),
                    _ => None,
                };
            }
            let code = matches!(t, "-c" | "-e" | "-E" | "-p" | "-pe" | "-ne" | "-le" | "-lne" | "-r" | "--eval" | "--print" | "eval" | "-pi" | "-pie") && !(name == "node" && t == "-r") && !(name.starts_with("py") && t != "-c");
            if code || t.starts_with("--eval=") {
                return code_risk(&joined(&args[(i - usize::from(t.starts_with("--eval="))).min(args.len())..]));
            }
            if matches!(t, "-r" | "--require" | "--import" | "--env-file" | "-W" | "-X" | "-I") { i += 1; continue; }
            if t == "-" { break; }
            if is_option(a) { continue; }
            let next = operands(&args[i..]).first().map(|w| w.text.to_lowercase()).unwrap_or_default();
            if name == "deno" { return match t { "run" if ["http:", "https:", "npm:", "jsr:"].iter().any(|u| next.starts_with(u)) => Some(Download), "publish" => Some(Publish), "install" | "uninstall" | "upgrade" => Some(Install), _ => None }; }
            if file_name(t) == "manage.py" && next == "flush" { return Some(Delete); }
            return if a.dynamic && t.is_empty() { Some(Download) } else { self.script(t) };
        }
        if let Some(w) = &s.input { return code_risk(w); }
        when(s.piped, Download)
    }

    fn pip(&self, p: &Word, args: &[Word]) -> Option<RiskKind> {
        let own = self.venv || slashed(&p.text).split('/').any(|c| matches!(c, "venv" | ".venv")) || any(args, &["-t", "--target"]);
        match lower(&operands(args), 0).as_str() {
            "install" | "uninstall" => when(!own, Install),
            "config" => when(any(args, &["set", "unset", "edit"]), System),
            _ => None,
        }
    }

    fn packages(&mut self, name: &str, args: &[Word], s: &Simple) -> Option<RiskKind> {
        let global = any(args, &["-g", "--global", "--location=global"]);
        let words = operands_of(name, args);
        let (sub, next) = (lower(&words, 0), lower(&words, 1));
        let rest = |n: usize| (0..n).fold(args, |left, _| next_operand(name, left, 0).map_or(&[], |i| behind(left, i)));
        match sub.as_str() {
            "workspace" if name == "yarn" => self.packages(name, rest(2), s),
            "publish" | "unpublish" | "deprecate" | "dist-tag" | "access" | "owner" | "team" | "hook" => Some(Publish),
            "login" | "adduser" | "logout" | "token" => Some(Credentials),
            "config" | "c" => when(any(args, &["set", "delete", "edit", "unset"]), System),
            "set" => Some(System),
            "dlx" | "exec" | "x" => self.fetching("npx", rest(1), s),
            "create" => Some(Download),
            "init" => when(!next.is_empty(), Download),
            "global" => Some(Install),
            "link" | "ln" | "unlink" => when(name == "npm" || global, Install),
            "install" | "i" | "add" | "uninstall" | "remove" | "rm" | "un" | "update" | "up" | "upgrade" => {
                // "--prefix ~/x" puts it somewhere else than into the project
                let elsewhere = args.iter().enumerate().any(|(i, a)| ["--prefix", "-C", "--dir", "--cwd"].iter().any(|o| a.text.strip_prefix(o).is_some_and(|v| v.is_empty() || v.starts_with('='))) && self.outside(&value(args, i)));
                when(global || elsewhere || (name == "bun" && sub == "upgrade"), Install)
            }
            "self-update" => Some(Install),
            "run" | "run-script" => when(sends(&next) || words.get(1).is_some_and(|w| w.dynamic), Publish),
            // yarn and pnpm run a script by its bare name
            s => when(sends(s), Publish),
        }
    }

    fn adb(&mut self, args: &[Word]) -> Option<RiskKind> {
        let mut i = 0;
        while args.get(i).is_some_and(is_option) { i += if matches!(args[i].text.as_str(), "-s" | "-t" | "-H" | "-P") { 2 } else { 1 }; }
        match args.get(i)?.text.as_str() {
            "shell" => { let rest = &args[i + 1..]; if rest.is_empty() { None } else { let was = std::mem::replace(&mut self.moved, true); let k = self.inside(&joined(rest), Shell::Posix); self.moved = was; k } }
            "install" | "install-multiple" | "uninstall" => Some(Install),
            "reboot" | "kill-server" | "emu" => Some(Process),
            "root" | "remount" | "disable-verity" => Some(Elevation),
            _ => None,
        }
    }

    fn git(&mut self, args: &[Word]) -> Option<RiskKind> {
        let mut i = 0;
        while let Some(a) = args.get(i).filter(|a| is_option(a)) {
            if matches!(a.text.as_str(), "-c" | "--config-env") {
                let v = args.get(i + 1)?.text.to_lowercase();
                if v.starts_with("alias.") || v.contains("command") || v.contains("hookspath") || v.contains("helper") || v.contains('!') { return Some(Settings); }
            }
            i += if valued("git").contains(&a.text.as_str()) { 2 } else { 1 };
        }
        let sub = args.get(i)?;
        if sub.dynamic { return Some(Unclear); }
        let rest = &args[i + 1..];
        let whole_tree = |w: &Word| w.glob || w.dynamic || matches!(w.text.as_str(), "." | "./" | ":/" | ":" | "*" | ".." | "/");
        // a file without an ending asks as well
        let folder = |w: &Word| whole_tree(w) || !file_name(&w.text).trim_start_matches('.').contains('.');
        let forced = rest.iter().any(|a| a.text.starts_with("--force"));
        let risky = match sub.text.as_str() {
            "push" | "gc" | "prune" | "filter-branch" | "filter-repo" | "replace" | "send-email" | "fast-import" => true,
            "reset" => exact(rest, &["--hard", "--merge", "--keep"]) || rest.iter().any(|a| a.dynamic && !a.quoted),
            "clean" => !(exact(rest, &["--dry-run"]) || letters(rest, "n")),
            "branch" => letters(rest, "DfMC"),
            "checkout" => {
                let at = rest.iter().position(|a| a.text == "--");
                let (before, paths) = (&rest[..at.unwrap_or(rest.len())], at.map_or(&[][..], |i| behind(rest, i)));
                let names = operands(before);
                // "git checkout HEAD~3 src"; a new branch has two names too
                let restores = at.is_none() && names.len() > 1 && !letters(before, "bt") && !exact(before, &["--orphan", "--track"]);
                let branch = |w: &Word| names.len() == 1 && w.quoted && w.dynamic && !w.glob;
                letters(before, "fB") || paths.iter().any(folder) || names.iter().any(|w| whole_tree(w) && !branch(w)) || (restores && names.last().is_some_and(|w| folder(w)))
            }
            "switch" => letters(rest, "fC") || exact(rest, &["--discard-changes", "--force-create"]),
            "restore" => (!exact(rest, &["--staged", "-S"]) || exact(rest, &["--worktree", "-W"])) && operands_of("git restore", rest).into_iter().any(folder),
            "subtree" => exact(rest, &["push"]),
            "stash" => exact(rest, &["drop", "clear"]),
            "worktree" => exact(rest, &["prune", "-f"]),
            "reflog" => exact(rest, &["expire", "delete"]),
            "update-ref" => exact(rest, &["-d", "--stdin"]),
            "rebase" => !exact(rest, &["--abort", "--continue", "--skip", "--quit", "--show-current-patch"]),
            "commit" => exact(rest, &["--amend"]),
            "tag" => letters(rest, "df") || exact(rest, &["--delete"]),
            "fetch" => letters(rest, "f"),
            "pull" => letters(rest, "f"),
            "rm" => !exact(rest, &["--cached"]) && (letters(rest, "rf") || rest.iter().any(|w| w.glob || w.dynamic)),
            "lfs" => exact(rest, &["push", "prune", "migrate"]),
            "submodule" => {
                if let Some(n) = rest.iter().position(|a| a.text == "foreach") { return self.inside(&joined(operands(&rest[n + 1..]).into_iter().cloned().collect::<Vec<_>>().as_slice()), Shell::Posix); }
                exact(rest, &["deinit"])
            }
            "bisect" => { if let Some(n) = rest.iter().position(|a| a.text == "run") { return self.inside(&joined(&rest[n + 1..]), Shell::Posix); } false }
            "remote" => exact(rest, &["prune"]),
            "credential" | "credential-store" | "credential-manager" => return Some(Credentials),
            "config" => {
                let reads = exact(rest, &["--get", "--get-all", "--get-regexp", "--list", "-l", "get", "list"]) || operands(rest).len() < 2 && !rest.iter().any(|a| a.text.starts_with("--unset"));
                if reads { return None; }
                if exact(rest, &["--global", "--system"]) { return Some(System); }
                let key = rest.iter().find(|a| a.text.contains('.')).map(|a| a.text.to_lowercase()).unwrap_or_default();
                return when(key.starts_with("alias.") || key.starts_with("credential") || key.starts_with("filter.") || ["hookspath", "command", "editor", "pager", "fsmonitor", "helper"].iter().any(|k| key.ends_with(k)), Settings);
            }
            _ => false,
        };
        when(risky || forced, Git)
    }

    fn github(&self, words: &[&Word], args: &[Word]) -> Option<RiskKind> {
        if args.is_empty() || any(args, &["--help", "--version"]) { return None; }
        let (group, verb) = (lower(words, 0), lower(words, 1));
        match group.as_str() {
            "api" => {
                let method = args.iter().position(|a| matches!(a.text.as_str(), "-X" | "--method") || a.text.starts_with("--method=") || (a.text.starts_with("-X") && a.text.len() > 2)).map(|i| match args[i].text.strip_prefix("-X") {
                    Some(m) if !m.is_empty() => m.to_string(),
                    _ => value(args, i).text,
                });
                let body = args.iter().any(|a| matches!(a.text.as_str(), "-f" | "-F" | "--field" | "--raw-field" | "--input") || ["--field=", "--raw-field=", "--input="].iter().any(|p| a.text.starts_with(p)));
                let asks_only = |a: &Word| !a.dynamic && !a.text.starts_with("query=@") && !a.text.to_lowercase().contains("mutation");
                if verb == "graphql" && method.is_none() && !args.iter().any(|a| a.text.starts_with("--input")) { return when(!args.iter().filter(|a| a.text.starts_with("query=")).all(asks_only), Publish); }
                when(match method { Some(m) => !m.eq_ignore_ascii_case("get"), None => body }, Publish)
            }
            "auth" => when(verb != "status", Credentials),
            "search" | "status" | "help" | "version" | "completion" | "browse" | "" => None,
            "extension" => when(verb != "list", Install),
            "config" => when(!matches!(verb.as_str(), "get" | "list"), System),
            _ => when(!matches!(verb.as_str(), "" | "list" | "ls" | "view" | "status" | "diff" | "checks" | "watch" | "download" | "clone" | "checkout"), Publish),
        }
    }

    fn save(&mut self, name: &str) { self.fetched.push(file_name(name.split(['?', '#']).next().unwrap_or(""))); }

    fn curl(&mut self, args: &[Word]) -> Option<RiskKind> {
        let (mut i, mut by_url, mut urls) = (0, false, Vec::new());
        let away = !only_local(args);
        while let Some(a) = args.get(i) {
            i += 1;
            let next = args.get(i).map_or("", |w| &w.text);
            if let Some(long) = a.text.strip_prefix("--") {
                let (n, v) = match long.split_once('=') { Some(nv) => nv, None => (long, next) };
                match n {
                    _ if !away && !matches!(n, "config" | "output") && !n.starts_with("remote-") => {}
                    n if n.starts_with("data") || n.starts_with("form") || matches!(n, "json" | "upload-file" | "url-query") => return Some(Publish),
                    n if n.starts_with("netrc") || matches!(n, "user" | "oauth2-bearer" | "cookie" | "cert" | "key" | "proxy-user" | "aws-sigv4") => return Some(Credentials),
                    "config" => return Some(Unclear),
                    "request" if !reads_only(v) => return Some(Publish),
                    "header" if is_key_header(v) => return Some(Credentials),
                    "output" => self.save(v),
                    "remote-name" | "remote-name-all" | "remote-header-name" => by_url = true,
                    _ => {}
                }
            } else if is_option(a) {
                for (n, c) in a.text.char_indices().skip(1) {
                    let rest = &a.text[n + c.len_utf8()..];
                    let v = if rest.is_empty() { next } else { rest };
                    match c {
                        'd' | 'F' | 'T' => if away { return Some(Publish); },
                        'n' if !away => continue,
                        'u' | 'n' | 'b' | 'E' => if away { return Some(Credentials); },
                        'K' => return Some(Unclear),
                        'X' => if away && !reads_only(v) { return Some(Publish); },
                        'H' => if away && is_key_header(v) { return Some(Credentials); },
                        'o' => self.save(v),
                        'O' | 'J' => { by_url = true; continue; }
                        'A' | 'e' | 'C' | 'm' | 'r' | 'w' | 'x' | 'y' | 'Y' | 'z' | 'c' | 'Q' | 't' | 'D' | 'P' | 'U' => {}
                        _ => continue,
                    }
                    if rest.is_empty() { i += 1; }
                    break;
                }
            } else { urls.push(a.text.clone()); }
        }
        if by_url { for u in urls { self.save(&u); } }
        None
    }

    fn wget(&mut self, args: &[Word]) -> Option<RiskKind> {
        let (mut named, mut i) = (false, 0);
        let away = !only_local(args);
        while let Some(a) = args.get(i) {
            i += 1;
            let t = a.text.as_str();
            if away && (t.starts_with("--post") || t.starts_with("--body") || (t.starts_with("--method") && !reads_only(&value(args, i - 1).text))) { return Some(Publish); }
            if away && t.starts_with("--user") && !t.starts_with("--user-agent") || away && t.starts_with("--password") || (away && t.starts_with("--header") && is_key_header(&value(args, i - 1).text)) { return Some(Credentials); }
            let short = is_option(a) && !t.starts_with("--") && t.contains('O');
            if short || t.starts_with("--output-document") {
                named = true;
                let glued = short.then(|| t.split_once('O').map(|(_, v)| v)).flatten().unwrap_or("").to_string();
                let v = if glued.is_empty() { value(args, i - 1).text } else { glued };
                self.save(&v);
            }
        }
        if !named { for u in operands(args) { self.save(&u.text); } }
        None
    }

    fn web_request(&mut self, args: &[Word]) -> Option<RiskKind> {
        let away = !only_local(args);
        for (i, a) in args.iter().enumerate().filter(|(_, a)| is_option(a)) {
            if param(a, "outfile", 1) { self.save(&value(args, i).text); }
            if !away { continue; }
            if param(a, "body", 1) || param(a, "infile", 3) || param(a, "form", 2) { return Some(Publish); }
            if param(a, "method", 1) && !reads_only(&value(args, i).text) { return Some(Publish); }
            if param(a, "custommethod", 2) { return Some(Publish); }
            // a table that is written out shows what it sends
            if param(a, "headers", 1) { let t = value(args, i).text; if t.starts_with("@{") && !t.contains('$') && !is_key_header(&t) { continue; } }
            if param(a, "headers", 1) || param(a, "credential", 2) || param(a, "token", 2) || param(a, "authentication", 2) || param(a, "usedefaultcredentials", 4) || param(a, "certificate", 2) { return Some(Credentials); }
        }
        None
    }
}

/// Every address in it is this computer.
fn only_local(args: &[Word]) -> bool {
    let here = |t: &str| {
        let t = slashed(t);
        let t = t.strip_prefix("http://").or_else(|| t.strip_prefix("https://")).unwrap_or(&t);
        let host = t.split(['/', '?', '#']).next().unwrap_or("");
        ["localhost", "127.0.0.1", "[::1]"].iter().any(|h| host.strip_prefix(h).is_some_and(|rest| rest.is_empty() || rest.strip_prefix(':').is_some_and(|port| !port.contains('@'))))
    };
    // these name an address that is not where it goes
    let other = args.iter().any(|a| matches!(a.text.as_str(), "-x" | "-e") || ["--proxy", "--preproxy", "--socks", "--referer", "-proxy"].iter().any(|o| a.text.to_lowercase().starts_with(o)));
    let mut urls = args.iter().map(|a| a.text.as_str()).filter(|t| t.contains("://") || here(t)).peekable();
    !other && urls.peek().is_some() && urls.all(here)
}

/// `env | grep PATH`: what comes out of the listing is no secret.
fn shows_no_secret(s: &Simple) -> bool {
    let reads = s.piped && s.reads.is_empty() && s.words.first().is_some_and(|w| matches!(program_name(&w.text).as_str(), "grep" | "egrep" | "rg" | "findstr" | "select-string"));
    let (what, options): (Vec<&Word>, Vec<&Word>) = s.words.iter().skip(1).partition(|w| !is_option(w));
    // a maker's name would find its key too
    let name = |t: &str| {
        let t = t.trim_start_matches('^').trim_end_matches('=').to_uppercase();
        t.chars().all(|c| c.is_ascii_alphabetic() || c == '_') && ["PATH", "HOME", "SHELL", "LANG", "TERM", "PWD", "TMPDIR"].iter().any(|n| t.ends_with(n))
    };
    reads && options.iter().all(|o| matches!(o.text.as_str(), "-i" | "-E" | "-iE" | "-n")) && what.len() == 1 && !what[0].dynamic && what[0].text.split('|').all(name)
}

/// What `find` hands on, as far as it is worth knowing: only Python's leftovers go without a question.
fn found_by(args: &[Word]) -> Vec<Word> {
    let names: Vec<&str> = args.iter().zip(args.iter().skip(1)).filter(|(o, _)| matches!(o.text.as_str(), "-name" | "-iname")).map(|(_, n)| n.text.as_str()).collect();
    if !matches!(names[..], ["*.pyc" | "__pycache__"]) || exact(args, &["-o", "-or", "-not", "!"]) { return vec![Word::unknown()]; }
    let from: Vec<&Word> = args.iter().take_while(|a| !is_option(a) && a.text != "(").collect();
    if from.is_empty() { return vec![Word::plain(names[0])]; }
    from.into_iter().map(|w| w.part(&format!("{}/{}", w.text, names[0]))).collect()
}

fn names_secret(args: &[Word]) -> bool { args.iter().any(|a| ["secret", "token", "password", "credential"].iter().any(|k| a.text.to_lowercase().contains(k))) }

fn is_version(v: &str) -> bool { v.chars().all(|c| c.is_ascii_digit() || c == '.') }

fn reads_only(method: &str) -> bool { ["get", "head", "options"].iter().any(|m| method.eq_ignore_ascii_case(m)) }

fn is_key_header(h: &str) -> bool {
    let h = h.to_lowercase();
    ["authorization", "cookie", "token", "api-key", "apikey", "secret"].iter().any(|k| h.contains(k)) || secret_variable(&h)
}

fn is_language(name: &str) -> bool {
    matches!(name, "node" | "nodejs" | "deno" | "perl" | "ruby" | "php" | "py" | "tsx" | "ts-node") || name.strip_prefix("python").is_some_and(is_version)
}

fn code_risk(w: &Word) -> Option<RiskKind> {
    let t = w.text.to_lowercase();
    if [".env'", ".env\"", "id_rsa", "id_ed25519"].iter().any(|k| t.contains(k)) { return Some(Credentials); }
    let (files, writes) = CODE_SETTINGS;
    if files.iter().any(|k| t.contains(k)) && writes.iter().any(|k| t.contains(k)) { return Some(Settings); }
    // "method: 'POST'" in every spelling
    let close: String = t.chars().filter(|c| !matches!(c, ' ' | '"' | '\'' | '`')).collect();
    if ["post", "put", "patch", "delete"].iter().any(|m| close.contains(&format!("method:{}", m)) || close.contains(&format!("method={}", m))) { return Some(Publish); }
    CODE.iter().find(|(a, b, _)| t.contains(a) && t.contains(b)).map(|(_, _, k)| *k).or(when(w.dynamic || w.text.trim().is_empty(), Unclear))
}

fn installer_file(p: &str) -> bool {
    let n = file_name(p);
    [".msi", ".msix", ".appx", ".pkg", ".dmg", ".reg", ".deb", ".rpm"].iter().any(|e| n.ends_with(e)) || n.ends_with("setup.exe") || n.ends_with("installer.exe") || n == "uninstall.exe"
}

/// The command in a line of PowerShell: nothing for an expression, and what is assigned for an assignment.
fn power_command(words: &[Word], called: bool, left: usize) -> Vec<Word> {
    let Some(f) = words.first() else { return vec![] };
    if left == 0 { return vec![Word::unknown()]; }
    if called { return if f.block { vec![] } else { words.to_vec() }; }
    if f.opens || f.block || f.text.is_empty() { return vec![]; }
    if is_power_keyword(&f.text) { return vec![]; }
    if ["return", "throw", "exit"].iter().any(|k| is(f, k)) { return power_command(&words[1..], false, left - 1); }
    if f.text.starts_with('$') {
        if let Some(i) = words.iter().take(3).position(|w| !w.quoted && matches!(w.text.as_str(), "=" | "+=" | "??=" | "in")) { return power_command(&words[i + 1..], false, left - 1); }
        let Some((_, v)) = f.text.split_once('=').filter(|_| !f.quoted) else { return vec![] };
        if v.is_empty() { return power_command(&words[1..], false, left - 1); }
        let mut rest = words.to_vec();
        rest[0] = Word { text: v.to_string(), dynamic: v.contains('$'), ..Word::default() };
        return power_command(&rest, false, left - 1);
    }
    if words.get(1).is_some_and(|w| w.text == "=") { return power_command(&words[2..], false, left - 1); }
    let c = f.text.chars().next().unwrap_or(' ');
    let member = c == '.' && !f.text.starts_with("./") && !f.text.starts_with(".\\") && f.dynamic;
    if member || c.is_ascii_digit() || matches!(c, '[' | '@' | '-' | '!' | '+' | ',') { return vec![]; }
    words.to_vec()
}

/// Which arguments are text and no path: search patterns, commit messages, and files that are only handed on.
fn text_args(name: &str, args: &[Word]) -> Vec<bool> {
    let mut text = vec![false; args.len()];
    for (i, a) in args.iter().enumerate() {
        // the program gets the variables, nobody reads them
        if a.text.starts_with("--env-file=") || (i > 0 && args[i - 1].text == "--env-file") { text[i] = true; }
    }
    match name {
        "grep" | "egrep" | "fgrep" | "rg" => pattern_args(args, &mut text),
        "git" => {
            let Some(i) = next_operand("git", args, 0) else { return text };
            let (rest, text) = (&args[i + 1..], &mut text[i + 1..]);
            match args[i].text.as_str() {
                "grep" => pattern_args(rest, text),
                "check-ignore" => text.fill(true),
                "commit" | "tag" | "merge" | "stash" => {
                    for (j, a) in rest.iter().enumerate() {
                        // "-m text", "-am text", "-mtext"
                        let short = a.text.strip_prefix('-').and_then(|t| t.split_once('m')).filter(|(before, _)| before.chars().all(|c| "aeinpqsvS".contains(c)));
                        if short.is_some_and(|(_, t)| !t.is_empty()) || a.text.starts_with("--message=") { text[j] = true; }
                        else if (short.is_some() || a.text == "--message") && j + 1 < rest.len() { text[j + 1] = true; }
                    }
                }
                "log" | "shortlog" | "rev-list" => {
                    for (j, a) in rest.iter().enumerate() {
                        if matches!(a.text.as_str(), "--grep" | "-S" | "-G") && j + 1 < rest.len() { text[j + 1] = true; }
                        else if a.text.starts_with("--grep=") { text[j] = true; }
                    }
                }
                _ => {}
            }
        }
        _ => {}
    }
    text
}

/// The pattern of grep and the like: what -e names, else the first operand.
fn pattern_args(args: &[Word], text: &mut [bool]) {
    const VALUED: &[&str] = &[
        "-A", "-B", "-C", "-m", "-g", "--glob", "-t", "--type", "--type-not", "-T", "--max-count", "--context", "--after-context", "--before-context", "--color",
    ];
    let (mut given, mut i) = (false, 0);
    while let Some(a) = args.get(i) {
        let t = a.text.as_str();
        i += 1;
        if matches!(t, "-e" | "--regexp") {
            given = true;
            if let Some(x) = text.get_mut(i) { *x = true; }
            i += 1;
        } else if t.starts_with("--regexp=") || (t.starts_with("-e") && t.len() > 2) { given = true; text[i - 1] = true; }
        else if matches!(t, "-f" | "--file") { given = true; i += 1; }
        else if t.starts_with("--file=") { given = true; }
        else if VALUED.contains(&t) { i += 1; }
        else if t != "--" && is_option(a) { continue; }
        else {
            let at = if t == "--" { i } else { i - 1 };
            if !given && let Some(x) = text.get_mut(at) { *x = true; }
            return;
        }
    }
}

/// It is given files and shows no more of them than names, dates and fingerprints.
fn shows_names_only(name: &str, args: &[Word]) -> bool {
    matches!(name, "ls" | "dir" | "gci" | "get-childitem" | "stat" | "du" | "tree" | "ssh-keygen") || (name == "openssl" && matches!(lower(&operands(args), 0).as_str(), "x509" | "verify"))
}

/// The files a command writes to, as far as its name tells.
fn written<'a>(name: &str, args: &'a [Word]) -> Vec<&'a Word> {
    let mut files = operands(args);
    if COPIERS.contains(&name) {
        // the source of a move is gone as well
        let all = matches!(name, "mv" | "move" | "move-item" | "mi") || args.iter().any(|a| a.text == "-t" || a.text.starts_with("--target") || (name.contains('-') && param(a, "destination", 1)));
        if !all { files.drain(..files.len().saturating_sub(1)); }
        return files;
    }
    let in_place = matches!(name, "sed" | "perl" | "ruby") && (letters(args, "i") || args.iter().any(|a| a.text.starts_with("--in-place")));
    if in_place || WRITERS.contains(&name) { files } else { vec![] }
}

/// What the words of any command show: credentials, and changes to what an agent may do or to the system.
fn words_of(name: &str, args: &[Word]) -> Option<RiskKind> {
    if args.iter().any(|w| w.dynamic && secret_variable(&w.text)) { return Some(Credentials); }
    // these say a path without touching it
    if matches!(name, "echo" | "printf" | "write-output" | "write-host" | "test" | "[" | "test-path" | ":" | "true") { return None; }
    let (reads, names_only) = (READERS.contains(&name), shows_names_only(name, args));
    for (w, text) in args.iter().zip(text_args(name, args)) {
        if text { continue; }
        // "HEAD:.env"
        let parts = w.text.split(|c: char| matches!(c, '=' | ',' | '@') || (c == ':' && name == "git"));
        for t in std::iter::once(w.text.as_str()).chain(parts).filter(|t| !t.is_empty()) {
            let low = t.to_lowercase();
            if (!names_only && secret(t)) || (reads && low.starts_with("env:") && !low.contains("path")) { return Some(Credentials); }
            if !reads && ["hklm:", "hkcu:", "hkey_", "registry::"].iter().any(|h| low.starts_with(h)) { return Some(System); }
        }
        if !reads && matches!(file_name(&w.text).as_str(), "update-windows-app.ps1" | "install-leash-ios.command") { return Some(Install); }
    }
    written(name, args).into_iter().find_map(|w| {
        when(w.text.split(',').any(settings), Settings).or(when(system_place(&w.text), System))
    })
}
