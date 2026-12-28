# Remote Workspace MCP (Phase 1 + Phase 2)

Leash's remote workspace lets the bridge running on a Mac mini (256 GB, M4) reach files and shell commands on the powerful Windows PC (96 GB RAM, 4 TB, CPU/GPU builds) through a private network (Tailscale / LAN), without moving accounts or re-authenticating Claude Code / Antigravity / Codex. The agents keep running with their existing local accounts on the Mac mini; only the workspace tools execute on the Windows PC.

## Architecture

```
Mac mini (256 GB, M4)                                  Windows PC (workspace machine)
┌───────────────────────────────────────────┐          ┌────────────────────────────────────────────┐
│ leash-bridge (serve)                      │          │ leash-bridge workspace --root D:\Projects   │
│  + Claude Code / Antigravity / Codex      │          │   Streamable HTTP MCP: POST /mcp            │
│                                           │          │   Bearer token auth (timing-safe compare)   │
│  agent ── stdio relay / MCP over ACP ──▶  │          │   Read Write Edit Glob Grep Bash            │
│  ExtensionHost                            │          │                                             │
│   └─ "workspace" extension                │          │                                             │
│       RemoteWorkspaceClient               │          │                                             │
│       (FetchFn via sidecar Bun fetch,     │          │                                             │
│        Bearer token added here) ──────────┼── HTTP ─▶│ POST /mcp  (Bearer <token>)                 │
└───────────────────────────────────────────┘          └────────────────────────────────────────────┘
              Tailscale / LAN (Phase 3: optional reverse WebSocket tunnel; protocol/ unchanged)
```

- **Phase 1 (already merged in this PR):** `leash-bridge workspace --root <dir> [--bind 127.0.0.1:0] [--token <token>]` serves the six workspace tools over `/mcp` on the workspace machine.
- **Phase 2 (this PR):**
  - The Mac mini bridge attaches the remote workspace as its own `ExtensionHost` extension named `workspace` (opt-in through config.json / env). The bridge holds the URL and Bearer token; the agent only ever sees tool definitions and results (over the existing stdio `mcp-relay` or MCP over ACP), never the token.
  - Pure per-agent guidance helpers (`bridge-rs/src/workspace/agentcfg.rs`) for Claude Code (`disallowedTools`), Antigravity (custom agent markdown with `excludeDefaultComponents: false`, `tools: []`, `inheritMcp: true`) and Codex (prompt appendix).
  - Unit tests with a real `ExtensionHost` against a real Phase 1 workspace server over loopback: Bearer forwarding, token hiding, per-agent helpers, and zero change when no workspace is configured.
  - No `Cargo.toml` dependency added; `protocol/` untouched; `.github/workflows/*.yml` untouched; `main` untouched.
  - The whole `workspace` module is compiled with `#[forbid(unsafe_code)]` (on `pub mod workspace;` in `main.rs`): zero `unsafe` in all Phase 1 + Phase 2 workspace code. The 6 pre-existing legacy FFI files (`src/cli/mod.rs`, `src/cli/serve.rs`, `src/config.rs`, `src/localtime.rs`, `src/platform.rs`, `tests/cli.rs`) still contain OS `unsafe` and were deliberately left untouched.

## Reuse of existing bridge patterns

The module lives at `bridge-rs/src/workspace/` and adds no dependency to `Cargo.toml`:

- `json::{Value, parse}` and `obj!` keep JSON handling consistent with the rest of the bridge.
- `ws::read_request` parses HTTP request heads, the same way `ext/listener.rs` and the WebSocket server do.
- `rt::spawn` runs the accept loop and one thread per HTTP connection; `rt::Cancel` is the tool's Stop.
- `crypto::{random_b64url, timing_safe_eq}` generates the default token and performs constant-time Bearer comparison.
- `net::{FetchFn, HttpRequest, HttpResponse}` is the bridge's existing outbound HTTP client (the sidecar's Bun `fetch` in production; a test closure in unit tests). `phone::swipt::mcp_answer` parses plain JSON and `text/event-stream` JSON-RPC answers.
- `ext::{Extension, ExtensionHost}` is the same path used by the built-in `team` / `project` extensions: tool names, schemas and results reach the agent exactly like a local MCP server.

## Endpoint and tools (Phase 1 server)

