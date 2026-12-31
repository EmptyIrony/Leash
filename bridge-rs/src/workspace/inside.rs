//! Paths that a repository wrote: imports, links, git's own pointers. On Windows a mere look at `\\host\share` signs this
//! user in there, so a path is judged by its spelling first, and a link is read before anything follows it. The same rules
//! as in DesktopLocalPaths.kt.

use std::collections::VecDeque;
use std::fs;
use std::path::{Component, Path, PathBuf};

const MAX_NAME: usize = 1000;
const MAX_LINKS: usize = 40;

#[derive(Debug, PartialEq)]
pub(super) enum Place {
    Missing,
    /// The name exists and may not be followed.
    Refused,
    /// Free of links.
    At(PathBuf),
}

/// `//host`, `\\host`, `/\host`, `\\?\`, `\\.\`, `\??\`, and the same after a `~`.
pub(super) fn is_network(name: &str) -> bool {
    let s = slashes(name.trim());
    let s = if s.starts_with("~/") { &s[1..] } else { &s[..] };
    s.starts_with("//") || s.starts_with("/??/")
}

/// Where `name`, written in the folder `dir` below `within`, leads: the steps down from `within`. None when it leads out of
/// there, to another computer or to a device. The disk is not touched. `~/` needs `home`; `alias` is another name of `within`.
pub(super) fn below(name: &str, dir: &[String], within: &Path, home: Option<&Path>, alias: Option<&Path>) -> Option<Vec<String>> {
    let s = slashes(name);
    if s.chars().count() > MAX_NAME || is_network(&s) || has_bad_character(&s) { return None; }
    let whole = match s.strip_prefix("~/") {
        Some(rest) => Some(format!("{}/{}", plain(home?), rest)),
        None => (s.starts_with('/') || has_drive(&s)).then(|| s.clone()),
    };
    let mut steps: Vec<String> = if whole.is_none() { dir.to_vec() } else { vec![] };
    for step in parts(&slashes(whole.as_deref().unwrap_or(&s))) {
        if step == ".." { steps.pop()?; } else { steps.push(step.to_string()); }
    }
    let top = if whole.is_none() { 0 } else {
        [Some(within), alias].into_iter().flatten().find_map(|w| {
            let w = slashes(&plain(w));
            let t = parts(&w);
            (steps.len() >= t.len() && t.iter().zip(&steps).all(|(a, b)| same(a, b))).then_some(t.len())
        })?
    };
    let steps = steps.split_off(top);
    (!steps.iter().any(|s| is_device(s))).then_some(steps)
}

/// What `steps` below `within` lead to on the disk. Every link on the way has to stay in `within` too.
pub(super) fn find(steps: &[String], within: &Path, alias: Option<&Path>) -> Place {
    let mut todo: VecDeque<String> = steps.iter().cloned().collect();
    let (mut done, mut path, mut links, mut is_link) = (Vec::new(), within.to_path_buf(), 0, false);
    while let Some(step) = todo.pop_front() {
        let next = path.join(&step);
        let Ok(m) = fs::symlink_metadata(&next) else {
            // a link to nothing counts as there: someone meant it to be. Not so a name in a folder that is a link
            return if is_link { Place::Refused } else { Place::Missing };
        };
        if !m.file_type().is_symlink() {
            done.push(step);
            path = next;
            continue;
        }
        links += 1;
        is_link |= todo.is_empty();
        let target = if links > MAX_LINKS { None } else { link_target(&next).and_then(|t| below(&t, &done, within, None, alias)) };
        let Some(target) = target else { return Place::Refused };
        for s in target.into_iter().rev() { todo.push_front(s); }
        done.clear();
        path = within.to_path_buf();
    }
    match (fs::canonicalize(&path), fs::canonicalize(within)) {
        (Ok(real), Ok(top)) if real.starts_with(&top) => Place::At(real),
        _ => Place::Refused,
    }
}

/// `name`, written in the folder `dir` (which is free of links), wherever it is on this computer; refused when the way leads
/// to another one.
pub(super) fn find_local(name: &str, dir: &Path, home: Option<&Path>) -> Place {
    match local(name, dir, home).and_then(|p| without_links(&p)) {
        None => Place::Refused,
        Some(p) if fs::symlink_metadata(&p).is_ok() => Place::At(p),
        Some(_) => Place::Missing,
    }
}

