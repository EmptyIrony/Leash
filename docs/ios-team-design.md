# Leash iOS Team Feature: Phone-First UI/UX & Engineering Spec

> **Handoff target**: Claude Code (branch `feat/ios-team`, branched from `main` @ `cbc3a8d`)
> **Return to**: `agy` for Xcode build (`Leash` iOS + `LeashMac` macOS regression check), simulator/device visual QA, and merge.
> **Hard invariants**:
> 1. **`LeashMac`, watchOS, and Live Activity must suffer zero visual or behavioral regressions.** Shared model lifting (`TeamModel`, `SampleTeam`, `TeamAlerts`, `TeamScheduleModels`) must keep `LeashMac` compiling and behaving identically.
> 2. **Strict `kubai-tasks` compliance** across every new and modified iOS file (shared palette tokens, radius tokens, `Motion` curves, `ContentUnavailableView` empty states, inline contextual errors, undoable quick done, plain localized copy).
> 3. **Phone-first ergonomics**: Do **not** port macOS's 2D `TeamOrbitStage` canvas, hover-only actions, `.popover` dialogs, or drag-and-drop lanes to iPhone. Every interaction must work effortlessly one-handed on 375–430 pt screens.

---

## 1. Design Principles & Non-Negotiable Standards

### 1.1 Phone Ergonomics (iPhone 375–430 pt)
- **Thumb-zone navigation**: Peer-level bottom `TabView` (`Chats` | `Team`) when Team is available, with a live `Needs You` badge on the `Team` tab. Independent `NavigationStack`s preserve scroll position and active views across tab switches.
- **Scannable vertical cards, never multi-column grids**: Needs You cards and Active Thread cards stack full-width vertically in a native `List` (`.listStyle(.plain)` over `SpaceBackground`), enabling native iOS `.swipeActions`, `.refreshable`, and `.contextMenu`.
- **Bottom sheets over popovers**: Every confirmation, hand-over, remote folder prompt, role editor, schedule editor, and standing instructions form presents as a native iOS `.sheet` with `.presentationDetents` and keyboard avoidance—never a macOS `.popover`.
- **Tap targets ≥ 44×44 pt**: Every interactive pill, dismiss `×`, chip, and card CTA maintains at least 44×44 pt hit area (using `.padding` + `.contentShape` trick from `ChatView.composerErrorLine` when the visual glyph is smaller).
- **Zero hover-only affordances**: Copy actions live in `.contextMenu` / `.messageMenu`; Hand Over lives in a dedicated card button, leading swipe, and context menu; Mark Done lives in trailing swipe and context menu.

### 1.2 Project Design System ("Orbit" + iOS 26 Liquid Glass) & `kubai-tasks` Gates

Every item below is a **hard merge gate** verified via `rg` during `agy` review:

| Standard | Rule | Verification Check |
|---|---|---|
| **Shared Palette** (`kubai-tasks/ds-shared-palette.md`) | Zero raw `Color(red:)` or `UIColor(hex:)` literals in views. Add light/dark `PaletteColor` agent tint roles to `ios/SharedDesign/LeashPalette.swift` and expose `Theme.agentTint(for:)` in `Theme.swift`. Use agent tints with restraint (top hairline accent, active baton ring, handoff bridge line)—keep surfaces on `Theme.bgRaised` / `Theme.bgSunken` and chrome untinted Liquid Glass. | `rg "Color\(red:\|UIColor\(hex: 0x" ios/Leash` hits **only** `Theme.swift`. |
| **Radius Tokens** (`kubai-tasks/004-radius-tokens.md`) | Zero numeric `cornerRadius:` literals. Use `Theme.Radius.composer` (26), `.tray` (22), `.bubble` (20) / `.bubbleTail` (6), `.card` (16), `.row` (12), `.inset` (10), or `.capsule` / `.circle`. | `rg "cornerRadius: [0-9]" ios/Leash` hits **only** `Theme.swift`. |
| **Motion Vocabulary** (`kubai-tasks/011-easing-curves.md`) | Zero bare `withAnimation {` or inline `.smooth`/`.snappy`/`easeInOut` durations. Use `Motion.layout`, `Motion.disclose`, `Motion.quick`, `Motion.press`, and `Motion.{tray, banner, reveal, pop, swap, sent, trailingPop}`. | `rg "withAnimation \{\|\.smooth\(duration\|\.snappy\(duration\|easeInOut\(duration" ios/Leash` hits **only** `Theme.swift`. |
| **Empty States** (`kubai-tasks/022-empty-states.md`) | Never render a blank list. Every empty tab, empty agent filter, empty existing-conversations list, and empty search result renders `ContentUnavailableView` (or `ContentUnavailableView.search(text:)`) with an actionable `.glassProminent` primary button where applicable. | Manual check on every tab/filter/search state. |
| **Contextual Errors** (`kubai-tasks/016-chat-errors.md`) | Keep errors on the item or composer where they occur, with a recovery path (dismiss `×` or Retry). Clear on dismiss, retry, or input change. Announce composer errors via `AccessibilityNotification.Announcement`. | Composer, approval card, thread card, and sheet errors stay inline—never orphaned at list bottom. |
| **Undoable Quick Actions** (`kubai-tasks/016-queue-undo.md`) | Marking an idle thread (`!t.running && t.handoff == nil`) Done executes immediately with a floating glass Undo pill (`4 s` normal / `20 s` when `Platform.assistiveNavigation` is on) + `UndoManager` registration (shake-to-undo). Running/handing-off threads still confirm via `.confirmationDialog`. | Swipe-to-done on idle thread shows Undo pill and reopens on tap; Reduce Motion cross-fades only. |
| **Plain Localized Copy** (`kubai-tasks/016-stop-reason-copy.md`) | Zero raw identifiers (`autoLimit`, `needsFolder`, `end_turn`) on screen. Every user-visible string localized in both `en` and `zh-Hans` in `ios/Leash/Localizable.xcstrings`. | Reuse existing Mac Team keys; add new keys with `zh-Hans`. |

---

## 2. Shared Data & Architecture Refactor

Because `ios/Leash.xcodeproj/project.pbxproj` attaches the `Leash` and `SharedDesign` synchronized groups to **both** the `Leash` (iOS) and `LeashMac` (macOS) targets—and `LeashMac` only to macOS—lifting pure model/alert files into `ios/Leash/Core/` requires **zero `pbxproj` edits** and establishes a single source of truth.

### 2.1 Files to Lift (`ios/LeashMac/` → `ios/Leash/Core/`)

1. **`ios/Leash/Core/TeamModel.swift`** (moved from `ios/LeashMac/TeamModel.swift`)
   - Pure `Observation` + `SwiftUI` + `Foundation`; compiles unchanged on iOS and macOS.
   - Keep `TeamMember`, `TeamPresence`, `TeamApproval`, `TeamNext`, `TeamFlag`, `TeamThread`, `TeamEntry`, `TeamPrompt`, `TeamBoard`, `TeamHandover`, `TeamModel`, `BridgeError.needsFolder`, and `heldText(_:now:)` (move `heldText` here or into a shared utility so both targets use it!).
   - Also move `struct TeamThreadRoute: Hashable { let id: String }` here so `RootView`, `IOSTeamHomeView`, and `LeashMac` share one route type.
2. **`ios/Leash/Core/SampleTeam.swift`** (moved from `ios/LeashMac/SampleTeam.swift`)
   - Pure `Foundation`; compiles unchanged on iOS and macOS.
