# Leash macOS Question UI Redesign: Docked Question Tray & Question Sheet

> **Handoff target**: Claude Code (branch `feat/mac-question-ui`, branched from `main` @ `6961c64`)
> **Return to**: `agy` for Xcode build (`LeashMac` + `Leash` iOS), visual/keyboard QA, and merge.
> **Hard invariant**: **iOS, watchOS, and Live Activity must remain 100% visually and behaviorally unchanged.** Gate all shared-file changes in `PendingCard.swift` under `#if os(macOS)` / `#if os(iOS)`, and place the macOS views in `ios/LeashMac/`.

---

## 1. Problem Diagnosis & Design Goal

Both macOS surfaces for ACP agent elicitations (`AskUserQuestion` / `ask_question` / MCP forms) in `ios/Leash/Views/PendingCard.swift` are still stretched iOS layouts:

1. **Docked `QuestionTray` above the chat composer ("点击回答的那个框很大，在 Mac 端不适配")**:
   - When `!spec.fitsTray` (multi-question prompts, >4 options, or free-text prompts), `QuestionRequestBody` renders the entire `spec.message` inside `ViewThatFits { content; ScrollView { content } }.frame(maxHeight: 360)` plus a separate `Agent asks` header, tiny `.subheadline` (`11 pt`) question count, and `.controlSize(.large)` buttons. In practice, long elicitation messages expand the docked glass tray to **~360–420 pt tall**, covering half the chat transcript just to hold an `"Answer…"` button!
   - Even when `spec.fitsTray == true`, the macOS tray uses oversized `.controlSize(.large)` buttons, `360 pt` max height, `.subheadline` (`11 pt`) for `"Other answer…"`, and consumes a separate full-height row for `"Other answer…"`.
2. **`QuestionSheet` (`Agent 提问`)**:
   - Still uses iOS `NavigationStack` + `.formStyle(.grouped)` + `.sheetDetents([.medium, .large])` (`540 × 520` hard clamp), with an awkward indented top bar and flat unstyled footer buttons (`跳过` / `提交`).
   - **Backwards reading order**: In `PendingCard.swift:630-634`, `q.title` (short 3–6 char topic header like `"组合政策树"`) is in `Section.header`, the choices come next, and `q.detail` (the actual question being asked!) is buried in tiny grey `Section.footer` **BELOW** all options! Users read options before seeing what the question even asks.
   - Grouped `Form` rows have no hover lift, no accent selection card/border, tiny `10 pt` `.footnote` choice descriptions, and a frameless `"其他回答（可选）"` row that blends into the option list.
   - **Dangerous `Esc` shortcut**: `ToolbarItem(placement: .cancellationAction)` binds `Esc` directly to `skip` (`decline`), so hitting `Esc` to close the sheet and re-read the transcript permanently skips/declines the agent's question!

**Goal**: Redesign both **`MacQuestionTray`** (docked compact Liquid Glass bar/tray above the composer) and **`MacQuestionSheet`** (using `MacSheetChrome` — matching `MacQuotaSheet`, `MacNewSessionSheet`, `MacFolderBrowserSheet`, and `TeamNewThreadSheet`).

---

## 2. Part A — Compact Docked `MacQuestionTray` (`ios/LeashMac/MacQuestionUI.swift`)

Replace `QuestionTray`'s macOS body (gated under `#if os(macOS)` inside `PendingCard.swift`, keeping the iOS implementation in `#else` 100% untouched). Keep `RequestSwap(current: request.key)` + `.macDockedCard()` Liquid Glass shell so consecutive questions still cross-fade smoothly inside the composer's `GlassEffectContainer`.

### 2.1 Mode 1 — Multi-Question / Sheet-Bound (`!spec.fitsTray`)

Render a **sleek, compact desktop action bar (~62–84 pt tall MAX — NEVER 360+ pt!)**:

```
┌────────────────────────────────────────────────────────────────────────┐
│  💬 Agent asks  [2 questions]                      [ Skip ] [ Answer… ]│
│     组合政策树 · 第二层                                                 │
└────────────────────────────────────────────────────────────────────────┘
```

