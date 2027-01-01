# Leash（拴绳）—— 在手机上掌控你的编程 Agent

[English](README.md)

面向 **Antigravity（`agy`）**、**Claude Code** 与 **Codex** 的个人原生客户端（iPhone、Android 与 Mac）。
各客户端通过 Tailscale 或局域网连接运行在电脑（macOS、Linux 或 Windows）上的轻量 Rust **bridge**（`bridge-rs/`，单二进制 `leash-bridge`），由 bridge 驱动官方 `agy acp`、`claude-agent-acp` 与 `codex-acp`。所有请求仍走你本机的 CLI 与登录态，不会复制任何 OAuth Token。

```
iPhone (SwiftUI)     ─┐
Mac (SwiftUI/AppKit)  ├─ WebSocket + Bearer token（Tailscale / LAN）─▶  leash-bridge (Rust)  ─stdio JSON-RPC─▶  agy acp, claude-agent-acp, codex-acp
Android (Compose)    ─┘   （系统 Tailscale App 或内置 tsnet 节点）
```

## 快速上手（直接下载预编译产物）

所有平台产物均由 GitHub Actions 自动构建并发布在 **GitHub Releases** 页面，无需在本地搭建编译环境：

1. **在电脑上安装并启动 Bridge**（macOS / Linux / Windows）：
   * 从最新 GitHub Release 复制一键安装命令（macOS/Linux 用 `install-bridge.sh`，Windows 用 `install-bridge.ps1`），或直接解压对应平台的 `leash-bridge` 压缩包。二进制自带 JavaScript 运行时（Bun），双击即可运行：Antigravity 和扩展不用再装任何环境，本机 Claude Code / Codex 仍需先装对应的 ACP 适配器（见下文 Agent 部分）。
   * 执行 `leash-bridge doctor` 检查已安装的 Agent（`agy`、Claude Code、Codex）与网络状态。
   * 执行 `leash-bridge` 启动服务，终端会打印配对链接（`leash://pair?...`）与地址/端口/Token。
2. **在设备上安装客户端**：
   * **Android**：下载 `Leash-Android-<版本>-arm64.apk`（已内置 Tailscale），直接安装即可。
   * **Windows（10/11，x64）**：下载 `Leash-Windows-<版本>-x64.msi`，双击安装。安装包未签名，如被 SmartScreen 拦截，点 **更多信息 → 仍要运行**。只为当前用户安装，不需要管理员权限，装好后在开始菜单里打开。更新时先从托盘图标退出 Leash，再运行新版安装包即可，设置会保留。
   * **macOS（26+）**：下载 `Leash-macOS-<版本>.dmg`，将 `Leash.app` 拖入 `/Applications`。因开源构建采用 Ad-hoc 签名（未经 Apple 公证），首次打开前需在终端执行一次解除隔离：
     ```bash
     xattr -cr /Applications/Leash.app
     ```
   * **iPhone（iOS 26+）**：下载 `Leash-iOS-<版本>-unsigned.ipa`（已内置 Tailscale，未签名），使用 **SideStore**、**AltStore**、**Sideloadly** 或你自己的签名工具自签安装。
3. **配对使用**：Mac 在设置（`⌘,`）粘贴或直接打开 `leash://pair?...` 链接；手机端扫码或手动填写地址、端口与 Token（支持同一局域网、系统 Tailscale 或手机端内置 Tailscale）。

## 目录结构

