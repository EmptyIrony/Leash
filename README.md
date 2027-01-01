# Leash (拴绳) — control your coding agents from your phone

[简体中文](README.zh-CN.md)

Personal native client (iOS, Android and macOS) for **Antigravity (`agy`)**, **Claude Code**, and **Codex**.
Clients connect over Tailscale or LAN to a lightweight Rust **bridge** (`bridge-rs/`, single binary `leash-bridge`) running on your computer (macOS, Linux, or Windows), which drives official `agy acp`, `claude-agent-acp`, and `codex-acp` using your existing local login—no OAuth tokens are copied anywhere.

```
iPhone (SwiftUI)    ─┐
Mac (SwiftUI/AppKit) ├─ WebSocket + Bearer token (Tailscale / LAN) ─▶  leash-bridge (Rust)  ─stdio JSON-RPC─▶  agy acp, claude-agent-acp, codex-acp
Android (Compose)   ─┘   (system Tailscale app or built-in tsnet)
```

## Quick Start (Prebuilt Releases)

Download prebuilt binaries and apps from the repository's **GitHub Releases** page—no local compiler required:

1. **Install & start the bridge on your computer** (macOS, Linux, or Windows):
   * Copy the one-line install command from the latest GitHub Release (`install-bridge.sh` for macOS/Linux, `install-bridge.ps1` for Windows), or unpack `leash-bridge-<os>-<arch>` directly. The binary carries its own JavaScript runtime (Bun) and starts with a double-click: Antigravity and extensions need nothing else installed, while local Claude Code / Codex still need their ACP adapter (see Agents below).
   * Run `leash-bridge doctor` to verify your installed agents (`agy`, Claude Code, Codex) and network.
   * Run `leash-bridge` to start the server and display the pairing `leash://pair?...` link and host/port/token.
2. **Install the client on your device**:
   * **Android**: download `Leash-Android-<version>-arm64.apk` (includes built-in Tailscale) and install.
   * **Windows (10/11, x64)**: download `Leash-Windows-<version>-x64.msi` and double-click it. The installer is unsigned: if SmartScreen stops it, choose **More info → Run anyway**. It installs for your user only (no administrator needed) and adds Leash to the Start menu. To update, quit Leash from its tray icon and run the newer installer; your settings are kept.
   * **macOS (26+)**: download `Leash-macOS-<version>.dmg`, drag `Leash.app` into `/Applications`, then clear the quarantine attribute before first launch (the build is ad-hoc signed, not Apple-notarized):
     ```bash
     xattr -cr /Applications/Leash.app
     ```
   * **iPhone (iOS 26+)**: download `Leash-iOS-<version>-unsigned.ipa` (includes built-in Tailscale) and sign/install it with **SideStore**, **AltStore**, **Sideloadly**, or your own signing tool.
