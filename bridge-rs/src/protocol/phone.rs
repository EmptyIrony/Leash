//! Frames between the bridge and the app that are not calls: Phone Use's relay (the bridge has the app POST an MCP
//! request to Swipt on the phone: `phone_request` out, `phone_response` back, and `phone` saying the app can) and
//! `presence` (the app on screen or not, a Mac with someone at it).

use super::{Count, Millis};
use std::collections::HashMap;
use serde::{Deserialize, Serialize};
use typeshare_annotation::typeshare;

/// The `bulk` push: a large frame (`bytes`) comes next on this connection. On a slow one nothing else is heard until it is
/// through, which is not a dead connection: the app waits longer for its `pong`.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BulkPush {
    pub bytes: Count,
}

/// The `phone_request` push, to one app: POST `body` with `headers` to Swipt and answer with a [`PhoneResponse`] of
/// the same `id` within `timeoutMs`.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct PhoneRequestPush {
    pub id: String,
    pub body: String,
    pub headers: HashMap<String, String>,
    pub timeout_ms: Millis,
}

/// The `phone_response` frame from the app: Swipt's answer (`status`, `headers`, `body`, whatever the status), or
/// `error`: why no answer came.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct PhoneResponse {
    pub id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub status: Option<Count>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub headers: Option<HashMap<String, String>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub body: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

/// The `phone` frame from the app: it can (or no longer can) reach Swipt.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct PhoneRelayFrame {
    pub available: bool,
}

/// The `presence` frame from the app: whether it is on screen, and from a Mac whether someone is at it (`why` not,
/// for the log).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct PresenceFrame {
    pub visible: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub desk: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub why: Option<String>,
}

/// How this client's socket reaches the bridge (Tailscale direct vs DERP relay, or local).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum LinkPathKind {
    Direct,
    Relayed,
    Local,
    Unknown,
}

/// The `link_path` push, to one client: whether its connection to the bridge runs direct, over a Tailscale DERP
/// relay (`relay`: region code such as `"tok"`), on the local network/loopback, or unknown.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct LinkPathPush {
    pub kind: LinkPathKind,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub relay: Option<String>,
}
