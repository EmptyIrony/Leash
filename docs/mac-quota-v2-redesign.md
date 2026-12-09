# Leash macOS Quota Sheet v2: Compact Swiss-Grid Table

> **Handoff target**: Claude Code (branch `feat/mac-quota-v2`, branched from `main` @ `a6cc3c2`)
> **Return to**: `agy` for Xcode build (`LeashMac` + `Leash` iOS), visual QA, and merge.
> **Hard invariant**: **iOS, watchOS, and Live Activity must remain 100% unchanged.** Only modify macOS-only `ios/LeashMac/MacQuotaSheet.swift` (and `ios/Leash/Localizable.xcstrings` if any new string is added).

---

## 1. Diagnosis of v1 (from Real Screenshot)

Reviewing the live screenshot of `MacQuotaSheet` v1 with 3 real agents (`Antigravity` 2 pools, `Claude Code` 2 pools including `Claude · Fable`, `Codex` 1 pool):

1. **5 pools overflow and cut off `Codex` behind a heavy scrollbar**: Because `Claude Code` has two pools (`Claude` + `Claude · Fable`), stacking 5 vertical pool blocks exceeds `580 pt`, clipping `Codex` below the fold.
2. **Heavy box-in-box-in-box nesting**: Grey sheet (`bgBase`) → white card (`bgRaised`) → grey rounded bucket boxes (`bgSunken`) creates 3 layers of nested borders and wastes ~`21 pt` vertical padding per pool.
3. **Awkward full-width stretch on single-bucket pools (`Claude · Fable`)**: A pool that only has a `Weekly` bucket stretches across the entire `500 pt` card width instead of aligning under the `Weekly` column above it.
4. **Repetitive window labels & visual heaviness**: `"5 小时"` and `"每周"` repeat inside every single bucket box, and 7 wide saturated `#4B50E6` bars dominate the sheet.

---

## 2. v2 Design: Borderless Tabular Instrument Grid inside Unified Agent Cards

Replace the nested bucket boxes with a **3-column aligned horizontal table** inside each Agent's `Theme.bgRaised` card (`640 pt` sheet width). All 3 agents and all 5 pools fit comfortably on screen (~`450 pt` body height) with **zero scrollbar** and pixel-aligned vertical columns from top to bottom.

### 2.1 Layout Blueprint

```
┌────────────────────────────────────────────────────────────────────────────┐
│  Quota                                                                 [×] │
│  Remaining capacity and reset windows across agents                        │
│                                                                            │
│  ┌──────────────────────────────────────────────────────────────────────┐  │
│  │  ✦ Antigravity   [Google AI Ultra]                 Updated 3m ago  ↻ │  │
│  │  ──────────────────────────────────────────────────────────────────  │  │
│  │  Pool               5-hour                       Weekly              │  │
│  │  Gemini             ██████████░░   88%           ████████░░░░   72%  │  │
│  │                     Resets 18:54 · 2h 6m         Resets Sun 12:16…   │  │
│  │  ──────────────────────────────────────────────────────────────────  │  │
│  │  Claude & GPT       ████████████  100%           ████████████  100%  │  │
│  │                     Full capacity                Resets Tue 20:02…   │  │
│  └──────────────────────────────────────────────────────────────────────┘  │
│                                                                            │
│  ┌──────────────────────────────────────────────────────────────────────┐  │
│  │  ✳ Claude Code                                     Updated now     ↻ │  │
│  │  ──────────────────────────────────────────────────────────────────  │  │
│  │  Pool               5-hour                       Weekly              │  │
│  │  Claude             ███████░░░░░   61%           ███████░░░░░   62%  │  │
│  │                     Resets 19:39 · 2h 51m        Resets Sat 22:59…   │  │
│  │  ──────────────────────────────────────────────────────────────────  │  │
│  │  Claude · Fable     —                            ██████████░░   89%  │  │
│  │                                                  Resets Sat 22:59…   │  │
│  └──────────────────────────────────────────────────────────────────────┘  │
│                                                                            │
│  ┌──────────────────────────────────────────────────────────────────────┐  │
│  │  ◎ Codex                                           Updated now     ↻ │  │
│  │  ──────────────────────────────────────────────────────────────────  │  │
│  │  Pool               5-hour                       Weekly              │  │
│  │  Codex              ███████████░   95%           █████████░░░   80%  │  │
│  │                     Resets 21:00 · 4h 12m        Resets Mon 00:00…   │  │
│  └──────────────────────────────────────────────────────────────────────┘  │
│                                                                            │
│────────────────────────────────────────────────────────────────────────────│
│  ⌘R to refresh                                      [ ↻ Refresh ] [ Done ] │
└────────────────────────────────────────────────────────────────────────────┘
```

