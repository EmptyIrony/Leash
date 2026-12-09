//! A small JSON value that behaves like JavaScript's: objects keep insertion order, numbers are f64 and print the
//! way `JSON.stringify` prints them. The bridge mostly passes ACP payloads through untouched, so fields it doesn't
//! know survive a round trip.

use std::fmt::Write as _;

#[derive(Clone, Debug, Default, PartialEq)]
pub enum Value {
    #[default]
    Null,
    Bool(bool),
    Number(f64),
    String(String),
    Array(Vec<Value>),
    Object(Map),
}

pub static NULL: Value = Value::Null;

/// Insertion-ordered object. Lookups are linear: bridge objects are small.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Map(Vec<(String, Value)>);

impl Map {
    pub fn new() -> Self { Map(Vec::new()) }
    pub fn get(&self, k: &str) -> Option<&Value> { self.0.iter().find(|(x, _)| x == k).map(|(_, v)| v) }
    pub fn get_mut(&mut self, k: &str) -> Option<&mut Value> { self.0.iter_mut().find(|(x, _)| x == k).map(|(_, v)| v) }
    pub fn contains_key(&self, k: &str) -> bool { self.0.iter().any(|(x, _)| x == k) }
    /// Like `o[k] = v`: an existing key keeps its place.
    pub fn insert(&mut self, k: impl Into<String>, v: impl Into<Value>) {
        let k = k.into();
        let v = v.into();
        if let Some(slot) = self.get_mut(&k) { *slot = v; } else { self.0.push((k, v)); }
    }
    pub fn remove(&mut self, k: &str) -> Option<Value> {
        let i = self.0.iter().position(|(x, _)| x == k)?;
        Some(self.0.remove(i).1)
    }
    pub fn iter(&self) -> impl Iterator<Item = (&String, &Value)> { self.0.iter().map(|(k, v)| (k, v)) }
    pub fn iter_mut(&mut self) -> impl Iterator<Item = (&String, &mut Value)> { self.0.iter_mut().map(|(k, v)| (&*k, v)) }
    pub fn keys(&self) -> impl Iterator<Item = &String> { self.0.iter().map(|(k, _)| k) }
    pub fn values(&self) -> impl Iterator<Item = &Value> { self.0.iter().map(|(_, v)| v) }
    pub fn len(&self) -> usize { self.0.len() }
    pub fn is_empty(&self) -> bool { self.0.is_empty() }
    /// `{...a, ...b}`: b's keys overwrite in place, new ones go to the end.
    pub fn extend(&mut self, other: &Map) { for (k, v) in other.iter() { self.insert(k.clone(), v.clone()); } }
    pub fn retain(&mut self, mut f: impl FnMut(&str, &Value) -> bool) { self.0.retain(|(k, v)| f(k, v)); }
}

impl IntoIterator for Map {
    type Item = (String, Value);
    type IntoIter = std::vec::IntoIter<(String, Value)>;
    fn into_iter(self) -> Self::IntoIter { self.0.into_iter() }
}

impl FromIterator<(String, Value)> for Map {
    fn from_iter<I: IntoIterator<Item = (String, Value)>>(it: I) -> Self {
        let mut m = Map::new();
        for (k, v) in it { m.insert(k, v); }
        m
    }
}

impl Value {
    pub fn object() -> Value { Value::Object(Map::new()) }
    /// `v?.[k]`: Null when missing or not an object.
    pub fn get(&self, k: &str) -> &Value {
        match self { Value::Object(m) => m.get(k).unwrap_or(&NULL), _ => &NULL }
    }
    /// `v?.[i]` on an array.
    pub fn idx(&self, i: usize) -> &Value {
        match self { Value::Array(a) => a.get(i).unwrap_or(&NULL), _ => &NULL }
    }
    pub fn at(&self, path: &[&str]) -> &Value {
        let mut v = self;
        for k in path { v = v.get(k); }
        v
    }
    pub fn get_mut(&mut self, k: &str) -> Option<&mut Value> {
        match self { Value::Object(m) => m.get_mut(k), _ => None }
    }
    /// Turns this into an object if it isn't one and returns its map.
    pub fn obj_mut(&mut self) -> &mut Map {
        if !matches!(self, Value::Object(_)) { *self = Value::object(); }
        match self { Value::Object(m) => m, _ => unreachable!() }
    }
    pub fn set(&mut self, k: impl Into<String>, v: impl Into<Value>) { self.obj_mut().insert(k, v); }
    pub fn remove(&mut self, k: &str) -> Option<Value> { match self { Value::Object(m) => m.remove(k), _ => None } }
    pub fn has(&self, k: &str) -> bool { matches!(self, Value::Object(m) if m.contains_key(k)) }
    /// Present and not null (`v[k] != null`).
    pub fn has_val(&self, k: &str) -> bool { !self.get(k).is_null() }

