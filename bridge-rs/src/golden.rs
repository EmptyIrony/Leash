//! Test helper: fixtures recorded from the Node bridge by tests/golden/gen.mjs.
use crate::json::{self, Value};

pub fn fixture(name: &str) -> Vec<Value> {
    let p = format!("{}/tests/golden/fixtures/{}.json", env!("CARGO_MANIFEST_DIR"), name);
    let s = std::fs::read_to_string(&p).unwrap_or_else(|e| panic!("{}: {} (run tests/golden/gen.mjs)", p, e));
    json::parse(&s).expect("fixture json").items().to_vec()
}

/// Same JSON text, key order included.
#[track_caller]
pub fn same(got: &Value, want: &Value, what: &str) {
    let (g, w) = (got.to_json(), want.to_json());
    if g != w { panic!("{} differs\n got: {}\nwant: {}", what, g, w); }
}
