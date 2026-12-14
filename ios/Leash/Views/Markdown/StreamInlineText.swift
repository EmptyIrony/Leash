import SwiftUI

/// Reusable paced streaming text view for non-block surfaces (agent thoughts, expanded live tool output, notes).
/// Uses the shared `StreamPacer` + `StreamFrameClock` + `StreamTextRenderer`, settling into plain selectable `Text`.
struct StreamTextSurface: View {
    let text: String
    let live: Bool
    var style: StreamStyle
    var inlineMarkdown: Bool = false
    var fontSize: CGFloat = Theme.readingSize
    var monospaced: Bool = false
    var ink: Color = Theme.textPrimary

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    @State private var pacer: StreamPacer
    @State private var initialized = false
    @State private var active = false

    init(
        text: String,
        live: Bool,
        style: StreamStyle,
        inlineMarkdown: Bool = false,
        fontSize: CGFloat = Theme.readingSize,
        monospaced: Bool = false,
        ink: Color = Theme.textPrimary
    ) {
        self.text = text
        self.live = live
        self.style = style
        self.inlineMarkdown = inlineMarkdown
        self.fontSize = fontSize
        self.monospaced = monospaced
        self.ink = ink
        self._pacer = State(initialValue: StreamPacer(style: style))
    }

    private var renderedAttributed: AttributedString? {
        guard inlineMarkdown else { return nil }
        return MarkdownView.inline(text, size: fontSize, streaming: live)
    }

    private var plainString: String {
        if let attr = renderedAttributed {
            return String(attr.characters)
        }
        return text
    }

    var body: some View {
        let plain = plainString
        let isAnimating = active && !voiceOver && !pacer.isSettled
        Group {
            if !isAnimating {
                baseText
                    .textSelection(.enabled)
            } else {
                let now = pacer.frameTime
                let isDark = scheme == .dark
                let chars = Array(plain)
                let settled = pacer.isRangeSettled(start: 0, count: chars.count, effect: style.effect, now: now)
                let births = settled ? [] : pacer.blockBirthTimes(start: 0, count: chars.count)
                let state = StreamRenderState(
                    effect: style.effect,
                    plainChars: chars,
                    blockStartOffset: 0,
                    shownCount: pacer.shownCount,
                    front: pacer.front,
                    coastSpeed: style.coastSpeed,
                    now: now,
                    birthTimes: births,
                    fontSize: fontSize,
                    isDark: isDark,
                    reducedMotion: reduceMotion,
                    baseInk: StreamColorMath.resolveRGB(ink, isDark: isDark),
                    displayScale: displayScale,
                    monospaced: monospaced,
                    isBlockSettled: settled
                )
                baseText
                    .textRenderer(StreamTextRenderer(state: state))
                    .textSelection(.disabled)
            }
        }
        .accessibilityAddTraits(live ? .updatesFrequently : [])
        .onAppear { handleAppear(plain: plain) }
        .onDisappear { pacer.stop() }
        .onChange(of: text) { _, _ in syncPacer(plain: plainString) }
        .onChange(of: live) { _, _ in syncPacer(plain: plainString) }
        .onChange(of: reduceMotion) { _, _ in syncPacer(plain: plainString) }
        .onChange(of: voiceOver) { _, vo in
            if vo { pacer.stop(); active = false }
        }
        .onChange(of: pacer.isSettled) { _, settled in
            if settled && !live && active {
                active = false
            }
        }
    }

    @ViewBuilder private var baseText: some View {
        if let attr = renderedAttributed {
            Text(attr)
        } else {
            Text(text)
        }
    }

    private func handleAppear(plain: String) {
        guard !initialized else { return }
        initialized = true
        guard live, !voiceOver else {
            active = false
            return
        }
        active = true
        if plain.count <= 48 {
            pacer.update(text: plain, streaming: true, reducedMotion: reduceMotion)
        } else {
            pacer.seedSettled(text: plain, streaming: true, reducedMotion: reduceMotion)
        }
    }

    private func syncPacer(plain: String) {
        guard !voiceOver else {
            pacer.stop()
            active = false
            return
        }
        if live {
            if !active {
                active = true
                if plain.count <= 48 {
                    pacer.update(text: plain, streaming: true, reducedMotion: reduceMotion)
                } else {
                    pacer.seedSettled(text: plain, streaming: true, reducedMotion: reduceMotion)
                }
            } else {
                pacer.update(text: plain, streaming: true, reducedMotion: reduceMotion)
            }
        } else if active {
            pacer.update(text: plain, streaming: false, reducedMotion: reduceMotion)
            if pacer.isSettled {
                active = false
            }
        }
    }
}

/// Monospace tool output block with paced Decode-by-letter streaming when `live` is true.
struct CodeText: View {
    let text: String
    var maxLines = 200
    var live = false
    @State private var expanded = false

    var body: some View {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let shown = expanded ? text : lines.prefix(maxLines).joined(separator: "\n")
        VStack(alignment: .leading, spacing: 4) {
            #if os(macOS)
            ScrollView(.horizontal, showsIndicators: false) {
                StreamTextSurface(
                    text: shown,
                    live: live,
                    style: .code,
                    inlineMarkdown: false,
                    fontSize: 12.5 + Theme.MacFont.zoom / 2,
                    monospaced: true,
                    ink: Theme.textSecondary
                )
                    .font(Theme.MacFont.toolOutput)
                    .lineSpacing(2)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(10)
            }
            .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous).strokeBorder(Theme.macSunkenBorder, lineWidth: 1))
            if lines.count > maxLines && !expanded {
                Button("Show all \(lines.count) lines") { expanded = true }.font(Theme.MacFont.meta)
            }
            #else
            ScrollView(.horizontal, showsIndicators: false) {
                StreamTextSurface(
                    text: shown,
                    live: live,
                    style: .code,
                    inlineMarkdown: false,
                    fontSize: 11,
                    monospaced: true,
                    ink: Theme.textSecondary
                )
                    .font(Theme.monoSmall)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(10)
            }
            .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
            if lines.count > maxLines && !expanded {
                Button("Show all \(lines.count) lines") { expanded = true }.font(.caption)
            }
            #endif
        }
    }
}
