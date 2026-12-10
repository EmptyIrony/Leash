//! JavaScript string semantics the bridge's texts depend on: lengths and slices count UTF-16 code units.

/// `s.length`
pub fn js_len(s: &str) -> usize { s.chars().map(char::len_utf16).sum() }

/// Byte offset of UTF-16 index `i` (clamped to the end; a cut inside a surrogate pair goes before the character).
fn byte_at(s: &str, i: usize) -> usize {
    let mut n = 0;
    for (b, c) in s.char_indices() {
        if n + c.len_utf16() > i { return b; }
        n += c.len_utf16();
    }
    s.len()
}

/// `s.slice(start, end)` for non-negative indices.
pub fn js_slice(s: &str, start: usize, end: Option<usize>) -> &str {
    let a = byte_at(s, start);
    let b = end.map(|e| byte_at(s, e)).unwrap_or(s.len());
    if b <= a { "" } else { &s[a..b] }
}

/// `s.slice(-n)`
pub fn js_tail(s: &str, n: usize) -> &str {
    let len = js_len(s);
    js_slice(s, len.saturating_sub(n), None)
}

/// JS's whitespace for trim(): Unicode White_Space plus U+FEFF.
pub fn is_js_space(c: char) -> bool { c.is_whitespace() || c == '\u{feff}' }
pub fn js_trim(s: &str) -> &str { s.trim_matches(is_js_space) }

/// `String(x).toLowerCase()`-style first-character upper-casing, as `s.replace(/^./, c => c.toUpperCase())` does.
pub fn upper_first(s: &str) -> String {
    let mut it = s.chars();
    match it.next() {
        Some(c) if c != '\n' && c != '\r' && c != '\u{2028}' && c != '\u{2029}' => c.to_uppercase().chain(it).collect(),
        _ => s.to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn utf16() {
        assert_eq!(js_len("a😀b"), 4);
        assert_eq!(js_slice("a😀b", 0, Some(3)), "a😀");
        assert_eq!(js_slice("a😀b", 3, None), "b");
        assert_eq!(js_tail("hello", 2), "lo");
        assert_eq!(upper_first("ab_c"), "Ab_c");
    }
}

/// String.prototype.localeCompare, near enough for names: case folded first, then as written.
pub fn locale_cmp(a: &str, b: &str) -> std::cmp::Ordering { a.to_lowercase().cmp(&b.to_lowercase()).then_with(|| b.cmp(a)) }
