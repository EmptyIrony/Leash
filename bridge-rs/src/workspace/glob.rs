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

fn matches_from(tokens: &[Token], text: &[char], ti: usize, si: usize, memo: &mut Vec<Vec<Option<bool>>>) -> bool {
    if let Some(v) = memo[ti][si] { return v; }
    let result = if ti == tokens.len() {
        si == text.len()
    } else {
        match &tokens[ti] {
            Token::Literal(c) => si < text.len() && text[si] == *c && matches_from(tokens, text, ti + 1, si + 1, memo),
            Token::AnyOne => si < text.len() && text[si] != '/' && matches_from(tokens, text, ti + 1, si + 1, memo),
            Token::AnySegment => {
                (si < text.len() && text[si] != '/' && matches_from(tokens, text, ti, si + 1, memo))
                    || matches_from(tokens, text, ti + 1, si, memo)
            }
            Token::AnyDepth => {
                (si < text.len() && matches_from(tokens, text, ti, si + 1, memo))
                    || matches_from(tokens, text, ti + 1, si, memo)
            }
            Token::AnyDirs => {
                if matches_from(tokens, text, ti + 1, si, memo) {
                    true
                } else {
                    match text[si..].iter().position(|&c| c == '/') {
                        Some(offset) => matches_from(tokens, text, ti, si + offset + 1, memo),
                        None => false,
                    }
                }
            }
            Token::Class { negated, ranges } => {
                si < text.len() && text[si] != '/' && class_matches(*negated, ranges, text[si])
                    && matches_from(tokens, text, ti + 1, si + 1, memo)
            }
        }
    };
    memo[ti][si] = Some(result);
    result
}

/// Whether `/`-normalized `path` matches `/`-normalized `pattern`.
pub fn matches(pattern: &str, path: &str) -> bool {
    let tokens = tokenize(pattern);
    let text: Vec<char> = path.replace('\\', "/").chars().collect();
    let mut memo = vec![vec![None; text.len() + 1]; tokens.len() + 1];
    matches_from(&tokens, &text, 0, 0, &mut memo)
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
    }
}
