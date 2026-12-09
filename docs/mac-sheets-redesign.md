# Leash macOS Sheets Redesign: Quota, New Conversation & Folder Browser

> **Handoff target**: Claude Code (branch `feat/mac-sheets-redesign`, branched from `main` @ `f2046cf`)
> **Return to**: `agy` for Xcode build (`LeashMac` + `Leash` iOS), visual verification, and code review.
> **Hard invariant**: **iOS, watchOS, and Live Activity must remain 100% visually and behaviorally unchanged.** Keep iOS views untouched (`#if os(macOS)` gate in shared files; dedicated macOS sheet views in `ios/LeashMac/`).

---

## 1. Problem Diagnosis & Design Goal

`TeamNewThreadSheet` (`ios/LeashMac/TeamNewThreadSheet.swift`, polished in `f3cb2a9`) established Leash's macOS modal sheet grammar: flat neutral surfaces, single accent, crisp typography, custom header/footer chrome, and Agent Pods.

Meanwhile, **`QuotaSheet` (`额度`)**, **`NewSessionView` (`新对话`)**, and **`FolderBrowser` (`浏览文件夹`)** on macOS are still rendering stretched iOS `NavigationStack` / `List` views:

1. **`QuotaSheet` (`ios/Leash/Views/QuotaViews.swift`)**:
   - Uses `SpaceBackground(stars: false)` lavender-grey gradient + radial glow inside an awkward iOS `NavigationStack` sheet header and inverted bottom toolbar (`完成` secondary + bright blue icon-only `↻`).
   - Clamped by `.sheetDetents([.medium, .large])` to `540 × 520` on macOS, while vertical single-column bucket stacking makes Antigravity's 2 pools (`Gemini`, `Claude & GPT`) consume 100% of the height — cutting off `Claude Code` and hiding `Codex` completely below the fold.
   - Inverted visual hierarchy: bright `#4B50E6` bars overpower muted `Theme.textSecondary` percentage numbers (`剩余 96%`).
2. **`NewSessionView` (`ios/Leash/Views/NewSessionView.swift`)**:
   - Wrapped in an iOS `NavigationStack` + grouped `List`, with an undersized top-left `.segmented` picker, heavy grey row slabs with double dividers, the same `AgentIcon` stamped redundantly on every folder row, and an orphaned naked `浏览 Bridge...` link floating below.
   - No live agent ready/offline status in the selector, no direct path input/paste, no keyboard selection (`↑`/`↓`/`Return` or `⌘1`/`⌘2`/`⌘3`), and single-click immediately creates a session with an awkward floating capsule spinner overlay.
3. **`FolderBrowser` (`ios/Leash/Views/NewSessionView.swift` & `TeamNewThreadSheet.swift:419`)**:
   - Both `NewSessionView` and `TeamNewThreadSheet` open an iOS `List`-based `FolderBrowser` with no clickable path breadcrumbs and no inline folder filter.

**Goal**: Unify all three macOS sheets with `TeamNewThreadSheet` and the **Crisp Mac** design system (`Theme.swift` + `docs/mac-ui-redesign.md`).

---

## 2. Shared macOS Sheet Grammar (Matching `TeamNewThreadSheet`)

Create `ios/LeashMac/MacSheetChrome.swift` for tiny shared macOS-only sheet building blocks used by the new sheets (keep `TeamNewThreadSheet` minimally touched except swapping its `folderPicker` to `MacFolderBrowserSheet`):

- **Surface**: Flat `Theme.bgBase` — **zero** `SpaceBackground` gradients, **zero** decorative neon aura glows, **zero** `NavigationStack` titlebars.
- **Standard Width**: **`564 pt`** for `MacQuotaSheet` and `MacNewSessionSheet` (exact sibling width of `TeamNewThreadSheet`); **`520 pt`** for the secondary `MacFolderBrowserSheet`.
- **Header (`MacSheetHeader`)**:
  - `padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 12)`
  - Left `VStack(alignment: .leading, spacing: 2)`:
    - Title: `.font(.title3.weight(.semibold))`, `Theme.textPrimary`, `.accessibilityAddTraits(.isHeader)`
    - Subtitle: `.font(.system(size: 12))`, `Theme.textSecondary`
  - Right: `26×26` circular close button (`xmark`, `.caption.weight(.semibold)`, `Theme.textSecondary`, `Theme.bgSunken` circle, `.buttonStyle(.pressable)`, `.help(Text("Close"))`).
- **Section Labels**: `Theme.MacFont.sidebarSection` (`12 pt` Semibold), `Theme.textSecondary`, `spacing: 8` above content.
- **Surfaces & Borders**:
  - Raised card / Agent Pod: `Theme.bgRaised`, `1 px` `Theme.hairline` stroke, `Theme.Radius.card` (`10 pt`) or `Theme.Radius.row` (`8 pt`).
  - Sunken inset surface (inputs, list wells, quota bucket cells): `Theme.bgSunken`, `1 px` `Theme.hairline` stroke (`Theme.accent.opacity(0.65)` when focused), `Theme.Radius.inset` (`8 pt`).
