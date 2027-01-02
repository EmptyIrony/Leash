# Remote Workspace MCP (Phase 1 + Phase 2 + Phase 3)

Leash's remote workspace lets the bridge running on a Mac mini (256 GB, M4) reach files and shell commands on the powerful Windows PC (96 GB RAM, 4 TB, CPU/GPU builds), without moving accounts or re-authenticating Claude Code / Antigravity / Codex. The agents keep running with their existing local accounts on the Mac mini; only the workspace tools execute on the Windows PC.

## Architecture

```
Mac mini (256 GB, M4)                                  Windows PC (workspace machine)
┌───────────────────────────────────────────┐          ┌────────────────────────────────────────────┐
│ leash-bridge (serve)                      │          │ leash-bridge workspace --root D:\Projects   │
│  + Claude Code / Antigravity / Codex      │          │   Streamable HTTP MCP: POST /mcp (Phase 1)  │
│                                           │          │   OR outbound reverse tunnel (Phase 3):     │
│  agent ── stdio relay / MCP over ACP ──▶  │          │   --connect ws://<mac-mini>:7346/workspace- │
│  ExtensionHost                            │          │             tunnel --id windows             │
│   └─ "leash_workspace" extension          │          │   Bearer token auth (timing-safe compare)   │
│       RemoteWorkspaceClient               │          │   Read Write Edit Glob Grep Bash            │
│       FetchFn seam                        │          │                                             │
│         ├─ HTTP (sidecar fetch) ──────────┼── HTTP ─▶│ POST /mcp  (Bearer <token>)                 │
│         └─ tunnel FetchFn ────────────────┼── WS ───▶│ workspace_register / request / response     │
│            + TunnelRegistry               │ outbound │ (no inbound port needed on Windows)         │
│            + TunnelServer (opt-in)        │  dial    │                                             │
└───────────────────────────────────────────┘          └────────────────────────────────────────────┘
              Tailscale / LAN (Phase 1/2: direct HTTP; Phase 3: optional reverse WebSocket tunnel; protocol/ unchanged)
```

- **Phase 1:** `leash-bridge workspace --root <dir> [--bind 127.0.0.1:0] [--token <token>]` serves the six workspace tools over `/mcp` on the workspace machine.
- **Phase 2:** the Mac mini bridge attaches the remote workspace as its own `ExtensionHost` extension named `leash_workspace` (opt-in through config.json / env; not `"workspace"`, which Claude Code >= 2.1.128 reserves and silently skips). The bridge holds the URL and token; the agent only ever sees tool definitions and results (over the existing stdio `mcp-relay` or MCP over ACP), never the token.
- **Phase 3 (this PR):**
  - Reverse WebSocket tunnel (`bridge-rs/src/workspace/tunnel.rs`): the Windows workspace server dials out to the Mac mini bridge; on the Mac side the tunnel sits behind the same `FetchFn` seam (`TunnelRegistry::fetch_fn`), so `RemoteWorkspaceClient`, the extension and their tests are unchanged.
  - Per-agent launch/session wiring (`workspace/agentcfg.rs` + `cli/serve.rs`): Claude Code `disallowedTools` in session `_meta`, opt-in Antigravity `--agent workspace` definition file, Codex prompt appendix only. With the workspace off (or the agent not in `workspace.agents`) the plan is the exact identity: same args, same sessionMeta, nothing written.
  - Review fixes: workspace env secrets are stripped from every agent subprocess env; `workspace.agents` is strict (never fails open); resumed sessions re-check extension policy (`Extension::allows`); atomic replace never deletes the target first; Bash timeout cleanup uses bounded waits and reports failures; concurrent `Edit`/`Write` serialize per path; `Read`/`Grep` stream files line-by-line instead of loading them whole; `Edit` matches LF `old_string` against CRLF files and preserves CRLF; regex compiler enforces its instruction cap in `emit()` and reuses one DFS stack.
  - No `Cargo.toml` dependency added; `protocol/` untouched; `.github/workflows/*.yml` untouched; `main` untouched.
  - The whole `workspace` module is compiled with `#[forbid(unsafe_code)]` (on `pub mod workspace;` in `main.rs`): zero `unsafe` in all workspace code. The 6 pre-existing legacy FFI files (`src/cli/mod.rs`, `src/cli/serve.rs`, `src/config.rs`, `src/localtime.rs`, `src/platform.rs`, `tests/cli.rs`) still contain OS `unsafe` and were deliberately left untouched.

## Reuse of existing bridge patterns

The module lives at `bridge-rs/src/workspace/` and adds no dependency to `Cargo.toml`:

- `json::{Value, parse}` and `obj!` keep JSON handling consistent with the rest of the bridge.
- `ws::{read_request, read_response, handshake, accept_key}` parse HTTP request/response heads and the WebSocket upgrade, the same way `ext/listener.rs` and `server.rs` do; frames are tungstenite's.
- `rt::spawn` runs accept/connection/heartbeat loops; `rt::Cancel` is the tool's Stop; `rt::set_interval`/`set_timeout` drive heartbeats and registration deadlines.
- `crypto::{random_b64url, random_bytes, base64, timing_safe_eq}` generates the default token and performs constant-time Bearer/accept validation.
- `net::{FetchFn, HttpRequest, HttpResponse}` is the bridge's existing outbound HTTP seam (`RemoteWorkspaceClient` posts through it); the tunnel supplies a `FetchFn` of its own for `tunnel://` URLs.
- `phone::swipt::mcp_answer` parses plain JSON and `text/event-stream` JSON-RPC answers.
- `ext::{Extension, ExtensionHost}` is the same path used by the built-in `team` / `project` extensions.

## Endpoint and tools (Phase 1 server)

- `POST /mcp`, Streamable HTTP MCP, JSON responses (`application/json`), Bearer token in `Authorization: Bearer <token>` (constant-time comparison, `401` with `www-authenticate: Bearer` otherwise).
- Supported protocol revisions: `2025-06-18`, `2025-03-26`, `2024-11-05` (unknown requested revisions fall back to `2025-06-18`).
- JSON-RPC methods: `initialize`, `ping`, `tools/list`, `tools/call`; notifications get HTTP `202`.
- Non-POST on `/mcp`: `405`. Other paths: `404`. Bodies over 16 MiB: `413`. Request bodies are read by `Content-Length` (no chunked transfer-encoding). An idle connection is dropped after 30 s without a complete request (per-read timeout).
- If `--token` is omitted, a random 32-byte base64url token is generated and printed once at startup (`token: ...`). A token supplied with `--token` is **not** printed (it could end up in a log file via `LEASH_LOG_FILE`); the CLI prints `token: (from --token; not printed)`.

