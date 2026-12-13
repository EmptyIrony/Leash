#if os(iOS)
import SwiftUI

// MARK: - Composer Voice Status Strip

/// Compact status bar rendered inside the iOS composer slab while actively capturing audio.
/// Shows real-time state (connecting / listening / finalizing) and a 1-tap language switcher.
struct IOSVoiceStatusBar: View {
    let ownerID: String
    @Binding var draft: String
    var tint: Color = Theme.accent
    var onError: (String) -> Void = { _ in }

    private var voice: IOSVoiceInput { .shared }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                if voice.isFinalizing {
                    ActivitySpinner(size: 12, color: tint)
                    Text("正在整理标点…")
                        .foregroundStyle(tint)
                } else if voice.isConnecting {
                    ActivitySpinner(size: 12, color: Theme.danger)
                    Text("正在连接 AI Studio…")
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    Circle()
                        .fill(Theme.danger)
                        .frame(width: 6, height: 6)
                        .scaleEffect(0.85 + voice.audioLevel * 0.45)
                        .shadow(color: Theme.danger.opacity(0.55), radius: 3)
                        .animation(.interactiveSpring(response: 0.16, dampingFraction: 0.72), value: voice.audioLevel)
                    Text(verbatim: voice.geminiMode == .smart ? "AI Studio · 智能整理" : "AI Studio · 逐字转写")
                        .foregroundStyle(Theme.danger)
                }
            }
            .font(.caption.weight(.medium))
            .lineLimit(1)

            Spacer(minLength: 6)

            if !voice.isFinalizing {
                Button {
                    voice.switchLocale(
                        currentDraft: draft,
                        onUpdate: { updated in draft = updated },
                        onError: onError
                    )
                } label: {
                    Text(verbatim: voice.localeChoice.shortLabel)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.danger)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Theme.danger.opacity(0.14), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("切换语音识别语言")
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 4)
        .animation(Motion.quick, value: voice.isConnecting)
        .animation(Motion.quick, value: voice.isFinalizing)
    }
}

// MARK: - Composer Microphone / Waveform Stop Button

/// Compact 34pt mic button that morphs into a live sound-reactive waveform stop pill while recording.
struct IOSVoiceButton: View {
    let ownerID: String
    @Binding var draft: String
    var enabled: Bool = true
    var onStartCapture: () -> Void = {}
    var onError: (String) -> Void = { _ in }
    var onMissingApiKey: () -> Void = {}

    private var voice: IOSVoiceInput { .shared }
    private var activeHere: Bool { voice.isActivelyCapturing(for: ownerID) }

    var body: some View {
        Button {
            if !activeHere {
                onStartCapture()
            }
            voice.toggle(
                ownerID: ownerID,
                currentDraft: draft,
                onUpdate: { updated in draft = updated },
                onError: onError,
                onMissingApiKey: onMissingApiKey
            )
        } label: {
            HStack(spacing: 5) {
                if activeHere {
                    if voice.isFinalizing {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(.white)
                    } else {
                        IOSVoiceMeter(level: voice.audioLevel)
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10, weight: .bold))
                    }
                } else {
                    Image(systemName: "mic.fill")
                        .font(.body.weight(.semibold))
                }
            }
            .foregroundStyle(activeHere ? Color.white : (voice.hasGeminiApiKey ? Theme.textSecondary : Theme.textTertiary))
            .padding(.horizontal, activeHere ? 11 : 0)
            .frame(minWidth: 34, minHeight: 34)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .modifier(IOSVoiceButtonChrome(recording: activeHere))
        .disabled((!enabled && !activeHere) || voice.isFinalizing)
        .accessibilityLabel(activeHere ? Text("停止语音输入") : Text("语音输入"))
        .animation(Motion.quick, value: activeHere)
        .animation(Motion.quick, value: voice.isFinalizing)
    }
}

private struct IOSVoiceButtonChrome: ViewModifier {
    let recording: Bool
    func body(content: Content) -> some View {
        if recording {
            content.glassEffect(.regular.tint(Theme.danger.opacity(0.85)).interactive(), in: .capsule)
        } else {
            content
        }
    }
}

/// Real microphone-reactive 4-bar waveform (moves strictly with real voice amplitude).
private struct IOSVoiceMeter: View {
    let level: CGFloat
    private let weights: [CGFloat] = [0.55, 1.0, 0.78, 0.45]

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(Array(weights.enumerated()), id: \.offset) { _, w in
                Capsule()
                    .fill(.white)
                    .frame(width: 2.2, height: max(3.5, min(14, 3.5 + level * 11.5 * w)))
            }
        }
        .frame(height: 14)
        .animation(.interactiveSpring(response: 0.14, dampingFraction: 0.72), value: level)
    }
}

// MARK: - Unified In-Place Per-Glyph Optical Dictation & Crystallize Surface