- **Single Accent Rule (HIG)**: Untinted chrome; `Theme.accent` ONLY for active selection, focus rings, healthy capacity bar fill, and primary action button. Semantic colors (`Theme.success`, `Theme.running`, `Theme.attention`, `Theme.danger`) ONLY for live state dots and threshold warnings.
- **Footer**:
  - Top separator: `Divider().overlay(Theme.hairline)`
  - Content: `HStack(spacing: 10)` with `padding(.horizontal, 20).padding(.vertical, 14)`
  - Left: `11.5 pt` (`Theme.MacFont.meta`) `Theme.textTertiary` keyboard hint or inline `ProgressView().controlSize(.small)` status.
  - Right: `.buttonStyle(.glass)` secondary action + `.buttonStyle(.glassProminent)` primary action, both `.controlSize(.large)`.
- **Typography**: Avoid `.footnote` / `.caption2` (`10 pt`) for readable data on macOS. Use explicit sizes (`11.5–14 pt`) and `.monospacedDigit()` on percentages and countdowns.

---

## 3. Sheet 1 — `MacQuotaSheet` (`ios/LeashMac/MacQuotaSheet.swift`)

### 3.1 Layout Blueprint

```
┌──────────────────────────────────────────────────────────────────────┐
│  Quota                                                           [×] │
│  Remaining capacity and reset windows across agents                  │
│──────────────────────────────────────────────────────────────────────│
│                                                                      │
│  ✦ Antigravity   [Google AI Ultra]                  Updated 16s ago  │
│  ┌────────────────────────────────────────────────────────────────┐  │
│  │  Gemini                                                        │  │
│  │  ┌────────────────────────────┐ ┌────────────────────────────┐ │  │
│  │  │ 5-hour                 96% │ │ Weekly                 74% │ │  │
│  │  │ █████████████████████████░ │ │ ███████████████████░░░░░░░ │ │  │
│  │  │ Resets 18:54 · 3h 23m      │ │ Resets Sun 12:16 · 92h 45m │ │  │
│  │  └────────────────────────────┘ └────────────────────────────┘ │  │
│  │  ────────────────────────────────────────────────────────────  │  │
│  │  Claude & GPT                                                  │  │
│  │  ┌────────────────────────────┐ ┌────────────────────────────┐ │  │
│  │  │ 5-hour                100% │ │ Weekly                100% │ │  │
│  │  │ ██████████████████████████ │ │ ██████████████████████████ │ │  │
│  │  │ Full capacity              │ │ Resets Tue 20:02 · 148h    │ │  │
│  │  └────────────────────────────┘ └────────────────────────────┘ │  │
│  └────────────────────────────────────────────────────────────────┘  │
│                                                                      │
│  ✳ Claude Code   [Max]                              Updated 18s ago  │
│  ┌────────────────────────────────────────────────────────────────┐  │
│  │  ┌────────────────────────────┐ ┌────────────────────────────┐ │  │
│  │  │ 5-hour                 82% │ │ Weekly                 61% │ │  │
│  │  │ █████████████████████░░░░░ │ │ ████████████████░░░░░░░░░░ │ │  │
│  │  │ Resets 20:10 · 4h 36m      │ │ Resets Fri 09:00 · 65h 20m │ │  │
│  │  └────────────────────────────┘ └────────────────────────────┘ │  │
│  └────────────────────────────────────────────────────────────────┘  │
│                                                                      │
│  ◎ Codex         [Pro]                              Updated 18s ago  │
│  ┌────────────────────────────────────────────────────────────────┐  │
│  │  ┌────────────────────────────┐ ┌────────────────────────────┐ │  │
│  │  │ 5-hour                 35% │ │ Weekly                 12% │ │  │
│  │  │ █████████░░░░░░░░░░░░░░░░░ │ │ ███░░░░░░░░░░░░░░░░░░░░░░░ │ │  │
│  │  │ Resets 17:30 · 1h 12m      │ │ Resets Mon 00:00 · 32h 10m │ │  │
│  │  └────────────────────────────┘ └────────────────────────────┘ │  │
│  └────────────────────────────────────────────────────────────────┘  │
│                                                                      │
│──────────────────────────────────────────────────────────────────────│
│  ⌘R to refresh                                 [ ↻ Refresh ] [ Done ]│
└──────────────────────────────────────────────────────────────────────┘
```

### 3.2 Structural & Visual Specs

1. **Sheet Sizing**:
   - `.frame(width: 564)` on outer `VStack(spacing: 0)`.
   - Body `ScrollView` with `.scrollBounceBehavior(.basedOnSize)` and `.frame(minHeight: 220, maxHeight: 540)` (so 1–3 agents size cleanly without excessive whitespace or clipping, and 4+ agents scroll smoothly).
   - Remove `.sheetDetents([.medium, .large])` on macOS at call sites (`ChatView.swift` & `SessionListView.swift` — gate `.sheetDetents` under `#if os(iOS)`).
