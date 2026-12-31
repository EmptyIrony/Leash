//! A small zero-dependency regular expression engine for workspace Grep.
//!
//! Supported subset: literals, `.`, `^`, `$`, `*`, `+`, `?`, `{m,n}`, groups
//! (`(...)` and `(?:...)`), alternation (`|`), character classes (`[a-z]`,
//! `[^...]`) and the shorthand classes `\d`, `\w`, `\s` (and negated forms).
//! Patterns are searched as substrings of one line at a time.

#[derive(Clone, Debug)]
enum ClassItem {
    Char(char),
    Range(char, char),
    Digit,
    Word,
    Space,
}

#[derive(Clone, Debug)]
struct CharClass {
    negated: bool,
    items: Vec<ClassItem>,
}

fn lower(c: char) -> char { c.to_lowercase().next().unwrap_or(c) }

fn is_word_char(c: char) -> bool { c.is_alphanumeric() || c == '_' }

impl CharClass {
    fn matches(&self, c: char, case_insensitive: bool) -> bool {
        let lc = if case_insensitive { lower(c) } else { c };
        let inside = self.items.iter().any(|item| match item {
            ClassItem::Char(x) => {
                let lx = if case_insensitive { lower(*x) } else { *x };
                lc == lx
            }
            ClassItem::Range(lo, hi) => {
                if c >= *lo && c <= *hi {
                    true
                } else if case_insensitive {
                    c.to_lowercase().any(|x| x >= *lo && x <= *hi)
                        || c.to_uppercase().any(|x| x >= *lo && x <= *hi)
                } else {
                    false
                }
            }
            ClassItem::Digit => c.is_ascii_digit(),
            ClassItem::Word => is_word_char(c),
            ClassItem::Space => c.is_whitespace(),
        });
        inside != self.negated
    }
}

#[derive(Clone, Debug)]
enum Node {
    Empty,
    Char(char),
    Any,
    Class(CharClass),
    Start,
    End,
    WordBoundary(bool),
    Seq(Vec<Node>),
    Alt(Vec<Node>),
    Repeat(Box<Node>, usize, Option<usize>),
}

struct Parser {
    chars: Vec<char>,
    pos: usize,
    depth: usize,
}

/// Deepest nesting of groups a pattern may use (keeps the recursive parser well inside the stack).
const MAX_DEPTH: usize = 64;
/// Most instructions a compiled pattern may have (keeps repetition such as `((a{1000}){1000}){1000}` bounded).
const MAX_INSTRUCTIONS: usize = 100_000;

impl Parser {
    fn new(pattern: &str) -> Parser {
        Parser { chars: pattern.chars().collect(), pos: 0, depth: 0 }
    }

    fn peek(&self) -> Option<char> { self.chars.get(self.pos).copied() }
    fn next(&mut self) -> Option<char> {
        let c = self.peek()?;
        self.pos += 1;
        Some(c)
    }

    fn parse(mut self) -> Result<Node, String> {
        if self.chars.is_empty() { return Err("pattern must not be empty".into()); }
        let node = self.parse_alt()?;
        if self.pos != self.chars.len() {
            return Err(format!("unexpected character '{}' at position {}", self.chars[self.pos], self.pos + 1));
        }
        Ok(node)
    }

    fn parse_alt(&mut self) -> Result<Node, String> {
        let mut alts = vec![self.parse_seq()?];
        while self.peek() == Some('|') {
            self.pos += 1;
            alts.push(self.parse_seq()?);
        }
        Ok(if alts.len() == 1 { alts.remove(0) } else { Node::Alt(alts) })
    }

    fn parse_seq(&mut self) -> Result<Node, String> {
        let mut nodes = Vec::new();
        while let Some(c) = self.peek() {
            if c == ')' || c == '|' { break; }
            let atom = self.parse_atom()?;
            nodes.push(self.parse_quantifier(atom)?);
        }
        Ok(match nodes.len() {
            0 => Node::Empty,
            1 => nodes.remove(0),
            _ => Node::Seq(nodes),
        })
    }

