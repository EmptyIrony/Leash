# Leash for Windows — build plan

A Windows desktop client for the Leash bridge, written in Kotlin with Compose Multiplatform, **laid out like the Mac app**
(`ios/LeashMac`, the reference) at full feature parity. Decisions the owner made (2026-12-19):

- Full parity with `ios/LeashMac` (not a cut-down first version).
- Logic is shared through KMP so the project stays cheap to maintain: anything that is not UI or a Windows platform API lives
  in `:shared` (with tests), never copied into `:desktop`. If the desktop needs logic that today sits in `android/app` or only
  in Swift, move or port it into `:shared` and make Android use the shared copy.
- Leaf Compose UI is shared too: the design system, markdown, chat entries, code blocks, diffs, tool cards, quota/usage
  cards and charts, Team cards move from `android/app` into `:sharedUi` (Compose Multiplatform, Android + JVM) and both apps
  use them. Screens stay per platform: the phone layout in `:app`, the Mac-style columns in `:desktop`.
- Look: the Mac layout with Leash's own design tokens (`LeashPalette`, `ui/design`), not Windows Fluent/Mica.
- Build, test and launch on the Windows worker with what is installed there, nothing new installed on it without asking the
  owner. The installer (MSI) is built and tried by GitHub Actions only, see "Installer" below.

Read the repo-root `AGENTS.md` first: ship together, fat bridge / thin clients, kinds not text, generated protocol,
fixture parity. They apply here unchanged.

## Modules (all under `android/`)

| module | what | targets |
|---|---|---|
| `:shared` | core: `AppModel`, `ChatStore`, transport, protocol, quota, team, voice helpers, pure UI logic | Android + JVM |
| `:sharedUi` | leaf Compose UI + its strings (`composeResources/values`, `values-zh-rCN`) | Android + JVM |
| `:app` | Android screens and Android platform code | Android |
| `:desktop` | Windows screens (Mac layout) and Windows platform code + its strings | JVM (Compose Desktop) |

Package names do not change when a file moves between modules (e.g. `dev.leash.personal.ui.design` stays that package in
`:sharedUi`), so callers' imports keep working. Desktop code lives in `dev.leash.personal.desktop.*`.

## Rules

- **Strings.** No user-facing literal in Kotlin. `:sharedUi` strings go in `android/sharedUi/src/commonMain/composeResources/
  values*/strings_<area>.xml` (one file per area — `strings_design.xml`, `strings_chat.xml`, `strings_quota.xml`,
  `strings_team.xml` … — so parallel work does not collide); plurals likewise. Every key in `values` must exist in
  `values-zh-rCN`. Desktop strings go in `android/desktop/src/main/composeResources/values*/strings_<area>.xml`. When a
  component moves to `:sharedUi`, its strings move with it (delete the Android `R.string` copy once nothing in `:app` uses it;
  Android code may call `org.jetbrains.compose.resources.stringResource(Res.string.x)` directly). Wording: copy the Mac app's
  (`Localizable.xcstrings`, en + zh-Hans) for desktop-only strings; Windows conventions: Ctrl instead of ⌘, "Settings", "File
  Explorer" instead of Finder. The bridge is "the bridge", never "the Mac".
- **Platform code.** Android-only APIs (Vibrator, `LocalContext`, `android.*`) in a moved file go behind an `expect`/`actual` in
  `:sharedUi` (`androidMain` / `jvmMain`) or a small interface passed in by the screen. Never `if (isAndroid)`.
- **Bridge JSON** only through the generated `dev.leash.personal.core.protocol` types. Do not change the bridge or the wire
  for the desktop; if parity truly needs a bridge change, stop and report it.
- **No compatibility shims, no dead code.** A moved file is deleted from `:app`.
- **Tests.** New logic in `:shared` gets tests in `jvmSharedTest` (or `commonTest`). Desktop-only logic (navigation history,
  shortcuts) gets tests in `android/desktop/src/test`.
- **Commits.** Small commits per coherent step, subject prefixed `android:` / `desktop:`, English, ending with
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Stage explicit paths, never `git add -A`. Never push.