2. **Per-Agent Block (`VStack(alignment: .leading, spacing: 8)`)**:
   - **Agent Header Row** (`HStack(spacing: 7)`):
     - `AgentIcon(agent: id, size: 15)`
     - Agent label (`model.agentLabel(id)`): `.system(size: 13, weight: .semibold)`, `Theme.textPrimary`
     - Optional `planTier` pill (when `q?.planTier` is non-empty): `.system(size: 11, weight: .medium)`, `Theme.textSecondary`, `.padding(.horizontal, 7).padding(.vertical, 2)`, `.background(Theme.bgSunken, in: .capsule)`, `.overlay { Capsule().strokeBorder(Theme.hairline) }`.
     - If `!model.isReady(id)` and `q == nil`: subtle `"Offline"` badge in `Theme.textTertiary`.
     - `Spacer(minLength: 8)`
     - If `let q = model.quotas[id]`: relative update timestamp (`Text("Updated \(q.fetchedAt.formatted(.relative(presentation: .named)))")`), `.system(size: 11.5)`, `Theme.textTertiary`.
     - Subtle per-agent refresh button (`22×22`, `arrow.clockwise` in `11 pt` or mini spinner while that agent is refreshing, `.macHover(cornerRadius: 5)`, `.help(Text("Refresh \(model.agentLabel(id))"))`).
   - **Unified Agent Card**:
     - Single `Theme.bgRaised` container (`RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)` + `1 px` `Theme.hairline` stroke), `.padding(12)`.
     - All `q.pools` live inside this ONE card, separated by `Divider().overlay(Theme.hairline)` (`spacing: 12`), eliminating fragmented card-soup when an agent has 2+ pools.
     - **Pool Label Visibility**:
       - Show pool title (`Text(verbatim: pool.label)`, `.system(size: 12.5, weight: .semibold)`, `Theme.textPrimary`) whenever `q.pools.count > 1 || pool.model != nil || !poolLabelMatchesAgent(pool.label, agentLabel: model.agentLabel(id))`.
       - When an agent has a single general pool whose label duplicates the agent name (e.g., `Codex` under `Codex`, or `Claude` under `Claude Code` where `label` is a prefix/case-insensitive match), omit the redundant title line so the card is even tighter and more glanceable.
3. **2-Column Bucket Grid (inside each pool)**:
   - Use `LazyVGrid` with:
     - `pool.buckets.count == 1`: `[GridItem(.flexible())]` (single full-width cell)
     - `pool.buckets.count >= 2`: `[GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]`
   - **Bucket Cell (`MacQuotaBucketCell`)**:
     - Surface: `Theme.bgSunken`, `RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous)`, `1 px` `Theme.hairline` stroke.
     - Padding: `.padding(.horizontal, 11).padding(.vertical, 9)`.
     - `VStack(alignment: .leading, spacing: 6)`:
       1. **Top Row** (`HStack(alignment: .firstTextBaseline)`):
          - Left: `Text(b.windowLabel)` (`5-hour` / `Weekly` / `5 小时` / `每周`), `.system(size: 12, weight: .medium)`, `Theme.textSecondary`.
          - `Spacer(minLength: 8)`
          - Right: Percentage (`"\(Int((f * 100).rounded()))%"` or `"—"`), `.system(size: 14, weight: .semibold).monospacedDigit()`.
            - Ink color: `f < 0.15 ? Theme.danger : (f < 0.40 ? Theme.attention : Theme.textPrimary)` (and `Theme.textTertiary` when `nil`). **Note**: healthy numbers use crisp `Theme.textPrimary`, NOT muted grey!
       2. **Progress Track (`MacQuotaBar`)**:
          - `height: 5`, `Capsule` track in `Theme.textTertiary.opacity(0.18)`.
          - Fill width: `fraction <= 0 ? 0 : max(5, geo.size.width * min(1, fraction))` (so `0%` renders truly empty!).
          - Fill tint: `f < 0.15 ? Theme.danger : (f < 0.40 ? Theme.attention : Theme.accent)`.
          - Animated smoothly on refresh: `.animation(Motion.layout, value: b.fraction)`.
       3. **Reset Line** (`Text(...)`, `.system(size: 11.5).monospacedDigit()`, `Theme.textTertiary`, `.lineLimit(1)`, `.minimumScaleFactor(0.9)`):
          - If `let r = b.reset`:
            - `s <= 0`: `String(localized: "Resetting now")`
            - Else: compact format `String(localized: "Resets \(day) · \(left)")` (e.g., `"Resets 18:54 · 3h 23m"` / `"18:54 重置 · 3小时23分"`). Fits cleanly in half-width `~224 pt` cells with zero wrapping!
          - Else if `(b.fraction ?? 0) >= 0.995`:
            - `String(localized: "Full capacity")` / `"满额可用"` (keeps left & right cells identical height!).
          - Else:
            - `Text(verbatim: " ")` placeholder (maintains uniform cell height across the 2-column row).