3. **Pair**: on Mac, open or paste the `leash://pair?...` URL in Settings (`⌘,`); on mobile, scan the QR code or enter the host, port, and token. Use the same LAN or Tailscale tailnet (or the mobile app's built-in Tailscale).

## Layout

| Path | Description |
|---|---|
| `bridge-rs/` | Rust bridge (`leash-bridge`, macOS, Linux, Windows): single-binary backend for agent lifecycle, session cache, multi-device fan-out, approvals, Team threads/schedules, and built-in `mcp-relay`; embeds `sidecar/sidecar.mjs` and `bridge/remote/helper.mjs` for standalone distribution; `scenarios/` runs end-to-end phone scenarios against a mock agent |
| `bridge/` | Standalone zero-dependency host helpers (`remote/helper.mjs` for `!` shell, uploads, file browse/read, remote `/btw` & quota; `remote/run-acp.sh` for remote Claude Code over SSH) |
| `ios/` | Xcode project (SwiftUI, iOS 26 / macOS 26): single-target iPhone app (`Leash`) and the Mac app (`LeashMac`, shares the iPhone app's sources) |
| `android/` | Gradle project (Kotlin, Jetpack Compose, minSdk 29): main app + `:tailnet` Go module; see `PLAN.md`, `DESIGN.md` |
| `tailnet/` | Go module (`tsnet`) compiled via `gomobile` into an AAR / xcframework for built-in Tailscale; see `tailnet/README.md` |
| `design/` | App icon SVG sources (`tools/make-icon.mjs` renders them into the iOS and Mac icon assets) |
| `tools/` | Install scripts (`install-bridge.sh`, `install-bridge.ps1`) and developer utilities (`embed-preview.mjs`, `make-icon.mjs`, `lint-apple.mjs`) |

---

## Bridge

Runs on macOS, Linux, and Windows as a single Rust binary **`leash-bridge`** (`bridge-rs/`).

### Rust bridge (`bridge-rs/`)

```bash
tools/fetch-bun.sh                       # optional: the pinned Bun to embed (bridge-rs/runtime/); without it the build uses bun on PATH
cd bridge-rs
cargo build --release
./target/release/leash-bridge doctor     # check environment, agents, network, Bark (read-only)
./target/release/leash-bridge            # start in foreground (or `serve`) and print pairing QR code
./target/release/leash-bridge pair       # print pairing QR code and leash:// link again
./target/release/leash-bridge rotate     # rotate auth token (requires re-pairing)
```

* Core bridging (WebSocket, ACP, session cache, approvals, Team, `mcp-relay`, SQLite) runs natively in Rust. What has to be JavaScript (the sidecar `bridge-rs/sidecar/sidecar.mjs` for extensions and outbound HTTPS, `bridge/remote/helper.mjs`, and the npm Claude Code / Codex ACP adapters) runs on Bun: release builds embed the pinned official Bun (`bridge-rs/runtime/BUN_VERSION`, fetched and SHA-256 checked by `tools/fetch-bun.sh`) and unpack it once to `~/.leash/runtime/`. `LEASH_BUN` points at another bun; a build without the embedded one uses `bun` on PATH. Node.js is not needed on this computer (a remote Claude Code host reached over SSH still runs `helper.mjs` and its adapter on its own Node).

* **Config**: `~/.leash/config.json` (`%USERPROFILE%\.leash\config.json` on Windows) stores `port`, `token`, `bind`, optional `agents`, `bark`, and `quota`.
* **Networking**: `bind: "auto"` listens on `127.0.0.1`, Tailscale (`100.x`), and LAN (`192.168.x`) addresses (falling back to `0.0.0.0`). On Windows, allow the bridge on **Private** networks when Windows Firewall prompts.
* **Auto-detection vs. explicit config**: Without `agents` in `config.json`, the bridge auto-detects `agy` and local Claude Code and Codex adapters. Running `add-agy`, `add-claude`, `add-codex`, `remove-claude`, or `remove-codex` writes an authoritative `agents` list.

### Background Autostart

| OS | Install / Uninstall | Log Path |
|---|---|---|
| macOS | LaunchAgent `~/Library/LaunchAgents/dev.leash.bridge.plist` pointing `ProgramArguments` to `leash-bridge serve` | `~/Library/Logs/leash-bridge.log` |
| Linux | User systemd service running `leash-bridge serve` | User-configured |
| Windows | Scheduled task running `leash-bridge serve` with `LEASH_LOG_FILE` | `%USERPROFILE%\.leash\bridge.log` |

### Agents

* **Antigravity (`agy`)**:
  * Uses `agy acp --app-data-dir antigravity` when `~/.gemini/antigravity` exists (replays desktop history), otherwise `agy acp`, defaulting new ACP sessions to `auto` mode. If `--app-data-dir` triggers *Authentication required* (`google-antigravity/antigravity-cli#1672`), set `args: ["acp"]` in `config.json` or run `leash-bridge add-agy [command]`.
  * **Quota** (`leash-bridge quota`): Fetched on demand only (`bridge/quota`, 2 min cache) by spawning a hidden `agy --settings '{"statusLine":…}'` TUI via `script` (Unix) or PowerShell ConPTY (Windows). Disable with `"quota": {"enabled": false}`.
  * **Desktop busy lock** (`bridge-rs/src/agylock/`): Refuses phone edits (`-32020`) while the desktop app is actively running a turn (`presence/<id>.lock` held outside our `agy acp` tree **and** `conversation_summaries.db` busy), pushing `session_unlocked` when done.
  * **Side questions, subagents, Turbo & embeds**: Supports `/btw <question>` throwaway side questions via ACP `session/fork`, synthesizes subagent updates for `invoke_subagent` calls, supports per-conversation auto-approval (`auto` mode + bridge approval), and `<agent-embed src="file://…">` HTML widgets (preview with `node tools/embed-preview.mjs <widget.html> out.html dark`).
* **Claude Code**:
  * **Local**: Install `@agentclientprotocol/claude-agent-acp` into `~/.leash/claude-acp` (`npm install --prefix ~/.leash/claude-acp @agentclientprotocol/claude-agent-acp`) with `claude` CLI logged in, then restart the bridge (or run `leash-bridge add-claude`). Never uses `npx`.
  * **Remote (SSH / zsh)**: `leash-bridge add-claude --fn <zsh-fn> --repo <remote-leash-path> --home <remote-home> [--code-mode]` (or pass `ssh -T user@host` instead of `--fn`). Uses `bridge/remote/helper.mjs` for browsing, uploads, `/btw`, and quota (`claude -p /usage`).
  * Supports ACP mid-turn steering, subagents, `/btw <question>` (throwaway fork), and external session busy locks (Linux PID namespace).
* **Codex**:
  * **Local**: Install `@agentclientprotocol/codex-acp` into `~/.leash/codex-acp` (`npm install --prefix ~/.leash/codex-acp @agentclientprotocol/codex-acp`), make sure Codex is signed in (`~/.codex`, shared with the CLI and app; otherwise `codex login`, or `~/.leash/codex-acp/node_modules/.bin/codex login` without a CLI; or configure `OPENAI_API_KEY` / `CODEX_API_KEY` in the environment — the phone cannot sign in), then run `leash-bridge add-codex` and restart the bridge. Never uses `npx`.
  * The adapter runs the Codex it bundles and shares `~/.codex` (login, config, sessions) with the CLI; set `"env": {"CODEX_PATH": "/path/to/codex"}` on the entry to run the installed one instead.
  * Uses Codex's own approval modes (Read-only, Workspace access, Auto review, Full access) instead of Turbo. Supports mid-turn steering, subagents, and Phone Use. Lists and resumes Codex's interactive conversations (CLI, app); `codex exec` runs are not listed. Model, effort and mode reset to Codex's defaults when a conversation is reloaded.

### Platform Support Matrix

| Feature | macOS | Linux | Windows | Notes |
|---|---|---|---|---|
| **Core ACP / prompts / approvals / uploads / embeds** | Yes | Yes | Yes | Windows supports `.exe`/`.cmd`, `taskkill /T /F`, `C:\` & `file:///C:/` |
| **`!` shell mode** | Login shell | Login shell | PowerShell | Uses `pwsh`, else `powershell.exe` on Windows; UTF-8 preserved |
| **File browse / read (`safePath`)** | Under `$HOME` | Under `$HOME` | Under `%USERPROFILE%` | Other drives (e.g. `D:\`) are refused |
| **Antigravity (`agy`) quota** | Yes | Yes (`script`) | Yes | Unix uses `script(1)`; Windows uses PowerShell ConPTY |
| **Antigravity (`agy`) desktop busy lock** | Yes | Yes (`lsof`, `ps`) | Yes | Windows uses `rstrtmgr.dll` and `Win32_Process`; the database is read by the bridge's own SQLite |
| **Local Claude Code busy lock** | Unsupported | Yes | Unsupported | Relies on Linux `/proc` PID namespaces |
| **Local Claude Code quota & `/btw`** | Yes | Yes | `.exe` only | npm `.cmd` shims fail with direct `execFile` |
| **Remote Claude Code (`add-claude --fn`)** | Yes | Yes (`zsh`) | Unsupported (`--fn`) | Use `ssh -T user@host` prefix on Windows if `ssh` is available |
| **Autostart & Bark** | Yes | Manual / Yes | Yes | Bark is iOS-only; Android uses local notifications |

### Notifications (Bark, iOS)

Android uses its own foreground service and local notifications; iOS uses [Bark](https://github.com/Finb/Bark) as fallback when the app is suspended or not on screen:

```bash
leash-bridge bark https://api.day.app/<key>/   # set key (or bare <key>) and send a test push
leash-bridge bark encrypt [key|off]            # enable AES-256-CBC (pkcs7, random 16-char IV)
leash-bridge bark off                          # disable Bark
```

With encryption enabled, `detail` (conversation/tool titles) defaults to on; without it, pushes omit titles. Self-hosted `bark-server`, `when: "always"`, `sound`, `lang`, and `url` can be configured under `bark` in `config.json`.

---

### Extensions (MCP tools & bridge hooks)

An extension is a JavaScript module of your own that runs inside the bridge's sidecar (on its built-in Bun). It can provide MCP tools + skill text to conversations the bridge creates, act as a bridge client via `start(bridge)` (for external bots/webhooks such as a Feishu/Slack Q&A bot), or both. Its code and secrets stay outside this repository; agents reach MCP extensions only through their tools. An agent on the same computer runs as the same user, so it could still read the extension's files: keep hard limits (branch protection, say) on the service itself.

```
agent on this computer (agy, Codex) ─ stdio ─▶ leash-bridge mcp-relay ─ HTTP on 127.0.0.1, a key per conversation ─▶ bridge ─▶ extension
agent on another computer (Claude Code over SSH) ─ mcp/message (MCP over ACP) ───────────────────────────────────▶ bridge ─▶ extension
external trigger (bot / webhook) ──▶ extension start(bridge) ◀── full-duplex JSON-RPC over sidecar stdio ──▶ bridge (Router)
```

* **Turn one on**: put the module at `~/.leash/extensions/<name>/index.mjs` and name it in `config.json`: `"extensions": {"<name>": {…options}}` (`"enabled": false` turns it off, `"path"` points elsewhere, relative to `~/.leash/extensions`). The bridge loads extensions when it starts; one that fails to load is logged and left out.
* **The module**: its default export receives the options and returns either MCP methods (`attach({agentId, agentLabel, cwd, thread, clientId})`, `tools(binding)`, `call(tool, args, {binding, agentId, sessionId, cwd, signal})`, optional `instructions(binding)`), a `start(bridge)` hook, or both, plus optional `title` and `close()`. See `bridge-rs/src/ext/` and `bridge-rs/sidecar/sidecar.mjs` for the full contract.
* **Bridge hook (`start(bridge)`)**: once the router is ready, each extension exporting `start(bridge)` receives a `bridge` handle backed by a bridge-side client (`clientId: "ext:<name>"`): `bridge.call(method, params)` invokes any bridge/ACP RPC (`bridge/info`, `session/new`, `session/prompt`, `bridge/attach`, `session/cancel`, `session/set_mode`, etc.; a `session/prompt` or `bridge/shell` runs once per `id`, a new one unless you pass it), `bridge.reply(key, result, error)` answers `request` frames (permissions/elicitations), `bridge.on(fn)` / `bridge.on(op, fn)` subscribes to pushed frames (`ready`, `update`, `turn`, `request`, `resolved`, `agent_state`, etc.), and `bridge.ready` holds the latest `ready` frame. Extension clients do not affect Bark away-detection or Mac desk presence.
* **Which conversations get MCP tools**: `attach()` decides when a conversation is created in Leash (`clientId` lets a hybrid extension attach only to sessions it created itself, e.g. `clientId === 'ext:<name>'`). Its answer (the binding: a role, a repository) is kept in `~/.leash/extensions.json` and given again whenever the conversation is reloaded. Conversations started elsewhere (a terminal, the desktop app) never get an extension. Only the tools that `tools(binding)` lists can be called, so each binding can have its own set.
* **Skill text**: `instructions(binding)` goes into the agent's system prompt. Claude Code and Codex get it through ACP's `systemPrompt` (append), agy through `_meta.antigravity.systemPrompt.append`. An agent with neither gets it as the server's MCP instructions. If an agent refuses a changed text when a conversation is reloaded, the conversation opens without the change.
* **Agents**: an agent on the bridge's computer gets a stdio server that it starts itself (`leash-bridge mcp-relay`). Every ACP agent takes those; Codex's MCP over ACP fails its handshake (codex-acp 2.13). An agent on another computer cannot reach the relay, so it takes the server over its ACP connection when it has MCP over ACP (Claude Code), and gets no extension otherwise; the log says so.
* The relay's key changes on every reload and every bridge restart. An agent shell that reads it can call only its own conversation's tools.

### Team (cross-agent threads & schedules)

`bridge-rs/src/team/` (persisted in `~/.leash/team.json`) coordinates pieces of work that agents pass between each other, driven from the Mac app's **Team** workspace:

* **Threads & hand-overs**: A thread tracks each agent's conversation in it and who holds it now. Handing a thread over asks the current holder to write a handoff note and passes that note (plus any attached images or files) to the target agent—reusing its conversation in the thread, starting a new one, or continuing in a fresh conversation of the same agent.
* **Autonomous hand-overs**: Every conversation inside a thread gets the bridge's built-in `team` MCP server (`hand_over` and `finish`). An agent's requested hand-over runs when its turn ends using the note it provided. After a consecutive auto-handover limit (with no human turn or approval in between), the next hand-over waits for your approval; the first hand-over to a folder on another computer also asks once. A turn that finishes without passing the thread on while nobody is driving it waits for you.
* **Standing instructions**: Per-agent text configured in Team settings, sent as your own words whenever a thread reaches that agent (initial prompt or hand-over), so reviewers that judge actions against user instructions see it.
* **Schedules**: Start a thread automatically at a chosen time of day (daily or selected weekdays) with a chosen agent, folder, and prompt. Checked every 30 s; a run missed while the computer slept starts once the same day on wake, and failed starts retry every 5 min until the day ends.

## Clients

All clients support English and Simplified Chinese (`zh-Hans`), live session list pushes, lock indicators, mid-turn queueing/steering, inline image rendering, file viewer, and `!cmd` shell execution; the mobile apps also include built-in Tailscale (`tsnet`).

### iPhone (`ios/`, scheme `Leash`)

* Single-target iOS app: open `ios/Leash.xcodeproj`, select your signing team for `Leash` (free personal team works; `LEASH_BUNDLE_ID` controls the bundle ID), and run on device.
* Notification actions answer approval requests from outside the app; background keep-alive runs only during a Phone Use turn.

### Mac (`ios/`, scheme `LeashMac`)

* Same project: pick the `LeashMac` scheme and run on My Mac (macOS 26). It shares the iPhone app's sources (`ios/Leash`); Mac-only code is in `ios/LeashMac`. Run from Xcode it is a Debug build with settings of its own (bundle ID `$(LEASH_BUNDLE_ID).debug`); the app to install and use is the Release build.
* **Workspace & shortcuts**: Compact sidebar with merged project folders and an agent filter, chat beside it, and a **Team** board/Orbit workspace with **Schedules** (plus a **Sample Team Board** toggle to try without agents). `⌘N` new conversation, `⇧⌘N` new thread, `⌥⌘N` new schedule, `⇧⌘0` Team, `⇧⌘9` Schedules, `⌘=` / `⌘-` / `⌘0` text zoom, `⌘,` Settings (pair by pasting the `leash://` link from `leash-bridge pair`, or just open that link).
* **Desktop transcript & composer**: AppKit (`NSTableView` + TextKit) transcript where an answer's text blocks select continuously as one run, vertical wheel scrolls the transcript even over horizontally scrollable tables or code blocks, and right-clicking a file link, attachment, image or diff path reveals it in Finder (container paths are mapped to the Mac folders mounted there: `mounts` in `ios/LeashMac/MacFinder.swift`). Unified composer supports pasting images or Finder files (`Return` sends, `Shift-Return` or `Option-Return` starts a new line). Agent questions dock as a compact bar and open in a flat sheet, alongside redesigned Quota (all agents in one aligned table), New Conversation, and breadcrumb Folder Browser sheets.
* **Background & single-device alerts**: Closing the window leaves Leash running—it posts local notifications (approvals with Allow / Deny, plus Team hand-overs and stopped threads) and badges the Dock icon while requests wait. While the Mac is unlocked and awake, it handles alerts and suppresses duplicate iPhone/Bark pushes (turns already seen on screen are not pushed after switching away); when the Mac locks or sleeps, alerts hand back to the phone.
* No built-in Tailscale on the Mac (use the system Tailscale app or the LAN).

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

* The agent's host never has to reach the phone: the requests ride Leash's own connection to the bridge, so it works wherever Leash does. The bridge speaks MCP with Swipt (`bridge-rs/src/phone/`); Leash only posts what it is handed and adds Swipt's token, which stays on the phone. The tools are Swipt's own (`js`, `js_api`, `js_reset`). `js_api` answers what operating the phone needs first (about 15 KB of Swipt's 100 KB of declarations: globals, accessibility, input, device, screen) and an index of the other modules, which it gives by name (`modules`).
* **Set up**: in Swipt, turn on Developer › API › Local Network and keep Swipt and its loopback VPN running. In Leash **Settings → Phone Use**, enter Swipt's MCP URL with `127.0.0.1` as the host, and its token; "Save & check" asks Swipt to answer. The toggle then shows in **New Conversation**. It is decided when the conversation is created.
* **Agents**: the toggle shows for an agent that advertises MCP over ACP (`mcpCapabilities.acp`). Claude Code through `claude-agent-acp` does; checked with 0.109.1.
* While such a turn runs, Leash keeps itself running in the background, because it is behind the app the agent operates. **Settings → Phone Use in the Background** has a switch for each way of doing that: a continued processing task (`BGContinuedProcessingTask`, shown in a Live Activity of the system; on), the silent audio "Update in Background" uses (on), and location updates at the coarsest accuracy (off; needs When In Use permission, the position is never read). The task and location can only start while Leash is in the foreground, which is where a turn is started. Stop ends a script that is running on the phone.
* **operate (fast path, optional)**: with a TypeSafe key in `config.json` (`"typesafe": {"key": "…"}`, or `TYPESAFE_API_KEY` in the bridge's environment), the `phone` server also offers `operate`. The agent names a goal, with search words when the app has a search field (`search`: they go in first; Settings › search "背面" to Back Tap took two steps and 7 s) or the way when it knows it (e.g. `Settings › Accessibility › Touch › Back Tap`), and the bridge taps through the app itself: each step is one script on the phone and one request to Jev, TypeSafe's decision model, which judges which control is the next step (`bridge-rs/src/jev.rs` holds the questions and the threshold). It acts only on a clear answer (0.7 or more, with the runner-up at least 0.2 behind) and hands back on anything else: unsure, a control that deletes, sends, pays, confirms or allows, a switch, a choice in a list with a checked row, a text field, an alert, another app, Leash itself, no change after a tap, or `maxSteps`. It never flips switches or types. Measured on an iPhone: five steps to Back Tap in about 15 s, Jev 0.3 to 0.6 s a step, about 1,100 input tokens a step. **Each step sends the goal and the labels and text on the screen to TypeSafe**, and the many taps of one call run under one tool approval.
* **The agent can tap anything on the phone, Leash's own Allow button included.** Leash does not guard against that. Treat a Phone Use conversation as one that can approve its own actions.

---

## Tests

```bash
cd bridge-rs && cargo test --bins && cargo test --test cli   # Rust unit & CLI tests
cd bridge-rs && node scenarios/run.mjs                       # end-to-end phone scenarios against mock agent (needs bun on PATH too)
cd android && ./gradlew testDebugUnitTest
cd tailnet && go vet ./... && go test ./...
```

## Automated Releases (GitHub Actions)

[`.github/workflows/release.yml`](.github/workflows/release.yml) builds and publishes all platforms automatically whenever a version tag (`v*`) is pushed (or manually via **Actions → release → Run workflow**):

```bash
git tag v0.2.0
git push origin v0.2.0
```

Artifacts produced per release:
* **Bridge**: `leash-bridge-macos-arm64.tar.gz`, `leash-bridge-linux-{arm64,x86_64}.tar.gz`, `leash-bridge-windows-x86_64.zip`, `install-bridge.sh`, `install-bridge.ps1`
* **Android**: `Leash-Android-<tag>-arm64.apk` (with built-in Tailscale)
* **Windows**: `Leash-Windows-<tag>-x64.msi` (the desktop app, unsigned, per-user)
* **macOS**: `Leash-macOS-<tag>.dmg` (ad-hoc signed)
* **iOS**: `Leash-iOS-<tag>-unsigned.ipa` (with built-in Tailscale, unsigned for self-signing / sideloading)
* **Checksums**: `SHA256SUMS.txt`

To publish **signed** Android APKs (so users can upgrade in place without uninstalling), add these repository secrets under **Settings → Secrets and variables → Actions**:

| Secret | Value |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | Base64-encoded keystore file (`base64 -i android/signing/<your-keystore> \| tr -d '\n'`) |
| `ANDROID_STORE_PASSWORD` | Keystore password |
| `ANDROID_KEY_ALIAS` | Signing key alias |
| `ANDROID_KEY_PASSWORD` | Key password |
| `ANDROID_STORE_TYPE` | Optional (`pkcs12` by default) |

## License

Copyright (C) 2026 jerryzhou

Leash is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version. See [LICENSE](LICENSE) for the full text.
