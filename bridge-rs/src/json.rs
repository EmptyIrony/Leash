//! A small JSON value that behaves like JavaScript's: objects keep insertion order, numbers are f64 and print the
//! way `JSON.stringify` prints them. The bridge mostly passes ACP payloads through untouched, so fields it doesn't
//! know survive a round trip. Parsing and printing are serde_json's; only numbers go through `fmt_number`, so the
//! output matches Node's byte for byte.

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
    pub fn to_json(&self) -> String { write_with(self, JsFormatter(serde_json::ser::CompactFormatter)) }
    /// `Buffer.byteLength(JSON.stringify(v))`
    pub fn json_len(&self) -> usize { self.to_json().len() }
    /// Indented like `JSON.stringify(v, null, 2)`.
    pub fn to_json_pretty(&self) -> String { self.to_json_pretty_indent(2) }
    /// JSON.stringify(v, null, width)
    pub fn to_json_pretty_indent(&self, width: usize) -> String {
        let indent = " ".repeat(width);
        write_with(self, JsFormatter(serde_json::ser::PrettyFormatter::with_indent(indent.as_bytes())))
    }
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

/// Appends `s` as a JSON string literal.
pub fn write_string(out: &mut String, s: &str) { out.push_str(&serde_json::to_string(s).expect("strings always serialize")); }

fn write_with<F: serde_json::ser::Formatter>(v: &Value, f: F) -> String {
    let mut buf = Vec::new();
    serde::Serialize::serialize(v, &mut serde_json::Serializer::with_formatter(&mut buf, f)).expect("values always serialize");
    String::from_utf8(buf).expect("serde_json writes UTF-8")
}

/// serde_json's layout with JavaScript's numbers (`1e+21`, `0.000001`, `-0` as `0`).
struct JsFormatter<F>(F);

macro_rules! delegate {
    ($($name:ident $(($arg:ident: $t:ty))?),* $(,)?) => {$(
        fn $name<W: ?Sized + std::io::Write>(&mut self, w: &mut W $(, $arg: $t)?) -> std::io::Result<()> { self.0.$name(w $(, $arg)?) }
    )*};
}

impl<F: serde_json::ser::Formatter> serde_json::ser::Formatter for JsFormatter<F> {
    fn write_f64<W: ?Sized + std::io::Write>(&mut self, w: &mut W, n: f64) -> std::io::Result<()> { w.write_all(fmt_number(n).as_bytes()) }
    delegate!(begin_array, end_array, begin_array_value(first: bool), end_array_value,
        begin_object, end_object, begin_object_key(first: bool), end_object_key, begin_object_value, end_object_value);
}

impl serde::Serialize for Value {
    fn serialize<S: serde::Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
        use serde::ser::{SerializeMap, SerializeSeq};
        match self {
            Value::Null => s.serialize_unit(),
            Value::Bool(b) => s.serialize_bool(*b),
            Value::Number(n) => s.serialize_f64(*n),
            Value::String(x) => s.serialize_str(x),
            Value::Array(a) => {
                let mut seq = s.serialize_seq(Some(a.len()))?;
                for x in a { seq.serialize_element(x)?; }
                seq.end()
            }
            Value::Object(m) => {
                let mut map = s.serialize_map(Some(m.len()))?;
                for (k, x) in m.iter() { map.serialize_entry(k, x)?; }
                map.end()
            }
        }
    }
}

impl<'de> serde::Deserialize<'de> for Value {
    fn deserialize<D: serde::Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        struct V;
        impl<'de> serde::de::Visitor<'de> for V {
            type Value = Value;
            fn expecting(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result { f.write_str("JSON") }
            fn visit_unit<E>(self) -> Result<Value, E> { Ok(Value::Null) }
            fn visit_none<E>(self) -> Result<Value, E> { Ok(Value::Null) }
            fn visit_some<D: serde::Deserializer<'de>>(self, d: D) -> Result<Value, D::Error> { serde::Deserialize::deserialize(d) }
            fn visit_bool<E>(self, b: bool) -> Result<Value, E> { Ok(Value::Bool(b)) }
            fn visit_i64<E>(self, n: i64) -> Result<Value, E> { Ok(Value::Number(n as f64)) }
            fn visit_u64<E>(self, n: u64) -> Result<Value, E> { Ok(Value::Number(n as f64)) }
            fn visit_f64<E>(self, n: f64) -> Result<Value, E> { Ok(Value::Number(n)) }
            fn visit_str<E>(self, x: &str) -> Result<Value, E> { Ok(Value::String(x.to_string())) }
            fn visit_string<E>(self, x: String) -> Result<Value, E> { Ok(Value::String(x)) }
            fn visit_seq<A: serde::de::SeqAccess<'de>>(self, mut a: A) -> Result<Value, A::Error> {
                let mut v = Vec::with_capacity(a.size_hint().unwrap_or(0));
                while let Some(x) = a.next_element()? { v.push(x); }
                Ok(Value::Array(v))
            }
            /// Repeated keys behave like `JSON.parse`: the last value wins, at the first key's place.
            fn visit_map<A: serde::de::MapAccess<'de>>(self, mut a: A) -> Result<Value, A::Error> {
                let mut m = Map::new();
                while let Some((k, v)) = a.next_entry::<String, Value>()? { m.insert(k, v); }
                Ok(Value::Object(m))
            }
        }
        d.deserialize_any(V)
    }
}

// ---------- parsing ----------

#[derive(Debug, Clone)]
pub struct ParseError(pub String);
impl std::fmt::Display for ParseError { fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result { f.write_str(&self.0) } }
impl std::error::Error for ParseError {}

pub fn parse(s: &str) -> Result<Value, ParseError> { serde_json::from_str(s).map_err(|e| ParseError(e.to_string())) }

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
        assert!(parse("1 2").is_err());
        assert_eq!(parse(r#"{"a":1,"b":2,"a":3}"#).unwrap().to_json(), r#"{"a":3,"b":2}"#);
        assert_eq!(parse("[18446744073709551616,-0,1e-7]").unwrap().to_json(), "[18446744073709552000,0,1e-7]");
    }
    #[test]
    fn pretty_like_js() {
        let v = parse(r#"{"a":[],"b":{},"c":[1,{"d":0.000001}]}"#).unwrap();
        assert_eq!(v.to_json_pretty(), "{\n  \"a\": [],\n  \"b\": {},\n  \"c\": [\n    1,\n    {\n      \"d\": 0.000001\n    }\n  ]\n}");
        assert_eq!(obj! { "x" => 1e21 }.to_json_pretty_indent(1), "{\n \"x\": 1e+21\n}");
    }
}