4. **Loading, Error & Empty States**:
   - **Loading (no cached quota yet, no error)**: Single compact row inside the raised card (`ProgressView().controlSize(.small)` + `"Reading quota…"` in `12.5 pt` `Theme.textSecondary`).
   - **Error with cached quota**: Keep displaying cached pools, plus an inline amber warning strip at the bottom of the card (`exclamationmark.triangle`, `11.5 pt`, `Theme.attention` on `Theme.attention.opacity(0.09)` + `Theme.attention.opacity(0.35)` border, `Theme.Radius.inset`).
   - **Error with no cached quota**: Inside the raised card, `HStack` with `exclamationmark.triangle` (`Theme.attention`) + error message (`12 pt`, `Theme.textSecondary`, `lineLimit(2)`) + trailing `"Retry"` button (`.buttonStyle(.pressable)`, `12 pt` Medium, `Theme.accent`).
   - **On Appear**: Run `.task { await model.refreshQuotaIfStale(olderThan: 120) }` so opening the sheet never stalls on stale/empty state.
5. **Footer & Keyboard Shortcuts**:
   - Left: When `refreshing`: `HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Refreshing…") }`; otherwise `Text("⌘R to refresh")` in `Theme.MacFont.meta` (`11.5 pt`), `Theme.textTertiary`.
   - Right:
     - `Refresh` button (`Label("Refresh", systemImage: "arrow.clockwise")`, `.buttonStyle(.glass)`, `.controlSize(.large)`, `.keyboardShortcut("r", modifiers: .command)`, `.disabled(refreshing)`).
     - `Done` button (`Button("Done") { dismiss() }`, `.buttonStyle(.glassProminent)`, `.controlSize(.large)`, `.keyboardShortcut(.defaultAction)`), plus hidden/header `.keyboardShortcut(.cancelAction)` so `Esc` always dismisses.

---

## 4. Sheet 2 — `MacNewSessionSheet` (`ios/LeashMac/MacNewSessionSheet.swift`)

### 4.1 Layout Blueprint

```
┌──────────────────────────────────────────────────────────────────────┐
│  New Conversation                                                [×] │
│  Pick an agent and a working folder to start a standalone session    │
│                                                                      │
│  Agent                                                               │
│  ┌──────────────────┐ ┌──────────────────┐ ┌──────────────────┐     │
│  │ (✦) Antigravity ✓│ │ (✳) Claude Code  │ │ (◎) Codex        │     │
│  │     ● Ready      │ │     ● Ready      │ │     ● Ready      │     │
│  └──────────────────┘ └──────────────────┘ └──────────────────┘     │
│  (If offline: amber warning banner matching TeamNewThreadSheet)      │
│                                                                      │
│  Folder                                           [ Browse Host… ]   │
│  ┌───────────────────────────────────────────────────────────────┐   │
│  │  📁  ~/workspace/RE_Roguelike                             [×] │   │
│  └───────────────────────────────────────────────────────────────┘   │
│                                                                      │
│  Recent Folders                                                      │
│  ┌───────────────────────────────────────────────────────────────┐   │
│  │  ✓  📁 RE_Roguelike                                           │   │
│  │        ~/workspace/RE_Roguelike                               │   │
│  │     📁 Leash                                                  │   │
│  │        ~/workspace/Leash                                      │   │
│  │     📁 jerryzhou                                              │   │
│  │        ~                                                      │   │
│  │     📁 Nocturne                                               │   │
│  │        ~/workspace/Nocturne                                   │   │
│  │     📁 OxygenMaster                                           │   │
│  │        ~/IdeaProjects/OxygenMaster                            │   │
│  │     📁 Luker                                                  │   │
│  │        ~/Desktop/Luker                                        │   │
│  └───────────────────────────────────────────────────────────────┘   │
│  (If error: danger error banner matching TeamNewThreadSheet)         │
│──────────────────────────────────────────────────────────────────────│
│  Double-click a folder or press Return          [ Cancel ] [ Start ] │
└──────────────────────────────────────────────────────────────────────┘
```

### 4.2 Structural & Visual Specs

1. **Sheet Sizing & Wiring**:
   - `.frame(width: 564)` + `.fixedSize(horizontal: false, vertical: true)` (exact same sizing strategy as `TeamNewThreadSheet`!).
   - Present `MacNewSessionSheet` directly in `ios/LeashMac/MacRootView.swift` (replacing `NewSessionView { ... }.sheetDetents([.medium, .large])`).
   - Keep `ios/Leash/Views/NewSessionView.swift` **100% untouched** for iOS!