    fn parse_atom(&mut self) -> Result<Node, String> {
        let c = self.next().ok_or_else(|| "unexpected end of pattern".to_string())?;
        match c {
            '(' => {
                if self.peek() == Some('?') {
                    self.pos += 1;
                    if self.peek() == Some(':') {
                        self.pos += 1;
                    } else {
                        return Err("unsupported group flag; use (...) or (?:...)".into());
                    }
                }
                self.depth += 1;
                if self.depth > MAX_DEPTH { return Err("pattern is nested too deeply".into()); }
                let node = self.parse_alt()?;
                self.depth -= 1;
                if self.next() != Some(')') { return Err("unclosed group: missing ')'".into()); }
                Ok(node)
            }
            '[' => self.parse_class(),
            '.' => Ok(Node::Any),
            '^' => Ok(Node::Start),
            '$' => Ok(Node::End),
            '\\' => self.parse_escape_atom(),
            '*' | '+' | '?' => Err(format!("nothing to repeat before '{}'", c)),
            ')' => Err("unmatched ')'".into()),
            _ => Ok(Node::Char(c)),
        }
    }

    fn parse_escape_atom(&mut self) -> Result<Node, String> {
        let c = self.next().ok_or_else(|| "trailing backslash in pattern".to_string())?;
        Ok(match c {
            'd' => Node::Class(CharClass { negated: false, items: vec![ClassItem::Digit] }),
            'w' => Node::Class(CharClass { negated: false, items: vec![ClassItem::Word] }),
            's' => Node::Class(CharClass { negated: false, items: vec![ClassItem::Space] }),
            'D' => Node::Class(CharClass { negated: true, items: vec![ClassItem::Digit] }),
            'W' => Node::Class(CharClass { negated: true, items: vec![ClassItem::Word] }),
            'S' => Node::Class(CharClass { negated: true, items: vec![ClassItem::Space] }),
            'b' => Node::WordBoundary(true),
            'B' => Node::WordBoundary(false),
            'n' => Node::Char('\n'),
            't' => Node::Char('\t'),
            'r' => Node::Char('\r'),
            other => Node::Char(other),
        })
    }

    fn parse_class_item(&mut self) -> Result<ClassItem, String> {
        let c = self.next().ok_or_else(|| "unterminated character class".to_string())?;
        if c == '\\' {
            let e = self.next().ok_or_else(|| "unterminated character class".to_string())?;
            return match e {
                'd' => Ok(ClassItem::Digit),
                'w' => Ok(ClassItem::Word),
                's' => Ok(ClassItem::Space),
                'n' => Ok(ClassItem::Char('\n')),
                't' => Ok(ClassItem::Char('\t')),
                'r' => Ok(ClassItem::Char('\r')),
                'D' | 'W' | 'S' => Err(format!("negated shorthand \\{} is not supported inside [...]", e)),
                other => Ok(ClassItem::Char(other)),
            };
        }
        Ok(ClassItem::Char(c))
    }

    fn parse_class(&mut self) -> Result<Node, String> {
        let negated = match self.peek() {
            Some('^') => { self.pos += 1; true }
            _ => false,
        };
        let mut items = Vec::new();
        let mut first = true;
        loop {
            let c = self.peek().ok_or_else(|| "unterminated character class: missing ']'".to_string())?;
            if c == ']' && !first {
                self.pos += 1;
                break;
            }
            first = false;
            let item = self.parse_class_item()?;
            if let ClassItem::Char(a) = item {
                if self.peek() == Some('-') && self.chars.get(self.pos + 1).is_some_and(|&x| x != ']') {
                    self.pos += 1;
                    let end = self.parse_class_item()?;
                    if let ClassItem::Char(b) = end {
                        items.push(ClassItem::Range(a.min(b), a.max(b)));
                        continue;
                    }
                    items.push(ClassItem::Char(a));
                    items.push(ClassItem::Char('-'));
                    items.push(end);
                    continue;
                }
            }
            items.push(item);
        }
        Ok(Node::Class(CharClass { negated, items }))
    }

    fn parse_quantifier(&mut self, atom: Node) -> Result<Node, String> {
        let quant = match self.peek() {
            Some('*') => { self.pos += 1; Some((0, None)) }
            Some('+') => { self.pos += 1; Some((1, None)) }
            Some('?') => { self.pos += 1; Some((0, Some(1))) }
            Some('{') => self.parse_brace_quantifier()?,
            _ => None,
        };
        let Some((min, max)) = quant else { return Ok(atom); };
        // A trailing '?' makes a quantifier lazy; greedy and lazy accept the same language.
        if self.peek() == Some('?') { self.pos += 1; }
        Ok(Node::Repeat(Box::new(atom), min, max))
    }