3. **`ios/Leash/Core/TeamScheduleModels.swift`** (extracted from lines 8–101 of `ios/LeashMac/TeamSchedules.swift`)
   - Contains `TeamSchedule`, `TeamRepeat`, `TeamScheduleEditor`.
   - `ios/LeashMac/TeamSchedules.swift` keeps `TeamSchedulesTabView`, `TeamLaneSchedules`, and `TeamScheduleSheet` (macOS views untouched).
4. **`ios/Leash/Core/TeamAlerts.swift`** (moved from `ios/LeashMac/TeamAlerts.swift`)
   - Update line 35 guard from:
     `guard !app.sceneActive, LocalNotifier.shared.canAlert else { return }`
     to:
     `guard !app.sceneActive, app.alertsHere, LocalNotifier.shared.canAlert else { return }`
   - Call `TeamAlerts.shared.update()` directly inside `AppModel.swift` right after `teamBoard` is assigned (in `case "ready":` and `case "team":`), so **both** iOS and macOS automatically post/withdraw Team notifications (and remove the redundant `trackTeamAlerts()` observer loop in `LeashMacApp.swift`, or keep it harmlessly idempotent—calling in `AppModel` is cleaner and ensures iOS gets updates immediately!).
   - Note: `app.alertsHere` guarantees iPhone stays silent while an unlocked Mac is attended, and alerts on iPhone whenever the Mac is locked/away.
5. **`ios/Leash/Core/AppModel+Remote.swift`**
   - Remove `#if os(macOS)` around `case "thread":` (lines 32 & 37) so `leash://thread?id=...` works on iOS too!
6. **`ios/Leash/Core/AppModel.swift`**
   - Add a lightweight helper `func refreshTeamBoard() async` that calls `teamCall("team/board", [:])` and updates `teamBoard` (for iOS pull-to-refresh on Team views).

### 2.2 Palette Additions (`ios/SharedDesign/LeashPalette.swift` & `ios/Leash/Theme/Theme.swift`)

