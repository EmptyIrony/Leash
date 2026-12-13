#if os(iOS)
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import ImageIO

/// Pre-decoded composer image attachment: keeps full JPEG bytes for sending and a small display thumbnail decoded once
/// off the main actor so typing in the composer never re-decodes JPEGs per keystroke.
struct IOSDraftImage: Identifiable, Equatable {
    let id = UUID()
    let data: Data
    let thumbnail: UIImage?

    static func == (lhs: IOSDraftImage, rhs: IOSDraftImage) -> Bool {
        lhs.id == rhs.id && lhs.data == rhs.data
    }

    nonisolated static func make(from raw: Data) -> IOSDraftImage? {
        guard let jpeg = ImageTools.jpeg(raw) else { return nil }
        let thumb = ImageTools.thumbnail(jpeg, maxSide: 168)
        return IOSDraftImage(data: jpeg, thumbnail: thumb)
    }

    nonisolated static func fromPreparedJPEG(_ jpeg: Data) -> IOSDraftImage {
        IOSDraftImage(data: jpeg, thumbnail: ImageTools.thumbnail(jpeg, maxSide: 168))
    }
}

/// Isolated composer state shared via reference with `ChatView` closures (lifecycle draft save/restore, "Run Shell
/// Command" menu item) without `ChatView.body` ever observing `draft`, `images`, or `files`.
@Observable
@MainActor
final class IOSComposerState {
    var draft: String = ""
    var images: [IOSDraftImage] = []
    var files: [PendingFile] = []
    var uploading = false
    var uploadError: String?
    /// Bumped by external menu actions (e.g. "Run Shell Command") to focus the composer field.
    var focusTick = 0

    func reset(draft initialDraft: String = "") {
        draft = initialDraft
        images = []
        files = []
        uploading = false
        uploadError = nil
    }
}