    fn parse_brace_quantifier(&mut self) -> Result<Option<(usize, Option<usize>)>, String> {
        let start = self.pos;
        self.pos += 1; // '{'
        let read_num = |p: &mut Self| -> Option<usize> {
            let begin = p.pos;
            while p.peek().is_some_and(|c| c.is_ascii_digit()) { p.pos += 1; }
            if p.pos == begin { return None; }
            p.chars[begin..p.pos].iter().copied().collect::<String>().parse().ok()
        };
        let Some(min) = read_num(self) else { self.pos = start; return Ok(None); };
        let max = match self.peek() {
            Some('}') => { self.pos += 1; Some(min) }
            Some(',') => {
                self.pos += 1;
                if self.peek() == Some('}') { self.pos += 1; None }
                else {
                    let Some(n) = read_num(self) else { self.pos = start; return Ok(None); };
                    if self.peek() != Some('}') { self.pos = start; return Ok(None); }
                    self.pos += 1;
                    Some(n)
                }
            }
            _ => { self.pos = start; return Ok(None); }
        };
        if min > 1000 || max.is_some_and(|n| n > 1000) {
            return Err("repetition bound is too large (maximum 1000)".into());
        }
        if max.is_some_and(|n| n < min) {
            return Err("invalid repetition bounds".into());
        }
        Ok(Some((min, max)))
    }
}

#[derive(Clone, Debug)]
enum CharMatcher {
    Char(char),
    Any,
    Class(CharClass),
}

impl CharMatcher {
    fn matches(&self, c: char, ci: bool) -> bool {
        match self {
            CharMatcher::Char(x) => {
                if ci { lower(c) == lower(*x) } else { c == *x }
            }
            CharMatcher::Any => c != '\n',
            CharMatcher::Class(cc) => cc.matches(c, ci),
        }
    }
}

#[derive(Clone, Debug)]
enum Inst {
    Char(CharMatcher, usize),
    Split(usize, usize),
    Start(usize),
    End(usize),
    WordBoundary(bool, usize),
    Match,
}

/// Caps total AST compilation steps so empty-group repetitions like `((((){1000}){1000}){1000}){1000}` cannot spin.
const MAX_COMPILE_STEPS: usize = MAX_INSTRUCTIONS * 4;

struct Compiler {
    insts: Vec<Inst>,
    steps: usize,
}

impl Compiler {
    fn new() -> Compiler { Compiler { insts: Vec::new(), steps: 0 } }

    /// Every instruction emitted goes through here, so the hard cap also holds inside
    /// repetition loops (not only on entry to `compile`).
    fn emit(&mut self, inst: Inst) -> Result<usize, String> {
        if self.insts.len() >= MAX_INSTRUCTIONS { return Err("pattern is too complex".into()); }
        let i = self.insts.len();
        self.insts.push(inst);
        Ok(i)
    }

    fn compile(&mut self, node: &Node, next: usize) -> Result<usize, String> {
        self.steps = self.steps.saturating_add(1);
        if self.steps > MAX_COMPILE_STEPS || self.insts.len() > MAX_INSTRUCTIONS {
            return Err("pattern is too complex".into());
        }
        match node {
            Node::Empty => Ok(next),
            Node::Char(c) => self.emit(Inst::Char(CharMatcher::Char(*c), next)),
            Node::Any => self.emit(Inst::Char(CharMatcher::Any, next)),
            Node::Class(cc) => self.emit(Inst::Char(CharMatcher::Class(cc.clone()), next)),
            Node::Start => self.emit(Inst::Start(next)),
            Node::End => self.emit(Inst::End(next)),
            Node::WordBoundary(want) => self.emit(Inst::WordBoundary(*want, next)),
            Node::Seq(nodes) => {
                let mut cur = next;
                for n in nodes.iter().rev() { cur = self.compile(n, cur)?; }
                Ok(cur)
            }
            Node::Alt(alts) => {
                let mut starts = Vec::with_capacity(alts.len());
                for a in alts { starts.push(self.compile(a, next)?); }
                let Some((&last, rest)) = starts.split_last() else { return Ok(next); };
                let mut cur = last;
                for s in rest.iter().rev() { cur = self.emit(Inst::Split(*s, cur))?; }
                Ok(cur)
            }
            Node::Repeat(inner, min, max) => self.compile_repeat(inner, *min, *max, next),
        }
    }