---

## 3. Exact Visual & Structural Specs (`ios/LeashMac/MacQuotaSheet.swift`)

### 3.1 Sheet Geometry
- **Width**: **`640 pt`** (up from `564 pt` so the 3 columns — `128 pt` pool + two `~204 pt` metric columns — never truncate Chinese reset times!).
- **Body Height**: Same jump-free `estimatedHeight` + `onGeometryChange` pattern (threshold `> 0.5`), clamped to **`200...600 pt`**:
  - With 3 agents / 5 pools, actual body height is ~`445–465 pt` → **no scrollbar at all**!
  - Keeps `.scrollBounceBehavior(.basedOnSize)` and `.scrollEdgeEffectStyle(.soft, for: .top)` for 4+ agents or tall error states.
- **Outer Chrome**: Unchanged `MacSheetHeader("Quota", subtitle: "Remaining capacity and reset windows across agents", cancelShortcut: true) { dismiss() }` + `MacSheetFooter` (`⌘R to refresh` / `Refreshing…` on left; `Refresh` `.glass` `⌘R` + `Done` `.glassProminent` `Return` on right).

### 3.2 Unified Agent Card (Header Integrated Inside Card!)
Instead of floating agent headers outside white cards (which burned vertical space), integrate each agent's header right into the top of its `Theme.bgRaised` card (`macSheetRaised()`, `VStack(alignment: .leading, spacing: 0)`):

1. **Card Header Bar**:
   - `HStack(spacing: 7)` with `.padding(.horizontal, 14).padding(.vertical, 9)`.
   - Subtle top surface differentiation: `Theme.bgSunken.opacity(0.45)` clipped to the card's top corners (or clean `Theme.bgRaised` — subtle `Theme.bgSunken.opacity(0.45)` gives an ultra-crisp macOS table header bar look!) + `Divider().overlay(Theme.hairline)` beneath it.
   - Left: `AgentIcon(agent: id, size: 15)` + `model.agentLabel(id)` (`.system(size: 13, weight: .semibold)`, `Theme.textPrimary`) + optional `planTier` capsule (`.system(size: 11, weight: .medium)`, `Theme.textSecondary`, `padding(.horizontal, 7).padding(.vertical, 1.5)`, `Theme.bgRaised` capsule + `Theme.hairline` stroke) + optional `"Offline"` badge when `q == nil && !model.isReady(id)`.
   - Right: Relative timestamp (`TimelineView(.periodic(from: .now, by: 15))`, `11.5 pt` `Theme.textTertiary`) + `22×22` hover refresh button (`arrow.clockwise` / mini spinner).
2. **Sheet-Wide Aligned Window Columns**:
   - Compute `primaryWindows: [String]` once across all loaded `model.quotas` (in canonical order `["5h", "daily", "weekly", "monthly"]`):
     - Take the first 2 distinct windows present across the sheet's agents (for virtually all users this is `["5h", "weekly"]`; if an agent only has `weekly` while another has `["5h", "weekly"]`, **every card uses `["5h", "weekly"]`** so columns align vertically from top to bottom!).
     - If only 1 window exists across ALL agents (e.g. only `["weekly"]`), use that 1 column (`["weekly"]`).
     - Fallback if no quotas loaded yet: `["5h", "weekly"]`.
   - Helper `windowTitle(for window: String) -> String`: reuses the same localized labels (`5-hour`, `Weekly`, `Daily`, `Monthly`, or capitalized fallback — matching `QuotaBucket.windowLabel`).
