#if os(macOS)
import AppKit
import Observation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Isolated macOS composer state shared by reference with `ChatView` lifecycle closures (draft save/restore,
/// drag-and-drop, voice toggle, "Run Shell Command" menu item) without `ChatView.body` ever observing `buffer`,
/// `images`, `files`, or focus.
@Observable
@MainActor
final class MacComposerState {
    let buffer = ComposerTextBuffer()
    var images: [Data] = []
    /// Files picked in the composer; stored on the agent's host when the message goes out.
    var files: [PendingFile] = []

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
}

/// Isolated macOS bottom dock (trays, command palette, telemetry pill, Liquid Glass composer card, control bar).
/// Typing, focus rings, attachment chips, and hover state invalidate ONLY this dock — never `ChatView.body` or
/// `MacTranscriptList`.
struct MacChatDock: View {
    typealias ActionGlyph = ChatView.ActionGlyph
    @Environment(AppModel.self) var model
    @Environment(\.undoManager) var undoManager

    let store: ChatStore
    let composer: MacComposerState
    let detailWidth: CGFloat
    let sideMargin: CGFloat
    let isDropTargeted: Bool
    let embedded: Bool
    let openFile: (String) -> Void
    let onShowQuota: () -> Void
    var onOpenUsage: (() -> Void)? = nil
    let onPickMode: (String) -> Void
    let onSent: () -> Void
    let onStopped: () -> Void

    @Namespace var glassNS
    @State var showPhotoPicker = false
    @State var showFileImporter = false
    @State var pickerItems: [PhotosPickerItem] = []
    @State var showModelEffort = false
    @State var showSecondOpinion = false
    @State var sendTick = 0

    var pendingHere: [PendingRequest] { model.pendingFor(store.sessionId) }
    var permissionRequests: [PendingRequest] { pendingHere.filter(\.isPermission) }
    var questionRequests: [PendingRequest] { pendingHere.filter { !$0.isPermission } }
    var trayVisible: Bool { !permissionRequests.isEmpty || !questionRequests.isEmpty }
    var imageInput: Bool { model.agent(store.agent)?.imageInput ?? model.imageInput }
    var canWrite: Bool { model.canWrite(store) }
    var composerEnabled: Bool { model.isReady(store.agent) && store.attached }

    var summary: ComposerDraftSummary { composer.summary }
    var isShell: Bool { summary.isShell }
    var isBtw: Bool { model.asksSideQuestions(store.agent) && summary.isBtwPrefix }
    var sideQuestionsFull: Bool { store.sideQuestions.count >= AppModel.maxSideQuestions }
    var hasDraft: Bool { summary.hasText || !composer.images.isEmpty || !composer.files.isEmpty }

    var canSend: Bool {
        if isBtw { return composerEnabled && summary.hasBtwQuestion && !sideQuestionsFull }
        if isShell { return composerEnabled && summary.hasShellCommand && !store.running && !store.shellRunning }
        return canWrite && hasDraft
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

    var activePromptSuggestion: String? {
        guard composerEnabled, !store.running, !trayVisible,
              summary.isEmpty, !composer.hasMarkedText, composer.images.isEmpty, composer.files.isEmpty, store.queued.isEmpty,
              let s = store.promptSuggestions.first, !s.isEmpty else { return nil }
        return s
    }

    var placeholder: String {
        if !model.isReady(store.agent) {
            return model.isConnected
                ? String(localized: "\(model.agentLabel(store.agent)) is not running")
                : String(localized: "Bridge offline…")
        }
        if store.running { return String(localized: "Queue a message…") }
        switch store.agent {
        case "claude": return String(localized: "Ask Claude…")
        case "codex": return String(localized: "Ask Codex…")
        default: return String(localized: "Ask Antigravity…")
        }
    }

    var body: some View {
        let commands = paletteMatches
        GlassEffectContainer(spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                if let req = permissionRequests.first {
                    ApprovalTray(request: req, index: 1, total: permissionRequests.count, openFile: openFile)
                        .glassEffectID("tray", in: glassNS)
                        .glassEffectTransition(.materialize)
                        .transition(Motion.tray)
                } else if let req = questionRequests.first {
                    QuestionTray(request: req, index: 1, total: questionRequests.count)
                        .glassEffectID("tray", in: glassNS)
                        .glassEffectTransition(.materialize)
                        .transition(Motion.tray)
                }
                if !trayVisible { ProjectComposerTrays(sessionId: store.sessionId) }
                let agents = store.runningSubagents
                if !agents.isEmpty {
                    SubagentsTray(agents: agents, rootSessionId: store.sessionId, collapsed: trayVisible)
                        .glassEffectID("subagents", in: glassNS)
                        .glassEffectTransition(.materialize)
                        .transition(Motion.tray)
                }
                if let side = store.sideQuestions.first {
                    SideQuestionTray(item: side, index: 1, total: store.sideQuestions.count, collapsed: trayVisible,
                                     close: { withAnimation(Motion.layout) { model.closeSideQuestion(store, side.id) } })
                        .environment(\.embedAgent, store.agent)
                        .environment(\.transcriptSession, store.sessionId)
                        .id(side.id)
                        .glassEffectID("btw", in: glassNS)
                        .glassEffectTransition(.materialize)
                        .transition(Motion.tray)
                }
                if !store.queued.isEmpty || store.removedQueued != nil {
                    QueueTray(items: store.queued, running: store.running, canSteer: model.steers(store.agent), collapsed: trayVisible, enabled: composerEnabled,
                              removed: store.removedQueued,
                              edit: { model.unqueue(store, $0); composer.requestFocus() },
                              delete: removeQueued,
                              sendNow: sendQueuedNow,
                              undo: { model.undoRemoveQueued(store) })
                        .glassEffectID("queue", in: glassNS)
                        .glassEffectTransition(.materialize)
                        .transition(Motion.tray)
                }
                if !commands.isEmpty {
                    CommandPalette(items: commands, compact: trayVisible || !store.queued.isEmpty || !store.sideQuestions.isEmpty,
                                   pick: pickCommand)
                        .glassEffectID("commands", in: glassNS)
                        .glassEffectTransition(.materialize)
                        .transition(Motion.tray)
                }
                if (store.running || store.hasTelemetry) && !trayVisible {
                    HStack {
                        Spacer(minLength: 0)
                        MacLiveTelemetryPill(store: store, compact: detailWidth < 480, onOpenUsage: onOpenUsage)
                            .id(store.sessionId)
                            .macThreadCapsuleAnchor(sessionId: store.sessionId)
                            .glassEffectID("telemetry.\(store.sessionId)", in: glassNS)
                            .glassEffectTransition(.materialize)
                        Spacer(minLength: 0)
                    }
                    .transition(Motion.tray)
                }
                macComposer
            }
        }
        .transaction(value: store.sessionId) { t in
            t.animation = nil
            t.disablesAnimations = true
        }
        .padding(.horizontal, sideMargin)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .animation(Motion.layout, value: permissionRequests.first?.key)
        .animation(Motion.layout, value: questionRequests.first?.key)
        .animation(Motion.layout, value: store.queued)
        .animation(Motion.layout, value: store.sideQuestions.map(\.id))
        .animation(Motion.layout, value: store.runningSubagents.isEmpty)
        .animation(Motion.layout, value: commands.isEmpty)
        .animation(Motion.layout, value: store.running)
        .animation(Motion.disclose, value: store.removedQueued)
        .frame(maxWidth: Theme.readingWidth)
        .frame(maxWidth: .infinity)
        .composerKeys(focused: composer.isFocused && canWrite, pastes: !isShell && !isBtw, onTab: { acceptPromptSuggestion() }) { takePasted($0) }
        .onChange(of: store.running) { _, _ in store.forgetRemovedQueued() }
        .onChange(of: store.turnStartedAt) { _, _ in store.forgetRemovedQueued() }
        .onChange(of: store.removedQueued) { _, r in
            if r == nil { undoManager?.removeAllActions(withTarget: store) }
        }
        .onChange(of: store.sessionId) { _, _ in
            pickerItems = []
            showFileImporter = false
            showPhotoPicker = false
            showModelEffort = false
            showSecondOpinion = false
        }
        .onChange(of: pickerItems) { _, items in loadPicked(items) }
        .onChange(of: summary.isEmpty) { _, empty in
            if empty { model.setDraft("", for: store.sessionId) }
        }
        .onChange(of: store.givenBack) { _, _ in
            guard let back = model.takeBack(store) else { return }
            if !back.text.isEmpty {
                let current = composer.draft
                let merged = current.isEmpty ? back.text : back.text + "\n" + current
                composer.draft = merged
                model.setDraft(merged, for: store.sessionId)
            }
            composer.images.insert(contentsOf: back.images, at: 0)
            composer.files.insert(contentsOf: back.files, at: 0)
        }
        .haptic(.impact(weight: .light), trigger: sendTick)
        .haptic(.selection, trigger: composer.images.count + composer.files.count) { old, new in new > old }
    }

    var macComposerShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Theme.Radius.composer, style: .continuous)
    }

    var macComposerTint: Color {
        if isShell { return Theme.shell.opacity(0.14) }
        if isBtw { return Theme.accent.opacity(0.12) }
        return .clear
    }

    var macComposerFocusGradient: LinearGradient {
        if isShell {
            return LinearGradient(colors: [Theme.shell.opacity(0.85), Theme.attention.opacity(0.65)], startPoint: .leading, endPoint: .trailing)
        }
        if isBtw {
            return LinearGradient(colors: [Theme.accent.opacity(0.85), Theme.accent.opacity(0.45)], startPoint: .leading, endPoint: .trailing)
        }
        return AgentAura.gradient(for: store.agent)
    }

    var macComposer: some View {
        VStack(alignment: .leading, spacing: 0) {
            macComposerBanners
            macComposerField
            macComposerBar
        }
        .overlay {
            MacComposerHorizonOverlay(
                store: store,
                hasPendingAttention: trayVisible,
                launchTick: sendTick,
                shape: macComposerShape
            )
        }
        .glassEffect(.regular.tint(isDropTargeted ? Theme.accent.opacity(0.16) : macComposerTint), in: .rect(cornerRadius: Theme.Radius.composer))
        .glassEffectID("slab", in: glassNS)
        .overlay {
            if isDropTargeted {
                macComposerShape
                    .strokeBorder(AgentAura.color(for: store.agent), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .allowsHitTesting(false)
            } else if composer.isFocused {
                macComposerShape
                    .strokeBorder(macComposerFocusGradient, lineWidth: 1.4)
                    .opacity((store.running || trayVisible) ? 0.42 : 1.0)
                    .allowsHitTesting(false)
            }
        }
        .macGlassShadow(
            cornerRadius: Theme.Radius.composer,
            color: composer.isFocused ? AgentAura.color(for: store.agent).opacity(0.14) : .black.opacity(0.06),
            radius: composer.isFocused ? 18 : 10,
            y: 4
        )
        .animation(Motion.quick, value: isShell)
        .animation(Motion.quick, value: isBtw)
        .animation(Motion.quick, value: pickedCommand?.name)
        .animation(Motion.quick, value: store.composerError)
        .animation(Motion.quick, value: composer.isFocused)
        .onChange(of: store.composerError) { _, e in
            if let e { AccessibilityNotification.Announcement(e).post() }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $pickerItems, maxSelectionCount: 4, matching: .images)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) {
            addFiles(PendingFile.load($0, agent: store.agent, model: model))
        }
    }

    var macHasAttachments: Bool { (!composer.images.isEmpty || !composer.files.isEmpty) && !isShell && !isBtw }

    @ViewBuilder var macComposerBanners: some View {
        if store.composerError != nil || isShell || isBtw || pickedCommand != nil || macHasAttachments {
            VStack(alignment: .leading, spacing: 6) {
                if let e = store.composerError { composerErrorLine(e).transition(Motion.reveal) }
                if isShell { shellStatus.transition(Motion.reveal) }
                if isBtw { btwStatus.transition(Motion.reveal) }
                if let c = pickedCommand { commandStatus(c).transition(Motion.reveal) }
                if macHasAttachments { macAttachmentStrip }
            }
            .padding(.horizontal, 6).padding(.top, 6)
        }
    }

    var macAttachmentStrip: some View {
        MacAttachmentFlow {
            ForEach(Array(composer.images.enumerated()), id: \.offset) { i, d in
                if let ui = PlatformImage(data: d) {
                    Image(platformImage: ui).resizable().scaledToFill().frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.macSunkenBorder, lineWidth: 1))
                        .overlay(alignment: .topTrailing) {
                            Button { composer.images.remove(at: i) } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(Color.white, Color.black.opacity(0.6))
                            }
                            .buttonStyle(.plain)
                            .offset(x: 4, y: -4)
                            .accessibilityLabel("Remove photo")
                        }
                }
            }
            ForEach(composer.files) { f in
                ComposerFileChip(file: f, uploading: false) {
                    composer.files.removeAll { $0.id == f.id }
                    store.composerError = nil
                }
            }
        }
    }

    var macComposerField: some View {
        MacComposerFieldSurface(
            composer: composer,
            sessionId: store.sessionId,
            agent: store.agent,
            placeholder: placeholder,
            isShell: isShell,
            isBtw: isBtw,
            canWrite: canWrite,
            suggestion: activePromptSuggestion,
            onSubmit: { send(); composer.requestFocus() },
            onAcceptSuggestion: { acceptPromptSuggestion() },
            onPasteAttachment: { takePasted($0) }
        )
    }
}

