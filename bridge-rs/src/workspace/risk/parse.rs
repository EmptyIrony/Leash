//! Shell text taken apart into simple commands, as far as mod.rs needs it: the words of each command with what is known
//! about them, where its output goes, and whether its input comes out of a pipe. Commands inside others ($(…), backticks,
//! script blocks, groups) are listed too. It is no shell: whatever it is not sure about is `Unclear`, and that asks.

use crate::protocol::WorkspaceShellKind as Shell;

pub(super) const MAX_DEPTH: usize = 8;

/// Not understood with confidence.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct Unclear;

type R<T> = Result<T, Unclear>;

#[derive(Clone, Debug, Default, PartialEq)]
pub(super) struct Word {
    pub text: String,
    /// Part of it is only known when it runs: a variable, the output of a command.
    pub dynamic: bool,
    /// An unquoted wildcard.
    pub glob: bool,
    pub quoted: bool,
    /// It starts with a quote: in PowerShell a value, no command.
    pub opens: bool,
    /// A script block of PowerShell; its commands are listed on their own.
    pub block: bool,
    /// Something is filled in that the text does not show: the output of a command, an escape.
    pub hidden: bool,
}

impl Word {
    pub fn unknown() -> Word { Word { dynamic: true, glob: true, ..Word::default() } }
    pub fn plain(t: &str) -> Word { Word { text: t.to_string(), ..Word::default() } }
    /// A part of this word, with what is known about the whole.
    pub fn part(&self, t: &str) -> Word {
        Word { text: t.to_string(), dynamic: self.dynamic, glob: self.glob, quoted: self.quoted, opens: self.opens, block: self.block, hidden: self.hidden }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub(super) struct Simple {
    pub shell: Shell,
    pub words: Vec<Word>,
    /// Files its output is written to.
    pub writes: Vec<Word>,
    pub reads: Vec<Word>,
    pub piped: bool,
    /// The text of a here-document or here-string.
    pub input: Option<Word>,
    /// PowerShell: after the call operator `&` or `.`, so even a quoted word is a program.
    pub called: bool,
    pub doc: Option<usize>,
    /// It was sent to the background.
    pub background: bool,
    /// How many subshells begin with it and end after it: what they do to the folder stays in them.
    pub enters: usize,
    pub leaves: usize,
}

impl Simple {
    fn new(shell: Shell) -> Simple {
        Simple { shell, words: Vec::new(), writes: Vec::new(), reads: Vec::new(), piped: false, input: None, called: false, doc: None, background: false, enters: 0, leaves: 0 }
    }
    fn is_empty(&self) -> bool { self.words.is_empty() && self.writes.is_empty() && self.reads.is_empty() && self.doc.is_none() && self.input.is_none() }
}

pub(super) fn parse(text: &str, shell: Shell, depth: usize) -> R<Vec<Simple>> {
    if depth > MAX_DEPTH || text.chars().any(|c| c.is_control() && !matches!(c, '\n' | '\r' | '\t')) { return Err(Unclear); }
    let text = text.replace("\r\n", "\n");
    let mut r = Reader { c: text.chars().collect(), i: 0, out: Vec::new(), docs: Vec::new(), next_doc: 0, depth };
    match shell {
        Shell::Posix => r.posix(None, false)?,
        Shell::PowerShell => {
            // PowerShell takes typographic quotes for plain ones
            for c in r.c.iter_mut() {
                *c = match *c { '\u{201c}' | '\u{201d}' | '\u{201e}' => '"', '\u{2018}' | '\u{2019}' | '\u{201a}' | '\u{201b}' => '\'', o => o };
            }
            r.power(None, false)?
        }
        Shell::Cmd => r.cmd()?,
    }
    Ok(r.out)
}

struct Doc { id: usize, end: String, tabs: bool, literal: bool }

struct Reader { c: Vec<char>, i: usize, out: Vec<Simple>, docs: Vec<Doc>, next_doc: usize, depth: usize }

const POWER_KEYWORDS: [&str; 21] = [
    "if", "elseif", "else", "foreach", "for", "while", "do", "until", "switch", "try", "catch", "finally", "function", "filter", "param",
    "begin", "process", "end", "trap", "class", "enum",
];

pub(super) fn is_power_keyword(w: &str) -> bool { POWER_KEYWORDS.iter().any(|k| k.eq_ignore_ascii_case(w)) }

/// Words of sh before a command.
pub(super) fn is_posix_keyword(w: &Word) -> bool {
    !w.quoted && matches!(w.text.as_str(), "if" | "then" | "else" | "elif" | "do" | "while" | "until" | "!" | "time" | "{" | "}" | "fi" | "done" | "esac" | "coproc")
}

impl Reader {
    fn at(&self, n: usize) -> Option<char> { self.c.get(self.i + n).copied() }
    fn peek(&self) -> Option<char> { self.at(0) }
    fn starts(&self, s: &str) -> bool { s.chars().enumerate().all(|(n, c)| self.at(n) == Some(c)) }

    fn deeper(&mut self) -> R<()> {
        self.depth += 1;
        if self.depth > MAX_DEPTH { Err(Unclear) } else { Ok(()) }
    }

    fn finish(&mut self, cur: &mut Simple) {
        let done = std::mem::replace(cur, Simple::new(cur.shell));
        if !done.is_empty() { self.out.push(done); }
    }

    fn skip_line(&mut self) { while self.peek().is_some_and(|c| c != '\n') { self.i += 1; } }

    /// From an opening bracket to its partner. Not used where commands could be inside.
    fn bracketed(&mut self, open: char, close: char) -> R<String> {
        let (mut depth, mut t) = (0, String::new());
        while let Some(c) = self.peek() {
            self.i += 1;
            t.push(c);
            if c == open { depth += 1; }
            if c == close { depth -= 1; if depth == 0 { return if t.contains("$(") || t.contains('`') { Err(Unclear) } else { Ok(t) }; } }
        }
        Err(Unclear)
    }

    /// "((1 + 2))". "((a) || b)" begins the same and is a subshell in another.
    fn arithmetic(&mut self) -> R<()> {
        let t = self.bracketed('(', ')')?;
        let mut depth = 0;
        for (i, c) in t.char_indices() {
            depth += match c { '(' => 1, ')' => -1, _ => 0 };
            if depth < 2 && i > 0 && i + 2 < t.len() { return Err(Unclear); }
        }
        Ok(())
    }

    // MARK: sh, bash, zsh

    /// The commands up to the closing bracket, behind the opening one.
    fn subshell(&mut self, piped: bool) -> R<()> {
        let from = self.out.len();
        self.deeper()?;
        self.posix(Some(')'), piped)?;
        self.depth -= 1;
        self.encloses(from);
        Ok(())
    }

    fn encloses(&mut self, from: usize) {
        if from >= self.out.len() { return; }
        self.out[from].enters += 1;
        if let Some(s) = self.out.last_mut() { s.leaves += 1; }
    }

    /// The pattern of a `case` up to its bracket; nothing of it runs.
    fn pattern(&mut self) -> R<()> {
        // the text of a here-document would come first
        if !self.docs.is_empty() { return Err(Unclear); }
        loop {
            while self.peek().is_some_and(char::is_whitespace) { self.i += 1; }
            if self.peek() == Some('#') { self.skip_line() } else { break }
        }
        if self.starts("esac") { return Ok(()); }
        if self.peek() == Some('(') { self.i += 1; }
        while let Some(c) = self.peek() {
            self.i += 1;
            match c { ')' => return Ok(()), '`' | '\n' => return Err(Unclear), '$' if self.peek() == Some('(') => return Err(Unclear), _ => {} }
        }
        Err(Unclear)
    }

    fn posix(&mut self, end: Option<char>, piped: bool) -> R<()> {
        let mut cur = Simple::new(Shell::Posix);
        cur.piped = piped;
        loop {
            while self.peek().is_some_and(|c| matches!(c, ' ' | '\t' | '\r')) || self.starts("\\\n") { self.i += if self.peek() == Some('\\') { 2 } else { 1 }; }
            let Some(c) = self.peek() else {
                self.finish(&mut cur);
                return if end.is_some() || !self.docs.is_empty() { Err(Unclear) } else { Ok(()) };
            };
            match c {
                '\n' => {
                    self.i += 1;
                    if !cur.is_empty() { self.finish(&mut cur); }
                    self.here_documents()?;
                }
                ';' => {
                    self.i += 1;
                    self.finish(&mut cur);
                    if matches!(self.peek(), Some(';' | '&')) { self.i += 1; self.pattern()?; }
                }
                '&' if self.at(1) == Some('>') => { self.i += 1; self.redirect(&mut cur)?; }
                '&' => {
                    let and = self.at(1) == Some('&');
                    self.i += if and { 2 } else { 1 };
                    self.finish(&mut cur);
                    if !and && let Some(s) = self.out.last_mut() { s.background = true; }
                }
                '|' => {
                    let or = self.at(1) == Some('|');
                    self.i += if or || self.at(1) == Some('&') { 2 } else { 1 };
                    self.finish(&mut cur);
                    cur.piped = !or;
                }
                '(' if self.at(1) == Some('(') && (cur.words.is_empty() || cur.words[0].text == "for") => self.arithmetic()?,
                '(' if cur.words.is_empty() => {
                    self.i += 1;
                    self.subshell(cur.piped)?;
                }
                '(' if self.at(1) == Some(')') => { self.i += 2; cur = Simple::new(Shell::Posix); }
                '(' => return Err(Unclear),
                ')' if end == Some(')') => { self.i += 1; self.finish(&mut cur); return Ok(()); }
                ')' => return Err(Unclear),
                '#' => self.skip_line(),
                '<' | '>' => self.redirect(&mut cur)?,
                _ => {
                    let w = self.posix_word()?;
                    // "2>": the number of a stream
                    if matches!(self.peek(), Some('<' | '>')) && !w.quoted && w.text.chars().all(|c| c.is_ascii_digit()) { continue; }
                    let first = cur.words.iter().find(|w| !is_posix_keyword(w));
                    if first.is_none() && !w.quoted && w.text == "[[" {
                        let from = self.i;
                        while self.peek().is_some() && !self.starts(" ]]") { self.i += 1; }
                        if self.peek().is_none() { return Err(Unclear); }
                        let t: String = self.c[from..self.i].iter().collect();
                        if t.contains("$(") || t.contains('`') { return Err(Unclear); }
                        self.i += 3;
                        continue;
                    }
                    let patterns = w.text == "in" && !w.quoted && first.is_some_and(|f| f.text == "case" && !f.quoted);
                    cur.words.push(w);
                    if patterns { self.finish(&mut cur); self.pattern()?; }
                    if self.starts("()") { self.i += 2; cur = Simple::new(Shell::Posix); }
                }
            }
        }
    }

    fn posix_word(&mut self) -> R<Word> {
        let mut w = Word::default();
        while let Some(c) = self.peek() {
            match c {
                ' ' | '\t' | '\r' | '\n' | ';' | '|' | '&' | ')' | '<' | '>' => break,
                // the words of an array are no command
                '(' if w.text.ends_with('=') => {
                    self.i += 1;
                    loop {
                        while self.peek().is_some_and(char::is_whitespace) { self.i += 1; }
                        if self.peek() == Some('#') { self.skip_line(); continue; }
                        if self.peek() == Some(')') { self.i += 1; break; }
                        let item = self.posix_word()?;
                        if item == Word::default() { return Err(Unclear); }
                        w.text.push_str(&item.text);
                        w.text.push(' ');
                    }
                    w.dynamic = true;
                }
                '(' if self.at(1) == Some(')') => break,
                '(' => return Err(Unclear),
                '\\' => {
                    let n = self.at(1).ok_or(Unclear)?;
                    self.i += 2;
                    if n != '\n' { w.text.push(n); w.quoted = true; }
                }
                '\'' => {
                    self.i += 1;
                    w.quoted = true;
                    loop {
                        let c = self.peek().ok_or(Unclear)?;
                        self.i += 1;
                        if c == '\'' { break; }
                        w.text.push(c);
                    }
                }
                '"' => {
                    self.i += 1;
                    w.quoted = true;
                    loop {
                        match self.peek().ok_or(Unclear)? {
                            '"' => { self.i += 1; break; }
                            '\\' => {
                                let n = self.at(1).ok_or(Unclear)?;
                                self.i += 2;
                                match n { '\n' => {} '"' | '\\' | '$' | '`' => w.text.push(n), o => { w.text.push('\\'); w.text.push(o); } }
                            }
                            '$' => self.posix_dollar(&mut w, true)?,
                            '`' => self.backticks(&mut w)?,
                            c => { w.text.push(c); self.i += 1; }
                        }
                    }
                }
                '$' => self.posix_dollar(&mut w, false)?,
                '`' => self.backticks(&mut w)?,
                c => {
                    if matches!(c, '*' | '?' | '[') { w.glob = true; }
                    w.text.push(c);
                    self.i += 1;
                }
            }
        }
        Ok(w)
    }

    fn posix_dollar(&mut self, w: &mut Word, in_quotes: bool) -> R<()> {
        match self.at(1) {
            Some('(') if self.at(2) == Some('(') => {
                self.i += 1;
                self.arithmetic()?;
                (w.dynamic, w.hidden) = (true, true);
            }
            Some('(') => {
                self.i += 2;
                self.subshell(false)?;
                (w.dynamic, w.hidden) = (true, true);
            }
            Some('{') => {
                self.i += 1;
                let t = self.bracketed('{', '}')?;
                w.text.push('$');
                w.text.push_str(&t);
                w.dynamic = true;
            }
            Some('\'') if !in_quotes => {
                self.i += 2;
                w.quoted = true;
                loop {
                    let c = self.peek().ok_or(Unclear)?;
                    self.i += 1;
                    match c {
                        '\'' => break,
                        // \x72\x6d is a word too
                        '\\' => { (w.dynamic, w.hidden) = (true, true); if let Some(n) = self.peek() { w.text.push(n); self.i += 1; } }
                        c => w.text.push(c),
                    }
                }
            }
            Some('"') if !in_quotes => self.i += 1,
            Some(c) if c.is_ascii_alphanumeric() || matches!(c, '_' | '@' | '*' | '#' | '?' | '$' | '!' | '-') => {
                w.dynamic = true;
                w.text.push('$');
                self.i += 1;
                self.name(w);
            }
            _ => { w.text.push('$'); self.i += 1; }
        }
        Ok(())
    }

    /// A variable's name, or the one sign that is one.
    fn name(&mut self, w: &mut Word) {
        let first = self.i;
        while let Some(c) = self.peek() {
            if !(c.is_ascii_alphanumeric() || c == '_') { break; }
            w.text.push(c);
            self.i += 1;
        }
        if self.i == first && let Some(c) = self.peek() { w.text.push(c); self.i += 1; }
    }

    fn backticks(&mut self, w: &mut Word) -> R<()> {
        self.i += 1;
        let mut t = String::new();
        loop {
            let c = self.peek().ok_or(Unclear)?;
            self.i += 1;
            match c {
                '`' => break,
                '\\' if matches!(self.peek(), Some('`' | '\\' | '$')) => { t.push(self.c[self.i]); self.i += 1; }
                c => t.push(c),
            }
        }
        let from = self.out.len();
        self.out.extend(parse(&t, Shell::Posix, self.depth + 1)?);
        self.encloses(from);
        (w.dynamic, w.hidden) = (true, true);
        Ok(())
    }

    fn redirect(&mut self, cur: &mut Simple) -> R<()> {
        let out = self.peek() == Some('>');
        if self.at(1) == Some('(') {
            self.i += 2;
            self.subshell(false)?;
            cur.words.push(Word::unknown());
            return Ok(());
        }
        if self.starts("<<<") {
            self.i += 3;
            cur.input = Some(self.target()?);
            return Ok(());
        }
        if self.starts("<<") {
            self.i += 2;
            let tabs = self.peek() == Some('-');
            if tabs { self.i += 1; }
            let end = self.target()?;
            if end.dynamic { return Err(Unclear); }
            self.docs.push(Doc { id: self.next_doc, end: end.text, tabs, literal: end.quoted });
            cur.doc = Some(self.next_doc);
            self.next_doc += 1;
            return Ok(());
        }
        self.i += 1;
        let stream = self.peek() == Some('&');
        if matches!(self.peek(), Some('>' | '&' | '|')) { self.i += 1; }
        let to = self.target()?;
        if stream && !to.text.is_empty() && to.text.chars().all(|c| c.is_ascii_digit() || c == '-') { return Ok(()); }
        if out { cur.writes.push(to) } else { cur.reads.push(to) }
        Ok(())
    }

    fn target(&mut self) -> R<Word> {
        while matches!(self.peek(), Some(' ' | '\t')) { self.i += 1; }
        let w = self.posix_word()?;
        if w == Word::default() { Err(Unclear) } else { Ok(w) }
    }

    fn here_documents(&mut self) -> R<()> {
        for d in std::mem::take(&mut self.docs) {
            let mut body = String::new();
            loop {
                if self.i >= self.c.len() { return Err(Unclear); }
                let from = self.i;
                self.skip_line();
                let line: String = self.c[from..self.i].iter().collect();
                self.i += 1;
                if (if d.tabs { line.trim_start_matches('\t') } else { &line }) == d.end { break; }
                body.push_str(&line);
                body.push('\n');
            }
            if !d.literal && (body.contains("$(") || body.contains('`')) { return Err(Unclear); }
            let dynamic = !d.literal && body.contains('$');
            if let Some(s) = self.out.iter_mut().find(|s| s.doc == Some(d.id)) { s.input = Some(Word { text: body, dynamic, quoted: true, ..Word::default() }); }
        }
        self.i = self.i.min(self.c.len());
        Ok(())
    }

    // MARK: PowerShell

    fn power(&mut self, end: Option<char>, piped: bool) -> R<()> {
        let mut cur = Simple::new(Shell::PowerShell);
        cur.piped = piped;
        loop {
            while self.peek().is_some_and(|c| matches!(c, ' ' | '\t' | '\r')) || self.starts("`\n") { self.i += if self.peek() == Some('`') { 2 } else { 1 }; }
            let Some(c) = self.peek() else {
                self.finish(&mut cur);
                return if end.is_some() { Err(Unclear) } else { Ok(()) };
            };
            match c {
                '\n' => { self.i += 1; if !cur.is_empty() { self.finish(&mut cur); } }
                ';' => { self.i += 1; self.finish(&mut cur); }
                '|' => {
                    let or = self.at(1) == Some('|');
                    self.i += if or { 2 } else { 1 };
                    self.finish(&mut cur);
                    cur.piped = !or;
                }
                '&' if self.at(1) == Some('&') => { self.i += 2; self.finish(&mut cur); }
                '&' if cur.words.is_empty() => { self.i += 1; cur.called = true; }
                '&' => { self.i += 1; self.finish(&mut cur); }
                '.' if cur.words.is_empty() && self.at(1).is_some_and(char::is_whitespace) => { self.i += 1; cur.called = true; }
                ')' | '}' if end == Some(c) => { self.i += 1; self.finish(&mut cur); return Ok(()); }
                ')' | '}' => return Err(Unclear),
                '#' => self.skip_line(),
                '<' if self.at(1) == Some('#') => {
                    while self.peek().is_some() && !self.starts("#>") { self.i += 1; }
                    if self.peek().is_none() { return Err(Unclear); }
                    self.i += 2;
                }
                '>' => {
                    self.i += if self.at(1) == Some('>') { 2 } else { 1 };
                    if self.peek() == Some('&') { self.i += 2; continue; }
                    while matches!(self.peek(), Some(' ' | '\t')) { self.i += 1; }
                    let to = self.power_word()?;
                    if to == Word::default() { return Err(Unclear); }
                    cur.writes.push(to);
                }
                _ => {
                    let w = self.power_word()?;
                    if self.peek() == Some('>') && !w.quoted && (w.text == "*" || w.text.chars().all(|c| c.is_ascii_digit())) { continue; }
                    // takes every sign after it as it is
                    if w.text == "--%" { return Err(Unclear); }
                    let block = w.block;
                    cur.words.push(w);
                    if block && is_power_keyword(&cur.words[0].text) { self.finish(&mut cur); }
                }
            }
        }
    }

    fn power_inside(&mut self, close: char) -> R<()> {
        self.i += 1;
        self.deeper()?;
        self.power(Some(close), false)?;
        self.depth -= 1;
        Ok(())
    }

    fn power_word(&mut self) -> R<Word> {
        let mut w = Word::default();
        let from = self.i;
        w.opens = matches!(self.peek(), Some('\'' | '"')) || (self.peek() == Some('@') && matches!(self.at(1), Some('\'' | '"')));
        while let Some(c) = self.peek() {
            match c {
                ' ' | '\t' | '\r' | '\n' | ';' | '|' | '&' | ')' | '}' | '>' => break,
                '(' => { self.power_inside(')')?; (w.dynamic, w.hidden) = (true, true); }
                '{' => { self.power_inside('}')?; w.block = true; }
                '\'' => {
                    self.i += 1;
                    w.quoted = true;
                    loop {
                        let c = self.peek().ok_or(Unclear)?;
                        self.i += 1;
                        if c == '\'' { if self.peek() == Some('\'') { self.i += 1; } else { break; } }
                        w.text.push(c);
                    }
                }
                '"' => {
                    self.i += 1;
                    w.quoted = true;
                    loop {
                        match self.peek().ok_or(Unclear)? {
                            '"' if self.at(1) == Some('"') => { w.text.push('"'); self.i += 2; }
                            '"' => { self.i += 1; break; }
                            '`' => { w.text.push(self.at(1).ok_or(Unclear)?); self.i += 2; }
                            '$' => self.power_dollar(&mut w)?,
                            c => { w.text.push(c); self.i += 1; }
                        }
                    }
                }
                '@' if matches!(self.at(1), Some('\'' | '"')) => {
                    let q = self.c[self.i + 1];
                    self.i += 2;
                    self.skip_line();
                    let close: String = ['\n', q, '@'].iter().collect();
                    let start = self.i;
                    while self.peek().is_some() && !self.starts(&close) { self.i += 1; }
                    if self.peek().is_none() { return Err(Unclear); }
                    let t: String = self.c[start..self.i].iter().collect();
                    if q == '"' { if t.contains("$(") { return Err(Unclear); } w.dynamic |= t.contains('$'); }
                    w.text.push_str(t.trim_start_matches('\n'));
                    w.quoted = true;
                    self.i += 3;
                }
                '@' if self.at(1) == Some('(') => { self.i += 1; w.dynamic = true; }
                // a table keeps its text: -Headers @{ Accept = 'application/json' }
                '@' if self.at(1) == Some('{') => {
                    let from = self.i;
                    self.i += 1;
                    self.power_inside('}')?;
                    w.text.extend(&self.c[from..self.i]);
                    (w.dynamic, w.hidden) = (true, true);
                }
                '`' => { w.text.push(self.at(1).ok_or(Unclear)?); w.quoted = true; self.i += 2; }
                '$' => self.power_dollar(&mut w)?,
                c => {
                    if matches!(c, '*' | '?' | '[') { w.glob = true; }
                    w.text.push(c);
                    self.i += 1;
                }
            }
        }
        if self.i == from { return Err(Unclear); }
        Ok(w)
    }

    fn power_dollar(&mut self, w: &mut Word) -> R<()> {
        match self.at(1) {
            Some('(') => { self.i += 1; self.power_inside(')')?; (w.dynamic, w.hidden) = (true, true); }
            Some('{') => {
                self.i += 1;
                let t = self.bracketed('{', '}')?;
                w.text.push('$');
                w.text.push_str(&t);
                w.dynamic = true;
            }
            Some(c) if c.is_alphanumeric() || matches!(c, '_' | '?' | '$' | '^') => {
                w.dynamic = true;
                w.text.push('$');
                self.i += 1;
                self.name(w);
                // $env:NAME
                if self.peek() == Some(':') && self.at(1).is_some_and(|c| c.is_ascii_alphanumeric() || c == '_') { w.text.push(':'); self.i += 1; self.name(w); }
            }
            _ => { w.text.push('$'); self.i += 1; }
        }
        Ok(())
    }

    // MARK: cmd

    fn cmd(&mut self) -> R<()> {
        let mut cur = Simple::new(Shell::Cmd);
        // where the next word goes: 0 the command, 1 a file written to, 2 one read from
        let mut to = 0;
        loop {
            while matches!(self.peek(), Some(' ' | '\t' | '\r')) { self.i += 1; }
            let Some(c) = self.peek() else {
                if to != 0 { return Err(Unclear); }
                self.finish(&mut cur);
                return Ok(());
            };
            match c {
                '\n' | '(' | ')' => { self.i += 1; self.finish(&mut cur); }
                '&' => { self.i += if self.at(1) == Some('&') { 2 } else { 1 }; self.finish(&mut cur); }
                '|' => {
                    let or = self.at(1) == Some('|');
                    self.i += if or { 2 } else { 1 };
                    self.finish(&mut cur);
                    cur.piped = !or;
                }
                '>' | '<' => {
                    self.i += if self.at(1) == Some('>') { 2 } else { 1 };
                    if self.peek() == Some('&') { self.i += 2; } else { to = if c == '>' { 1 } else { 2 }; }
                }
                _ => {
                    let w = self.cmd_word()?;
                    if matches!(self.peek(), Some('>' | '<')) && !w.quoted && w.text.len() == 1 && w.text.chars().all(|c| c.is_ascii_digit()) { continue; }
                    match std::mem::take(&mut to) { 1 => cur.writes.push(w), 2 => cur.reads.push(w), _ => cur.words.push(w) }
                }
            }
        }
    }

    fn cmd_word(&mut self) -> R<Word> {
        let (mut w, mut quoted) = (Word::default(), false);
        while let Some(c) = self.peek() {
            match c {
                '"' => { quoted = !quoted; w.quoted = true; }
                '\n' if quoted => return Err(Unclear),
                ' ' | '\t' | '\r' | '\n' | '&' | '|' | '<' | '>' | '(' | ')' if !quoted => break,
                '^' if !quoted => {
                    self.i += 1;
                    match self.peek() { None => return Err(Unclear), Some('\n') => {} Some(n) => w.text.push(n) }
                }
                c => {
                    // quotes do not stop a wildcard or a variable here
                    if matches!(c, '*' | '?') { w.glob = true; }
                    if c == '%' || (c == '!' && w.text.contains('!')) { w.dynamic = true; }
                    w.text.push(c);
                }
            }
            self.i += 1;
        }
        if quoted { Err(Unclear) } else { Ok(w) }
    }
}
