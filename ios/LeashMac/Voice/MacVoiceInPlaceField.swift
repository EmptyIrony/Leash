import SwiftUI

// MARK: - Unified In-Place Per-Glyph Optical Dictation & Crystallize Surface

/// Renders directly inside the composer text area while recording & polishing (zero duplicate boxes,
/// zero sweeping bars, strictly contained within glyph geometry):
/// - Already-typed prefix and previously locked sentences sit calmly in place.
/// - Live spoken words emerge character-by-character from soft optical blur into translucent provisional ink.
/// - When SMART mode refines wording or punctuation, text never erases or re-types: unchanged provisional
///   glyphs ripple smoothly into crisp 100% ink in reading order while ONLY revised/inserted glyphs softly
///   focus-bloom in-place with an understated agent tint.
struct MacVoiceInPlaceField: View {
    let ownerID: String
    var font: Font = Theme.MacFont.composer
    var tint: Color = Theme.accent
    /// Starting height matching the composer text field before first layout measurement so frame 1 does not jump.
    var initialHeight: CGFloat = 22
    var onTapToEdit: () -> Void = {}

    private var voice: MacVoiceInput { .shared }
    @State private var measuredHeight: CGFloat = 0
    private let maxScrollHeight: CGFloat = 220

    private struct TokenItem: Identifiable {
        let id: String
        let text: String
    }

    private struct StaticChunk: Identifiable {
        let id: Int
        let text: String
    }

    private static let breakAfterChars: Set<Character> = [
        "/", "-", "_", ".", "?", "&", "=", ":", ",", ";", "\\", "|", "+", "#", "@", "(", ")", "[", "]", "{", "}"
    ]

    /// Splits a short trailing line into word-level tokens so inline dictation continues on the same line
    /// without creating per-character SwiftUI views.
    private static func inlineChunks(_ text: String) -> [StaticChunk] {
        var out: [StaticChunk] = []
        var buf = ""
        var nextID = 0
        func flush() {
            if !buf.isEmpty {
                out.append(StaticChunk(id: nextID, text: buf))
                nextID += 1
                buf = ""
            }
        }
        for ch in text {
            if ch == " " || ch == "\t" || breakAfterChars.contains(ch) {
                buf.append(ch)
                flush()
            } else {
                buf.append(ch)
                let isWide = ch.unicodeScalars.first.map { $0.value > 0x2E7F } ?? false
                if (isWide && buf.count >= 4) || buf.count >= 12 { flush() }
            }
        }
        flush()
        return out
    }

    private static func splitStaticBase(_ text: String) -> (priorBlock: String, inlineTail: String) {
        guard !text.isEmpty else { return ("", "") }
        if let nl = text.lastIndex(of: "\n") {
            return (String(text[..<nl]), String(text[text.index(after: nl)...]))
        }
        return ("", text)
    }

    private var scrollToken: String {
        "\(voice.liveSettledText.count)-\(voice.liveRevealedText.count)-\(voice.polishSweepTick)"
    }

    private var emergingTokens: [TokenItem] {
        Array(voice.liveRevealedText).enumerated().map { idx, ch in
            TokenItem(id: "\(idx)-\(ch)", text: String(ch))
        }
    }

    private var needsJoinSpace: Bool {
        let s = voice.liveSettledText
        let e = voice.liveRevealedText
        guard !s.isEmpty, !e.isEmpty else { return false }
        let combined = GeminiLiveTranscribeClient.combineTranscript(committed: s, interim: e)
        return combined.count == s.count + e.count + 1
    }

    private var microphoneConnectingLabel: String {
        if let name = voice.connectingDeviceName, !name.isEmpty {
            return voice.isSlowMicrophoneHandshake
                ? "正在等待「\(name)」连接，点击可取消…"
                : "正在连接「\(name)」…"
        }
        return voice.isSlowMicrophoneHandshake
            ? "正在等待麦克风连接，点击可取消…"
            : "正在连接麦克风…"
    }