- `POST /mcp`, Streamable HTTP MCP, JSON responses (`application/json`), Bearer token in `Authorization: Bearer <token>` (constant-time comparison, `401` with `www-authenticate: Bearer` otherwise).
- Supported protocol revisions: `2025-06-18`, `2025-03-26`, `2024-11-05` (unknown requested revisions fall back to `2025-06-18`).
- JSON-RPC methods: `initialize`, `ping`, `tools/list`, `tools/call`; notifications get HTTP `202`.
- Non-POST on `/mcp`: `405`. Other paths: `404`. Bodies over 16 MiB: `413`. Request bodies are read by `Content-Length` (no chunked transfer-encoding). An idle connection is dropped after 30 s without a complete request (per-read timeout).
- If `--token` is omitted, a random 32-byte base64url token is generated and printed once at startup (`token: ...`). A token supplied with `--token` is **not** printed (it could end up in a log file via `LEASH_LOG_FILE`); the CLI prints `token: (from --token; not printed)`.

| Tool | Arguments | Behavior |
| --- | --- | --- |
| `Read` | `path`, optional `offset` (1-based, default 1), `limit` (default 500, max 2000) | UTF-8 text only, regular files only, rejects NUL/binary files, returns `line<TAB>text`; output capped at 128 KiB with a truncation note; files over 16 MiB are refused. |
| `Write` | `path`, `content` | Creates parent directories and overwrites atomically (temp file + rename; Windows replace fallback). |
| `Edit` | `path`, `old_string`, `new_string` | Replaces exactly one occurrence; fails if zero or multiple matches; regular files only; files over 16 MiB are refused. |
| `Glob` | `pattern`, optional `path` (default `.`), `limit` (default 500, max 2000) | Walks under `path` without following symlinks; skips `.git`, `target`, `node_modules` by default; sorted paths relative to the root. Supports `*`, `?`, `**`, `[...]`. |
| `Grep` | `pattern`, optional `path`, `glob`, `case_insensitive`, `limit` (default 200, max 2000) | Searches UTF-8 text files under the root with a small built-in regex (literals, `.`, `^`, `$`, `*`, `+`, `?`, `{m,n}`, groups, `|`, character classes, `\d`/`\w`/`\s`); returns `path:line:text`. Binary files, default skipped directories and files over 16 MiB are skipped (a `[skipped N file(s) larger than 16 MiB]` note is appended); output capped at 128 KiB. Patterns are capped at 64 nested groups and 100,000 compiled instructions, and say so instead of exhausting memory/stack. |
| `Bash` | `command`, optional `cwd`, `timeout_ms` (100–300000, default 30000) | Runs `cmd /C <command>` on Windows and `sh -c <command>` on Unix in `cwd` (default root). Captures stdout/stderr up to 128 KiB each with truncation markers, kills the process group on timeout (Unix) / `taskkill /T /F` (Windows) and reaps the child, reports `exitCode`. Reader threads are waited on for at most 1 s after exit, so a background process left holding the pipe marks the output truncated instead of hanging the call. |

## Security boundary

- `Read`, `Write`, `Edit`, `Glob`, and `Grep` are confined to the canonical `--root`: absolute paths, Windows drive-relative paths (`C:foo`), UNC paths (`\\server\share`) and `..` escapes are rejected; NUL bytes in paths are rejected; existing ancestors are canonicalized before use so symlinks cannot escape. Dangling symlinks and symlink escapes are rejected.
- `Glob` and `Grep` do not follow symlinks and skip `.git`, `target`, and `node_modules`.
- `Bash` is intentionally unsandboxed and runs with the privileges of the bridge's OS user. Path confinement applies to the `cwd` argument and the file tools; shell commands themselves can do anything that user can do. Run the workspace server under a dedicated low-privilege account if stronger isolation is needed.
- The server binds `127.0.0.1:0` by default. For remote use, bind to a Tailscale/LAN address, keep the token secret, and never expose the port to the public internet. Tailscale provides transport encryption on the tailnet; the server itself serves plain HTTP.
- Tool arguments and HTTP/JSON bodies are treated as untrusted: the workspace code has no `unsafe`, no panic path on request data, bounded bodies/patterns/outputs, and bounded file loads (16 MiB).