Add contrast-checked light/dark agent tint roles to `LeashPalette`:
```swift
// Subtle agent brand tints (used sparingly on Team accents & active baton chips)
static let agentClaude = PaletteColor(light: 0xC85A32, dark: 0xDF7D57)
static let agentCodex  = PaletteColor(light: 0x158062, dark: 0x31BF97)
static let agentAgy    = PaletteColor(light: 0x4B50E6, dark: 0x7594FD)
```
Expose in `Theme.swift`:
```swift
static func agentTint(for id: String) -> Color {
    switch id {
    case "claude": Color(palette: LeashPalette.agentClaude)
    case "codex":  Color(palette: LeashPalette.agentCodex)
    case "agy":    Color(palette: LeashPalette.agentAgy)
    default:       Theme.accent
    }
}
```
*(Mac's `TeamOrbitCanvas.swift` may remain untouched to avoid Mac visual drift, or optionally reference `Theme.agentTint` later.)*

---

## 3. Navigation & Information Architecture (iOS)

### 3.1 Top-Level Navigation (`ios/Leash/Views/RootView.swift`)

Introduce a clean enum `IOSTab: Hashable { case chats, team }` and compute:
```swift
private var teamAvailable: Bool {
    model.teamSupported || TeamModel.shared.forcesSample
}
```
- **When `teamAvailable == true`** (standard for all modern Leash bridges, or when user enables Sample Team in Settings):
  Render a native iOS 26 **`TabView(selection: $selectedTab)`** with `.tabBarMinimizeBehavior(.onScrollDown)`:
  - **Tab 1 — Chats** (`value: IOSTab.chats`, label `"Chats"`, `systemImage: "bubble.left.and.bubble.right"`):
    - Owns `NavigationStack(path: $chatsPath)` with `SessionListView(showSettings: $showSettings, showNew: $showNew, inTabBar: true)`.
    - Destinations:
      - `String.self` → `ChatView(store: ..., openSession: ..., openTeamThread: routeToThread)` with `.toolbar(.hidden, for: .tabBar)`.
      - `FolderRoute.self` → `FolderSessionsView(route: $0)` with `.toolbar(.hidden, for: .tabBar)`.
  - **Tab 2 — Team** (`value: IOSTab.team`, label `"Team"`, `systemImage: "person.3"`):
    - `.badge(TeamModel.shared.board.needsYouCount)` (SwiftUI automatically hides `0` badges!).
    - Owns `NavigationStack(path: $teamPath)` with `IOSTeamHomeView(showSettings: $showSettings, openThread: { teamPath.append(TeamThreadRoute(id: $0)) })`.
    - Destinations:
      - `TeamThreadRoute.self` → `IOSTeamThreadView(threadID: $0.id, openSession: { teamPath.append($0) })` with `.id($0.id)` and `.toolbar(.hidden, for: .tabBar)`.
      - `String.self` → `ChatView(store: ..., openSession: { teamPath.append($0) }, openTeamThread: routeToThread)` with `.id($0)` and `.toolbar(.hidden, for: .tabBar)` (so opening an earlier conversation or standalone chat from a thread pushes onto `teamPath`, and Back returns straight to the Team thread!).
- **When `teamAvailable == false`** (older bridge without Team and Sample off):
  - Render the exact existing single `NavigationStack(path: $chatsPath)` with `SessionListView(showSettings: $showSettings, showNew: $showNew, inTabBar: false)` — **zero layout change** for legacy bridges.

### 3.2 `SessionListView` Adaptation When `inTabBar == true`
- On iOS 26, `.bottomBar` toolbar items inside a `TabView` stack awkwardly over the floating tab bar.
- Therefore, in `SessionListView.swift` (`#if os(iOS)`):
  - When `inTabBar == true`:
    - Keep `.searchable(text: $search, prompt: "Search conversations")` (standard navigation-bar search; omit `.searchToolbarBehavior(.minimize)` and `.bottomBar` items).
    - Put `New Conversation` (`square.and.pencil`) in `.topBarTrailing` alongside `QuotaRings`.
    - Hide active Team thread sessions from the default `Chats` list (`!searching && !showThreadSessions && s.pendingCount == 0 && activeSessionIds.contains(s.id)`) just like macOS, to eliminate duplicate clutter. Expose a `"Show Active Thread Chats"` toggle in `SettingsView`'s Team section (and always show them in search results or when `pendingCount > 0`).
  - When `inTabBar == false`: keep the existing `.bottomBar` search + compose toolbar verbatim.

### 3.3 Deep Link & Cross-Tab Routing (`RootView.consumeOpenRequest`)
- `request.threadId != nil` (from Team notification tap `leash://thread?id=...`):
  - Dismiss any open sheets (`showSettings = false`, `showNew = false`).
  - Switch `selectedTab = .team`.
  - Set `teamPath = NavigationPath([TeamThreadRoute(id: tid)])` (using `withAnimation(Motion.layout)` if non-empty, or direct append if empty, matching existing `route(to:)`).
- `request.sessionId` non-empty (Bark / Live Activity / session notification):
  - Switch `selectedTab = .chats`.
  - Route `chatsPath` identically to today.

---

## 4. Screen-by-Screen UI & UX Specification

### 4.1 Screen 1: Team Home (`IOSTeamHomeView.swift`)

```
┌─────────────────────────────────────────┐
│  [⚙•]        Team              [⋯]  [+] │
│        2 running · 5 threads            │
│  ┌───────────────────────────────────┐  │
│  │   Board  │  Schedules  │   Done   │  │  ← Native segmented Picker
│  └───────────────────────────────────┘  │
│                                         │
│  ┌───────────┐ ┌───────────┐ ┌────────┐ │  ← Agent Pulse Strip (horizontal)
│  │✳ Claude   │ │✦ Antigrav │ │◎ Codex │ │    Tap to filter; long-press menu
│  │● Working 2│ │● Working 1│ │○ Idle  │ │    ~60 pt tall, min 44 pt hit area
│  └───────────┘ └───────────┘ └────────┘ │
│                                         │
│  ✋ Needs You [2]                     ⌄ │  ← Collapsible triage section
│  ┌───────────────────────────────────┐  │    (hidden when count == 0)
│  │ ✳ → ◎  #44 结算接口幂等             │  │
│  │ 6 automatic hand-overs in a row   │  │
│  │ ▸ Handoff Note                    │  │
│  │ [ Keep ]  [ Approve (prominent) ][⋯]│ │
│  └───────────────────────────────────┘  │
│                                         │
│  Active Threads [5]          [Show All] │  ← Show All only when filtered
│  ┌───────────────────────────────────┐  │
│  │ ▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓ │  │  ← 2.5 pt agentTint bar
│  │ [#44] 结算接口幂等          [Looping]│ │
│  │ ◎ → [✳ Claude Code ●]        ↻ R3 │  │  ← Relay Chain
│  │ ┌───────────────────────────────┐ │  │
│  │ │ ❯ Fixing retry idempotency 2m │ │  │  ← Live telemetry (codeBg inset)
│  │ └───────────────────────────────┘ │  │
│  │ held 12m  ●●○○○○ 2/6  [⇄ Hand Over]│ │  ← Footer + 1-tap Hand Over pill
│  └───────────────────────────────────┘  │  ← Swipe trailing: Done (+ Undo)
│                                         │    Swipe leading: Hand Over
│  ┌───────────────────────────────────┐  │
│  │  Marked done              [ Undo ]│  │  ← Floating glass Undo pill (4s)
│  └───────────────────────────────────┘  │
│  ┌───────────────────────────────────┐  │
│  │      💬 Chats        👥 Team (2)  │  │  ← iOS 26 Liquid Glass Tab Bar
│  └───────────────────────────────────┘  │
└─────────────────────────────────────────┘
```

#### Chrome & Toolbar
- **Navigation Title**: `"Team"` (or `"Schedules"` / `"Done"` matching macOS, or keep `"Team"` with segmented picker right beneath — keeping `"Team"` as the stable tab title prevents jarring nav title jumps when switching segments!).
- **Navigation Subtitle**: Live concise summary:
  - Board: `"\(working) running · \(open.count) threads"` (append `" · Sample"` when `team.isSample`).
  - Schedules: `"\(schedules.count) scheduled"` (empty if 0).
  - Done: `"Done today: \(doneToday)"` (empty if 0).
- **Leading Toolbar**: `Button { showSettings = true } label: { ConnectionDot() }` (consistent with `SessionListView`).
- **Trailing Toolbar**:
  1. **`⋯` Menu (`ellipsis`)**:
     - If `!team.isSample`:
       - `Picker("Automatic Hand-Overs", ...)` (`Ask Every Time` = `0`, `Up to 3 / 6 / 10 / 20 in a Row`)
       - `Button("Standing Instructions…", systemImage: "text.badge.checkmark")` → presents `IOSTeamStandingSheet`
     - `Button("New Schedule…", systemImage: "clock")` → presents `IOSTeamScheduleSheet(.new(agent: filterAgent))`
     - If `team.isSample`:
       - `Divider()`
       - `Button("Replay Sample", systemImage: "arrow.clockwise")`
  2. **Primary `+` Button (`plus`)**:
     - On `Board` / `Done`: opens `IOSTeamNewThreadSheet(members: board.members, initialAgent: filterAgent)`.
     - On `Schedules`: opens `IOSTeamScheduleSheet(.new(agent: filterAgent))`.
     - Disabled only if `!team.isSample && !model.isConnected`.
- **Search**:
  - `.searchable(text: $search, prompt: "Search threads")` on `IOSTeamHomeView` filters active threads (on Board), schedules (on Schedules), and done threads (on Done) by title, ref, step, or holder name.
  - When `!search.isEmpty` and filtered results are empty → `ContentUnavailableView.search(text: search)` (`022-empty-states.md`).

#### Section 1: Agent Pulse Strip (`Board` segment only)
- Horizontal `ScrollView(.horizontal, showsIndicators: false)` inside the top non-card list row (`padding(.horizontal, 16)`).
- One pill/chip per `TeamMember` (`Theme.Radius.row`, `Theme.bgRaised`, `minHeight: 54`, `minWidth: 112`):
  - Leading: `AgentIcon(agent: m.id, size: 18)` inside a 32×32 `Theme.bgSunken` circle with a subtle 1.5 pt presence ring (`Theme.running` when `.working`, `Theme.attention` when `.waitingForYou`, `Theme.hairline` when idle/nextRun/offline).
  - Trailing stack:
    - Row 1: `m.name` (`.subheadline.weight(.semibold)`, `lineLimit(1)`) + optional `server.rack` (`.caption2`, `Theme.textTertiary`) if `m.isRemote`.
    - Row 2: Live presence dot (`5.5 pt`) + short status (`Working`, `Idle`, `Waiting`, `Next 08:30`, `Offline`) + `" · \(laneCount)"` when `laneCount > 0`.
  - Selected state (`filterAgent == m.id`):
    - Fill overlay `Theme.accent.opacity(0.10)`, border `Theme.accent.opacity(0.75)` (`1.5 pt`), `Haptics.selection()`.
  - **Tap**: toggles `filterAgent` with `withAnimation(Motion.layout)`.
  - **Long-press (`.contextMenu`)**:
    - `New Thread with \(m.name)…` (`plus.bubble`)
    - `New Schedule for \(m.name)…` (`clock`)
    - `Edit Role…` (`person.text.rectangle`) → presents `IOSTeamRoleSheet`
    - `Standing Instructions…` (`text.badge.checkmark`) → presents `IOSTeamStandingSheet`

#### Section 2: Needs You Triage Stack (`Board` segment, only when `board.needsYouCount > 0`)
- Collapsible section header: `hand.raised.fill` (`Theme.attention`) + `"Needs You"` + count capsule (`Theme.attention` fill, white bold digits) + animated chevron (`Motion.disclose`).
- Renders full-width cards (`Theme.Radius.card`, `Theme.bgRaised`, `Theme.attention.opacity(0.45)` stroke):
  1. **`IOSTeamPromptCard`** (permission prompts & elicitations):
     - Header: `AgentIcon(size: 18)` + `"\(board.name(p.agent))"` + relative timer (`Waiting 2m`) + thread/conversation subtitle. Tapping header opens the thread/conversation.
     - Body: `p.text` (`.subheadline`, up to 3 lines; if command-like, sits in `Theme.bgSunken` `Theme.Radius.inset`).
     - Actions (`ViewThatFits` horizontal side-by-side, stacking vertically at Accessibility Dynamic Type sizes, matching `PendingCard.swift`!):
       - If `p.isPermission`: **`Deny`** (`.glass`, full-width) + **`Allow`** (`.glassProminent`, full-width).
       - Else: **`Open`** (`.glassProminent`, full-width).
     - Haptics: `Allow` → `.impact(.medium)`, `Deny` → `.impact(.soft)`.
  2. **`IOSTeamApprovalCard`** (pending automatic/remote/offline hand-over):
     - Header: `[AgentIcon(a.from)] → [AgentIcon(a.to)]` + tappable thread title (`openThread`) + reason caption (`.limit`, `.offline`, `.folder`).
     - Optional `a.question` (`.subheadline`, `Theme.textSecondary`, `lineLimit(3)`).
     - Collapsible `DisclosureGroup("Handoff Note")` → `MarkdownView(text: a.note)` inside `Theme.bgSunken` `Theme.Radius.inset`.
     - Inline error label (`Theme.danger`, `Motion.reveal`) if approve/decline fails.
     - Action bar:
       - **`Keep`** (`.glass`, flex width) — `team.decline(t.id)`.
       - **`Approve`** (`.glassProminent`, flex width) — `approve(a.to)`.
       - **`⋯` Menu (`ellipsis.circle`)** (`.glass`, 44×44) — `"Hand to \(m.name) Instead"` for every member `m.id != a.to`.
     - If `approve(...)` throws `BridgeError.needsFolder`: presents **`IOSTeamRemoteFolderSheet`** (not a popover!) so the user can pick a recent folder, browse via `FolderBrowser`, or type the path and immediately complete approval.
  3. **`IOSTeamStoppedCard`**:
     - `AgentIcon` + thread title + `"\(board.name(t.holder)) stopped and waits for you"`.
     - Trailing **`Inspect`** (`.glassProminent`, `.controlSize(.small)`) → opens thread.
  4. **`IOSTeamUnassignedCard`**:
     - `tray` icon + thread title + `"Unassigned · suggested \(name)"` / `"Unassigned"`.
     - Trailing **`Give to \(name)`** (or **`Assign`**) (`.glassProminent`, `.controlSize(.small)`) → opens `IOSTeamHandoverSheet` prefilled with `t.usual`.

#### Section 3: Active Threads Deck (`Board` segment)
- Uses native `List` rows with `.listRowSeparator(.hidden)`, `.listRowBackground(Color.clear)`, `.listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))`.
- **Card Anatomy (`IOSTeamThreadCard`)**:
  - Container: `Theme.bgRaised`, `RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)`, hairline border (or `Theme.attention.opacity(0.45)` when flagged/approval/waiting).
  - Top 2.5 pt accent strip: `Theme.agentTint(for: holder)` (opacity `0.9` if running/handing off, `0.45` if idle; `Theme.attention` if unassigned).
  - **Row 1**: Optional `ref` tag (`#44`, `Theme.Radius.inset` or capsule) + optional `clock` icon if `t.scheduled` + **Title** (`.body.weight(.semibold)`, `lineLimit(2)`) + optional `IOSTeamFlagBadge` (`Looping` / `Stalled`).
  - **Row 2**: **`IOSTeamRelayChain`** (past agent icons → active holder capsule with `AgentIcon` + name + running/attention dot → optional approval/next-hop indicator + `↻ R\(round)` pill).
  - **Row 3 (Live Telemetry / Step)**:
    - `.writing(from, _)`: sunken `Theme.Radius.inset` bar with `doc.text.fill`, shimmering `"Writing handoff note (\(name))…"`, and trailing **`Stop`** button (`Theme.danger`, 44 pt hit area).
    - `t.approval != nil`: amber `Theme.Radius.inset` strip `"Hand-over to \(name) awaits approval"`.
    - `t.running`: `IOSTeamCardLiveLine` inside `Theme.codeBg` `Theme.Radius.inset` (`❯ <liveLine>` monospaced + shimmer + live `.timer`, watching `ChatStore` cleanly with `.task(id:)` / `.onDisappear`).
    - `t.next == .handOver(to)` / `.finish`: 1-line status caption.
    - Else: `t.step` (up to 2 lines, `.subheadline`, `Theme.textSecondary`) or `"Waiting for you"`.
  - **Inline Error** (if `t.error != nil && t.handoff == nil`): `Label(error, systemImage: "exclamationmark.triangle.fill")` in `Theme.danger`, `.footnote`.
  - **Row 4 (Footer)**:
    - Left: optional `"Return to \(home)"` button (if `t.borrowedFrom != nil`) + `"held \(heldText)"` + optional `IOSTeamAutoDots(used: t.auto, limit: b.autoLimit)`.
    - Right: if `!others.isEmpty && t.handoff == nil`, compact **`Hand Over`** pill button (`arrow.triangle.swap`, `.caption.weight(.semibold)`, `Theme.accent`, `Theme.accent.opacity(0.12)` capsule fill, `minHeight: 30` with 44 pt hit area) → opens `IOSTeamHandoverSheet`!
- **Row Gestures**:
  - **Tap card**: opens `IOSTeamThreadView`.
  - **Swipe trailing** (`.swipeActions(edge: .trailing, allowsFullSwipe: !t.running && t.handoff == nil)`):
    - `Mark Done` (`checkmark.circle.fill`, tint `Theme.success`).
    - If idle (`!t.running && t.handoff == nil`): immediately calls `team.markDone(t.id)`, plays `Haptics.success()`, shows the **Undo Pill** for `4 s` (`20 s` assistive), and registers reopen with `undoManager`!
    - If busy (`t.running || t.handoff != nil`): opens `.confirmationDialog` (`"\(name) is still working on it"` → `"Mark as Done Anyway"`).
  - **Swipe leading** (`.swipeActions(edge: .leading, allowsFullSwipe: true)`, when `t.handoff == nil`):
    - `Hand Over` (`arrow.triangle.swap`, tint `Theme.accent`) → opens `IOSTeamHandoverSheet`.
  - **Context Menu**:
    - `Stop Hand-Over` (if `t.handoff != nil`)
    - `Hand Back to \(home)` (if `t.borrowedFrom != nil && t.handoff == nil`)
    - `Hand Over…` (opens `IOSTeamHandoverSheet`)
    - `Continue in New Conversation` (`fresh: true`)
    - Divider
    - `Open Thread`
    - `Open \(holder)’s Live Chat` (if session exists)
    - `Mark as Done`

#### Undo Pill (`kubai-tasks/016-queue-undo.md`)
- Overlaid at `.bottom` above safe area when `undoDoneThread != nil`:
  - `HStack(spacing: 12)`: `checkmark.circle.fill` (`Theme.success`) + `"Marked “\(title)” as done"` (`.subheadline`, `lineLimit(1)`) + `Spacer()` + **`Undo`** button (`.subheadline.weight(.semibold)`, `Theme.accent`, 44 pt hit area).
  - Styled with `.glassEffect(.regular, in: .capsule)` (untinted glass, `Motion.layout` + `Motion.pop` transition; cross-fade only under Reduce Motion).
  - Auto-dismisses after `AppModel.queueUndoWindow` (`4 s` / `20 s` assistive).
  - Tapping `Undo` (or shaking phone via `UndoManager`) calls `team.reopen(id)` with `Haptics.selection()`.

#### Done Segment (`Board` → `Done`)
- Lists `board.done` cards (`Theme.bgRaised`, `Theme.Radius.card`):
  - Title + optional `ref` + compact `IOSTeamRelayChain(compact: true)` + trailing **`Reopen`** button (`.glass`, `.controlSize(.small)`).
  - Tap opens `IOSTeamThreadView` (read-only timeline with bottom `"Reopen"` bar).
  - Trailing swipe: `Reopen` (`arrow.uturn.backward.circle.fill`, `Theme.accent`).
- Empty state (`022-empty-states.md`):
  - `ContentUnavailableView` with `checkmark.circle`, title `b.doneToday > 0 ? "Done Today: \(b.doneToday)" : "Nothing Done Yet Today"`, concise description.

---

### 4.2 Screen 2: Team Thread Detail (`IOSTeamThreadView.swift`)

```
┌─────────────────────────────────────────┐
│ ‹ Team     #44 结算接口幂等    [Live] [⋯]│  ← Inline nav bar + 1-tap Live toggle
│            Claude Code holds the baton  │
├─────────────────────────────────────────┤
│ [◎ Codex] → [✳ Claude Code ●]   [↩Ret] │  ← Sticky Baton Strip (44 pt, tap chip
├─────────────────────────────────────────┤    to inspect that agent's Live Chat)
│                                         │
│               ┌───────────────────────┐ │  ← .you entry: iOS UserBubble
│               │ 请修一下超时重试的幂等键 │ │    (right-aligned, Radius.bubble/Tail)
│               └───────────────────────┘ │
│                                         │
│  ┌───────────────────────────────────┐  │  ← .handoff / .passed bridge card
│  │ [◎ Codex] ──→ [✳ Claude]  Auto · 12m│ │    (dual agentTint subtle gradient)
│  │ Timeout retry path skips key check│  │
│  └───────────────────────────────────┘  │
│                                         │
│  ✳ Claude Code  [Handoff note]   13:14  │  ← .agent entry (MarkdownView)
│  ┌───────────────────────────────────┐  │    Handoff note in card w/ 3pt bar
│  │┃ Fixed idempotency key lookup in  │  │    Long-press: Copy / Select Text
│  │┃ retry handler and added 3 tests. │  │
│  └───────────────────────────────────┘  │
│  🔧 Worked 4m · 6 tool calls            │
│                                         │
│  ┌───────────────────────────────────┐  │  ← Live TeamWorkingCard (tappable)
│  │ ✳ Claude Code is working…   1:42  │  │    Tap anywhere → switches to Live
│  │ ❯ npm test -- retry.spec.ts   Live›│ │
│  └───────────────────────────────────┘  │
│                                    [↓]  │  ← Floating glass scroll-to-bottom
│  ┌───────────────────────────────────┐  │  ← GlassEffectContainer dock:
│  │ ✳ Claude → ◎ Codex · Hand Over  × │  │    Optional Approval / Prompt /
│  │ Claude writes a note first, then  │  │    Inline Hand-Over Tray (Radius.tray)
│  │ passes the baton to Codex.        │  │
│  └───────────────────────────────────┘  │
│  ┌───────────────────────────────────┐  │  ← Liquid Glass Composer Slab
│  │ [+]  Message Claude Code…     [↑] │  │    (Radius.composer = 26, identical
│  └───────────────────────────────────┘  │    ergonomics to ChatView.slab)
└─────────────────────────────────────────┘
```

#### Core Capabilities & Parity
1. **In-Place Mode Switcher (Timeline ↔ Live Agent Chat)**:
   - `private enum ContentMode: Hashable { case timeline; case session(agent: String, sessionId: String) }`
   - **Baton Strip** (`.safeAreaBar(edge: .top, spacing: 0)`):
     - Horizontal `ScrollView` of participant chips in relay order (past participants → current holder).
     - Each chip (`minHeight: 32`, 44 pt vertical hit area): `AgentIcon(size: 14)` + name + status indicator (`Writing…` shimmer, `Theme.running` dot, or dimmed `Paused`).
     - Active/viewed chip highlighted with `Theme.agentTint(for: p)` ring + subtle fill.
     - **Tap chip** (if `t.sessions[p] != nil`): toggles between `.timeline` and `.session(agent: p, sessionId: sid)` (`Haptics.selection()`, `Motion.quick`).
     - **Long-press chip**: context menu (`View Live Session Here`, `Open Standalone Conversation`, `Hand Over to \(name)`, and `Earlier Conversation 1, 2…` pushing onto `teamPath`).
     - Trailing toolbar button mirrors this: shows `terminal` (`"Live"`) when in Timeline, or `text.bubble` (`"Timeline"`) when watching a live session.
   - **Live Mode**:
     - Renders `ChatView(store: model.store(for: sid), openSession: openSession, embedded: true).id(sid)`.
     - Automatically follows `t.holder` when the baton moves while the user is watching live (exact macOS behavior).
2. **Unified Multi-Agent Timeline**:
   - Canvas: `SpaceBackground(stars: false)` (matches iOS `ChatView`).
   - Scroll pinning: Reuses geometry-based bottom-pinning + floating Liquid Glass `jumpButton` (`arrow.down`, 36×36, `.overlay(alignment: .bottomTrailing)`).
   - Entries:
     - `.you(text, files, imageCount)`: Right-aligned iOS bubble matching `EntryViews.UserBubble` (`Theme.accent.opacity(0.16)`, `UnevenRoundedRectangle(topLeading: bubble, bottomLeading: bubble, bottomTrailing: bubbleTail, topTrailing: bubble)`), with `FileChip`s and image count pill above, and `.messageMenu(text)`.
     - `.agent(who, text, work, note)`: Full-width `MarkdownView(text: text)` + `.messageMenu(text, markdown: true)`. When `note == true`, wrapped in `Theme.bgRaised` `Theme.Radius.card` with 3 pt leading `Theme.agentTint(for: who)` capsule bar and subtle border.
     - `.handoff` / `.passed` / `.restart`: Dual-tinted bridge card (`Theme.Radius.row`) with `[From] → [To]`, badge (`Assigned` / `Handed Over` / `Auto Relay` / `Fresh Context` / `New Conversation`), timestamp, and selectable instruction text.
     - `.round(n, text)`: Sunken `Theme.Radius.inset` card with `↻ Round \(n)` capsule (`Theme.attention` when `n >= 3`).
     - `.problem(text)`: `Theme.danger` inline error box (`Theme.Radius.inset`, `Theme.danger.opacity(0.10)`).
     - `.event(who, text)`: Quiet metadata row with icon + localized event text + timestamp.
     - Trailing `.writing(from)`: Shimmering row + inline `Stop` button (`Theme.danger`).
     - Trailing `.working(holder)`: Tappable card (`Theme.bgRaised`, `Theme.Radius.card`) with `AgentIcon`, shimmer `"working…"`, live timer, monospaced `❯ <liveLine>`, and `"Live ›"` chevron → taps straight into `.session(agent: holder, sessionId: sid)`.
3. **Liquid Glass Bottom Dock (`.safeAreaBar(edge: .bottom, spacing: 0)`)**:
   - Single `GlassEffectContainer(spacing: 8)` holding:
     1. Docked `IOSTeamApprovalCard(docked: true)` (if `t.approval != nil`, `.glassEffect(.regular, in: .rect(cornerRadius: Theme.Radius.tray))` + `Theme.attention.opacity(0.45)` stroke).
     2. Docked `IOSTeamPromptCard(docked: true)` for prompts belonging to `t.id`.
     3. Docked `InlineHandOverTray` (when `handOverTarget != nil`):
        - Shows `[Holder] → [Target Menu Pill]` + dismiss `×` (44 pt hit area).
        - Explains baton pass (`"\(holder) writes a handoff note first…"`).
        - If `handOverNeedsFolder`: inline remote folder row with path `TextField` + `"Browse…"` button opening `IOSTeamRemoteFolderSheet` (or `FolderBrowser` sheet)!
        - Inline `handOverError` line (`Theme.danger`, `Motion.reveal`).
        - Styled as untinted/lightly-tinted Liquid Glass (`Theme.Radius.tray`).
     4. **Thread Composer Slab** (if `!t.merged`):
        - Styled identically to iOS `ChatView.slab` (`Theme.Radius.composer`, `minHeight: 48`, `.glassEffect(.regular.tint(isHandOver ? Theme.accent.opacity(0.12) : .clear), in: .rect(cornerRadius: Theme.Radius.composer))`).
        - Top banners inside slab:
          - `composerErrorLine` (exact `016-chat-errors.md` spec: `Theme.danger` icon + message + 44 pt dismiss `×` + VoiceOver announcement).
          - Horizontal `attachmentStrip` (56×56 photo thumbnails with `×` remove, `ComposerFileChip` with upload spinner).
        - Input row:
          - Leading button (34×34, 44 pt hit):
            - In normal mode: `+` `Menu` (`Photo Library` if `targetTakesImages`, `Choose Files`, Divider, `Hand Over To` submenu listing other members with live status & `(usual)`).
            - In Hand-Over Mode: `arrow.triangle.swap` (`Theme.accent`) tapping to exit Hand-Over Mode (`Haptics.selection()`).
          - Multiline `TextField` (`axis: .vertical`, `lineLimit(1...8)`), prompt `"Message \(name)"` or `"Instruction for \(name) (optional)"`.
          - Trailing submit button:
            - Normal mode: 34×34 circle `arrow.up` (`Theme.accent` when enabled; spinner while uploading).
            - Hand-Over mode: compact capsule `Hand Over` + `arrow.right` (`Theme.accent` when enabled; spinner while busy).
        - Full attachment pipeline matching Mac `TeamThread.swift` (JPEG image upload or PNG fallback when `!targetTakesImages`, `model.upload` caching per `agent|fileId` so retrying after `needsFolder` doesn't re-upload!).
     5. If `t.merged`: calm glass bar `"Marked as done"` + **`Reopen`** (`.glassProminent`).
4. **Toolbar `⋯` Menu**:
   - `Stop Hand-Over` (when `t.handoff != nil`, destructive)
   - `Continue in New Conversation` (when `!t.merged && holder != nil`, opens `IOSTeamHandoverSheet(fresh: true)`)
   - `Mark as Done` / `Reopen`
   - `Open Standalone Chat` (if holder has a session)
   - `Earlier Conversations` submenu (if any participant has `t.earlier`)

---

### 4.3 Screen 3: Mobile Sheets (`IOSTeamSheets.swift`)

All sheets use `NavigationStack`, `.inlineNavigationTitle()`, `.presentationDragIndicator(.visible)`, inline `Theme.danger` error rows (never alerts for form validation), and `Haptics` on submit/error.

1. **`IOSTeamHandoverSheet`** (`.presentationDetents([.medium, .large])`)
   - Unified mobile sheet supporting 4 modes via a clean enum:
     - `.handOver(thread: TeamThread, initialTarget: String?)`
     - `.assign(thread: TeamThread, initialTarget: String?)` (unassigned thread)
     - `.restart(thread: TeamThread, agent: String)` (`fresh: true` on current holder)
     - `.escalate(sessionId: String, fromAgent: String, title: String, initialTarget: String?)` (promotes standalone `ChatView` via `TeamModel.shared.promoteAndHandOver`!)
   - Body (`Form` or scrollable grouped sections):
     - **Target Agent Picker** (hidden in `.restart` mode): horizontal scrollable agent pods (`AgentIcon`, name, live status dot, `(usual)` tag, `server.rack` if remote).
     - **Instruction** section: multiline `TextField("What should \(name) work on?", text: $question, axis: .vertical)` (`lineLimit(3...6)`, prefilled with `thread.ask`).
     - **Remote Folder** section (dynamically revealed via `Motion.reveal` when `BridgeError.needsFolder` is thrown):
       - Explanation caption (`"\(name) works on another computer…"`).
       - Editable path `TextField` prefilled with `target.home`.
       - Quick recent folder chips (`model.recentFolders(agent: target.id)`).
       - `NavigationLink` to `FolderBrowser(path: nil, agent: target.id, actionTitle: "Use This Folder")`!
     - Calm footer explaining handoff note behavior.
     - Inline error section if submission fails.
   - Toolbar: `Cancel` (leading) + primary CTA (`Hand Over` / `Start` / `Continue`, trailing, disabled while busy or folder missing, shows inline `ActivitySpinner` while busy).

2. **`IOSTeamNewThreadSheet`** (`.presentationDetents([.large])`)
   - Follows `NewSessionView.swift` idioms:
     - **Source Segmented Picker**: `New` | `Existing (\(count))`.
     - **Agent Picker**: Horizontal agent pods showing `AgentIcon`, name, live status dot, custom role, and remote badge. Inline `Theme.attention` notice if chosen agent is offline.
     - **`New` Mode**:
       - `Message` section: multiline `TextField("What should it work on?", axis: .vertical, lineLimit: 4...8)`.
       - `Folder` section: current folder display (editable path), quick `Recent folders` menu/chips, and `NavigationLink` to `FolderBrowser(path: nil, agent: agent, actionTitle: "Use This Folder")`.
       - `Title` section (optional): prompt dynamically previews the message's first line.
     - **`Existing` Mode**:
       - List of standalone conversations (`s.agent == agent && s.thread == nil`, up to 30, newest first) with checkmark selection, short path, running dot, relative time, and disabled lock state if `lockedBy != nil`.
       - Empty state: `ContentUnavailableView("No Standalone Conversations", systemImage: "bubble.left.and.bubble.right", description: Text("\(agentName) has no conversation outside a thread."))`.
       - Optional `Title` override field.
     - Inline error banner (`Theme.danger`).
     - Toolbar: `Cancel` + `Start` / `Add` (prominent, disabled when `!ready`). On creation, dismisses and pushes the new `IOSTeamThreadView` with the zero-jank transaction pattern from `RootView`.

3. **`IOSTeamRemoteFolderSheet`** (`.presentationDetents([.medium, .large])`)
   - Triggered by `IOSTeamApprovalCard` (or `InlineHandOverTray`) when a remote agent needs its project folder named once.
   - Contains: explanation, path `TextField` (prefilled with `member.home`), recent folders list for that agent, `NavigationLink` to `FolderBrowser(path: nil, agent: agent, actionTitle: "Use This Folder")`, inline error, and `Cancel` / `Confirm` (`Approve`).

4. **`IOSTeamStandingSheet`** (`.presentationDetents([.large])`)
   - Mirrors `TeamStandingSheet.swift`: `NavigationStack` + `Form`, one section per `TeamMember` with `AgentIcon` header, multiline `TextField(prompt: Text("None"), axis: .vertical)`, inline warning if `> 4000` chars, explanatory footer, inline error, `Cancel` / `Save`.

5. **`IOSTeamRoleSheet`** (`.presentationDetents([.height(260), .medium])`)
   - Replaces Mac's `TeamMemberRolePopover`: edits `TeamModel.shared.customRoles[member.id]` with `TextField("e.g. Backend, Review, UI & SFX")`, `Clear` button (when non-empty), `Cancel`, and `Save`.

---

### 4.4 Screen 4: Schedules (`IOSTeamSchedulesView.swift`)

- **Schedules Segment** inside `IOSTeamHomeView`:
  - Empty state (`board.schedules.isEmpty`): `ContentUnavailableView` (`clock.badge.plus`, `"No Schedules Yet"`, description, prominent `"New Schedule"` button).
  - Non-empty: `List` (`.listStyle(.insetGrouped)` over `SpaceBackground`) grouped by `TeamMember` (header shows `AgentIcon` + agent name + compact `"Add"` button; agents with 0 schedules either show a quiet `"No scheduled runs"` row or hide when searching).
  - Each `TeamSchedule` row (`Theme.bgRaised`):
    - Leading status glyph (`clock.fill` accent, `pause.circle.fill` tertiary, `exclamationmark.triangle.fill` danger).
    - Middle stack: Title (`.body.weight(.semibold)`), schedule pill (`Every day 08:30`, `Theme.bgSunken` capsule), 1-line prompt preview, `"Next … · Last …"` metadata, and inline `Theme.danger` error if `s.error != nil`.
    - Trailing: Live `ActivitySpinner` if `s.starting`, else native **`Toggle`** directly bound to `team.setSchedule(s.id, enabled:)`!
    - **Tap row**: opens `IOSTeamScheduleSheet(.edit(s))`.
    - **Swipe leading**: `Run Now` (`play.fill`, `Theme.accent`).
    - **Swipe trailing**: `Delete` (`trash`, destructive, triggers `.confirmationDialog("Delete “\(s.title)”?", message: "Threads it started stay on the board.")`).
    - **Context menu**: `Run Now`, `Open Last Thread` (if `s.lastThread` exists on board), `Pause`/`Resume`, `Edit`, `Delete`.
- **`IOSTeamScheduleSheet`** (`.presentationDetents([.large])`):
  - Native iOS `Form` inside `NavigationStack`:
    - `Picker("Agent", ...)`, `DatePicker("Time", displayedComponents: .hourAndMinute)`, `Picker("Repeat", ...)` (`Every day` / `Weekdays` / `Weekends` / custom preserved).
    - **Folder row**: editable `TextField` + `Menu` of recent folders + `NavigationLink` to `FolderBrowser(path: nil, agent: agent, actionTitle: "Use This Folder")` (huge mobile UX win over Mac's plain text field!).
    - `Title` field (optional, prompt = first line of message).
    - `Toggle("Enabled")` (when editing).
    - `Message` section: multiline `TextField("What should it do each time?", axis: .vertical, lineLimit: 4...8)`.
    - Live status section (when editing): `Next Run`, `Last Run`, inline error, `Run Now`, and destructive `Delete Schedule…`.
    - Inline form error row (`Theme.danger`).

---

### 4.5 Screen 5: Two-Way Linkage with Standalone `ChatView` & `SettingsView`

1. **`ChatView.swift` (`#if os(iOS)`, when `!embedded`)**:
   - Accept optional `var openTeamThread: ((String) -> Void)? = nil`.
   - Compute `owningThread: TeamThread?` from `TeamModel.shared.board.thread(forSession: store.sessionId)` (falling back to `summary?.threadId`).
   - **If `owningThread != nil`**:
     - Show a compact `.safeAreaBar(edge: .top, spacing: 0)` **Team Context Strip** (above/alongside `otherSessionsBanner`):
       - `person.3.fill` (`Theme.accent`) + `t.label` (`.footnote.weight(.semibold)`, `lineLimit(1)`) + compact `IOSTeamRelayChain(compact: true)` + `Spacer()` + **`Open in Team`** pill button (`Theme.accent`, `.footnote.weight(.semibold)`) calling `openTeamThread?(t.id)`.
   - **If `owningThread == nil` and `(model.teamSupported || TeamModel.shared.isSample)` and other team members exist**:
     - Add inside `ChatView.moreMenu` (`⋯`):
       - `Button { showEscalateSheet = true } label: { Label("Hand Over to Team…", systemImage: "arrow.triangle.swap") }`
     - Presents `IOSTeamHandoverSheet(mode: .escalate(sessionId: store.sessionId, fromAgent: store.agent, title: store.title ?? ..., initialTarget: nil))` and on completion calls `openTeamThread?(newThreadID)`.
2. **`SettingsView.swift` (`#if os(iOS)`)**:
   - Add a clean `"Team"` section (below `"Feedback"`, above `"Status"`):
     - `Toggle("Show Active Thread Chats", isOn: $showThreadSessions)` (uses `@AppStorage("showThreadSessionsInChats")`, default `false`) — footer: `"Active Team thread conversations live in the Team tab. Turn this on to also list them in Chats."`
     - `Toggle("Sample Team Board", isOn: Binding(get: { TeamModel.shared.forcesSample }, set: { TeamModel.shared.forcesSample = $0 }))` — footer: `"Try the Team tab with scripted sample agents without running real tasks."`

---

## 5. Localization & Copy (`ios/Leash/Localizable.xcstrings`)

Reuse existing macOS Team keys wherever identical (`"Team"`, `"Board"`, `"Schedules"`, `"Done"`, `"Needs You"`, `"Hand Over"`, `"Approve"`, `"Keep"`, `"Inspect"`, `"Reopen"`, `"Standing Instructions"`, `"Automatic Hand-Overs"`, `"Ask Every Time"`, `"No Schedules Yet"`, `"Nothing Done Yet Today"`, `"Open in Team"`, `"Continue in New Conversation"`, `"Mark as Done"`, `"Mark as Done Anyway"`, `"Return to %@"`, `"Writing handoff note (%@)…"`, etc.).

Add `zh-Hans` translations for all new iOS-specific keys:

| Key (en) | zh-Hans |
|---|---|
| `"Chats"` | `"对话"` |
| `"Active Threads"` | `"进行中的线程"` |
| `"No Active Threads"` | `"暂无进行中的线程"` |
| `"Start a thread to pass work between your agents."` | `"新建一个线程，让多个 agent 接力协作。"` |
| `"New Thread"` | `"新建线程"` |
| `"New Schedule"` | `"新建定时任务"` |
| `"Search threads"` | `"搜索线程"` |
| `"Hand Over to Team…"` | `"转交到 Team…"` |
| `"Assign"` | `"分配"` |
| `"Assign Thread"` | `"分配线程"` |
| `"Show Active Thread Chats"` | `"在对话列表中显示线程会话"` |
| `"Active Team thread conversations live in the Team tab. Turn this on to also list them in Chats."` | `"进行中的 Team 线程会话默认归类在 Team 标签页。开启后也会在对话列表中显示。"` |
| `"Try the Team tab with scripted sample agents without running real tasks."` | `"使用内置示例数据体验 Team 标签页，不会启动真实的 agent 任务。"` |
| `"Marked “%@” as done"` | `"已将“%@”标记为完成"` |
| `"Undo"` | `"撤销"` |
| `"Marked as done"` | `"已标记为完成"` |
| `"Use This Folder"` | `"使用此文件夹"` |
| `"Browse…"` | `"浏览…"` |
| `"Edit Role…"` | `"编辑职责…"` |
| `"Clear"` | `"清除"` |
| `"No Standalone Conversations"` | `"没有独立对话"` |
| `"Live"` | `"实时"` |
| `"Timeline"` | `"时间线"` |

---

## 6. File-by-File Implementation Plan

### Shared Core (`ios/Leash/Core/` + `ios/SharedDesign/` + `ios/Leash/Theme/`)
- `ios/SharedDesign/LeashPalette.swift` — add `agentClaude`, `agentCodex`, `agentAgy` light/dark `PaletteColor` tokens.
- `ios/Leash/Theme/Theme.swift` — add `Theme.agentTint(for:)`.
- `ios/Leash/Core/TeamModel.swift` — move from `ios/LeashMac/TeamModel.swift`; include `TeamThreadRoute` and `heldText(_:now:)`.
- `ios/Leash/Core/SampleTeam.swift` — move from `ios/LeashMac/SampleTeam.swift`.
- `ios/Leash/Core/TeamScheduleModels.swift` — extract `TeamSchedule`, `TeamRepeat`, `TeamScheduleEditor` from `ios/LeashMac/TeamSchedules.swift`.
- `ios/Leash/Core/TeamAlerts.swift` — move from `ios/LeashMac/TeamAlerts.swift`, add `app.alertsHere` check.
- `ios/Leash/Core/AppModel.swift` — call `TeamAlerts.shared.update()` on `ready` and `team` board updates; add `refreshTeamBoard()`.
- `ios/Leash/Core/AppModel+Remote.swift` — enable `case "thread":` on iOS as well as macOS.

### macOS Cleanup (Zero Visual/Behavioral Change)
- `ios/LeashMac/TeamSchedules.swift` — remove duplicated `TeamSchedule` / `TeamRepeat` / `TeamScheduleEditor` definitions (now in `ios/Leash/Core/TeamScheduleModels.swift`).
- `ios/LeashMac/TeamView.swift` — remove duplicated `TeamThreadRoute` and `heldText(_:now:)` definitions (now in `ios/Leash/Core/TeamModel.swift`).
- `ios/LeashMac/LeashMacApp.swift` — remove redundant `trackTeamAlerts()` if `AppModel` now drives `TeamAlerts.shared.update()` directly (avoid double-firing!).

### New iOS Team Views (`ios/Leash/Views/Team/`, all `#if os(iOS)`)
- `ios/Leash/Views/Team/IOSTeamHomeView.swift` — Team root view, segmented Board/Schedules/Done switcher, Agent Pulse Strip, Needs You stack, Active Threads `List` with swipe actions, Done list, Undo pill, toolbar & `⋯` menu.
- `ios/Leash/Views/Team/IOSTeamCards.swift` — `IOSTeamThreadCard`, `IOSTeamRelayChain`, `IOSTeamAutoDots`, `IOSTeamCardLiveLine`, `IOSTeamFlagBadge`, `IOSTeamPromptCard`, `IOSTeamApprovalCard`, `IOSTeamStoppedCard`, `IOSTeamUnassignedCard`.
- `ios/Leash/Views/Team/IOSTeamThreadView.swift` — Sticky baton strip, multi-agent timeline (iOS user bubbles, agent markdown entries, handoff bridges, round banners, live working card), embedded live `ChatView`, Liquid Glass bottom dock (approval/prompt/inline-handover trays + composer slab with photo/file attachments).
- `ios/Leash/Views/Team/IOSTeamSheets.swift` — `IOSTeamHandoverSheet`, `IOSTeamNewThreadSheet`, `IOSTeamRemoteFolderSheet`, `IOSTeamStandingSheet`, `IOSTeamRoleSheet`.
- `ios/Leash/Views/Team/IOSTeamSchedulesView.swift` — Mobile Schedules list & `IOSTeamScheduleSheet` (with `FolderBrowser` + recent folders).

### Existing iOS Views Updated
- `ios/Leash/Views/RootView.swift` — 2-tab iOS 26 `TabView` (`Chats` | `Team` with `.badge(needsYouCount)` and `.tabBarMinimizeBehavior(.onScrollDown)`) when `teamAvailable`, plus `leash://thread` routing and cross-tab `routeToThread`.
- `ios/Leash/Views/SessionListView.swift` — `inTabBar` toolbar adjustment (top-trailing compose + nav search instead of `.bottomBar` when inside `TabView`), optional hiding of active thread sessions (`showThreadSessionsInChats`).
- `ios/Leash/Views/ChatView.swift` — iOS Team context strip (`Open in Team`) when `!embedded && owningThread != nil`; `"Hand Over to Team…"` in `moreMenu` when standalone.
- `ios/Leash/Views/SettingsView.swift` — `"Team"` section (`Show Active Thread Chats`, `Sample Team Board`).
- `ios/Leash/Localizable.xcstrings` — `en` + `zh-Hans` entries for all new keys.

---

## 7. Verification & Acceptance Checklist (for `claude` before hand-back & `agy` during QA)

1. **Static `kubai-tasks` Audits**:
   - `rg "Color\(red:|UIColor\(hex: 0x" ios/Leash` → only `Theme.swift`.
   - `rg "cornerRadius: [0-9]" ios/Leash` → only `Theme.swift`.
   - `rg "withAnimation \{|\.smooth\(duration|\.snappy\(duration|easeInOut\(duration" ios/Leash` → only `Theme.swift`.
2. **Build Checks** (performed by `agy` on macOS with Xcode; Claude should ensure strict Swift 6 / `@MainActor` / `#if os(iOS)` / `#if os(macOS)` cleanliness):
   - `xcodebuild -project ios/Leash.xcodeproj -scheme Leash -destination 'generic/platform=iOS Simulator' build` succeeds with 0 errors.
   - `xcodebuild -project ios/Leash.xcodeproj -scheme LeashMac -destination 'platform=macOS' build` succeeds with 0 errors.
3. **Functional & UX QA (both Live Bridge and Sample Team Board)**:
   - Switching `Chats` ↔ `Team` preserves navigation stacks; `Team` tab shows live `Needs You` badge.
   - Agent Pulse Strip filters threads with 1 tap; long-press exposes New Thread / New Schedule / Edit Role / Standing Instructions.
   - Needs You cards: Permission Allow/Deny works in-place; Hand-Over Approve/Keep/Hand to Other works; Remote `needsFolder` opens `IOSTeamRemoteFolderSheet` with `FolderBrowser`.
   - Thread card: Swipe trailing marks idle thread Done with 4 s Undo pill (and shake-to-undo); busy thread asks confirmation. Swipe leading and `Hand Over` pill open `IOSTeamHandoverSheet`.
   - Thread detail: Tap any participant chip or `Live` toggles in-place embedded `ChatView` seamlessly; composer supports text, photos, files, inline Hand-Over Mode, inline composer error with 44 pt dismiss `×`, and keyboard avoidance.
   - Schedules: Toggle enable/disable inline, swipe Run Now / Delete, edit/create with `FolderBrowser`.
   - Standalone Chat ↔ Team linkage: `Open in Team` banner jumps to Team tab; `⋯ → Hand Over to Team…` promotes standalone chat and opens the new thread.
   - Light mode, Dark mode, Dynamic Type (XXL), Reduce Motion, VoiceOver, and `zh-Hans` localization all verified clean.