    var body: some View {
        let prefix = voice.activeBasePrefix
        let settled = voice.liveSettledText
        let emerging = emergingTokens
        let hasAnyText = !prefix.isEmpty || !settled.isEmpty || !emerging.isEmpty

        Group {
            if !hasAnyText {
                HStack(spacing: 8) {
                    if voice.isPreparingMicrophone || voice.isConnecting || voice.isFinalizing {
                        ProgressView()
                            .controlSize(.small)
                            .tint(tint)
                    } else {
                        MacVoiceListeningDot()
                    }
                    Text(
                        voice.isPreparingMicrophone
                            ? microphoneConnectingLabel
                            : (voice.isFinalizing ? "正在整理标点…" : (voice.isConnecting ? "正在连接 AI Studio…" : "正在聆听，请说话…"))
                    )
                    .font(font)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                }
            } else {
                let settledChars = Array(settled)
                let changedIndices = voice.polishedChangedIndices
                let cascadeStart = voice.polishCascadeStartIndex
                let tick = voice.polishSweepTick
                // Show the entire unshortened base text cheaply: prior lines render as one Text, and only the
                // trailing line + newly spoken/revised glyphs enter MacVoiceWrapLayout.
                let firstAnimatedIdx = min(settledChars.count, min(cascadeStart, changedIndices.min() ?? settledChars.count))
                let lockedSettledStr = firstAnimatedIdx > 0 ? String(settledChars[0..<firstAnimatedIdx]) : ""
                let combinedStatic = prefix + lockedSettledStr
                let (priorBlock, inlineTail) = Self.splitStaticBase(combinedStatic)
                let tailAsSingleText = inlineTail.count > 200
                let tailChunks = (inlineTail.isEmpty || tailAsSingleText) ? [] : Self.inlineChunks(inlineTail)
                let isScrollable = measuredHeight > maxScrollHeight

                VStack(alignment: .leading, spacing: 6) {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: isScrollable) {
                            VStack(alignment: .leading, spacing: 4) {
                                if !priorBlock.isEmpty {
                                    Text(verbatim: priorBlock)
                                        .font(font)
                                        .lineSpacing(4)
                                        .foregroundStyle(Theme.textPrimary)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }

                                MacVoiceWrapLayout(lineSpacing: 4) {
                                    if tailAsSingleText {
                                        Text(verbatim: inlineTail)
                                            .font(font)
                                            .lineSpacing(4)
                                            .foregroundStyle(Theme.textPrimary)
                                    } else if !tailChunks.isEmpty {
                                        ForEach(tailChunks) { chunk in
                                            Text(verbatim: chunk.text)
                                                .font(font)
                                                .foregroundStyle(Theme.textPrimary)
                                        }
                                    }

                                    if firstAnimatedIdx < settledChars.count {
                                        ForEach(firstAnimatedIdx..<settledChars.count, id: \.self) { idx in
                                            let ch = settledChars[idx]
                                            let isRevised = changedIndices.contains(idx)
                                            let isNewlySettled = idx >= cascadeStart
                                            let relativeStep = max(0, idx - cascadeStart)
                                            MacSettledGlyph(
                                                text: String(ch),
                                                font: font,
                                                tint: tint,
                                                role: isRevised ? .revised : (isNewlySettled ? .newlySettled : .locked),
                                                sweepTick: tick,
                                                staggerStep: isRevised ? min(idx, relativeStep) : relativeStep
                                            )
                                        }
                                    }

                                    if needsJoinSpace {
                                        Text(verbatim: " ")
                                            .font(font)
                                    }

                                    ForEach(Array(emerging.enumerated()), id: \.element.id) { idx, token in
                                        MacBlurRevealChar(
                                            text: token.text,
                                            font: font,
                                            tint: tint,
                                            settledOpacity: voice.usingAIStudio ? 0.68 : 1.0,
                                            isFinalizing: voice.isFinalizing,
                                            phaseIndex: idx
                                        )
                                    }

                                    // Soft sound-reactive live caret (hides while waiting for mic or during post-stop crystallize tail)
                                    if !voice.isShowingPolishCompletion && !voice.isPreparingMicrophone {
                                        MacVoiceLiveCaret(color: voice.isFinalizing ? tint : Theme.danger)
                                            .id("macVoiceCaret")
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
                                measuredHeight = newHeight
                            }
                        }
                        .scrollDisabled(!isScrollable)
                        .frame(maxWidth: .infinity)
                        .frame(height: measuredHeight > 0 ? min(max(measuredHeight, 22), maxScrollHeight) : min(max(initialHeight, 22), maxScrollHeight))
                        .onChange(of: scrollToken) { _, _ in
                            guard measuredHeight > maxScrollHeight else { return }
                            withAnimation(.easeOut(duration: 0.15)) {
                                proxy.scrollTo("macVoiceCaret", anchor: .bottom)
                            }
                        }
                    }
                    .clipped()

                    if voice.isPreparingMicrophone {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(tint)
                            Text(microphoneConnectingLabel)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.textTertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    } else if voice.isConnecting && settled.isEmpty && emerging.isEmpty {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(tint)
                            Text("正在连接 AI Studio…")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.textTertiary)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if voice.isShowingPolishCompletion || voice.isPreparingMicrophone {
                voice.stop(skipFinalDecode: true)
            } else {
                voice.stop()
            }
            onTapToEdit()
        }
    }
}

/// Leaf audio-reactive dot so 60Hz `voice.audioLevel` ticks never re-evaluate the wrap layout or blur glyphs.
private struct MacVoiceListeningDot: View {
    var body: some View {
        let level = MacVoiceInput.shared.audioLevel
        Circle()
            .fill(Theme.danger)
            .frame(width: 7, height: 7)
            .scaleEffect(0.85 + level * 0.45)
            .shadow(color: Theme.danger.opacity(0.55), radius: 4)
            .animation(.interactiveSpring(response: 0.16, dampingFraction: 0.72), value: level)
    }
}

/// Leaf audio-reactive caret isolated from the per-glyph blur-reveal tree.
private struct MacVoiceLiveCaret: View {
    let color: Color

    var body: some View {
        let level = MacVoiceInput.shared.audioLevel
        Capsule()
            .fill(color)
            .frame(width: 2, height: 16)
            .opacity(0.55 + level * 0.45)
            .padding(.leading, 2)
            .padding(.top, 2)
            .animation(.interactiveSpring(response: 0.16, dampingFraction: 0.72), value: level)
    }
}

/// Pure per-glyph Apple optical settle:
/// - `.locked`: already-settled earlier text — completely still, 0 motion.
/// - `.newlySettled`: unchanged provisional glyph crystallizing smoothly from translucent mist to crisp ink
///   in reading order (~12ms per glyph, no color flash, no bar).
/// - `.revised`: newly inserted punctuation or corrected glyph softly focus-blooming in-place with an
///   understated tinted ink settle.
private struct MacSettledGlyph: View {
    enum Role: Equatable {
        case locked
        case newlySettled
        case revised
    }

    let text: String
    let font: Font
    let tint: Color
    let role: Role
    let sweepTick: UInt64
    let staggerStep: Int

    @State private var settled: Bool
    @State private var activeRole: Role

    init(text: String, font: Font, tint: Color, role: Role, sweepTick: UInt64, staggerStep: Int) {
        self.text = text
        self.font = font
        self.tint = tint
        self.role = role
        self.sweepTick = sweepTick
        self.staggerStep = staggerStep
        self._settled = State(initialValue: role == .locked)
        self._activeRole = State(initialValue: role)
    }

    var body: some View {
        let blurRadius: CGFloat = settled ? 0 : (activeRole == .revised ? 4.4 : 0.9)
        let yOffset: CGFloat = settled ? 0 : (activeRole == .revised ? 2.4 : 0.9)
        let scale: CGFloat = settled ? 1.0 : (activeRole == .revised ? 0.93 : 0.985)
        let alpha: Double = settled ? 1.0 : (activeRole == .revised ? 0.14 : 0.66)
        let color: Color = (!settled && activeRole == .revised) ? tint : Theme.textPrimary

        Text(verbatim: text)
            .font(font)
            .foregroundStyle(color)
            .opacity(alpha)
            .blur(radius: blurRadius)
            .scaleEffect(scale)
            .offset(y: yOffset)
            .onAppear {
                if role != .locked && !settled {
                    animateToSettled(for: role)
                }
            }
            .onChange(of: sweepTick) { _, _ in
                guard role != .locked else {
                    activeRole = .locked
                    settled = true
                    return
                }
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) {
                    activeRole = role
                    settled = false
                }
                let nextRole = role
                DispatchQueue.main.async {
                    animateToSettled(for: nextRole)
                }
            }
    }

    private func animateToSettled(for targetRole: Role) {
        let delay = min(Double(staggerStep) * 0.013, 0.30)
        let anim: Animation = targetRole == .revised
            ? .spring(response: 0.42, dampingFraction: 0.85)
            : .easeOut(duration: 0.28)
        withAnimation(anim.delay(delay)) {
            settled = true
        }
    }
}

private struct MacBlurRevealChar: View {
    let text: String
    let font: Font
    let tint: Color
    var settledOpacity: Double = 1.0
    var isFinalizing: Bool = false
    var phaseIndex: Int = 0