| 路径 | 说明 |
|---|---|
| `bridge-rs/` | Rust bridge（`leash-bridge`，macOS、Linux、Windows）：单二进制后端，负责拉起 Agent、缓存会话记录、多端广播与审批、Team 协作线程/定时任务与内置 `mcp-relay`；独立发布时内嵌 `sidecar/sidecar.mjs` 与 `bridge/remote/helper.mjs`；`scenarios/` 针对 mock agent 跑端到端手机场景测试 |
| `bridge/` | 零外部依赖的宿主机辅助脚本（`remote/helper.mjs` 负责 `!` shell、文件上传/浏览/读取、远端 `/btw` 与额度查询；`remote/run-acp.sh` 负责远端 SSH Claude Code） |
| `ios/` | Xcode 工程（SwiftUI，iOS 26 / macOS 26）：单 target iPhone App（`Leash`）与 Mac App（`LeashMac`，与 iPhone App 共用源码） |
| `android/` | Gradle 工程（Kotlin、Jetpack Compose，minSdk 29）：主 App 与 `:tailnet` Go 模块；详见 `PLAN.md`、`DESIGN.md` |
| `tailnet/` | Go 模块（`tsnet`）：通过 `gomobile` 编译为 AAR / xcframework 供双端内置 Tailscale 使用；详见 `tailnet/README.md` |
| `design/` | App 图标 SVG 源文件（`tools/make-icon.mjs` 负责渲染进 iOS 与 Mac 的图标资源） |
| `tools/` | 安装脚本（`install-bridge.sh`、`install-bridge.ps1`）与开发者辅助工具（`embed-preview.mjs`、`make-icon.mjs`、`lint-apple.mjs`） |

---

## Bridge

支持 macOS、Linux 与 Windows，采用 Rust 单二进制 **`leash-bridge`**（`bridge-rs/`）。

### Rust bridge（`bridge-rs/`）

```bash
tools/fetch-bun.sh                       # 可选：下载要内嵌的固定版本 Bun（bridge-rs/runtime/）；不下载则使用 PATH 上的 bun
cd bridge-rs
cargo build --release
./target/release/leash-bridge doctor     # 检查环境、Agent、网络与 Bark 配置（只读）
./target/release/leash-bridge            # 前台启动（等同 serve）并打印配对二维码
./target/release/leash-bridge pair       # 重新打印配对二维码与 leash:// 链接
./target/release/leash-bridge rotate     # 重置鉴权 token（需重新扫码配对）
```

* 核心桥接（WebSocket、ACP、会话缓存、审批、Team、`mcp-relay`、SQLite）全部由 Rust 原生运行。必须用 JavaScript 的部分（负责扩展与出站 HTTPS 的 sidecar `bridge-rs/sidecar/sidecar.mjs`、`bridge/remote/helper.mjs`、npm 版 Claude Code / Codex ACP 适配器）运行在 Bun 上：release 构建内嵌固定版本的官方 Bun（版本见 `bridge-rs/runtime/BUN_VERSION`，由 `tools/fetch-bun.sh` 下载并校验 SHA-256），首次运行时解压到 `~/.leash/runtime/`。`LEASH_BUN` 可指定其他 bun；未内嵌 Bun 的构建使用 PATH 上的 `bun`。本机不再需要 Node.js（通过 SSH 连接的远程 Claude Code 主机仍用它自己的 Node 运行 `helper.mjs` 与适配器）。

* **配置**：`~/.leash/config.json`（Windows 下为 `%USERPROFILE%\.leash\config.json`），保存 `port`、`token`、`bind` 及可选的 `agents`、`bark`、`quota`。
* **网络**：`bind: "auto"` 自动监听 `127.0.0.1`、Tailscale（`100.x`）和局域网（`192.168.x`），不可用时回退 `0.0.0.0`。Windows 首次弹防火墙提示时请允许**专用网络（Private）**。
* **自动检测与显式配置**：未配置 `agents` 时会自动检测 `agy` 与本地 Claude Code、Codex 适配器；执行 `add-agy`、`add-claude`、`add-codex`、`remove-claude`、`remove-codex` 后会写入权威 `agents` 列表。

### 后台自启

