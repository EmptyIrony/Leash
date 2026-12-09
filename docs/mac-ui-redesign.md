# Leash macOS UI Redesign Specification ("Crisp Mac")

> **Handoff target**: Claude Code (`~/workspace/Leash`)
> **Scope**: macOS target (`LeashMac` + `#if os(macOS)` branches in shared `ios/Leash` views and `Theme.swift`).
> **Hard invariant**: **iOS, watchOS, and Live Activity must remain visually and behaviorally unchanged.** All changes in shared files must be routed through `#if os(macOS)` or macOS-specific tokens in `Theme.swift`.

---

## 1. Problem Diagnosis & Design Goals

### What is wrong with the current macOS UI
1. **Text is too small and looks blurry/washed out (especially Chinese + Light Mode)**:
   - Shared views rely on SwiftUI semantic font styles that map 3–4 pt smaller on macOS than on iOS: `.subheadline` = `11 pt` (section headers, activity rows, changes bar), `.footnote` / `.caption` / `.caption2` = `10 pt` (timestamps, composer chips, token stats, `Theme.mono`). At 10–11 pt, PingFang SC strokes lose crispness.
   - `Theme.readingSize` is `14 pt` on macOS, inline code is `11.5 pt`, and the composer `TextField` uses `.body` (`13 pt` — smaller than the transcript).
   - `SpaceBackground` paints a lavender-grey gradient (`#F4F5FA → #E9ECF8`) plus a top-trailing accent radial glow behind the light-mode transcript. Combined with low-contrast `textTertiary` (`#8F95A6`, **~2.7:1** contrast ratio) and translucent Liquid Glass chips, text lacks crisp edge contrast.
2. **Feels like an iOS layout stretched onto macOS**:
   - Right-aligned iMessage-style bubbles with speech tails (`Theme.Radius.bubble = 20`, `bubbleTail = 6`) cause horizontal eye ping-pong between left-aligned AI replies and right-aligned user prompts.
   - The bottom composer is an oversized mobile pill (`cornerRadius: 26`, `minHeight: 48`) with a separate horizontally-scrolling strip of 4 floating Liquid Glass chips underneath (~108 pt total bottom chrome).
   - Mobile `44 pt` row heights (`ChangesRow`, `FileChip`) coexist awkwardly with `10 pt` desktop text.
3. **Poor ergonomics at the user's preferred `7:8` tall half-screen window proportion (~820–960 pt wide × 950–1100 pt tall)**:
   - Sidebar minimum width is `260 pt` (`ideal: 320`), consuming >30% of an 860 pt window.
   - Every `SessionRow` reserves a fixed `16 pt` left gutter (`9 pt` dot + `7 pt` spacing) even when read, truncating conversation titles.
   - Folders group by `agent + "|" + cwd`, duplicating the same project folder (e.g., `Leash` appears separately for Claude Code and Antigravity).
   - Bright saturated violet (`#4B50E6`) full-width sidebar selection pills pull visual attention away from the active conversation.
   - Scrolled transcript text clips abruptly under the transparent titlebar with no subtle boundary.

### Core Design Decisions (Approved by User)
1. **Left-Aligned Desktop Document Flow**: User prompts and AI answers share a single vertical left reading axis. User prompts render as crisp, left-aligned full-width tinted cards that double as clean turn dividers.
2. **Crisp macOS Native Canvas**: Light mode detail canvas switches to pure `#FFFFFF` (no decorative gradient or radial aura); dark mode uses a clean deep neutral `#13151B`. Composer and docked trays use crisp solid elevated cards with `1 px` hairline borders and subtle desktop shadows instead of multi-layer `.glassEffect` capsules.
3. **Compact Sidebar with Merged Project Folders**: Narrower sidebar (`min: 210, ideal: 236, max: 320`), zero wasted left gutter for read rows, same project directory merged across agents (with per-row `AgentIcon`), and calm macOS-native selection styling.
4. **Native Text Zoom (`⌘+` / `⌘-` / `⌘0`)**: Built-in reading scale adjustment so every display DPI and viewing distance stays sharp.

---

## 2. Design Tokens (`ios/Leash/Theme/Theme.swift`)

Keep `ios/SharedDesign/LeashPalette.swift` untouched for iOS/watchOS/Live Activity compatibility, OR add macOS-only surface/ink tokens inside `#if os(macOS)` in `Theme.swift`. Putting macOS crisp tokens in `Theme.swift` (`#if os(macOS)`) guarantees zero unintended drift on iOS/watchOS.

### 2.1 Crisp Color & Surface Tokens (macOS)