/// Where the absolute `path`, which this computer spelled out, leads: the same without a link in it, whether or not anything
/// is there. None when a link leads to another computer or round in circles.
pub(super) fn without_links(path: &Path) -> Option<PathBuf> {
    let mut path = path.to_path_buf();
    for _ in 0..=MAX_LINKS {
        let Some((link, rest)) = first_link(&path) else { return Some(path) };
        let target = local(&link_target(&link)?, link.parent()?, None)?;
        path = if rest.as_os_str().is_empty() { target } else { target.join(rest) };
    }
    None
}

/// From the top of the disk, step by step, up to the first link; and the way on from there.
fn first_link(path: &Path) -> Option<(PathBuf, PathBuf)> {
    let mut at = PathBuf::new();
    let mut rest = path.components();
    while let Some(c) = rest.next() {
        at.push(c);
        if matches!(c, Component::Normal(_)) && fs::symlink_metadata(&at).is_ok_and(|m| m.file_type().is_symlink()) {
            return Some((at, rest.as_path().to_path_buf()));
        }
    }
    None
}

fn local(name: &str, dir: &Path, home: Option<&Path>) -> Option<PathBuf> {
    let s = slashes(name);
    if is_network(&s) || has_bad_character(&s) { return None; }
    let (mut path, rest) = match (s.strip_prefix("~/"), home) {
        (Some(rest), Some(home)) => (home.to_path_buf(), rest),
        _ if s.starts_with('/') => (dir.ancestors().last()?.to_path_buf(), &s[..]),
        _ if cfg!(windows) && has_drive(&s) => (PathBuf::from(&s[..3]), &s[3..]),
        _ => (dir.to_path_buf(), &s[..]),
    };
    let steps = parts(rest);
    // `..` behind a name leads elsewhere once that name is a link, and not to the same place on every system
    if steps.iter().skip_while(|s| **s == "..").any(|s| *s == ".." || is_device(s)) { return None; }
    for step in steps {
        if step == ".." { path.pop(); } else { path.push(step); }
    }
    Some(path)
}

fn link_target(link: &Path) -> Option<String> { fs::read_link(link).ok().map(|t| plain(&t)) }

