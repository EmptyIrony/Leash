#if os(macOS)
import SwiftUI
import UniformTypeIdentifiers

extension ChatView {
    // MARK: Mac dock: the trays and one desktop composer card, floating Liquid Glass over the solid transcript

    @ViewBuilder func macDock(_ commands: [AgentCommand]) -> some View {
        GlassEffectContainer(spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                if let req = permissionRequests.first {
                    ApprovalTray(request: req, index: 1, total: permissionRequests.count, openFile: { fileToOpen = $0 })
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
                              edit: { model.unqueue(store, $0); composerFocused = true },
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
                            .glassEffectID("telemetry", in: glassNS)
                            .glassEffectTransition(.materialize)
                        Spacer(minLength: 0)
                    }
                    .transition(Motion.tray)
                }
                macComposer
            }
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
    }

    var macComposerShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Theme.Radius.composer, style: .continuous)
    }

    /// One Liquid Glass card: what the composer is in (shell, side question, a command, an error) and the
    /// attachments on top, the field, and a control bar along the bottom (+, model and effort, mode, quota, context,
    /// send). A focus ring only while typing; at rest the glass's own edge is enough.
    var macComposer: some View {
        VStack(alignment: .leading, spacing: 0) {
            macComposerBanners
            macComposerField
            macComposerBar
        }
        .overlay {
            LivingHorizonBar(
                store: store,
                hasPendingAttention: trayVisible,
                launchTick: sendTick,
                settleTick: settleTick,
                height: 2.25
            )
            .frame(maxHeight: .infinity, alignment: .top)
            .clipShape(macComposerShape)
        }
        .onAppear { observedSessionId = store.sessionId }
        .onChange(of: store.sessionId) { _, next in observedSessionId = next }
        .onChange(of: store.running) { wasRunning, isRunning in
            guard observedSessionId == store.sessionId else { return }
            if wasRunning && !isRunning && store.lastStopReason != "cancelled" {
                settleTick += 1
            }
        }
        .glassEffect(.regular.tint(isDropTargeted ? Theme.accent.opacity(0.16) : macComposerTint), in: .rect(cornerRadius: Theme.Radius.composer))
        .glassEffectID("slab", in: glassNS)
        .overlay {
            if isDropTargeted {
                macComposerShape
                    .strokeBorder(AgentAura.color(for: store.agent), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .allowsHitTesting(false)
            } else if composerFocused {
                macComposerShape
                    .strokeBorder(macComposerFocusGradient, lineWidth: 1.4)
                    .opacity((store.running || trayVisible) ? 0.42 : 1.0)
                    .allowsHitTesting(false)
            }
        }
        .macGlassShadow(
            cornerRadius: Theme.Radius.composer,
            color: composerFocused ? AgentAura.color(for: store.agent).opacity(0.14) : .black.opacity(0.06),
            radius: composerFocused ? 18 : 10,
            y: 4
        )
        .animation(Motion.quick, value: isShell)
        .animation(Motion.quick, value: isBtw)
        .animation(Motion.quick, value: pickedCommand?.name)
        .animation(Motion.quick, value: store.composerError)
        .animation(Motion.quick, value: composerFocused)
        .onChange(of: store.composerError) { _, e in
            if let e { AccessibilityNotification.Announcement(e).post() }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $pickerItems, maxSelectionCount: 4, matching: .images)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { addFiles(PendingFile.load($0, agent: store.agent, model: model)) }
    }

    /// Handles Finder drag-and-drop onto the macOS composer card.
    func handleMacDrop(_ providers: [NSItemProvider]) -> Bool {
        guard composerEnabled, !isShell, !isBtw else { return false }
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }
        for provider in fileProviders {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                else if let u = item as? URL { url = u }
                else { url = nil }
                guard let url else { return }
                Task { @MainActor in
                    let ext = url.pathExtension.lowercased()
                    let isImg = ["png", "jpg", "jpeg", "webp", "heic", "tiff", "gif"].contains(ext)
                    if isImg, imageInput, let data = try? Data(contentsOf: url), let jpeg = ImageTools.jpeg(data) {
                        withAnimation(Motion.quick) { images.append(jpeg) }
                    } else {
                        withAnimation(Motion.quick) { addFiles(PendingFile.load(.success([url]), agent: store.agent, model: model)) }
                    }
                }
            }
        }
        return true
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

    /// Vibrant interactive starter shown inside an empty macOS conversation so anyone can start with 1 click.
    var macEmptyStarter: some View {
        let starters: [(icon: String, title: LocalizedStringKey, prompt: String)] = [
            ("map.fill", "Explain this project", String(localized: "Give me a concise overview of this project's structure, key files, and how everything fits together.")),
            ("clock.arrow.circlepath", "Review recent changes", String(localized: "Summarize recent git changes and uncommitted work in this folder, highlighting anything risky.")),
            ("ant.fill", "Find bugs & edge cases", String(localized: "Inspect the codebase for subtle bugs, race conditions, or error-handling gaps.")),
            ("sparkles", "Suggest improvements", String(localized: "Identify the highest-impact performance or UX improvements we can make next."))
        ]

        return VStack(spacing: 24) {
            VStack(spacing: 12) {
                MacAgentOrb(agent: store.agent, size: 54, pulsing: false)
                Group {
                    switch store.agent {
                    case "claude": Text("What shall we build with Claude?")
                    case "codex": Text("What shall we build with Codex?")
                    default: Text("What shall we build with Antigravity?")
                    }
                }
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Theme.textPrimary)

                if let cwd = store.cwd, !cwd.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.accent)
                        Text(verbatim: model.shortPath(cwd, agent: store.agent))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(Theme.macSunkenBg, in: Capsule())
                    .overlay { Capsule().strokeBorder(Theme.macSunkenBorder) }
                }
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(Array(starters.enumerated()), id: \.offset) { _, s in
                    Button {
                        draft = s.prompt
                        send()
                        composerFocused = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: s.icon)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(AgentAura.color(for: store.agent))
                                .frame(width: 28, height: 28)
                                .background(AgentAura.color(for: store.agent).opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            Text(s.title)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.macSunkenBorder) }
                        .macHover(cornerRadius: 12)
                        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.pressable(scale: 0.985))
                    .disabled(!composerEnabled)
                }
            }
            .frame(maxWidth: 560)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 56)
    }

    var macComposerFocusBorder: Color {
        isShell ? Theme.shell.opacity(0.65) : Theme.accent.opacity(0.55)
    }

    var macHasAttachments: Bool { (!images.isEmpty || !files.isEmpty) && !isShell && !isBtw }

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
            ForEach(Array(images.enumerated()), id: \.offset) { i, d in
                if let ui = PlatformImage(data: d) {
                    Image(platformImage: ui).resizable().scaledToFill().frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.macSunkenBorder, lineWidth: 1))
                        .overlay(alignment: .topTrailing) {
                            Button { images.remove(at: i) } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(Color.white, Color.black.opacity(0.6))
                            }
                            .buttonStyle(.plain)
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
    }

    var activePromptSuggestion: String? {
        guard composerEnabled, !store.running, !trayVisible,
              draft.isEmpty, images.isEmpty, files.isEmpty, store.queued.isEmpty,
              let s = store.promptSuggestions.first, !s.isEmpty else { return nil }
        return s
    }

    func acceptPromptSuggestion() -> Bool {
        guard let s = activePromptSuggestion else { return false }
        draft = s
        composerFocused = true
        return true
    }

    var macComposerField: some View {
        let voiceOwner = "chat.\(store.sessionId)"
        let voiceActive = MacVoiceInput.shared.isRecording(for: voiceOwner)
        let suggestion = voiceActive ? nil : activePromptSuggestion
        return ZStack(alignment: .topLeading) {
            TextField(suggestion == nil ? placeholder : "", text: $draft, axis: .vertical)
                .lineLimit(1...10)
                .font(isShell ? Theme.MacFont.composerMono : Theme.MacFont.composer)
                .lineSpacing(4)
                .autocorrectionDisabled(isShell)
                // Return sends, Shift- or Option-Return starts a new line (composerKeys). onSubmit, not a key press: an
                // input method uses Return to confirm what is being composed, and that must not send
                .textFieldStyle(.plain)
                .onSubmit { send(); composerFocused = true }
                .focused($composerFocused)
                .disabled(!composerEnabled)
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.command) { send(); return .handled }
                    return .ignored
                }
                .opacity(voiceActive ? 0 : 1)
                .allowsHitTesting(!voiceActive)

            if let suggestion {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: suggestion)
                        .font(Theme.MacFont.composer)
                        .lineSpacing(4)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .allowsHitTesting(false)
                    Spacer(minLength: 4)
                    Button {
                        _ = acceptPromptSuggestion()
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
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if voiceActive {
                MacVoiceInPlaceField(
                    ownerID: voiceOwner,
                    font: Theme.MacFont.composer,
                    tint: AgentAura.color(for: store.agent),
                    onTapToEdit: { composerFocused = true }
                )
            }
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
        .frame(maxWidth: .infinity, minHeight: 42, alignment: .topLeading)
        // a click in the card's margin around the text also puts the cursor in the field
        .background {
            Color.clear.contentShape(Rectangle())
                .onTapGesture { if composerEnabled { composerFocused = true } }
        }
        .opacity(composerEnabled ? 1 : 0.5)
    }
}
#endif