| Token | Light Mode (macOS) | Dark Mode (macOS) | Light Contrast vs Canvas | Usage |
|---|---|---|---|---|
| `Theme.macCanvas` | `#FFFFFF` | `#13151B` | — | Chat detail background (replaces `SpaceBackground` in `ChatView` on macOS) |
| `Theme.macSidebarBg` | System sidebar vibrancy (fallback `#F5F6F8`) | System sidebar vibrancy (fallback `#171920`) | — | Sidebar background |
| `Theme.macPromptBg` | `#F4F5F8` | `#1C1F29` | — | Left-aligned user prompt card fill |
| `Theme.macPromptBorder` | `#E6E8F0` | `#FFFFFF` @ 8% | — | `1 px` border around user prompt card |
| `Theme.macCardBg` | `#FFFFFF` | `#1A1D26` | — | Composer card, docked trays, tables |
| `Theme.macCardBorder` | `#D5D9E4` | `#FFFFFF` @ 12% | — | `1 px` border around composer / trays |
| `Theme.macSunkenBg` | `#F7F8FA` | `#161820` | — | Code blocks, diffs, shell output, `ChangesRow` |
| `Theme.macSunkenBorder` | `#E4E6EE` | `#FFFFFF` @ 8% | — | `1 px` border for sunken blocks |
| `Theme.macHoverBg` | `#0F172A` @ 5% | `#FFFFFF` @ 7% | — | Hover fill for sidebar rows, inline buttons, composer controls |
| `Theme.macSelectedBg` | `#4B50E6` @ 11% | `#8088FF` @ 16% | — | Calm sidebar selected row fill (replaces blinding solid `#4B50E6`) |
| `Theme.macHairline` | `#E6E8EF` | `#FFFFFF` @ 9% | — | Titlebar separator, composer divider, table rules |
| `Theme.textPrimary` (macOS) | `#111318` | `#F2F4F8` | **18.6:1** | Primary prose, headings, titles |
| `Theme.textSecondary` (macOS) | `#4B5263` | `#A4AABF` | **7.8:1** (AAA) | Activity headers, subtitles, composer controls |
| `Theme.textTertiary` (macOS) | `#6E7485` | `#7B8299` | **4.7:1** (AA) | Stats line, timestamps, folder counts, collapsed summaries |
| `Theme.codeInk` (macOS) | `#3730A3` | `#B9BDFF` | **9.8:1** | Inline code text |
| `Theme.codeBg` (macOS) | `#F0F1F7` | `#FFFFFF` @ 9% | — | Inline code pill background |

> **Important**: On macOS Light Mode, `ChatView` must **not** render `SpaceBackground` with gradients/radial glow behind the transcript. Use `Theme.macCanvas` directly. (`TeamView` can keep a subtle neutral canvas or its own clean workspace surface.)

### 2.2 Explicit macOS Typography Scale & `⌘+`/`⌘-`/`⌘0` Zoom

Do **not** use `.footnote`, `.subheadline`, `.caption`, or `.caption2` for primary content/controls on macOS. Define a centralized typography namespace in `Theme.swift` (with an observable or `@AppStorage("macTextZoom")` offset, range `-1...3`, default `0`, step `1 pt`):

```swift
#if os(macOS)
@Observable
@MainActor
final class MacTextScale {
    static let shared = MacTextScale()
    /// Integer point delta: -1 (compact), 0 (default), +1, +2, +3
    var step: Int {
        didSet {
            let clamped = min(3, max(-1, step))
            if clamped != step { step = clamped; return }
            UserDefaults.standard.set(clamped, forKey: "macTextZoomStep")
        }
    }
    var delta: CGFloat { CGFloat(step) }

    private init() {
        let saved = UserDefaults.standard.integer(forKey: "macTextZoomStep")
        self.step = min(3, max(-1, saved))
    }

    func zoomIn() { step = min(3, step + 1) }
    func zoomOut() { step = max(-1, step - 1) }
    func reset() { step = 0 }
}
#endif
```

Expose `Theme.MacFont` helpers (taking `delta: CGFloat = 0` or reading `MacTextScale.shared.delta` in views):

| Role | Base Size (step 0) | Weight / Design | Zooms with `⌘±`? | Line Spacing | Replaces |
|---|---|---|---|---|---|
| `reading` (AI + User prose) | **15.0 pt** | Regular | Yes (`+delta`) | `5.5 pt` | `Theme.readingSize` (was 14 pt, ls 4) |
| `h1` / `h2` / `h3` | **19 / 17 / 15.5 pt** | Semibold | Yes (`+delta`) | `4.0 pt` | Hardcoded 19/17/16 in `MarkdownView` |
| `inlineCode` | **13.0 pt** | Regular Monospaced | Yes (`+delta`) | — | `size - 2.5` (was 11.5 pt) |
| `codeBlock` | **13.5 pt** | Regular Monospaced | Yes (`+delta`) | `4.0 pt` | Hardcoded 13 pt |
| `codeMeta` (code lang/diff/shell header) | **11.5 pt** | Medium / Mono | Partial (`+0.5*delta`) | — | `.caption2` (10 pt) |
| `composer` | **14.5 pt** | Regular (or Mono in `!` mode) | Yes (`+delta`) | `4.0 pt` | `.body` (13 pt) |
| `composerControl` | **12.0 pt** | Medium | No (fixed crisp UI chrome) | — | `.footnote` (10 pt) |
| `activityHeader` | **12.5 pt** | Medium | Partial (`+0.5*delta`) | — | `.subheadline` (11 pt) |
| `activityDetail` / `stepRow` | **12.0 pt** | Regular / Mono | Partial (`+0.5*delta`) | — | `.footnote` (10 pt) |
| `changesTitle` | **13.0 pt** | Medium | Partial (`+0.5*delta`) | — | `.subheadline` (11 pt) |
| `stats` | **11.5 pt** | Regular Monospaced | No | — | `Theme.monoSmall` (10 pt) |
| `sidebarSection` | **12.0 pt** | Semibold | No | — | `.subheadline` (11 pt) |
| `sidebarTitle` | **13.5 pt** | Medium | No | — | `.body` (13 pt) |
| `sidebarMeta` | **11.5 pt** | Regular | No | — | `.footnote` (10 pt) |
| `sidebarFooter` | **11.5 pt** | Regular (monospacedDigit) | No | — | `.callout` (12 pt) |

### 2.3 Platform-Aware Corner Radii (`Theme.Radius`)

Keep iOS values identical; refine macOS values to match desktop geometry:

| Token | iOS (unchanged) | macOS (new) | Usage |
|---|---|---|---|
| `composer` | `26` | **`14`** | Unified desktop composer card |
| `tray` | `22` | **`12`** | Docked approval / question / queue / command trays |
| `bubble` / `prompt` | `20` (tail `6`) | **`10`** (uniform, no tail) | Left-aligned user prompt card |
| `card` | `16` | **`10`** | Plan card, Markdown table, error/lock notice |
| `row` | `12` | **`8`** | `ChangesRow`, sidebar selected row, file chip, thumbnails |
| `inset` | `10` | **`8`** | Code blocks, diffs, shell output |

---

## 3. Window & Column Layout Ergonomics (`7:8` Portrait Ratio)

Target primary ergonomics for **~820–960 pt wide × 950–1100 pt tall** (half-screen / tall productivity window), while scaling cleanly up to wide windows (1280+ pt) and down to `minWidth: 740`:

### 3.1 Split View Proportions (`ios/LeashMac/MacRootView.swift` & `LeashMacApp.swift`)
- `NavigationSplitView` sidebar width:
  ```swift
  .navigationSplitViewColumnWidth(min: 210, ideal: 236, max: 320)
  ```
  - At an 860 pt window width, a `236 pt` sidebar leaves **624 pt** for the chat detail pane (vs ~580 pt previously).
- Window minimum size: `.frame(minWidth: 740, minHeight: 520)`.
- `Theme.readingWidth` on macOS: **`700 pt`** (centered via `.frame(maxWidth: Theme.readingWidth).frame(maxWidth: .infinity)`).
- Horizontal content padding in `ChatView` (`#if os(macOS)`):
  - **`24 pt`** on each side when detail width ≥ 560 pt (gives `576 pt` text column on a `624 pt` pane ≈ **35–38 Chinese characters per line at 15 pt** — optimal CJK reading measure).
  - Gracefully tighten to **`16 pt`** if detail pane width < 560 pt.

### 3.2 Titlebar & Top Edge Separation (`ios/Leash/Views/ChatView.swift`)
- Problem: Previously `.scrollEdgeEffectStyle(.hard, for: .top)` clipped scrolling text right against the window title with no visual divider.
- Fix on macOS:
  - Keep the native macOS unified toolbar (`navigationTitle` + `navigationSubtitle`), but add a crisp **`1 px` hairline bottom divider** (`Theme.macHairline`) under the titlebar/top safe area (or render a clean `1 px` separator via `.safeAreaInset(edge: .top, spacing: 0)` / `.overlay(alignment: .top)`), and set `.scrollEdgeEffectStyle(.hard, for: .top)` with `padding(.top, 16)` on the transcript stack.
  - Format `navigationSubtitle` cleanly as `Claude Code · ~/workspace/Leash` (keep short path concise).

### 3.3 Keyboard Shortcuts (`ios/LeashMac/LeashMacApp.swift`)
Add to `LeashCommands`:
- `CommandGroup(after: .toolbar)` (or `View` menu):
  - **Bigger Text**: `⌘+` (`"="` with `.command`) → `MacTextScale.shared.zoomIn()`
  - **Smaller Text**: `⌘-` (`"-"` with `.command`) → `MacTextScale.shared.zoomOut()`
  - **Actual Size**: `⌘0` (`"0"` with `.command`) → `MacTextScale.shared.reset()`
  - *(Note: currently `"0"` with `.command` is bound to `Team`. Reassign `Team` to `⌘T` or `⌘⇧T` / `⌘1`, and `Schedules` to `⌘2`, so standard macOS `⌘0` resets text zoom! Check if `⌘T` conflicts with tab commands — if so, use `⌘⇧0` for Team and `⌘⇧9` for Schedules, or `⌘1`/`⌘2` for Sidebar/Team.)*

---

## 4. Component-by-Component Redesign Specs

### 4.1 Sidebar (`ios/Leash/Views/SessionListView.swift` & `ios/LeashMac/TeamView.swift`)

#### A. Merged Folder Grouping (macOS)
- Currently: `let k = s.agent + "|" + s.cwd` creates duplicate `Leash` sections (one per agent).
- New macOS grouping:
  - Compute normalized folder key:
    ```swift
    let isGeneral = s.cwd.isEmpty || s.cwd == model.home(for: s.agent)
    let key = isGeneral ? "__general__" : s.cwd
    ```
  - Merge all agents' sessions sharing the same folder `key` into one `FolderGroup`, sorted by newest `updatedAt` descending.
  - Keep the agent filter menu in the sidebar toolbar: when filtered to a single agent, the merged folders naturally show only that agent's sessions; when set to "All", each `SessionRow` displays its `12 pt` `AgentIcon` so the user always knows which agent owns each conversation.
  - Preserve `expandedFolders` persistence cleanly (migrate or fall back gracefully if stored keys had the old `agent|cwd` format).

#### B. Compact, High-Legibility Sidebar Layout & Custom Calm Selection
- **Eliminate `NSOutlineView` glitches AND blinding `#4B50E6` selection fills**:
  - Consider replacing macOS `List(selection:)` with a custom macOS sidebar `ScrollView` + `LazyVStack` (inside `#if os(macOS)`) OR keep `List` only if selection highlight can be customized cleanly.
  - **Recommended**: A dedicated macOS `MacSidebarList` (`ScrollView` + `VStack`/`LazyVStack` with keyboard `↑`/`↓` support via `.focusable()` or simple list navigation, hover state via `@State hoveredId`, and instant disclosure toggle without `NSOutlineView` overlap bugs).
  - If keeping SwiftUI `List(selection:)` for native accessibility/key-nav, apply `.listRowBackground` / `.tint(Theme.accent.opacity(0.14))` carefully — test on macOS 26 to verify the selected row does **not** render solid saturated `#4B50E6` with white text. If `List(.sidebar)` ignores subtle tinting and forces solid accent fill, **use the custom `ScrollView` sidebar** so selection renders as:
    - Fill: `Theme.macSelectedBg` (`#4B50E6` @ 11% light / `#8088FF` @ 16% dark), `cornerRadius: 8`
    - Leading `3 pt × 16 pt` rounded accent bar on the left edge of the selected row
    - Text stays crisp `Theme.textPrimary` (semibold) and `Theme.textSecondary` (no jarring white-on-neon-purple inversion!)