| 系统 | 安装 / 卸载 | 日志位置 |
|---|---|---|
| macOS | 在 `~/Library/LaunchAgents/dev.leash.bridge.plist` 中将 `ProgramArguments` 指向 `leash-bridge serve` | `~/Library/Logs/leash-bridge.log` |
| Linux | systemd user service 运行 `leash-bridge serve` | 取决于你的配置 |
| Windows | 计划任务运行 `leash-bridge serve` 并设置 `LEASH_LOG_FILE` | `%USERPROFILE%\.leash\bridge.log` |

### Agent 说明

* **Antigravity（`agy`）**：
  * 检测到 `~/.gemini/antigravity` 时默认以 `agy acp --app-data-dir antigravity` 启动以回放桌面端历史，否则运行 `agy acp`，新建 ACP 会话默认进入 `auto` 模式。若报 *Authentication required*（`google-antigravity/antigravity-cli#1672`），可在配置中将 `args` 设为 `["acp"]` 或执行 `leash-bridge add-agy [command]`。
  * **额度查询**（`leash-bridge quota`）：仅在手机端主动请求时触发（`bridge/quota`，缓存 2 分钟），通过 `script`（Unix）或 PowerShell ConPTY（Windows）拉起隐藏 `agy --settings '{"statusLine":…}'` TUI 读取额度后立即销毁，不发提示词。可用 `"quota": {"enabled": false}` 关闭。
  * **桌面端忙碌锁**（`bridge-rs/src/agylock/`）：当桌面端正在某个对话运行回合时（`presence/<id>.lock` 被非本 bridge 进程树持有 **且** `conversation_summaries.db` 处于忙碌状态），拒绝手机端写入（`-32020`），完成后推送 `session_unlocked`。
  * **旁白提问、子 Agent、Turbo 与内联组件**：支持通过 ACP `session/fork` 进行 `/btw <问题>` 无痕旁白提问，支持将 `invoke_subagent` 工具调用合成为子 Agent 进度，支持按对话开启自动审批（`auto` 模式 + bridge 自动放行），并支持 `<agent-embed src="file://…">` 沙箱 HTML 小组件（可用 `node tools/embed-preview.mjs <widget.html> out.html dark` 预览）。
* **Claude Code**：
  * **本机**：登录 `claude` CLI 后执行 `npm install --prefix ~/.leash/claude-acp @agentclientprotocol/claude-agent-acp` 并重启 bridge（或执行 `leash-bridge add-claude`），不使用 `npx`。
  * **远端（SSH / zsh）**：`leash-bridge add-claude --fn <zsh-fn> --repo <远端仓库路径> --home <远端家目录> [--code-mode]`（也可用 `ssh -T user@host` 替代 `--fn`），通过远端 `bridge/remote/helper.mjs` 提供文件读写、`/btw` 与额度查询（`claude -p /usage`）。
  * 支持回合中注入（steering）、子 Agent（subagents）、`/btw <问题>` 无痕旁白提问，以及他端忙碌锁（Linux PID namespace）。
* **Codex**：
  * **本机**：执行 `npm install --prefix ~/.leash/codex-acp @agentclientprotocol/codex-acp`，确认 Codex 已登录（`~/.codex`，与 CLI、桌面端共用；未登录时执行 `codex login`，没有 CLI 可用 `~/.leash/codex-acp/node_modules/.bin/codex login`；或在环境中配置 `OPENAI_API_KEY` / `CODEX_API_KEY`，手机端无法登录），再执行 `leash-bridge add-codex` 并重启 bridge，不使用 `npx`。
  * 适配器运行它自带的 Codex，与 CLI 共用 `~/.codex`（登录、配置、会话）；如需改用已安装的 Codex，在该条目上设置 `"env": {"CODEX_PATH": "/path/to/codex"}`。
  * 使用 Codex 自己的审批模式（只读、工作区写入、自动审查、完全访问），不提供 Turbo。支持回合中注入、子 Agent 与 Phone Use。可列出并续接 Codex 的交互式会话（CLI、桌面端），`codex exec` 的运行不在列表中。会话重新加载后，模型、推理强度和模式会回到 Codex 默认值。

