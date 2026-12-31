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

/// Whether `/`-normalized `path` matches `/`-normalized `pattern`. Bottom-up table (no recursion, so no pattern
/// or path can overflow the stack); inputs far beyond any real path or pattern are refused.
pub fn matches(pattern: &str, path: &str) -> bool {
    if pattern.len() > 1024 || path.len() > 4096 { return false; }
    let tokens = tokenize(pattern);
    let text: Vec<char> = path.replace('\\', "/").chars().collect();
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
        // absurd pattern/path sizes are refused rather than matched recursively
        assert!(!matches(&"a".repeat(2000), "a"));
        assert!(!matches("**", &"a".repeat(5000)));
    }
}