- **Remove the 16 pt wasted left unread gutter**:
  - Titles start flush with the row's `10 pt` horizontal padding.
  - When `unread == true`, show a crisp `6 pt` `Theme.accent` dot right before the title (or on the trailing side beside the timestamp) — **never reserve empty space on read rows**.
- **Row Anatomy (`SessionRow` on macOS)**:
  ```
  ┌────────────────────────────────────────┐
  │ [●] SwiftUI 性能问题与 AppKit 迁移  ⟳  │  ← 13.5pt Medium, lineLimit(1)
  │ [✴] 20秒前                             │  ← 11.5pt Regular, #686E80 (or "草稿: … · 20秒前")
  └────────────────────────────────────────┘
  ```
  - Row padding: `.padding(.horizontal, 10).padding(.vertical, 6)` inside `8 pt` outer sidebar inset.
  - Vertical spacing between rows: `2 pt`.
  - Hover state: `Theme.macHoverBg` (`cornerRadius: 8`).
  - Trailing status glyph: `14 pt` spinner when running, `Theme.attention` badge when `needsYou`, `12 pt` lock icon when locked.
- **Folder Header (`folderHeader` on macOS)**:
  - Compact `28 pt` height, `chevron.right` (`9 pt` semibold, rotates 90° when open) + `folder` / `tray` icon (`12 pt`) + Title (`12 pt` Semibold, `Theme.textSecondary`) + `Spacer()` + item count (`11.5 pt` monospacedDigit, `Theme.textTertiary`, always visible subtly or when collapsed) + running spinner / unread dot if collapsed.
  - Hovering header subtly highlights (`Theme.macHoverBg`, `cornerRadius: 6`); clicking anywhere on the header toggles expansion.
- **"Show All (N)" row**:
  - `12 pt` Medium, `Theme.accent`, left-aligned with row text (`padding(.horizontal, 10).padding(.vertical, 5)`), hover highlight, subtle chevron `显示全部 32 条 ›`.
- **Top Search Bar & Team Entry**:
  - Keep `.searchable(text: $search, placement: .sidebar, prompt: "搜索对话")` (or crisp embedded search field at top of sidebar with `12.5 pt` text and `⌘F` / `⌘K` focus).
  - `TeamSidebarSection`: match `13.5 pt` Medium + subtle count pill (`11.5 pt`).
- **Bottom Connection Bar (`connectionRow`)**:
  - `32 pt` height, crisp `1 px` top border (`Theme.macHairline`), `7 pt` status dot + `11.5 pt` monospacedDigit status (`127.0.0.1 · 3 个 agent 就绪`), subtle hover state + clickable to open Settings (`openSettings()`).

---

### 4.2 Conversation Transcript (`ios/Leash/Views/ChatView.swift`, `EntryViews.swift`, `ActivityViews.swift`, `ChangesViews.swift`, `MarkdownView.swift`)

#### A. Vertical Rhythm & Turn Structure
In `ChatView.swift`, replace the flat `LazyVStack(alignment: .leading, spacing: 12)` rhythm with semantic spacing:
- **Between turns** (before each non-first `.user` row, unless `UserSegment.isContinuation`): **`padding(.top, 20)`** (combined with stack `spacing: 10` = **`30 pt`** clear chapter break between turns!).
- **Within an assistant turn** (`.activity` → `.changes` → `.answer` → `.stats`): tight, cohesive `10 pt` vertical spacing (`6 pt` between `.answer` and `.stats`).

#### B. Left-Aligned User Prompt Card (`ios/Leash/Views/EntryViews.swift` — `UserBubble`)
Under `#if os(macOS)`:
- Remove `Spacer(minLength: 48)`, remove `.frame(maxWidth: .infinity, alignment: .trailing)`, and remove `UnevenRoundedRectangle` speech tail.
- Render as a **clean, left-aligned full-width desktop prompt card**:
  ```
  ┌──────────────────────────────────────────────────────────┐
  │ ▎ 但是好像还是会往前滚一下 我录制一个视频给你        [❐] │  ← hover reveals Copy
  └──────────────────────────────────────────────────────────┘
  ```
  - Background: `Theme.macPromptBg` (`#F4F5F8` light / `#1C1F29` dark).
  - Border: `1 px` `Theme.macPromptBorder` (`#E6E8F0` light / `white@8%` dark), `RoundedRectangle(cornerRadius: 10, style: .continuous)`.
  - Optional subtle leading accent cue: a thin `2.5 pt` vertical accent pill (`Theme.accent.opacity(0.65)`) or crisp clean card without bar (if using the bar, keep it subtle `3 pt` wide, inset `8 pt` vertically on the left edge — gives instant turn-scannability!).
  - Padding: `.padding(.horizontal, 14).padding(.vertical, 11)`.
  - Typography: `15 pt` Regular (`+zoom`), `lineSpacing: 5`, `Theme.textPrimary`, `.textSelection(.enabled)`.
  - **Hover Copy button**: Subtle `26×26` icon button (`doc.on.doc` → `checkmark` for 1.5s) fading in at `.topTrailing` on hover.
  - **Attached images & files (`FileChip`)**: Align `.leading` inside or directly stacked (`6 pt` gap) above/below the prompt text inside the **same prompt card** (or matching left-aligned chip styled with `Theme.macSunkenBg` + `1 px` border, compact `38 pt` height instead of `44 pt` mobile purple box).
  - **Shell input (`!cmd`)**: Left-aligned card tinted with `Theme.shell.opacity(0.08)` + `1 px` `Theme.shell.opacity(0.28)` border, `13.5 pt` SF Mono.
  - **Slash command (`/cmd`)**: Left-aligned compact capsule/chip (`Theme.macSunkenBg` + `1 px` border, `12.5 pt` SF Mono).