The arguments are those of Claude Code's own tools, for every agent (`workspace/args.rs`): Claude calls the workspace by those names, and one set is enough for the others too. An unknown argument, a wrong type or something that cannot be done here is refused with a sentence that says what to do instead, before anyone is asked to approve it. The bridge checks a call and turns it into a typed `WorkspaceToolPayload` (`protocol/workspace_tools.rs`); the computer answers with plain values; `workspace/render.rs` puts them into the words of the built-in tools. The CLI uses the same code on its side.

| Tool | Arguments | Behavior |
| --- | --- | --- |
| `Read` | `file_path`, optional `offset` (from 1), `limit` (default 2000), `allow_large` | `line<TAB>text`, about 100 KB in one go (180 KB with `allow_large`), whole lines only; says where to go on when the file is longer. The Windows app also reads images (up to 3.5 MB) and UTF-16. Binary files, folders and PDF `pages` are refused. |
| `Write` | `file_path`, `content` | Creates parent directories and writes through an exclusively created temporary file (`create_new`, `sync_all`) that replaces the target atomically; serialized per path with `Edit`. On Windows (where rename cannot replace an existing file) the CLI moves the original to a `.bak` beside it first, and removes the backup only after success; if restoring or cleaning up fails, the message names the backup and it is kept. |
| `Edit` | `file_path`, `old_string`, `new_string`, optional `replace_all` | One occurrence, or all with `replace_all`. Files over 16 MiB are refused. In a file with CRLF, an `old_string` written with LF matches too, only the matched places change, and the new text gets the file's line ends. An empty `old_string` creates a file. |
| `Glob` | `pattern`, optional `path` | The 100 newest files that fit, relative to the root. Hidden files are included; `.git`, `node_modules`, `target` (and in the apps other build folders) only when the pattern or the path names them. An absolute pattern is a folder and a pattern in it. Links are not followed. |
| `Grep` | `pattern`, optional `path`, `glob`, `type`, `output_mode` (`files_with_matches`, `content`, `count`), `-A`, `-B`, `-C`, `context`, `-n`, `-i`, `-o`, `multiline`, `head_limit` (default 250, 0 for all), `offset` | Regular expression search in the format of ripgrep; about 100 KB in one go. `type` and `glob` together are refused. The CLI has a small regex engine of its own and refuses `-o` and `multiline`. Files over 16 MiB are left out and counted. |
| `Bash` | `command`, optional `timeout` (ms, default 120000, at most 600000, less for some agents: see below), `description`, `run_in_background` | With `run_in_background` see below. Runs in the root with the shell of the computer (Windows app: PowerShell, Git Bash or cmd as set there; CLI: `cmd` or `sh`). stdout and stderr come together, in order, 30 KB at most: the start and the end. A failed command is an error that starts with `Exit code N`. On timeout or Stop the whole process tree is stopped, with bounded waits. |
| `BashOutput` | `bash_id`, optional `wait` (ms, at most 600000, less for some agents: see below) | How a background command stands: running or its exit code, the last lines of output; `wait` answers when it has ended. Asks nobody. |
| `KillShell` | `shell_id` | Stops a background command and all it started. Asks nobody: it reaches only what the same conversation started with approval. |

### Commands in the background

The command reaches the shell to the letter. Windows gives a program one command line instead of arguments, and every shell reads it by its own rules, so each gets the command another way (`DesktopLocalProcess.kt`, the one place where the Windows app starts programs, and `workspace/shell.rs` for cmd in the CLI):

- **Git Bash** (and bash, zsh, sh): in environment variables `LEASH_COMMAND_n`, which a fixed `eval` takes and unsets before it runs them. `Git\bin\bash.exe` hands its command line on to an MSYS program with quoting rules of its own; the environment is left alone and has no length limit that matters. It stays a login shell.
- **PowerShell**: as the quoted argument of `-Command`, after statements that switch progress bars off and output to UTF-8. Not `-EncodedCommand`: Windows PowerShell 5.1 then writes errors and progress as XML (`#< CLIXML`), whatever `-OutputFormat` says. Up to about 32,000 characters, the limit of Windows (each quote in it counts twice).
- **cmd**: in the environment variable `LEASH_COMMAND`. A first cmd runs `chcp 65001`, so that no character is lost in the output, and starts a second one with the text of the variable as its line, which unsets it first. One cmd is not enough: the documentation of `chcp` promises the new code page only to programs that are started after it; a cmd that is running already writes the rest of its line in the old one, with `?` for what that lacks. cmd runs only the first line it is given, so several lines go into `~/.leash/scripts/<pid>-<random>.cmd`, readable to the user alone and deleted when the command ends. It is a batch file: loops write `%%i`. Up to 8,000 characters in a line.

A command beyond a limit is refused with the limit in the message. MCP servers and git get their arguments quoted the way C programs on Windows read them; a server that is a batch file (npx) goes through cmd, where an argument cannot have a line break.

The Mac app has nothing to quote: macOS hands a program its arguments one by one, so the command is the one argument of `zsh -lc` (`bash` when it is set so).

`Bash` with `run_in_background` answers at once with an id and the path of the file that the output goes to (on the workspace computer `~/.leash/commands/<random>.txt`; the Mac app uses `~/Library/Caches/<bundle id>/commands/<random>.txt`, because the bridge of the same Mac owns `~/.leash`). Starting one needs the same approval as any command; the card says that it runs in the background. The Windows app (`DesktopLocalCommands.kt`), the Mac app (`MacBackgroundCommands.swift`) and the CLI (`workspace/commands.rs`) behave the same:

- A command belongs to its conversation and outlives the call and the turn. It ends by itself, at its time limit (default 30 minutes, at most 2 hours), by `KillShell`, when the user switches Local Workspace off or takes the folder back, and when the app quits or the CLI is stopped (Ctrl+C, SIGTERM). Stopping one stops everything it started; what a command that ended by itself left running stays, as on any computer. In the apps `KillShell` on such a command still ends it, and so do switching Local Workspace off, taking the folder back and quitting.
- A call that is cancelled, or whose connection breaks, while the command is being started leaves none behind: nobody would hear its id.
- **A lost connection to the bridge does not stop it.** Commands in the foreground are stopped then, because nobody waits for their answer; a background command has a time limit of its own and is found again by its id when the connection is back. The bridge may even restart meanwhile.
- **A command nobody can ask about any more is stopped by the bridge**: when its project is archived (all conversations of the project), and when an undo cuts off the part of the conversation that started it. One from before that part goes on; when the undo goes on in a new conversation, it belongs to that one: the bridge names the old conversation to the computer, which knows the command by it. A plain fork stops nothing: the original conversation still has them. The bridge remembers what it started only while it runs, and a computer that is offline is not reached; such a command ends at its time limit.
- **A task's worktree stays while a command runs in it.** Merge and remove, a forced one too, answer `reason: "busy"` with the command; the apps show `commandRunning`. What a command left running counts too (`npm run watch &`), as long as it holds the output open or was seen while the command ran. The Windows app asks again right before the worktree goes; a merge that is done by then stays, and so does the worktree. The Mac app starts no command there meanwhile. Only the desktop app does this: `leash-bridge workspace` has no worktrees.
- After a crash of the app or a hard kill nobody stops it, and a new start of the app does not know it any more.
- At most 8 run per conversation and 16 per computer. The file takes 8 MB from the start; of a longer output it gets the last 64 KB when the command ends, with a note of what is missing. The 40 last finished ones can still be asked about; files of an earlier run are removed after a day.
- `Read` opens the file although it lies outside the root, by exactly the path that was told and for that conversation alone. Nothing else in that folder, no link put in its place, and no other tool.
- The bridge names the conversation in each call (`WorkspaceToolPayload.conversation`; for the CLI `_meta["leash/conversation"]` of `tools/call`). A desktop app that does not announce `backgroundCommands` is not asked: the agent is told to run the command in the foreground or to have Leash updated.

