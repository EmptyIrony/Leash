//! The end of what the hidden TUI printed, for error messages: ANSI stripped, never an email address.

const ESC: char = '\x1b';

/// OSC, CSI and two-byte escapes out, as quota.mjs's regexes do.
fn strip_ansi(s: &str) -> String {
    let c: Vec<char> = s.chars().collect();
    // OSC: ESC ] [^BEL ESC]* (BEL | ESC \)
    let mut a = Vec::with_capacity(c.len());
    let mut i = 0;
    while i < c.len() {
        if c[i] == ESC && c.get(i + 1) == Some(&']') {
            let mut j = i + 2;
            while j < c.len() && c[j] != '\x07' && c[j] != ESC { j += 1; }
            if c.get(j) == Some(&'\x07') { i = j + 1; continue; }
            if c.get(j) == Some(&ESC) && c.get(j + 1) == Some(&'\\') { i = j + 2; continue; }
        }
        a.push(c[i]); i += 1;
    }
    // CSI: ESC [ [0-9;?<>=]* [ -/]* [@-~]  -> ' '
    let mut b = Vec::with_capacity(a.len());
    i = 0;
    while i < a.len() {
        if a[i] == ESC && a.get(i + 1) == Some(&'[') {
            let mut j = i + 2;
            while j < a.len() && (a[j].is_ascii_digit() || ";?<>=".contains(a[j])) { j += 1; }
            while j < a.len() && (' '..='/').contains(&a[j]) { j += 1; }
            if j < a.len() && ('@'..='~').contains(&a[j]) { b.push(' '); i = j + 1; continue; }
        }
        b.push(a[i]); i += 1;
    }
    // ESC [@-_]
    let mut out = String::with_capacity(b.len());
    i = 0;
    while i < b.len() {
        if b[i] == ESC && b.get(i + 1).is_some_and(|x| ('@'..='_').contains(x)) { i += 2; continue; }
        out.push(b[i]); i += 1;
    }
    out
}

fn word(c: char) -> bool { c.is_ascii_alphanumeric() || c == '_' }

/// [\w.+-]+@[\w-]+(\.[\w-]+)+ -> <email>
fn redact_emails(s: &str) -> String {
    let c: Vec<char> = s.chars().collect();
    let local = |x: char| word(x) || ".+-".contains(x);
    let label = |x: char| word(x) || x == '-';
    let mut out = String::new();
    let mut i = 0;
    while i < c.len() {
        if local(c[i]) {
            let mut e = i;
            while e < c.len() && local(c[e]) { e += 1; }
            if c.get(e) == Some(&'@') {
                let mut j = e + 1;
                let start = j;
                while j < c.len() && label(c[j]) { j += 1; }
                let mut labels = 0;
                if j > start {
                    while c.get(j) == Some(&'.') && c.get(j + 1).is_some_and(|x| label(*x)) {
                        j += 1;
                        while j < c.len() && label(c[j]) { j += 1; }
                        labels += 1;
                    }
                }
                if labels > 0 { out.push_str("<email>"); i = j; continue; }
            }
            out.extend(&c[i..e]); i = e; continue;
        }
        out.push(c[i]); i += 1;
    }
    out
}

/// " (exit 1): <last printable TUI text>"
pub fn tui_text(raw: &str, exit_info: Option<&str>, max: usize) -> String {
    let s = raw.replace("\r\n", "\n").replace('\r', "\n");
    let s = strip_ansi(&s);
    let mut spaced = String::with_capacity(s.len());
    let mut run = false;
    for ch in s.chars() { if ch.is_whitespace() && ch != '\n' { if !run { spaced.push(' '); } run = true; } else { spaced.push(ch); run = false; } }
    let clean: String = spaced.chars().filter(|&ch| !(ch < ' ' && ch != '\n' || ch == '\x7f')).collect();
    let text = redact_emails(&clean).split('\n').map(str::trim).filter(|l| !l.is_empty()).collect::<Vec<_>>().join(" | ");
    let n = text.chars().count();
    let tail = if n > max { format!("…{}", text.chars().skip(n - max).collect::<String>()) } else { text };
    format!("{}{}", exit_info.map(|e| format!(" ({})", e)).unwrap_or_default(), if tail.is_empty() { String::new() } else { format!(": {}", tail) })
}

pub fn tui_tail(file: &str, exit_info: Option<&str>) -> String {
    tui_text(&std::fs::read(file).map(|b| String::from_utf8_lossy(&b).into_owned()).unwrap_or_default(), exit_info, 240)
}
