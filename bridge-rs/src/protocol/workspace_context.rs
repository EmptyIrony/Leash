//! What an agent sees of a project when it works beside it: the user's and the project's instruction files, the state of the
//! repository, the system and the shell. For a workspace on another computer that computer reads it, when a conversation is
//! opened (`WorkspaceRequestKind::ProjectContext`), and the bridge words it for the agent (workspace/brief.rs).

use super::Count;
use serde::{Deserialize, Serialize};
use typeshare_annotation::typeshare;

/// Which instruction files an agent reads.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum WorkspaceInstructionSet {
    /// As Claude Code finds them, in this order: `~/.claude/CLAUDE.md` and `~/.claude/rules`, then for every folder from
    /// the top of the disk down to the root `CLAUDE.md`, `.claude/CLAUDE.md`, `.claude/rules` and `CLAUDE.local.md`, each
    /// followed by the files it imports with `@path`. A folder without a `CLAUDE.md` gives its `AGENTS.md`.
    Claude,
    /// `AGENTS.md` of every folder from the top of the repository down to the root.
    Agents,
    /// The same with `~/.codex/AGENTS.md` first, and `AGENTS.override.md` in place of an `AGENTS.md` beside it.
    Codex,
}

/// The payload of a `projectContext` request, answered with [`WorkspaceContext`].
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceContextArgs {
    pub instructions: WorkspaceInstructionSet,
    /// Characters of one file and of all files at most.
    pub max_file_chars: Count,
    pub max_chars: Count,
}

/// Whose instructions a file holds.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum WorkspaceInstructionScope {
    /// The user's own, for every project.
    User,
    /// The project's, or of a folder around it.
    Project,
    /// The user's own for this project (`CLAUDE.local.md`).
    Local,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceInstructionFile {
    /// Absolute.
    pub path: String,
    pub scope: WorkspaceInstructionScope,
    pub text: String,
    /// The file goes on after `text`.
    pub cut: bool,
    /// The `paths` of a rule that is only for some files, as it is written there.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub only_for: Option<String>,
}

/// How the shell of `bash` reads a command.
#[typeshare]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum WorkspaceShellKind {
    /// sh, bash or zsh; on Windows Git Bash.
    Posix,
    PowerShell,
    Cmd,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceGitState {
    /// Absent: no branch is checked out.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub branch: Option<String>,
    /// `git status --short` from the top of the repository, the first lines. Absent: left out, because the repository's own
    /// configuration names a program that git status would run, or because git took too long.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub status: Option<Vec<String>>,
    /// How many more lines there are.
    pub more_status: Count,
    /// The last commits, newest first: hash and subject.
    pub commits: Vec<String>,
}

#[typeshare]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceContext {
    /// The workspace folder as this computer writes it.
    pub root: String,
    /// The name and the version of the system.
    pub system: String,
    pub shell: WorkspaceShellKind,
    pub shell_program: String,
    /// Absent: the root is not in a git repository, or git's own files lead to another computer and were not read.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub git: Option<WorkspaceGitState>,
    pub files: Vec<WorkspaceInstructionFile>,
    /// Instruction files that were found and left out: too much text, not readable, or outside of where they may lead.
    pub omitted: Vec<String>,
}