    fn compile_repeat(&mut self, inner: &Node, min: usize, max: Option<usize>, next: usize) -> Result<usize, String> {
        // Short-circuit repetitions of empty-emitting expressions (e.g. `(?:){1000}`): repeating a no-op is a no-op.
        let before = self.insts.len();
        let probe = self.compile(inner, next)?;
        if probe == next && self.insts.len() == before {
            return Ok(next);
        }
        self.insts.truncate(before);

        let mut cur = match max {
            Some(m) if m == min => next,
            Some(m) => {
                let mut cur = next;
                for _ in 0..(m - min) {
                    let body = self.compile(inner, cur)?;
                    cur = self.emit(Inst::Split(body, cur))?;
                }
                cur
            }
            None => {
                let split = self.emit(Inst::Split(0, 0))?;
                let body = self.compile(inner, split)?;
                self.insts[split] = Inst::Split(body, next);
                split
            }
        };
        for _ in 0..min {
            cur = self.compile(inner, cur)?;
        }
        Ok(cur)
    }
}

/// A compiled regular expression.
#[derive(Clone, Debug)]
pub struct Regex {
    insts: Vec<Inst>,
    start: usize,
    case_insensitive: bool,
}

impl Regex {
    pub fn new(pattern: &str, case_insensitive: bool) -> Result<Regex, String> {
        let ast = Parser::new(pattern).parse()?;
        let mut compiler = Compiler::new();
        let match_idx = compiler.emit(Inst::Match)?;
        let start = compiler.compile(&ast, match_idx)?;
        Ok(Regex { insts: compiler.insts, start, case_insensitive })
    }

    /// Follows Split/Start/End/WordBoundary without recursion and adds the instructions that consume input to `list`.
    /// `seen[pc] == generation` marks a pc already visited for this position (generation is bumped per position).
    #[allow(clippy::too_many_arguments)]
    fn add_thread(&self, list: &mut Vec<usize>, seen: &mut [u32], generation: u32, start_pc: usize, pos: usize, chars: &[char], stack: &mut Vec<usize>) {
        let len = chars.len();
        let at_word_boundary = (pos > 0 && is_word_char(chars[pos - 1])) != (pos < len && is_word_char(chars[pos]));
        stack.clear();
        stack.push(start_pc);
        while let Some(pc) = stack.pop() {
            if pc >= self.insts.len() || seen[pc] == generation { continue; }
            seen[pc] = generation;
            match &self.insts[pc] {
                Inst::Split(a, b) => { stack.push(*b); stack.push(*a); }
                Inst::Start(n) => if pos == 0 { stack.push(*n); },
                Inst::End(n) => if pos == len { stack.push(*n); },
                Inst::WordBoundary(want, n) => if at_word_boundary == *want { stack.push(*n); },
                _ => list.push(pc),
            }
        }
    }

    fn has_match(&self, list: &[usize]) -> bool {
        list.iter().any(|&pc| matches!(self.insts[pc], Inst::Match))
    }

    /// Whether the pattern matches anywhere in `text`.
    #[cfg(test)]
    pub fn is_match(&self, text: &str) -> bool {
        self.is_match_checked(text, || Ok(())).unwrap_or(false)
    }

    /// Like [`is_match`], invoking `check` periodically during scanning (every 256 characters and every 4,096 NFA
    /// transitions) so a long line with a wide pattern honors cancellation and deadlines promptly (PR6 R4).
    pub fn is_match_checked<F: FnMut() -> Result<(), String>>(&self, text: &str, mut check: F) -> Result<bool, String> {
        check()?;
        let chars: Vec<char> = text.chars().collect();
        let mut current = Vec::new();
        let mut next = Vec::new();
        let mut stack: Vec<usize> = Vec::new();
        let mut seen = vec![0u32; self.insts.len()];
        let mut generation = 1u32;
        let mut steps = 0usize;
        self.add_thread(&mut current, &mut seen, generation, self.start, 0, &chars, &mut stack);
        if self.has_match(&current) { return Ok(true); }
        for (pos, &ch) in chars.iter().enumerate() {
            if pos & 255 == 0 {
                check()?;
            }
            next.clear();
            generation = generation.wrapping_add(1);
            if generation == 0 { seen.fill(0); generation = 1; }
            for &pc in &current {
                steps += 1;
                if steps >= 4096 {
                    steps = 0;
                    check()?;
                }
                if let Inst::Char(m, to) = &self.insts[pc] {
                    if m.matches(ch, self.case_insensitive) {
                        self.add_thread(&mut next, &mut seen, generation, *to, pos + 1, &chars, &mut stack);
                    }
                }
            }
            // Unanchored search: every position is also a possible start.
            self.add_thread(&mut next, &mut seen, generation, self.start, pos + 1, &chars, &mut stack);
            if self.has_match(&next) { return Ok(true); }
            std::mem::swap(&mut current, &mut next);
        }
        Ok(false)
    }
}