    pub fn is_null(&self) -> bool { matches!(self, Value::Null) }
    pub fn is_object(&self) -> bool { matches!(self, Value::Object(_)) }
    pub fn is_array(&self) -> bool { matches!(self, Value::Array(_)) }
    pub fn is_string(&self) -> bool { matches!(self, Value::String(_)) }
    pub fn is_number(&self) -> bool { matches!(self, Value::Number(_)) }
    pub fn is_bool(&self) -> bool { matches!(self, Value::Bool(_)) }
    pub fn as_str(&self) -> Option<&str> { match self { Value::String(s) => Some(s), _ => None } }
    pub fn as_f64(&self) -> Option<f64> { match self { Value::Number(n) => Some(*n), _ => None } }
    pub fn as_i64(&self) -> Option<i64> { self.as_f64().filter(|n| n.is_finite()).map(|n| n as i64) }
    pub fn as_u64(&self) -> Option<u64> { self.as_f64().filter(|n| n.is_finite() && *n >= 0.0).map(|n| n as u64) }
    pub fn as_bool(&self) -> Option<bool> { match self { Value::Bool(b) => Some(*b), _ => None } }
    pub fn as_array(&self) -> Option<&Vec<Value>> { match self { Value::Array(a) => Some(a), _ => None } }
    pub fn as_array_mut(&mut self) -> Option<&mut Vec<Value>> { match self { Value::Array(a) => Some(a), _ => None } }
    pub fn as_object(&self) -> Option<&Map> { match self { Value::Object(m) => Some(m), _ => None } }
    pub fn as_object_mut(&mut self) -> Option<&mut Map> { match self { Value::Object(m) => Some(m), _ => None } }
    /// Array items, or nothing for anything else (`for (const x of v ?? [])`).
    pub fn items(&self) -> &[Value] { match self { Value::Array(a) => a, _ => &[] } }
    /// Strings as they are, `""` for anything else.
    pub fn str_or_empty(&self) -> &str { self.as_str().unwrap_or("") }
    pub fn str_or<'a>(&'a self, d: &'a str) -> &'a str { self.as_str().unwrap_or(d) }

    /// JavaScript truthiness.
    pub fn truthy(&self) -> bool {
        match self {
            Value::Null => false,
            Value::Bool(b) => *b,
            Value::Number(n) => *n != 0.0 && !n.is_nan(),
            Value::String(s) => !s.is_empty(),
            _ => true,
        }
    }
    /// `String(v)` as JavaScript would print it (objects are "[object Object]").
    pub fn to_js_string(&self) -> String {
        match self {
            Value::Null => "null".into(),
            Value::Bool(b) => b.to_string(),
            Value::Number(n) => fmt_number(*n),
            Value::String(s) => s.clone(),
            Value::Array(a) => a.iter().map(|v| if v.is_null() { String::new() } else { v.to_js_string() }).collect::<Vec<_>>().join(","),
            Value::Object(_) => "[object Object]".into(),
        }
    }
    pub fn to_json(&self) -> String { let mut s = String::new(); write_value(&mut s, self); s }
    /// `Buffer.byteLength(JSON.stringify(v))`
    pub fn json_len(&self) -> usize { self.to_json().len() }
    /// Indented like `JSON.stringify(v, null, 2)`.
    pub fn to_json_pretty(&self) -> String { self.to_json_pretty_indent(2) }
    /// JSON.stringify(v, null, width)
    pub fn to_json_pretty_indent(&self, width: usize) -> String { let mut s = String::new(); write_pretty(&mut s, self, 0, width); s }
}

impl std::fmt::Display for Value {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result { f.write_str(&self.to_json()) }
}

// ---------- conversions ----------