    @State private var revealed = false
    @State private var breathLow = false

    var body: some View {
        let baseOpacity = revealed ? settledOpacity : 0
        let effectiveOpacity = (isFinalizing && revealed)
            ? (breathLow ? max(0.46, settledOpacity - 0.18) : min(0.86, settledOpacity + 0.14))
            : baseOpacity

        Text(verbatim: text)
            .font(font)
            .foregroundStyle(revealed ? Theme.textPrimary : tint)
            .blur(radius: revealed ? 0 : 5.5)
            .opacity(effectiveOpacity)
            .scaleEffect(revealed ? 1 : 0.92)
            .offset(y: revealed ? 0 : 3.5)
            .onAppear {
                withAnimation(.spring(response: 0.40, dampingFraction: 0.84)) {
                    revealed = true
                }
                if isFinalizing { startBreathing() }
            }
            .onChange(of: isFinalizing) { _, active in
                if active {
                    startBreathing()
                } else {
                    withAnimation(.easeOut(duration: 0.18)) {
                        breathLow = false
                    }
                }
            }
    }

    private func startBreathing() {
        let delay = Double(phaseIndex % 16) * 0.035
        withAnimation(.easeInOut(duration: 0.72).repeatForever(autoreverses: true).delay(delay)) {
            breathLow = true
        }
    }
}

/// Lightweight wrapping inline flow layout for per-character blur-reveal animation (zero inter-char gap).
private struct MacVoiceWrapLayout: Layout {
    var lineSpacing: CGFloat = 3

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 520
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineH: CGFloat = 0
        var usedW: CGFloat = 0