2. **Agent Pods (`MacNewSessionAgentPod`)**:
   - Persisted selection via `@AppStorage("lastNewAgent") private var agent = "agy"` (preserving existing preference!).
   - Shown whenever `agentList.count > 1` (or if single agent is offline).
   - Exact visual parity with `TeamNewThreadAgentPod`:
     - `32×32` circular `Theme.bgSunken` badge with `1 px` stroke (`selected ? Theme.accent.opacity(0.55) : Theme.hairline`) + `AgentIcon(agent: id, size: 17)`.
     - Agent name (`a.label`): `.callout.weight(.semibold)` (`13 pt` Semibold), `Theme.textPrimary`, `.lineLimit(1)`.
     - Optional `server.rack` glyph if `TeamModel.shared.board.members.first(where: { $0.id == a.id })?.isRemote == true`.
     - Live status line (`.system(size: 11.5)`): `5.5 pt` status dot + label:
       - `model.isReady(a.id)`: `Theme.success` + `"Ready"` (`就绪`)
       - `a.state == "starting"` / `"connecting"`: `Theme.running` + `"Starting"` (`启动中`)
       - Else: `Theme.textTertiary` + `"Offline"` (`离线`)
     - Selection styling: `Theme.bgRaised` + `Theme.accent.opacity(0.08)` overlay, `1.5 px` `Theme.accent.opacity(0.75)` border, top-trailing `checkmark.circle.fill` (`11 pt`, `Theme.accent`).
     - Unselected: `Theme.bgRaised.opacity(hovered ? 0.9 : 0.6)`, `1 px` `Theme.hairline` border.
     - Layout: `HStack(spacing: 10)` when `count <= 3`, `LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 10)], spacing: 10)` when `count > 3`.
   - **Offline Banner**: When `!model.isReady(agent)`, show the identical amber banner from `TeamNewThreadSheet` (`Label("\(model.agentLabel(agent)) is not running", systemImage: "bolt.horizontal.circle")`, `Theme.attention` on `Theme.attention.opacity(0.09)` + `0.35` border).
3. **Working Folder Input Bar**:
   - Section header row: `"Folder"` (`Theme.MacFont.sidebarSection`, `Theme.textSecondary`) on the left, trailing compact `"Browse…"` button (`folder.badge.plus` + `"Browse…"` or `agent == "agy" ? "Browse Bridge…" : "Browse \(agentLabel)…"`, `12 pt` Medium, `Theme.accent`, `.macHover(cornerRadius: 6)`, disabled when `!model.isConnected || !model.isReady(agent)`).
   - Input row (`height: 34`, sunken `Theme.bgSunken`, `Theme.Radius.inset`, `1 px` stroke `folderFocused ? Theme.accent.opacity(0.65) : Theme.hairline`):
     - Leading `folder` SF Symbol (`13 pt`, `Theme.textSecondary`, `frame(width: 16)`).
     - `TextField("Folder", text: $folderPath, prompt: ...)` (`.labelsHidden()`, `.textFieldStyle(.plain)`, `.font(.system(size: 13))`, `.focused($folderFocused)`, `.onSubmit(startCurrent)`).
     - Trailing clear (`xmark.circle.fill`) button when `!folderPath.isEmpty` and focused/hovered.
   - **Path Resolution**:
     - Display shortened path (`model.shortPath(cwd, agent: agent)`) when a recent/browsed folder is picked, OR keep raw path while tracking `selectedFolder`? **Cleanest approach**: store `folderPath` as the display/editable string (e.g. `~/workspace/Leash` or full path), and on submit expand leading `~` using `model.home(for: agent)` (`"~"` → `home`, `"~/..."` → `home + rest`), trimming whitespace! That way the input field is human-readable (`~/workspace/Leash`) AND works identically for both local and remote hosts.