#### C. Activity Row (`ios/Leash/Views/ActivityViews.swift` — `ActivityRow` & `SegmentRow`)
Under `#if os(macOS)`:
- **Collapsed Finished Turn = Crisp Single Line** (eliminates double-line vertical clutter and misaligned 26 pt indent):
  ```
  ✓  用时 22 秒 · 运行了 1 条命令  ⌄                     ◔ 4/4 steps
  ```
  - Glyph: `13 pt` (`checkmark.circle` / `exclamationmark.circle` / `stop.circle`), `Theme.textTertiary`, frame `16 pt`.
  - Primary text (`用时 22 秒` / `4 步`): **`12.5 pt` Medium**, `Theme.textSecondary`.
  - Inline separator `·` + Summary (`运行了 1 条命令` / `查看了 2 个文件，编辑了 2 个文件`): **`12 pt` Regular**, `Theme.textTertiary`, `lineLimit(1)`, `truncationMode(.middle)`.
  - Trailing chevron (`chevron.down`, `10 pt` semibold, rotates 180° when expanded).
  - Whole header is a single crisp hoverable row (`padding(.vertical, 4).padding(.horizontal, 6)`, hover fill `Theme.macHoverBg`, `cornerRadius: 6`, negative `-6 pt` horizontal offset so the glyph aligns flush with the left reading rail!).
- **Live Turn (`Working · 20s`)**:
  - Keep `LiveDots` + shimmer on `工作中 · 20秒` (`12.5 pt` Medium).
  - Show current live action (`group.liveAction`) inline after `·` if short, or on a clean aligned second line (`12 pt` Regular, `Theme.textSecondary`) when running long commands or waiting for approval (`Theme.attention`).
- **Expanded `StepList` & `StepRow`**:
  - Step title font: **`12.5 pt`** Regular / **`12 pt` SF Mono** for commands and filenames (was `10 pt` `.footnote`!).
  - Diff counts (`+3 −3`): `11.5 pt` SF Mono.
  - Rail line: `1.5 pt` `Theme.macHairline`, aligned directly under the `16 pt` leading glyph center (`x = 8 pt`).
  - `CodeText` output inside expanded tool steps: **`12.5 pt` SF Mono** (was `10 pt` `Theme.monoSmall`!).

#### D. File Changes Bar (`ios/Leash/Views/ChangesViews.swift` — `ChangesRow`)
Under `#if os(macOS)`:
- Height: **`36 pt`** (down from mobile `44 pt`).
- Radius: `Theme.Radius.row` (`8 pt`).
- Surface: `Theme.macSunkenBg` (`#F7F8FA` light / `#161820` dark) with `1 px` `Theme.macSunkenBorder`; hover transitions background to `Theme.macHoverBg` slightly deepened.
- Content:
  - Icon: `plus.forwardslash.minus` (`13 pt`, `Theme.textSecondary`).
  - Title (`改了 2 个文件`): **`13 pt` Medium**, `Theme.textPrimary`.
  - Trailing: `ChangeCounts` (`+3 −3` in `12.5 pt` monospacedDigit Medium) + subtle `chevron.right` (`10 pt`, `Theme.textTertiary`) to signal it opens the diff sheet.

#### E. Markdown Rendering (`ios/Leash/Views/MarkdownView.swift`)
Under `#if os(macOS)` (reading `MacTextScale.shared.delta` so `⌘+`/`⌘-` updates live):
- **Body paragraph**: `15 pt + delta`, `lineSpacing: 5.5`, `Theme.textPrimary` (`#111318` light / `#F2F4F8` dark).
- **Smart Block Spacing** (instead of uniform `VStack(spacing: 10)`):
  - Consecutive `.bullet` or `.numbered` items: **`6 pt`** spacing between siblings so lists visually group together.
  - Before `.heading`: **`14 pt`** (H1), **`12 pt`** (H2), **`10 pt`** (H3+) top padding; **`6 pt`** below heading to its following paragraph/list.
  - Around `.code` and `.table`: **`6 pt`** extra vertical breathing room.
  - Between normal paragraphs: **`11 pt`**.
- **Bullets & Numbered Lists**:
  - Bullet marker: `4.5 pt` circle in `Theme.textSecondary` (more legible than faint tertiary), aligned cleanly with first-line cap height.
  - Leading indent: `6 pt + indent * 18 pt`, spacing `10 pt` between marker and text.
- **Inline Code**:
  - Font: `13 pt + delta` SF Mono (`Theme.codeInk` on `Theme.codeBg`).
  - Note: in `AttributedString`, keep subtle background color `Theme.codeBg` (`#F0F1F7` light) so it reads cleanly without muddying the line.
- **Fenced Code Blocks (`CodeBlockView`)**:
  - Surface: `Theme.macSunkenBg`, `1 px` `Theme.macSunkenBorder`, `cornerRadius: 8`.
  - Header bar: `height: 30 pt`, bottom `1 px` `Theme.macHairline`, language label in **`11.5 pt` Medium** (`Theme.textSecondary`), Copy button on right with **text + icon (`复制` / `已复制` feedback for 1.5s)** in `11.5 pt` instead of a tiny `10 pt` bare icon!
  - Code body: **`13.5 pt + delta` SF Mono**, `lineSpacing: 4`, `padding(12)`.