/// Renders directly inside the iOS composer text area while recording & polishing, preserving the exact
/// LeashMac dictation motion language:
/// - Already-typed prefix and previously locked sentences sit calmly in place.
/// - Live spoken words emerge character-by-character from soft optical blur into translucent provisional ink.
/// - When SMART mode refines wording or punctuation, text never erases or re-types: unchanged provisional
///   glyphs ripple smoothly into crisp 100% ink in reading order while ONLY revised/inserted glyphs softly
///   focus-bloom in-place with an understated agent tint.
struct IOSVoiceInPlaceField: View {
    let ownerID: String
    var font: Font = .body
    var tint: Color = Theme.accent
    var maxHeight: CGFloat = 180
    var onTapToEdit: () -> Void = {}

    private var voice: IOSVoiceInput { .shared }
    @State private var measuredHeight: CGFloat = 0

    private struct TokenItem: Identifiable {
        let id: String
        let text: String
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

    private var scrollToken: String {
        "\(voice.liveSettledText.count)-\(voice.liveRevealedText.count)-\(voice.polishSweepTick)"
    }

    /// Splits static text (already-typed prefix or locked settled prefix) into word-level tokens so
    /// `IOSVoiceWrapLayout` lays out 10x-20x fewer views during 60Hz dictation while preserving exact line wrapping.
    private struct StaticChunk: Identifiable {
        let id: Int
        let text: String
        let isLineBreak: Bool
    }

    private static func staticChunks(_ text: String) -> [StaticChunk] {
        var out: [StaticChunk] = []
        var buf = ""
        var nextID = 0
        func flush() {
            if !buf.isEmpty {
                out.append(StaticChunk(id: nextID, text: buf, isLineBreak: false))
                nextID += 1
                buf = ""
            }
        }
        for ch in text {
            if ch == "\n" {
                flush()
                out.append(StaticChunk(id: nextID, text: "\n", isLineBreak: true))
                nextID += 1
            } else if ch == " " || ch == "\t" {
                buf.append(ch)
                flush()
            } else {
                buf.append(ch)
                // Keep CJK / emoji runs short enough to wrap naturally without overflowing a narrow phone line
                if buf.count >= 4, let scalar = ch.unicodeScalars.first, scalar.value > 0x2E7F {
                    flush()
                }
            }
        }
        flush()
        return out
    }

    var body: some View {
        let prefix = voice.activeBasePrefix
        let settled = voice.liveSettledText
        let emerging = emergingTokens
        let hasAnyText = !prefix.isEmpty || !settled.isEmpty || !emerging.isEmpty

        Group {
            if !hasAnyText {
                HStack(spacing: 8) {
                    Circle()
                        .fill(Theme.danger)
                        .frame(width: 7, height: 7)
                        .scaleEffect(0.85 + voice.audioLevel * 0.45)
                        .shadow(color: Theme.danger.opacity(0.55), radius: 4)
                        .animation(.interactiveSpring(response: 0.16, dampingFraction: 0.72), value: voice.audioLevel)
                    Text(voice.isFinalizing ? "正在整理标点…" : (voice.isConnecting ? "正在连接 AI Studio…" : "正在聆听，请说话…"))
                        .font(font)
                        .foregroundStyle(Theme.textTertiary)
                }
                .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
            } else {
                let settledChars = Array(settled)
                let changedIndices = voice.polishedChangedIndices
                let cascadeStart = voice.polishCascadeStartIndex
                let tick = voice.polishSweepTick
                let isScrollable = measuredHeight > maxHeight
                // Split settled text into a static locked prefix (word-chunked) and an active tail (per-glyph animation)
                let firstAnimatedIdx = min(settledChars.count, min(cascadeStart, changedIndices.min() ?? settledChars.count))
                let lockedSettledStr = firstAnimatedIdx > 0 ? String(settledChars[0..<firstAnimatedIdx]) : ""
                let prefixChunks = prefix.isEmpty ? [] : Self.staticChunks(prefix)
                let lockedChunks = lockedSettledStr.isEmpty ? [] : Self.staticChunks(lockedSettledStr)

                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: isScrollable) {
                        IOSVoiceWrapLayout(lineSpacing: 3) {
                            if !prefixChunks.isEmpty {
                                ForEach(prefixChunks) { chunk in
                                    if chunk.isLineBreak {
                                        Color.clear
                                            .frame(width: 0, height: 0)
                                            .layoutValue(key: IOSVoiceLineBreakKey.self, value: true)
                                    } else {
                                        Text(verbatim: chunk.text)
                                            .font(font)
                                            .foregroundStyle(Theme.textPrimary)
                                    }
                                }
                            }

                            if !lockedChunks.isEmpty {
                                ForEach(lockedChunks) { chunk in
                                    if chunk.isLineBreak {
                                        Color.clear
                                            .frame(width: 0, height: 0)
                                            .layoutValue(key: IOSVoiceLineBreakKey.self, value: true)
                                    } else {
                                        Text(verbatim: chunk.text)
                                            .font(font)
                                            .foregroundStyle(Theme.textPrimary)
                                    }
                                }
                            }

                            if firstAnimatedIdx < settledChars.count {
                                ForEach(firstAnimatedIdx..<settledChars.count, id: \.self) { idx in
                                    let ch = settledChars[idx]
                                    if ch == "\n" {
                                        Color.clear
                                            .frame(width: 0, height: 0)
                                            .layoutValue(key: IOSVoiceLineBreakKey.self, value: true)
                                    } else {
                                        let isRevised = changedIndices.contains(idx)
                                        let isNewlySettled = idx >= cascadeStart
                                        let relativeStep = max(0, idx - cascadeStart)
                                        IOSSettledGlyph(
                                            text: String(ch),
                                            font: font,
                                            tint: tint,
                                            role: isRevised ? .revised : (isNewlySettled ? .newlySettled : .locked),
                                            sweepTick: tick,
                                            staggerStep: isRevised ? min(idx, relativeStep) : relativeStep
                                        )
                                    }
                                }
                            }

                            if needsJoinSpace {
                                Text(verbatim: " ")
                                    .font(font)
                            }

                            ForEach(Array(emerging.enumerated()), id: \.element.id) { idx, token in
                                if token.text == "\n" {
                                    Color.clear
                                        .frame(width: 0, height: 0)
                                        .layoutValue(key: IOSVoiceLineBreakKey.self, value: true)
                                } else {
                                    IOSBlurRevealChar(
                                        text: token.text,
                                        font: font,
                                        tint: tint,
                                        settledOpacity: 0.68,
                                        isFinalizing: voice.isFinalizing,
                                        phaseIndex: idx
                                    )
                                }
                            }

                            if !voice.isShowingPolishCompletion {
                                Capsule()
                                    .fill(voice.isFinalizing ? tint : Theme.danger)
                                    .frame(width: 2, height: 18)
                                    .opacity(0.55 + voice.audioLevel * 0.45)
                                    .padding(.leading, 2)
                                    .padding(.top, 2)
                                    .animation(.interactiveSpring(response: 0.16, dampingFraction: 0.72), value: voice.audioLevel)
                                    .id("voiceCaret")
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
                            measuredHeight = newHeight
                        }
                    }
                    .scrollDisabled(!isScrollable)
                    .frame(height: measuredHeight > 0 ? min(max(measuredHeight, 22), maxHeight) : nil)
                    .onChange(of: scrollToken) { _, _ in
                        guard measuredHeight > maxHeight else { return }
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo("voiceCaret", anchor: .bottom)
                        }
                    }
                }
                .clipped()
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if voice.isShowingPolishCompletion {
                voice.stop(skipFinalDecode: true)
            } else {
                voice.stop()
            }
            onTapToEdit()
        }
    }
}