        for sub in subviews {
            var sz = sub.sizeThatFits(.unspecified)
            if maxW.isFinite && sz.width > maxW {
                if x > 0 {
                    y += lineH + lineSpacing
                    x = 0
                    lineH = 0
                }
                let constrained = sub.sizeThatFits(ProposedViewSize(width: maxW, height: nil))
                sz = CGSize(width: min(constrained.width, maxW), height: constrained.height)
            } else if x > 0 && x + sz.width > maxW {
                y += lineH + lineSpacing
                x = 0
                lineH = 0
            }
            x += sz.width
            lineH = max(lineH, sz.height)
            usedW = max(usedW, x)
        }
        let finalW = maxW.isFinite ? min(usedW, maxW) : usedW
        return CGSize(width: finalW, height: y + lineH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxW = max(bounds.width, 0)
        var x = bounds.minX
        var y = bounds.minY
        var lineH: CGFloat = 0

        for sub in subviews {
            var sz = sub.sizeThatFits(.unspecified)
            if maxW > 0 && sz.width > maxW {
                if x > bounds.minX {
                    y += lineH + lineSpacing
                    x = bounds.minX
                    lineH = 0
                }
                let constrained = sub.sizeThatFits(ProposedViewSize(width: maxW, height: nil))
                sz = CGSize(width: min(constrained.width, maxW), height: constrained.height)
            } else if x > bounds.minX && x + sz.width > bounds.maxX {
                y += lineH + lineSpacing
                x = bounds.minX
                lineH = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width
            lineH = max(lineH, sz.height)
        }
    }
}