- **Markdown Tables (`MarkdownTable`)**:
  - Cell font on macOS: **`13.5 pt`** Regular (was `.subheadline` = `11 pt`!).
  - Header font on macOS: **`12.5 pt`** Semibold (was `.footnote` = `10 pt`!).
  - Surface: `Theme.macCardBg` with `1 px` `Theme.macSunkenBorder`, header bg `Theme.macSunkenBg`, `cornerRadius: 10`.
- **Hover Copy Action on `AnswerView`**:
  - On macOS, hovering an AI answer reveals a compact footer or subtle floating action pill (`复制 Markdown` / `复制纯文本`) aligned near `StatsLine` so copying an answer is one click.

#### F. Turn Stats Line (`ios/Leash/Views/ActivityViews.swift` — `StatsLine`)
Under `#if os(macOS)`:
- Font: **`11.5 pt` SF Mono** (up from `10 pt`), color `Theme.textTertiary` (`#6E7485`, 4.7:1 AA contrast — crisp and readable instead of blurry grey!).
- Hovering turns ink to `Theme.textSecondary` and shows a subtle `chevron.down` hint.
- Shorten `"Default (recommended)"` → `"Default"` in stats summary so the metadata stays concise.
- Pair cleanly with the Answer hover Copy button on the same baseline row (stats on left, subtle copy icon on right on hover!).

---

### 4.3 Unified Desktop Composer (`ios/Leash/Views/ChatView.swift`)

Replace the mobile `26 pt` glass capsule + detached horizontally-scrolling `chipRow` with **one cohesive macOS Desktop Composer Card** inside `#if os(macOS)`:

```
┌────────────────────────────────────────────────────────────────────┐
│  [attachments strip, only when images/files present]               │
│  引导 agent…                                                       │  ← 14.5pt (+zoom), min 2 lines room
│                                                                    │
│────────────────────────────────────────────────────────────────────│  ← optional ultra-subtle or clean padding
│  [+]  [✴ Default · 高 ⌄]  [🪄 自动 ⌄]        ◔ 周 69%  ≡ 10%  [■] │  ← 12pt Medium controls, 30×30 action btn
└────────────────────────────────────────────────────────────────────┘
```

#### Exact Mac Composer Specifications
1. **Outer Container**:
   - Centered to `Theme.readingWidth` (`700 pt`), matching the transcript column width (`padding(.horizontal, 24)` when wide, `16` when narrow; `padding(.bottom, 14).padding(.top, 8)`).
   - **No `.glassEffect` on macOS**! Instead:
     - Background: `Theme.macCardBg` (`#FFFFFF` light / `#1A1D26` dark), tinted subtly in Shell (`Theme.shell.opacity(0.06)`) or `/btw` (`Theme.accent.opacity(0.05)`) mode.
     - Shape: `RoundedRectangle(cornerRadius: 14, style: .continuous)`.
     - Border: `1 px` `Theme.macCardBorder` (`#D5D9E4`), switching to `1.5 px` `Theme.accent.opacity(0.75)` when `composerFocused` (or `Theme.shell` in `!` mode).
     - Shadow: `.shadow(color: Color.black.opacity(scheme == .dark ? 0.28 : 0.06), radius: 10, y: 3)`.
   - Bottom scroll edge: subtle solid/gradient mask or clean `1 px` top fade on the bottom bar (`Theme.macCanvas` with `LinearGradient` height `16 pt` above the composer) so scrolled text softly clears behind the composer card without muddy glass distortion.
2. **Zone 1 — Status Banner / Attachments (conditional, top of card)**:
   - Shell mode (`!`), Side Question (`/btw`), Slash Command hint, or Error line sit cleanly at the top of the card (`padding(.horizontal, 14).padding(.top, 10)`), `12 pt` Medium.
   - Image thumbnails (`48×48`, `cornerRadius: 8`) and `ComposerFileChip` (`height: 44`, `cornerRadius: 8`) sit in a clean horizontal strip.
3. **Zone 2 — Text Editor**:
   - `TextField(placeholder, text: $draft, axis: .vertical)` with `.lineLimit(1...10)`, `.textFieldStyle(.plain)`.
   - Font: `14.5 pt + zoom` (Monospaced in Shell mode), `lineSpacing: 4`.
   - Padding: `.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)`, `.frame(minHeight: 42, alignment: .top)`.
   - Keep existing `Return` = send, `⇧Return` / `⌥Return` = newline, `⌘V` image/file paste.