## Working as an agent

- **Start by fast-forwarding.** Isolation worktrees branch from `origin/main`, which lags the local `main` (main is never
  pushed). First command: `git merge --ff-only main`, then check `git log --oneline -3` contains the latest main commit.
- **Stay inside your file list.** Each agent prompt names the paths it owns; touching others means a merge conflict with a
  parallel agent. If you must, say so in your report instead.
- **Shared infrastructure.** Never change the worker's settings, the emulator's network/device state, or the bridge and its
  config. If something needs that, stop and report it as a question for the owner.
- **Merge gate.** Your branch is merged to main only if `testDebugUnitTest`, `:app:assembleDebug` and `:desktop:classes`
  pass on the worker (the Android app is the owner's daily app). Report the job ids and results.

## Strings in composeResources

Compose resources are not Android resources: `stringResource(Res.string.x, args)` only replaces `%N$s` / `%N$d`, so
- `%1$.0f`-style formats become `%1$s` with the number formatted in Kotlin (shared `FormatMath` helpers);
- `%%` becomes a plain `%`; Android escapes (`\'`, `\"`) become plain characters;
- `:sharedUi` and `:desktop` each have a JVM test that every `values` key exists in `values-zh-rCN` (and the reverse) and that
  no string keeps an Android-only format or escape. Keep it green.

## Building on the Windows worker

Never run Gradle in this container (no Android SDK). Use the `win-worker` MCP tools (`searchTools("win-worker")`):

- `win_run` with `project: "<your own name>"` (one per agent/worktree, e.g. `leash-desk-chat`), `project_dir: <repo root of
  your checkout>`, `shell: "cmd"`, `background: true`, `timeout: 3000`, `env: {GRADLE_OPTS: "-Xmx3g -Dfile.encoding=UTF-8"}`,
  `command: "cd android && gradlew.bat --no-daemon --console=plain <tasks> 2>&1"`. Then poll `win_job` (`status`, `logs`
  with `offset`). **Always `--no-daemon`**: a daemon keeps the job's output pipe open and the job never ends.
- Jobs of one `project` run one at a time; a non-background `win_run` waits behind a running job of the same project. Use
  another project name for a quick side command.
- A cold build takes ~10 min (the first `:app` build also builds the Go Tailscale AAR). Batch tasks into one run.
- Useful tasks: `:desktop:classes`, `:desktop:test`, `:sharedUi:compileKotlinJvm`, `:sharedUi:compileAndroidMain`,
  `:app:compileDebugKotlin`, `:app:assembleDebug`, `:shared:jvmTest`, `testDebugUnitTest` (all unit tests).
- Android regression check (phases that touch `:app` UI): the shared MuMu emulator (`adb -s 127.0.0.1:16384` through
  `win_run`) runs the owner's real paired app `dev.leash.personal`. Never install over it: build with
  `-PleashIdSuffix=.desk` (`:app:assembleDebug -PleashIdSuffix=.desk`, then `adb install -r` that APK), launch it, and check
  `dumpsys activity activities | findstr mResumedActivity` shows the `.desk` package before any tap. Screenshot with
  `adb exec-out screencap -p > shot.png`, pull it with `win_file`. Compare against the same screen of
  `dev.leash.personal` only by reading, never by tapping it. If adb is not reachable, say the Android look is unverified.
- Desktop screenshots: `:desktop:renderScreens` (see Phase 1) renders screens with the demo bridge to PNGs off-screen; pull them
  with `win_file` (`action: "pull"`) into your scratchpad and `Read` them. Compare with the Mac screenshots/code.

## Installer

`:desktop:packageMsi` (Compose Gradle plugin, jpackage of JDK 17, WiX 3.11) builds it, on Windows only.
`.github/workflows/windows-installer.yml` runs that and then `installer/check-installer.ps1` on the runner: install, start with
an empty profile, try the Java runtime inside, update to a higher version, start on `--demo` in Chinese, go back, uninstall.
Pull requests that touch `android/` get the MSI as the artifact `windows-msi` of the `android` run (7 days); releases carry
`Leash-Windows-<tag>-x64.msi`. It is unsigned, so SmartScreen warns about a downloaded copy.

**Versions** (`-PleashInstallerVersion`). Windows Installer compares MAJOR.MINOR.BUILD, at most 255.255.65535, and ignores a
fourth field. jpackage and Compose take a major version of 0 on Windows (only macOS refuses it).

| build | version | why |
|---|---|---|
| release `vX.Y.Z` | X.Y.Z | what Windows lists is the release's own number |
| pre-release tag, dry run of release.yml | 0.1.\<run number\> | below every release (the first was 0.2.0), so the final one replaces it |
| pull request | 0.0.\<run number\> | each run replaces the last, and every release replaces them |
| local | 0.0.1 | |

There is no number between 0.5.1 and 0.5.2, so a test build counts as older than an installed release. It still replaces
it: jpackage's installers allow downgrades (`JpAllowDowngrades`), and CI checks this direction too. Two different builds
must not share a version (the product code is made from it): Windows refuses the second one until the first is uninstalled.
So a re-run of the same workflow run does not install over its first attempt.

**Folders.** Per user, in `%LOCALAPPDATA%\LeashApp`. Every update and the uninstall delete that folder whole, so nothing
else may go there. Not jpackage's default `%LOCALAPPDATA%\Leash`: `tools/install-bridge.ps1` puts the bridge into its `bin\`,
and an update of the app would delete it. The app's data is in `%APPDATA%\Leash` (settings, window, device id, outbox) and
`~/.leash` (worktrees, and the bridge's own data); the installer knows neither. The `upgradeUuid` must never change.
Windows Installer documents the entry of Installed apps under HKLM even for per-user products: ask it for the install context
(`MsiEnumProductsEx`), not the registry hive.

**Java modules.** The app carries only the modules in `build.gradle.kts`. `:desktop:suggestRuntimeModules` (jdeps) lists those
the class files refer to; `jdk.crypto.ec`, `jdk.localedata`, `jdk.charsets` and `jdk.accessibility` are found at run time only,
so jdeps never names them. CI fails when jdeps names one the installed runtime lacks.

**Icon.** `node tools/make-ico.mjs` packs `src/main/resources/icons` into `installer/leash.ico`.

## Notifications

`notify/`: Windows' own toasts (`Windows.UI.Notifications`) through JNA, no library and no package identity. The app is known
to Windows by `ToastIdentity`: `HKCU\Software\Classes\AppUserModelId\dev.leash.personal.desktop` with DisplayName, IconUri
(`%APPDATA%\Leash\notification-icon.png`) and CustomActivator, written at every start. The uninstaller leaves that key; it does
nothing without the app. A click comes back through COM (`ToastActivator`, INotificationActivationCallback, registered while
Leash runs) with the toast's leash:// link, for banners, Action Center and toasts of an earlier run. No LocalServer32 is
registered, so with Leash not running a click starts nothing. Starting it from there needs a single-instance check first.

- One toast per request (group `req`) and per conversation (group `end`); answered, seen or another bridge: it is removed.
- The user's own switch in Windows makes `alertRequest` / `alertTurnEnd` return false. A policy or a failing call falls back
  to the tray's balloon, logged once. `--demo` always uses the tray, so it writes nothing.
- That switch also goes into the presence (`notifications off`), so the phones alert while Leash is not in front. Windows does
  not announce it: `Main.kt` looks again with each presence check, at most 15 s apart while someone is at the PC, and
  Settings, which says so, whenever its window gets the keyboard.
- `get_Setting` fails with "element not found" until the app has shown its first toast: that means enabled.

## A lost graphics device

A driver that is installed, updated or reset takes the Direct3D device away from every running app. skiko (0.150.2, and 0.158.0
still) checks none of the calls that say so: the window stands still, and its next change of size ends the process
(`makeDirectXSurface` reads a buffer that is not there; 2027-01-01, when a chipset driver restarted the card's PCIe port).
`app/SurviveLostGpu.kt` asks the device before every frame (0.5 µs) and has skiko start its renderer anew; without a card it
draws in software and tries Direct3D again after 1 s, 2 s, … 60 s. It reaches into skiko by reflection and by the place of two
fields in a native object: after a change of skiko's version run `SurviveLostGpuTest` on a PC with a graphics card (elsewhere
the part with the real window is skipped), and drop all of it once skiko handles this itself.

## Project reports

`projects/DesktopProjectReport*.kt`, after the Mac's `ProjectReportPage`. What the charts draw (lanes, steps, ring arcs, the
Markdown that is copied) is `ProjectReportLayout` in `:shared`, with tests.

- `ProjectDrafts.openReportId` is the open report: the page stands in the workspace's place, and leaving it (Esc, Alt+Left,
  the back button) shows the workspace as it was.