- **Outer shell**: `.padding(.horizontal, 14).padding(.vertical, 10)` + `.macDockedCard()`.
- **Optional subagent line**: If `showsAgent`, `let a = request.subagent`, render `SubagentAttribution(agent: a, rootSessionId: request.sessionId)` above the main row (`spacing: 6`).
- **Main row**: `HStack(alignment: .center, spacing: 12)`:
  - **Left (clickable summary button — opens `MacQuestionSheet`)**:
    - `VStack(alignment: .leading, spacing: 3)`:
      - **Line 1** (`HStack(spacing: 7)`):
        - `Image(systemName: "questionmark.bubble.fill")` (`13.5 pt`, `Theme.accent`)
        - `Text("Agent asks")` (`13 pt` Semibold, `Theme.textPrimary`)
        - Compact status pill (`11.5 pt` Medium `.monospacedDigit()`, `padding(.horizontal, 7).padding(.vertical, 1.5)`, `Theme.bgSunken` capsule + `Theme.hairline` stroke):
          - If `answeredCount > 0`: `"\(answeredCount)/\(spec.questions.count) answered"` (`Theme.accent` text on `Theme.accent.opacity(0.10)` capsule)
          - Else: `spec.questions.count == 1 ? "1 question" : "\(spec.questions.count) questions"` (`Theme.textSecondary`)
        - `RequestCounter(index: index, total: total)` (when `total > 1`)
      - **Line 2** (concise preview — **strictly 1–2 lines max**, never an unbounded `ScrollView`!):
        - If `spec.questions.count > 1`: dot-joined titles `spec.questions.map(\.title).joined(separator: " · ")` in `.system(size: 12)`, `Theme.textSecondary`, `.lineLimit(1)`, `.truncationMode(.tail)`.
        - Else if let `q = spec.questions.first`: best single preview (`q.detail ?? spec.message ?? q.title`), `.system(size: 12)`, `Theme.textSecondary`, `.lineLimit(2)`, `.truncationMode(.tail)`.
    - `.frame(maxWidth: .infinity, alignment: .leading)`
    - `.contentShape(Rectangle())` + tap opens `MacQuestionSheet` (hover tint or pointer cursor polish optional; keep clean).
  - **Right (compact desktop buttons, `.controlSize(.regular)`)**:
    - `Button("Skip", action: skip)` with `.buttonStyle(.bordered)`
    - `Button(answeredCount > 0 ? LocalizedStringKey("Continue…") : LocalizedStringKey("Answer…")) { openSheet() }` with `.buttonStyle(.borderedProminent)`

### 2.2 Mode 2 — Inline Single Question (`spec.fitsTray == true`: 1 choice question ≤ 4 options, or URL elicitation)

Keep fast 1-click inline answering above the composer, tightened to desktop proportions:

```
┌────────────────────────────────────────────────────────────────────────┐
│  💬 组合政策树                                                   1 / 2 │
│  规则页现有 G08-012 写四个组合机制不新增政策树…（最多 3 行）              │
│  ┌──────────────────────────────────────────────────────────────────┐  │
│  │ ●  新树取代旧裁定                                                │  │
│  │    改写 G08-012 和 G08-007…                                      │  │
│  └──────────────────────────────────────────────────────────────────┘  │
│  ┌──────────────────────────────────────────────────────────────────┐  │
│  │ ○  先并存待定                                                    │  │
│  └──────────────────────────────────────────────────────────────────┘  │
│  ✎ 其他回答…                                         [ 跳过 ] [ 提交 ] │
└────────────────────────────────────────────────────────────────────────┘
```

- **Outer shell**: `.padding(12)` + `.macDockedCard()`, `VStack(alignment: .leading, spacing: 8)`.
- **Header row**:
  - `questionmark.bubble.fill` (`13.5 pt`, `Theme.accent`)
  - Title: for single question with non-empty `q.title` (and `spec.url == nil`), show `q.title` (otherwise `"Agent asks"`) in `Theme.MacFont.trayTitle` (`13.5 pt` Semibold, `Theme.textPrimary`, `.lineLimit(1)`).
  - `Spacer(minLength: 4)` + `RequestCounter(index: index, total: total)` + when `spec.url == nil`, subtle `arrow.up.left.and.arrow.down.right` (`11 pt`, `22×22`, `.macHover(cornerRadius: 5)`, `.help(Text("Open in full view"))`) to pop open `MacQuestionSheet` if the user wants to read a long prompt comfortably!