### 平台功能矩阵

| 功能 | macOS | Linux | Windows | 说明 |
|---|---|---|---|---|
| **核心 ACP / 对话 / 审批 / 上传 / 内联组件** | ✅ | ✅ | ✅ | Windows 适配 `.exe`/`.cmd`、`taskkill /T /F`、`C:\` 与 `file:///C:/` |
| **`!` Shell 模式** | 登录 Shell | 登录 Shell | PowerShell | Windows 优先 `pwsh`，否则 `powershell.exe`，保留 UTF-8 输出 |
| **文件浏览与读取（`safePath`）** | `$HOME` 内 | `$HOME` 内 | `%USERPROFILE%` 内 | 拒绝跨盘符路径（如 `D:\`） |
| **Antigravity（`agy`）额度查询** | ✅ | ✅（需 `script`） | ✅ | Unix 用 `script(1)`；Windows 用 PowerShell ConPTY |
| **Antigravity（`agy`）桌面端忙碌锁** | ✅ | ✅（`lsof`/`ps`） | ✅ | Windows 用 `rstrtmgr.dll` + `Win32_Process`；数据库由 bridge 内置 SQLite 读取 |
| **本地 Claude Code 忙碌锁** | ❌ | ✅ | ❌ | 依赖 Linux `/proc` PID namespace |
| **本地 Claude Code 额度与 `/btw`** | ✅ | ✅ | 仅 `.exe` | npm `.cmd` 垫片在直接 `execFile` 下会失败 |
| **远端 Claude Code（`add-claude --fn`）** | ✅ | ✅（需 `zsh`） | ❌ 不支持 `--fn` | Windows 若有 `ssh` 可改用 `ssh -T user@host` 前缀 |
| **开机自启与 Bark 推送** | ✅ | 手动 / ✅ | ✅ | Bark 仅用于 iOS；Android 使用本地通知 |

### 推送通知（Bark，仅 iOS）

Android 使用自身前台服务与本地通知；iOS 在 App 退后台被挂起或未停留在前台时通过 [Bark](https://github.com/Finb/Bark) 兜底提醒：

```bash
leash-bridge bark https://api.day.app/<key>/   # 配置 key（或直接填 <key>）并发送测试推送
leash-bridge bark encrypt [key|off]            # 开启 AES-256-CBC 端到端加密（pkcs7，随机 16 位 IV）
leash-bridge bark off                          # 关闭推送
```

开启加密后默认在通知中附带对话与工具标题（`detail`），未加密时默认隐藏。可在 `config.json` 的 `bark` 字段配置自建 `server`、`when: "always"`、`sound`、`lang` 与 `url`。

---

### 扩展（自定义 MCP 工具与 Bridge Hook）

扩展是你自己写的 JavaScript 模块，运行在 bridge 的 sidecar（内置 Bun）里。它可以作为 MCP server 给 Leash 创建的会话提供工具和 skill 文本，也可以通过 `start(bridge)` 钩子作为 bridge 客户端驱动会话并监听事件（适合接入飞书/Slack 答疑 bot、自定义 webhook 等），或两者兼备。扩展的代码和密钥不进这个仓库；agent 只能通过工具访问 MCP 扩展。和 bridge 在同一台电脑上的 agent 以同一个用户运行，仍然读得到扩展的文件，所以硬性限制（比如分支保护）要设在服务本身。

```
本机 agent（agy、Codex）─ stdio ─▶ leash-bridge mcp-relay ─ 127.0.0.1 上的 HTTP，每个会话一个 key ─▶ bridge ─▶ 扩展
其他电脑上的 agent（通过 SSH 的 Claude Code）─ mcp/message（MCP over ACP）──────────────────────▶ bridge ─▶ 扩展
外部入口（飞书 bot / webhook）──▶ 扩展 start(bridge) ◀── sidecar stdio 全双工 JSON-RPC ──▶ bridge (Router)
```

* **启用**：把模块放到 `~/.leash/extensions/<name>/index.mjs`，并在 `config.json` 里写上：`"extensions": {"<name>": {…选项}}`（`"enabled": false` 关闭，`"path"` 指向别处，相对 `~/.leash/extensions`）。bridge 启动时加载扩展；加载失败的扩展会记日志并跳过。
* **模块写法**：默认导出的函数接收选项，可返回 MCP 接口（`attach({agentId, agentLabel, cwd, thread, clientId})`、`tools(binding)`、`call(tool, args, {binding, agentId, sessionId, cwd, signal})`、可选 `instructions(binding)`）、Bridge Hook（`start(bridge)`），或两者同时返回，以及可选 `title`、`close()`。完整契约见 `bridge-rs/src/ext/` 与 `bridge-rs/sidecar/sidecar.mjs`。
* **Bridge Hook（`start(bridge)`）**：`Router` 就绪后，导出 `start(bridge)` 的扩展会收到一个对应 `clientId: "ext:<name>"` 的 `bridge` 句柄：`bridge.call(method, params)` 可调用任意 bridge/ACP RPC（`bridge/info`、`session/new`、`session/prompt`、`bridge/attach`、`session/cancel`、`session/set_mode` 等；`session/prompt` 与 `bridge/shell` 按 `id` 只执行一次，未传 `id` 时自动生成）；`bridge.reply(key, result, error)` 用于响应 `request` 事件（权限审批/提问）；`bridge.on(fn)` / `bridge.on(op, fn)` 订阅推送帧（`ready`、`update`、`turn`、`request`、`resolved`、`agent_state` 等）；`bridge.ready` 保存最近一次 `ready` 帧。扩展客户端不会干扰 Bark 离线判断或 Mac 桌面在线状态。
* **哪些会话会挂上 MCP 工具**：会话在 Leash 里创建时由 `attach()` 决定（可通过 `clientId` 只给扩展自己创建的会话挂载，例如 `clientId === 'ext:<name>'`）。它返回的 binding（比如角色、仓库）保存在 `~/.leash/extensions.json`，会话每次重新加载时原样再给一次。在别处（终端、桌面端）开的会话不会挂扩展。只有 `tools(binding)` 列出的工具能被调用，所以每个 binding 可以有自己的一套工具。
* **Skill 文本**：`instructions(binding)` 进入 agent 的 system prompt。Claude Code 和 Codex 走 ACP 的 `systemPrompt`（append），agy 走 `_meta.antigravity.systemPrompt.append`，两者都不支持的 agent 则放进 server 的 MCP instructions。如果 agent 在重新加载时拒绝修改过的文本，会话照常打开，只是不带这次修改。
* **Agent**：和 bridge 在同一台电脑上的 agent 会拿到一个由它自己启动的 stdio server（`leash-bridge mcp-relay`）。所有 ACP agent 都支持这种方式；Codex 的 MCP over ACP 握手会失败（codex-acp 2.13）。其他电脑上的 agent 连不到 relay，支持 MCP over ACP 的（Claude Code）就通过 ACP 连接使用，不支持的就不挂扩展，日志里会说明。
* relay 的 key 在每次重新加载和 bridge 重启时都会更换。agent 的 shell 就算读到它，也只能调用自己这个会话的工具。

### Team（跨 Agent 协作线程与定时任务）

`bridge-rs/src/team/`（数据保存在 `~/.leash/team.json`）负责协调多个 Agent 之间流转的工作线程，在 Mac 客户端的 **Team** 工作区中操作：

* **线程与交接**：一个线程记录各 Agent 在其中的会话与当前持有者。交接时先让当前持有者写交接说明，再连同附带的图片或文件转给目标 Agent（续接它在该线程里的已有会话或新建会话），也支持在同一 Agent 下以干净上下文开新会话继续（fresh）。
* **自动交接**：线程内的会话都会自动挂载 bridge 内置的 `team` MCP server（提供 `hand_over` 与 `finish` 工具），Agent 请求的交接会在当前回合结束时按它提供的交接说明自动执行。连续自动交接达到上限（期间没有人工介入或批准）后，下一次会转为等待批准；首次交接到另一台电脑上的目录也会先询问一次。无人盯守时未交接而结束的回合会留在看板上等你处理。
* **常驻指令（Standing instructions）**：在 Team 设置中为每个 Agent 单独编写，每次线程到达该 Agent（首次发起或交接给它）时作为你的话语一并送出，使按用户指示审核操作的机制（如 Codex 自动审查）能直接看到你的长期授权。
* **定时任务（Schedules）**：按每天或指定工作日定时用指定 Agent、目录和提示词自动拉起线程。每 30 秒检查一次；电脑休眠错过的任务会在当天唤醒后补跑一次（每天最多运行一次），启动失败时每 5 分钟重试直至当日结束。

## 客户端

各客户端均支持英文与简体中文、会话列表实时推送、会话锁图标、回合中排队/注入、流内图片按需加载、文件查看器与 `!cmd` Shell；移动端还内置 Tailscale（`tsnet`）。

### iPhone（`ios/`，scheme `Leash`）

* 单 target iOS App：使用 Xcode 打开 `ios/Leash.xcodeproj`，为 `Leash` 选择签名团队（个人免费账号即可，`LEASH_BUNDLE_ID` 控制 Bundle ID）后真机运行。
* 通知按钮可在 App 外直接响应审批请求；后台保活仅在操控手机（Phone Use）回合期间运行。

### Mac（`ios/`，scheme `LeashMac`）

* 同一个工程：选择 `LeashMac` scheme，在 My Mac 上运行（macOS 26）。与 iPhone App 共用源码（`ios/Leash`），Mac 专属代码在 `ios/LeashMac`。从 Xcode 直接运行的是 Debug 构建，使用独立的设置（Bundle ID 为 `$(LEASH_BUNDLE_ID).debug`）；日常安装使用请用 Release 构建。
* **工作区与快捷键**：左侧按项目目录合并的紧凑侧边栏（带 Agent 筛选），右侧是聊天，并内置 **Team** 看板 / Orbit 工作区与 **定时任务**（无 Agent 时可开启 **Sample Team Board** 试用）。`⌘N` 新建对话、`⇧⌘N` 新建线程、`⌥⌘N` 新建定时任务、`⇧⌘0` Team、`⇧⌘9` 定时任务、`⌘=` / `⌘-` / `⌘0` 缩放文字、`⌘,` 设置（粘贴 `leash-bridge pair` 输出的 `leash://` 链接配对，或直接打开该链接）。
* **桌面对话流与输入框**：基于 AppKit（`NSTableView` + TextKit）的对话视图，单条回答的文本块可跨段连续选区复制，鼠标在可横向滚动的表格或代码块上纵向滚轮仍滚动对话，右键回复里的文件链接可在 Finder 中显示。统一输入框支持直接粘贴图片或 Finder 文件（`Return` 发送，`Shift-Return` 或 `Option-Return` 换行）。Agent 提问停靠为底部精简条并展开扁平答题面板，同时提供多 Agent 对齐一览额度表（Quota）、新版新建对话与带面包屑筛选的文件夹浏览器。
* **后台驻留与单端提醒**：关闭窗口后 Leash 继续运行，发本地通知（含审批允许 / 拒绝，以及 Team 交接与停止提醒）并在有待处理请求时显示 Dock 角标。Mac 处于解锁亮屏状态时由 Mac 接管提醒，同时抑制 iPhone 与 Bark 重复推送（在屏幕上已看完的回合切走后不再补推）；Mac 锁屏或休眠后自动把提醒交还手机。
* Mac 上不含内置 Tailscale（直接使用系统 Tailscale App 或局域网）。

