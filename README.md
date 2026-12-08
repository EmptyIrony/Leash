# Leash (拴绳) — control your coding agents from your phone

[简体中文](README.zh-CN.md)

Personal native client (iOS, Android and macOS) for **Antigravity (`agy`)** and **Claude Code**.
The phone connects over Tailscale or LAN to a lightweight **bridge** (Node.js 20+) running on your computer (macOS, Linux, or Windows), which drives official `agy acp` and `claude-agent-acp` using your existing local login—no OAuth tokens are copied anywhere.

```
iPhone (SwiftUI)    ─┐
                     ├─ WebSocket + Bearer token (Tailscale / LAN) ─▶  bridge (Node)  ─stdio JSON-RPC─▶  agy acp, claude-agent-acp
Android (Compose)   ─┘   (system Tailscale app or built-in tsnet)
```

## Layout

| Path | Description |
|---|---|
| `bridge/` | Node.js bridge (macOS, Linux, Windows): agent lifecycle, session cache, multi-device fan-out, approvals; `test/` uses a mock agent |
| `ios/` | Xcode project (SwiftUI, iOS 26 / macOS 26): main app, Live Activity, Apple Watch app, and the Mac app (`LeashMac`, shares the iPhone app's sources) |
| `android/` | Gradle project (Kotlin, Jetpack Compose, minSdk 29): main app + `:tailnet` Go module; see `PLAN.md`, `PROGRESS.md`, `DESIGN.md` |
| `tailnet/` | Go module (`tsnet`) compiled via `gomobile` into an AAR / xcframework for built-in Tailscale; see `tailnet/README.md` |
| `design/` | App icon SVG sources (`tools/make-icon.mjs` renders them into the iOS and Mac icon assets) |
| `tools/` | Developer utilities: `embed-preview.mjs` (widget preview) and `make-icon.mjs` |

---

## Bridge

Runs on macOS, Linux, and Windows (Node.js 20+; Node 22.5+ recommended on Windows for built-in `node:sqlite`). Only `bridge/` is needed on the host computer.

```bash
cd bridge
npm install
node src/index.mjs doctor     # check Node, agents, network, Bark (read-only)
node src/index.mjs            # start in foreground and print pairing QR code
node src/index.mjs pair       # print pairing QR code and leash:// link again
node src/index.mjs rotate     # rotate auth token (requires re-pairing)
```

* **Config**: `~/.leash/config.json` (`%USERPROFILE%\.leash\config.json` on Windows) stores `port`, `token`, `bind`, optional `agents`, `bark`, and `quota`.
* **Networking**: `bind: "auto"` listens on `127.0.0.1`, Tailscale (`100.x`), and LAN (`192.168.x`) addresses (falling back to `0.0.0.0`). On Windows, allow Node.js on **Private** networks when Windows Firewall prompts.
* **Auto-detection vs. explicit config**: Without `agents` in `config.json`, the bridge auto-detects `agy` and local Claude Code and Codex adapters. Running `add-agy`, `add-claude`, `add-codex`, `remove-claude`, or `remove-codex` writes an authoritative `agents` list.

### Background Autostart

| OS | Install / Uninstall | Log Path |
|---|---|---|
| macOS | `bash scripts/install-launchagent.sh` (`uninstall` to remove) | `~/Library/Logs/leash-bridge.log` |
| Linux | User systemd service or `pm2` | User-configured |
| Windows | `powershell -ExecutionPolicy Bypass -File scripts\install-windows-task.ps1` (`-Uninstall` to remove) | `%USERPROFILE%\.leash\bridge.log` |

### Agents

* **Antigravity (`agy`)**:
  * Uses `agy acp --app-data-dir antigravity` when `~/.gemini/antigravity` exists (replays desktop history), otherwise `agy acp`. If `--app-data-dir` triggers *Authentication required* (`google-antigravity/antigravity-cli#1672`), set `args: ["acp"]` in `config.json` or run `node src/index.mjs add-agy [command]`.
  * **Quota** (`node src/index.mjs quota`): Fetched on demand only (`bridge/quota`, 2 min cache) by spawning a hidden `agy --settings '{"statusLine":…}'` TUI via `script` (Unix) or PowerShell ConPTY (Windows). Disable with `"quota": {"enabled": false}`.
  * **Desktop busy lock** (`bridge/src/agylock.mjs`): Refuses phone edits (`-32020`) while the desktop app is actively running a turn (`presence/<id>.lock` held outside our `agy acp` tree **and** `conversation_summaries.db` busy), pushing `session_unlocked` when done.
  * **Turbo & embeds**: Per-conversation auto-approval (`auto` mode + bridge approval) and `<agent-embed src="file://…">` HTML widgets (preview with `node tools/embed-preview.mjs <widget.html> out.html dark`).
* **Claude Code**:
  * **Local**: Install `@agentclientprotocol/claude-agent-acp` into `~/.leash/claude-acp` (`npm install --prefix ~/.leash/claude-acp @agentclientprotocol/claude-agent-acp`) with `claude` CLI logged in, then restart the bridge (or run `node src/index.mjs add-claude`). Never uses `npx`.
  * **Remote (SSH / zsh)**: `node src/index.mjs add-claude --fn <zsh-fn> --repo <remote-leash-path> --home <remote-home> [--code-mode]` (or pass `ssh -T user@host` instead of `--fn`). Uses `bridge/remote/helper.mjs` for browsing, uploads, `/btw`, and quota (`claude -p /usage`).
  * Supports ACP mid-turn steering, subagents, `/btw <question>` (throwaway fork), and external session busy locks (Linux PID namespace).
* **Codex**:
  * **Local**: Install `@agentclientprotocol/codex-acp` into `~/.leash/codex-acp` (`npm install --prefix ~/.leash/codex-acp @agentclientprotocol/codex-acp`), make sure Codex is signed in (`~/.codex`, shared with the CLI and app; otherwise `codex login`, or `~/.leash/codex-acp/node_modules/.bin/codex login` without a CLI; `OPENAI_API_KEY` / `CODEX_API_KEY` are ignored, and the phone cannot sign in), then run `node src/index.mjs add-codex` and restart the bridge. Never uses `npx`.
  * The adapter runs the Codex it bundles and shares `~/.codex` (login, config, sessions) with the CLI; set `"env": {"CODEX_PATH": "/path/to/codex"}` on the entry to run the installed one instead.
  * Uses Codex's own approval modes (Read-only, Workspace access, Auto review, Full access) instead of Turbo. Supports mid-turn steering, subagents, and Phone Use. Lists and resumes Codex's interactive conversations (CLI, app); `codex exec` runs are not listed. Model, effort and mode reset to Codex's defaults when a conversation is reloaded.

### Platform Support Matrix

| Feature | macOS | Linux | Windows | Notes |
|---|---|---|---|---|
| **Core ACP / prompts / approvals / uploads / embeds** | Yes | Yes | Yes | Windows supports `.exe`/`.cmd`, `taskkill /T /F`, `C:\` & `file:///C:/` |
| **`!` shell mode** | Login shell | Login shell | PowerShell | Uses `pwsh`, else `powershell.exe` on Windows; UTF-8 preserved |
| **File browse / read (`safePath`)** | Under `$HOME` | Under `$HOME` | Under `%USERPROFILE%` | Other drives (e.g. `D:\`) are refused |
| **Antigravity (`agy`) quota** | Yes | Yes (`script`) | Yes | Unix uses `script(1)`; Windows uses PowerShell ConPTY |
| **Antigravity (`agy`) desktop busy lock** | Yes | Yes (`lsof`, `ps`, `sqlite3`) | Yes (Node 22.5+ or `sqlite3`) | Windows uses `rstrtmgr.dll`, `Win32_Process`, and `node:sqlite` |
| **Local Claude Code busy lock** | Unsupported | Yes | Unsupported | Relies on Linux `/proc` PID namespaces |
| **Local Claude Code quota & `/btw`** | Yes | Yes | `.exe` only | npm `.cmd` shims fail with direct `execFile` |
| **Remote Claude Code (`add-claude --fn`)** | Yes | Yes (`zsh`) | Unsupported (`--fn`) | Use `ssh -T user@host` prefix on Windows if `ssh` is available |
| **Autostart & Bark** | Yes | Manual / Yes | Yes | Bark is iOS-only; Android uses local notifications |

### Notifications (Bark, iOS)

Android uses its own foreground service and local notifications; iOS uses [Bark](https://github.com/Finb/Bark) as fallback when the app is suspended or not on screen:

```bash
node src/index.mjs bark https://api.day.app/<key>/   # set key (or bare <key>) and send a test push
node src/index.mjs bark encrypt [key|off]            # enable AES-256-CBC (pkcs7, random 16-char IV)
node src/index.mjs bark off                          # disable Bark
```

With encryption enabled, `detail` (conversation/tool titles) defaults to on; without it, pushes omit titles. Self-hosted `bark-server`, `when: "always"`, `sound`, `lang`, and `url` can be configured under `bark` in `config.json`.

---

### Extensions (your own MCP tools)

An extension is an MCP server of your own that the bridge serves to the conversations it creates, with an optional skill text for the agent. Use it for tools that belong to your setup rather than to Leash: an issue tracker with your token, a role per agent. Its code and secrets stay outside this repository; the extension runs in the bridge process and the agent reaches it only through its tools. An agent on the same computer runs as the same user, so it could still read the extension's files: keep hard limits (branch protection, say) on the service itself.

```
agent on this computer (agy, Codex) ─ stdio ─▶ bridge/src/mcp-relay.mjs ─ HTTP on 127.0.0.1, a key per conversation ─▶ bridge ─▶ extension
agent on another computer (Claude Code over SSH) ─ mcp/message (MCP over ACP) ───────────────────────────────▶ bridge ─▶ extension
```

* **Turn one on**: put the module at `~/.leash/extensions/<name>/index.mjs` and name it in `config.json`: `"extensions": {"<name>": {…options}}` (`"enabled": false` turns it off, `"path"` points elsewhere, relative to `~/.leash/extensions`). The bridge loads extensions when it starts; one that fails to load is logged and left out.
* **The module**: its default export receives the options and returns `attach({agentId, agentLabel, cwd})`, `tools(binding)`, `call(tool, args, {binding, agentId, sessionId, cwd, signal})`, and optionally `instructions(binding)`, `title` and `close()`. The header of `bridge/src/extensions.mjs` has the full shape.
* **Which conversations**: `attach()` decides when a conversation is created in Leash. Its answer (the binding: a role, a repository) is kept in `~/.leash/extensions.json` and given again whenever the conversation is reloaded. Conversations started elsewhere (a terminal, the desktop app) never get an extension. Only the tools that `tools(binding)` lists can be called, so each binding can have its own set.
* **Skill text**: `instructions(binding)` goes into the agent's system prompt. Claude Code and Codex get it through ACP's `systemPrompt` (append), agy through `_meta.antigravity.systemPrompt.append`. An agent with neither gets it as the server's MCP instructions. If an agent refuses a changed text when a conversation is reloaded, the conversation opens without the change.
* **Agents**: an agent on the bridge's computer gets a stdio server that it starts itself (`mcp-relay.mjs`, Node only). Every ACP agent takes those; Codex's MCP over ACP fails its handshake (codex-acp 2.13). An agent on another computer cannot reach the relay, so it takes the server over its ACP connection when it has MCP over ACP (Claude Code), and gets no extension otherwise; the log says so.
* The relay's key changes on every reload and every bridge restart. An agent shell that reads it can call only its own conversation's tools.

## Mobile Clients

Both apps support English and Simplified Chinese (`zh-Hans`), lock indicators, mid-turn queueing/steering, inline image rendering, file viewer, `!cmd` shell execution, and built-in Tailscale (`tsnet`).

### iPhone & Apple Watch (`ios/`)

* Open `ios/Leash.xcodeproj`, select your signing team for `Leash`, `LeashLiveActivity`, and `LeashWatch` (free personal team works; `LEASH_BUNDLE_ID` controls bundle IDs), and run on device.
* See [HANDOFF-personal-cert.md](HANDOFF-personal-cert.md) for Live Activity, Dynamic Island, `BackgroundAudio` keep-alive, and WatchConnectivity details.

### Mac (`ios/`, scheme `LeashMac`)

* Same project: pick the `LeashMac` scheme and run on My Mac (macOS 26). It shares the iPhone app's sources (`ios/Leash`); Mac-only code is in `ios/LeashMac`.
* Conversations in a sidebar, the chat beside it, Settings with ⌘, (pair by pasting the `leash://` link from `node src/index.mjs pair`, or just open that link). Return sends, Option-Return starts a new line.
* Closing the window leaves Leash running: it posts its own notifications (with Allow / Deny) and badges the Dock icon while requests wait. With nobody at the Mac it stops counting as "on screen", so Bark still reaches the phone.
* No Live Activity, watch relay or built-in Tailscale on the Mac (use the system Tailscale app or the LAN).

### Android (`android/`)

* Open `android/` in Android Studio (AGP 9.2+) or build via CLI (JDK 17, Android SDK platform 37 / Build Tools 36):
  ```bash
  cd android
  ./gradlew assembleDebug      # x86_64 emulator build (includes Demo bridge)
  ./gradlew assembleRelease    # arm64-v8a release APK
  ```
* Put release signing config in `android/signing/keystore.properties` (git-ignored) and verify with `./gradlew verifyReleaseSignature`.
* Uses a foreground service + local notifications instead of `BackgroundAudio`/Bark; single-file uploads are capped at 11 MB (25 MB on iOS/bridge).

### Built-in Tailscale (`tsnet`)

* Enable in **Settings → Built-in Tailscale** with a Tailscale Auth Key (`tskey-auth-…`) or custom Headscale Control URL, and pair using your bridge's Tailscale IP/MagicDNS name.
* **iOS build**: `cd tailnet && ./build-ios.sh` (requires Go 1.27+ and Xcode) generates `ios/Frameworks/Tailnet.xcframework` (git-ignored).
* **Android build**: Built automatically by `:tailnet` when NDK `27.2.12479018` is present (override with `-Ptailnet=on|off`; non-Windows hosts need their Go archive added to `goArchives` in `android/tailnet/build.gradle.kts`).

### Phone Use (iPhone, with Swipt)

A conversation started with **Phone Use** on gives its agent an MCP server named `phone`: the agent can see and operate the iPhone the conversation is shown on, through [Swipt](https://swipt.io) running on that phone.

```
agent's harness ─ mcp/message (ACP) ─▶ bridge ─ WebSocket ─▶ Leash on the iPhone ─ HTTP on loopback ─▶ Swipt
```

* The agent's host never has to reach the phone: the requests ride Leash's own connection to the bridge, so it works wherever Leash does. The bridge speaks MCP with Swipt (`bridge/src/phone.mjs`); Leash only posts what it is handed and adds Swipt's token, which stays on the phone. The tools are Swipt's own (`js`, `js_api`, `js_reset`). `js_api` answers what operating the phone needs first (about 15 KB of Swipt's 100 KB of declarations: globals, accessibility, input, device, screen) and an index of the other modules, which it gives by name (`modules`).
* **Set up**: in Swipt, turn on Developer › API › Local Network and keep Swipt and its loopback VPN running. In Leash **Settings → Phone Use**, enter Swipt's MCP URL with `127.0.0.1` as the host, and its token; "Save & check" asks Swipt to answer. The toggle then shows in **New Conversation**. It is decided when the conversation is created.
* **Agents**: the toggle shows for an agent that advertises MCP over ACP (`mcpCapabilities.acp`). Claude Code through `claude-agent-acp` does; checked with 0.109.1.
* While such a turn runs, Leash keeps itself running in the background, because it is behind the app the agent operates. **Settings → Phone Use in the Background** has a switch for each way of doing that: a continued processing task (`BGContinuedProcessingTask`, shown in a Live Activity of the system; on), the silent audio "Update in Background" uses (on), and location updates at the coarsest accuracy (off; needs When In Use permission, the position is never read). The task and location can only start while Leash is in the foreground, which is where a turn is started. Stop ends a script that is running on the phone.
* **operate (fast path, optional)**: with a TypeSafe key in `config.json` (`"typesafe": {"key": "…"}`, or `TYPESAFE_API_KEY` in the bridge's environment), the `phone` server also offers `operate`. The agent names a goal, with search words when the app has a search field (`search`: they go in first; Settings › search "背面" to Back Tap took two steps and 7 s) or the way when it knows it (e.g. `Settings › Accessibility › Touch › Back Tap`), and the bridge taps through the app itself: each step is one script on the phone and one request to Jev, TypeSafe's decision model, which judges which control is the next step (`bridge/src/jev.mjs` holds the questions and the threshold). It acts only on a clear answer (0.7 or more, with the runner-up at least 0.2 behind) and hands back on anything else: unsure, a control that deletes, sends, pays, confirms or allows, a switch, a choice in a list with a checked row, a text field, an alert, another app, Leash itself, no change after a tap, or `maxSteps`. It never flips switches or types. Measured on an iPhone: five steps to Back Tap in about 15 s, Jev 0.3 to 0.6 s a step, about 1,100 input tokens a step. **Each step sends the goal and the labels and text on the screen to TypeSafe**, and the many taps of one call run under one tool approval.
* **The agent can tap anything on the phone, Leash's own Allow button included.** Leash does not guard against that. Treat a Phone Use conversation as one that can approve its own actions.

---

## Tests

```bash
cd bridge && npm test                  # node --test with mock agent (simulates win32 paths/locks/quota on any OS)
cd android && ./gradlew testDebugUnitTest
cd tailnet && go vet ./... && go test ./...
```
