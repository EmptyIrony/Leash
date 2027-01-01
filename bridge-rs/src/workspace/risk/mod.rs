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
use parse::{is_power_keyword, parse, Simple, Word, MAX_DEPTH};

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
}

impl Call {
    pub(crate) fn new(tool: &str, args: &Value, shell: Option<Shell>, root: &str) -> Call {
        Call { tool: tool.to_string(), args: args.clone(), shells: shells(shell, root) }
    }
    pub(crate) fn risk(&self) -> Option<Risk> { of(&self.tool, &self.args, &self.shells) }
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
pub(crate) fn of(tool: &str, args: &Value, shells: &[Shell]) -> Option<Risk> {
    let text = |k: &str| args.get(k).as_str().unwrap_or("");
    let kind = match tool {
        "Bash" => {
            let c = text("command");
            if shells.is_empty() { Some(Unclear) } else { shells.iter().find_map(|s| Look { left: MOST_WORK, ..Look::default() }.all(c, *s)) }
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
        "id_ecdsa", "id_dsa", "login data", ".pgpass",
    ];
    const ENDS: &[&str] = &[".pem", ".p12", ".pfx", ".p8", ".jks", ".keystore", ".kdbx", ".keychain", ".keychain-db", ".ppk"];
    const PATHS: &[&str] = &[".gradle/gradle.properties", ".docker/config.json", ".config/gh/hosts.yml", ".leash/config.json", ".codex/auth.json", "~/.npmrc"];
    let p = slashed(p);
    let last = p.rsplit('/').next().unwrap_or("").trim_matches('*');
    let dotenv = last == ".env" || last.strip_prefix(".env.").is_some_and(|e| !matches!(e, "example" | "sample" | "template" | "dist" | "defaults"));
    dotenv || FILES.contains(&last) || p.split('/').any(|c| FOLDERS.contains(&c)) || ENDS.iter().any(|e| last.ends_with(e)) || PATHS.iter().any(|e| p.ends_with(e))
}

/// Files that say what an agent or the bridge may do, or that make git or an editor run something.
fn settings(p: &str) -> bool {
    let p = slashed(p);
    let parts: Vec<&str> = p.split('/').collect();
    let (last, has) = (*parts.last().unwrap_or(&""), |c: &str| parts.contains(&c));
    // the bridge keeps worktrees and the output of commands in its folder too
    let leash = parts.iter().position(|c| *c == ".leash").is_some_and(|i| !matches!(parts.get(i + 1), Some(&("worktrees" | "commands" | "scripts"))));
    has(".git") || has(".gemini") || has(".codex") || has(".husky") || leash
        || (has(".claude") && (last.starts_with("settings") || has("hooks") || last == ".claude"))
        || (has(".vscode") && matches!(last, "settings.json" | "tasks.json"))
        || matches!(last, "hooks.json" | "mcp_config.json" | ".mcp.json" | ".claude.json" | ".gitconfig")
}

/// Folders of the system, and files that every new shell runs.
fn system_place(p: &str) -> bool {
    const FOLDERS: &[&str] = &[
        "/etc/", "/usr/", "/bin/", "/sbin/", "/boot/", "/library/", "/system/", "/private/etc/", "c:/windows", "c:/program files", "c:/programdata",
        "/c/windows", "/c/program files",
    ];
    const FILES: &[&str] = &[".bashrc", ".zshrc", ".profile", ".bash_profile", ".zprofile", ".zshenv", "profile.ps1", "microsoft.powershell_profile.ps1"];
    let p = slashed(p);
    FOLDERS.iter().any(|f| p.starts_with(f)) || FILES.contains(&p.rsplit('/').next().unwrap_or("")) || p.starts_with("$profile")
}

fn changed(p: &str) -> Option<RiskKind> { if secret(p) { Some(Credentials) } else if settings(p) { Some(Settings) } else { None } }

/// Relative, below the folder it starts from, and nothing left to be filled in.
fn plain(w: &Word) -> bool {
    let p = slashed(&w.text);
    !w.dynamic && !w.glob && !p.is_empty() && !p.starts_with(['/', '~', '-']) && !p.contains([':', '$', '%', '*', '?']) && !p.split('/').any(|c| c == "..")
}

/// What a build makes again. A source folder of that name is not.
fn build_output(w: &Word) -> bool {
    let p = slashed(&w.text);
    plain(w)
        && !p.split('/').any(|c| c == "src")
        && p.split('/').any(|c| matches!(
            c,
            "build" | "target" | ".gradle" | "node_modules" | "__pycache__" | "dist" | ".next" | ".nuxt" | ".turbo" | ".pytest_cache"
        ))
}

fn secret_name(n: &str) -> bool {
    let n = n.to_uppercase();
    ["TOKEN", "SECRET", "PASSWORD", "PASSWD", "API_KEY", "APIKEY", "PRIVATE_KEY", "ACCESS_KEY", "CREDENTIAL"].iter().any(|m| n.contains(m))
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
fn operand(args: &[Word], n: usize) -> String { operands(args).get(n).map(|w| w.text.to_lowercase()).unwrap_or_default() }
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
const COPIERS: &[&str] = &["cp", "mv", "ln", "install", "copy", "move", "xcopy", "robocopy", "copy-item", "move-item", "cpi", "mi"];
const WRITERS: &[&str] = &[
    "tee", "touch", "mkdir", "md", "sed", "rm", "del", "truncate", "new-item", "ni", "set-content", "add-content", "ac", "out-file", "tee-object", "remove-item",
];
/// Code for another program that is written into the command: these words in it ask.
const CODE: &[(&str, RiskKind)] = &[
    ("rmtree", Delete), ("rmsync", Delete), ("unlink", Delete), ("os.remove", Delete), ("rmdir", Delete), ("removedirs", Delete), ("fs.rm", Delete), ("rimraf", Delete),
    ("promises.rm", Delete), ("subprocess", Unclear), ("child_process", Unclear), ("os.system", Unclear), ("popen", Unclear), ("os.exec", Unclear), ("spawn", Unclear),
    ("system(", Unclear), ("__import__", Unclear), ("base64", Unclear), ("atob(", Unclear), ("ctypes", Unclear), ("winreg", System), ("os.kill", Process), ("process.kill", Process),
    ("requests.p", Publish), ("requests.delete", Publish), ("method:", Publish), ("method=", Publish), ("smtplib", Publish), ("socket", Publish), (".ssh", Credentials),
    (".netrc", Credentials), ("gradle.properties", Credentials),
];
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

fn when(yes: bool, k: RiskKind) -> Option<RiskKind> { yes.then_some(k) }

/// One command text on its way through, with what earlier parts of it did.
#[derive(Default)]
struct Look {
    /// It went out of the workspace folder: a relative path says nothing any more.
    moved: bool,
    venv: bool,
    /// Names of files it downloads.
    fetched: Vec<String>,
    /// Commands written inside others, and programs that run others.
    depth: usize,
    calls: usize,
    /// What is left of `MOST_WORK`.
    left: usize,
}

impl Look {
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
        all.iter().find_map(|s| self.simple(s))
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
            if f.quoted { break; }
            match f.text.as_str() {
                "if" | "then" | "else" | "elif" | "do" | "while" | "until" | "!" | "time" | "{" | "}" | "fi" | "done" | "esac" | "coproc" => w = &w[1..],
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
        if p.dynamic || p.text.is_empty() || (p.glob && p.text != "[") { return Some(Unclear); }
        let file = file_name(&p.text);
        if self.fetched.contains(&file) { return Some(Download); }
        if file.starts_with("activate") { self.venv = true; }
        let name = program_name(&p.text);
        self.program(&name, p, args, s).or_else(|| words_of(&name, args))
    }

    /// A program that runs the one after its own options.
    fn wrapped(&mut self, args: &[Word], s: &Simple) -> Option<RiskKind> { self.wrapped_with(args, None, s) }

    /// Like `wrapped`, appending `extra` as an argument to the inner call without ever executing `extra` as a program.
    fn wrapped_with(&mut self, args: &[Word], extra: Option<Word>, s: &Simple) -> Option<RiskKind> {
        let mut after_option = false;
        for (i, a) in args.iter().enumerate() {
            if is_option(a) { after_option = true; continue; }
            if is_assignment(a) || a.text.starts_with(|c: char| c.is_ascii_digit()) || (s.shell == Shell::Cmd && (a.text.starts_with('/') || (i == 0 && a.quoted))) { continue; }
            let k = match &extra {
                Some(x) => {
                    let mut run = args[i..].to_vec();
                    run.push(x.clone());
                    self.call(&run, s)
                }
                None => self.call(&args[i..], s),
            };
            // what follows an option may be its value, and the program the one after it
            if !after_option || k.is_some() { return k; }
            after_option = false;
        }
        None
    }

    fn deletes(&self, what: &[Word]) -> Option<RiskKind> {
        when(self.moved || what.is_empty() || !what.iter().all(build_output), Delete)
    }

    fn program(&mut self, name: &str, p: &Word, args: &[Word], s: &Simple) -> Option<RiskKind> {
        let power = s.shell == Shell::PowerShell;
        let first = operand(args, 0);
        let sub = first.as_str();
        if let Some(k) = self.power_cmdlet(name, args) { return Some(k); }
        match name {
            "cd" | "pushd" | "chdir" | "set-location" | "sl" | "push-location" => {
                let to = args.iter().find(|a| !is_option(a) && !is(a, "/d"));
                if to.is_none_or(|w| !plain(w)) { self.moved = true; }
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
            "env" => {
                if args.iter().all(|a| is_option(a) || is_assignment(a)) { return Some(Credentials); }
                self.wrapped(args, s)
            }
            "printenv" => when(args.is_empty() || args.iter().any(|a| secret_name(&a.text)), Credentials),
            "set" if s.shell == Shell::Cmd && args.is_empty() => Some(Credentials),
            "nohup" | "nice" | "timeout" | "gtimeout" | "stdbuf" | "command" | "builtin" | "exec" | "winpty" | "setsid" | "ionice" | "caffeinate" | "watch" | "time" | "busybox" => self.wrapped(args, s),
            "xargs" | "parallel" => self.wrapped_with(args, Some(Word::unknown()), s),
            "find" | "fd" => self.find(args, s),
            "start" if s.shell == Shell::Cmd => when(any(args, &["runas"]), Elevation).or_else(|| self.wrapped(args, s)),
            "start" | "start-process" | "saps" => self.start(args, s),
            "wsl" => {
                let at = args.iter().position(|a| is(a, "-e") || is(a, "--exec") || a.text == "--").map_or(0, |i| i + 1);
                if any(args, &["--shutdown", "-t", "--terminate"]) { return Some(Process); }
                if any(args, &["--unregister", "--install", "--uninstall", "--update", "--import"]) { return Some(Install); }
                if at == 0 && args.iter().all(is_option) { return None; }
                self.wrapped(&args[at..], &Simple { shell: Shell::Posix, ..s.clone() })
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
            _ if is_language(name) => self.language(name, p, args, s),

            // deleting
            "rm" | "remove-item" | "ri" | "del" | "erase" | "rd" | "rmdir" | "unlink" => self.remove(name, args, s, power),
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
            "kill" if !power => when(!exact(args, &["-0", "-l"]), Process),
            "kill" | "pkill" | "killall" | "taskkill" | "shutdown" | "reboot" | "halt" | "poweroff" | "leash" => Some(Process),
            "leash-bridge" => when(!sub.is_empty() && !matches!(sub, "doctor" | "help"), Process),
            "systemctl" => when(!(sub.is_empty() || sub.starts_with("list-") || sub.starts_with("is-") || matches!(sub, "status" | "show" | "cat")), Process),
            "service" => when(operand(args, 1) != "status", Process),
            "launchctl" => when(!matches!(sub, "list" | "print" | ""), Process),
            "sc" if !power || p.text.contains('.') => when(!sub.starts_with("query") && sub != "qc", Process),
            "net" => when(matches!(sub, "start" | "stop" | "user" | "localgroup" | "share" | "use" | "accounts"), Process),
            "wmic" => when(any(args, &["call", "delete", "set", "create"]), Process),
            "tmux" | "screen" => when(args.iter().any(|a| a.text.starts_with("kill-") || is(a, "quit")), Process),

            // software
            "msiexec" | "installer" | "softwareupdate" | "mas" | "xcode-select" | "dism" | "uvx" | "bunx" => Some(Install),
            "winget" | "choco" | "chocolatey" | "scoop" | "brew" | "apt" | "apt-get" | "yum" | "dnf" | "apk" | "zypper" | "snap" | "flatpak" | "port" | "conda" | "mamba" | "pipx" | "rustup"
            | "sdkmanager" | "nvm" | "fnm" | "volta" | "corepack" => {
                const LOOKS: &[&str] = &[
                    "", "list", "ls", "info", "search", "show", "outdated", "deps", "leaves", "config", "doctor", "which", "status", "help", "policy", "home", "log", "desc", "env", "run", "current", "toolchain",
                ];
                let looks = LOOKS.contains(&sub) && !(name == "pipx" && sub == "run") && (sub != "toolchain" || operand(args, 1) == "list");
                when(!looks || (sub == "config" && any(args, &["set", "--set"])), Install)
            }
            "pacman" => when(!args.first().is_some_and(|a| a.text.starts_with("-Q") || a.text.starts_with("-Ss") || a.text.starts_with("-Si")), Install),
            "dpkg" | "rpm" => when(!args.first().is_some_and(|a| matches!(a.text.get(..2), Some("-l" | "-L" | "-s" | "-S" | "-q"))), Install),
            "npm" | "pnpm" | "yarn" | "bun" => self.packages(name, args),
            "npx" => {
                // the project's own programs are called by their bare name; anything else is fetched
                let fetched = operands(args).first().is_some_and(|w| w.dynamic || w.text.starts_with("create-") || w.text.rfind('@').is_some_and(|i| i > 0));
                if fetched || any(args, &["-y", "--yes", "-p", "--package"]) || args.iter().any(|a| a.text.starts_with("--package=")) { return Some(Download); }
                self.wrapped(args, s)
            }
            "pip" | "pip3" => self.pip(p, args),
            "uv" => match sub {
                "publish" => Some(Publish),
                "tool" | "self" | "python" => when(!matches!(operand(args, 1).as_str(), "list" | "dir" | "find" | "version"), Install),
                "pip" => when(any(args, &["--system"]), Install),
                _ => None,
            },
            "cargo" => match operand(args, usize::from(sub.starts_with('+'))).as_str() {
                "publish" | "yank" | "owner" | "login" | "logout" => Some(Publish),
                "install" | "uninstall" => when(!any(args, &["--list"]), Install),
                _ => None,
            },
            "go" => when(sub == "install", Install),
            "gem" => match sub { "push" | "yank" | "owner" => Some(Publish), "install" | "uninstall" | "update" => Some(Install), _ => None },
            "composer" => when(sub == "global", Install),
            "dotnet" => match sub {
                "nuget" => when(matches!(operand(args, 1).as_str(), "push" | "delete"), Publish),
                "tool" => when(any(args, &["-g", "--global"]), Install),
                "workload" => when(!matches!(operand(args, 1).as_str(), "list" | "search"), Install),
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

            // settings of the system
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
            "gh" | "glab" => self.github(args),
            "curl" | "wget" | "iwr" | "irm" | "invoke-webrequest" | "invoke-restmethod" => {
                let theirs = |a: &Word| ["uri", "outfile", "method", "body", "infile", "headers"].iter().any(|f| a.text.starts_with('-') && !a.text.starts_with("--") && param(a, f, 3));
                if name.contains('-') || matches!(name, "iwr" | "irm") || (power && !p.text.contains('.') && args.iter().any(theirs)) { self.web_request(args) }
                else if name == "wget" { self.wget(args) }
                else { self.curl(args) }
            }
            "twine" | "vercel" | "netlify" | "firebase" | "wrangler" | "heroku" | "fly" | "flyctl" | "aws" | "gcloud" | "az" | "kubectl" | "terraform" | "helm" => {
                when(!args.is_empty() && !args.iter().all(|a| any(std::slice::from_ref(a), &["--version", "version", "--help", "help"])), Publish)
            }
            "poetry" | "hatch" | "flit" | "nuget" => when(any(args, &["publish", "push", "delete"]), Publish),
            "svn" | "hg" => when(matches!(sub, "commit" | "ci" | "push"), Publish),
            "docker" | "podman" => {
                let second = operand(args, 1);
                let verb = if matches!(sub, "compose" | "container" | "image" | "volume" | "system" | "builder" | "network" | "context") { second.as_str() } else { sub };
                match verb {
                    "push" | "login" | "logout" => Some(Publish),
                    "rm" | "rmi" | "prune" | "remove" => Some(Delete),
                    "down" => when(any(args, &["-v", "--volumes", "--rmi"]), Delete),
                    "stop" | "kill" | "restart" => Some(Process),
                    _ => None,
                }
            }

            // keys
            "security" | "cmdkey" | "ssh-add" | "ssh-keygen" | "vault" | "op" | "pass" | "secret-tool" => Some(Credentials),
            "gpg" => when(args.iter().any(|a| a.text.contains("secret") || a.text.starts_with("--delete") || a.text.starts_with("--import")), Credentials),
            "open" => when(args.iter().any(|a| a.text.to_lowercase().contains("leash")), Process).or(when(args.iter().any(|a| installer_file(&a.text)), Install)),
            _ => when(installer_file(&p.text), Install),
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
        if matches!(noun, "module" | "package" | "script" | "psresource") || noun.starts_with("appx") || noun.starts_with("windows") { return when(matches!(verb, "install" | "uninstall" | "update" | "add" | "remove" | "enable" | "disable"), Install); }
        when(["netfirewall", "netip", "dnsclient", "scheduledtask", "localuser", "localgroup", "mppreference", "bitlocker", "netadapter", "netroute", "smbshare", "timezone"].iter().any(|n| noun.starts_with(n)), System)
    }

    fn remove(&self, name: &str, args: &[Word], s: &Simple, power: bool) -> Option<RiskKind> {
        // the options of cmd; Git Bash needs them doubled
        let slash = |a: &Word| a.text.starts_with('/') && a.text.trim_start_matches('/').len() == 1 && (s.shell == Shell::Cmd || matches!(name, "del" | "erase" | "rd"));
        let (mut what, mut deep, mut skip) = (Vec::new(), false, false);
        for a in args {
            if std::mem::take(&mut skip) { continue; }
            if slash(a) { deep |= a.text.to_lowercase().ends_with('s'); continue; }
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
        if exact(args, &["-delete"]) { return Some(Delete); }
        for (i, a) in args.iter().enumerate() {
            if !matches!(a.text.as_str(), "-exec" | "-execdir" | "-ok" | "-okdir" | "-x" | "-X" | "--exec" | "--exec-batch") { continue; }
            let mut run: Vec<Word> = args[i + 1..].iter().take_while(|w| w.text != ";" && w.text != "+")
                .map(|w| if w.text.contains("{}") { Word::unknown() } else { w.clone() }).collect();
            if run.is_empty() { return Some(Unclear); }
            run.push(Word::unknown());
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
            return if a.dynamic && a.text.is_empty() { Some(Download) } else { when(self.fetched.contains(&file_name(&a.text)), Download) };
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
                if param(a, "file", 1) { return args.get(i).and_then(|f| when(f.text == "-" || self.fetched.contains(&file_name(&f.text)), Download)); }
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
            if matches!(t, "-r" | "--require" | "--import" | "-W" | "-X" | "-I") { i += 1; continue; }
            if t == "-" { break; }
            if is_option(a) { continue; }
            if name == "deno" { return match t { "publish" => Some(Publish), "install" | "uninstall" | "upgrade" => Some(Install), _ => None }; }
            return if a.dynamic && t.is_empty() { Some(Download) } else { when(self.fetched.contains(&file_name(t)), Download) };
        }
        if let Some(w) = &s.input { return code_risk(w); }
        when(s.piped, Download)
    }

    fn pip(&self, p: &Word, args: &[Word]) -> Option<RiskKind> {
        let own = self.venv || slashed(&p.text).split('/').any(|c| matches!(c, "venv" | ".venv")) || any(args, &["-t", "--target"]);
        match operand(args, 0).as_str() {
            "install" | "uninstall" => when(!own, Install),
            "config" => when(any(args, &["set", "unset", "edit"]), System),
            _ => None,
        }
    }

    fn packages(&mut self, name: &str, args: &[Word]) -> Option<RiskKind> {
        let global = any(args, &["-g", "--global", "--location=global"]);
        let (sub, next) = (operand(args, 0), operand(args, 1));
        match sub.as_str() {
            "publish" | "unpublish" | "deprecate" | "dist-tag" | "access" | "owner" | "team" | "hook" => Some(Publish),
            "login" | "adduser" | "logout" | "token" => Some(Credentials),
            "config" | "c" => when(any(args, &["set", "delete", "edit", "unset"]), System),
            "set" => Some(System),
            "dlx" | "create" => Some(Download),
            "init" => when(!next.is_empty(), Download),
            "exec" | "x" => when(any(args, &["-y", "--yes", "-p", "--package"]) || name == "bun", Download),
            "global" => Some(Install),
            "link" | "ln" | "unlink" => when(name == "npm" || global, Install),
            "install" | "i" | "add" | "uninstall" | "remove" | "rm" | "un" | "update" | "up" | "upgrade" => when(global || (name == "bun" && sub == "upgrade"), Install),
            "self-update" => Some(Install),
            "run" | "run-script" => when(sends(&next) || args.iter().any(|a| a.dynamic && operands(args).get(1).is_some_and(|w| *w == a)), Publish),
            // yarn and pnpm run a script by its bare name
            s => when(sends(s), Publish),
        }
    }

    fn adb(&mut self, args: &[Word]) -> Option<RiskKind> {
        let mut i = 0;
        while args.get(i).is_some_and(is_option) { i += if matches!(args[i].text.as_str(), "-s" | "-t" | "-H" | "-P") { 2 } else { 1 }; }
        match args.get(i)?.text.as_str() {
            "shell" => { let rest = &args[i + 1..]; if rest.is_empty() { None } else { self.moved = true; self.inside(&joined(rest), Shell::Posix) } }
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
            i += if matches!(a.text.as_str(), "-c" | "--config-env" | "-C" | "--git-dir" | "--work-tree" | "--namespace" | "--exec-path") { 2 } else { 1 };
        }
        let sub = args.get(i)?;
        if sub.dynamic { return Some(Unclear); }
        let rest = &args[i + 1..];
        let whole_tree = |w: &Word| w.glob || w.dynamic || matches!(w.text.as_str(), "." | "./" | ":/" | ":" | "*" | ".." | "/");
        let forced = rest.iter().any(|a| a.text.starts_with("--force"));
        let risky = match sub.text.as_str() {
            "push" | "gc" | "prune" | "filter-branch" | "filter-repo" | "replace" | "send-email" | "fast-import" => true,
            "reset" => exact(rest, &["--hard", "--merge", "--keep"]) || rest.iter().any(|a| a.dynamic && !a.quoted),
            "clean" => !(exact(rest, &["--dry-run"]) || letters(rest, "n")),
            "branch" => letters(rest, "DfMC"),
            "checkout" => letters(rest, "fB") || rest.iter().any(whole_tree),
            "switch" => letters(rest, "fC") || exact(rest, &["--discard-changes", "--force-create"]),
            "restore" => (!exact(rest, &["--staged", "-S"]) || exact(rest, &["--worktree", "-W"])) && rest.iter().any(whole_tree),
            "stash" => exact(rest, &["drop", "clear"]),
            "worktree" => exact(rest, &["prune", "-f"]),
            "reflog" => exact(rest, &["expire", "delete"]),
            "update-ref" => exact(rest, &["-d", "--stdin"]),
            "rebase" => !exact(rest, &["--abort", "--continue", "--skip", "--quit", "--show-current-patch"]),
            "commit" => exact(rest, &["--amend"]),
            "tag" => letters(rest, "df") || exact(rest, &["--delete"]),
            "fetch" => letters(rest, "f"),
            "pull" => letters(rest, "fr") || rest.iter().any(|a| a.text.starts_with("--rebase") && a.text != "--rebase=false"),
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

    fn github(&self, args: &[Word]) -> Option<RiskKind> {
        if args.is_empty() || any(args, &["--help", "--version"]) { return None; }
        let (group, verb) = (operand(args, 0), operand(args, 1));
        match group.as_str() {
            "api" => {
                let method = args.iter().position(|a| matches!(a.text.as_str(), "-X" | "--method") || a.text.starts_with("--method=") || (a.text.starts_with("-X") && a.text.len() > 2)).map(|i| match args[i].text.strip_prefix("-X") {
                    Some(m) if !m.is_empty() => m.to_string(),
                    _ => value(args, i).text,
                });
                let body = args.iter().any(|a| matches!(a.text.as_str(), "-f" | "-F" | "--field" | "--raw-field" | "--input") || ["--field=", "--raw-field=", "--input="].iter().any(|p| a.text.starts_with(p)));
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
        while let Some(a) = args.get(i) {
            i += 1;
            let next = args.get(i).map(|w| w.text.clone()).unwrap_or_default();
            if let Some(long) = a.text.strip_prefix("--") {
                let (n, v) = match long.split_once('=') { Some((n, v)) => (n, v.to_string()), None => (long, next) };
                match n {
                    n if n.starts_with("data") || n.starts_with("form") || matches!(n, "json" | "upload-file" | "url-query") => return Some(Publish),
                    n if n.starts_with("netrc") || matches!(n, "user" | "oauth2-bearer" | "cookie" | "cert" | "key" | "proxy-user" | "aws-sigv4") => return Some(Credentials),
                    "config" => return Some(Unclear),
                    "request" if !reads_only(&v) => return Some(Publish),
                    "header" if is_key_header(&v) => return Some(Credentials),
                    "output" => self.save(&v),
                    "remote-name" | "remote-name-all" | "remote-header-name" => by_url = true,
                    _ => {}
                }
            } else if is_option(a) {
                for (n, c) in a.text.char_indices().skip(1) {
                    let rest = &a.text[n + c.len_utf8()..];
                    let v = if rest.is_empty() { next.clone() } else { rest.to_string() };
                    match c {
                        'd' | 'F' | 'T' => return Some(Publish),
                        'u' | 'n' | 'b' | 'E' => return Some(Credentials),
                        'K' => return Some(Unclear),
                        'X' => if !reads_only(&v) { return Some(Publish); },
                        'H' => if is_key_header(&v) { return Some(Credentials); },
                        'o' => self.save(&v),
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
        while let Some(a) = args.get(i) {
            i += 1;
            let t = a.text.as_str();
            if t.starts_with("--post") || t.starts_with("--body") || (t.starts_with("--method") && !reads_only(&value(args, i - 1).text)) { return Some(Publish); }
            if t.starts_with("--user") && !t.starts_with("--user-agent") || t.starts_with("--password") || (t.starts_with("--header") && is_key_header(&value(args, i - 1).text)) { return Some(Credentials); }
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
        for (i, a) in args.iter().enumerate().filter(|(_, a)| is_option(a)) {
            if param(a, "body", 1) || param(a, "infile", 3) || param(a, "form", 2) { return Some(Publish); }
            if param(a, "method", 1) && !reads_only(&value(args, i).text) { return Some(Publish); }
            if param(a, "custommethod", 2) { return Some(Publish); }
            if param(a, "headers", 1) || param(a, "credential", 2) || param(a, "token", 2) || param(a, "authentication", 2) || param(a, "usedefaultcredentials", 4) || param(a, "certificate", 2) { return Some(Credentials); }
            if param(a, "outfile", 1) { self.save(&value(args, i).text); }
        }
        None
    }
}

fn reads_only(method: &str) -> bool { ["get", "head", "options"].iter().any(|m| method.eq_ignore_ascii_case(m)) }

fn is_key_header(h: &str) -> bool {
    let h = h.to_lowercase();
    ["authorization", "cookie", "token", "api-key", "apikey", "secret"].iter().any(|k| h.contains(k)) || secret_variable(&h)
}

fn is_language(name: &str) -> bool {
    matches!(name, "node" | "nodejs" | "deno" | "perl" | "ruby" | "php" | "py" | "tsx" | "ts-node") || name.strip_prefix("python").is_some_and(|v| v.chars().all(|c| c.is_ascii_digit() || c == '.'))
}

fn code_risk(w: &Word) -> Option<RiskKind> {
    let t = w.text.to_lowercase();
    if [".env'", ".env\"", "id_rsa", "id_ed25519"].iter().any(|k| t.contains(k)) { return Some(Credentials); }
    CODE.iter().find(|(k, _)| t.contains(k)).map(|(_, k)| *k).or(when(w.dynamic || w.text.trim().is_empty(), Unclear))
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

/// Argument indices of search patterns or commit messages that are text, not file paths.
fn text_arg_indices(name: &str, args: &[Word]) -> Vec<usize> {
    let mut skip = Vec::new();
    let scan_grep = |slice: &[Word], base: usize, skip: &mut Vec<usize>| {
        let mut has_explicit = false;
        let mut i = 0;
        while i < slice.len() {
            let t = slice[i].text.as_str();
            if t == "--" {
                if !has_explicit && i + 1 < slice.len() { skip.push(base + i + 1); }
                return;
            }
            if matches!(t, "-e" | "--regexp") {
                has_explicit = true;
                if i + 1 < slice.len() { skip.push(base + i + 1); }
                i += 2;
                continue;
            }
            if t.starts_with("--regexp=") || (t.starts_with("-e") && t.len() > 2) {
                has_explicit = true;
                skip.push(base + i);
                i += 1;
                continue;
            }
            if matches!(t, "-f" | "--file") || t.starts_with("--file=") {
                has_explicit = true;
                i += if matches!(t, "-f" | "--file") { 2 } else { 1 };
                continue;
            }
            if matches!(t, "-A" | "-B" | "-C" | "-m" | "-g" | "--glob" | "-t" | "--type" | "--type-not" | "-T" | "--max-count" | "--context" | "--after-context" | "--before-context" | "--color") {
                i += 2;
                continue;
            }
            if is_option(&slice[i]) { i += 1; continue; }
            if !has_explicit { skip.push(base + i); }
            return;
        }
    };
    match name {
        "grep" | "egrep" | "fgrep" | "rg" => scan_grep(args, 0, &mut skip),
        "git" => {
            let mut i = 0;
            while i < args.len() && is_option(&args[i]) {
                i += if matches!(args[i].text.as_str(), "-c" | "--config-env" | "-C" | "--git-dir" | "--work-tree" | "--namespace" | "--exec-path") { 2 } else { 1 };
            }
            let Some(sub) = args.get(i).map(|w| w.text.as_str()) else { return skip };
            let rest = &args[i + 1..];
            match sub {
                "grep" => scan_grep(rest, i + 1, &mut skip),
                "commit" => {
                    for (j, a) in rest.iter().enumerate() {
                        if matches!(a.text.as_str(), "-m" | "--message") && j + 1 < rest.len() { skip.push(i + 1 + j + 1); }
                        else if a.text.starts_with("--message=") { skip.push(i + 1 + j); }
                    }
                }
                "log" | "shortlog" | "rev-list" => {
                    for (j, a) in rest.iter().enumerate() {
                        if matches!(a.text.as_str(), "--grep" | "-S" | "-G") && j + 1 < rest.len() { skip.push(i + 1 + j + 1); }
                        else if a.text.starts_with("--grep=") { skip.push(i + 1 + j); }
                    }
                }
                "check-ignore" => {
                    for j in 0..rest.len() { skip.push(i + 1 + j); }
                }
                _ => {}
            }
        }
        _ => {}
    }
    skip
}

/// What the words of any command show: credentials, and changes to what an agent may do or to the system.
fn words_of(name: &str, args: &[Word]) -> Option<RiskKind> {
    if args.iter().any(|w| w.dynamic && secret_variable(&w.text)) { return Some(Credentials); }
    // these say a path without touching it
    if matches!(name, "echo" | "printf" | "write-output" | "write-host" | "test" | "[" | "test-path" | ":" | "true") { return None; }
    let reads = READERS.contains(&name);
    let text_args = text_arg_indices(name, args);
    for (idx, w) in args.iter().enumerate() {
        if text_args.contains(&idx) { continue; }
        for t in std::iter::once(w.text.as_str()).chain(w.text.split(['=', ',', '@'])).filter(|t| !t.is_empty()) {
            let low = t.to_lowercase();
            if secret(t) || low.starts_with("env:") && !low.contains("path") && reads { return Some(Credentials); }
            if reads { continue; }
            if settings(t) { return Some(Settings); }
            if ["hklm:", "hkcu:", "hkey_", "registry::"].iter().any(|h| low.starts_with(h)) { return Some(System); }
        }
        let script = file_name(&w.text);
        if !reads && matches!(script.as_str(), "update-windows-app.ps1" | "install-leash-ios.command") { return Some(Install); }
    }
    let targets = operands(args);
    let into: Vec<&Word> = if COPIERS.contains(&name) { targets.last().into_iter().copied().collect() } else if WRITERS.contains(&name) { targets } else { vec![] };
    when(into.iter().any(|w| system_place(&w.text)), System)
}
