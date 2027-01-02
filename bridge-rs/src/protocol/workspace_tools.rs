//! The file and shell tools of a workspace on a desktop client: what the bridge asks for (the payload of a
//! `workspaceTool` request) and what the computer answers. The bridge checks and translates what the agent wrote
//! (workspace/args.rs) and words the answer for it (workspace/render.rs), so the computer gets plain values and sends
//! plain values: it never sees an agent's spelling, and every computer answers in the same words.

use super::{Count, Millis};
use serde::{Deserialize, Serialize};
use typeshare_annotation::typeshare;

/// What a computer that hosts a workspace can do beyond the oldest requests (`WorkspaceAnnounceFrame.abilities`). The
/// bridge asks only for what was announced and tells the agent plainly when something is missing.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum WorkspaceAbility {
    /// Takes a [`WorkspaceToolPayload`] and answers with the result types of this file.
    Tools,
    /// Runs commands in the background: `WorkspaceBashArgs.background`, `commandOutput` and `stopCommand`.
    BackgroundCommands,
    /// Answers `WorkspaceRequestKind::ProjectContext`.
    ProjectContext,
    /// Answers `WorkspaceRequestKind::SameComputer`. An app without it is never taken to be on the bridge's computer.
    SameComputer,
}

/// The tool a [`WorkspaceToolPayload`] asks for.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum WorkspaceToolKind {
    /// `read`, answered with [`WorkspaceReadResult`].
    Read,
    /// `write`, answered with [`WorkspaceChangeResult`].
    Write,
    /// `edit`, answered with [`WorkspaceChangeResult`].
    Edit,
    /// `glob`, answered with [`WorkspaceGlobResult`].
    Glob,
    /// `grep`, answered with [`WorkspaceGrepResult`].
    Grep,
    /// `bash`, answered with [`WorkspaceBashResult`], or with [`WorkspaceCommandState`] when it runs in the background.
    Bash,
    /// `command`, answered with [`WorkspaceCommandState`].
    CommandOutput,
    /// `command`, answered with [`WorkspaceCommandState`] once the command has ended.
    StopCommand,
}

/// The payload of a `workspaceTool` request: `tool` and the one field it names.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceToolPayload {
    pub tool: WorkspaceToolKind,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub read: Option<WorkspaceReadArgs>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub write: Option<WorkspaceWriteArgs>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub edit: Option<WorkspaceEditArgs>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub glob: Option<WorkspaceGlobArgs>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub grep: Option<WorkspaceGrepArgs>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub bash: Option<WorkspaceBashArgs>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub command: Option<WorkspaceCommandArgs>,
    /// The conversation the call is from. Background commands and their output files belong to it; absent: it has none.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub conversation: Option<String>,
}