- **Prompt / URL body**:
  - Prompt text (choose `q.detail` or `spec.message`, deduplicated against header title): `.system(size: 12.5)`, `Theme.textSecondary`, `.lineLimit(3)` (keeps tray compact; user can click expand icon or `"Other answer…"` for full sheet!).
  - URL elicitation: `Link(destination: url)` in `Theme.MacFont.trayDetail` (`12 pt`).
  - Choice list: `OptionList(question: q, choices: choices, answers: answers)` inside `ViewThatFits(in: .vertical) { list; ScrollView { list }.scrollBounceBehavior(.basedOnSize) }` capped at **`.frame(maxHeight: 220)`** (down from `360`).
- **Action row** (`HStack(spacing: 8)` with `.controlSize(.regular)`):
  - **Left**: If `let custom = spec.custom(for: q)`:
    - Compact inline button `Label("Other answer…", systemImage: "square.and.pencil")` (`.system(size: 12, weight: .medium)`, `Theme.accent`, `.buttonStyle(.pressable(scale: 1))`, `.macHover(cornerRadius: 6)`), opening `MacQuestionSheet` with `initialFocusField: custom.name`!
  - `Spacer(minLength: 8)`
  - **Right**:
    - URL mode: `[ Decline ]` (`.bordered`, `.destructive`) + `[ Done ]` (`.borderedProminent`)
    - Choice mode: `[ Skip ]` (`.bordered`) + `[ Submit ]` (`.borderedProminent`, `.disabled(!answers.hasAnswer)`)

---

## 3. Part B — Redesigned `MacQuestionSheet` (`ios/LeashMac/MacQuestionUI.swift`)

Uses `MacSheetChrome.swift` (`MacSheetHeader`, `MacSheetFooter`, `macSheetRaised()`, `macSheetSunken()`), matching `MacQuotaSheet`, `MacNewSessionSheet`, `MacFolderBrowserSheet`, and `TeamNewThreadSheet`.

### 3.1 Layout Blueprint

```
┌──────────────────────────────────────────────────────────────────────────┐
│  Agent asks                                      [ 1 / 2 answered ]  [×] │
│  Answer 2 questions so the agent can continue                            │
│                                                                          │
│  (Optional quiet context card if spec.message adds non-duplicate info)   │
│                                                                          │
│  ┌────────────────────────────────────────────────────────────────────┐  │
│  │  (1) 组合政策树                                                    │  │
│  │  规则页现有 G08-012 写四个组合机制不新增政策树，G08-007 写两条路线各 │  │
│  │  签一个方案就解锁组合机制。新文件给每个组合加了 10 节点的政策树。     │  │
│  │  怎么处理？                                                         │  │
│  │                                                                    │  │
│  │  ┌──────────────────────────────────────────────────────────────┐  │  │
│  │  │ ●  新树取代旧裁定                                             │  │  │
│  │  │    改写 G08-012 和 G08-007，旧组合机制 意识控制 活人祭祀...   │  │  │
│  │  └──────────────────────────────────────────────────────────────┘  │  │
│  │  ┌──────────────────────────────────────────────────────────────┐  │  │
│  │  │ ○  新树取代旧裁定和旧机制                                     │  │  │
│  │  │    旧四个组合机制也由新树接管                                 │  │  │
│  │  └──────────────────────────────────────────────────────────────┘  │  │
│  │  ┌──────────────────────────────────────────────────────────────┐  │  │
│  │  │ ○  先并存待定                                                 │  │  │
│  │  │    旧裁定不动，新内容整体标待定，等你后面拍板                 │  │  │
│  │  └──────────────────────────────────────────────────────────────┘  │  │
│  │                                                                    │  │
│  │  ┌──────────────────────────────────────────────────────────────┐  │  │
│  │  │ ✎  Other answer (optional)                                   │  │  │
│  │  └──────────────────────────────────────────────────────────────┘  │  │
│  └────────────────────────────────────────────────────────────────────┘  │
│                                                                          │
│  ┌────────────────────────────────────────────────────────────────────┐  │
│  │  (2) 第二层                                           [ Multi ]    │  │
│  │  ...                                                               │  │
│  └────────────────────────────────────────────────────────────────────┘  │
│──────────────────────────────────────────────────────────────────────────│
│  Esc to close · ⌘Return to submit                   [ Skip ]  [ Submit ] │
└──────────────────────────────────────────────────────────────────────────┘
```