4. **Recent Folders List**:
   - Section label: `"Recent folders"` (`Theme.MacFont.sidebarSection`, `Theme.textSecondary`), with subtle count badge or filter hint if desired.
   - Container: Sunken `Theme.bgSunken`, `Theme.Radius.inset`, `1 px` `Theme.hairline` stroke, fixed bounded height (`.frame(height: 236)` when populated — comfortably shows ~5.5–6 rows with zero sheet jump when switching agents; or `.frame(height: 150)` when empty!). Keeping a consistent `228 pt` height across agents ensures switching between Antigravity, Claude Code, and Codex NEVER makes the sheet jump vertically!
   - **Empty State** (agent has no recent folders yet):
     - Centered icon (`folder.badge.questionmark` or `folder`, `.title2`, `Theme.textTertiary`), `"No recent folders"` (`13 pt` Medium, `Theme.textSecondary`), `"Type a path above or browse folders on \(agentLabel)."` (`12 pt`, `Theme.textTertiary`), plus a subtle `"Browse Folders…"` button.
   - **Folder Row (`MacRecentFolderRow`)**:
     - **Do NOT repeat `AgentIcon`** on each row (agent is already chosen in the pods above!).
     - `HStack(spacing: 9)`:
       - Leading indicator: `Image(systemName: selected ? "checkmark.circle.fill" : "folder")` (`13 pt`, `selected ? Theme.accent : Theme.textSecondary`, `frame(width: 16)`).
       - `VStack(alignment: .leading, spacing: 1.5)`:
         - Folder basename (`(cwd as NSString).lastPathComponent`): `.system(size: 13, weight: selected ? .semibold : .medium)`, `Theme.textPrimary`, `.lineLimit(1)`.
         - Short path (`model.shortPath(cwd, agent: agent)`): `.system(size: 11.5)`, `Theme.textTertiary`, `.lineLimit(1)`, `.truncationMode(.head)`.
       - `Spacer(minLength: 8)`
       - Trailing subtle hover affordance (or spinner if `creating == cwd`): when hovered and not busy, subtle `return` / `arrow.right` glyph in `11 pt` `Theme.textTertiary` hinting double-click / Return.
     - Padding: `.padding(.horizontal, 9).padding(.vertical, 6)`.
     - Background: `selected ? Theme.accent.opacity(0.12) : (hovered ? Theme.bgRaised.opacity(0.65) : .clear)` in `RoundedRectangle(cornerRadius: 7, style: .continuous)`.
     - Interaction:
       - **Single click**: selects this folder (updates `folderPath` to `model.shortPath(cwd, agent: agent)` and `selectedFolder = cwd`).
       - **Double click** (`simultaneousGesture(TapGesture(count: 2))`): selects and immediately starts the conversation!
5. **Keyboard Power-User Flow**:
   - On appear: ensure `agent` is in `agentIds`; auto-select the first recent folder for `agent` (or `model.home(for: agent)` if none) so **`⌘N` → `Return`** starts a conversation immediately!
   - On switching `agent`: update `recent`, auto-select the new agent's first recent folder (or its `home`), clear `error`.
   - `↑` / `↓` arrow keys (`.onKeyPress(.upArrow)` / `.onKeyPress(.downArrow)` when not editing text cursor or across the recent list): move selection cleanly through `recent` folders and sync `folderPath`.
   - `⌘1`…`⌘9` (up to `agentList.count`): switch active agent pod cleanly!
   - `Return` (`.keyboardShortcut(.defaultAction)`): starts conversation in `resolvedPath`.
   - `Esc` (`.keyboardShortcut(.cancelAction)`): cancels and dismisses.
6. **Busy & Error States**:
   - No floating center glass capsule overlay!
   - While `creating != nil`: show `ProgressView().controlSize(.small)` + `"Starting…"` (`11.5 pt`, `Theme.textSecondary`) on the left side of the footer, disable pods/inputs/Start button.
   - Error banner: identical to `TeamNewThreadSheet.errorRow` (`exclamationmark.triangle.fill`, `12 pt`, `Theme.danger`, `Theme.danger.opacity(0.09)` fill, `Theme.Radius.inset`).
7. **Footer**:
   - Left: Busy spinner + `"Starting…"` when creating, otherwise `"Double-click a folder or press Return"` (`11.5 pt`, `Theme.textTertiary`).
   - Right:
     - `Cancel` (`.buttonStyle(.glass)`, `.controlSize(.large)`, `.keyboardShortcut(.cancelAction)`).
     - `Start Conversation` (`.buttonStyle(.glassProminent)`, `.controlSize(.large)`, `.keyboardShortcut(.defaultAction)`, `.disabled(!canStart)` where `canStart = !resolvedPath.isEmpty && model.isReady(agent) && creating == nil`).

---

## 5. Sheet 3 — `MacFolderBrowserSheet` (`ios/LeashMac/MacFolderBrowserSheet.swift`)

Shared by **both** `MacNewSessionSheet` and `TeamNewThreadSheet` (replacing the old iOS `NavigationStack { FolderBrowser(...) }` sheet in `TeamNewThreadSheet.swift:419-437`).

### 5.1 Layout Blueprint

```
┌──────────────────────────────────────────────────────────────────┐
│  Choose Folder                                               [×] │
│  ✦ Antigravity · ~/workspace/RE_Roguelike               [ git ]  │
│                                                                  │
│  [ ↑ ]  ~  ›  workspace  ›  RE_Roguelike                         │
│                                                                  │
│  ┌────────────────────────────────────────────────────────────┐  │
│  │  🔍  Filter folders…                                       │  │
│  └────────────────────────────────────────────────────────────┘  │
│                                                                  │
│  ┌────────────────────────────────────────────────────────────┐  │
│  │  📁  Assets                                             ›  │  │
│  │  📁  Docs                                               ›  │  │
│  │  📁  Scripts                                            ›  │  │
│  │  📁  Tests                                              ›  │  │
│  │  ────────────────────────────────────────────────────────  │  │
│  │  14 files in this folder                                   │  │
│  └────────────────────────────────────────────────────────────┘  │
│──────────────────────────────────────────────────────────────────│
│  ~/workspace/RE_Roguelike          [ Cancel ] [ Use This Folder ]│
└──────────────────────────────────────────────────────────────────┘
```