/// Every path in these arguments is as the agent wrote it, relative to the root or absolute. The computer resolves it and
/// refuses what lies outside the root.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceReadArgs {
    pub file_path: String,
    /// The first line to read, from 1.
    pub offset: Count,
    /// How many lines at most.
    pub limit: Count,
    /// How many bytes of text at most; whole lines are left out beyond it.
    pub max_bytes: Count,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceWriteArgs {
    pub file_path: String,
    pub content: String,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceEditArgs {
    pub file_path: String,
    /// Empty: create the file, which must not exist or be empty.
    pub old_string: String,
    pub new_string: String,
    pub replace_all: bool,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceGlobArgs {
    pub pattern: String,
    /// The folder to look in; absent: the root.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
    pub limit: Count,
}

/// What a Grep answers with.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum WorkspaceGrepMode {
    /// The matching lines (`WorkspaceGrepResult.lines`).
    Content,
    /// The files with a match, newest first (`WorkspaceGrepResult.files`).
    Files,
    /// The files with the number of their matching lines (`WorkspaceGrepResult.files`).
    Count,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceGrepArgs {
    /// A regular expression.
    pub pattern: String,
    /// The file or folder to search; absent: the root.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
    /// Only files that match one of these; empty: every file. One that starts with `!` leaves files out.
    pub globs: Vec<String>,
    pub mode: WorkspaceGrepMode,
    pub ignore_case: bool,
    /// Match across lines, with `.` for a line break too.
    pub multiline: bool,
    /// `content`: the matched parts only, one per line.
    pub only_matching: bool,
    /// `content`: lines to show before and after a match.
    pub before: Count,
    pub after: Count,
    /// Entries (lines or files) to leave out at the start.
    pub skip: Count,
    /// Entries at most; 0: as many as `maxBytes` holds.
    pub limit: Count,
    pub max_bytes: Count,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceBashArgs {
    pub command: String,
    pub timeout_ms: Millis,
    /// How many bytes of output to send at most: the start and the end of it.
    pub max_bytes: Count,
    /// Answer at once and let the command run on, with its output in a file. It outlives this request, the turn and a lost
    /// connection to the bridge, and ends at `timeoutMs`, by `stopCommand`, when the user switches the workspace off and
    /// when the program that hosts it quits.
    pub background: bool,
}

/// About a command in the background of the same conversation.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceCommandArgs {
    pub id: String,
    /// `commandOutput`: answer when the command has ended or this time has passed.
    pub wait_ms: Millis,
    /// How much of the end of the output to send at most.
    pub max_bytes: Count,
}

/// An image a Read found.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceImage {
    pub mime_type: String,
    /// Base64.
    pub data: String,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceReadResult {
    /// The lines from `offset` on, joined with `\n` and without numbers.
    pub text: String,
    /// How many lines `text` holds.
    pub lines: Count,
    /// How many lines the file has, when the reading got to its end.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub total_lines: Option<Count>,
    /// The file goes on after `text`.
    pub more: bool,
    /// The file is an image; `text` is empty.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub image: Option<WorkspaceImage>,
}

/// What Write and Edit did.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceChangeResult {
    /// The file did not exist before.
    pub created: bool,
    /// Edit: how many places were replaced.
    pub replaced: Count,
    /// Something that went wrong beside the change, such as a backup file that stayed behind.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub warning: Option<String>,
}

/// Files are named relative to the root, with `/`.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceGlobResult {
    /// Newest first.
    pub files: Vec<String>,
    /// There are more than `limit`.
    pub more: bool,
    /// The folder is too large: not every file was looked at.
    pub unfinished: bool,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceGrepLine {
    pub file: String,
    pub line: Count,
    pub text: String,
    /// False for a line around a match.
    pub matched: bool,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceGrepFile {
    pub file: String,
    pub count: Count,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceGrepResult {
    pub lines: Vec<WorkspaceGrepLine>,
    pub files: Vec<WorkspaceGrepFile>,
    /// There are more entries than `limit` or `maxBytes` allow.
    pub more: bool,
    /// Files left out because they are too large to search.
    pub too_large: Count,
    /// The folder is too large: not every file was looked at.
    pub unfinished: bool,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceBashResult {
    /// What the command wrote to stdout and stderr, in the order it came.
    pub output: String,
    /// The end of what it wrote, when that was more than `maxBytes`: `output` is only the start then.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tail: Option<String>,
    /// The bytes missing between `output` and `tail`.
    pub left_out: Count,
    /// Absent when the command was stopped.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub exit_code: Option<i32>,
    pub timed_out: bool,
}

/// How a command in the background stands.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceCommandState {
    pub id: String,
    /// Where its output goes, on the computer it runs on. A `read` of exactly this path is answered although it lies outside
    /// the root.
    pub output_file: String,
    pub running: bool,
    /// Absent while it runs and when it was stopped.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub exit_code: Option<i32>,
    /// It was stopped at its time limit.
    pub timed_out: bool,
    /// It was stopped by `stopCommand` or by the user.
    pub stopped: bool,
    pub run_ms: Millis,
    /// Lines in the output file.
    pub lines: Count,
    /// The end of the output, in whole lines.
    pub tail: String,
    /// Bytes of a very long output that the file does not have.
    pub left_out: Count,
}