impl From<bool> for Value { fn from(b: bool) -> Self { Value::Bool(b) } }
impl From<f64> for Value { fn from(n: f64) -> Self { Value::Number(n) } }
impl From<f32> for Value { fn from(n: f32) -> Self { Value::Number(n as f64) } }
macro_rules! from_int { ($($t:ty),*) => { $(impl From<$t> for Value { fn from(n: $t) -> Self { Value::Number(n as f64) } })* } }
from_int!(i8, i16, i32, i64, isize, u8, u16, u32, u64, usize);
impl From<&str> for Value { fn from(s: &str) -> Self { Value::String(s.to_string()) } }
impl From<String> for Value { fn from(s: String) -> Self { Value::String(s) } }
impl From<&String> for Value { fn from(s: &String) -> Self { Value::String(s.clone()) } }
impl From<Map> for Value { fn from(m: Map) -> Self { Value::Object(m) } }
impl From<&Value> for Value { fn from(v: &Value) -> Self { v.clone() } }
impl<T: Into<Value>> From<Vec<T>> for Value { fn from(v: Vec<T>) -> Self { Value::Array(v.into_iter().map(Into::into).collect()) } }
impl<T: Into<Value>> From<Option<T>> for Value { fn from(v: Option<T>) -> Self { v.map(Into::into).unwrap_or(Value::Null) } }

/// `obj!{"a" => 1, "b" => "x"}` builds an ordered object.
#[macro_export]
macro_rules! obj {
    () => { $crate::json::Value::Object($crate::json::Map::new()) };
    ($($k:expr => $v:expr),+ $(,)?) => {{
        let mut m = $crate::json::Map::new();
        $( m.insert($k, $crate::json::Value::from($v)); )+
        $crate::json::Value::Object(m)
    }};
}

/// `arr![a, b]` builds an array of values.
#[macro_export]
macro_rules! arr {
    () => { $crate::json::Value::Array(Vec::new()) };
    ($($v:expr),+ $(,)?) => { $crate::json::Value::Array(vec![$($crate::json::Value::from($v)),+]) };
}

// ---------- printing ----------

/// A number the way JavaScript's `Number.prototype.toString` writes it.
pub fn fmt_number(n: f64) -> String {
    if n.is_nan() || n.is_infinite() { return "null".into(); }
    if n == 0.0 { return "0".into(); }
    let neg = n < 0.0;
    let a = n.abs();
    // shortest round-trip digits and exponent
    let e = format!("{:e}", a);
    let (mant, exp) = e.split_once('e').unwrap();
    let exp: i32 = exp.parse().unwrap();
    let digits: String = mant.chars().filter(|c| *c != '.').collect();
    let k = digits.len() as i32;
    let n10 = exp + 1;
    let mut s = String::new();
    if neg { s.push('-'); }
    if k <= n10 && n10 <= 21 {
        s.push_str(&digits);
        for _ in 0..(n10 - k) { s.push('0'); }
    } else if 0 < n10 && n10 <= 21 {
        s.push_str(&digits[..n10 as usize]);
        s.push('.');
        s.push_str(&digits[n10 as usize..]);
    } else if -6 < n10 && n10 <= 0 {
        s.push_str("0.");
        for _ in 0..(-n10) { s.push('0'); }
        s.push_str(&digits);
    } else {
        s.push_str(&digits[..1]);
        if k > 1 { s.push('.'); s.push_str(&digits[1..]); }
        s.push('e');
        let e1 = n10 - 1;
        s.push(if e1 >= 0 { '+' } else { '-' });
        s.push_str(&e1.abs().to_string());
    }
    s
}

pub fn write_string(out: &mut String, s: &str) {
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\u{8}' => out.push_str("\\b"),
            '\u{c}' => out.push_str("\\f"),
            c if (c as u32) < 0x20 => { let _ = write!(out, "\\u{:04x}", c as u32); }
            c => out.push(c),
        }
    }
    out.push('"');
}

fn write_value(out: &mut String, v: &Value) {
    match v {
        Value::Null => out.push_str("null"),
        Value::Bool(b) => out.push_str(if *b { "true" } else { "false" }),
        Value::Number(n) => out.push_str(&fmt_number(*n)),
        Value::String(s) => write_string(out, s),
        Value::Array(a) => {
            out.push('[');
            for (i, x) in a.iter().enumerate() { if i > 0 { out.push(','); } write_value(out, x); }
            out.push(']');
        }
        Value::Object(m) => {
            out.push('{');
            for (i, (k, x)) in m.iter().enumerate() {
                if i > 0 { out.push(','); }
                write_string(out, k);
                out.push(':');
                write_value(out, x);
            }
            out.push('}');
        }
    }
}