- `ReportEntrance` plays once per report on this device (`SeenReports`, kept in the preferences). A press or a scroll ends
  it, Reduce Motion skips it, and a page at rest asks for no frames (`ProjectReportPageTest`).
- The picture that is copied or saved is drawn off screen by `reportPicture`, without the page's scroll or entrance.

## System proxy

`DesktopProxySelector` (installed at startup in `Main.kt`, with `-Djava.net.useSystemProxies=true` in `appJvmArgs`) reads Windows' `Internet Settings` (`ProxyEnable`, `ProxyServer`, `ProxyOverride`, `AutoConfigURL`) via JNA on every connection so proxy toggles take effect without a restart, delegating `AutoConfigURL` PAC scripts to JDK 17's WinHTTP-backed `DefaultProxySelector` and falling back to `HTTPS_PROXY`/`HTTP_PROXY`/`ALL_PROXY` + `NO_PROXY` when Windows has no proxy set. Localhost, private/link-local ranges, Tailscale (`100.64/10`, `fd7a:115c:a1e0::/48`, `*.ts.net`), `*.local`, and single-label names always go direct without DNS lookup; a refused proxy fails over to direct (`Proxy.NO_PROXY`, plus an explicit direct retry in `DesktopLocalMcpManager` since `java.net.http.HttpClient` only tries the first entry).