4. **Zone 3 — Integrated Footer Toolbar (`height: 36 pt`, `padding(.horizontal, 8).padding(.bottom, 7)`)**:
   - **Left Group (`spacing: 4`)**:
     - **Attach `+` Menu**: `28×28` flat button (`cornerRadius: 7`, hover fill `Theme.macHoverBg`, `14 pt` `plus` icon). In Shell / `/btw` mode, shows active mode icon to exit.
     - **Model & Effort Button**: Compact flat hover pill (`height: 28`, `padding(.horizontal, 8)`, `cornerRadius: 7`, hover `Theme.macHoverBg`):
       - `ProviderIcon(size: 14)` + concise model name (strip `"(recommended)"` parenthetical so `"Default (recommended)"` → `"Default"`) + `·` + Effort (`高`) + `chevron.down` (`9 pt`).
       - Font: **`12 pt` Medium** (`Theme.textPrimary` for model, `Theme.textSecondary` for effort).
     - **Permission Mode Menu**: Compact flat hover pill (`height: 28`, `padding(.horizontal, 8)`, `cornerRadius: 7`):
       - Icon (`12 pt`) + Mode name (`自动` / `手动` / `计划` / `Turbo`), `12 pt` Medium.
       - Default / Manual / Auto: neutral `Theme.textSecondary` (hover `Theme.textPrimary`).
       - Plan: subtle `Theme.running` text + `Theme.running.opacity(0.10)` fill.
       - Turbo / Bypass: `Theme.turbo` text + `Theme.turbo.opacity(0.12)` fill + `0.75 px` border.
   - **Spacer**
   - **Right Group (`spacing: 6`)**:
     - **Quota Button**: `RingGauge(size: 12, lineWidth: 1.8)` + `周 69%` (`11.5 pt` monospacedDigit, `Theme.textSecondary`), `height: 28`, `padding(.horizontal, 7)`, hover fill.
     - **Context Indicator**: Compact `11.5 pt` monospacedDigit (`10%`) with subtle icon or tiny ring (`Theme.textSecondary`, turns `Theme.attention` > 80%), `.help("Context: 20k / 200k tokens")` tooltip + click menu.
     - **Secondary Stop** (only when `store.running && hasDraft`): `28×28` bordered button (`cornerRadius: 8`).
     - **Primary Send / Stop Button**: **`30×30`** rounded-rect (`cornerRadius: 8`, or `Circle()`):
       - Send ready: `Theme.accent` fill, crisp white `arrow.up` (`13 pt` bold).
       - Running (Stop): `Theme.textPrimary` fill, `Theme.macCanvas` `stop.fill` (`11 pt`).
       - Disabled: `Theme.macHoverBg` fill, `Theme.textTertiary` icon.
5. **Scroll-to-Bottom Button (`jumpButton`)**:
   - On macOS, style as a crisp **`32×32`** circular elevated button (`Theme.macCardBg`, `1 px` `Theme.macCardBorder`, subtle shadow) centered or bottom-trailing above the composer — no blurry glass.

#### Docked Trays Above Composer (`PendingCard.swift`, `QueueTray.swift`, `SideQuestionTray.swift`, `CommandPalette.swift`)
Under `#if os(macOS)`:
- Replace `.glassEffect(.regular, in: .rect(cornerRadius: Theme.Radius.tray))` with a shared `macDockedCard()` modifier:
  - `background(Theme.macCardBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))`
  - `overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.macCardBorder, lineWidth: 1))`
  - `.shadow(color: Color.black.opacity(scheme == .dark ? 0.25 : 0.06), radius: 8, y: 2)`
- Bump `TrayStyle` text sizes on macOS:
  - Title: `13.5 pt` Semibold
  - Body / option rows: `13 pt` Regular
  - Secondary detail / path / counter: `12 pt` Regular / Mono

---

## 5. Exact Files to Modify (Implementation Map)

| File | Key Changes (macOS-only unless noted) |
|---|---|
| `ios/Leash/Theme/Theme.swift` | Add `MacTextScale`, `Theme.MacFont`, macOS crisp surface/ink tokens (`macCanvas`, `macPromptBg`, `macCardBg`, `macSunkenBg`, `macHoverBg`, `macSelectedBg`, `macHairline`, stronger `textPrimary`/`textSecondary`/`textTertiary`), and macOS `Theme.Radius` values. Update `readingWidth = 700`, `readingSize = 15`. |
| `ios/LeashMac/LeashMacApp.swift` | Add `⌘+` / `⌘-` / `⌘0` text zoom commands in `LeashCommands`; adjust `minWidth: 740, minHeight: 520`; avoid `⌘0` collision with `Team`. |
| `ios/LeashMac/MacRootView.swift` | Update sidebar width to `.navigationSplitViewColumnWidth(min: 210, ideal: 236, max: 320)`. |
| `ios/Leash/Views/SessionListView.swift` | Merge folders by normalized `cwd` on macOS (keeping per-row `AgentIcon`); remove `16 pt` blank left gutter on read rows; apply `13.5 pt` title / `11.5 pt` meta / `12 pt` folder header; calm selection highlight (non-neon); clickable `32 pt` footer bar. |
| `ios/LeashMac/TeamView.swift` | Align `TeamSidebarSection` and `SidebarThreadRow` typography (`13.5 pt` / `11.5 pt`) and calm selection styling with the new sidebar. |
| `ios/Leash/Views/ChatView.swift` | Replace `SpaceBackground` with `Theme.macCanvas`; add crisp titlebar hairline divider; responsive horizontal padding (`24 pt` wide / `16 pt` narrow); clear `30 pt` inter-turn spacing; build unified macOS Desktop Composer Card (integrating `+`, Model/Effort, Mode, Quota, Context, Send/Stop inside one bordered card); remove detached `chipRow` on macOS; crisp elevated `jumpButton`. |
| `ios/Leash/Views/EntryViews.swift` | On macOS, redesign `UserBubble` as left-aligned full-width crisp prompt card (`macPromptBg` + `1 px` border + subtle hover Copy button); left-align `FileChip` and images cleanly; bump `ShellOutputView` and `CodeText` mono to `12.5–13 pt`. |
| `ios/Leash/Views/ActivityViews.swift` | On macOS, collapse finished `ActivityRow` into a crisp single-line disclosure (`12.5 pt` + `12 pt`, hover highlight, flush left alignment); bump `StepRow` to `12.5 pt` / `12 pt` mono; bump `StatsLine` to `11.5 pt` mono with `4.7:1` AA contrast and concise model name. |
| `ios/Leash/Views/ChangesViews.swift` | On macOS, tighten `ChangesRow` height to `36 pt`, `cornerRadius: 8`, `13 pt` Medium title, `12.5 pt` counts, subtle hover state + trailing chevron. |
| `ios/Leash/Views/MarkdownView.swift` | On macOS, bind `MacTextScale.shared.delta`; `15 pt` body with `5.5 pt` line spacing; semantic block spacing (tight `6 pt` within lists, generous top padding before headings); `13 pt` inline code; `13.5 pt` fenced code with `30 pt` header bar & Copy feedback; `13.5 pt` / `12.5 pt` `MarkdownTable`. |
| `ios/Leash/Views/Attachments.swift` | On macOS, tighten `FileChip` (`minHeight: 38`, `cornerRadius: 8`, crisp sunken/card surface instead of heavy lavender fill) and `ComposerFileChip` (`height: 44`). |
| `ios/Leash/Views/PendingCard.swift` (+ `QueueTray.swift`, `SideQuestionTray.swift`, `CommandPalette.swift`) | On macOS, swap `.glassEffect` tray shell for crisp elevated `macDockedCard()` (`cornerRadius: 12`, `1 px` border, subtle shadow) and readable `13 pt` / `12 pt` typography. |
| `ios/Leash/Views/DiffView.swift` | On macOS, bump diff font from `10 pt` (`.caption2`) to **`12.5 pt` SF Mono** and header to **`11.5 pt` SF Mono**. |