### Android（`android/`）

* 用 Android Studio（AGP 9.2+）打开 `android/`，或在命令行构建（JDK 17、Android SDK Platform 37 / Build Tools 36）：
  ```bash
  cd android
  ./gradlew assembleDebug      # x86_64 模拟器包（含 Demo bridge）
  ./gradlew assembleRelease    # arm64-v8a 正式包
  ```
* Release 签名配置在 `android/signing/keystore.properties`（已 git 忽略），可通过 `./gradlew verifyReleaseSignature` 校验指纹。
* 使用前台服务与本地通知替代 `BackgroundAudio` 和 Bark；单文件上传上限 11 MB（iOS 与 bridge 为 25 MB）。

### 内置 Tailscale（`tsnet`）

* 在手机端 **设置 → 内置 Tailscale** 填入 Tailscale Auth Key（`tskey-auth-…`）或自定义 Headscale Control URL，配对主机填 bridge 的 Tailscale IP 或 MagicDNS 域名。
* **iOS 编译**：执行 `cd tailnet && ./build-ios.sh`（需 Go 1.27+ 与 Xcode）生成 `ios/Frameworks/Tailnet.xcframework`（已 git 忽略）。
* **Android 编译**：检测到 NDK `27.2.12479018` 时由 `:tailnet` 自动编译（可用 `-Ptailnet=on|off` 强制开关；在 macOS/Linux 构建需将对应 Go 安装包补全到 `android/tailnet/build.gradle.kts` 的 `goArchives`）。