3. **Column Header Strip (inside each card with non-empty `q.pools`)**:
   - `HStack(spacing: 0)` with `.padding(.horizontal, 14).padding(.top, 7).padding(.bottom, 3)`:
     - Col 1 (`width: 128`, `.leading`): `Text("Pool")` (`.system(size: 11, weight: .medium)`, `Theme.textTertiary`).
     - Gap `16 pt`.
     - For each window in `primaryWindows` (separated by `20 pt` gap):
       - `Text(verbatim: Self.windowTitle(window))` (`.system(size: 11, weight: .medium)`, `Theme.textTertiary`, `.frame(maxWidth: .infinity, alignment: .leading)`).
4. **Borderless Tabular Pool Rows**:
   - Separated by `Divider().overlay(Theme.hairline).padding(.horizontal, 14)` (inset hairline!).
   - Each pool row (`MacQuotaPoolRow`):
     - `.padding(.horizontal, 14).padding(.vertical, 9)` (no inner box, no double borders!).
     - `HStack(alignment: .top, spacing: 0)`:
       - **Col 1 (`width: 128`, `.leading`)**:
         - `HStack(spacing: 6)` aligned to the top metric line (`padding(.top, 1)`):
           - If `let minF = pool.minFraction, minF < 0.40`: `Circle().fill(minF < 0.15 ? Theme.danger : Theme.attention).frame(width: 5.5, height: 5.5)` (draws instant attention to low pools without cluttering healthy rows!).
           - `Text(verbatim: pool.label)` (`.system(size: 13, weight: .medium)`, `Theme.textPrimary`, `.lineLimit(1)`, `.truncationMode(.tail)`).
         - Note: **Always render Column 1** (even for single-pool cards like `Codex`) so every agent card shares the exact same 3-column grid!
       - Gap `16 pt`.
       - **Metric Columns** (`HStack(alignment: .top, spacing: 20)`):
         - For each `w` in `primaryWindows`:
           - Look up `bucket = pool.buckets.first { $0.window == w }`.
           - If `let b = bucket`: render `MacQuotaMetricCell(bucket: b)` (borderless!).
           - Else (e.g., `Claude · Fable` in the `5h` column): render a calm em-dash `Text(verbatim: "—").font(.system(size: 12)).foregroundStyle(Theme.textTertiary.opacity(0.45)).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 1)`.
     - **Extra Buckets Fallback** (if a pool ever has buckets whose `window` is NOT in `primaryWindows`, e.g., a 3rd window like `monthly` or `other`):
       - Render them cleanly in a secondary row below inside the same pool row (indented `144 pt` to align under the metric columns, with their own `windowLabel` prefix) so no quota data is ever hidden!
5. **Borderless `MacQuotaMetricCell`**:
   - `VStack(alignment: .leading, spacing: 4)`:
     - **Line 1** (`HStack(spacing: 8)`):
       - `MacQuotaBar(fraction: b.fraction ?? 0, tint: Self.fill(b.fraction))` — sleek **`4.5 pt`** height (down from `5 pt`), calm fill tint:
         - `< 0.15`: `Theme.danger`
         - `< 0.40`: `Theme.attention`
         - `>= 0.40`: `Theme.accent.opacity(0.85)` (refined, calm, never glaring!)
         - Track: `Theme.textTertiary.opacity(0.15)`
         - `0%` draws `0` width (empty track).
       - Percentage text (`"\(Int((f * 100).rounded()))%"` or `"—"`):
         - `.font(.system(size: 13, weight: .semibold).monospacedDigit())`
         - `.foregroundStyle(Self.ink(b.fraction))` (`Theme.textPrimary` when healthy, `Theme.attention` < 40%, `Theme.danger` < 15%)
         - `.contentTransition(.numericText())`
         - `.frame(width: 38, alignment: .trailing)` — **fixed trailing width so all percentages align vertically down the sheet!**
     - **Line 2** (`TimelineView(.periodic(from: .now, by: 30))`):
       - Reset line (`"Resets \(day) · \(left)"`, `"Resetting now"`, `"Full capacity"`, or `" "`):
         - `.font(.system(size: 11).monospacedDigit())`
         - `.foregroundStyle(Theme.textTertiary)`
         - `.lineLimit(1)`
         - `.minimumScaleFactor(0.88)`
   - `.frame(maxWidth: .infinity, alignment: .leading)`
   - `.accessibilityElement(children: .combine)`
   - *(Notice: NO sunken box, NO border, NO `11×9` inner box padding!)*