## Running the Phase 1 server (Windows machine)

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

## Phase 2: attaching the remote workspace on the Mac mini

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

- `url` / `token` may also come from `LEASH_WORKSPACE_URL` / `LEASH_WORKSPACE_TOKEN` (config.json wins). Both are required; if only one is present, or the URL is not `http(s)://`, the bridge logs `remote workspace off: ...` once and runs exactly as before.
- `agents` is optional: omit it to attach to every agent that takes an MCP server from the bridge; list agent ids to narrow it. `"enabled": false` turns it off even when env vars are set.
- With nothing configured, the extension is not created at all: `ExtensionHost` is built with the same extension list as before (zero behavior change; covered by a unit test).
- The startup log shows only the URL, e.g. `remote workspace: http://100.x.y.z:7345/mcp (token kept by the bridge)`; the token is never logged.

### How a conversation reaches the workspace

1. When a conversation is created (`session/new`) on an allowed agent, `WorkspaceExtension::attach` returns the binding `{"agent": "<id>"}`. `ExtensionHost` declares the MCP server named `workspace` with a per-conversation relay key/URL (stdio agents) or an ACP serverId (MCP over ACP) — exactly like `team` / `project` / user extensions.
2. The extension's instruction paragraph is appended to the agent's system prompt (ACP `systemPrompt.append`, Antigravity `_meta.antigravity.systemPrompt.append`, or the MCP `instructions` where there is no system-prompt route).
3. `tools/list` from the agent → `RemoteWorkspaceClient::list_tools()` → `initialize` + `notifications/initialized` once, then `tools/list` to the Windows `/mcp` with `Authorization: Bearer <token>`. Answers are cached for 30 s; if the Windows machine is away the last successful list is served so the agent keeps its tools (the failing `tools/call` then reports why).
4. `tools/call` → `RemoteWorkspaceClient::call_tool()` → `tools/call` to `/mcp` with the Bearer token. The remote `{content, isError}` result is passed through; errors become an `isError` tool result for the model (`<tool> failed: ...`), never a broken MCP server.
5. Stop (`Cancel`) before sending → `cancelled before it reached the remote workspace`; Stop during a call → a `notifications/cancelled` is sent in the background (Phase 1's server acknowledges it with 202 and does not abort a running shell).

Timeouts: `initialize` / `tools/list` 20 s; `tools/call` 360 s by default, or the call's own `timeout_ms` (capped at 330 s) + 30 s slack. Errors: HTTP 401/403 → `the remote workspace refused the bridge's token (HTTP 401)`; transport failures and remote response excerpts are clipped to 200 chars and the token is redacted (`[redacted]`) if a server ever echoed it back.

### Why native `Read/Write/Edit/Bash` on the Mac mini cannot do this — and why SMB does not solve it

- **Native tools run where the agent process runs.** Claude Code, Antigravity and Codex execute their built-in `Read` / `Write` / `Edit` / `Glob` / `Grep` / `Bash` inside their own process (or a child it spawns) on the Mac mini. A Leash bridge on the Mac mini cannot intercept or relocate those syscalls; the ACP connection only carries session/prompt/permission traffic, not tool execution.
- **An SMB share to the Windows PC only moves files.** Mounting `D:\Projects` on the Mac mini would make file reads/writes go over SMB, but `Bash`/builds/tests would still run on the Mac mini's 256 GB M4 with none of the Windows PC's 96 GB RAM, 4 TB disk or 9070XT GPU — which is the whole reason Jerry wants the tools on Windows. It also adds SMB permission/symlink/performance problems the path-confined MCP server avoids.
- **What is reused natively instead:**
  - **Native prompts:** Antigravity keeps its built-in system prompt (`excludeDefaultComponents: false`); Claude Code and Codex keep their own system prompt with only one appended paragraph.
  - **Tool schemas and names:** the six MCP tools mirror the native names and core arguments (`Read` with `offset`/`limit`, `Write`, `Edit` with `old_string`/`new_string`, `Glob`, `Grep`, `Bash`), so the models' training on those tools carries over.
  - **Session history:** conversations stay in the agents' normal ACP sessions and in Leash's existing history — nothing new to store.
  - **Approval flow:** no second approval UI. Decisions about `workspace` tool calls use the harness's existing permission handling, and Leash's ACP `session/request_permission` path to the phone is unchanged. (If a harness never asks for MCP tool approvals, gating destructive workspace tools is left to Phase 3 rather than inventing a new UI here.)

### Per-agent guidance helpers (`workspace/agentcfg.rs`)

Pure, unit-tested functions; the reference appendix is `PROMPT_APPENDIX`:

> You are connected to the user's remote workspace via the `workspace` MCP server. Your local working directory is an isolated empty stub on the server and does NOT contain the user's files. Always use the `workspace` MCP tools (`Read`, `Write`, `Edit`, `Glob`, `Grep`, `Bash`) to inspect and modify files or run commands in the user's workspace.

- **Claude Code** — `claude_disallowed_tools()` returns `["Read", "Write", "Edit", "MultiEdit", "Glob", "Grep", "Bash", "NotebookEdit"]`; `claude_settings_fragment()` returns `{"disallowedTools": [...]}` for the session's `_meta.claudeCode.options.settings` (the same place `config.rs` already puts Claude Code settings). The `workspace` MCP tools remain allowed and take over file/shell work.
- **Antigravity** — `antigravity_agent_fields()` returns `{"excludeDefaultComponents": false, "tools": [], "inheritMcp": true}`, and `antigravity_agent_markdown("workspace")` wraps it as a custom agent definition for `--agent workspace`:

  ```markdown
  ---
  name: workspace
  description: Remote workspace (files and shell on the Windows workspace machine)
  excludeDefaultComponents: false
  tools: []
  inheritMcp: true
  ---

  <PROMPT_APPENDIX>
  ```

  `excludeDefaultComponents: false` keeps Antigravity's native system prompt; `tools: []` removes the built-in file/shell tools; `inheritMcp: true` inherits the MCP servers (`workspace`) the bridge attaches. **The exact frontmatter keys still need a live check on Jerry's `agy` version** before relying on them.
- **Codex** — `prompt_appendix_for("codex")` returns the appendix plus one sentence: "Do not use local file or shell tools for the project: run every file and shell operation through the `workspace` MCP tools instead." Codex has no simple `disallowedTools` switch for local built-ins, so the instruction rides in the prompt (and its local `cwd` should be an empty stub). Do not put `mcp__workspace__*` in `disallowedTools` — Codex only accepts qualified MCP names there and denying them disables the very tools that reach the workspace.
- `prompt_appendix_for(agent_id)` is what `WorkspaceExtension::instructions` returns per conversation (Codex gets the extra sentence; others the plain appendix), and `guidance_for(agent_id)` bundles the agent's appendix + switches for documentation/printing.

## Phase 3 (not in this PR)

1. **Reverse WebSocket tunnel (bridge-side only, no `protocol/` change).** When the Mac mini cannot reach the Windows `POST /mcp` over Tailscale/LAN, the Windows `leash-bridge workspace` dials out to the Mac mini bridge and registers as the workspace peer. Minimal wire design, reusing `ws.rs` framing:
   - Windows → Mac mini: `workspace_register {"id": "<peer-id>", "root": "D:\\Projects", "version": "..."}` (auth: existing bridge token or a shared secret; never the MCP token in clear).
   - Mac mini → Windows: `workspace_request {"id": 7, "body": "<raw MCP JSON-RPC string>"}` → Windows → Mac mini: `workspace_response {"id": 7, "status": 200, "body": "..."}`; `ping`/`pong` every 20 s.
   - On the Mac mini, the tunnel sits behind the same `FetchFn` seam `RemoteWorkspaceClient` already uses, so the extension and tests stay as they are. This avoids touching `protocol/` and the iOS/Android clients; a Relay-relayed variant (no Tailscale at all) and any UI status/approval additions would be a separate protocol change.
2. **Wire the per-agent helpers into launch configuration**: Claude Code `disallowedTools` settings, an Antigravity `--agent` definition (after the live `agy` check), Codex empty-stub `cwd` + prompt.
3. **Approval gating for destructive tools (`Write`, `Edit`, `Bash`)** via the existing ACP permission path when the harness does not ask for MCP tool approvals itself.
4. Keep the Phase 1 HTTP contract stable; add an end-to-end scenario test running two bridges (workspace server + mock agent through the extension).