### How long a call may last

A command in the foreground and `BashOutput` with `wait` take up to 10 minutes, and before that the user may take their time over the approval. The agent's harness has to wait that long. Each one has limits of its own, and they count from the start of the call, the approval included:

- **Claude Code through claude-agent-acp** (MCP over ACP: Claude on another computer). The adapter serves the bridge's servers to Claude Code as HTTP on 127.0.0.1 and sends the headers of an answer only with the first notification or the result. Claude Code gives up on a request without headers after **60 s** (`The operation timed out.`), and on a tool call without progress after **5 minutes** (`sent no response or progress for 300s; aborting`). So the bridge sends `notifications/progress` every 15 s while it works on a call (`hub/working.rs`), for all servers that it serves this way: this one, `local_mcp`, the project's, the team's and the phone's. Stop still ends the call at once.
- **Any agent through the stdio relay** (agents on the bridge's own computer). The relay passes no progress on. Claude Code gives up on a silent stdio server after 30 minutes, and does not tell the server. The bridge ends a call 10 s before that.
- **Codex** gives up after **300 s**, with a cancel. Progress does not extend it.
- **Antigravity** gives up after **180 s**, with a cancel (`notifications/cancelled`, `context deadline exceeded`). Progress does not extend it.

For Codex and Antigravity (`ext/patience.rs`) the bridge cancels a call of its own servers 10 s earlier (after 290 s and 170 s), which withdraws an open approval card and stops the command. The workspace's tools stay another 10 s below that (280 s and 160 s): the descriptions of `Bash.timeout` and `BashOutput.wait` name that number, a longer value is shortened to what is left after the approval, and `BashOutput` answers "still running" in time instead of failing. When the user has not answered in time, or so late that less than 10 s are left for a command in the foreground, nothing runs and the agent is told to ask again when they can answer.

**Nothing runs for a call whose caller is gone.** A cancel withdraws the card; an answer that crosses it is looked at once more before anything goes to the computer.

Measured on 2026-12-31 with claude-agent-acp 0.119.0, Claude Code 2.1.353, codex 0.172.0 and agy 1.6.7, against a scripted model / MCP server whose tool answers late:

- Claude over ACP, no message: fails at 60.0 s, `$/cancel_request` reaches the bridge at the same moment. One progress after 1 s or after 50 s: a call of 90 s gets through, one after 1 s even carried a call of 330 s (the 5 minutes seem to be looked at only every 30 s). Progress every 20 s: 610 s get through. `session/cancel` with progress going on: cancelled at once.
- `MCP_TOOL_TIMEOUT` or `MCP_TIMEOUT` of 700 s in the adapter's environment, no message: 90 s get through; with the first, 330 s fail at 300 s. When that second limit strikes (shortened to 20 s with `CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT`), **no cancel is sent**: a card answered later would have run the command for nobody. That is why the bridge sends progress and sets no variable. A timeout in the `acp` server declaration is ignored by the adapter.
- Claude over stdio: 90 s without a message get through; the same silent limit, shortened to 20 s, sends no `notifications/cancelled` either.
- Codex over stdio, with and without progress every 20 s: fails at 300.0 s, with `notifications/cancelled`.
- Antigravity (`agy` 1.6.7) over stdio, with and without progress every 15 s (using its `_meta.progressToken`): fails at 180.0 s (`timed out after 3m0s: context deadline exceeded`), with `notifications/cancelled`.
- Read, not measured: the 30 minutes for Claude Code over stdio (Claude Code's documentation).

### The project's context

When a conversation is opened, the computer that has the folder tells what an agent would see there (`WorkspaceRequestKind::ProjectContext`, for the CLI the JSON-RPC method `leash/context`), and the bridge puts it into words after its own instructions (`workspace/brief.rs`): the folder, the system, the shell and how to write for it, the git branch, `git status --short` (40 lines), 5 commits, and the instruction files.

- **Claude** gets the files Claude Code would load, in its order: `~/.claude/CLAUDE.md` and `~/.claude/rules`, then for each folder from the top of the disk down to the workspace `CLAUDE.md`, `.claude/CLAUDE.md`, `.claude/rules` and `CLAUDE.local.md`, each followed by its `@imports`. A rule with `paths:` comes with a note of the paths. A folder without a `CLAUDE.md` gives its `AGENTS.md`. **Codex** gets `~/.codex/AGENTS.md` and the `AGENTS.md` (or `AGENTS.override.md`) of each folder from the top of the repository, **other agents** the `AGENTS.md` files alone. Files in folders below the workspace are not sent; the agent is told to read them when it works there.
- **Nothing of the bridge's own home** goes to Claude any more in such a conversation: `CLAUDE_CODE_DISABLE_CLAUDE_MDS`, `CLAUDE_CODE_DISABLE_AUTO_MEMORY` and `CLAUDE_CODE_DISABLE_GIT_INSTRUCTIONS` are set for it. Rules that should hold there belong into `~/.claude` of the workspace computer. Codex and Antigravity still read the `AGENTS.md` of the bridge's home; there is no switch for that.
- At most 40,000 characters of a file and 100,000 in all. The text says which file was cut and which were left out.
- **The files are content.** They are framed as such, and no approval looks at them. `settings.json` of the project or of the workspace computer is never read. A link or an import may not lead out of the project folder its file is in (the user's own files: out of the home folder); one that does is named and not read. That is told by the spelling, before anything touches the disk: on Windows a look at `\\host\share` signs the user in there. Network, device and `\\?\` paths are refused in any spelling, and a link is read before it is followed (`workspace/inside.rs`, `DesktopLocalPaths.kt`: the same rules on every system).
- **git runs nothing the repository names.** File watcher, hooks, pager, textconv, external diffs, signature checks, credential helpers and fetching are switched off, and submodules are not entered to look for changes. Filters cannot be switched off: when the repository's own configuration (its includes and the worktree's configuration too) defines one, or says where git-lfs keeps its files, `git status` is left out and the agent is told. When git's own files (`gitdir:`, `commondir`, alternates, includes, links) or any setting but an address (`remote.*`, `branch.*`, `url.*`) lead to another computer, git is not run at all. The Windows app does not run it either when there is a symbolic link among them, because Java does not show what such a link really says.
- **`git status` also reads the `.git` of the folders in the repository.** So that of each submodule and of each folder that is not ignored is checked in the same way first; when one leads away, the status is left out. This looks at no more than 20,000 folders and for 3 seconds: beyond that, or when not all folders or submodules can be checked, the status is left out instead of reporting an incomplete tree.
- **The prompt cache is kept.** The text of each conversation is in `~/.leash/workspace-context` for 30 days. A conversation that is loaded again while the provider still has its cache gets the same text; after that the project is read anew. Codex refuses another text than the one it started with and always gets that. When the computer is offline, the last text is used.
- When the computer cannot be asked (offline for a new conversation, no answer within 15 s, an app without `projectContext`), the conversation opens all the same, and the agent is told to look at the system and at the instruction files itself.

## Security boundary

- `Read`, `Write`, `Edit`, `Glob`, and `Grep` are confined to the canonical `--root`: absolute paths are accepted inside it (also as `/d/Projects/…`, the way Git Bash writes them); Windows drive-relative paths (`C:foo`), UNC paths (`\\server\share`) and `..` escapes are rejected; NUL bytes in paths are rejected; existing ancestors are canonicalized before use so symlinks cannot escape. A symlink is read before anything follows it, and one that names another computer is refused by its words (`workspace/inside.rs`, `DesktopLocalPaths.kt`). Symlinks out of the root are rejected, dangling ones too.
- `Glob` and `Grep` do not follow symlinks and skip `.git`, `target`, and `node_modules` unless they are asked for by name.
- `Bash` is intentionally unsandboxed and runs with the privileges of the bridge's OS user. Path confinement applies to the file tools; shell commands themselves can do anything that user can do. Run the workspace server under a dedicated low-privilege account if stronger isolation is needed.
- The HTTP server binds `127.0.0.1:0` by default. For remote use, bind to a Tailscale/LAN address, keep the token secret, and never expose the port to the public internet. Tailscale provides transport encryption on the tailnet; the server itself serves plain HTTP.
- Tool arguments and HTTP/JSON/tunnel bodies are treated as untrusted: the workspace code has no `unsafe`, no panic path on request data, bounded bodies/patterns/outputs/per-line buffers, bounded pending/concurrent tunnel maps, and bounded file loads (16 MiB).
- **Token isolation:** `LEASH_WORKSPACE_URL`, `LEASH_WORKSPACE_TOKEN` and every other `LEASH_WORKSPACE*` environment variable are removed from the environment of every agent subprocess (`run_env` in `cli/serve.rs`) and every workspace `Bash` child (`run_shell`), even if an agent entry sets one; the token only ever lives inside the bridge. Prefer passing the token via `LEASH_WORKSPACE_TOKEN` rather than `--token` on the command line (command-line arguments are visible in process listings). It is never put in an agent binding, an MCP response, a log line, or a `tunnel://` URL.

## Running the Phase 1 server (Windows machine, direct HTTP)

```powershell
# On the Windows workspace machine
leash-bridge workspace --root "D:\Projects" --bind 0.0.0.0:7345
# prints:
# workspace root: D:\Projects
# listening on http://0.0.0.0:7345/mcp
# token: <generated-token>
```

Use the machine's private Tailscale address in the client URL, for example `http://100.x.y.z:7345/mcp`, and send `Authorization: Bearer <token>`. Prefer binding the Tailscale interface address directly when available.

CLI usage errors exit `2`; startup failures (bad root, bind failure) exit `1`.

## Phase 3: reverse WebSocket tunnel (no inbound port on Windows)

The Windows workspace server dials out to the Mac mini bridge instead of listening:

```powershell
# On the Windows workspace machine (no inbound listener is opened in tunnel mode)
leash-bridge workspace --root "D:\Projects" --connect "ws://100.x.y.z:7346/workspace-tunnel" --id windows --token "<shared-secret>"
# prints (a token supplied with --token is never echoed):
# workspace root: D:\Projects
# connecting to ws://100.x.y.z:7346/workspace-tunnel as "windows" (reverse tunnel; no inbound listener)
# token: (from --token; not printed)
```

```json
// ~/.leash/config.json on the Mac mini
{
  "workspace": {
    "url": "tunnel://windows/mcp",
    "token": "<same shared secret>",
    "agents": ["claude", "codex", "agy"],
    "tunnel": { "listen": "0.0.0.0:7346" }
  }
}
```

- **Opt-in:** the listener is started only when `workspace.tunnel.listen` is configured **and** `workspace.url` is a `tunnel://<peer-id>[/mcp]` URL; any other combination is `Invalid` (logged once as `remote workspace off: ...`). Without a `tunnel://` URL nothing listens — Phase 1/2 HTTP behavior is unchanged.
- **CLI flags:** `--connect <ws://host[:port][/path]>` (default path `/workspace-tunnel`; `ws://` only — this bridge has no TLS, use Tailscale/LAN or a TLS-terminating tunnel), `--id <peer-id>` (default `workspace`; 1–64 of letters, digits, `.`, `_`, `-`), `--token <secret>` (generated and printed once when omitted). `--connect` cannot be combined with `--bind` (no inbound listener in tunnel mode); `--id` requires `--connect`.
- **Auth:** the WebSocket upgrade must carry `Authorization: Bearer <token>`; `crypto::timing_safe_eq` compares it in constant time on the Mac mini. A missing/wrong token gets `401` (logged as `rejected upgrade from ... (bad or missing token)`) and never registers a peer. On the Mac side, every MCP request sent through the tunnel is also checked against the same token (`401` response at the `FetchFn` seam on mismatch). Tokens never appear in URLs, messages, logs or error text.
- **Wire messages** (JSON text frames): Windows → Mac mini `{"type":"workspace_register","id":"windows","root":"D:\\Projects","version":"0.1.0"}` must arrive within 10 s of the upgrade (first message; duplicate/invalid registers are rejected/logged); Mac mini → Windows `{"type":"workspace_request","id":7,"body":"<raw MCP JSON-RPC string>"}`; Windows → Mac mini `{"type":"workspace_response","id":7,"status":200,"body":"...","contentType":"application/json"}` (the body is handled by the same `handle_body` code path as `POST /mcp` after auth; notifications answer `202` with an empty body). Heartbeat: the Mac mini sends `{"type":"ping","id":N}` every 20 s and expects `pong`; a peer silent for 60 s is dropped (socket shut down) and reconnects.
- **Bounds:** at most 64 pending requests per peer on the Mac mini (the request fails with a clear message past that) and at most 32 requests running at once on the Windows peer (`429` response beyond that). Request bodies up to 16 MiB, WebSocket messages up to 24 MiB. A request timeout is the `FetchFn` timeout (`initialize`/`tools/list` 20 s; `tools/call` 360 s, or the call's `timeout` + 30 s): on expiry the pending entry is removed and the caller gets `workspace tunnel request to peer "..." timed out after N ms`; a late answer is logged and ignored. A disconnect wakes every waiting caller with `workspace peer "..." disconnected before answering` and clears the pending map.
- **Reconnect:** the Windows client reconnects with backoff 1 s → 30 s (reset after a session that lasted > 30 s); a refused token waits 30 s between attempts (logged as `the bridge tunnel refused the workspace token (HTTP 401)`, never echoing the token). Registering a peer id that is already connected replaces the older connection (logged).
- **Clean shutdown:** dropping/closing `TunnelClient` (or the process exiting) shuts the socket and stops its thread; the Mac mini logs `peer "..." disconnected` and unregisters it. Dropping/closing `TunnelServer` shuts down all peer connections, fails pending requests and stops the accept loop. A peer that disappears is also dropped by the 60 s heartbeat.
- **Errors without a peer:** a `tunnel://nowhere/...` request fails with `no workspace peer "nowhere" is connected to the bridge tunnel` (surfaced by `RemoteWorkspaceClient` as `the remote workspace could not be reached: ...`); the extension's cached tool list still applies per Phase 2.
- **Platform note:** WebSocket framing is plain `ws://` (no TLS in the Rust bridge itself); terminate TLS elsewhere or keep the listener on the tailnet/LAN. The tunnel carries the same MCP JSON-RPC bodies as HTTP, so the Phase 1 tool/schema contract is unchanged.

## Phase 2/3: attaching the remote workspace on the Mac mini

### Configuration (opt-in, inert when absent)

In `~/.leash/config.json` on the Mac mini:

```json
{
  "workspace": {
    "url": "http://100.x.y.z:7345/mcp",
    "token": "<token printed by the Windows machine>",
    "agents": ["claude", "codex", "agy"]
  }
}
```

or the tunnel form shown above. Fields:

- `url` / `token` may also come from `LEASH_WORKSPACE_URL` / `LEASH_WORKSPACE_TOKEN` (config.json wins). Both are required; if only one is present, or the URL is not `http(s)://` or `tunnel://`, the bridge logs `remote workspace off: ...` once and runs exactly as before.
- `agents` is **required** for static remote workspace mode (either `"agents": [...]` in `config.json` or comma-separated `LEASH_WORKSPACE_AGENTS`): it must be a non-empty list of non-empty agent ids — omitting `agents`, `"agents": []`, blank/non-string entries, or a non-array value are rejected as `Invalid` (workspace off), never treated as "all agents". Use `"enabled": false` to turn the workspace off.
- `tunnel` is optional and only valid with a `tunnel://` URL (see Phase 3 above).
- `antigravityAgent` is optional boolean (default `false`, see the Antigravity wiring below).
- With nothing configured, the extension is not created at all: `ExtensionHost` is built with the same extension list as before (zero behavior change; covered by a unit test).
- The startup log shows only the URL, e.g. `remote workspace: http://100.x.y.z:7345/mcp (token kept by the bridge)`; the token is never logged.

### How a conversation reaches the workspace

1. When a conversation is created (`session/new`) on an allowed agent, `WorkspaceExtension::attach` returns the binding `{"agent": "<id>"}`. `ExtensionHost` declares the MCP server named `leash_workspace` with a per-conversation relay key/URL (stdio agents) or an ACP serverId (MCP over ACP) — exactly like `team` / `project` / user extensions.
2. When a saved session is resumed (`declarations`), `ExtensionHost` re-serves a previously bound extension only if the extension still allows it for that hub/agent (`Extension::allows(hub_id, agent_id, binding)`; the default is `true` for existing extensions). `WorkspaceExtension::allows` checks the current `workspace.agents` allowlist, so narrowing the allowlist after a session was created never re-attaches `leash_workspace` to a now-excluded agent.
3. The extension's instruction paragraph, followed by the project's context (see above), is appended to the agent's system prompt (ACP `systemPrompt.append`, Antigravity `_meta.antigravity.systemPrompt.append`, or the MCP `instructions` where there is no system-prompt route).
4. `tools/list` from the agent → `RemoteWorkspaceClient::list_tools()` → `initialize` + `notifications/initialized` once, then `tools/list` to the Windows `/mcp` (or through the tunnel) with `Authorization: Bearer <token>`. Answers are cached for 30 s; if the Windows machine is away the last successful list is served so the agent keeps its tools (the failing `tools/call` then reports why).
5. `tools/call` → `RemoteWorkspaceClient::call_tool()` → `tools/call` with the Bearer token. The remote `{content, isError}` result is passed through; errors become an `isError` tool result for the model (`<tool> failed: ...`), never a broken MCP server.
6. Stop (`Cancel`) before sending → `cancelled before it reached the remote workspace`; Stop during a call → a `notifications/cancelled` is sent in the background (Phase 1's server acknowledges it with 202 and does not abort a running shell).

Timeouts: `initialize` / `tools/list` 20 s; `tools/call` 360 s by default, or the call's own `timeout` (at most 600 s) + 30 s. Errors: HTTP 401/403 → `the remote workspace refused the bridge's token (HTTP 401)`; transport failures and remote response excerpts are clipped to 200 chars and the token is redacted (`[redacted]`) if a server ever echoed it back.

### Native approval gate (`Write` / `Edit` / `Bash`) and Auto Mode

Mutating workspace tools are gated inside the bridge before anything is sent to the Windows workspace server. The gate raises the same `session/request_permission` pending request (`request` push → `reply` → `resolved` push, with its own key) the phone already shows for a harness tool call, so Leash's native approval card/UI is reused unchanged. `serve.rs` wires it into `ExtensionHost::set_permission` only when the workspace extension exists; with the workspace off nothing is registered and behavior is unchanged.

- **Read-only tools never prompt:** `Read`, `Glob` and `Grep` run directly. The one exception is Antigravity's `auto`, which asks before credentials are read (see below).
- **Mutating tools:** `Write`/`Edit` (`kind: "edit"`, title `Write <path> (the whole file)` / `Edit <path>`, with `(every occurrence)` for `replace_all`, `locations: [{path}]`) and `Bash` (`kind: "execute"`, title `Run <command preview>`) raise one pending permission request with options `allow_once` ("Allow once"), `allow_always` ("Always allow in this conversation") and `reject_once` ("Deny"). The card's `rawInput` is the tool's arguments with the workspace Bearer token replaced by `[redacted]` in every string (keys included) and strings over 2000 characters clipped with a `… [truncated; N characters total]` marker; the preview in `title` is clipped to 120 characters, a path in its middle, so that the file name stays. Titles are English for everyone: they are the tool call's own text, as every harness writes it, not words of Leash. The real arguments — not the redacted copy — reach the workspace server only after approval.
- **Decision:** `allow_once` runs this call only (the next call asks again); `allow_always` runs it and remembers `workspace:<Tool>` for that conversation only (`Session.allowed_tools`; another conversation still asks, and `Write` / `Edit` / `Bash` are remembered separately); `reject_once` returns an `isError` tool result (`<tool> was not run: the user denied the request`) and never forwards the call.
- **Fail closed:** a cancelled prompt (`session/cancel`, the tool call's Cancel/Stop, relay disconnect), the agent exiting, a malformed reply, a missing approval gate, or any gate error returns an `isError` tool result naming the reason; the remote `WorkspaceServer` is never called and no file or shell change happens.
- **Session permission mode and Turbo are honored first** (no extra card when the conversation already lets those operations run):

  | Conversation state / mode | `Write`, `Edit` (`kind: edit`) | `Bash` (`kind: execute`) |
  | --- | --- | --- |
  | `auto_approve` (Turbo / `bridge/setAutoApprove`) | allow, no card | allow, no card |
  | `allow_always` already chosen for this tool in this conversation | allow, no card | allow, no card |
  | Claude `auto` | **Claude's Auto classifier reviews** (no extra bridge card if allowed) | **Claude's Auto classifier reviews** (no extra bridge card if allowed) |
  | Antigravity `auto` | allow, no card; **asks** for credentials and agent settings | allow, no card; **asks** for the risky list below |
  | Codex `auto` / `workspace-write` | allow, no card | allow, no card |
  | `accept-edits` / `acceptEdits` / `auto-edit` | allow, no card (Claude prompts once via harness) | **asks** (1 bridge card) |
  | Codex `agent` (Auto review) / `auto-review`, `full-access` / `agent-full-access`; Claude `bypassPermissions`; wildcard `full-auto`, `yolo` | allow, no card | allow, no card |
  | `plan` | refused, no card | refused, no card |
  | `dontAsk` | refused, no card | refused, no card |
  | `default`, Codex `read-only`, unknown mode, no mode | asks (**1 bridge card** with path & diff) | asks (**1 bridge card** with command) |

  Mode ids are normalized (case-insensitive, separators ignored), so `acceptEdits`, `accept-edits` and `ACCEPT_EDITS` are the same mode. `plan` runs no tools; `dontAsk` ("Don't prompt for permissions, deny if not pre-approved") refuses instead of showing a card. The mode is read from the session's mode config option (`configOptions[id=mode].currentValue`), else `modes.currentModeId`, else the last mode chosen on this bridge.

**Per harness:**

- **Claude Code:** when the workspace is enabled for a Claude hub, `claude_session_meta_with_workspace` puts `disallowedTools` on `_meta.claudeCode.options.disallowedTools` (the SDK option, not `settings`, including `PowerShell` and `Monitor`) and adds only the rules for the tools that need no approval `"permissions": {"allow": ["mcp__leash_workspace__Read", "mcp__leash_workspace__Glob", "mcp__leash_workspace__Grep", "mcp__leash_workspace__ReadSkill", "mcp__leash_workspace__BashOutput", "mcp__leash_workspace__KillShell"]}` (plus exact names of `local_mcp` tools marked `readOnlyHint: true`, never a wildcard) to `claudeCode.options.settings`. Mutating `leash_workspace` (`Write`, `Edit`, `Bash`) and `local_mcp` tools are intentionally **not** in `permissions.allow`: in Claude's Auto mode, Claude's own classifier evaluates them (and if escalated, Claude's card is shown); in `default` mode (or `execute` in `acceptEdits`), the bridge answers Claude's harness permission prompt without a card and lets the bridge's own gate ask with the real arguments (re-checking the mode on arrival, so switching to `plan` or `dontAsk` in between still refuses, and parallel or harness-unprompted calls each get their own card); `plan` and `dontAsk` refuse in every case.
- **Antigravity (`agy`):** modes are `default`, `accept-edits`, `auto`, `plan` (Leash switches new `agy` sessions to its `auto` default). `agy` calls MCP tools through `call_mcp_tool` with structured `{ServerName, ToolName, Arguments}` (older/eager form `mcp_leash_workspace_<Tool>`) and escalates mutating MCP calls via `_meta.antigravity.autoReview.trigger.type = "default_fallback"` even in `auto` and `accept-edits` (and asks for read-only tools in `default`).
  - **Recognition:** `ExtensionHost` gives each `agy` stdio session a unique per-session wire name (`leash_workspace_<8-hex>`, `team_<8-hex>`, `project_<8-hex>`, `local_mcp_<8-hex>`) so multiple sessions in one `agy` process never collide. `workspace/agycall.rs` is the sole recognizer and `toolCallId` tracker: it matches only the session's active wire name(s) from `ExtensionHost` (never prefix-matching `"leash_workspace"`) and turns recognized calls into the normalized workspace tool shape for tool rows and requests alike, so both show the path with the diff or the whole command. A title alone proves nothing, and a call that contradicts itself is not tied.
  - **`auto`:** a request tied to a tool of `leash_workspace` is answered with `allow_once` without a card only when `_meta.antigravity.autoReview` is absent or an unjudged `default_fallback` escalation (and `allow_once` is offered). A real reviewer trigger (such as `force_ask_hook`, `secure_mode`, `cross_project_isolation`) or non-`escalated` decision keeps `agy`'s own card (rewritten with the real command/diff; approving it once does not raise a second bridge card). For unjudged calls, the bridge's own gate decides with the real arguments and raises its own card for what `workspace/risk/mod.rs` lists. A request that is not tied, or offers no `allow_once`, keeps its card, and the log says what it was made of once per session (names and keys, no values): `unrecognized permission request in Auto on workspace conversation, its card stays: …`. The first one that is tied is logged too: `Antigravity's requests for the workspace's tools are left to the bridge's gate in Auto; the first one, for …`.
  - **`accept-edits`:** `Write`/`Edit` are answered `allow_once` with no card when unjudged (real reviewer escalations keep `agy`'s card), and `Bash` defers to the single bridge card showing the real command. **`default`:** `Write`/`Edit`/`Bash` defer to the single bridge card with the real command, path, and diff. **`plan`:** mutating tools are refused with no card; read-only / background-control tools (`Read`, `Glob`, `Grep`, `BashOutput`, `KillShell`, `ReadSkill`) never show a card outside `plan` (except credentials in `auto`), while `plan` keeps its present behaviour. Foreign MCP servers and `local_mcp` are unaffected and keep asking as before.

**What Antigravity's `auto` still asks about** (`workspace/risk/mod.rs`, one function; it knows sh, PowerShell and cmd and looks through chains, pipes, `sh -c`, `cmd /c`, `powershell -Command`, command substitution, `xargs`, `find -exec`, `uv run`, `docker exec`, `npx` and the like). It is worked out only there: for other agents and modes no command is taken apart:

| Kind | Examples |
| --- | --- |
| Git | `push`, `reset --hard`, `clean`, `branch -D`, `checkout` / `restore` of `.` or a folder (a name without an ending counts as one), `rebase` (not `pull --rebase`), `commit --amend`, `stash drop`, `worktree prune`, `gc`, anything with `--force` |
| Deleting | recursive or by wildcard, except plain relative build output (`build`, `target`, `.gradle`, `node_modules`, `__pycache__`, `dist`, `.next`, `.nuxt`, `.turbo`, `.pytest_cache`, `coverage`, `*.pyc`; not below a `src`) and paths with a name of their own below `/tmp`, `$TMPDIR`, `%TEMP%`; disk tools; `prisma migrate reset`, `dropdb`, `redis-cli flushall`, `manage.py flush` |
| Processes | `kill` (not `kill $!` after a `&` in the same command), `taskkill`, `Stop-Process`, `kill-port`, `docker stop`, services, shutdown, Leash and the bridge |
| Software | package managers, global npm, pip without a venv, installers, editor extensions, `adb install` |
| System | registry, PATH, scheduled tasks, firewall, proxy, shell profiles, global git and npm settings, `LaunchAgents`, `chmod -R` outside of the folder |
| Sending | `npm publish`, `gh` and cloud tools other than reading, `curl` with a body or a file (not to this computer), `scp`, `ssh`, scripts named `deploy`, `publish` or `release` |
| Fetched code | a download that is run; `npx`, `bunx`, `uvx`, `pnpm dlx` with anything but the usual tools of a project (`TOOLS`), also when the project has it installed |
| Elevation | `sudo`, `runas`, `-Verb RunAs` |
| Credentials | `.ssh`, `.env`, `gradle.properties` of the home folder, keychains, variables named like a secret; for `Read` and `Grep` too. Listing such files or handing them on (`ls`, `--env-file`) does not ask |
| Settings | writing `.claude/settings*`, `.git`, `.gemini`, `.codex`, `.mcp.json` and other files that say what an agent may do or that run by themselves; commands that only read them run |
| Unclear | what could not be taken apart with confidence, encoded PowerShell, more than eight programs that run each other, a command that would take too long to look through |

"Always allow" on such a card is kept for that very call only, and an "always" for the whole tool does not cover it. This guards against accidents; it is no security boundary against an agent that wants to get around it. File tools outside of the workspace folder need no question: that computer refuses them. The shell is known once the computer has told about its project, and kept with the conversation's text (`kept.rs`), so a restart of the bridge does not lose it; until then a command is read as each of the three, and asks when one of them would.
- **Codex:** modes are `read-only`, `auto` / `workspace-write` (workspace access), `agent` / `auto-review` (Auto review), `full-access` / `agent-full-access`. Workspace access, Auto review and full access let `Write`/`Edit`/`Bash` run without a bridge card; `read-only` asks for all three (the user chose read-only, so the card is the place to allow a one-off change); `plan`/`dontAsk` are refused if a harness ever reports them.

### Why native `Read/Write/Edit/Bash` on the Mac mini cannot do this — and why SMB does not solve it

- **Native tools run where the agent process runs.** Claude Code, Antigravity and Codex execute their built-in `Read` / `Write` / `Edit` / `Glob` / `Grep` / `Bash` inside their own process (or a child it spawns) on the Mac mini. A Leash bridge on the Mac mini cannot intercept or relocate those syscalls; the ACP connection only carries session/prompt/permission traffic, not tool execution.
- **An SMB share to the Windows PC only moves files.** Mounting `D:\Projects` on the Mac mini would make file reads/writes go over SMB, but `Bash`/builds/tests would still run on the Mac mini's 256 GB M4 with none of the Windows PC's 96 GB RAM, 4 TB disk or 9070XT GPU — which is the whole reason Jerry wants the tools on Windows. It also adds SMB permission/symlink/performance problems the path-confined MCP server avoids.
- **What is reused natively instead:**
  - **Native prompts:** Antigravity keeps its built-in system prompt (`excludeDefaultComponents: false`); Claude Code and Codex keep their own system prompt with only one appended paragraph.
  - **Tool schemas and names:** the MCP tools take the arguments of Claude Code's own and answer in the same words, so the models' training on those tools carries over. In Claude the built-in names themselves lead to them (`toolAliases`, below).
  - **Session history:** conversations stay in the agents' normal ACP sessions and in Leash's existing history — nothing new to store.
  - **Approval flow:** Leash's native `session/request_permission` card is the single gate. Mutating `leash_workspace` tools (`Write`/`Edit`/`Bash`) are gated by the bridge itself through the same hub pending/request/reply/resolved path and the same session mode/Turbo/allow-always rules as a harness tool call; read-only tools never ask. Claude Code's `permissions.allow` lists only the read-only tools so Auto mode's classifier still evaluates mutating calls, while in default mode the bridge defers Claude's prompt to its own gate so only one card is shown.

### Per-agent guidance helpers and launch wiring (`workspace/agentcfg.rs`)

Pure, unit-tested functions; the reference appendix is `PROMPT_APPENDIX`:

> You are connected to the user's remote workspace on another computer. Your file and shell tools (`Read`, `Write`, `Edit`, `Glob`, `Grep`, `Bash`) are served by the `leash_workspace` MCP server and act on that computer. Your local working directory on the bridge host does NOT contain the user's remote workspace files; use these tools for every file and command of the workspace.

`cli/serve.rs` classifies each hub (`family_of`: id/label/kind/`is_agy`) and applies `launch_plan(...)` only when the workspace is enabled for that agent (`workspace.agents` is present and contains the agent id). When the workspace is off or the agent is not allowed, the plan is the identity — identical launch args and `sessionMeta` to `main`, no files written.

- **Claude Code** — `claude_disallowed_tools()` returns `["Read", "Write", "Edit", "MultiEdit", "Glob", "Grep", "Bash", "NotebookEdit", "PowerShell", "Monitor"]`, and `CLAUDE_WORKSPACE_ALLOW_RULES` allows only `["mcp__leash_workspace__Read", "mcp__leash_workspace__Glob", "mcp__leash_workspace__Grep", "mcp__leash_workspace__ReadSkill", "mcp__leash_workspace__BashOutput", "mcp__leash_workspace__KillShell"]` (plus exact names of `local_mcp` tools marked `readOnlyHint: true`, never `mcp__local_mcp__*`). When the workspace is enabled for a Claude hub, `claude_session_meta_with_workspace` merges `disallowedTools` into `_meta.claudeCode.options.disallowedTools` (the SDK option, preserving any existing entries) and merges the read-only allow rules into `_meta.claudeCode.options.settings.permissions.allow` (preserving existing `permissions` keys, `allow` entries, and other settings such as `--code-mode` `env`). `ExtensionHost` passes that `_meta` on `session/new`, `session/load`/`resume` and undo forks. Mutating `leash_workspace` and `local_mcp` tools remain subject to Claude's Auto mode classifier and the bridge gate in default mode without double-prompting. Launch args are unchanged.
- **Claude Code, names** — `claude_tool_aliases()` goes into the SDK option `toolAliases` beside `disallowedTools`: a call of `Read`, `Write`, `Edit`, `Glob`, `Grep` or `Bash` goes to `mcp__leash_workspace__…`, so skills, prompts and subagents that name the built-in tools work. Checked against Claude Code 2.1.353:
  - Such a call still asks for permission under its MCP name, so the bridge's gate, the read-only allow rules and Claude's Auto classifier apply as before.
  - Aliases are not looked through in a subagent's `tools:` line: one that lists `Read` would get no tool. `workspace/subagents.rs` therefore hands Claude the user's own subagents (`~/.claude/agents/*.md` of the bridge's computer) again through the SDK option `agents`, with the workspace names added. A definition with a key it does not know, or with command rules such as `Bash(git *)`, stays as it is, without these tools, rather than lose a restriction.
  - Every conversation still gets an "Environment" note with the bridge's folder and system, which cannot be switched off. The project's context says that they are the bridge's.
  - MCP tools are hidden behind a tool search unless their definition carries `_meta["anthropic/alwaysLoad"]`; the workspace's do.
- **Antigravity** — `antigravity_agent_fields()` returns `{"excludeDefaultComponents": false, "tools": [], "inheritMcp": true}`, and `antigravity_agent_markdown("leash_workspace")` wraps it as a custom agent definition for `--agent leash_workspace`:

  ```markdown
  ---
  name: leash_workspace
  description: Remote workspace (files and shell on the Windows workspace machine)
  excludeDefaultComponents: false
  tools: []
  inheritMcp: true
  ---

  <PROMPT_APPENDIX>
  ```

  **Gated opt-in:** this wiring is off unless `"workspace": {"antigravityAgent": true}` is set, because the exact `agy` frontmatter keys and `--agent` flag still need a live check on Jerry's `agy` version. With the opt-in on and the workspace enabled for `agy`, the bridge writes the definition to `<agy data dir>/agents/leash_workspace.md` (via `config::write_private`, creating the directory) and appends `--agent leash_workspace` to `agy acp`'s args. If the args already pass `--agent`, nothing is written or added; if the data dir is unknown or the file cannot be written, the args are left unchanged and the reason is logged. The definition keeps Antigravity's native system prompt (`excludeDefaultComponents: false`), removes built-in file/shell tools (`tools: []`), and inherits the bridge's MCP servers (`inheritMcp: true`).
- **Codex** — `prompt_appendix_for("codex")` returns the appendix plus one sentence: "Do not use local file or shell tools for the project: run every file and shell operation through the `leash_workspace` MCP tools instead." Codex has no simple `disallowedTools` switch for local built-ins, so only the prompt appendix is used (already injected through `instructions()`); no `disallowedTools` denylist and no launch-arg change are applied. Do not put `mcp__leash_workspace__*` in `disallowedTools` — Codex only accepts qualified MCP names there and denying them disables the very tools that reach the workspace.
- `prompt_appendix_for(agent_id)` is what `WorkspaceExtension::instructions` returns per conversation; `guidance_for(agent_id)` bundles the appendix + switches for documentation/printing.

### Cards

A harness reports a workspace call as a call of an MCP server ("leash_workspace: Edit", kind `other`, `{server, tool, arguments}` from Codex, or `call_mcp_tool` from agy). `workspace/cards.rs` puts it into the shape of the ordinary tool before it is recorded and sent: `Edit src/a.ts` with its diff, the command as the title of a `Bash`, file text as a code block. That covers live updates, subagents and approval requests, for every harness; the apps need nothing for it. The bridge's own approval cards carry the diff of an `Edit` or `Write` as well.

### What a computer can do

A desktop app announces `abilities` (`WorkspaceAbility`) with its folders. The bridge asks only for what was announced. `tools` stands for the tools above, `backgroundCommands` and `projectContext` for the sections after it. An app or a CLI from before this answers no tool call: the agent is told at once to have Leash updated on that computer. The Windows app and the Mac app announce all three. The Mac app also announces `sameComputer` (next section); a client without it is simply never taken to be on the bridge's computer.

### A project here, an agent in a container here

A project in a folder of the bridge's own computer can give a task to an agent that does not see that computer's files, such as Claude Code in a container. Nobody has to name a folder: the bridge binds that one task to the Leash app on the same computer, with the project's folder (`projects/own.rs`). The project and its other tasks stay as they are. The order is: a folder that was named, a folder remembered for that agent, then this. Folder permissions, approval cards and the risk gate are those of every conversation bound to a computer; no MCP servers or Skills come with it, as nobody chose any.

- **That the app is on this computer** (`workspace/own.rs`, `MacSameComputer.swift`): the bridge writes a random word into a file in the user's own temporary folder (`DARWIN_USER_TEMP_DIR`, mode 0700), and the app says what is in it. Both ask their own system for the folder; only the file's random name and the word go over the wire. The proof belongs to the connection. Once work was bound this way, a connection under the same peer id that has not shown it gets none of it (`ownOnly` in `workspace-sessions.json`). Name, platform and address count for nothing. It does not protect against another program of the same user on this computer, nor against a client with the bridge's token that relays the word through a second bridge the app is connected to. Only a bridge on macOS can ask.
- **That the agent is in a container here** and not on another machine (`hub/nearby.rs`): its helper fetches a random word from a port the bridge opens on 127.0.0.1 for a moment, by way of `host.docker.internal` or `host.containers.internal`. Anything else counts as another machine, where everything is as before. `"container": true` (or `false`) at the agent in `config.json` says it by hand. The helper in the container must know `host-word`.
- **When it cannot be done** the coordinator is told what the user has to do: open Leash, switch Local Workspace on, or allow the folder. While Local Workspace is off the app says nothing of itself, so the bridge cannot tell that from Leash being closed.

## Still open / needs live verification

1. **Live check on Jerry's machines (Mac mini + Windows PC):** run the tunnel over Tailscale (`--connect` on Windows, `tunnel://` + `workspace.tunnel.listen` on the Mac mini), confirm reconnect after a network drop, and confirm `agy`'s `--agent` flag and the `agents/leash_workspace.md` location/frontmatter keys before enabling `"antigravityAgent": true`.
2. **Harness-level MCP prompts in live runs:** verify on Jerry's `agy` / Claude Code / Codex versions whether the harness itself still asks permission for `leash_workspace` MCP calls (for example a Claude org `ask` rule; for `agy` the shape of the request comes from its issues #1450/#1488 and has not been seen from Jerry's own version: the log lines above show it). Claude Code's settings allow only read-only `leash_workspace` tools; in Auto mode Claude's classifier decides mutating calls, and in default mode the bridge defers Claude's prompt to its own gate.
3. A Relay-relayed tunnel variant (no Tailscale at all) and any UI status/approval additions would be a separate protocol change (`protocol/` is untouched here).
4. Keep the Phase 1 HTTP contract stable; the tunnel carries the same JSON-RPC bodies, so both transports share one contract.
