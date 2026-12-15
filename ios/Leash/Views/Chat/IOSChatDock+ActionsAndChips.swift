#if os(iOS)
import SwiftUI
import PhotosUI

extension IOSChatDock {
    // MARK: - Actions

    func clearComposerError() {
        store.composerError = nil
        composer.uploadError = nil
    }

    func stopTurn() {
        model.cancel(store)
        stopTick += 1
        onStopped()
    }

    func pickCommand(_ c: AgentCommand) {
        composer.draft = "/" + c.name + " "
        composerFocused = true
        Haptics.selection()
    }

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
        undoManager.setActionName(String(localized: "Remove Queued Message"))
    }

    func sendQueuedNow() {
        clearComposerError()
        model.sendQueued(store)
        sendTick += 1
        onSent()
    }

    func sendNext() {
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

    func send() {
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

    func sendDraft(steer: Bool) {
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

    func loadPicked(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task {
            var decoded: [IOSDraftImage] = []
            for item in items {
                if let raw = try? await item.loadTransferable(type: Data.self) {
                    let built = await IOSEfficiencyExecutor.run { IOSDraftImage.make(from: raw) }
                    if let built { decoded.append(built) }
                }
            }
            if !decoded.isEmpty {
                withAnimation(Motion.quick) { composer.images.append(contentsOf: decoded) }
            }
            pickerItems = []
        }
    }

    func addFiles(_ r: (files: [PendingFile], tooLarge: [String], unreadable: [String])) {
        if !r.files.isEmpty {
            withAnimation(Motion.quick) { composer.files += r.files }
        }
        if !r.tooLarge.isEmpty { store.composerError = String(localized: "Files over 25 MB can't be attached: \(r.tooLarge.joined(separator: ", "))"); Haptics.error() }
        else if !r.unreadable.isEmpty { store.composerError = String(localized: "Couldn't read: \(r.unreadable.joined(separator: ", "))"); Haptics.error() }
    }

    // MARK: - Selector chips

    var chipRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if store.modelOption != nil || store.effortOption != nil { modelEffortChip }
                modeChip
                quotaChip
                contextChip
                if !store.running && composerFocused && store.latestTurnStats != nil {
                    IOSSettledTelemetryChip(store: store)
                }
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

    var modelEffortChip: some View {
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

    @ViewBuilder var quotaChip: some View {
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

    @ViewBuilder var contextChip: some View {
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

    @ViewBuilder var modeChip: some View {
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

    func effortIcon(_ v: String?) -> String {
        switch v {
        case "low": return "gauge.with.dots.needle.33percent"
        case "medium": return "gauge.with.dots.needle.50percent"
        case "high": return "gauge.with.dots.needle.67percent"
        default: return "gauge.with.dots.needle.100percent"
        }
    }

    func modeIcon(_ v: String) -> String {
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