### 3.2 Structural & Visual Specs

1. **Sheet Sizing (No Frame-0 Jump, No `540×520` Clamp)**:
   - Width: **`580 pt`** (comfortable measure for Chinese/English multi-line question text and choice details; close sibling to `564 pt`).
   - Height: Same proven pattern as `MacQuotaSheet`:
     - `ScrollView` with `.scrollBounceBehavior(.basedOnSize)` + `.scrollEdgeEffectStyle(.soft, for: .top)`.
     - Compute `estimatedHeight` from `spec.questions` + option counts so Frame 0 opens at the right height; refine via `.onGeometryChange(for: CGFloat.self)` (updating only when `abs(h - contentHeight) > 0.5`), clamped to **`240...600 pt`**.
   - Outer surface: `.frame(width: 580)`, `.fixedSize(horizontal: false, vertical: true)`, `.background(Theme.bgBase)`.
   - Do **NOT** wrap `MacQuestionSheet` in `.sheetDetents(...)` on macOS!
2. **Header Chrome (`MacSheetHeader` + Progress Pill)**:
   - Title: `"Agent asks"` (`Agent 提问`), `.title3.weight(.semibold)`.
   - Subtitle:
     - `spec.questions.count > 1`: `"Answer \(spec.questions.count) questions so the agent can continue"`
     - `spec.questions.count == 1`: `"Choose an option or write a reply to continue"`
   - **Progress Pill** (when `spec.questions.count > 1`, placed cleanly on the trailing side of the header before the close button — extend `MacSheetHeader` with an optional trailing accessory slot or render cleanly in header):
     - `"\(answered)/\(total) answered"` (`.system(size: 11.5, weight: .medium).monospacedDigit()`, `.contentTransition(.numericText())`).
     - Turns `Theme.success` on `Theme.success.opacity(0.11)` capsule once `answered == total`; otherwise `Theme.textSecondary` on `Theme.bgSunken` capsule + `Theme.hairline` stroke.
   - **Close Button (`cancelShortcut: true`)**:
     - Clicking `×` OR pressing `Esc` calls `dismiss()` ONLY — **never `skip()`**! All draft selections/text stay safely in `answers` (`ElicitationAnswers`) so the user can inspect the chat transcript and reopen without losing work.
