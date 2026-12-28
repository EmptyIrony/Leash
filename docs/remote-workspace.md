# Remote Workspace MCP (Phase 1)

Phase 1 adds a standalone workspace MCP server to `bridge-rs`. It lets a bridge running on one machine (for example, Jerry's Mac mini) reach files and shell commands on another powerful machine (the Windows PC with 96 GB RAM and 4 TB storage) through a private network, without moving accounts or re-authenticating Claude Code / Antigravity / Codex.

## Architecture

```
Mac mini (256 GB, M4)                         Windows PC (workspace machine)
┌─────────────────────────────────────┐       ┌──────────────────────────────────────────┐
│ leash-bridge                        │       │ leash-bridge workspace --root D:\Projects │
│  + Claude Code / Antigravity / Codex │       │   Streamable HTTP MCP: POST /mcp         │
│                                     │       │   Bearer token auth                      │
│  agent MCP client ── private net ───┼──────▶│   Read Write Edit Glob Grep Bash         │
└─────────────────────────────────────┘       └──────────────────────────────────────────┘
        Tailscale / LAN (Phase 2: reverse tunnel for Relay)
```

- **Phase 1 scope:** `leash-bridge workspace --root <dir> [--bind 127.0.0.1:0] [--token <token>]` starts the server on the workspace machine and exposes the six tools over `/mcp`.
- **Not in Phase 1:** automatic `ExtensionHost` attachment on the Mac mini, reverse WebSocket tunnel / Relay transport, and generated per-agent session options. These are Phase 2 work; `protocol/` is unchanged in Phase 1.
- **No provider-account sharing:** the agents keep running with their existing local accounts on the Mac mini. Only the workspace tools execute on the Windows PC.

## Reuse of existing bridge patterns

The module lives at `bridge-rs/src/workspace/` and adds no dependency to `Cargo.toml`:

- `json::{Value, parse}` and `obj!` keep JSON handling consistent with the rest of the bridge.
- `ws::read_request` parses HTTP request heads, the same way `ext/listener.rs` and the WebSocket server do.
- `rt::spawn` runs the accept loop and one thread per HTTP connection.
- `crypto::{random_b64url, timing_safe_eq}` generates the default token and performs constant-time Bearer comparison.
- The HTTP listener mirrors `ext/listener.rs`: loopback by default, one POST per MCP message, `connection: close`, bounded request body (16 MiB), and best-effort body draining before an error reply to avoid Windows `WSAECONNRESET`.

Like the `ext/` and `phone/` designs, the eventual Phase 2 child process can attach this server as a bridge-owned MCP extension so the agent sees tools, not the workspace token. Phase 1 deliberately serves the HTTP endpoint directly so it can be validated independently.

## Endpoint and tools

- `POST /mcp`, Streamable HTTP MCP, JSON responses (`application/json`), Bearer token in `Authorization: Bearer <token>`.
- Supported protocol revisions: `2025-06-18`, `2025-03-26`, `2024-11-05` (unknown requested revisions fall back to `2025-06-18`).
- JSON-RPC methods: `initialize`, `ping`, `tools/list`, `tools/call`; notifications get HTTP `202`.
- Missing/incorrect Bearer token: `401`. Non-POST on `/mcp`: `405`. Other paths: `404`.
- If `--token` is omitted, a random 32-byte base64url token is generated and printed at startup. The CLI prints the canonical root, URL, and token.

| Tool | Arguments | Behavior |
| --- | --- | --- |
| `Read` | `path`, optional `offset` (1-based, default 1), `limit` (default 500, max 2000) | UTF-8 text only, rejects NUL/binary files, returns `line<TAB>text`; output capped at 128 KiB with a truncation note. |
| `Write` | `path`, `content` | Creates parent directories and overwrites atomically (temp file + rename; Windows replace fallback). |
| `Edit` | `path`, `old_string`, `new_string` | Replaces exactly one occurrence; fails if zero or multiple matches. |
| `Glob` | `pattern`, optional `path` (default `.`), `limit` (default 500, max 2000) | Walks under `path` without following symlinks; skips `.git`, `target`, `node_modules` by default; sorted paths relative to the root. Supports `*`, `?`, `**`, `[...]`. |
| `Grep` | `pattern`, optional `path`, `glob`, `case_insensitive`, `limit` (default 200, max 2000) | Searches UTF-8 text files under the root with a small built-in regex (literals, `.`, `^`, `$`, `*`, `+`, `?`, `{m,n}`, groups, `|`, character classes, `\d`/`\w`/`\s`); returns `path:line:text`. Binary files and default skipped directories are ignored; output capped at 128 KiB. |
| `Bash` | `command`, optional `cwd`, `timeout_ms` (100–300000, default 30000) | Runs `cmd /C <command>` on Windows and `sh -c <command>` on Unix in `cwd` (default root). Captures stdout/stderr up to 128 KiB each with truncation markers, kills the process group on timeout, and reports `exitCode`. |

## Security boundary

- `Read`, `Write`, `Edit`, `Glob`, and `Grep` are confined to the canonical `--root`: absolute paths are rejected, `..` cannot pop above the root, and existing ancestors are canonicalized before use so symlinks cannot escape. Dangling symlinks and symlink escapes are rejected.
- `Glob` and `Grep` do not follow symlinks and skip `.git`, `target`, and `node_modules`.
- `Bash` is intentionally unsandboxed and runs with the privileges of the bridge's OS user. Path confinement applies to the `cwd` argument and the file tools; shell commands themselves can do anything that user can do. Run the workspace server under a dedicated low-privilege account if stronger isolation is needed.
- The server binds `127.0.0.1:0` by default. For remote use, bind to a Tailscale/LAN address, keep the token secret, and never expose the port to the public internet. Tailscale provides transport encryption on the tailnet; the server itself serves plain HTTP.

## Running it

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

## Per-agent behavior (Phase 2 wiring plan)

The Mac mini keeps its existing agent accounts and login state. Phase 2 should attach the `workspace` MCP server per session via `ExtensionHost` and avoid rewriting the user's local installs:

- **Claude Code:** attach `workspace` and pass `disallowedTools` for the conflicting built-ins (`Read`, `Write`, `Edit`, `MultiEdit`, `Glob`, `Grep`, `Bash`, `NotebookEdit`) so calls go to the remote workspace MCP. Append a short prompt appendix explaining that the local working directory is a stub and the `workspace` tools target the remote machine.
- **Antigravity:** launch with `--agent <workspace-agent>` where the agent definition keeps the native system prompt and removes conflicting built-in tools while inheriting MCP servers:
  - `excludeDefaultComponents: false` — do not replace Antigravity's built-in system prompt.
  - `tools: []` — no conflicting built-in file/shell tools.
  - `inheritMcp: true` — inherit MCP servers, including `workspace`.
  - Add the same short prompt appendix pointing at the remote workspace tools.
- **Codex:** run with an empty stub directory as its local `cwd`, configure `workspace` as an MCP server, and append the prompt appendix telling Codex that files live in the remote workspace and must be accessed through the `workspace` MCP tools. Do not put `mcp__workspace__*` in `disallowedTools` (Codex only accepts qualified MCP names there, and denying them disables the very tools that reach the workspace); if local shell access must be removed, disable local shell/unified-exec features in launch configuration instead.

The prompt appendix used by the reference design:

> You are connected to the user's remote workspace via the `workspace` MCP server. Your local working directory is an isolated empty stub on the server and does NOT contain the user's files. Always use the `workspace` MCP tools (`Read`, `Write`, `Edit`, `Glob`, `Grep`, `Bash`) to inspect and modify files or run commands in the user's workspace.

## Phase 2 next steps

1. Create a bridge extension/registration that exposes the remote workspace MCP server to conversations on the Mac mini through `ExtensionHost`, so agents receive tools through the bridge without handling the token.
2. Add a reverse WebSocket tunnel (following the `phone/` request/response and `ws.rs` patterns) so the Mac mini can reach the Windows server even when neither Tailscale nor LAN direct routing is available (for example via the existing Relay).
3. Generate the per-agent session configuration described above (Claude Code `disallowedTools`, Antigravity `--agent` definition with `excludeDefaultComponents: false` + `tools: []` + `inheritMcp: true`, Codex empty stub + prompt) and keep the user's existing accounts untouched.
4. Add approval gating for destructive tools (`Write`, `Edit`, `Bash`) through the bridge's ACP permission path before the call reaches the remote machine.
5. Keep the Phase 1 HTTP contract stable and add end-to-end tests for the Mac mini → private network → Windows flow.
