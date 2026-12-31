//! The bridge's own wire types: what it sends the apps (pushes, `bridge/*` results) and the params and frames it takes
//! from them, as Rust structs. typeshare generates the Swift (`ios/Leash/Core/Protocol/BridgeProtocol.swift`) and Kotlin
//! (`android/.../core/protocol/BridgeProtocol.kt`) copies from the `#[typeshare]` items here, so a field is named
//! and typed once. ACP content the agents send (`session/update`) is not here: it stays loose JSON on every side.
//!
//! How to add a field (or a type):
//!  1. Add it to the struct here. Optional fields are `Option<T>` with
//!     `#[serde(skip_serializing_if = "Option::is_none")]`: absent on the wire, never `null`. No `#[serde(default)]`
//!     (typeshare would make the field optional on the apps); a field without `Option` is required and the apps
//!     reject a message without it.
//!  2. Integers are `Count` (counts, tokens) or `Millis` (epoch or duration ms), never a bare `u64`/`i64`
//!     (typeshare refuses 64-bit ints); `typeshare.toml` maps them (Swift `Int`/`Double`, Kotlin `Long`).
//!     Maps are `HashMap` to typeshare (a `BTreeMap` field says `#[typeshare(serialized_as = "HashMap<K, V>")]`).
//!     Kinds are unit enums (`"7d"` style renames are fine); no data-carrying enums: one struct per message, and
//!     the apps switch on `op` / method by hand.
//!  3. A new type gets a sample in `fixtures::samples()`.
//!  4. `node tools/gen-protocol.mjs` (needs `typeshare-cli` 1.13.4) regenerates both app copies;
//!     `LEASH_REGEN_FIXTURES=1 cargo test protocol::` rewrites `fixtures/protocol/`. Both app test suites decode
//!     every fixture and must write back the same JSON. Then use the field in the bridge and the apps.
//!
//! ACP content inside a bridge message (an event's `update`, a request's `params`, prompt blocks; see conversation.rs) is
//! not a field: the type's doc names the key, the bridge sets it on the value after `to_value`, and the apps read it as
//! JSON beside the decoded rest, so large or streamed content never goes through serde or Codable whole.
//!
//! The bridge itself still speaks `crate::json::Value`: build the struct, then `to_value` (field order kept). State the
//! bridge keeps as JSON (team.json's threads, the agents' session lists with the hub's `_leash` marks) is turned into
//! these types where it goes out (team/view.rs, router/list.rs), so a field the apps get is added there too. A field is
//! never named after a Swift keyword (`protocol`, `extension`, …): the generated Swift would not compile.

pub mod agents;
pub mod conversation;
pub mod errors;
pub mod extras;
pub mod files;
pub mod meta;
pub mod phone;
pub mod projects;
pub mod quota;
pub mod sessions;
pub mod team;
pub mod undo;
pub mod usage;
pub mod workspace;
pub mod workspace_context;
pub mod workspace_tools;
#[cfg(test)]
mod fixtures;

pub use agents::*;
pub use conversation::*;
pub use errors::*;
pub use extras::*;
pub use files::*;
pub use meta::*;
pub use phone::*;
pub use projects::*;
pub use quota::*;
pub use sessions::*;
pub use team::*;
pub use undo::*;
pub use usage::*;
pub use workspace::*;
pub use workspace_context::*;
pub use workspace_tools::*;

use crate::json::{self, Value};
use serde::de::DeserializeOwned;
use serde::Serialize;

/// A count (turns, tokens): Swift `Int`, Kotlin `Long` (typeshare.toml).
pub type Count = u64;
/// Milliseconds, an epoch time or a duration: Swift `Double`, Kotlin `Long` (typeshare.toml).
pub type Millis = u64;

/// A protocol struct as the bridge's JSON, keys in field order.
pub fn to_value<T: Serialize>(t: &T) -> Value {
    let text = serde_json::to_string(t).expect("protocol types always serialize");
    json::parse(&text).expect("serde_json writes valid JSON")
}

/// Strictly reads a protocol struct (params from the apps): a missing required field or a wrong type is an error.
pub fn from_value<T: DeserializeOwned>(v: &Value) -> Result<T, String> {
    serde_json::from_str(&v.to_json()).map_err(|e| e.to_string())
}

/// A push: `{op, ...the struct's fields}`.
pub fn push<T: Serialize>(op: &str, msg: &T) -> Value {
    let mut out = obj! { "op" => op };
    if let Value::Object(m) = to_value(msg) { out.obj_mut().extend(&m); }
    out
}
