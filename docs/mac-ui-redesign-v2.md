# Leash macOS UI Redesign v2: Liquid Glass Floating Chrome + Team Thread Unification

> **Handoff target**: Claude Code (`feat/mac-glass-and-thread-unification`, branched from `main` @ `36886fb`)
> **Return to**: `agy` for Xcode build (`LeashMac` + `Leash` iOS), bridge test run, and visual/code QA.
> **Hard invariant**: **iOS, watchOS, and Live Activity must remain visually and behaviorally unchanged.** Gate all shared-file changes under `#if os(macOS)`.

---

## 1. Design Principle: Crisp Content Layer + Liquid Glass Floating Chrome

Following Apple's macOS 26 HIG layering model:
- **Content Layer stays 100% crisp solid** (DO NOT regress what v1 fixed):
  - Pure `#FFFFFF` (Light) / `#13151B` (Dark) `Theme.macCanvas` behind transcripts (both standalone `ChatView` AND `TeamThreadView`).
  - Crisp `15 pt + MacTextScale` reading typography, high-contrast inks (`textTertiary` ≥ 4.7:1 WCAG AA), left-aligned `MacPromptCard`, single-line collapsed `ActivityRow`, `36 pt` `ChangesRow`, crisp code blocks & tables, compact merged-folder sidebar with promoted `Working` section.
- **Floating Control Layer restores macOS 26 Liquid Glass** while keeping v1's desktop 2-zone ergonomics and readable `12–14.5 pt` typography:
  - The floating **2-zone Desktop Composer Card** (both `ChatView` and `TeamThreadView`) uses Liquid Glass instead of a flat opaque rectangle — keeping the unified desktop card layout (multi-line input on top + integrated bottom control bar; **do NOT bring back** the mobile `26 pt` single-line pill or detached floating `chipRow`).
  - **Docked Trays** above the composer (`ApprovalTray`, `QuestionTray`, `QueueTray`, `SideQuestionTray`, `SubagentsTray`, `CommandPalette`, plus `TeamApprovalCard` / `TeamPromptCard` / `inlineHandOverBanner` when docked in `TeamThreadView`) sit inside `GlassEffectContainer(spacing: 8)` with Liquid Glass materialize transitions and crisp `12–13.5 pt` macOS typography.
  - The centered **Scroll-to-Bottom `jumpButton`** (both `ChatView` and `TeamThreadView`) uses interactive circular Liquid Glass.

---

## 2. Part A — Restoring Liquid Glass to macOS Floating Chrome

### 2.1 Radius & Surface Tokens (`ios/Leash/Theme/Theme.swift`)
Update macOS floating chrome radii slightly so Liquid Glass refracts cleanly around desktop cards without looking like a giant mobile pill:
- `Theme.Radius.composer`: `14` → **`16`** (macOS)
- `Theme.Radius.tray`: `12` → **`14`** (macOS)
- Keep content radii crisp and tight (`bubble = 10`, `card = 10`, `row = 8`, `inset = 8`).

Update `macDockedCard()` in `Theme.swift`:
```swift
#if os(macOS)
extension View {
    /// Floating tray docked above the Mac composer: macOS 26 Liquid Glass with a subtle edge stroke for crispness on
    /// pure white light-mode canvases.
    func macDockedCard(tint: Color = .clear, border: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.tray, style: .continuous)
        return self
            .clipShape(shape)
            .glassEffect(.regular.tint(tint), in: .rect(cornerRadius: Theme.Radius.tray))
            .overlay {
                if let border {
                    shape.strokeBorder(border, lineWidth: 1).allowsHitTesting(false)
                }
            }
    }
}
#endif
```
*(Keep `macCardBg` / `macCardBorder` tokens in `Theme.swift` for non-floating content elements such as `AnswerView`/`MacPromptCard` hover copy buttons and `MarkdownTable`.)*

### 2.2 `ChatView.swift` Floating Chrome (macOS)
1. **Wrap `macDock` in `GlassEffectContainer(spacing: 8)`**:
   - Restore `.glassEffectID(...)` and `.glassEffectTransition(.materialize)` on the docked trays (`tray`, `subagents`, `btw`, `queue`, `commands`) and `"slab"` on `macComposer` so trays morph/materialize seamlessly with the composer glass!
