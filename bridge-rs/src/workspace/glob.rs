//! Small, dependency-free glob matcher for workspace paths.
//!
//! `*` and `?` do not cross `/`; `**` does. A leading or embedded `**/` also
//! matches zero directories (so `**/*.rs` matches `main.rs`).

#[derive(Clone, Debug)]
enum Token {
    Literal(char),
    AnyOne,
    AnySegment,
    AnyDepth,
    /// `**/`: zero or more complete path segments ending in `/`.
    AnyDirs,
    Class { negated: bool, ranges: Vec<(char, char)> },
}

fn push_char_token(tokens: &mut Vec<Token>, c: char) {
    tokens.push(Token::Literal(c));
}

fn parse_class(chars: &[char], start: usize) -> Option<(Token, usize)> {
    // `start` points just past '['.
    let mut i = start;
    let negated = matches!(chars.get(i), Some('!') | Some('^'));
    if negated { i += 1; }
    let mut ranges = Vec::new();
    let mut first = true;
    while i < chars.len() {
        let c = chars[i];
        if c == ']' && !first {
            return Some((Token::Class { negated, ranges }, i + 1));
        }
        first = false;
        if c == '\\' {
            if let Some(&next) = chars.get(i + 1) {
                ranges.push((next, next));
                i += 2;
                continue;
            }
            return None;
        }
        if let Some(&'-') = chars.get(i + 1) {
            if let Some(&end) = chars.get(i + 2).filter(|&&x| x != ']') {
                let lo = c.min(end);
                let hi = c.max(end);
                ranges.push((lo, hi));
                i += 3;
                continue;
            }
        }
        ranges.push((c, c));
        i += 1;
    }
    None
}

fn tokenize(pattern: &str) -> Vec<Token> {
    let chars: Vec<char> = pattern.replace('\\', "/").chars().collect();
    let mut tokens = Vec::new();
    let mut i = 0;
    while i < chars.len() {
        match chars[i] {
            '*' => {
                if chars.get(i + 1) == Some(&'*') {
                    i += 2;
                    while chars.get(i) == Some(&'*') { i += 1; }
                    if chars.get(i) == Some(&'/') {
                        tokens.push(Token::AnyDirs);
                        i += 1;
                    } else {
                        tokens.push(Token::AnyDepth);
                    }
                } else {
                    tokens.push(Token::AnySegment);
                    i += 1;
                }
            }
            '?' => { tokens.push(Token::AnyOne); i += 1; }
            '[' => {
                if let Some((tok, next)) = parse_class(&chars, i + 1) {
                    tokens.push(tok);
                    i = next;
                } else {
                    push_char_token(&mut tokens, '[');
                    i += 1;
                }
            }
            c => { push_char_token(&mut tokens, c); i += 1; }
        }
    }
    tokens
}

fn class_matches(negated: bool, ranges: &[(char, char)], c: char) -> bool {
    let inside = ranges.iter().any(|&(lo, hi)| c >= lo && c <= hi);
    inside != negated
}

const MAX_BRACE_EXPANSIONS: usize = 64;
const MAX_BRACE_DEPTH: usize = 8;

/// Expands bash-style brace alternatives (`**/*.{ts,tsx}`, `src/{a,{b,c}}.rs`) into concrete patterns.
/// Braces without a top-level comma or without a matching `}` stay literal. Returns `Err` if expansion
/// exceeds `MAX_BRACE_EXPANSIONS` or `MAX_BRACE_DEPTH` so pathological patterns cannot blow up memory.
pub fn expand_braces(pattern: &str) -> Result<Vec<String>, String> {
    expand_braces_depth(pattern, 0)
}

fn expand_braces_depth(pattern: &str, depth: usize) -> Result<Vec<String>, String> {
    if depth > MAX_BRACE_DEPTH {
        return Err("glob brace nesting is too deep".into());
    }
    let bytes = pattern.as_bytes();
    let mut i = 0;
    let mut in_class = false;
    while i < bytes.len() {
        match bytes[i] {
            b'\\' => { i += 2; continue; }
            b'[' if !in_class => in_class = true,
            b']' if in_class => in_class = false,
            b'{' if !in_class => {
                // Find the matching '}' and top-level ',' positions inside this brace group.
                let mut j = i + 1;
                let mut brace_depth = 1usize;
                let mut inner_class = false;
                let mut commas = Vec::new();
                while j < bytes.len() && brace_depth > 0 {
                    match bytes[j] {
                        b'\\' => { j += 2; continue; }
                        b'[' if !inner_class => inner_class = true,
                        b']' if inner_class => inner_class = false,
                        b'{' if !inner_class => brace_depth += 1,
                        b'}' if !inner_class => {
                            brace_depth -= 1;
                            if brace_depth == 0 { break; }
                        }
                        b',' if !inner_class && brace_depth == 1 => commas.push(j),
                        _ => {}
                    }
                    j += 1;
                }
                if brace_depth == 0 && !commas.is_empty() {
                    let prefix = &pattern[..i];
                    let suffix_expanded = expand_braces_depth(&pattern[j + 1..], depth + 1)?;
                    let mut alts = Vec::with_capacity(commas.len() + 1);
                    let mut start = i + 1;
                    for c in commas {
                        alts.push(&pattern[start..c]);
                        start = c + 1;
                    }
                    alts.push(&pattern[start..j]);
                    let mut out = Vec::new();
                    for alt in alts {
                        let alt_expanded = expand_braces_depth(alt, depth + 1)?;
                        for a in &alt_expanded {
                            for s in &suffix_expanded {
                                if out.len() >= MAX_BRACE_EXPANSIONS {
                                    return Err(format!("glob brace expansion exceeds {} patterns", MAX_BRACE_EXPANSIONS));
                                }
                                let mut combined = String::with_capacity(prefix.len() + a.len() + s.len());
                                combined.push_str(prefix);
                                combined.push_str(a);
                                combined.push_str(s);
                                out.push(combined);
                            }
                        }
                    }
                    return Ok(out);
                }
            }
            _ => {}
        }
        i += 1;
    }
    Ok(vec![pattern.to_string()])
}

