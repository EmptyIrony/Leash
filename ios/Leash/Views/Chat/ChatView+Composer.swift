import SwiftUI

extension ChatView {
    /// One tap removes a queued message; its row offers Undo for a few seconds, and so does shaking the phone.
    func removeQueued(_ q: QueuedMessage) {
        model.removeQueued(store, q)
        Haptics.selection()
        AccessibilityNotification.Announcement(String(localized: "Removed")).post()
        guard let undoManager else { return }
        let appModel = model
        undoManager.removeAllActions(withTarget: store)
        undoManager.registerUndo(withTarget: store) { s in
            Task { @MainActor in appModel.undoRemoveQueued(s) }
        }
        // the system's shake alert is titled "Undo " + this
        undoManager.setActionName(String(localized: "Remove Queued Message"))
    }

    /// The draft is a bare "/word" being typed: the commands it could start, Leash's own first, then the agent's in
    /// the order it lists them.
    var paletteMatches: [AgentCommand] {
        guard composerFocused, draft.hasPrefix("/"), !draft.contains(where: \.isWhitespace) else { return [] }
        let q = draft.dropFirst().lowercased()
        var all: [AgentCommand] = []
        if model.asksSideQuestions(store.agent) {
            all.append(AgentCommand(name: "btw", description: String(localized: "Side question · not added to the conversation"), hint: String(localized: "question")))
        }
        // mid-turn a message is steered into the turn or queued, not run as a command
        if !store.running { all += store.commands.filter { $0.name.lowercased() != "btw" } }
        return q.isEmpty ? all : all.filter { $0.name.lowercased().hasPrefix(q) }
    }

    func pickCommand(_ c: AgentCommand) {
        draft = "/" + c.name + " "
        composerFocused = true
        Haptics.selection()
    }

    /// A command was picked (or typed) and takes something: what, where shell mode says where it runs.
    var pickedCommand: AgentCommand? {
        guard !isBtw, draft.hasPrefix("/"), let space = draft.firstIndex(where: \.isWhitespace) else { return nil }
        let name = draft[draft.index(after: draft.startIndex)..<space]
        return store.commands.first { $0.name == name && !($0.hint ?? "").isEmpty }
    }