### 5.2 Key Specs
- **Parameters**:
  - `initialPath: String? = nil`
  - `agent: String`
  - `actionTitle: LocalizedStringKey = "Use This Folder"`
  - `onPick: (String) -> Void`
- **Sizing**: `.frame(width: 520, height: 500)`, flat `Theme.bgBase` background, same `MacSheetHeader` + `Divider().overlay(Theme.hairline)` + footer chrome.
- **Navigation without `NavigationStack` flicker**:
  - Maintain `@State private var currentPath: String?` and reload via `.task(id: currentPath) { ... }` calling `model.browse(currentPath, agent: agent)` (resetting `filter = ""` on navigation).
  - **Breadcrumb Bar**:
    - Leading up-level button (`arrow.up`, `26×26` rounded-rect `Theme.bgSunken`, disabled when `result?.parent == nil`, `.help(Text("Parent Folder"))`).
    - Horizontally scrollable clickable path segments built from `result.path` (with leading home prefix collapsed to `~` when matching `model.home(for: agent)` — clicking any segment navigates directly to that full path!).
    - Trailing `git` pill (`arrow.triangle.branch` + `"git"`, `11 pt` Medium, `Theme.success` on `Theme.success.opacity(0.11)` capsule) when `result?.isGit == true`.
- **Inline Filter Field**:
  - `32 pt` sunken input (`Theme.bgSunken`, `Theme.Radius.inset`, `1 px` `Theme.hairline` / `Theme.accent.opacity(0.65)` when focused) with `magnifyingglass` icon and clear button, filtering `result.dirs` case-insensitively.
- **Folder List Well**:
  - Sunken `Theme.bgSunken` container (`Theme.Radius.inset`, `1 px` `Theme.hairline`), fills remaining vertical space (`frame(maxHeight: .infinity)`).
  - Subfolder rows (`padding(.horizontal, 10).padding(.vertical, 7)`, `.macHover(cornerRadius: 7)`):
    - `folder.fill` (`13 pt`, `Theme.accent.opacity(0.85)`) + folder name (`13 pt`, `Theme.textPrimary`, `.lineLimit(1)`) + `Spacer()` + `chevron.right` (`11 pt`, `Theme.textTertiary`).
    - Clicking navigates into `(r.path as NSString).appendingPathComponent(dir)`.
  - Empty / No-matches states cleanly centered inside the well.
  - Below subfolders (when `!r.files.isEmpty` and `filter.isEmpty`): subtle `Divider().overlay(Theme.hairline)` + collapsed summary line (`"\(r.files.count) files"`, `11.5 pt`, `Theme.textTertiary`, optional disclosure or quiet read-only list of up to 20 files in `12 pt` `Theme.textTertiary`).
- **Footer**:
  - Left: Current shortened path (`11.5 pt`, `Theme.textTertiary`, `.truncationMode(.head)`).
  - Right: `Cancel` (`.glass`, `Esc`) + `actionTitle` (`.glassProminent`, `Return`, disabled until `result != nil`).

---

## 6. Localization (`ios/Leash/Localizable.xcstrings`)

Add `zh-Hans` translations for all new user-facing strings (and reuse existing keys like `"Quota"`, `"New Conversation"`, `"Recent folders"`, `"Refresh"`, `"Done"`, `"Cancel"`, `"Reading quota…"`, `"Resetting now"`, `"Use This Folder"`, `"Updated %@"`):

| English Key | `zh-Hans` |
|---|---|
| `Remaining capacity and reset windows across agents` | `各 Agent 的剩余配额与重置时间` |
| `Pick an agent and a working folder to start a standalone session` | `选择 Agent 和工作目录以开始独立会话` |
| `Resets %@ · %@` | `%1$@ 重置 · %2$@` |
| `Full capacity` | `满额可用` |
| `Refreshing…` | `正在刷新…` |
| `⌘R to refresh` | `⌘R 刷新额度` |
| `Refresh %@` | `刷新 %@` |
| `Retry` | `重试` |
| `Ready` | `就绪` |
| `Starting` | `启动中` |
| `Browse…` | `浏览…` |
| `Browse Folders…` | `浏览文件夹…` |
| `Folder` | `文件夹` |
| `No recent folders` | `暂无最近使用的文件夹` |
| `Type a path above or browse folders on %@.` | `可在上方输入路径，或浏览 %@ 上的文件夹。` |
| `Double-click a folder or press Return` | `双击文件夹或按 Return 立即开始` |
| `Start Conversation` | `开始对话` |
| `Choose Folder` | `选择文件夹` |
| `Parent Folder` | `上级文件夹` |
| `Filter folders…` | `筛选文件夹…` |
| `No matching folders` | `没有匹配的文件夹` |
| `%lld files` | `%lld 个文件` |
| `Close` | `关闭` |

---