/// The Mac composer text area: native `MacComposerTextView`, inline Tab prompt suggestion, and in-place voice overlay.
struct MacComposerFieldSurface: View {
    let composer: MacComposerState
    let sessionId: String
    let agent: String
    let placeholder: String
    let isShell: Bool
    let isBtw: Bool
    let canWrite: Bool
    let suggestion: String?
    let onSubmit: () -> Void
    let onAcceptSuggestion: () -> Bool
    let onPasteAttachment: (PastedAttachment) -> Void
    @State private var fieldHeight: CGFloat = 22

    var body: some View {
        let voiceOwner = "chat.\(sessionId)"
        let voiceActive = MacVoiceInput.shared.isRecording(for: voiceOwner)
        let activeSuggestion = (voiceActive || composer.hasMarkedText || !composer.summary.isEmpty) ? nil : suggestion
        ZStack(alignment: .topLeading) {
            MacComposerTextView(
                buffer: composer.buffer,
                placeholder: activeSuggestion == nil ? placeholder : "",
                accessibilityLabel: placeholder,
                font: isShell ? Theme.MacFont.composerMonoNSFont : Theme.MacFont.composerNSFont,
                lineSpacing: 4,
                maxLines: 10,
                isEnabled: canWrite,
                autocorrectionDisabled: isShell,
                acceptsAttachmentPaste: !isShell && !isBtw,
                onSubmit: onSubmit,
                onTab: onAcceptSuggestion,
                onPasteAttachment: onPasteAttachment
            )
            .opacity(voiceActive ? 0 : 1)
            .allowsHitTesting(!voiceActive)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                if h > 0, abs(h - fieldHeight) > 0.5 { fieldHeight = h }
            }

            if let activeSuggestion {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: activeSuggestion)
                        .font(Theme.MacFont.composer)
                        .lineSpacing(4)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .allowsHitTesting(false)
                    Spacer(minLength: 4)
                    Button {
                        _ = onAcceptSuggestion()
                    } label: {
                        Text(verbatim: "Tab")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(Theme.textTertiary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .overlay { RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.macSunkenBorder) }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Accept suggestion")
                    .accessibilityIdentifier("composer-prompt-suggestion-tab")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if voiceActive {
                MacVoiceInPlaceField(
                    ownerID: voiceOwner,
                    font: Theme.MacFont.composer,
                    tint: AgentAura.color(for: agent),
                    initialHeight: fieldHeight,
                    onTapToEdit: { composer.requestFocus() }
                )
            }
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
        .frame(maxWidth: .infinity, minHeight: 42, alignment: .topLeading)
        .background {
            Color.clear.contentShape(Rectangle())
                .onTapGesture { if canWrite { composer.requestFocus() } }
        }
        .opacity(canWrite ? 1 : 0.5)
    }
}
/// Leaf overlay isolating `settleTick` from `MacChatDock.body` so turn-end settlement never re-evaluates the dock's `glassEffect`s in the same frame.
private struct MacComposerHorizonOverlay: View {
    let store: ChatStore
    let hasPendingAttention: Bool
    let launchTick: Int
    let shape: RoundedRectangle
    @State private var settleTick = 0

    private struct RunState: Equatable {
        let sessionId: String
        let running: Bool
    }

    var body: some View {
        LivingHorizonBar(
            store: store,
            hasPendingAttention: hasPendingAttention,
            launchTick: launchTick,
            settleTick: settleTick,
            height: 2.25
        )
        .frame(maxHeight: .infinity, alignment: .top)
        .clipShape(shape)
        .onChange(of: RunState(sessionId: store.sessionId, running: store.running)) { old, new in
            guard old.sessionId == new.sessionId else { return }
            if old.running && !new.running && store.lastStopReason != "cancelled" {
                settleTick += 1
            }
        }
    }
}

#endif