6. **Card States (Loading / Offline / Error / Stale Warning)**:
   - Rendered cleanly inside the card body below the card header divider (`padding(.horizontal, 14).padding(.vertical, 12)`):
     - Cached pools + error: show the pools table + inset `staleWarning(error)` (`padding(.horizontal, 14).padding(.bottom, 12)`).
     - Error without cached quota: `errorRow(error, agent: id)` with inline `Retry` button.
     - Empty pools (`q != nil && q.pools.isEmpty`): `"No quota data"`.
     - Offline without cached quota (`!model.isReady(id)`): `"\(model.agentLabel(id)) is not running"`.
     - Loading: `ProgressView().controlSize(.small)` + `"Reading quota…"`.
7. **Clip Card Corners Cleanly**:
   - Ensure the card's top header tint (`Theme.bgSunken.opacity(0.45)`) is clipped inside the card's `RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)` before applying the outer `1 px` `Theme.hairline` `strokeBorder` (e.g. `.clipShape(shape)` then `.overlay { shape.strokeBorder(Theme.hairline) }`), so the header fill never bleeds past the rounded top corners!

---

## 4. Localization (`ios/Leash/Localizable.xcstrings`)

Add `zh-Hans` entry for the single new column header string (all other strings already exist):

| English Key | `zh-Hans` |
|---|---|
| `Pool` | `配额池` |

---

## 5. Files to Modify

| File | Action | Summary |
|---|---|---|
| `ios/LeashMac/MacQuotaSheet.swift` | **Modify** | Redesign to `640 pt` Swiss-grid table: integrated agent card headers, shared column headers (`Pool` / `5-hour` / `Weekly`), borderless tabular pool rows with `128 pt` pool column, `4.5 pt` calm meters + `38 pt` right-aligned percentages, aligned em-dash for missing windows (`Claude · Fable`), updated `estimatedHeight` (`200...600`). |
| `ios/Leash/Localizable.xcstrings` | **Modify** | Add `zh-Hans` translation for `"Pool"` (`"配额池"`). |

---

## 6. Acceptance Checklist (for `agy` Verification)

- [ ] `LeashMac` and `Leash` (iOS) compile cleanly with zero new warnings; iOS `QuotaSheet` is 100% untouched.
- [ ] **No Scrollbar for 3 Agents / 5 Pools**: Antigravity (`Gemini`, `Claude & GPT`), Claude Code (`Claude`, `Claude · Fable`), and Codex (`Codex`) all fit completely on screen (~`450–470 pt` body height, well inside `600 pt` max) without cutting off `Codex`.
- [ ] **Zero Nested Boxes**: No grey sunken boxes inside white cards; clean flat table rows separated by inset hairlines.
- [ ] **Vertical Column Alignment**: `Pool`, `5-hour`, and `Weekly` columns align to the exact pixel across ALL agent cards; `Claude · Fable` shows a quiet `—` in the `5-hour` column and aligns its `89%` `Weekly` meter directly under `Claude`'s `62%` `Weekly` meter.
- [ ] **Typography & Calm Bars**: `4.5 pt` calm bars (`Theme.accent.opacity(0.85)` healthy, amber `<40%`, red `<15%`), `38 pt` right-aligned tabular percentages, 1-line non-truncated Chinese reset times (`11 pt`), low-quota status dot next to constrained pool names.
- [ ] **States & Shortcuts**: Loading, Offline, Error + Retry, Stale Warning, per-agent refresh, `⌘R` global refresh, and `Esc` dismiss all work identically.