/// Pure per-glyph Apple optical settle (matches LeashMac `MacSettledGlyph`):
/// - `.locked`: already-settled earlier text — completely still, 0 motion.
/// - `.newlySettled`: unchanged provisional glyph crystallizing smoothly from translucent mist to crisp ink
///   in reading order (~13ms per glyph).
/// - `.revised`: newly inserted punctuation or corrected glyph softly focus-blooming in-place with an
///   understated tinted ink settle.
private struct IOSSettledGlyph: View {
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

/// Character-by-character blur-reveal entrance + finalizing wave-breath (matches LeashMac `MacBlurRevealChar`).
private struct IOSBlurRevealChar: View {
    let text: String
    let font: Font
    let tint: Color
    var settledOpacity: Double = 0.68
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

private struct IOSVoiceLineBreakKey: LayoutValueKey {
    static let defaultValue = false
}

/// Lightweight wrapping inline flow layout for per-character blur-reveal animation (zero inter-char gap),
/// with support for explicit newline breaks in multi-paragraph drafts.
private struct IOSVoiceWrapLayout: Layout {
    var lineSpacing: CGFloat = 3
    private let fallbackLineHeight: CGFloat = 22

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 320
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineH: CGFloat = 0
        var usedW: CGFloat = 0

        for sub in subviews {
            if sub[IOSVoiceLineBreakKey.self] {
                y += max(lineH, fallbackLineHeight) + lineSpacing
                x = 0
                lineH = 0
                continue
            }
            let sz = sub.sizeThatFits(.unspecified)
            if x > 0 && x + sz.width > maxW {
                y += lineH + lineSpacing
                x = 0
                lineH = 0
            }
            x += sz.width
            lineH = max(lineH, sz.height)
            usedW = max(usedW, x)
        }
        return CGSize(width: usedW, height: y + lineH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineH: CGFloat = 0

        for sub in subviews {
            if sub[IOSVoiceLineBreakKey.self] {
                y += max(lineH, fallbackLineHeight) + lineSpacing
                x = bounds.minX
                lineH = 0
                continue
            }
            let sz = sub.sizeThatFits(.unspecified)
            if x > bounds.minX && x + sz.width > bounds.maxX {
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
#endif