## 7. Files to Create / Modify

| File | Action | Summary |
|---|---|---|
| `ios/LeashMac/MacSheetChrome.swift` | **Create** | Reusable macOS sheet header (`MacSheetHeader`), circular close button, and sunken well/field helper matching `TeamNewThreadSheet`. |
| `ios/LeashMac/MacQuotaSheet.swift` | **Create** | Redesigned macOS Quota sheet (`564 pt` wide, flat `Theme.bgBase`, unified per-agent cards with 2-column bucket grid, crisp tabular percentages, per-agent & global `⌘R` refresh, stale/error/retry handling). |
| `ios/LeashMac/MacNewSessionSheet.swift` | **Create** | Redesigned macOS New Conversation sheet (`564 pt` wide, Agent Pods with live Ready/Offline status, path input with `~` expansion + `Browse…`, sunken Recent Folders list with single-click select, double-click start, `↑`/`↓`/`Return`/`⌘1–9` keyboard support). |
| `ios/LeashMac/MacFolderBrowserSheet.swift` | **Create** | Desktop-native macOS Folder Browser (`520 × 500`, clickable path breadcrumbs, git badge, inline filter, folder list, explicit footer). |
| `ios/Leash/Views/QuotaViews.swift` | **Modify** | Route `QuotaSheet.body` to `MacQuotaSheet()` under `#if os(macOS)`; keep `#else` iOS implementation 100% untouched. |
| `ios/Leash/Views/ChatView.swift` | **Modify** | Gate `.sheetDetents([.medium, .large])` on `QuotaSheet` under `#if os(iOS)` so macOS does not clip `MacQuotaSheet` to `540 × 520`. |
| `ios/Leash/Views/SessionListView.swift` | **Modify** | Gate `.sheetDetents([.medium, .large])` on `QuotaSheet` under `#if os(iOS)`. |
| `ios/LeashMac/MacRootView.swift` | **Modify** | Present `MacNewSessionSheet` instead of `NewSessionView` + `.sheetDetents(...)`. |
| `ios/LeashMac/TeamNewThreadSheet.swift` | **Modify** | Replace `folderPicker` (`NavigationStack { FolderBrowser(...) }`) with `MacFolderBrowserSheet(initialPath: ..., agent: agent, actionTitle: "Use This Folder")`. |
| `ios/Leash/Localizable.xcstrings` | **Modify** | Add `zh-Hans` entries for all new sheet strings. |

*(Note: `Leash.xcodeproj` uses `PBXFileSystemSynchronizedRootGroup`, so new `.swift` files placed in `ios/LeashMac/` are automatically picked up by the `LeashMac` target without editing `project.pbxproj`.)*

---

## 8. Acceptance Checklist (for `agy` Verification)

- [ ] Both `LeashMac` (macOS) and `Leash` (iOS) targets build cleanly with zero new warnings; iOS `QuotaSheet`, `NewSessionView`, and `FolderBrowser` are 100% unchanged.
- [ ] **Visual Unity**: `MacQuotaSheet`, `MacNewSessionSheet`, `MacFolderBrowserSheet`, and `TeamNewThreadSheet` share identical flat `Theme.bgBase` surface, header/close-button rhythm, `Theme.bgRaised`/`Theme.bgSunken` hierarchy, `Theme.hairline` borders, single accent, and `.glass`/`.glassProminent` footer buttons (verified in both Light and Dark Mode).
- [ ] **`MacQuotaSheet`**:
  - Displays Antigravity (`Gemini` + `Claude & GPT`), Claude Code, and Codex compactly with 2-column bucket cells so multiple agents are glanceable at once.
  - Percentages use crisp tabular `Theme.textPrimary` (turning `Theme.attention` < 40%, `Theme.danger` < 15%); `0%` bar renders empty; reset countdown fits on 1 line without clipping; cells align evenly even when a bucket has no reset time.
  - `⌘R` and Refresh button refresh all agents; per-agent refresh works; cached quota stays visible with inline warning if a refresh errors; Retry works when no cached quota exists.
- [ ] **`MacNewSessionSheet`**:
  - Agent Pods show live Ready/Offline state and match `TeamNewThreadAgentPod`; switching agent updates recent folders and default path without sheet height jumping.
  - `⌘N` → `Return` launches immediately in the default folder; `↑`/`↓` navigates recent folders; `⌘1`/`⌘2`/`⌘3` switches agents; double-clicking any folder starts immediately; typing/pasting `~/...` or full path works; Browse opens `MacFolderBrowserSheet`.
  - Offline agent displays amber banner and disables Start/Browse; busy state renders cleanly in the footer.
- [ ] **`MacFolderBrowserSheet`**:
  - Works in both `MacNewSessionSheet` and `TeamNewThreadSheet` with clickable breadcrumbs, parent navigation, git badge, live filter, and clean selection callback.
- [ ] All new strings have accurate `zh-Hans` localizations in `Localizable.xcstrings`.