/// Isolated iOS bottom controls (trays, command palette, Liquid Glass composer slab, voice, selector chips).
/// Typing, voice audio levels (60Hz), and chip scrolling invalidate ONLY this view — never the transcript above.
struct IOSChatDock: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager

    let store: ChatStore
    let composer: IOSComposerState
    let quotaNS: Namespace.ID
    let openFile: (String) -> Void
    let onShowQuota: () -> Void
    let onPickMode: (String) -> Void
    let onSent: () -> Void
    let onStopped: () -> Void

    @FocusState private var composerFocused: Bool
    @Namespace private var glassNS
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showModelEffort = false
    @State private var chipOverflow = ChipOverflow()
    @State private var showVoiceKeyAlert = false
    @State private var showVoiceSettings = false
    @State private var sendTick = 0
    @State private var stopTick = 0

    private struct ChipOverflow: Equatable {
        var leading = false
        var trailing = false
    }

    private var pendingHere: [PendingRequest] { model.pendingFor(store.sessionId) }
    private var permissionRequests: [PendingRequest] { pendingHere.filter(\.isPermission) }
    private var questionRequests: [PendingRequest] { pendingHere.filter { !$0.isPermission } }
    private var trayVisible: Bool { !permissionRequests.isEmpty || !questionRequests.isEmpty }
    private var imageInput: Bool { model.agent(store.agent)?.imageInput ?? model.imageInput }
    private var composerEnabled: Bool { model.isReady(store.agent) && store.attached }

    private var draftBinding: Binding<String> {
        Binding(get: { composer.draft }, set: { composer.draft = $0 })
    }

    private var isShell: Bool { composer.draft.hasPrefix("!") }
    private var isBtw: Bool {
        guard model.asksSideQuestions(store.agent), composer.draft.lowercased().hasPrefix("/btw") else { return false }
        return composer.draft.count == 4 || composer.draft.dropFirst(4).first?.isWhitespace == true
    }
    private var btwQuestion: String { String(composer.draft.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines) }
    private var sideQuestionsFull: Bool { store.sideQuestions.count >= AppModel.maxSideQuestions }
    private var shellCommand: String { String(composer.draft.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines) }

    private var hasDraft: Bool {
        !composer.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !composer.images.isEmpty || !composer.files.isEmpty
    }

    private var canSend: Bool {
        guard model.isReady(store.agent) && store.attached else { return false }
        if isBtw { return !btwQuestion.isEmpty && !sideQuestionsFull }
        if isShell { return !shellCommand.isEmpty && !store.running && !store.shellRunning }
        if composer.uploading { return false }
        return hasDraft
    }

    private var paletteMatches: [AgentCommand] {
        let d = composer.draft
        guard composerFocused, d.hasPrefix("/"), !d.contains(where: \.isWhitespace) else { return [] }
        let q = d.dropFirst().lowercased()
        var all: [AgentCommand] = []
        if model.asksSideQuestions(store.agent) {
            all.append(AgentCommand(name: "btw", description: String(localized: "Side question · not added to the conversation"), hint: String(localized: "question")))
        }
        if !store.running { all += store.commands.filter { $0.name.lowercased() != "btw" } }
        return q.isEmpty ? all : all.filter { $0.name.lowercased().hasPrefix(q) }
    }

    private var pickedCommand: AgentCommand? {
        let d = composer.draft
        guard !isBtw, d.hasPrefix("/"), let space = d.firstIndex(where: \.isWhitespace) else { return nil }
        let name = d[d.index(after: d.startIndex)..<space]
        return store.commands.first { $0.name == name && !($0.hint ?? "").isEmpty }
    }

    var body: some View {
        let commands = paletteMatches
        let perms = permissionRequests
        let questions = questionRequests
        let showTray = !perms.isEmpty || !questions.isEmpty

        GlassEffectContainer(spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 8) {
                    if let req = perms.first {
                        ApprovalTray(request: req, index: 1, total: perms.count, openFile: openFile)
                            .glassEffectID("tray", in: glassNS)
                            .glassEffectTransition(.materialize)
                            .transition(Motion.tray)
                    } else if let req = questions.first {
                        QuestionTray(request: req, index: 1, total: questions.count)
                            .glassEffectID("tray", in: glassNS)
                            .glassEffectTransition(.materialize)
                            .transition(Motion.tray)
                    }
                    let agents = store.runningSubagents
                    if !agents.isEmpty {
                        SubagentsTray(agents: agents, rootSessionId: store.sessionId, collapsed: showTray)
                            .glassEffectID("subagents", in: glassNS)
                            .glassEffectTransition(.materialize)
                            .transition(Motion.tray)
                    }
                    if let side = store.sideQuestions.first {
                        SideQuestionTray(item: side, index: 1, total: store.sideQuestions.count, collapsed: showTray,
                                         close: { withAnimation(Motion.layout) { model.closeSideQuestion(store, side.id) }; Haptics.selection() })
                            .environment(\.embedAgent, store.agent)
                            .environment(\.transcriptSession, store.sessionId)
                            .id(side.id)
                            .glassEffectID("btw", in: glassNS)
                            .glassEffectTransition(.materialize)
                            .transition(Motion.tray)
                    }
                    if !store.queued.isEmpty || store.removedQueued != nil {
                        QueueTray(items: store.queued, running: store.running, canSteer: model.steers(store.agent), collapsed: showTray, enabled: composerEnabled,
                                  removed: store.removedQueued,
                                  edit: { Haptics.selection(); model.unqueue(store, $0); composerFocused = true },
                                  delete: removeQueued,
                                  sendNow: sendQueuedNow,
                                  undo: { model.undoRemoveQueued(store); Haptics.selection() })
                            .glassEffectID("queue", in: glassNS)
                            .glassEffectTransition(.materialize)
                            .transition(Motion.tray)
                    }
                    if !commands.isEmpty {
                        CommandPalette(items: commands, compact: showTray || !store.queued.isEmpty || !store.sideQuestions.isEmpty,
                                       pick: pickCommand)
                            .glassEffectID("commands", in: glassNS)
                            .glassEffectTransition(.materialize)
                            .transition(Motion.tray)
                    }
                    slab
                }
                .padding(.horizontal, 12)
                if !showTray { chipRow.transition(Motion.tray) }
            }
            .padding(.bottom, 10)
            .padding(.top, 10)
            .animation(Motion.layout, value: perms.first?.key)
            .animation(Motion.layout, value: questions.first?.key)
            .animation(Motion.layout, value: store.queued)
            .animation(Motion.layout, value: store.sideQuestions.map(\.id))
            .animation(Motion.layout, value: store.runningSubagents.isEmpty)
            .animation(Motion.layout, value: commands.isEmpty)
            .animation(Motion.disclose, value: store.removedQueued)
        }
        .haptic(.impact(weight: .light), trigger: sendTick)
        .haptic(.impact(flexibility: .rigid, intensity: 0.9), trigger: stopTick)
        .haptic(.selection, trigger: composer.images.count + composer.files.count) { old, new in new > old }
        .onChange(of: store.running) { _, _ in store.forgetRemovedQueued() }
        .onChange(of: store.turnStartedAt) { _, _ in store.forgetRemovedQueued() }
        .onChange(of: store.removedQueued) { _, r in
            if r == nil { undoManager?.removeAllActions(withTarget: store) }
        }
        .onChange(of: pickerItems) { _, items in loadPicked(items) }
        .onChange(of: composer.focusTick) { _, _ in composerFocused = true }
        .onChange(of: composer.draft.isEmpty) { _, empty in
            if empty { model.setDraft("", for: store.sessionId) }
        }
        .onChange(of: store.unsentDraft) { _, t in
            if let t, !t.isEmpty {
                composer.draft = composer.draft.isEmpty ? t : t + "\n" + composer.draft
                store.unsentDraft = nil
            }
        }
        .onChange(of: store.unsentImages) { _, imgs in
            if let imgs, !imgs.isEmpty {
                store.unsentImages = nil
                Task.detached(priority: .userInitiated) {
                    let built = imgs.map { IOSDraftImage.fromPreparedJPEG($0) }
                    await MainActor.run {
                        composer.images.insert(contentsOf: built, at: 0)
                    }
                }
            }
        }
        .alert("需要 Google AI Studio API Key", isPresented: $showVoiceKeyAlert) {
            Button("前往设置") { showVoiceSettings = true }
            Button("取消", role: .cancel) {}
        } message: {
            Text("在设置中填写 Google AI Studio API Key 即可使用实时语音转写。")
        }
        .sheet(isPresented: $showVoiceSettings) {
            IOSVoiceSettingsSheet()
        }
    }

    // MARK: - Composer slab

    private var slab: some View {
        let voiceOwner = "chat.\(store.sessionId)"
        let iosVoiceActive = IOSVoiceInput.shared.isRecording(for: voiceOwner)
        let iosVoiceCapturing = IOSVoiceInput.shared.isActivelyCapturing(for: voiceOwner)
        return VStack(alignment: .leading, spacing: 8) {
            if let e = store.composerError { composerErrorLine(e).transition(Motion.reveal) }
            if iosVoiceCapturing {
                IOSVoiceStatusBar(
                    ownerID: voiceOwner,
                    draft: draftBinding,
                    tint: Theme.agentTint(for: store.agent),
                    onError: { store.composerError = $0 }
                )
                .transition(Motion.reveal)
            }
            if isShell { shellStatus.transition(Motion.reveal) }
            if isBtw { btwStatus.transition(Motion.reveal) }
            if let c = pickedCommand { commandStatus(c).transition(Motion.reveal) }
            if (!composer.images.isEmpty || !composer.files.isEmpty) && !isShell && !isBtw {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(composer.images) { item in
                            if let ui = item.thumbnail {
                                Image(uiImage: ui).resizable().scaledToFill().frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
                                    .overlay(alignment: .topTrailing) {
                                        Button {
                                            Haptics.impact(.light, intensity: 0.6)
                                            withAnimation(Motion.quick) {
                                                composer.images.removeAll { $0.id == item.id }
                                            }
                                        } label: {
                                            Image(systemName: "xmark.circle.fill").foregroundStyle(Color.white, Color.black.opacity(0.6))
                                        }
                                        .offset(x: 4, y: -4)
                                        .accessibilityLabel("Remove photo")
                                    }
                                    .transition(Motion.pop)
                            }
                        }
                        ForEach(composer.files) { f in
                            ComposerFileChip(file: f, uploading: composer.uploading) {
                                Haptics.impact(.light, intensity: 0.6)
                                withAnimation(Motion.quick) {
                                    composer.files.removeAll { $0.id == f.id }
                                }
                                if let e = composer.uploadError, store.composerError == e { store.composerError = nil }
                                composer.uploadError = nil
                            }
                            .transition(Motion.pop)
                        }
                    }
                    .padding(.top, 4).padding(.horizontal, 2)
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                leadingButton
                ZStack(alignment: .topLeading) {
                    TextField(placeholder, text: draftBinding, axis: .vertical)
                        .lineLimit(1...8)
                        .font(isShell ? .body.monospaced() : .body)
                        .autocorrectionDisabled(isShell)
                        .textInputAutocapitalization(isShell ? .never : .sentences)
                        .keyboardType(isShell ? .asciiCapable : .default)
                        .focused($composerFocused)
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                        .opacity(iosVoiceActive ? 0 : 1)
                        .allowsHitTesting(!iosVoiceActive)
                        .frame(minHeight: 34)
                        .disabled(!composerEnabled)
                        .onKeyPress(.return, phases: .down) { press in
                            if press.modifiers.contains(.command) { send(); return .handled }
                            return .ignored
                        }
                    if iosVoiceActive {
                        IOSVoiceInPlaceField(
                            ownerID: voiceOwner,
                            font: .body,
                            tint: Theme.agentTint(for: store.agent),
                            onTapToEdit: { composerFocused = true }
                        )
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    }
                }
                if !isShell && !isBtw {
                    IOSVoiceButton(
                        ownerID: voiceOwner,
                        draft: draftBinding,
                        enabled: composerEnabled,
                        onStartCapture: {
                            composerFocused = false
                            clearComposerError()
                        },
                        onError: { store.composerError = $0 },
                        onMissingApiKey: { showVoiceKeyAlert = true }
                    )
                }
                actionButton
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(minHeight: 48)
        .glassEffect(.regular.tint(slabTint), in: .rect(cornerRadius: Theme.Radius.composer))
        .glassEffectID("slab", in: glassNS)
        .opacity(composerEnabled ? 1 : 0.5)
        .animation(Motion.quick, value: isShell)
        .animation(Motion.quick, value: isBtw)
        .animation(Motion.quick, value: pickedCommand?.name)
        .animation(Motion.quick, value: store.composerError)
        .animation(Motion.quick, value: iosVoiceCapturing)
        .onChange(of: store.composerError) { _, e in
            if let e { AccessibilityNotification.Announcement(e).post() }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $pickerItems, maxSelectionCount: 4, matching: .images)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { addFiles(PendingFile.load($0)) }
    }

    private var slabTint: Color {
        if isShell { return Theme.shell.opacity(0.16) }
        if isBtw { return Theme.accent.opacity(0.14) }
        if IOSVoiceInput.shared.isActivelyCapturing(for: "chat.\(store.sessionId)") {
            return Theme.danger.opacity(0.08)
        }
        return .clear
    }

    @ViewBuilder private var leadingButton: some View {
        if isBtw {
            Button { composer.draft = String(composer.draft.dropFirst(4)).trimmingCharacters(in: .whitespaces); Haptics.selection() } label: {
                Image(systemName: "bubble.left.and.bubble.right.fill").font(.body.weight(.semibold)).foregroundStyle(Theme.accent).frame(width: 34, height: 34)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("Leave side question")
        } else if isShell {
            Button { composer.draft.removeFirst(); Haptics.selection() } label: {
                Image(systemName: "terminal.fill").font(.body.weight(.semibold)).foregroundStyle(Theme.shell).frame(width: 34, height: 34)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("Leave shell mode")
        } else {
            Menu {
                if imageInput {
                    Button { Haptics.selection(); showPhotoPicker = true } label: { Label("Photo Library", systemImage: "photo.on.rectangle") }
                }
                Button { Haptics.selection(); showFileImporter = true } label: { Label("Choose Files", systemImage: "folder") }
                if model.asksSideQuestions(store.agent) {
                    Divider()
                    Button { Haptics.selection(); composer.draft = "/btw " + composer.draft; composerFocused = true } label: { Label("Ask a side question", systemImage: "bubble.left.and.bubble.right") }
                }
            } label: {
                Image(systemName: "plus").font(.body.weight(.semibold)).foregroundStyle(Theme.textSecondary).frame(width: 34, height: 34)
                    .contentTransition(.symbolEffect(.replace))
            }
            .menuOrder(.fixed)
            .customLabelMenu()
            .disabled(!composerEnabled)
            .accessibilityLabel("Add")
        }
    }

    private func composerErrorLine(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
            Text(verbatim: message).foregroundStyle(Theme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { Haptics.selection(); store.composerError = nil; composer.uploadError = nil } label: {
                Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(Theme.textSecondary)
                    .frame(width: 20, height: 20)
                    .padding(12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .padding(-12)
            .accessibilityLabel("Dismiss")
        }
        .font(.caption.weight(.medium))
        .padding(.leading, 8).padding(.trailing, 4).padding(.top, 4)
    }

    private var btwStatus: some View {
        HStack(spacing: 6) {
            Image(systemName: sideQuestionsFull ? "hourglass" : "bubble.left.and.bubble.right")
            if sideQuestionsFull { Text("Close a side question to ask another") } else { Text("Side question · not added to the conversation") }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(sideQuestionsFull ? Theme.textSecondary : Theme.accent)
        .lineLimit(1).truncationMode(.tail)
        .padding(.horizontal, 8).padding(.top, 4)
    }

    @ViewBuilder private var shellStatus: some View {
        HStack(spacing: 6) {
            if store.shellRunning {
                ActivitySpinner(size: 12, color: Theme.shell)
                Text("Running…")
            } else if store.running {
                Image(systemName: "hourglass")
                Text("Shell commands run when the agent finishes")
            } else {
                Image(systemName: "terminal")
                Text("Shell · \(store.cwd.map { model.shortPath($0, agent: store.agent) } ?? "~")")
            }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(store.running ? Theme.textSecondary : Theme.shell)
        .lineLimit(1).truncationMode(.middle)
        .padding(.horizontal, 8).padding(.top, 4)
    }

    private func commandStatus(_ c: AgentCommand) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "slash.circle")
            Text(verbatim: "/" + c.name + " · " + (c.hint ?? ""))
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(Theme.textSecondary)
        .lineLimit(1).truncationMode(.tail)
        .padding(.horizontal, 8).padding(.top, 4)
    }

    private var placeholder: String {
        if !model.isReady(store.agent) { return model.isConnected ? String(localized: "\(model.agentLabel(store.agent)) is not running") : String(localized: "Bridge offline…") }
        if store.running { return String(localized: "Queue a message…") }
        switch store.agent {
        case "claude": return String(localized: "Ask Claude…")
        case "codex": return String(localized: "Ask Codex…")
        default: return String(localized: "Ask Antigravity…")
        }
    }

    // MARK: - Primary action button (send / stop / steer)

    private enum ActionGlyph: Equatable {
        case stop
        case send(shell: Bool)
        case disabled(shell: Bool)

        var symbol: String {
            switch self {
            case .stop: return "stop.fill"
            case .send(let shell), .disabled(let shell): return shell ? "return" : "arrow.up"
            }
        }
        var isDisabled: Bool {
            if case .disabled = self { return true }
            return false
        }
    }

    private var actionGlyph: ActionGlyph {
        if store.running && !hasDraft { return .stop }
        return canSend ? .send(shell: isShell) : .disabled(shell: isShell)
    }

    private var actionButton: some View {
        HStack(spacing: 6) {
            if store.running && hasDraft {
                secondaryStop.transition(Motion.trailingPop)
            }
            primaryControl
        }
        .animation(Motion.quick, value: store.running)
        .animation(Motion.quick, value: hasDraft)
    }

    private var secondaryStop: some View {
        Button(action: stopTurn) {
            Image(systemName: "stop.fill").font(.caption).foregroundStyle(Theme.textSecondary)
                .frame(width: 28, height: 28).overlay(Circle().stroke(Theme.hairline, lineWidth: 1.5))
                .padding(8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .padding(-8)
        .accessibilityLabel("Stop")
    }

    private var primaryControl: some View {
        let glyph = actionGlyph
        let menuLive = store.running && model.steers(store.agent) && hasDraft && !isShell && !isBtw
        return ZStack {
            primaryButton(glyph)
                .animation(nil) { $0.opacity(!menuLive ? 1 : 0) }
                .allowsHitTesting(!menuLive)
                .accessibilityHidden(menuLive)
            steerMenu(glyph)
                .animation(nil) { $0.opacity(menuLive ? 1 : 0) }
                .allowsHitTesting(menuLive)
                .accessibilityHidden(!menuLive)
        }
    }

    private func primaryButton(_ glyph: ActionGlyph) -> some View {
        Button {
            if glyph == .stop { stopTurn() } else { send() }
        } label: {
            primaryGlyph(glyph)
        }
        .buttonStyle(.pressable)
        .disabled(glyph.isDisabled)
        .accessibilityLabel(glyph == .stop ? Text("Stop") : (isShell ? Text("Run") : (isBtw ? Text("Ask") : Text("Send"))))
    }

    private func steerMenu(_ glyph: ActionGlyph) -> some View {
        Menu {
            Button(action: sendNext) { Label("Send Next", systemImage: "forward.end.fill") }
        } label: {
            primaryGlyph(glyph)
        } primaryAction: {
            send()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .disabled(glyph.isDisabled)
        .accessibilityLabel(Text("Send"))
        .accessibilityAction(named: Text("Send Next"), sendNext)
    }

    private func primaryGlyph(_ glyph: ActionGlyph) -> some View {
        let fill: Color
        let fg: Color
        switch glyph {
        case .stop: fill = Theme.textPrimary; fg = Theme.bgBase
        case .send(let shell): fill = shell ? Theme.shell : Theme.accent; fg = .white
        case .disabled: fill = Theme.hairline; fg = Theme.textTertiary
        }
        return Image(systemName: glyph.symbol)
            .font(glyph == .stop ? .caption.weight(.bold) : .body.weight(.bold))
            .foregroundStyle(fg)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 34, height: 34)
            .background(Circle().fill(fill))
            .scaleEffect(glyph.isDisabled ? 0.92 : 1)
            .animation(Motion.quick, value: glyph)
    }

    // MARK: - Actions

    private func clearComposerError() {
        store.composerError = nil
        composer.uploadError = nil
    }

    private func stopTurn() {
        model.cancel(store)
        stopTick += 1
        onStopped()
    }

    private func pickCommand(_ c: AgentCommand) {
        composer.draft = "/" + c.name + " "
        composerFocused = true
        Haptics.selection()
    }

    private func removeQueued(_ q: QueuedMessage) {
        model.removeQueued(store, q)
        Haptics.selection()
        AccessibilityNotification.Announcement(String(localized: "Removed")).post()
        guard let undoManager else { return }
        let appModel = model
        undoManager.removeAllActions(withTarget: store)
        undoManager.registerUndo(withTarget: store) { s in
            Task { @MainActor in appModel.undoRemoveQueued(s) }
        }
        undoManager.setActionName(String(localized: "Remove Queued Message"))
    }

    private func sendQueuedNow() {
        clearComposerError()
        model.sendQueued(store)
        sendTick += 1
        onSent()
    }

    private func sendNext() {
        if IOSVoiceInput.shared.isRecording(for: "chat.\(store.sessionId)") {
            IOSVoiceInput.shared.stop(skipFinalDecode: true)
        }
        guard canSend, !isShell, !isBtw else { return }
        clearComposerError()
        let hadFiles = !composer.files.isEmpty
        sendDraft(steer: store.running)
        if !hadFiles { onSent() }
        sendTick += 1
    }

    private func send() {
        if IOSVoiceInput.shared.isRecording(for: "chat.\(store.sessionId)") {
            IOSVoiceInput.shared.stop(skipFinalDecode: true)
        }
        guard canSend else { return }
        clearComposerError()
        if isBtw {
            withAnimation(Motion.layout) { model.askSideQuestion(store, btwQuestion); composer.draft = "" }
            sendTick += 1
            return
        }
        let hadFiles = !composer.files.isEmpty
        let wasShell = isShell
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            if wasShell {
                model.runShell(store, command: shellCommand)
                composer.draft = ""
            } else {
                sendDraft(steer: false)
            }
        }
        if wasShell || !hadFiles { onSent() }
        sendTick += 1
    }

    private func sendDraft(steer: Bool) {
        let text = composer.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let imgs = composer.images.map(\.data)
        let imgIDs = Set(composer.images.map(\.id))
        guard !composer.files.isEmpty else {
            model.send(store, text: text, images: imgs, steer: steer)
            composer.draft = ""
            composer.images = []
            return
        }
        let picked = composer.files
        composer.uploading = true
        Task {
            defer { composer.uploading = false }
            do {
                var links: [JSON] = []
                for f in picked { links.append(try await model.upload(f, to: store)) }
                withAnimation(Motion.layout) {
                    model.send(store, text: text, images: imgs, attachments: links, steer: steer && store.running)
                    if composer.draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { composer.draft = "" }
                    composer.images.removeAll { imgIDs.contains($0.id) }
                    composer.files.removeAll { f in picked.contains { $0.id == f.id } }
                }
                onSent()
            } catch {
                store.composerError = error.localizedDescription
                composer.uploadError = store.composerError
                Haptics.error()
            }
        }
    }

    private func loadPicked(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task {
            var decoded: [IOSDraftImage] = []
            for item in items {
                if let raw = try? await item.loadTransferable(type: Data.self) {
                    let built = await Task.detached(priority: .userInitiated) { IOSDraftImage.make(from: raw) }.value
                    if let built { decoded.append(built) }
                }
            }
            if !decoded.isEmpty {
                withAnimation(Motion.quick) { composer.images.append(contentsOf: decoded) }
            }
            pickerItems = []
        }
    }

    private func addFiles(_ r: (files: [PendingFile], tooLarge: [String], unreadable: [String])) {
        if !r.files.isEmpty {
            withAnimation(Motion.quick) { composer.files += r.files }
        }
        if !r.tooLarge.isEmpty { store.composerError = String(localized: "Files over 25 MB can't be attached: \(r.tooLarge.joined(separator: ", "))"); Haptics.error() }
        else if !r.unreadable.isEmpty { store.composerError = String(localized: "Couldn't read: \(r.unreadable.joined(separator: ", "))"); Haptics.error() }
    }

    // MARK: - Selector chips

    private var chipRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if store.modelOption != nil || store.effortOption != nil { modelEffortChip }
                modeChip
                quotaChip
                contextChip
            }
            .padding(.vertical, 2)
        }
        .contentMargins(.horizontal, 12, for: .scrollContent)
        .onScrollGeometryChange(for: ChipOverflow.self) { g in
            let hasOverflow = g.contentSize.width > g.containerSize.width + 1
            let visibleLeading = g.contentOffset.x + g.contentInsets.leading
            let visibleTrailing = visibleLeading + g.containerSize.width
            return ChipOverflow(
                leading: hasOverflow && visibleLeading > 1,
                trailing: hasOverflow && visibleTrailing < g.contentSize.width - 1
            )
        } action: { _, next in
            if chipOverflow != next { chipOverflow = next }
        }
        .mask {
            HStack(spacing: 0) {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black.opacity(0.25), location: 0.3),
                        .init(color: .black.opacity(0.75), location: 0.7),
                        .init(color: .black, location: 1)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: chipOverflow.leading ? 24 : 0)
                Rectangle().fill(.black)
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black.opacity(0.75), location: 0.3),
                        .init(color: .black.opacity(0.25), location: 0.7),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: chipOverflow.trailing ? 40 : 0)
            }
        }
        .animation(Motion.quick, value: chipOverflow)
    }

    private var modelEffortChip: some View {
        let m = store.modelOption
        let e = store.effortOption
        return Button {
            Haptics.selection()
            showModelEffort = true
        } label: {
            HStack(spacing: 6) {
                if let m {
                    ProviderIcon(provider: store.agent == "claude" ? .anthropic : Provider.of(m.current.string), size: 15)
                    Text(verbatim: ModelEffortPopover.shortModelName(m.currentName))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                } else if let e {
                    Image(systemName: effortIcon(e.current.string))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .contentTransition(.symbolEffect(.replace))
                }
                if let e {
                    if m != nil {
                        Text(verbatim: "·")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    Text(verbatim: EffortNames.name(e.current.string ?? "", fallback: e.currentName))
                        .font(.footnote.weight(m == nil ? .medium : .regular))
                        .foregroundStyle(m == nil ? Theme.textPrimary : Theme.textSecondary)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 12).frame(height: 32)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .popover(isPresented: $showModelEffort) {
            ModelEffortPopover(
                modelOption: store.modelOption,
                effortOption: store.effortOption,
                agent: store.agent,
                orchestratorEnabled: model.agent(store.agent)?.orchestrator,
                onToggleOrchestrator: { v in Haptics.selection(); model.setOrchestrator(v, agent: store.agent) },
                onSelectModel: { v in
                    if let opt = store.modelOption {
                        model.setConfig(store, option: opt, value: .string(v))
                        Haptics.selection()
                    }
                },
                onSelectEffort: { v in
                    if let opt = store.effortOption {
                        model.setConfig(store, option: opt, value: .string(v))
                        Haptics.selection()
                    }
                }
            )
            .presentationCompactAdaptation(.popover)
        }
    }

    @ViewBuilder private var quotaChip: some View {
        let limit = model.quotas[store.agent]?.limiting(forModel: store.modelOption?.current.string, agent: store.agent)
        let pool = limit?.pool
        if model.isConnected {
            Button {
                Haptics.selection()
                onShowQuota()
            } label: {
                HStack(spacing: 5) {
                    if let b = limit?.bucket, let f = b.fraction {
                        RingGauge(fraction: f, size: 13, lineWidth: 2, tint: f < 0.4 ? quotaTint(f) : Theme.accent)
                        Text(verbatim: "\(b.shortLabel) \(Int((f * 100).rounded()))%")
                            .font(.footnote.monospacedDigit()).foregroundStyle(f < 0.4 ? quotaTint(f) : Theme.textSecondary)
                            .lineLimit(1)
                    } else {
                        RingGauge(fraction: nil, size: 13, lineWidth: 2)
                        Text("Quota").font(.footnote).foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 12).frame(height: 32)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .matchedTransitionSource(id: "quota", in: quotaNS)
            .accessibilityLabel(pool.map { p in Text("\(p.label) quota") } ?? Text("Quota"))
        }
    }

    @ViewBuilder private var contextChip: some View {
        if let u = store.usage, u.size > 0 {
            let f = Double(u.used) / Double(u.size)
            Menu {
                Text("Context: \(compactNumber(u.used)) of \(compactNumber(u.size)) tokens")
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "text.alignleft").font(.caption)
                    Text(verbatim: "\(Int((f * 100).rounded()))%").font(.footnote.monospacedDigit())
                }
                .foregroundStyle(f > 0.8 ? Theme.attention : Theme.textSecondary)
                .padding(.horizontal, 12).frame(height: 32)
            }
            .customLabelMenu()
            .glassEffect(.regular.interactive(), in: .capsule)
            .accessibilityLabel("Context \(compactNumber(u.used)) of \(compactNumber(u.size)) tokens")
        }
    }

    @ViewBuilder private var modeChip: some View {
        let modeChoices: [ConfigChoice] = store.modeOption?.choices ?? store.modes.map { ConfigChoice(value: $0.id, name: $0.name, description: nil, group: nil) }
        let agent = store.agent
        let turbo = model.hasTurbo(agent)
        let current = store.autoApprove && turbo ? "turbo" : (store.modeOption?.current.string ?? store.currentMode ?? "default")
        let approveAll = ModeNames.approvesAll(current)
        let chipTint: Color = approveAll ? Theme.turbo : (current == "plan" ? Theme.running : Theme.textPrimary)
        let glass: Glass = approveAll ? Glass.regular.tint(Theme.turbo.opacity(0.14)).interactive() : Glass.regular.interactive()
        let chipText: String = ModeNames.name(current, agent: agent, fallback: modeChoices.first { $0.value == current }?.name ?? String(localized: "Mode"))
        if !modeChoices.isEmpty {
            Menu {
                Picker("Mode", selection: Binding(get: { current }, set: { onPickMode($0) })) {
                    ForEach(modeChoices) { c in Label(ModeNames.name(c.value, agent: agent, fallback: c.name), systemImage: modeIcon(c.value)).tag(c.value) }
                    if turbo { Label("Turbo · approve all", systemImage: "bolt.fill").tag("turbo") }
                }
            } label: {
                ChipLabel(icon: modeIcon(current), text: chipText)
            }
            .customLabelMenu()
            .tint(chipTint)
            .glassEffect(glass, in: .capsule)
            .overlay {
                if approveAll {
                    Capsule()
                        .stroke(Theme.turbo.opacity(0.35), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func effortIcon(_ v: String?) -> String {
        switch v {
        case "low": return "gauge.with.dots.needle.33percent"
        case "medium": return "gauge.with.dots.needle.50percent"
        case "high": return "gauge.with.dots.needle.67percent"
        default: return "gauge.with.dots.needle.100percent"
        }
    }

    private func modeIcon(_ v: String) -> String {
        switch v {
        case "accept-edits", "acceptEdits": return "pencil.line"
        case "bypassPermissions": return "exclamationmark.shield"
        case "dontAsk": return "hand.raised.slash"
        case "auto": return "wand.and.sparkles"
        case "plan": return "list.bullet.clipboard"
        case "turbo": return "bolt.fill"
        default: return "hand.raised"
        }
    }
}
#endif