fn write_pretty(out: &mut String, v: &Value, ind: usize, w: usize) {
    let pad = |out: &mut String, n: usize| for _ in 0..n * w { out.push(' '); };
    match v {
        Value::Array(a) if !a.is_empty() => {
            out.push_str("[\n");
            for (i, x) in a.iter().enumerate() {
                pad(out, ind + 1); write_pretty(out, x, ind + 1, w);
                if i + 1 < a.len() { out.push(','); }
                out.push('\n');
            }
            pad(out, ind); out.push(']');
        }
        Value::Object(m) if !m.is_empty() => {
            out.push_str("{\n");
            for (i, (k, x)) in m.iter().enumerate() {
                pad(out, ind + 1); write_string(out, k); out.push_str(": "); write_pretty(out, x, ind + 1, w);
                if i + 1 < m.len() { out.push(','); }
                out.push('\n');
            }
            pad(out, ind); out.push('}');
        }
        _ => write_value(out, v),
    }
}

// ---------- parsing ----------

#[derive(Debug, Clone)]
pub struct ParseError(pub String);
impl std::fmt::Display for ParseError { fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result { f.write_str(&self.0) } }
impl std::error::Error for ParseError {}

pub fn parse(s: &str) -> Result<Value, ParseError> {
    let mut p = Parser { b: s.as_bytes(), i: 0, s, depth: 0 };
    p.ws();
    let v = p.value()?;
    p.ws();
    if p.i != p.b.len() { return Err(p.err("Unexpected non-whitespace character after JSON")); }
    Ok(v)
}

struct Parser<'a> { b: &'a [u8], i: usize, s: &'a str, depth: usize }