/// A path without the `\\?\` that canonical paths and links have on Windows, where a drive follows it.
pub(super) fn plain(p: &Path) -> String {
    let s = p.to_string_lossy();
    s.strip_prefix(r"\\?\").filter(|r| has_drive(&slashes(r))).unwrap_or(&s).to_string()
}

fn slashes(name: &str) -> String { name.replace('\\', "/") }
fn parts(path: &str) -> Vec<&str> { path.split('/').filter(|s| !s.is_empty() && *s != ".").collect() }
fn same(a: &str, b: &str) -> bool { if cfg!(windows) { a.to_lowercase() == b.to_lowercase() } else { a == b } }
fn has_drive(s: &str) -> bool { matches!(s.as_bytes(), [d, b':', b'/', ..] if d.is_ascii_alphabetic()) }
fn has_bad_character(s: &str) -> bool { s.is_empty() || s.chars().any(|c| c < ' ' || "?*<>|\"".contains(c)) }

/// A step that Windows takes for something else than a file of that name.
fn is_device(step: &str) -> bool {
    if step.contains(':') || step.ends_with(['.', ' ']) { return true; }
    let stem = step.split('.').next().unwrap_or("").trim_end_matches(' ').to_lowercase();
    let port = |p: &str| stem.strip_prefix(p).is_some_and(|n| n.chars().count() == 1 && n.starts_with(|c: char| c.is_ascii_digit() || "¹²³".contains(c)));
    matches!(stem.as_str(), "con" | "prn" | "aux" | "nul" | "conin$" | "conout$") || port("com") || port("lpt")
}

#[cfg(test)]
mod tests {
    use super::*;

    const ELSEWHERE: &[&str] = &[
        "//host/share/x.md", r"\\host\share\x.md", r"/\host/share/x.md", r"\/host/share/x.md", "///host/x.md", " //host/x.md",
        r"\\?\C:\x.md", r"\\?\UNC\host\share\x.md", r"\\.\pipe\x", "//?/C:/x.md", "//./pipe/x", r"\??\UNC\host\x.md",
        "~//host/x.md", "~///host/x.md", r"~/\\host\x.md", r"~\\host\x.md", r"~\/host/x.md",
    ];

    fn steps(s: &str) -> Vec<String> { s.split('/').map(String::from).collect() }
    fn top() -> PathBuf {
        let d = std::env::temp_dir().join(format!("leash-inside-{}", crate::crypto::random_hex(6)));
        fs::create_dir_all(d.join("in/docs")).unwrap();
        fs::canonicalize(d).unwrap()
    }

    #[test]
    fn the_spelling_of_another_computer() {
        for name in ELSEWHERE { assert!(is_network(name), "{}", name); }
        for name in ["docs/x.md", "docs//x.md", "/docs/x.md", "~/docs/x.md", "C:/docs/x.md", r"C:\docs\x.md", "./x.md", "../x.md", ""] {
            assert!(!is_network(name), "{}", name);
        }
    }

    #[test]
    fn where_a_name_leads() {
        let top = top();
        let home = top.join("home");
        let lead = |name: &str| below(name, &steps("docs"), &top, Some(&home), None).map(|s| s.join("/"));
        for name in ELSEWHERE { assert_eq!(lead(name), None, "{}", name); }
        let root = plain(&top);
        let long = "x".repeat(2000);
        let (beside, up) = (format!("{}-other/x.md", root), format!("{}/../x.md", root));
        for name in [
            "C:x.md", "C:/other/x.md", r"C:\other\x.md", "/x.md", r"\x.md", "../../x.md", "a/../../../x.md", r"..\..\x.md", "NUL", "aux.md", "../Con.txt",
            "com1", "lpt¹.md", "nul .md", "conin$", "x.md:stream", "x.md::$DATA", "x.md.", "x.md ", "a?.md", "a*.md", "a\nb.md", "a\0b.md", "", &long, &beside, &up,
        ] { assert_eq!(lead(name), None, "{}", name); }
        let inside = format!("{}/a/x.md", root);
        for (name, to) in [
            ("x.md", "docs/x.md"), (r"a\x.md", "docs/a/x.md"), ("../x.md", "x.md"), ("./x.md", "docs/x.md"), ("a//b/../x.md", "docs/a/x.md"), (inside.as_str(), "a/x.md"),
            ("~/x.md", "home/x.md"), ("console.md", "docs/console.md"), (".git", "docs/.git"), ("~x", "docs/~x"),
        ] { assert_eq!(lead(name).as_deref(), Some(to), "{}", name); }
        assert_eq!(below("~/x.md", &[], &top, None, None), None, "no home folder is known");
        let _ = fs::remove_dir_all(&top);
    }

    #[cfg(unix)]
    #[test]
    fn what_is_on_the_disk() {
        let top = top();
        let within = top.join("in");
        fs::write(within.join("docs/x.md"), "x").unwrap();
        fs::write(top.join("out.md"), "no").unwrap();
        let whole = format!("{}/docs", within.display());
        for (name, target) in [
            ("good", "docs/x.md"), ("docs/up", "../docs"), ("whole", whole.as_str()), ("out", "../out.md"), ("nothing", "docs/y.md"), ("round", "round"),
            ("net", "//host.invalid/share/x.md"), ("folder", "//host.invalid/share"), ("linked", "docs"), ("docs/gone", "y.md"),
        ] { std::os::unix::fs::symlink(target, within.join(name)).unwrap(); }
        let x = || Place::At(within.join("docs/x.md"));
        for (name, place) in [
            ("docs/x.md", x()), ("docs/y.md", Place::Missing), ("no/x.md", Place::Missing), ("good", x()), ("docs/up/x.md", x()), ("whole/x.md", x()),
            ("out", Place::Refused), ("nothing", Place::Refused), ("round", Place::Refused), ("net", Place::Refused), ("folder/x.md", Place::Refused),
            // only a name that is a link itself counts as there
            ("linked/y.md", Place::Missing), ("linked/gone", Place::Refused),
        ] { assert_eq!(find(&steps(name), &within, None), place, "{}", name); }
        let out = format!("{}/out.md", top.display());
        for (name, place) in [
            ("good", x()), ("../out.md", Place::At(top.join("out.md"))), (out.as_str(), Place::At(top.join("out.md"))), ("docs/up/x.md", x()), ("docs/y.md", Place::Missing),
            ("docs/../good", Place::Refused), ("folder/x.md", Place::Refused), ("//host.invalid/x", Place::Refused), ("round", Place::Refused),
        ] { assert_eq!(find_local(name, &within, None), place, "{}", name); }
        for (name, to) in [
            ("whole/new/x.md", Some(within.join("docs/new/x.md"))), ("out", Some(top.join("out.md"))), ("nothing", Some(within.join("docs/y.md"))), ("round", None), ("folder/x.md", None),
        ] { assert_eq!(without_links(&within.join(name)), to, "{}", name); }
        let _ = fs::remove_dir_all(&top);
    }
}