3. **Optional Top Context Banner (`spec.message`)**:
   - Show `spec.message` in a quiet `Theme.bgSunken` callout card (`padding(.horizontal, 12).padding(.vertical, 9)`, `.macSheetSunken()`, `12.5 pt` `Theme.textSecondary`, `MarkdownView.inline(msg)`) **ONLY** when:
     - `msg` is non-empty after trimming, AND
     - It does NOT duplicate a single question's `q.title` or `q.detail` (case/whitespace-trimmed comparison), AND
     - When `spec.questions.count > 1`, omit if `msg` is just a literal concatenation already covered by every `q.detail` (or keep it concise — simple exact-match dedup for 1-question + showing when non-empty for multi-question if it isn't empty; note: check how `claude-agent-acp` sets `message` — in the screenshot, `spec.message` was NOT shown above `组合政策树` or was short/empty, while `q.detail` held the full question!).
4. **Question Card (`MacQuestionCard`)**:
   - Surface: `Theme.bgRaised` (`.macSheetRaised()`, `.padding(14)`), `VStack(alignment: .leading, spacing: 10)`.
   - **Question Header (TOP — BEFORE OPTIONS!)**:
     - `HStack(alignment: .center, spacing: 8)`:
       - When `spec.questions.count > 1`: `20×20` circular index badge (`"\(index + 1)"`, `.system(size: 11, weight: .semibold).monospacedDigit()`):
         - Answered: `Theme.accent` fill, `.white` ink (or `checkmark` / white number).
         - Unanswered: `Theme.bgSunken` fill + `Theme.hairline` stroke, `Theme.textSecondary` ink.
       - Question Title (`q.title`): `.system(size: 13.5, weight: .semibold)`, `Theme.textPrimary`, `.fixedSize(horizontal: false, vertical: true)`.
       - `Spacer(minLength: 8)`
       - If `.multi`: `"Multi-select"` badge (`.system(size: 11, weight: .medium)`, `Theme.textSecondary`, `padding(.horizontal, 7).padding(.vertical, 2)`, `Theme.bgSunken` capsule + `Theme.hairline` stroke).
     - **Question Prompt / Description (`q.detail`) — IMMEDIATELY UNDER THE TITLE (ABOVE ALL OPTIONS!)**:
       - Shown whenever `let d = q.detail?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty, d != q.title.trimmingCharacters(in: .whitespacesAndNewlines)`.
       - Rendered with `MarkdownView.inline(d)`, `.system(size: 13)`, `Theme.textSecondary`, `.lineSpacing(3)`, `.fixedSize(horizontal: false, vertical: true)`.
       - *(For 1-question elicitations where `q.detail` is nil but `spec.message` is present and distinct from `q.title`, display `spec.message` right here inside the card instead of a separate top card!)*
   - **Choice Cards (`MacQuestionChoiceRow`)** (for `.single` and `.multi`):
     - `VStack(spacing: 6)` of individual selectable cards (no harsh `Form` dividers!):
     - Shape: `RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)` (`8 pt`).
     - Fill & Stroke:
       - Selected: `Theme.bgRaised` + `Theme.accent.opacity(0.09)` overlay, `1.5 px` `Theme.accent.opacity(0.70)` border.
       - Resting: `Theme.bgSunken`, `1 px` `Theme.hairline` border.
       - Hovered (unselected): `Theme.bgSunken` + `Theme.textPrimary.opacity(0.04)` overlay, `1 px` `Theme.textPrimary.opacity(0.14)` border.
     - Content: `HStack(alignment: .firstTextBaseline, spacing: 9)`:
       - Symbol: `multi ? (selected ? "checkmark.square.fill" : "square") : (selected ? "checkmark.circle.fill" : "circle")`, `.system(size: 14)`, `selected ? Theme.accent : Theme.textTertiary`, `.contentTransition(.symbolEffect(.replace))`.
       - `VStack(alignment: .leading, spacing: 2.5)`:
         - `choice.title`: `.system(size: 13, weight: selected ? .semibold : .medium)`, `Theme.textPrimary`, `.fixedSize(horizontal: false, vertical: true)`.
         - `choice.detail` (if non-empty): `.system(size: 12)` (crisp macOS reading size, NOT `10 pt` `.footnote`!), `Theme.textSecondary`, `.lineSpacing(2)`, `.fixedSize(horizontal: false, vertical: true)`.
       - `Spacer(minLength: 0)`
     - Padding: `.padding(.horizontal, 11).padding(.vertical, 9)`.
     - `.buttonStyle(.pressable(scale: 0.99))`, `.onHover`, `.animation(Motion.quick, value: selected)`, `.animation(Motion.quick, value: hovered)`.
   - **Custom "Other answer" Input (`spec.custom(for: q)`)**:
     - Visually separated below the preset choices (`padding(.top, 2)`):
     - Sunken box (`.macSheetSunken(stroke: isFocused || hasText ? Theme.accent.opacity(0.65) : Theme.hairline)`):
       - `HStack(alignment: .top, spacing: 8)`:
         - `Image(systemName: "square.and.pencil")` (`12.5 pt`, `hasText || isFocused ? Theme.accent : Theme.textTertiary`, `.padding(.top, 2)`).
         - `TextField("Other answer (optional)", text: textBinding(c), prompt: Text("Other answer (optional)"), axis: .vertical)` (`.labelsHidden()`, `.textFieldStyle(.plain)`, `.font(.system(size: 13))`, `.lineLimit(1...4)`, `.focused($focusedField, equals: c.name)`).
         - Clear `xmark.circle.fill` button when `!currentText.isEmpty`.
       - `.padding(.horizontal, 10).padding(.vertical, 8)`.
   - **Non-choice fields (`.text`, `.number`, `.bool`)**:
     - `.text`: Multi-line sunken `TextField` (`axis: .vertical`, `.lineLimit(3...6)`, `13 pt`, `.macSheetSunken` with focus ring, `.focused($focusedField, equals: q.name)`).
     - `.number`: Single-line sunken `TextField` (`13 pt`, `.monospacedDigit()`, `.macSheetSunken` with focus ring, `.focused($focusedField, equals: q.name)`).
     - `.bool`: Clean horizontal `Toggle` row (`.toggleStyle(.switch)`).
5. **Footer & Keyboard Shortcuts (`MacSheetFooter`)**:
   - Left: `Text("Esc to close · ⌘Return to submit")` (`Theme.MacFont.meta` = `11.5 pt`, `Theme.textTertiary`).
   - Right:
     - `Button("Skip", action: skip)` — `.buttonStyle(.glass)`, `.controlSize(.large)` (explicit decline, NO `Esc` shortcut!).
     - `Button("Submit", action: submit)` — `.buttonStyle(.glassProminent)`, `.controlSize(.large)`, `.keyboardShortcut(.return, modifiers: .command)`, `.disabled(!answers.canSubmit(spec))`.
   - Note: Why `⌘Return` instead of bare `Return` for Submit? Because the sheet contains multi-line `TextField(..., axis: .vertical)` fields (`Other answer`, `.text`), where bare `Return` inserts a newline or edits text; `⌘Return` works reliably from ANY focused field or choice card without accidentally submitting mid-sentence!
   - Also support `initialFocusField: String?` via `.task { if let f = initialFocusField { focusedField = f } }` so clicking `"Other answer…"` in the inline tray puts the cursor straight into that text box.

---

## 4. Helper Additions on `ElicitationAnswers` (`ios/Leash/Views/PendingCard.swift`)

Add clean, non-breaking helpers on `ElicitationAnswers` (available to both iOS and macOS without changing any existing behavior):
- `func isAnswered(_ q: ElicitationSpec.Field, in spec: ElicitationSpec) -> Bool`:
  - Checks whether `q` has a selected choice, non-whitespace text, number, explicit bool, OR non-whitespace text in `spec.custom(for: q)`.
- `func answeredCount(in spec: ElicitationSpec) -> Int`:
  - Count of `spec.questions` where `isAnswered($0, in: spec)` is true.
- `func canSubmit(_ spec: ElicitationSpec) -> Bool`:
  - `hasAnswer || spec.fields.contains { $0.defaultValue != nil && !($0.defaultValue?.isNull ?? true) } || spec.questions.allSatisfy { if case .bool = $0.kind { return true }; return false }`.

Make the following shared tray helpers in `PendingCard.swift` internal (instead of `private`) so `MacQuestionUI.swift` can reuse them cleanly without duplication:
- `RequestSwap`, `RequestCounter`, `SubagentAttribution`, `OptionList`, `View.swapped(as:with:)`, `View.requestTrayShell(key:)` (or add an optional `padding` parameter to `requestTrayShell` / call `.macDockedCard().animation(Motion.layout, value: key)` directly in `MacQuestionTray`).

---

## 5. Localization (`ios/Leash/Localizable.xcstrings`)

Add `zh-Hans` translations for all new user-facing strings (reusing existing keys `"Agent asks"`, `"Skip"`, `"Submit"`, `"Answer…"`, `"Other answer…"`, `"Other answer (optional)"`, `"1 question"`, `"%lld questions"`, `"Decline"`, `"Done"`):

| English Key | `zh-Hans` |
|---|---|
| `%lld/%lld answered` | `已答 %1$lld / %2$lld` |
| `Answer %lld questions so the agent can continue` | `回答以下 %lld 个问题后 Agent 将继续执行` |
| `Choose an option or write a reply to continue` | `选择方案或填写回复以继续` |
| `Continue…` | `继续回答…` |
| `Esc to close · ⌘Return to submit` | `Esc 暂存关闭 · ⌘Return 提交` |
| `Multi-select` | `多选` |
| `Open in full view` | `展开完整视图` |

---

## 6. Files to Create / Modify

| File | Action | Summary |
|---|---|---|
| `ios/LeashMac/MacQuestionUI.swift` | **Create** | `MacQuestionTray` (compact 1–2 line docked action bar when `!spec.fitsTray`, tightened inline tray when `spec.fitsTray`) + `MacQuestionSheet` (`580 pt` flat Mac sheet with question-first cards, selectable choice cards, sunken Other input, progress pill, safe `Esc` close, `⌘Return` submit). |
| `ios/LeashMac/MacSheetChrome.swift` | **Modify** | Optional trailing accessory parameter on `MacSheetHeader` (default `EmptyView`, zero breaking changes to existing callers) so `MacQuestionSheet` can place its `answered` pill cleanly beside the close button. |
| `ios/Leash/Views/PendingCard.swift` | **Modify** | Route `QuestionTray.body` to `MacQuestionTray` under `#if os(macOS)` (keeping `#else` iOS `QuestionTray` & `QuestionSheet` 100% untouched); add `isAnswered`, `answeredCount`, `canSubmit` on `ElicitationAnswers`; open visibility of `SubagentAttribution`, `RequestCounter`, `OptionList`, `RequestSwap`, `swapped(as:with:)`. |
| `ios/Leash/Localizable.xcstrings` | **Modify** | Add `zh-Hans` entries for the 7 new strings in Section 5. |

*(Note: `Leash.xcodeproj` uses `PBXFileSystemSynchronizedRootGroup`, so `ios/LeashMac/MacQuestionUI.swift` is automatically included in the `LeashMac` target without editing `project.pbxproj`.)*

---

## 7. Acceptance Checklist (for `agy` Verification)

- [ ] Both `LeashMac` (macOS) and `Leash` (iOS) compile cleanly with zero new warnings; iOS `QuestionTray` and `QuestionSheet` are 100% unchanged.
- [ ] **Compact Docked Tray (`!spec.fitsTray`)**: Multi-question or non-tray prompts sit as a crisp ~62–84 pt docked Liquid Glass bar above the composer showing question count, dot-joined titles, and `.controlSize(.regular)` `Skip` / `Answer…` buttons — NEVER ballooning to 360+ pt.
- [ ] **Inline Docked Tray (`spec.fitsTray`)**: Desktop-proportioned (`12 pt` padding, `maxHeight: 220`, `.controlSize(.regular)` buttons, `"Other answer…"` integrated on the leading edge of the action row and opening the sheet focused on the custom text box).
- [ ] **`MacQuestionSheet`**:
  - Matches `MacQuotaSheet` / `MacNewSessionSheet` / `TeamNewThreadSheet` flat chrome (`580 pt` wide, `Theme.bgBase`, `Theme.bgRaised` question cards, `Theme.bgSunken` choice cards & inputs, `.glass` / `.glassProminent` footer).
  - **Correct reading order**: Question title (`q.title`) + full question description (`q.detail`) appear ABOVE the options — never buried in a grey footer below options.
  - Choice cards have crisp `13 pt` titles, `12 pt` descriptions, hover highlight, and accent selection ring; `"Other answer (optional)"` is a distinct sunken text box with focus border.
  - Multi-question numbered badges light up as questions are answered; header shows `已答 X / Y`; `Esc` / `×` closes WITHOUT declining and preserves draft answers; `Skip` explicitly declines; `⌘Return` submits.
- [ ] All new strings have accurate `zh-Hans` entries in `Localizable.xcstrings`.