2. **`macComposer` Liquid Glass Shell**:
   - Keep the exact 2-zone desktop structure (`macComposerBanners`, `macComposerField` at `14.5 pt + zoom`, `macComposerBar` at `36 pt` with `12 pt` controls & `30×30` rounded-square action button).
   - Replace the solid `.background { macComposerShape.fill(Theme.macCardBg) ... }` + drop shadow with:
     ```swift
     .glassEffect(.regular.tint(macComposerTint), in: .rect(cornerRadius: Theme.Radius.composer))
     .glassEffectID("slab", in: glassNS)
     .overlay {
         if composerFocused {
             macComposerShape.strokeBorder(macComposerFocusBorder, lineWidth: 1.5).allowsHitTesting(false)
         }
     }
     ```
   - `macComposerTint`:
     - Shell mode (`!`): `Theme.shell.opacity(0.14)`
     - Side question (`/btw`): `Theme.accent.opacity(0.12)`
     - Normal: `.clear` (clean neutral Liquid Glass)
   - `macComposerFocusBorder`: `isShell ? Theme.shell.opacity(0.65) : Theme.accent.opacity(0.55)` (gives crisp desktop focus feedback without heavy solid borders at rest).
3. **`jumpButton` (macOS)**:
   - Restore `.glassEffect(.regular.interactive(), in: .circle)` at `34×34`, centered at `.overlay(alignment: .bottom)`:
     ```swift
     Image(systemName: "arrow.down")
         .font(.system(size: 13, weight: .semibold))
         .foregroundStyle(Theme.textPrimary)
         .frame(width: 34, height: 34)
     ```
     with `.buttonStyle(.plain)` + `.glassEffect(.regular.interactive(), in: .circle)`.
4. **Docked Trays (`PendingCard.swift`, `QueueTray.swift`, `SideQuestionTray.swift`, `SubagentViews.swift`, `CommandPalette.swift`)**:
   - All of them already call `.macDockedCard()` on macOS — updating `macDockedCard()` automatically upgrades every tray to Liquid Glass while keeping the readable `13.5 pt` / `13 pt` / `12 pt` macOS typography!
   - Double-check `PendingCard.swift` `requestTrayShell`: `.clipShape(.rect(cornerRadius: Theme.Radius.tray))` is already inside `macDockedCard()`, so avoid redundant clipping if unnecessary.

---

## 3. Part B — Unify `TeamThreadView` with Regular `ChatView` (macOS)

Currently `TeamThreadView` (`ios/LeashMac/TeamThread.swift`) was left on the pre-redesign style (lavender `SpaceBackground`, right-aligned user bubbles, `10 pt` `.caption`/`.caption2` labels, 1-line pill composer, no zoom re-measure). Unify it completely with `ChatView`:

### 3.1 Crisp Canvas & Top Bar (`TeamView.swift` & `TeamThread.swift`)
1. **Canvas**:
   - In `TeamView.swift`: when `showingThread` is true, use `Theme.macCanvas.ignoresSafeArea()` as the background (instead of `SpaceBackground()`), so reading a Team thread has the exact same razor-sharp white `#FFFFFF` / dark `#13151B` canvas as regular `ChatView`. (Keep `SpaceBackground()` on the Team board/schedules view if desired.)
2. **Top `batonAndModeBar`**:
   - Give it a crisp `1 px` `Theme.macHairline` top hairline under the window titlebar and bottom `1 px` `Theme.macHairline` separator (replacing default `Divider()`), on `Theme.macCanvas`.
   - Upgrade tiny `10 pt` `.caption`/`.caption2` labels inside `batonAndModeBar` & `batonChip`:
     - Agent chip name: `12 pt` Medium/Semibold (not `.caption` 10 pt)
     - Status text (`Paused`, `Writing note…`): `11 pt` Regular
     - `Hand Over`, `Return to …`, `Live` / `Timeline` toggle buttons: `12 pt` Medium, `height: 26`, crisp hover state (`.macHover`), subtle border.