/// Pre-compiled glob matcher (supports `*`, `?`, `**`, `[...]`, and `{a,b}` brace expansion).
pub struct CompiledGlob {
    variants: Vec<Vec<Token>>,
}

impl CompiledGlob {
    pub fn new(pattern: &str) -> Result<Self, String> {
        if pattern.len() > 1024 {
            return Err("glob pattern is too long".into());
        }
        let expanded = expand_braces(pattern)?;
        let variants = expanded.iter().map(|p| tokenize(p)).collect();
        Ok(CompiledGlob { variants })
    }

    pub fn matches(&self, path: &str) -> bool {
        if path.len() > 4096 { return false; }
        let text: Vec<char> = path.replace('\\', "/").chars().collect();
        self.variants.iter().any(|tokens| matches_tokens(tokens, &text))
    }
}

fn matches_tokens(tokens: &[Token], text: &[char]) -> bool {
    let (nt, ns) = (tokens.len(), text.len());
    // dp[ti][si]: tokens[ti..] matches text[si..]; every dependency is in row ti + 1 or a later column of row ti
    let mut dp = vec![vec![false; ns + 1]; nt + 1];
    dp[nt][ns] = true;
    for ti in (0..nt).rev() {
        for si in (0..=ns).rev() {
            dp[ti][si] = match &tokens[ti] {
                Token::Literal(c) => si < ns && text[si] == *c && dp[ti + 1][si + 1],
                Token::AnyOne => si < ns && text[si] != '/' && dp[ti + 1][si + 1],
                Token::AnySegment => (si < ns && text[si] != '/' && dp[ti][si + 1]) || dp[ti + 1][si],
                Token::AnyDepth => (si < ns && dp[ti][si + 1]) || dp[ti + 1][si],
                Token::AnyDirs => {
                    if dp[ti + 1][si] {
                        true
                    } else {
                        match text[si..].iter().position(|&c| c == '/') {
                            Some(offset) => dp[ti][si + offset + 1],
                            None => false,
                        }
                    }
                }
                Token::Class { negated, ranges } => {
                    si < ns && text[si] != '/' && class_matches(*negated, ranges, text[si]) && dp[ti + 1][si + 1]
                }
            };
        }
    }
    dp[0][0]
}

/// Whether `/`-normalized `path` matches `/`-normalized `pattern`. Bottom-up table (no recursion, so no pattern
/// or path can overflow the stack); inputs far beyond any real path or pattern are refused.
#[cfg(test)]
pub fn matches(pattern: &str, path: &str) -> bool {
    CompiledGlob::new(pattern).is_ok_and(|g| g.matches(path))
}

#[cfg(test)]
mod tests {
    use super::matches;

    #[test]
    fn basic_and_double_star_patterns() {
        assert!(matches("*.rs", "main.rs"));
        assert!(!matches("*.rs", "src/main.rs"));
        assert!(matches("**/*.rs", "main.rs"));
        assert!(matches("**/*.rs", "src/main.rs"));
        assert!(matches("**/*.rs", "src/nested/main.rs"));
        assert!(!matches("**/*.rs", "src/main.ts"));
        assert!(matches("a/**/b", "a/b"));
        assert!(matches("a/**/b", "a/x/b"));
        assert!(!matches("a/**/b", "a/xb"));
        assert!(matches("src/**/test?.rs", "src/test1.rs"));
        assert!(matches("src/**/test?.rs", "src/a/b/testx.rs"));
        assert!(!matches("src/**/test?.rs", "src/test12.rs"));
        assert!(matches("src/[ab].rs", "src/a.rs"));
        assert!(!matches("src/[ab].rs", "src/c.rs"));
        assert!(matches("src/file[0-9].txt", "src/file7.txt"));
        // brace expansion (PR6 S7)
        assert!(matches("**/*.{ts,tsx}", "src/a.ts"));
        assert!(matches("**/*.{ts,tsx}", "src/b.tsx"));
        assert!(!matches("**/*.{ts,tsx}", "src/c.js"));
        assert!(matches("src/{a,{b,c}}.rs", "src/c.rs"));
        assert!(matches("file{,.bak}", "file"));
        assert!(matches("file{,.bak}", "file.bak"));
        // absurd pattern/path sizes are refused rather than matched recursively
        assert!(!matches(&"a".repeat(2000), "a"));
        assert!(!matches("**", &"a".repeat(5000)));
        assert!(super::CompiledGlob::new("{a,b}{a,b}{a,b}{a,b}{a,b}{a,b}{a,b}").is_err());
    }
}