impl<'a> Parser<'a> {
    fn err(&self, m: &str) -> ParseError { ParseError(format!("{} at position {}", m, self.i)) }
    fn ws(&mut self) { while self.i < self.b.len() && matches!(self.b[self.i], b' ' | b'\t' | b'\n' | b'\r') { self.i += 1; } }
    fn value(&mut self) -> Result<Value, ParseError> {
        if self.i >= self.b.len() { return Err(self.err("Unexpected end of JSON input")); }
        match self.b[self.i] {
            b'{' => self.object(),
            b'[' => self.array(),
            b'"' => Ok(Value::String(self.string()?)),
            b't' => self.lit("true", Value::Bool(true)),
            b'f' => self.lit("false", Value::Bool(false)),
            b'n' => self.lit("null", Value::Null),
            b'-' | b'0'..=b'9' => self.number(),
            _ => Err(self.err("Unexpected token")),
        }
    }
    fn lit(&mut self, w: &str, v: Value) -> Result<Value, ParseError> {
        if self.b[self.i..].starts_with(w.as_bytes()) { self.i += w.len(); Ok(v) } else { Err(self.err("Unexpected token")) }
    }
    fn number(&mut self) -> Result<Value, ParseError> {
        let st = self.i;
        if self.b[self.i] == b'-' { self.i += 1; }
        let d0 = self.i;
        while self.i < self.b.len() && self.b[self.i].is_ascii_digit() { self.i += 1; }
        if self.i == d0 || (self.b[d0] == b'0' && self.i - d0 > 1) { return Err(self.err("Bad number")); }
        if self.i < self.b.len() && self.b[self.i] == b'.' {
            self.i += 1; let f0 = self.i;
            while self.i < self.b.len() && self.b[self.i].is_ascii_digit() { self.i += 1; }
            if self.i == f0 { return Err(self.err("Bad number")); }
        }
        if self.i < self.b.len() && (self.b[self.i] == b'e' || self.b[self.i] == b'E') {
            self.i += 1;
            if self.i < self.b.len() && (self.b[self.i] == b'+' || self.b[self.i] == b'-') { self.i += 1; }
            let e0 = self.i;
            while self.i < self.b.len() && self.b[self.i].is_ascii_digit() { self.i += 1; }
            if self.i == e0 { return Err(self.err("Bad number")); }
        }
        self.s[st..self.i].parse::<f64>().map(Value::Number).map_err(|_| self.err("Bad number"))
    }
    fn hex4(&mut self) -> Result<u32, ParseError> {
        if self.i + 4 > self.b.len() { return Err(self.err("Bad unicode escape")); }
        let h = std::str::from_utf8(&self.b[self.i..self.i + 4]).map_err(|_| self.err("Bad unicode escape"))?;
        let v = u32::from_str_radix(h, 16).map_err(|_| self.err("Bad unicode escape"))?;
        self.i += 4;
        Ok(v)
    }
    fn string(&mut self) -> Result<String, ParseError> {
        self.i += 1;
        let mut out = String::new();
        loop {
            let st = self.i;
            while self.i < self.b.len() && self.b[self.i] != b'"' && self.b[self.i] != b'\\' && self.b[self.i] >= 0x20 { self.i += 1; }
            out.push_str(&self.s[st..self.i]);
            if self.i >= self.b.len() { return Err(self.err("Unterminated string in JSON")); }
            match self.b[self.i] {
                b'"' => { self.i += 1; return Ok(out); }
                b'\\' => {
                    self.i += 1;
                    if self.i >= self.b.len() { return Err(self.err("Bad escape")); }
                    let c = self.b[self.i]; self.i += 1;
                    match c {
                        b'"' => out.push('"'), b'\\' => out.push('\\'), b'/' => out.push('/'),
                        b'b' => out.push('\u{8}'), b'f' => out.push('\u{c}'), b'n' => out.push('\n'),
                        b'r' => out.push('\r'), b't' => out.push('\t'),
                        b'u' => {
                            let mut cp = self.hex4()?;
                            if (0xD800..0xDC00).contains(&cp) {
                                if self.b[self.i..].starts_with(b"\\u") {
                                    let save = self.i;
                                    self.i += 2;
                                    let lo = self.hex4()?;
                                    if (0xDC00..0xE000).contains(&lo) { cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00); }
                                    else { self.i = save; cp = 0xFFFD; }
                                } else { cp = 0xFFFD; }
                            } else if (0xDC00..0xE000).contains(&cp) { cp = 0xFFFD; }
                            out.push(char::from_u32(cp).unwrap_or('\u{FFFD}'));
                        }
                        _ => return Err(self.err("Bad escaped character in JSON")),
                    }
                }
                _ => return Err(self.err("Bad control character in string literal in JSON")),
            }
        }
    }
    fn array(&mut self) -> Result<Value, ParseError> {
        self.depth += 1;
        if self.depth > 2000 { return Err(self.err("Too deeply nested")); }
        self.i += 1; self.ws();
        let mut a = Vec::new();
        if self.i < self.b.len() && self.b[self.i] == b']' { self.i += 1; self.depth -= 1; return Ok(Value::Array(a)); }
        loop {
            self.ws(); a.push(self.value()?); self.ws();
            if self.i >= self.b.len() { return Err(self.err("Unexpected end of JSON input")); }
            match self.b[self.i] { b',' => self.i += 1, b']' => { self.i += 1; break; } _ => return Err(self.err("Expected ',' or ']'")) }
        }
        self.depth -= 1;
        Ok(Value::Array(a))
    }
    fn object(&mut self) -> Result<Value, ParseError> {
        self.depth += 1;
        if self.depth > 2000 { return Err(self.err("Too deeply nested")); }
        self.i += 1; self.ws();
        let mut m = Map::new();
        if self.i < self.b.len() && self.b[self.i] == b'}' { self.i += 1; self.depth -= 1; return Ok(Value::Object(m)); }
        loop {
            self.ws();
            if self.i >= self.b.len() || self.b[self.i] != b'"' { return Err(self.err("Expected property name")); }
            let k = self.string()?;
            self.ws();
            if self.i >= self.b.len() || self.b[self.i] != b':' { return Err(self.err("Expected ':'")); }
            self.i += 1; self.ws();
            let v = self.value()?;
            m.insert(k, v);
            self.ws();
            if self.i >= self.b.len() { return Err(self.err("Unexpected end of JSON input")); }
            match self.b[self.i] { b',' => self.i += 1, b'}' => { self.i += 1; break; } _ => return Err(self.err("Expected ',' or '}'")) }
        }
        self.depth -= 1;
        Ok(Value::Object(m))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn numbers_print_like_js() {
        for (n, s) in [(1.0, "1"), (0.5, "0.5"), (-3.25, "-3.25"), (1e21, "1e+21"), (1e20, "100000000000000000000"), (1e-7, "1e-7"), (0.000001, "0.000001"), (123456789.125, "123456789.125"), (1.5e-10, "1.5e-10"), (2.0f64.powi(53), "9007199254740992")] {
            assert_eq!(fmt_number(n), s);
        }
    }
    #[test]
    fn round_trip_keeps_order_and_escapes() {
        let s = r#"{"b":1,"a":[true,null,"x\n\u0001é😀"],"c":{"z":0.1}}"#;
        let v = parse(s).unwrap();
        assert_eq!(v.to_json(), r#"{"b":1,"a":[true,null,"x\n\u0001é😀"],"c":{"z":0.1}}"#);
        assert_eq!(parse(r#""😀""#).unwrap().as_str(), Some("😀"));
        assert!(parse("{").is_err());
        assert!(parse("[1,]").is_err());
    }
}