### 3.2 Shared Left-Aligned Transcript & `MacTranscriptList` Integration (`TeamThread.swift` & `EntryViews.swift`)
1. **Share `MacPromptCard`**:
   - Change `MacPromptCard` in `ios/Leash/Views/EntryViews.swift` from `private struct` to `struct` (inside `#if os(macOS)`).
   - In `TeamThreadView.entry(_:_:)` for `case .you(let text, let files, let imageCount)`:
     - Replace the right-aligned bubble (`Spacer(minLength: 48)` + `Theme.bgSunken`) with the **same left-aligned vertical rail as `ChatView`**:
       - Above the card (if `!files.isEmpty` or `imageCount > 0`): left-aligned `FileChip`s (`ForEach(files)`) and, if `imageCount > 0`, a clean compact image attachment pill (`photo` icon + `"\(imageCount) image(s)"` in `12 pt` Medium on `Theme.macSunkenBg` with `1 px Theme.macSunkenBorder`) — or if images are saved as uploaded file refs, render via `FileChip` / `TranscriptImage`! (See Section 4.3 below for exact representation.)
       - Prompt text (when `!text.isEmpty`): `MacPromptCard(text: text)`!
     - Give `.you` rows inter-turn top spacing (`padding(.top, isFirst ? 0 : 20)`), matching `ChatView`'s `30 pt` chapter rhythm!
2. **Align `nativeTimeline` with `ChatView.macScrollArea`**:
   - Track `@State private var detailWidth: CGFloat = 800` and `private var sideMargin: CGFloat { detailWidth < 560 ? 16 : 24 }` via `.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detailWidth = $0 }`.
   - Pass `layoutVersion: MacTextScale.shared.step` to `MacTranscriptList` so `⌘=` / `⌘-` / `⌘0` immediately re-measures and resizes every row in the thread!
   - Match spacing & insets:
     - Row wrapper: `.padding(.horizontal, sideMargin)`, `.frame(maxWidth: Theme.readingWidth)`, `.frame(maxWidth: .infinity)`, `.padding(.bottom, 10)`
     - Insets: `EdgeInsets(top: geo.safeAreaInsets.top + 16, leading: 0, bottom: geo.safeAreaInsets.bottom + 6, trailing: 0)`
   - Add the centered Liquid Glass `jumpButton` (`.overlay(alignment: .bottom)`) when `!timelinePinned`, bumping `timelineTick += 1` + setting `timelinePinned = true` on click — identical to `ChatView`!
   - Also keep `swiftUITimeline` fallback aligned with `sideMargin`, `spacing: 10`, `Theme.readingWidth`.
