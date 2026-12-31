//! Files on the agent's host, for the apps: a conversation's pictures (`bridge/media`), the folder browser
//! (`bridge/browse`), reading a file (`bridge/readFile`, `bridge/readFileChunk`) and attaching one (`bridge/upload`).
//! Contents travel as base64 text in these results; the transfer itself (slices, chunks, one-call uploads) is
//! described on each type. With a helper (an agent on another host) the helper's answer is read into the same type.

use super::Count;
use serde::{Deserialize, Serialize};
use typeshare_annotation::typeshare;

/// `bridge/media` params: a slice of a picture's base64 from character `offset` (0 when absent). `ref` is the one the
/// conversation's image content carries in place of its data.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct MediaParams {
    pub session_id: String,
    #[serde(rename = "ref")]
    pub media_ref: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub offset: Option<Count>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

/// The `bridge/media` result: at most 128 K characters of the picture's base64 from `offset`; the app asks on until it
/// has `total` characters.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct MediaChunk {
    #[serde(rename = "ref")]
    pub media_ref: String,
    pub mime_type: String,
    pub offset: Count,
    pub total: Count,
    pub data: String,
}

/// `bridge/browse` params: a folder under the home folder (the home folder itself when absent).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BrowseParams {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub session_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

/// The `bridge/browse` result: the folder's visible subfolders and (at most 500) files, sorted.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BrowseResult {
    /// The folder, absolute.
    pub path: String,
    /// Its parent; absent at the home folder.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub parent: Option<String>,
    /// It holds a `.git`.
    pub is_git: bool,
    pub dirs: Vec<String>,
    pub files: Vec<String>,
}

/// How `bridge/readFile` returns the file.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum ReadFileMode {
    /// The start of it as text ([`FileText`]).
    Text,
    /// All of it as base64 ([`FileData`]), up to 32 MB.
    Base64,
}

/// `bridge/readFile` params. A relative `path` is taken from the conversation's folder (`sessionId`). `maxBytes`: text
/// mode reads at most this much (512 KB when absent, never past 4 MB); base64 mode refuses a larger file (-32007).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ReadFileParams {
    pub path: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub session_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub max_bytes: Option<Count>,
    /// Text when absent.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub mode: Option<ReadFileMode>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

/// The `bridge/readFile` result in text mode.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct FileText {
    /// The file, absolute.
    pub path: String,
    /// Its whole size in bytes.
    pub size: Count,
    /// Only its start is in `text`.
    pub truncated: bool,
    /// It has a NUL byte near the start: no `text`.
    pub binary: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
}

/// The `bridge/readFile` result in base64 mode: the whole file.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct FileData {
    pub path: String,
    pub size: Count,
    /// From its extension (`application/octet-stream` when unknown).
    pub mime_type: String,
    pub binary: bool,
    /// The file, base64.
    pub data: String,
}

/// `bridge/readFileChunk` params: `length` bytes (1 MB when absent, at most 4 MB) from byte `offset` (0 when absent).
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ReadFileChunkParams {
    pub path: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub session_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub offset: Option<Count>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub length: Option<Count>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

/// The `bridge/readFileChunk` result: one piece of a file of any size; the app asks on from `offset + bytes` until `eof`.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct FileChunk {
    pub path: String,
    /// The whole file's size in bytes.
    pub size: Count,
    pub offset: Count,
    /// How many bytes `data` holds.
    pub bytes: Count,
    /// This piece ends the file.
    pub eof: bool,
    pub mime_type: String,
    /// The first piece has a NUL byte near the start (always false past the first piece).
    pub binary: bool,
    /// The piece, base64.
    pub data: String,
}

/// `bridge/upload` params: a file attached on the phone (at most 25 MB, base64 in `data`), stored on the agent's host
/// under `~/.leash/uploads/<sessionId>/` for the prompt to link.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UploadParams {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub session_id: Option<String>,
    /// Its name (`file` when absent); a taken name gets a number.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    pub data: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
}

/// The `bridge/upload` result: where the copy is, for the prompt's `resource_link`.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UploadResult {
    pub path: String,
    /// `path` as a `file:` URI.
    pub uri: String,
    /// The name it was stored under.
    pub name: String,
    pub size: Count,
    pub mime_type: String,
}