    func commandStatus(_ c: AgentCommand) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "slash.circle")
            Text(verbatim: "/" + c.name + " · " + (c.hint ?? ""))
        }
        #if os(macOS)
        .font(Theme.MacFont.composerStatus)
        #else
        .font(.caption.weight(.medium))
        #endif
        .foregroundStyle(Theme.textSecondary)
        .lineLimit(1).truncationMode(.tail)
        .padding(.horizontal, 8).padding(.top, 4)
    }

    /// Why a turn ended early, in words (ACP stop reasons); a failed turn's own notice says what went wrong.
    static func stopText(_ reason: String) -> String {
        switch reason {
        case "agent_exited": return String(localized: "Interrupted by restart")
        case "max_tokens": return String(localized: "Stopped: the reply hit its length limit")
        case "max_turn_requests": return String(localized: "Stopped: too many steps in one turn")
        case "refusal": return String(localized: "The agent declined to continue")
        default: return String(localized: "Stopped")   // cancelled, error, …
        }
    }

    static func canContinueStop(_ reason: String) -> Bool {
        reason == "agent_exited" || reason == "max_tokens" || reason == "max_turn_requests" || reason == "error"
    }

    static func lockText(_ by: String) -> String {
        switch by {
        case "cli": return String(localized: "Claude Code in a terminal on your computer is running a task in this conversation. It reopens here when that finishes.")
        case "claude-desktop": return String(localized: "The Claude desktop app is running a task in this conversation. It reopens here when that finishes.")
        case "antigravity": return String(localized: "The Antigravity desktop app is running a task in this conversation. It reopens here when that finishes.")
        default: return String(localized: "Another device is running a task in this conversation. It reopens here when that finishes.")
        }
    }

    /// "!" at the start of the draft switches the composer to shell mode (like Claude Code's CLI).
    var isShell: Bool { draft.hasPrefix("!") }
    /// "/btw …" asks a side question (like Claude Code's /btw), for agents the bridge can fork (Claude Code).
    var isBtw: Bool {
        guard model.asksSideQuestions(store.agent), draft.lowercased().hasPrefix("/btw") else { return false }
        return draft.count == 4 || draft.dropFirst(4).first?.isWhitespace == true
    }
    var btwQuestion: String { String(draft.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines) }
    var sideQuestionsFull: Bool { store.sideQuestions.count >= AppModel.maxSideQuestions }
    var shellCommand: String { String(draft.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines) }

    var canSend: Bool {
        guard model.isReady(store.agent) && store.attached else { return false }
        // not held back by a running turn: that is what side questions are for
        if isBtw { return !btwQuestion.isEmpty && !sideQuestionsFull }
        if isShell { return !shellCommand.isEmpty && !store.running && !store.shellRunning }
        if uploading { return false }
        return !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty || !files.isEmpty
    }
    var composerEnabled: Bool { model.isReady(store.agent) && store.attached }

    var slab: some View {
        #if os(iOS)
        let voiceOwner = "chat.\(store.sessionId)"
        let iosVoiceActive = IOSVoiceInput.shared.isRecording(for: voiceOwner)
        let iosVoiceCapturing = IOSVoiceInput.shared.isActivelyCapturing(for: voiceOwner)
        #endif
        return VStack(alignment: .leading, spacing: 8) {
            if let e = store.composerError { composerErrorLine(e).transition(Motion.reveal) }
            #if os(iOS)
            if iosVoiceCapturing {
                IOSVoiceStatusBar(
                    ownerID: voiceOwner,
                    draft: $draft,
                    tint: Theme.agentTint(for: store.agent),
                    onError: { store.composerError = $0 }
                )
                .transition(Motion.reveal)
            }
            #endif
            if isShell { shellStatus.transition(Motion.reveal) }
            if isBtw { btwStatus.transition(Motion.reveal) }
            if let c = pickedCommand { commandStatus(c).transition(Motion.reveal) }
            if (!images.isEmpty || !files.isEmpty) && !isShell && !isBtw {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(images.enumerated()), id: \.offset) { i, d in
                            if let ui = PlatformImage(data: d) {
                                Image(platformImage: ui).resizable().scaledToFill().frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
                                    .overlay(alignment: .topTrailing) {
                                        Button { images.remove(at: i) } label: {
                                            Image(systemName: "xmark.circle.fill").foregroundStyle(Color.white, Color.black.opacity(0.6))
                                        }
                                        .offset(x: 4, y: -4)
                                        .accessibilityLabel("Remove photo")
                                    }
                            }
                        }
                        ForEach(files) { f in
                            ComposerFileChip(file: f, uploading: uploading) {
                                files.removeAll { $0.id == f.id }
                                if let e = uploadError, store.composerError == e { store.composerError = nil }
                                uploadError = nil
                            }
                        }
                    }
                    .padding(.top, 4).padding(.horizontal, 2)
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                leadingButton
                ZStack(alignment: .topLeading) {
                    TextField(placeholder, text: $draft, axis: .vertical)
                        .lineLimit(1...8)
                        .font(isShell ? .body.monospaced() : .body)
                        .autocorrectionDisabled(isShell)
                        #if os(iOS)
                        .textInputAutocapitalization(isShell ? .never : .sentences)
                        .keyboardType(isShell ? .asciiCapable : .default)
                        #else
                        // Return sends, Shift- or Option-Return starts a new line (composerKeys). onSubmit, not a key press: an
                        // input method uses Return to confirm what is being composed, and that must not send
                        .textFieldStyle(.plain)
                        .onSubmit { send(); composerFocused = true }
                        #endif
                        .focused($composerFocused)
                        #if os(macOS)
                        // macOS .body is 13 pt: symmetric vertical padding centres single-line text optically with the 34 pt buttons
                        .padding(.vertical, 6)
                        #else
                        // one line is exactly as tall as the 34 pt buttons; more lines grow upward with the buttons staying
                        // on the last line (the HStack is bottom-aligned). The line box reserves descender room, so the
                        // glyphs sit ~2 pt above its centre: the padding is shifted down by that to centre them optically
                        // on the + and send circles.
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                        .opacity(iosVoiceActive ? 0 : 1)
                        .allowsHitTesting(!iosVoiceActive)
                        #endif
                        .frame(minHeight: 34)
                        .disabled(!composerEnabled)
                        .onKeyPress(.return, phases: .down) { press in
                            if press.modifiers.contains(.command) { send(); return .handled }
                            return .ignored
                        }
                    #if os(iOS)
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
                    #endif
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                #if os(iOS)
                if !isShell && !isBtw {
                    IOSVoiceButton(
                        ownerID: voiceOwner,
                        draft: $draft,
                        enabled: composerEnabled,
                        onStartCapture: {
                            composerFocused = false
                            clearComposerError()
                        },
                        onError: { store.composerError = $0 },
                        onMissingApiKey: {}
                    )
                }
                #endif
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
        #if os(iOS)
        .animation(Motion.quick, value: iosVoiceCapturing)
        #endif
        .onChange(of: store.composerError) { _, e in
            if let e { AccessibilityNotification.Announcement(e).post() }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $pickerItems, maxSelectionCount: 4, matching: .images)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { addFiles(PendingFile.load($0)) }
    }

    /// Files picked or pasted; the ones that can't go are named in the composer.
    func addFiles(_ r: (files: [PendingFile], tooLarge: [String], unreadable: [String])) {
        files += r.files
        if !r.tooLarge.isEmpty { store.composerError = String(localized: "Files over 25 MB can't be attached: \(r.tooLarge.joined(separator: ", "))"); Haptics.error() }
        else if !r.unreadable.isEmpty { store.composerError = String(localized: "Couldn't read: \(r.unreadable.joined(separator: ", "))"); Haptics.error() }
    }

    var slabTint: Color {
        if isShell { return Theme.shell.opacity(0.16) }
        if isBtw { return Theme.accent.opacity(0.14) }
        #if os(iOS)
        if IOSVoiceInput.shared.isActivelyCapturing(for: "chat.\(store.sessionId)") {
            return Theme.danger.opacity(0.08)
        }
        #endif
        return .clear   // plain Liquid Glass, as the system's search field
    }

    /// "+" menu (photos, files, side question); in shell or side-question mode a button that leaves the mode.
    @ViewBuilder var leadingButton: some View {
        if isBtw {
            Button { draft = String(draft.dropFirst(4)).trimmingCharacters(in: .whitespaces); Haptics.selection() } label: {
                Image(systemName: "bubble.left.and.bubble.right.fill").font(.body.weight(.semibold)).foregroundStyle(Theme.accent).frame(width: 34, height: 34)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Leave side question")
        } else if isShell {
            Button { draft.removeFirst(); Haptics.selection() } label: {
                Image(systemName: "terminal.fill").font(.body.weight(.semibold)).foregroundStyle(Theme.shell).frame(width: 34, height: 34)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Leave shell mode")
        } else {
            Menu {
                if imageInput {
                    Button { showPhotoPicker = true } label: { Label("Photo Library", systemImage: "photo.on.rectangle") }
                }
                Button { showFileImporter = true } label: { Label("Choose Files", systemImage: "folder") }
                if model.asksSideQuestions(store.agent) {
                    Divider()
                    Button { draft = "/btw " + draft; composerFocused = true } label: { Label("Ask a side question", systemImage: "bubble.left.and.bubble.right") }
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

    /// What went wrong with what is in the composer (ChatStore.composerError); the × puts it away.
    func composerErrorLine(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
            Text(verbatim: message).foregroundStyle(Theme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
            // a 20 pt glyph with a 44 pt hit area that doesn't grow the line
            Button { store.composerError = nil; uploadError = nil } label: {
                Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(Theme.textSecondary)
                    .frame(width: 20, height: 20)
                    .padding(12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .padding(-12)
            .accessibilityLabel("Dismiss")
        }
        #if os(macOS)
        .font(Theme.MacFont.composerStatus)
        #else
        .font(.caption.weight(.medium))
        #endif
        .padding(.leading, 8).padding(.trailing, 4).padding(.top, 4)
    }

    /// What a side question is, or why another one can't be asked yet.
    var btwStatus: some View {
        HStack(spacing: 6) {
            Image(systemName: sideQuestionsFull ? "hourglass" : "bubble.left.and.bubble.right")
            if sideQuestionsFull { Text("Close a side question to ask another") } else { Text("Side question · not added to the conversation") }
        }
        #if os(macOS)
        .font(Theme.MacFont.composerStatus)
        #else
        .font(.caption.weight(.medium))
        #endif
        .foregroundStyle(sideQuestionsFull ? Theme.textSecondary : Theme.accent)
        .lineLimit(1).truncationMode(.tail)
        .padding(.horizontal, 8).padding(.top, 4)
    }

    /// Where the command runs, or why it can't run yet.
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
        #if os(macOS)
        .font(Theme.MacFont.composerStatus)
        #else
        .font(.caption.weight(.medium))
        #endif
        .foregroundStyle(store.running ? Theme.textSecondary : Theme.shell)
        .lineLimit(1).truncationMode(.middle)
        .padding(.horizontal, 8).padding(.top, 4)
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
}