---

## 6. Phased Execution Plan for Claude Code

Execute in order and verify macOS build (`xcodebuild -project ios/Leash.xcodeproj -scheme LeashMac ...`) + iOS build after each major milestone:

1. **Phase 1 — Design Tokens & Zoom Infrastructure**:
   - Add `MacTextScale`, `Theme.MacFont`, macOS crisp surface/ink tokens, and macOS `Theme.Radius` overrides in `Theme.swift`.
   - Wire `⌘+` / `⌘-` / `⌘0` menu commands in `LeashMacApp.swift`.
2. **Phase 2 — Crisp Canvas, Typography & Left-Aligned Document Flow**:
   - Switch macOS `ChatView` background to `Theme.macCanvas`, add top hairline divider, adjust responsive horizontal padding & inter-turn spacing.
   - Redesign `UserBubble` (left-aligned prompt card + hover Copy), `ActivityRow` (compact single-line finished header + larger step fonts), `ChangesRow` (`36 pt` desktop bar), `StatsLine` (`11.5 pt` AA contrast), `MarkdownView` (`15 pt` + smart block spacing + code header + table fonts), `DiffView` (`12.5 pt` mono), and `Attachments` (`FileChip`).
3. **Phase 3 — Unified Desktop Composer & Docked Trays**:
   - Implement the single-card macOS composer (integrated bottom control bar with Model/Effort, Mode, Quota, Context, `+`, Send/Stop) and remove the detached `chipRow` on macOS.
   - Update `ApprovalTray`, `QuestionTray`, `QueueTray`, `SideQuestionTray`, `CommandPalette`, and `jumpButton` to use crisp macOS elevated card surfaces instead of `.glassEffect`.
4. **Phase 4 — Compact Merged-Folder Sidebar**:
   - Update `MacRootView` column widths (`min: 210, ideal: 236, max: 320`).
   - Merge folders by normalized `cwd` on macOS in `SessionListView`, remove the 16 pt blank left gutter, apply crisp `13.5 pt` / `11.5 pt` typography, calm selection styling (avoiding solid neon `#4B50E6` fill and `NSOutlineView` overlap glitches), and update `TeamSidebarSection` / `SidebarThreadRow` to match.
5. **Phase 5 — Polish & Verification**:
   - Verify **Light Mode** and **Dark Mode** at `860×990` (7:8 portrait ratio), `740×860` (min width), and `1280×800` (wide desktop).
   - Verify `⌘+`, `⌘-`, `⌘0` smoothly scale transcript, markdown, inline code, code blocks, and composer input.
   - Verify **zero regressions on iOS** (compile iOS scheme and confirm all modified shared files gate macOS changes cleanly under `#if os(macOS)`).
   - Verify scroll-pinning behavior (opening a long conversation, sending a message at the bottom, streaming output) remains unaffected by the new composer height and turn spacing.

---

## 7. Acceptance Checklist

- [ ] **No 10–11 pt primary text**: Every visible label in sidebar, activity row, changes bar, composer bar, code blocks, and stats is ≥ `11.5 pt` (metadata) / ≥ `12.5–13.5 pt` (controls & sidebar) / `15 pt` (transcript body).
- [ ] **WCAG AA+ contrast in Light & Dark Mode**: Pure `#FFFFFF` canvas in Light Mode, no purple gradient wash, `textTertiary` contrast ≥ 4.5:1.
- [ ] **Single vertical reading axis**: User prompts are left-aligned cards, attachments align left, activity/changes/answer all align on one clean rail.
- [ ] **Zero mobile artifacts on macOS**: No bubble tails, no `26 pt` floating pill composer, no horizontally scrolling bottom chip strip, no double-blurred glass cards in the composer area.
- [ ] **7:8 Portrait Window Ergonomics**: At `860×990`, sidebar defaults to `236 pt`, duplicate project folders (`Leash`) are merged with per-row agent icons, titles are not pushed right by an empty unread gutter, and composer controls fit cleanly on one row without truncation or overflow.
- [ ] **Zoom works**: `⌘+` / `⌘-` / `⌘0` scales reading & composer typography cleanly and persists across launches.
- [ ] **iOS untouched**: `Leash` iOS target builds cleanly with zero visual changes.
