#if os(iOS)
import SwiftUI

extension IOSChatDock {
    // MARK: - Composer slab

    var slab: some View {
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
                            ComposerFileChip(file: f, uploading: false) {
                                Haptics.impact(.light, intensity: 0.6)
                                withAnimation(Motion.quick) {
                                    composer.files.removeAll { $0.id == f.id }
                                }
                                store.composerError = nil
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
                        .disabled(!canWrite)
                        .accessibilityIdentifier("chat-composer-input")
                        .onKeyPress(.return, phases: .down) { press in
                            if press.modifiers.contains(.command) { send(); return .handled }
                            return .ignored
                        }
                        .onKeyPress(.tab, phases: .down) { press in
                            guard press.modifiers.isEmpty, activePromptSuggestion != nil else { return .ignored }
                            acceptPromptSuggestion()
                            return .handled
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
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                if ComposerLogic.showsVoiceButton(
                    running: store.running,
                    draft: composer.draft,
                    isShell: isShell,
                    isBtw: isBtw,
                    recording: iosVoiceCapturing
                ) {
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
        .overlay(alignment: .top) {
            IOSComposerHorizonOverlay(
                store: store,
                hasPendingAttention: trayVisible,
                launchTick: sendTick
            )
        }
        .glassEffect(.regular.tint(slabTint), in: .rect(cornerRadius: Theme.Radius.composer))
        .glassEffectID("slab", in: glassNS)
        .opacity(canWrite ? 1 : 0.5)
        .animation(Motion.quick, value: isShell)
        .animation(Motion.quick, value: isBtw)
        .animation(Motion.quick, value: pickedCommand?.name)
        .animation(Motion.quick, value: store.composerError)
        .animation(Motion.quick, value: iosVoiceCapturing)
        .onChange(of: store.composerError) { _, e in
            if let e { AccessibilityNotification.Announcement(e).post() }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $pickerItems, maxSelectionCount: 4, matching: .images)
    }

    var slabTint: Color {
        if isShell { return Theme.shell.opacity(0.16) }
        if isBtw { return Theme.accent.opacity(0.14) }
        if IOSVoiceInput.shared.isActivelyCapturing(for: "chat.\(store.sessionId)") {
            return Theme.danger.opacity(0.08)
        }
        return .clear
    }

    @ViewBuilder var leadingButton: some View {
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
                if let onSecondOpinion, IOSSecondOpinion.canReview(store: store, model: model) {
                    Divider()
                    Button {
                        Haptics.selection()
                        onSecondOpinion()
                    } label: {
                        Label("Second Opinion", systemImage: "person.2.wave.2")
                    }
                }
            } label: {
                Image(systemName: "plus").font(.body.weight(.semibold)).foregroundStyle(Theme.textSecondary).frame(width: 34, height: 34)
                    .contentTransition(.symbolEffect(.replace))
            }
            .menuOrder(.fixed)
            .customLabelMenu()
            .disabled(!canWrite)
            .accessibilityLabel("Add")
        }
    }

    func composerErrorLine(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
            Text(verbatim: message).foregroundStyle(Theme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { Haptics.selection(); store.composerError = nil } label: {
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

    var btwStatus: some View {
        HStack(spacing: 6) {
            Image(systemName: sideQuestionsFull ? "hourglass" : "bubble.left.and.bubble.right")
            if sideQuestionsFull { Text("Close a side question to ask another") } else { Text("Side question · not added to the conversation") }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(sideQuestionsFull ? Theme.textSecondary : Theme.accent)
        .lineLimit(1).truncationMode(.tail)
        .padding(.horizontal, 8).padding(.top, 4)
    }

    @ViewBuilder var shellStatus: some View {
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

    func commandStatus(_ c: AgentCommand) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "slash.circle")
            Text(verbatim: "/" + c.name + " · " + (c.hint ?? ""))
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(Theme.textSecondary)
        .lineLimit(1).truncationMode(.tail)
        .padding(.horizontal, 8).padding(.top, 4)
    }

    func promptSuggestionBar(_ text: String) -> some View {
        Button {
            acceptPromptSuggestion()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.agentTint(for: store.agent))
                Text(verbatim: text)
                    .font(.subheadline)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.up.left")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        }
        .buttonStyle(.pressable(scale: 0.985))
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: Theme.Radius.row))
        .accessibilityLabel("Accept suggestion")
        .accessibilityValue(text)
    }

    var placeholder: String {
        if !model.isReady(store.agent) { return model.isConnected ? String(localized: "\(model.agentLabel(store.agent)) is not running") : String(localized: "Bridge offline…") }
        if store.running { return String(localized: "Queue a message…") }
        switch store.agent {
        case "claude": return String(localized: "Ask Claude…")
        case "codex": return String(localized: "Ask Codex…")
        default: return String(localized: "Ask Antigravity…")
        }
    }

    // MARK: - Primary action button (send / stop / steer)

    enum ActionGlyph: Equatable {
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

    var actionGlyph: ActionGlyph {
        if store.running && !hasDraft { return .stop }
        return canSend ? .send(shell: isShell) : .disabled(shell: isShell)
    }

    var actionButton: some View {
        HStack(spacing: 8) {
            if store.running && hasDraft {
                secondaryStop.transition(Motion.trailingPop)
            }
            primaryControl
        }
        .animation(Motion.quick, value: store.running)
        .animation(Motion.quick, value: hasDraft)
    }

    var secondaryStop: some View {
        Button(action: stopTurn) {
            Image(systemName: "stop.fill").font(.caption).foregroundStyle(Theme.textSecondary)
                .frame(width: 34, height: 34)
                .overlay(Circle().stroke(Theme.hairline, lineWidth: 1.5))
                .contentShape(Circle())
        }
        .buttonStyle(.pressable)
        .accessibilityLabel("Stop")
    }

    var primaryControl: some View {
        let glyph = actionGlyph
        let menuLive = store.running && model.steers(store.agent) && hasDraft && !isShell && !isBtw
        return ZStack {
            primaryButton(glyph, isActive: !menuLive)
                .animation(nil) { $0.opacity(!menuLive ? 1 : 0) }
                .allowsHitTesting(!menuLive)
                .accessibilityHidden(menuLive)
            steerMenu(glyph, isActive: menuLive)
                .animation(nil) { $0.opacity(menuLive ? 1 : 0) }
                .allowsHitTesting(menuLive)
                .accessibilityHidden(!menuLive)
        }
        .onChange(of: sendTick) { _, _ in
            guard !Platform.reduceMotion else { return }
            launchBounce = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(140))
                launchBounce = false
            }
        }
    }

    func primaryButton(_ glyph: ActionGlyph, isActive: Bool) -> some View {
        Button {
            if glyph == .stop { stopTurn() } else { send() }
        } label: {
            primaryGlyph(glyph)
        }
        .buttonStyle(.pressable)
        .disabled(glyph.isDisabled)
        .accessibilityLabel(glyph == .stop ? Text("Stop") : (isShell ? Text("Run") : (isBtw ? Text("Ask") : Text("Send"))))
        .accessibilityIdentifier(isActive ? "chat-action-button" : "chat-action-button-inactive")
    }

    func steerMenu(_ glyph: ActionGlyph, isActive: Bool) -> some View {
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
        .accessibilityIdentifier(isActive ? "chat-action-button" : "chat-action-steer-inactive")
    }

    func primaryGlyph(_ glyph: ActionGlyph) -> some View {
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
            .scaleEffect(launchBounce ? 1.15 : (glyph.isDisabled ? 0.92 : 1))
            .animation(Motion.quick, value: glyph)
            .animation(.spring(response: 0.28, dampingFraction: 0.52), value: launchBounce)
    }
}
/// Leaf overlay isolating `settleTick` from `IOSChatDock.body` so turn-end settlement never re-evaluates the dock's `glassEffect`s in the same frame.
private struct IOSComposerHorizonOverlay: View {
    let store: ChatStore
    let hasPendingAttention: Bool
    let launchTick: Int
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
            height: 2.0
        )
        .clipShape(Capsule())
        .padding(.horizontal, Theme.Radius.composer * 0.72)
        .padding(.top, 0.5)
        .onChange(of: RunState(sessionId: store.sessionId, running: store.running)) { old, new in
            guard old.sessionId == new.sessionId else { return }
            if old.running && !new.running && store.lastStopReason != "cancelled" {
                settleTick += 1
            }
        }
    }
}

#endif