3. **Typography & Hover Copy in `TeamThreadView` Entries**:
   - **Agent entry (`case .agent`)**:
     - Header: `AgentIcon(size: 16)` + agent name in `13.5 pt` Semibold (`Theme.textPrimary`), `"Handoff note"` badge in `11.5 pt` Medium, timestamp in `11.5 pt` (`Theme.textTertiary`).
     - Body: `MarkdownView(text: text)` aligned flush with the left rail (or clean `22 pt` indent under agent name; keep consistent with `MacPromptCard` — flush left or clean subtle indent; flush left matches `ChatView` best and maximizes line width in `7:8` portrait windows!).
     - Handoff note card: crisp `Theme.macSunkenBg` (`#F7F8FA` / `#161820`), `1 px` `aura.opacity(0.35)` border, `3 pt` leading aura bar, `cornerRadius: Theme.Radius.card` (`10 pt`), `padding(14)`.
     - Work summary (`Worked 2m · 6 tool calls`): `12 pt` (`Theme.MacFont.activityDetail`), `Theme.textTertiary`.
     - Add unobtrusive hover Copy button (`.overlay(alignment: .bottomTrailing)` inside bounds, matching `AnswerView`).
   - **`handoffBridge`**:
     - Agent pills: `12 pt` Semibold; badge & timestamp: `11.5 pt`; question text: `13 pt` (`Theme.textPrimary`).
   - **`round` / `event` / `problem` / `writingRow`**:
     - Upgrade from `.caption`/`.caption2` (`10 pt`) to **`12 pt`** (`Theme.MacFont.activityDetail` / `Theme.MacFont.meta`).
   - **`TeamWorkingRow`**:
     - Title (`"{name} is working…"`): `13 pt` Semibold; timer: `11.5 pt` mono; `"Inspect Live →"`: `12 pt` Semibold; live command line: `12 pt` mono (`Theme.MacFont.stepMono`); card surface `Theme.macSunkenBg` + `1 px` `aura.opacity(0.35)` border.
   - **`TeamApprovalCard` & `TeamPromptCard`** (when docked inside `TeamThreadView`):
     - Use `.macDockedCard(border: Theme.attention.opacity(0.45))` (Liquid Glass!) inside the `GlassEffectContainer`, and bump fonts from `.callout`/`.caption` (`12/10 pt`) to `13 pt` Semibold title / `12 pt` Regular detail! (When displayed on the Team board's Needs You rail outside the thread, keep a crisp card surface or `macDockedCard` cleanly.)

---

## 4. Part C — Unified Thread Composer + `⇧Enter` Newline + `⌘V` Image & File Paste

### 4.1 Unified 2-Zone Liquid Glass Composer (`TeamThreadView`)
Replace `composerArea` / `composerBar` in `ios/LeashMac/TeamThread.swift` with the exact same 2-zone Liquid Glass Desktop Composer Card architecture as `ChatView.macComposer`:

```
┌────────────────────────────────────────────────────────────────────┐
│  [Hand-Over banner / error line / attachment thumbnails & files]   │
│  给 Claude 发消息…                                                  │  ← 14.5pt (+zoom), lineLimit 1...10, minHeight 42
│  [+]  [⇄ 移交 ⌄]                                      [↑] / [移交 →] │  ← 36pt bar, 12pt controls, 30×30 action btn
└────────────────────────────────────────────────────────────────────┘
```

- **Outer container**: `GlassEffectContainer(spacing: 8)` wrapping docked `TeamApprovalCard`, `TeamPromptCard`s, and the unified composer card (`cornerRadius: Theme.Radius.composer` = `16`, `.glassEffect(.regular.tint(composerTint), in: .rect(cornerRadius: 16))`, `.glassEffectID("thread-slab", in: glassNS)`), with `.padding(.horizontal, sideMargin).padding(.top, 8).padding(.bottom, 14)` and `.frame(maxWidth: Theme.readingWidth).frame(maxWidth: .infinity)`.
- **Tint & Focus Border**:
  - In Hand-Over mode (`handOverTarget != nil`): `composerTint = Theme.accent.opacity(0.10)`, inline hand-over header strip docked cleanly inside the top of the composer card (or as a `.glassEffectID("handover", in: glassNS)` Liquid Glass tray right above it).
  - When `composerFocused`: subtle `1.5 px` `Theme.accent.opacity(0.55)` stroke border.
- **Zone 1 (Top — Conditional Banners & Attachments)**:
  - Error line (`composerError` / `handOverError` with dismiss `×`, `12 pt` Medium).
  - Attachment strip (identical to `ChatView.macAttachmentStrip`): `48×48` image thumbnails with remove `×` button + `ComposerFileChip` (`44 pt` height) with upload spinner and remove `×`.
- **Zone 2 (Middle — Multi-line Text Input)**:
  - `TextField("Message", text: $draft, prompt: ..., axis: .vertical)`
  - `.lineLimit(1...10)`, `.font(Theme.MacFont.composer)`, `.lineSpacing(4)`, `.textFieldStyle(.plain)`
  - `.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)`, `.frame(maxWidth: .infinity, minHeight: 42, alignment: .topLeading)`
  - Background click-to-focus (`Color.clear.contentShape(Rectangle()).onTapGesture { if composerEnabled { composerFocused = true } }`).
  - `.onSubmit { submit(t, target: targetID, isHandOver: isHandOver); composerFocused = true }`
  - `.onKeyPress(.return, phases: .down)` handling `⌘Return` → submit!
- **Zone 3 (Bottom — Integrated `36 pt` Control Bar)**:
  - **Left**:
    - **`+` Attach Menu** (`28×28` hover button, `14 pt` `plus`):
      - `Photo Library` (when target agent supports `imageInput`) → `.photosPicker(isPresented: $showPhotoPicker, selection: $pickerItems, maxSelectionCount: 4, matching: .images)`
      - `Choose Files` → `.fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true)`
    - **Hand-Over Menu** (when `!isHandOver`): compact `28 pt` hover button (`arrow.triangle.swap` + `"Hand Over"` or icon + chevron, `12 pt` Medium), opening the member list to enter inline Hand-Over Mode.
  - **Right**:
    - Target indicator (subtle `AgentIcon(size: 13)` + `targetName` in `11.5 pt` `Theme.textTertiary`, so you always know who receives the message).
    - **Primary Action Button**:
      - Normal send: `30×30` rounded-square (`cornerRadius: 8`), `Theme.accent` fill when `canSubmit`, `Theme.macHoverBg` when disabled; `ProgressView` while `uploading`.
      - Hand-Over mode: compact `30 pt`-tall rounded-rect/capsule `Theme.accent` button (`"Hand Over →"`, `12 pt` Semibold).

### 4.2 Keyboard Shortcuts & `⌘V` Paste (`TeamThreadView`)
- Attach `.composerKeys(focused: composerFocused && composerEnabled, pastes: true) { takePasted($0, targetAgent: targetID) }` at the **outer `TeamThreadView` body** (same placement as `ChatView.swift:69`, NOT buried inside a conditionally mounted subview!).
- Verify **both** behaviors work identically to `ChatView`:
  1. **`Return`**: submits message (respecting IME composition via `.onSubmit`).
  2. **`⇧Return` and `⌥Return`**: inserts a newline in place via `ComposerKeyMonitor` (`editor.insertNewlineIgnoringFieldEditor(nil)`), respecting IME `hasMarkedText()`.
  3. **`⌘Return`**: submits message via `.onKeyPress(.return, phases: .down)`.
  4. **`⌘V` with files or images on clipboard**:
     - Finder files (`.files(urls)`) → `PendingFile.load(.success(urls))`, validates 25 MB cap and appends to `files` (errors shown in composer error line).
     - Clipboard image (`.image(data)`) → if target agent supports `imageInput` (`model.agent(targetID)?.imageInput ?? model.imageInput`), converts via `ImageTools.jpeg(data)` and appends to `images`; otherwise converts via `ImageTools.png(data)` and appends as `PendingFile(name: "pasted-image.png", data: png)` to `files`.
     - Plain text paste passes through to the `NSTextView` field editor untouched.
- Note: When `mode` is `.session(...)` (viewing an embedded `ChatView`), `TeamThreadView`'s own `composerFocused` is false so `ChatView`'s `ComposerKeyMonitor` handles keys without conflict.

### 4.3 End-to-End Attachment & Image Pipeline (Swift + Bridge)

#### A. Swift Upload Helper (`ios/Leash/Views/Attachments.swift`)
Add a session-optional upload overload on `AppModel` (reusing `bridge/upload`, which already accepts `sessionId || "misc"` in `bridge/src/hub.mjs:1458`):
```swift
/// Stores a picked file on an agent's host (for a standalone conversation or a Team thread).
func upload(_ f: PendingFile, agent: String, sessionId: String?) async throws -> JSON {
    guard f.size <= Self.maxUpload else {
        throw BridgeError(code: Self.fileTooLarge, message: String(localized: "\(f.name) is larger than 25 MB"))
    }
    var params: [String: JSON] = [
        "name": .string(f.name),
        "data": .string(f.data.base64EncodedString()),
        "agent": .string(agent),
    ]
    if let sessionId, !sessionId.isEmpty { params["sessionId"] = .string(sessionId) }
    let r = try await link.call("bridge/upload", .object(params), timeout: 300)
    guard let uri = r["uri"]?.string else { throw BridgeError(code: -3, message: String(localized: "Upload failed")) }
    var b: [String: JSON] = ["type": "resource_link", "uri": .string(uri), "name": .string(r["name"]?.string ?? f.name), "size": JSON(f.size)]
    if let m = r["mimeType"]?.string { b["mimeType"] = .string(m) }
    return .object(b)
}
```
Existing `upload(_ f: PendingFile, to s: ChatStore)` delegates directly to `upload(f, agent: s.agent, sessionId: s.sessionId)`.

#### B. Bridge Support (`bridge/src/team.mjs`)
1. Update `#prompt(t, agent, content)` to accept either a `string` (wrapped as `[{ type: 'text', text: content }]`) or a pre-built ACP `prompt` block array (`Array.isArray(content) ? content : [{ type: 'text', text: content }]`).
2. Update `send({ threadId, text = '', images = [], attachments = [] })`:
   - Build normalized `words = String(text ?? '').trim()`, `imgs = Array.isArray(images) ? images : []`, `atts = Array.isArray(attachments) ? attachments : []`.
   - Allow sending if `words || imgs.length || atts.length` (otherwise throw `RpcError(-32602, 'text or attachment required')`).
   - Build ACP prompt blocks:
     - If `words`: `{ type: 'text', text: words }`
     - For each `img` in `imgs` (validate `typeof img?.data === 'string' && img.data`): `{ type: 'image', mimeType: String(img.mimeType || 'image/jpeg'), data: img.data }`
     - For each `att` in `atts` (validate `att?.type === 'resource_link' && typeof att?.uri === 'string'`): pass through `{ type: 'resource_link', uri: att.uri, name: att.name, ...(att.mimeType ? { mimeType: att.mimeType } : {}), ...(att.size != null ? { size: att.size } : {}) }`.
   - Record lightweight entry on `t.entries` (NEVER persist raw base64 images in `team.json`!):
     ```js
     const files = atts.map(a => ({ name: String(a.name || ''), uri: String(a.uri || ''), ...(a.size != null ? { size: a.size } : {}) }));
     this.#entry(t, 'you', {
       text: clip(words),
       ...(files.length ? { files } : {}),
       ...(imgs.length ? { images: imgs.length } : {}),
     });
     ```
   - Send `this.#prompt(t, t.holder, blocks)`.
3. Update `handOver({ threadId, to, question = '', cwd, fresh = false, images = [], attachments = [] })` + `#give`:
   - If `images` or `attachments` are passed with a hand-over, attach those extra blocks onto `#give`'s prompt to `to` right after the `packet(...)` text block (and store `files` / `images` count on the handoff entry if present, or pass cleanly through `t.handoff` so they survive note-writing!).
   - Keep `images` / `attachments` optional and default `[]` so all existing callers and tests stay 100% compatible.
4. Add tests in `bridge/test/team.test.mjs`:
   - `team/send` with text + image block + resource_link attachment forwards all 3 blocks to `hub.prompt`, records `files` + `images: 1` on the `you` entry without storing base64 in persisted state.
   - `team/send` with attachment-only (empty `text`) succeeds; `team/send` with empty `text` and no attachments rejects with `-32602`.

#### C. `TeamModel.swift` Updates
1. Update `TeamEntry.Kind`:
   ```swift
   case you(String, files: [FileRef] = [], imageCount: Int = 0)
   ```
   Decode in `TeamModel.entryKind(_:)`:
   ```swift
   case "you":
       let files = (e["files"]?.array ?? []).compactMap { FileRef(block: $0) }
       let imageCount = e["images"]?.int ?? 0
       return .you(e["text"]?.string ?? "", files: files, imageCount: imageCount)
   ```
2. Update `TeamModel.send`:
   ```swift
   func send(_ text: String, images: [Data] = [], attachments: [JSON] = [], in id: String) async throws {
       let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
       guard !t.isEmpty || !images.isEmpty || !attachments.isEmpty else { return }
       guard !isSample else { sampleSend(t, files: attachments.compactMap(FileRef.init(block:)), imageCount: images.count, in: id); return }
       var p: [String: JSON] = ["threadId": .string(id), "text": .string(t)]
       if !images.isEmpty {
           p["images"] = .array(images.map { ["mimeType": "image/jpeg", "data": .string($0.base64EncodedString())] })
       }
       if !attachments.isEmpty {
           p["attachments"] = .array(attachments)
       }
       _ = try await app.teamCall("team/send", p)
   }
   ```
3. Update `TeamModel.handOver` similarly to accept optional `images: [Data] = [], attachments: [JSON] = []` and forward them when non-empty.
4. In `TeamThreadView.submit`:
   - If `files` is non-empty, set `uploading = true`, upload each `PendingFile` via `model.upload(f, agent: target, sessionId: t.sessions[target] ?? t.id)` before calling `team.send` / `team.handOver`.
   - Keep `draft`, `images`, and `files` intact (and show error in the composer error line) if upload or RPC fails; clear them on success.
   - Ensure `TeamThreadView` provides `.environment(\.embedAgent, t.holder ?? "agy")` and `.environment(\.transcriptSession, t.holder.flatMap { t.sessions[$0] })` on its timeline so clicking a `FileChip` opens `FileViewer` seamlessly!

---

## 5. Files to Modify

| File | Summary of Changes |
|---|---|
| `ios/Leash/Theme/Theme.swift` | Mac `Radius.composer = 16`, `Radius.tray = 14`; update `macDockedCard(tint:border:)` to Liquid Glass (`.glassEffect(.regular.tint(tint), in: .rect(cornerRadius: Theme.Radius.tray))`). |
| `ios/Leash/Views/ChatView.swift` | Wrap `macDock` in `GlassEffectContainer(spacing: 8)` with `.glassEffectID`/`.materialize` on trays & composer; upgrade `macComposer` shell to Liquid Glass + subtle focus ring; restore circular Liquid Glass on `jumpButton`. |
| `ios/Leash/Views/EntryViews.swift` | Make `MacPromptCard` internal (`struct MacPromptCard`) so `TeamThreadView` reuses the exact same component. |
| `ios/Leash/Views/Attachments.swift` | Add `AppModel.upload(_ f: PendingFile, agent: String, sessionId: String?) async throws -> JSON` overload. |
| `ios/LeashMac/TeamView.swift` | Use `Theme.macCanvas` behind `TeamThreadView` when `showingThread` is true; update `TeamApprovalCard` and `TeamPromptCard` typography (`13 pt` / `12 pt`) and support docked Liquid Glass (`docked: Bool = false` or `.macDockedCard`). |
| `ios/LeashMac/TeamThread.swift` | Full unification with `ChatView`: crisp canvas & hairline baton bar, `12–13.5 pt` typography, `MacPromptCard` for `.you` entries with left-aligned `FileChip`s & image badge, hover Copy on agent entries, `MacTranscriptList` with `layoutVersion: MacTextScale.shared.step` + responsive `sideMargin` + centered Liquid Glass `jumpButton`, unified 2-zone Liquid Glass composer card with `+` photo/file picker, `⇧Enter` newline, `⌘Enter` send, and `⌘V` image/file paste. |
| `ios/LeashMac/TeamModel.swift` | Extend `TeamEntry.Kind.you` with `files: [FileRef] = []`, `imageCount: Int = 0`; decode from bridge JSON; extend `send` and `handOver` with optional `images` and `attachments`. |
| `bridge/src/team.mjs` | Extend `#prompt`, `send`, and `handOver`/`#give` to accept and forward `images` and `attachments` ACP blocks and persist lightweight `files` + `images` count on timeline entries. |
| `bridge/test/team.test.mjs` | Add unit tests for `team/send` with images & attachments, attachment-only send, and empty rejection. |

---

## 6. Acceptance Checklist (for `agy` Verification)

- [ ] `LeashMac` and `Leash` (iOS) both compile cleanly with zero new warnings; iOS UI is 100% unchanged.
- [ ] `bridge` tests (`node --test bridge/test/team.test.mjs`) pass, including new image/attachment tests.
- [ ] **Liquid Glass Floating Chrome**: In both `ChatView` and `TeamThreadView`, the 2-zone desktop composer card, docked trays, and centered `jumpButton` use macOS 26 Liquid Glass inside `GlassEffectContainer`, while transcript canvas & prose remain 100% crisp solid (`#FFFFFF` / `#13151B`).
- [ ] **Thread Visual Parity**: `TeamThreadView` matches `ChatView` in canvas, `15 pt + zoom` typography, `⌘=`/`⌘-`/`⌘0` height re-measurement, responsive `24/16 pt` margins, left-aligned `MacPromptCard`, hover copy, and 2-zone composer layout.
- [ ] **Thread Keyboard & Attachments**:
  - `Return` sends, `⇧Return` / `⌥Return` inserts newline (respecting IME), `⌘Return` sends.
  - `⌘V` pastes Finder files and clipboard screenshots into the attachment strip; `+` menu supports Photo Library and Choose Files.
  - Sending images/files in a thread uploads files to the target agent's host, forwards blocks to the agent's session, and displays attached `FileChip`s / image count in the thread timeline.
