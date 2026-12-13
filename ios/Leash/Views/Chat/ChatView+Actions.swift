import SwiftUI

extension ChatView {
    var hasDraft: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty || !files.isEmpty
    }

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

    /// Smaller stop next to send while a draft is waiting; its 28 pt look keeps a 44 pt hit area without growing the row.
    var secondaryStop: some View {
        Button(action: stopTurn) {
            #if os(macOS)
            Image(systemName: "stop.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.textSecondary)
                .frame(width: 28, height: 28)
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.macCardBorder, lineWidth: 1))
                .padding(8)
                .contentShape(Rectangle())
            #else
            Image(systemName: "stop.fill").font(.caption).foregroundStyle(Theme.textSecondary)
                .frame(width: 28, height: 28).overlay(Circle().stroke(Theme.hairline, lineWidth: 1.5))
                .padding(8)
                .contentShape(Rectangle())
            #endif
        }
        .buttonStyle(.plain)
        .padding(-8)
        .accessibilityLabel("Stop")
    }

    /// Stop / send / run share one circle. The plain button and the steer menu are both always mounted with the
    /// same glyph, so the glyph morphs in place in both and only the live one shows (switching it doesn't animate).
    var primaryControl: some View {
        let glyph = actionGlyph
        let menuLive = store.running && model.steers(store.agent) && hasDraft && !isShell && !isBtw
        return ZStack {
            primaryButton(glyph).actionLayer(live: !menuLive)
            steerMenu(glyph).actionLayer(live: menuLive)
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

    // tap: queue for the end of the turn; touch and hold: send right after the current step finishes (without cancelling tools).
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
        #if os(macOS)
        .menuIndicator(.hidden)
        #endif
        .disabled(glyph.isDisabled)
        .accessibilityLabel(Text("Send"))
        .accessibilityAction(named: Text("Send Next"), sendNext)
    }

    func primaryGlyph(_ glyph: ActionGlyph) -> some View {
        #if os(macOS)
        // the Mac's bar: a 30 pt rounded square
        return Image(systemName: glyph.symbol)
            .font(.system(size: glyph == .stop ? 11 : 13, weight: .bold))
            .foregroundStyle(glyphForeground(glyph))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 30, height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(glyphFill(glyph)))
            .animation(Motion.quick, value: glyph)
        #else
        return Image(systemName: glyph.symbol)
            .font(glyph == .stop ? .caption.weight(.bold) : .body.weight(.bold))
            .foregroundStyle(glyphForeground(glyph))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 34, height: 34)
            .background(Circle().fill(glyphFill(glyph)))
            .scaleEffect(glyph.isDisabled ? 0.92 : 1)
            .animation(Motion.quick, value: glyph)
        #endif
    }

    func glyphForeground(_ glyph: ActionGlyph) -> Color {
        switch glyph {
        case .stop:
            #if os(macOS)
            return Theme.macCanvas
            #else
            return Theme.bgBase
            #endif
        case .send: return Color.white
        case .disabled: return Theme.textTertiary
        }
    }

    func glyphFill(_ glyph: ActionGlyph) -> Color {
        switch glyph {
        case .stop: return Theme.textPrimary
        case .send(let shell): return shell ? Theme.shell : Theme.accent
        case .disabled:
            #if os(macOS)
            return Theme.macHoverBg
            #else
            return Theme.hairline
            #endif
        }
    }

    func stopTurn() {
        model.cancel(store)
        stopTick += 1
    }

    /// Inject the draft (plus anything queued) right after the current step finishes, without cancelling running tools.
    func sendNext() {
        #if os(macOS)
        if MacVoiceInput.shared.isRecording(for: "chat.\(store.sessionId)") {
            MacVoiceInput.shared.stop(skipFinalDecode: true)
        }
        #else
        if IOSVoiceInput.shared.isRecording(for: "chat.\(store.sessionId)") {
            IOSVoiceInput.shared.stop(skipFinalDecode: true)
        }
        #endif
        guard canSend, !isShell, !isBtw else { return }
        clearComposerError()
        let wasAtEnd = pinned && lastExactAtEnd
        withAnimation(Motion.layout) {
            sendDraft(steer: store.running)
            pinned = true
        }
        if files.isEmpty { followSend(wasAtEnd: wasAtEnd) }
        sendTick += 1
    }

    func continueInterruptedTurn() {
        clearComposerError()
        let wasAtEnd = pinned && lastExactAtEnd
        withAnimation(Motion.layout) {
            model.continueTurn(store)
            pinned = true
        }
        followSend(wasAtEnd: wasAtEnd)
        sendTick += 1
    }

    func sendQueuedNow() {
        clearComposerError()
        let wasAtEnd = pinned && lastExactAtEnd
        withAnimation(Motion.layout) {
            model.sendQueued(store)
            pinned = true
        }
        followSend(wasAtEnd: wasAtEnd)
        sendTick += 1
    }

    /// The draft clears, the message rises into the transcript and the scroll follows it.
    func send() {
        #if os(macOS)
        if MacVoiceInput.shared.isRecording(for: "chat.\(store.sessionId)") {
            MacVoiceInput.shared.stop(skipFinalDecode: true)
        }
        #else
        if IOSVoiceInput.shared.isRecording(for: "chat.\(store.sessionId)") {
            IOSVoiceInput.shared.stop(skipFinalDecode: true)
        }
        #endif
        guard canSend else { return }
        clearComposerError()
        if isBtw {
            // answered beside the conversation: no steering, no queue, no scroll
            withAnimation(Motion.layout) { model.askSideQuestion(store, btwQuestion); draft = "" }
            sendTick += 1
            return
        }
        let wasAtEnd = pinned && lastExactAtEnd
        #if os(macOS)
        // On macOS, snap the composer height back in one clean frame (no inset-vs-scroll fight) and let
        // MacTranscriptList's CADisplayLink spring own the entire 120fps glide to the sent message.
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            if isShell {
                model.runShell(store, command: shellCommand)
                draft = ""
            } else {
                sendDraft(steer: false)
            }
            pinned = true
        }
        #else
        withAnimation(Motion.layout) {
            if isShell {
                model.runShell(store, command: shellCommand)
                draft = ""
            } else {
                sendDraft(steer: false)
            }
            pinned = true
        }
        #endif
        if isShell || files.isEmpty { followSend(wasAtEnd: wasAtEnd) }
        sendTick += 1
    }

    func clearComposerError() {
        store.composerError = nil
        uploadError = nil
    }

    /// Text, photos and files go out as one message; picked files are stored on the agent's host first and the
    /// prompt points at them. The composer keeps them (and shows why) if an upload fails.
    func sendDraft(steer: Bool) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let imgs = images
        guard !files.isEmpty else {
            model.send(store, text: text, images: imgs, steer: steer)
            draft = ""; images = []
            return
        }
        let picked = files
        uploading = true
        Task {
            defer { uploading = false }
            do {
                var links: [JSON] = []
                for f in picked { links.append(try await model.upload(f, to: store)) }
                withAnimation(Motion.layout) {
                    model.send(store, text: text, images: imgs, attachments: links, steer: steer && store.running)
                    if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
                    if images == imgs { images = [] }
                    files.removeAll { f in picked.contains { $0.id == f.id } }
                }
                if pinned { followSend(wasAtEnd: lastExactAtEnd) }
            } catch {
                store.composerError = error.localizedDescription
                uploadError = store.composerError
                Haptics.error()
            }
        }
    }
}

private extension View {
    /// One of the stacked primary-control layers: only the live one is visible, hit-testable and accessible.
    /// The switch itself never animates, so the two copies never cross-fade.
    func actionLayer(live: Bool) -> some View {
        self
            .animation(nil) { $0.opacity(live ? 1 : 0) }
            .allowsHitTesting(live)
            .accessibilityHidden(!live)
    }
}
