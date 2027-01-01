#if os(macOS)
import PhotosUI
import SwiftUI

extension MacChatDock {
    // MARK: Primary action button & actions

    var actionGlyph: ActionGlyph {
        if store.running && !hasDraft { return .stop }
        return canSend ? .send(shell: isShell) : .disabled(shell: isShell)
    }

    var actionButton: some View {
        HStack(spacing: 6) {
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
            Image(systemName: "stop.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.textSecondary)
                .frame(width: 28, height: 28)
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.macCardBorder, lineWidth: 1))
                .padding(8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(-8)
        .accessibilityLabel("Stop")
    }

    var primaryControl: some View {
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

    func primaryButton(_ glyph: ActionGlyph) -> some View {
        Button {
            if glyph == .stop { stopTurn() } else { send() }
        } label: {
            primaryGlyph(glyph)
        }
        .buttonStyle(.plain)
        .disabled(glyph.isDisabled)
        .accessibilityLabel(glyph == .stop ? Text("Stop") : (isShell ? Text("Run") : (isBtw ? Text("Ask") : Text("Send"))))
    }

    func steerMenu(_ glyph: ActionGlyph) -> some View {
        Menu {
            Button(action: sendNext) { Label("Send Next", systemImage: "forward.end.fill") }
        } label: {
            primaryGlyph(glyph)
        } primaryAction: {
            send()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .disabled(glyph.isDisabled)
        .accessibilityLabel(Text("Send"))
        .accessibilityAction(named: Text("Send Next"), sendNext)
    }

    func primaryGlyph(_ glyph: ActionGlyph) -> some View {
        let fg: Color
        let fill: Color
        switch glyph {
        case .stop: fg = Theme.macCanvas; fill = Theme.textPrimary
        case .send(let shell): fg = .white; fill = shell ? Theme.shell : Theme.accent
        case .disabled: fg = Theme.textTertiary; fill = Theme.macHoverBg
        }
        return Image(systemName: glyph.symbol)
            .font(.system(size: glyph == .stop ? 11 : 13, weight: .bold))
            .foregroundStyle(fg)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 30, height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(fill))
            .animation(Motion.quick, value: glyph)
    }

    func pickCommand(_ c: AgentCommand) {
        composer.draft = "/" + c.name + " "
        composer.requestFocus()
        Haptics.selection()
    }

    func acceptPromptSuggestion() -> Bool {
        guard let s = activePromptSuggestion else { return false }
        composer.draft = s
        composer.requestFocus()
        return true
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

    func stopTurn() {
        model.cancel(store)
        onStopped()
    }

    func sendQueuedNow() {
        store.composerError = nil
        withAnimation(Motion.layout) {
            model.sendQueued(store)
        }
        onSent()
        sendTick += 1
    }

    func sendNext() {
        if MacVoiceInput.shared.isRecording(for: "chat.\(store.sessionId)") {
            MacVoiceInput.shared.stop(skipFinalDecode: true)
        }
        guard canSend, !isShell, !isBtw else { return }
        store.composerError = nil
        withAnimation(Motion.layout) {
            sendDraft(steer: store.running)
        }
        onSent()
        sendTick += 1
    }

    func send() {
        if MacVoiceInput.shared.isRecording(for: "chat.\(store.sessionId)") {
            MacVoiceInput.shared.stop(skipFinalDecode: true)
        }
        guard canSend else { return }
        store.composerError = nil
        if isBtw {
            let question = String(composer.draft.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
            withAnimation(Motion.layout) {
                model.askSideQuestion(store, question)
                composer.draft = ""
            }
            sendTick += 1
            return
        }
        let wasShell = isShell
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            if wasShell {
                let cmd = String(composer.draft.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                model.runShell(store, command: cmd)
                composer.draft = ""
            } else {
                sendDraft(steer: false)
            }
        }
        onSent()
        sendTick += 1
    }

    func sendDraft(steer: Bool) {
        let text = composer.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        model.send(store, text: text, images: store.unsent.images, files: store.unsent.files, steer: steer)
        composer.draft = ""
        store.unsent.clear()
    }

    func takePasted(_ p: PastedAttachment) {
        switch p {
        case .files(let urls):
            addFiles(PendingFile.load(.success(urls), agent: store.agent, model: model))
        case .image(let data):
            if imageInput, let jpeg = ImageTools.jpeg(data) { store.unsent.images.append(jpeg) }
            else if let png = ImageTools.png(data) { store.unsent.files.append(PendingFile(name: "pasted-image.png", data: png)) }
        }
    }

    func loadPicked(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        pickerItems = []   // the next pick starts empty: one made while these load does not bring them again
        Task {
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self), let jpeg = ImageTools.jpeg(data) {
                    store.unsent.images.append(jpeg)
                }
            }
        }
    }

    func addFiles(_ r: PendingFile.LoadResult) {
        store.unsent.files += r.files
        if let msg = r.errorMessage { store.composerError = msg; Haptics.error() }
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