#[cfg(test)]
mod tests {
    use super::Regex;

    #[test]
    fn literals_anchors_and_wildcards() {
        assert!(Regex::new("main", false).unwrap().is_match("fn main() {"));
        assert!(!Regex::new("main", false).unwrap().is_match("comment"));
        assert!(Regex::new("^fn ", false).unwrap().is_match("fn main()"));
        assert!(!Regex::new("^fn ", false).unwrap().is_match("  fn main()"));
        assert!(Regex::new(";$", false).unwrap().is_match("let x = 1;"));
        assert!(Regex::new("a.c", false).unwrap().is_match("abc"));
        assert!(!Regex::new("a.c", false).unwrap().is_match("ac"));
    }

    #[test]
    fn classes_alternation_repetition_and_case() {
        assert!(Regex::new("fn\\s+main", false).unwrap().is_match("fn    main()"));
        assert!(Regex::new("[a-z]+[0-9]?", false).unwrap().is_match("abc7"));
        assert!(Regex::new("foo|bar", false).unwrap().is_match("xxbarxx"));
        assert!(Regex::new("(ab)+", false).unwrap().is_match("zababz"));
        assert!(Regex::new("a{2,3}", false).unwrap().is_match("xaaa"));
        assert!(!Regex::new("a{2,3}", false).unwrap().is_match("x"));
        assert!(Regex::new("FOO", true).unwrap().is_match("foo"));
        assert!(Regex::new("[A-Z]+", true).unwrap().is_match("abc"));
        assert!(Regex::new("\\d+", false).unwrap().is_match("v2"));
        assert!(Regex::new("^$", false).unwrap().is_match(""));
        assert!(Regex::new("$", false).unwrap().is_match("abc"));
    }

    #[test]
    fn word_boundaries_literal_bang_class_and_cross_case_ranges() {
        // \b / \B word boundary anchors (not literal 'b' / 'B')
        let whole = Regex::new(r"\bfoo\b", false).unwrap();
        assert!(whole.is_match("foo"));
        assert!(whole.is_match("bar foo baz"));
        assert!(whole.is_match("(foo)"));
        assert!(!whole.is_match("foobar"));
        assert!(!whole.is_match("a_foo"));
        assert!(!whole.is_match("bfoob"));
        let non_bound = Regex::new(r"\Bfoo\B", false).unwrap();
        assert!(non_bound.is_match("xfooy"));
        assert!(!non_bound.is_match("foo"));
        assert!(Regex::new(r"\B", false).unwrap().is_match(""));
        assert!(!Regex::new(r"\b", false).unwrap().is_match(""));
        // [!...] is a literal '!' in regex character classes (only [^...] negates)
        let punct = Regex::new("[!?:]", false).unwrap();
        assert!(punct.is_match("!"));
        assert!(punct.is_match("?"));
        assert!(!punct.is_match("abc"));
        assert!(Regex::new("[^a]", false).unwrap().is_match("b"));
        assert!(!Regex::new("[^a]", false).unwrap().is_match("a"));
        // Case-insensitive range spanning ASCII uppercase..lowercase ([Z-a] includes '_')
        let span = Regex::new("[Z-a]", true).unwrap();
        assert!(span.is_match("_"));
        assert!(span.is_match("z"));
        assert!(span.is_match("A"));
        assert!(!span.is_match("m"));
    }

    #[test]
    fn invalid_patterns_report_errors() {
        assert!(Regex::new("(", false).is_err());
        assert!(Regex::new("[abc", false).is_err());
        assert!(Regex::new("*abc", false).is_err());
        assert!(Regex::new("abc\\", false).is_err());
        assert!(Regex::new("", false).is_err());
    }

    #[test]
    fn pathological_patterns_are_refused_instead_of_exhausting_the_stack() {
        let deep = "(".repeat(200) + "a" + &")".repeat(200);
        assert!(Regex::new(&deep, false).unwrap_err().contains("nested too deeply"));
        let huge = "((((a{100}){100}){100}){100})";
        assert!(Regex::new(huge, false).unwrap_err().contains("too complex"));
        // a long alternation still compiles and matches without recursion
        let many = (0..500).map(|i| format!("w{}", i)).collect::<Vec<_>>().join("|");
        assert!(Regex::new(&many, false).unwrap().is_match("xx w499 yy"));
    }
}