`DesktopProxyEnv` (applied in `DesktopLocalProcess.inShell` and `DesktopLocalProcess.configured`) extends the same Windows manual system proxy to agent shell commands (foreground and background) and stdio MCP servers (`npx`, `uvx`, etc.) on every launch. When Windows' manual proxy is on, no `*_proxy` variable (either case) is already set in the environment, and the endpoint is reachable (checked via `DesktopProxySelector`'s dead-proxy cache or a 200 ms direct TCP connect probe cached for 5 s), it injects lowercase `http_proxy` / `https_proxy` (and `all_proxy` as `socks5h://` for SOCKS) without credentials, `no_proxy` (localhost, `127.0.0.1`, `::1`, `.local`, `.ts.net`, private/link-local CIDRs, `100.64.0.0/10`, `fe80::/10`, `fc00::/7`, and expressible `ProxyOverride` entries), and appends `-Dhttp(s).proxyHost`/`Port` + `"-Dhttp.nonProxyHosts=..."` (or `-DsocksProxyHost`/`Port` + `"-DsocksNonProxyHosts=..."` for SOCKS-only) to `GRADLE_OPTS` unless the user already configured proxy flags there (Gradle's `gradle.properties` `systemProp.*` still takes precedence over `GRADLE_OPTS` in both `--no-daemon` and daemon builds). PAC-only configurations leave child environments untouched, and `git` over SSH is not covered.

## Phases

### Phase 1 (two agents in parallel)

**F1 — design system to `:sharedUi`.** Move `android/app/.../ui/design/**` (tokens, theme, glass, motion, icons, live,
horizon bar, rose wait, toast, indication, haptics, `design/components/*`), `ui/markdown/*` and the reusable parts of
`ui/components/Common.kt` (provider marks, connection status) into `:sharedUi` `commonMain`; drawables they use go to
`composeResources/drawable`. Android-specific pieces (haptics, system bars, `PowerManager` reduced motion, bitmap cache)
become `expect`/`actual`. `:app` depends on `:sharedUi` and builds; the Android app looks the same (assembleDebug).

**D0 — desktop platform layer.** `DesktopApp` wiring an `AppModel` (like `LeashApplication`): file-backed `SettingsStore`
(`%APPDATA%\\Leash\\settings.json`; the token encrypted with Windows DPAPI via JNA `Crypt32Util`), `OkHttpTransport` with
`CLIENT_WINDOWS`, no embedded Tailscale (the user runs the Tailscale Windows client; say so in Settings later),
`AppHooks` (notifications via Compose `Tray` + `TrayState.sendNotification`, opening files/URLs with `java.awt.Desktop`),
network-change reconnect if cheap. Move the demo bridge (`android/app/src/debug/.../core/Demo*.kt`) into `:shared` so both
apps use it (Android release keeps `DemoTransport.factory = null` behaviour). Add `:desktop:renderScreens`: a JavaExec that
renders composables with `ImageComposeScene` (or `runDesktopComposeUiTest` + `captureToImage`) at 1100x860, light + dark,
to `android/desktop/build/screens/*.png`, using the demo bridge. Also check whether the worker can open a real window
(`:desktop:run` in the background, screenshot with a PowerShell `System.Drawing` capture) and record the answer here.

### Phase 2 (parallel, after Phase 1 is merged): leaf UI to `:sharedUi`

- **L-chat:** chat entries, activity/tool rows, live timeline, code blocks, diff/changes views, message images, file viewer
  pieces, subagent fold rows, request trays (`android/app/.../ui/chat`, `ui/files`).
- **L-quota:** quota/usage cards and charts, daily receipt card (`ui/quota`).
- **L-team:** Team cards and shared controls (`ui/team` leaf pieces).

### Phase 3 (parallel, after Phase 2): desktop screens, one agent per area, Mac file → desktop file

- **S-shell:** `App/` + `Sidebar/` + `Overlays/MacQuickSwitcher*`, `MacToast`, `Welcome/MacIgnitionOverlay`: window, menu
  bar + shortcuts (`LeashCommands` → Compose `MenuBar`, ⌘ → Ctrl), `MacNavigation` (selection, back/forward history,
  inspector placement), sidebar (deck, agent filter, needs-you/working/folders sections, rows, hover actions), toolbar.
- **S-chat:** `Chat/` + `Inspector/`: chat host, transcript list, composer + attachments (drag & drop, paste), question
  sheet/tray, second opinion, inspector panel (changes, files, split deck).
- **S-welcome:** `Welcome/` (minus ignition) + `MacNewSessionSheet`, `MacFolderBrowserSheet`, `MacParallelRace*`.
- **S-usage-settings:** `Usage/`, `MacQuotaSheet`, `MacQuotaPoolRow`, `MacDailyReceipt*`, `Settings/` (incl. pairing by pasted
  link, Tailscale note, notifications, voice keys).
- **S-team:** `Team/` (board/orbit/deck, thread view + timeline + composer, approvals, schedules, standing, new thread).
- **S-voice-ambient:** `Voice/` (audio capture via `javax.sound`, the Gemini backend from `:shared`; on-device SenseVoice via
  sherpa-onnx's Java bindings only if they ship Windows natives — otherwise report), `DeskPresence`. (The floating status
  capsule was later removed to match the Mac app.)

Each area agent: read the Mac files for its area, write the desktop equivalent with the same structure, numbers and
behaviour, reuse `:sharedUi`/`:shared`, render its screens, commit.

## Status

**Where it stands (2026-12-20):** every Phase 3 area is on main: S-shell, S-chat, S-team, S-welcome, S-usage-settings and
S-voice-ambient (minus on-device SenseVoice, below). Gates on the worker: job 20261220-110641-5bae35 (chat, team,
welcome), 20261220-121529-32e624 (usage, settings), 20261220-125222-4a39ab (voice, pill), 20261220-132011-633a14 (every
screen after the merges) and, after the follow-ups below, 20261220-144320-47a687 (35 screens x en/zh x light/dark); each ran testDebugUnitTest, :app:assembleDebug,
:desktop:classes, :desktop:test and :desktop:renderScreens, and the PNGs were reviewed. Seams closed after the merges: the
desktop tells the bridge someone is at the PC (presence `desk`/`why`, as the Mac), Settings has the ambient pill's two
switches, Ctrl+. stops the running turn, the composer bar keeps Send whole in Split View, and renders run effects on the
Swing thread (the Unconfined default threw "performMeasureAndLayout called during measure layout" 5 times per run and left
the markdown image loading; now 0).
- **Held for the owner: on-device SenseVoice.** sherpa-onnx's Java bindings with win-x64 natives are only on JitPack, so the
  port adds a `jitpack.io` repository (group `com.github.k2-fsa.sherpa-onnx` only) to `android/settings.gradle.kts`; the
  model is not bundled (`%APPDATA%\Leash\Models\sensevoice-small`), and loading the natives / decoding never ran. The three
  commits sit on branch `worktree-agent-a4019eab09bdf529a` (017b61e, 9538adb, 111c688; pick them in that order). Until then
  Windows offers the Gemini backend only, and Settings has no engine choice.
- **Follow-ups closed (2026-12-20, gate 20261220-144320-47a687: every screen, 35 x en/zh x light/dark, 0 exceptions):**
  the composer bar folds its chips to the widest variant that fits (`ui/FirstFit`, gauges go first as on the Mac); the
  toolbar has a centre slot and the usage period picker sits there (a menu when narrow); Settings is the Mac's 560x600;
  `AppModel.activityChanged` runs `foreground()` when the app becomes active, not on every unlock; a sleeping display
  counts as away (`GUID_SESSION_DISPLAY_STATUS`); the pill steps aside while any Leash window has focus; no shortcut holds
  Ctrl+Alt (AltGr) or takes Ctrl+Shift+0 / Ctrl+Shift+F (IME hotkeys): Ctrl+B sidebar, Ctrl+Shift+B panel, Ctrl+Shift+L dock,
  Ctrl+Shift+O new schedule, Ctrl+Shift+T Team, Ctrl+P browse files (`ShellCommandTest` holds these back); the Team pill
  keeps its glyph beside the badge; narrow orbit nodes stack (screen `team-board-narrow`); device-named voice wording is
  gone on both platforms (Java Sound only sees DirectSound's "Primary Sound Capture Driver"); "update failed" wording and
  14 duplicated keys live once in `:sharedUi`; `VoiceInPlaceField` is shared (`ui/voice`).
- **Window frame (2026-12-20, gate 20261220-164059-f01827):** Leash's icon on the windows, taskbar and tray; no Swing menu
  bar (the window runs the shortcuts itself, a "…" menu in the sidebar holds new / switcher / Settings / sample board / text
  size / Quit); the native caption tinted through DWM to the sidebar colour; Home's aura runs under the toolbar. Checked in
  a short real window (PrintWindow of its own pid): icon and frame as intended; the dark caption is unchecked.
- **No title bar of its own (2027-01-01):** the content reaches the window's top edge and draws minimize / maximize / close in
  its top row, as the Mac's unified toolbar. The window stays an ordinary decorated one: `app/NativeTitleBar` stands in front
  of its window procedure (JNA) and answers WM_NCCALCSIZE (no caption) and WM_NCHITTEST (`app/TitleBarHit`, plain
  functions), so dragging, snapping, snap layouts, shadow and animations are Windows'. Compose's child window is asked first and
  answers HTTRANSPARENT there. A row that drags the window has `Modifier.titleBarArea()`; **whatever takes clicks in it needs
  `Modifier.titleBarControl()`** (`ToolbarIconButton` and the toolbar's centre and actions have it), or a click drags instead.
  While a menu is open the whole row is the content's, so a click closes it. Windows 11 only; on Windows 10, after any native
  failure (also later on) or with the environment variable `LEASH_TITLE_BAR=native` the tinted native caption is there.
  `--demo --dark` / `--demo --light` show either theme. `TitleBarLayoutTest` keeps every page clear of the buttons at 760 dp;
  `TopRowPointerTest` finds a clickable without `titleBarControl()` and drags selections through the row.
- **Open questions for the owner:** whether Android should show the Mac's microphone-handshake states in the shared voice
  field (it passes none today); naming the input device through WASAPI (JNA) instead of Java Sound; `queued_file` stays in
  `:app` because it is read off the main thread.
- **Unverified:** the Android app after the moves (no emulator attached on 2026-12-20): its look, and its behaviour where
  shared code replaced app code (voice dictation now runs the shared state machine, the quota calibration sheet wraps the
  shared one; both compile and pass unit tests only); everything only a real window shows (tray, shortcuts incl. Ctrl+.,
  drag and drop, resizing, microphone capture, lock detection, the
  sleeping-display callback (`PowerSettingRegisterNotification` through JNA: compiles, never ran in a process), app focus
  across windows, the remapped shortcuts (Ctrl+P, Ctrl+B, Ctrl+Shift+B / L / O / T),
  debrief clipboard and save dialog, the bridge holding phone alerts back while someone is at the PC). Off-screen renders only.

- 2026-12-19: `:sharedUi` and `:desktop` modules created (a958ab6); empty window compiles.
- 2026-12-19 (D0): desktop platform layer. `DesktopApp`/`desktopModel` wire one `AppModel` (Swing thread, `CLIENT_WINDOWS`,
  demo link always available, no Tailscale); `FileSettingsStore` writes `%APPDATA%\Leash\settings.json`
  (`Settings` is `@Serializable` in `:shared`; token + voice key sealed with DPAPI via JNA); `DesktopHooks` alert through
  the tray; `NetworkWatcher` polls IPv4 addresses into the shared `NetworkChange`. The demo bridge lives in `:shared`
  `jvmSharedMain` (`DemoBridge`, `DemoScript`, …; `DemoTailnetNode` in `commonMain`). `--demo` runs the window on it.
- 2026-12-19 (S-shell): the app shell. `app/DesktopRoot` mirrors MacRootView (sidebar 204/226/300 dp, toolbar with
  Back / Forward, Welcome / Chat / Team / Usage detail, sheets as in-window `DesktopSheet` overlays, Ctrl+K switcher, toasts,
  cold-boot ignition after settings load). `DesktopShell` is the window's environment (`LocalDesktopShell`: model, scope,
  `DesktopNavigation`, `TeamController`, text scale, `ToolbarHost`). `ShellCommand` is the one command
  table (menu bar, switcher keycaps; every shortcut is Ctrl+…). Window prefs live in `desktop.json` beside settings.json
  (`DesktopPrefs`). Pure logic is in `:shared` `ui/list/SidebarSections`, `QuickJump`, `RelativeAge`, `ui/IgnitionNodes`.
  **Screen agents:** replace the named stubs (`welcome/DesktopWelcomeView`, `DesktopNewSessionSheet`,
  `DesktopParallelRaceSheet`, `chat/DesktopChatHost`, `team/DesktopTeamView`, `usage/DesktopUsageWorkspace`,
  `DesktopQuotaSheet`, `DesktopDailyReceiptSheet`, `settings/DesktopSettingsView`) keeping their signatures; set the
  toolbar with `DesktopToolbarItems(title, subtitle) { actions }`; Mac tokens are `Desk.colors`, `DeskType`, `DeskRadius`;
  sheets use `DesktopSheet` + `SheetHeader`/`SheetFooter`. `ScreenSpec.prepare` / `content` now take the
  `DesktopShell` (content defaults to `DesktopRoot`). Screens: `welcome`, `sidebar`, `quick-switcher`, `ignition`, `settings`,
  `sheet-toast`.
- 2026-12-20 (S-chat, S-team, S-welcome): the chat workspace + inspector (`chat/`, `inspector/`), the Team workspace (`team/`)
  and Welcome / New Session / folder browser / Parallel Race (`welcome/`) replace their stubs. Shared logic moved with them:
  `ErrorWords` (`:sharedUi`, both apps word errors from it), welcome logic (`ui/welcome`), Team deck/orbit/forms
  (`ui/team`), `SecondOpinion`, `UndoTarget`, `AttachmentMapper`, `ElicitationProgress` (`:shared`), PDF pages on the JVM
  through PDFBox. Screens: `welcome-unpaired`, `new-session`, `folder-browser`, `parallel-race`, `team-board`, `team-thread`,
  `team-schedules`, `team-new-thread`, `chat-demo`, `chat-question`, `inspector-changes`, `inspector-split`.
- 2026-12-20 (S-usage-settings): `usage/` (workspace, Quota sheet, Orbit Debrief) and `settings/` (General, Agents,
  Connection with pasted-link pairing and the DPAPI token, Shortcuts from the command table). Quota cap calibration moved to
  `:shared`/`:sharedUi`; the demo bridge answers `bridge/usage` and `bridge/usageBudget`. Screens: `usage`, `usage-detail`,
  `quota-sheet`, `daily-receipt`, `settings*`.
- 2027-01-01 (thought translation): `translation/` translates Gemini's thoughts on this PC. The models are Mozilla's Firefox
  Translations ones (MPL 2.0, credited in the section's footer), downloaded from Firefox's own CDN into
  `%APPDATA%\Leash\Models\translation` (about 52 MB for Chinese) once the user turns it on; off by default, as on Android. They
  are run by our own Kotlin code (`MarianTranslator`, floats, one low-priority thread), so no native library ships. In
  Chinese, the words of `DeveloperTerms` stay English (`TermKeeper`: they go through the model as "X1", "X2", and a sentence that
  loses or doubles one is translated plainly); try the model on a word before adding it. Versions, sizes
  and SHA-256 are pinned in the generated `TranslationPackTable.kt` (`node tools/gen-translation-packs.mjs`; a new version is
  downloaded in place of the old one). `MozillaTranslationBackendTest` translates for real when `LEASH_TRANSLATION_MODELS` names a
  folder with an installed model, and skips that otherwise. Screens: `translation-*`.
- 2026-12-20 (S-voice-ambient): `voice/` (javax.sound capture, the shared dictation state machine and Gemini backend, the
  mic in both composers, Ctrl+Shift+M) and `DeskPresence` through JNA. Screens: `voice-recording`. (The ambient floating
  pill originally added here was removed on 2026-12-31 to match the Mac app.)
- 2026-12-25 (sidebar): `sidebar/` follows the redesigned Mac sidebar: one row grid (`SidebarMetrics`), conversations indented
  under semibold folders, Home and Usage in the keyboard order, and a footer that gives up the agent count, then the latency,
  before "Direct"/"Relayed". Screens: `sidebar-wide`, `sidebar-min`, `sidebar-attention`.
- **Screenshots:** `:desktop:renderScreens` (add a screen with one line in `src/test/.../screens/ScreenRegistry.kt`; `-Pscreens=a,b`
  for a subset) writes `android/desktop/build/screens/<name>-<en|zh>-<light|dark>.png`. CJK renders fine on the worker.
- **Real window on the worker: yes, but it is someone's live desktop.** The worker runs in an interactive session (session 1),
  so `:desktop:run --args="--demo"` (own `win_run` project, background) opens a real window there — on top of whatever the owner
  is doing. A full-screen `System.Drawing` `CopyFromScreen` captures that whole desktop (private, and Leash may be covered), so
  do not use it. Capture only the app's window instead: the app prints `Leash desktop pid=<pid>`; in `pwsh` find that pid's
  visible window with `EnumWindows`/`GetWindowThreadProcessId` and `PrintWindow(hwnd, hdc, 2)` (PW_RENDERFULLCONTENT) into a
  `Bitmap`, pull the PNG, then `taskkill /PID <pid> /F` (never by image name: other agents' JVMs run there). Prefer
  `renderScreens`; open a real window only when a behaviour (focus, tray, resizing) needs it, and keep it short.
- **Memory and CPU:** `:desktop:soak` (`src/test/.../soak/`) uses the app in a real window off the screen, never focused, with a
  data folder of its own. `--args="leaks 20"`: the same round of use over and over, and what is still held after each; it has to
  level off. `--args="cpu"`: CPU and frame gaps per state; with nothing moving it has to be 0 frames.