### 操控手机（iPhone，配合 Swipt）

新建对话时打开 **操控手机**，这个对话的 agent 就会多出一个名为 `phone` 的 MCP server：它可以通过同一台手机上运行的 [Swipt](https://swipt.io) 查看并操作显示这个对话的 iPhone。

```
agent 的 harness ─ mcp/message（ACP）─▶ bridge ─ WebSocket ─▶ iPhone 上的 Leash ─ loopback HTTP ─▶ Swipt
```

* agent 所在的机器不需要能访问手机：请求走 Leash 自己和 bridge 的连接，Leash 能用的地方它就能用。bridge 负责和 Swipt 说 MCP（`bridge-rs/src/phone/`）；Leash 只代发 bridge 交给它的请求并加上 Swipt 的 token，token 只存在手机上。工具就是 Swipt 自己的（`js`、`js_api`、`js_reset`）。`js_api` 默认只返回操作手机最先需要的部分（Swipt 约 100 KB 声明里的约 15 KB：全局、accessibility、input、device、screen）和其他模块的索引，其余按名字（`modules`）取。
* **配置**：在 Swipt 里打开 Developer › API › Local Network，保持 Swipt 和它的 loopback VPN 运行。在 Leash **设置 → 操控手机** 里填 Swipt 的 MCP URL（host 换成 `127.0.0.1`）和 token，"保存并测试"会让 Swipt 应答一次。之后 **新建对话** 里会出现开关。是否开启在创建对话时决定。
* **Agent**：开关只对声明了 MCP over ACP（`mcpCapabilities.acp`）的 agent 显示。通过 `claude-agent-acp` 运行的 Claude Code 支持（已用 0.109.1 验证）。
* 这类对话的回合进行期间，Leash 会让自己在后台保持运行，因为它此时在 agent 操作的 App 后面。**设置 → 后台操控手机** 里每种保活方式各有一个开关：continued processing task（`BGContinuedProcessingTask`，会显示在系统的实时活动里；默认开）、"后台更新"用的静音音频（默认开）、最低精度的定位更新（默认关；需要"使用期间"定位权限，不读取位置）。后台任务和定位只能在 Leash 处于前台时启动，也就是发起回合的时候。按停止会结束手机上正在运行的脚本。
* **operate（快速通道，可选）**：在 `config.json` 里配置 TypeSafe key（`"typesafe": {"key": "…"}`，或 bridge 环境里的 `TYPESAFE_API_KEY`）后，`phone` server 会多一个 `operate` 工具。agent 给出目标：App 有搜索框时附上搜索词（`search`，会先输入搜索框；在设置里搜“背面”到轻点背面两步 7 秒），知道路线时写上路线（例如 `设置 › 无障碍 › 触控 › 轻点背面`），bridge 自己逐步点过去：每步在手机上跑一次脚本、向 TypeSafe 的决策模型 Jev 发一次请求，由 Jev 判断哪个控件是下一步（问题和阈值都在 `bridge-rs/src/jev.rs`）。只有答案明确时才动手（≥ 0.7，且第二名至少低 0.2），其余一律交还 agent：拿不准、删除/发送/支付/确认/允许类控件、开关、带勾选项的列表里的选项、输入框、弹窗、切到别的 App、Leash 自己、点了没变化、到达 `maxSteps`。它从不拨开关、不输入文字。iPhone 实测：五步到“轻点背面”约 15 秒，Jev 每步 0.3–0.6 秒，每步约 1,100 个输入 token。**每一步都会把目标和屏幕上的控件文字发给 TypeSafe**，而且一次调用里的多次点击只经过一次工具审批。
* **agent 能点手机上的任何东西，包括 Leash 自己的"允许"按钮。** Leash 没有对此设防。请把开了操控手机的对话当作可以自己批准自己操作的对话。

---

## 测试

```bash
cd bridge-rs && cargo test --bins && cargo test --test cli   # Rust 单元测试与 CLI 测试
cd bridge-rs && node scenarios/run.mjs                       # 针对 mock agent 运行端到端手机场景测试
cd android && ./gradlew testDebugUnitTest
cd tailnet && go vet ./... && go test ./...
```

## 自动化发布（GitHub Actions）

[`.github/workflows/release.yml`](.github/workflows/release.yml) 会在推送版本标签（`v*`）时自动并行构建并发布全平台产物，也支持在 GitHub **Actions → release → Run workflow** 手动触发（留空 tag 时只做试跑构建，不创建 Release）：

```bash
git tag v0.2.0
git push origin v0.2.0
```

每次发布自动产出：
* **Bridge**：`leash-bridge-macos-arm64.tar.gz`、`leash-bridge-linux-{arm64,x86_64}.tar.gz`、`leash-bridge-windows-x86_64.zip`、`install-bridge.sh`、`install-bridge.ps1`
* **Android**：`Leash-Android-<tag>-arm64.apk`（含内置 Tailscale）
* **Windows**：`Leash-Windows-<tag>-x64.msi`（桌面 App，未签名，按用户安装）
* **macOS**：`Leash-macOS-<tag>.dmg`（Ad-hoc 签名）
* **iOS**：`Leash-iOS-<tag>-unsigned.ipa`（含内置 Tailscale，未签名，供自签/侧载）
* **校验文件**：`SHA256SUMS.txt`

如需在 CI 中签出**正式签名 Android APK**（确保用户后续版本可直接覆盖升级不丢数据），在仓库 **Settings → Secrets and variables → Actions** 添加以下 Secrets：

| Secret | 说明 |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | Keystore 文件的 Base64（`base64 -i android/signing/<你的keystore> \| tr -d '\n'`） |
| `ANDROID_STORE_PASSWORD` | Keystore 密码 |
| `ANDROID_KEY_ALIAS` | 签名密钥别名 |
| `ANDROID_KEY_PASSWORD` | 密钥密码 |
| `ANDROID_STORE_TYPE` | 可选，默认为 `pkcs12` |

## 许可证

Copyright (C) 2026 jerryzhou

Leash 以 GNU General Public License v3.0 或（按你的选择）任何更新版本授权发布，即 `GPL-3.0-or-later`。完整条款见 [LICENSE](LICENSE)。
