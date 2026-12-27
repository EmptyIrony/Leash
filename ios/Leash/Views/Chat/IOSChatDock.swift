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
    let buffer = ComposerTextBuffer()
    var images: [IOSDraftImage] = []
    var files: [PendingFile] = []
    /// Bumped by external menu actions (e.g. "Run Shell Command") to focus the composer field.
    var focusTick = 0

    var draft: String {
        get { buffer.text }
        set { buffer.text = newValue }
    }

    var summary: ComposerDraftSummary { buffer.summary }

    var isFocused: Bool {
        get { buffer.isFocused }
        set { buffer.isFocused = newValue }
    }

    var hasMarkedText: Bool { buffer.hasMarkedText }

    func reset(draft initialDraft: String = "") {
        buffer.setText(initialDraft, clearUndo: true)
        images = []
        files = []
    }

    func requestFocus() {
        buffer.requestFocus()
    }

    func resignFocus() {
        buffer.resignFocus()
    }
}

/// Isolated iOS bottom controls (trays, command palette, Liquid Glass composer slab, voice, selector chips).
/// Typing, voice audio levels (60Hz), and chip scrolling invalidate ONLY this view — never the transcript above.
struct IOSChatDock: View {
    @Environment(AppModel.self) var model
    @Environment(\.undoManager) var undoManager

    let store: ChatStore
    let composer: IOSComposerState
    let quotaNS: Namespace.ID
    let openFile: (String) -> Void
    let onShowQuota: () -> Void
    let onPickMode: (String) -> Void
    var onSecondOpinion: (() -> Void)? = nil
    let onSent: () -> Void
    let onStopped: () -> Void

    @Namespace var glassNS
    @State var showPhotoPicker = false
    @State var showFileImporter = false
    @State var pickerItems: [PhotosPickerItem] = []
    @State var showModelEffort = false
    @State var chipOverflow = ChipOverflow()
    @State var showVoiceKeyAlert = false
    @State var showVoiceSettings = false
    @State var sendTick = 0
    @State var stopTick = 0
    @State var settleTick = 0
    @State var launchBounce = false
    @State var observedSessionId = ""

    struct ChipOverflow: Equatable {
        var leading = false
        var trailing = false
    }

    var pendingHere: [PendingRequest] { model.pendingFor(store.sessionId) }
    var permissionRequests: [PendingRequest] { pendingHere.filter(\.isPermission) }
    var questionRequests: [PendingRequest] { pendingHere.filter { !$0.isPermission } }
    var trayVisible: Bool { !permissionRequests.isEmpty || !questionRequests.isEmpty }
    var imageInput: Bool { model.agent(store.agent)?.imageInput ?? model.imageInput }
    var composerEnabled: Bool { model.isReady(store.agent) && store.attached }

    var draftBinding: Binding<String> { composer.buffer.binding }

    var summary: ComposerDraftSummary { composer.summary }
    var isShell: Bool { summary.isShell }
    var isBtw: Bool { model.asksSideQuestions(store.agent) && summary.isBtwPrefix }
    var btwQuestion: String { String(composer.draft.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines) }
    var sideQuestionsFull: Bool { store.sideQuestions.count >= AppModel.maxSideQuestions }
    var shellCommand: String { String(composer.draft.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines) }

    var hasDraft: Bool {
        summary.hasText || !composer.images.isEmpty || !composer.files.isEmpty
    }

    var canSend: Bool {
        if isBtw { return composerEnabled && summary.hasBtwQuestion && !sideQuestionsFull }
        if isShell { return composerEnabled && summary.hasShellCommand && !store.running && !store.shellRunning }
        return canWrite && hasDraft
    }
    /// Messages can be written and sent without a connection too; they go out later.
    var canWrite: Bool { model.canWrite(store) }

    var activePromptSuggestion: String? {
        guard composerEnabled, !store.running, !trayVisible,
              !hasDraft, !composer.hasMarkedText, store.queued.isEmpty,
              !IOSVoiceInput.shared.isRecording(for: "chat.\(store.sessionId)"),
              let s = store.promptSuggestions.first, !s.isEmpty else { return nil }
        return s
    }

    func acceptPromptSuggestion() {
        guard let s = activePromptSuggestion else { return }
        composer.draft = s
        composer.requestFocus()
        Haptics.selection()
    }

    var paletteMatches: [AgentCommand] {
        guard composer.isFocused, !composer.hasMarkedText, let q = summary.slashQuery else { return [] }
        var all: [AgentCommand] = []
        if model.asksSideQuestions(store.agent) {
            all.append(AgentCommand(name: "btw", description: String(localized: "Side question · not added to the conversation"), hint: String(localized: "question")))
        }
        if !store.running { all += store.commands.filter { $0.name.lowercased() != "btw" } }
        return q.isEmpty ? all : all.filter { $0.name.lowercased().hasPrefix(q) }
    }

    var pickedCommand: AgentCommand? {
        guard !isBtw, let name = summary.slashCommandName else { return nil }
        return store.commands.first { $0.name == name && !($0.hint ?? "").isEmpty }
    }


    init(
        store: ChatStore,
        composer: IOSComposerState,
        quotaNS: Namespace.ID,
        openFile: @escaping (String) -> Void,
        onShowQuota: @escaping () -> Void,
        onPickMode: @escaping (String) -> Void,
        onSecondOpinion: (() -> Void)? = nil,
        onSent: @escaping () -> Void,
        onStopped: @escaping () -> Void
    ) {
        self.store = store
        self.composer = composer
        self.quotaNS = quotaNS
        self.openFile = openFile
        self.onShowQuota = onShowQuota
        self.onPickMode = onPickMode
        self.onSecondOpinion = onSecondOpinion
        self.onSent = onSent
        self.onStopped = onStopped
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
                    if !showTray { ProjectComposerTrays(sessionId: store.sessionId) }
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
                                  edit: { Haptics.selection(); model.unqueue(store, $0); composer.requestFocus() },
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
                    if (store.running || (!composer.isFocused && store.hasTelemetry)) && !showTray {
                        IOSLiveTelemetryPill(store: store)
                            .glassEffectID("telemetry", in: glassNS)
                            .glassEffectTransition(.materialize)
                            .transition(Motion.tray)
                    }
                    if commands.isEmpty, let suggestion = activePromptSuggestion {
                        promptSuggestionBar(suggestion)
                            .glassEffectID("suggestion", in: glassNS)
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
            .animation(Motion.layout, value: activePromptSuggestion)
            .animation(Motion.layout, value: store.running)
            .animation(Motion.layout, value: composer.isFocused)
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
        .onChange(of: composer.focusTick) { _, _ in composer.requestFocus() }
        .onChange(of: summary.isEmpty) { _, empty in
            if empty { model.setDraft("", for: store.sessionId) }
        }
        // goes in front of whatever is being typed
        .onChange(of: store.givenBack) { _, _ in
            guard let back = model.takeBack(store) else { return }
            if !back.text.isEmpty {
                let current = composer.draft
                let merged = current.isEmpty ? back.text : back.text + "\n" + current
                composer.draft = merged
                model.setDraft(merged, for: store.sessionId)   // its only copy now
            }
            composer.files.insert(contentsOf: back.files, at: 0)
            guard !back.images.isEmpty else { return }
            Task {
                let built = await IOSEfficiencyExecutor.run {
                    back.images.map { IOSDraftImage.fromPreparedJPEG($0) }
                }
                composer.images.insert(contentsOf: built, at: 0)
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
        .attachmentFilePicker(isPresented: $showFileImporter) { addFiles(PendingFile.load($0)) }
    }
}
#endif
