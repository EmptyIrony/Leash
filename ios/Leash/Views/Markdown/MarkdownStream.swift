import QuartzCore
import SwiftUI

/// Drives paced streaming reveal for one Markdown message via `StreamPacer` and the shared `StreamFrameClock`.
/// Settled history renders directly through TextKit (`IOSMarkdownText` / `MacMarkdownText`) with zero frame work.
struct MarkdownStream: View {
    let pieces: [MarkdownView.Piece]
    let total: Int
    let live: Bool
    var animateEntrance: Bool = false
    var proseStyle: StreamStyle = .chatProse
    var codeStyle: StreamStyle = .code
    let size: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    @State private var pacer: StreamPacer
    @State private var initialized = false
    @State private var active = false

    init(
        pieces: [MarkdownView.Piece],
        total: Int,
        live: Bool,
        animateEntrance: Bool = false,
        proseStyle: StreamStyle = .chatProse,
        codeStyle: StreamStyle = .code,
        size: CGFloat
    ) {
        self.pieces = pieces
        self.total = total
        self.live = live
        self.animateEntrance = animateEntrance
        self.proseStyle = proseStyle
        self.codeStyle = codeStyle
        self.size = size
        self._pacer = State(initialValue: StreamPacer(style: proseStyle, secondaryStyle: codeStyle))
    }

    private var canAnimate: Bool { !voiceOver }

    private func styleFor(_ block: MarkdownView.Block) -> StreamStyle {
        if case .code = block { return codeStyle }
        return proseStyle
    }

    private var segments: [StreamSegmentInput] {
        pieces.map { StreamSegmentInput(text: $0.plainText, unit: styleFor($0.block).unit) }
    }

    /// Index of the first piece that is not yet fully settled, keeping completed prefix blocks outside per-frame diffs.
    private func activeSplitIndex(now: CFTimeInterval) -> Int {
        guard active, pieces.count > 1 else { return 0 }
        let limit = pieces.count - 1
        var idx = 0
        while idx < limit {
            let p = pieces[idx]
            let effect = styleFor(p.block).effect
            if pacer.isRangeSettled(start: p.start, count: p.units, effect: effect, now: now) {
                idx += 1
            } else {
                break
            }
        }
        return idx
    }

    var body: some View {
        let isAnimating = active && canAnimate && !pacer.isSettled
        Group {
            if !isAnimating {
                MarkdownSettledView(pieces: pieces, size: size)
            } else {
                let now = pacer.frameTime
                let shown = pacer.shownCount
                let front = pacer.front
                let split = activeSplitIndex(now: now)
                let isDark = scheme == .dark
                let primaryInk = StreamColorMath.resolveRGB(Theme.textPrimary, isDark: isDark)
                let secondaryInk = StreamColorMath.resolveRGB(Theme.textSecondary, isDark: isDark)

                VStack(alignment: .leading, spacing: 0) {
                    if split > 0 {
                        MarkdownSettledPrefix(pieces: Array(pieces[0..<split]), size: size)
                            .equatable()
                    }
                    ForEach(split..<pieces.count, id: \.self) { i in
                        let piece = pieces[i]
                        if piece.start < shown || i == 0 {
                            let blockStyle = styleFor(piece.block)
                            let blockInk: StreamColorMath.RGB = {
                                if case .quote = piece.block { return secondaryInk }
                                return primaryInk
                            }()
                            let isCode: Bool = {
                                if case .code = piece.block { return true }
                                return false
                            }()
                            let blockFontSize = blockFontPointSize(for: piece.block)
                            let blockSettled = pacer.isRangeSettled(
                                start: piece.start,
                                count: piece.units,
                                effect: blockStyle.effect,
                                now: now
                            )
                            let births = blockSettled ? [] : pacer.blockBirthTimes(start: piece.start, count: piece.units)
                            let firstBorn = pacer.birthTime(forCharOffset: piece.start)
                            let chromeAlpha = blockSettled ? 1.0 : chromeProgress(firstBorn: firstBorn, now: now, shown: shown, start: piece.start)
                            let renderState = StreamRenderState(
                                effect: blockStyle.effect,
                                plainChars: Array(piece.plainText),
                                blockStartOffset: piece.start,
                                shownCount: shown,
                                front: front,
                                coastSpeed: blockStyle.coastSpeed,
                                now: now,
                                birthTimes: births,
                                fontSize: blockFontSize,
                                isDark: isDark,
                                reducedMotion: reduceMotion,
                                baseInk: blockInk,
                                displayScale: displayScale,
                                monospaced: isCode,
                                isBlockSettled: blockSettled
                            )
                            MarkdownBlockView(
                                block: piece.block,
                                size: size,
                                streamingInline: piece.isStreamingTail && live,
                                renderState: blockSettled ? nil : renderState,
                                chromeOpacity: chromeAlpha
                            )
                            .padding(.top, i == 0 ? 0 : MarkdownSettledView.blockGap(after: pieces[i - 1].block, before: piece.block))
                        }
                    }
                }
            }
        }
        .accessibilityAddTraits(live ? .updatesFrequently : [])
        .onAppear { handleAppear() }
        .onDisappear { pacer.stop() }
        .onChange(of: total) { _, _ in syncPacer() }
        .onChange(of: pieces.count) { _, _ in syncPacer() }
        .onChange(of: live) { wasLive, nowLive in
            syncPacer()
            if wasLive && !nowLive && voiceOver {
                let announcement = pieces.map(\.plainText).joined(separator: "\n")
                if !announcement.isEmpty {
                    AccessibilityNotification.Announcement(announcement).post()
                }
            }
        }
        .onChange(of: voiceOver) { _, isVO in
            if isVO {
                pacer.stop()
                active = false
            }
        }
        .onChange(of: reduceMotion) { _, _ in syncPacer() }
        .onChange(of: pacer.isSettled) { _, settled in
            if settled && !live && active {
                active = false
            }
        }
    }

    private func handleAppear() {
        guard !initialized else { return }
        initialized = true
        guard canAnimate else {
            active = false
            return
        }
        if live {
            // Live row appearing: if already populated (scroll-back/reattach), seed settled without re-animating;
            // if brand new (tiny first chunk), animate smoothly from 0.
            active = true
            if total <= 48 {
                pacer.update(segments: segments, streaming: true, reducedMotion: reduceMotion)
            } else {
                pacer.seedSettled(segments: segments, streaming: true, reducedMotion: reduceMotion)
            }
        } else if animateEntrance && total > 0 {
            active = true
            pacer.startEntrance(segments: segments, reducedMotion: reduceMotion)
        } else {
            active = false
        }
    }

    private func syncPacer() {
        guard canAnimate else {
            pacer.stop()
            active = false
            return
        }
        if live {
            if !active {
                active = true
                if total <= 48 {
                    pacer.update(segments: segments, streaming: true, reducedMotion: reduceMotion)
                } else {
                    pacer.seedSettled(segments: segments, streaming: true, reducedMotion: reduceMotion)
                }
            } else {
                pacer.update(segments: segments, streaming: true, reducedMotion: reduceMotion)
            }
        } else if active {
            // Stream just ended: drain remaining buffer within ~0.3s, then settle back to TextKit.
            pacer.update(segments: segments, streaming: false, reducedMotion: reduceMotion)
            if pacer.isSettled {
                active = false
            }
        }
    }

    private func chromeProgress(firstBorn: CFTimeInterval?, now: CFTimeInterval, shown: Int, start: Int) -> Double {
        guard shown > start else { return 0 }
        guard let born = firstBorn else { return 1 }
        let dur = reduceMotion ? StreamTokens.reducedMotionFadeDuration : StreamTokens.blockFadeDuration
        let age = max(0, now - born)
        return StreamColorMath.easeOut(min(1.0, age / dur))
    }

    private func blockFontPointSize(for block: MarkdownView.Block) -> CGFloat {
        #if os(macOS)
        switch block {
        case .heading(let l, _): return size + (l == 1 ? 4 : (l == 2 ? 2 : 0.5))
        case .code: return size - 1.5
        default: return size
        }
        #else
        switch block {
        case .heading(let l, _): return l == 1 ? 19 : (l == 2 ? 17 : 16)
        case .code: return 13
        default: return size
        }
        #endif
    }
}

/// Non-animatable prefix of already-revealed blocks during a live stream. Skipped completely on every frame
/// so long streaming replies never diff completed blocks frame-by-frame.
private struct MarkdownSettledPrefix: View, Equatable {
    let pieces: [MarkdownView.Piece]
    let size: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(pieces.indices, id: \.self) { i in
                MarkdownBlockView(block: pieces[i].block, size: size, streamingInline: false, renderState: nil, chromeOpacity: 1)
                    .padding(.top, i == 0 ? 0 : MarkdownSettledView.blockGap(after: pieces[i - 1].block, before: pieces[i].block))
            }
        }
    }
}

/// Settled Markdown layout backed by TextKit (`IOSMarkdownText` / `MacMarkdownText`) for fast scrolling and cross-block selection.
struct MarkdownSettledView: View {
    let pieces: [MarkdownView.Piece]
    let size: CGFloat
    #if os(macOS)
    @AppStorage("macTextKitMarkdown") private var textKit = true
    #endif

    static func blockGap(after previous: MarkdownView.Block, before block: MarkdownView.Block) -> CGFloat {
        #if os(macOS)
        return gap(after: previous, before: block)
        #else
        return iosGap(after: previous, before: block)
        #endif
    }

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 0) {
            if textKit {
                let segments = Self.segments(pieces)
                ForEach(segments.indices, id: \.self) { s in
                    segmentView(segments[s].kind)
                        .padding(.top, segments[s].gap)
                }
            } else {
                ForEach(pieces.indices, id: \.self) { i in
                    MarkdownBlockView(block: pieces[i].block, size: size, streamingInline: false, renderState: nil, chromeOpacity: 1)
                        .padding(.top, i == 0 ? 0 : Self.gap(after: pieces[i - 1].block, before: pieces[i].block))
                }
            }
        }
        #else
        VStack(alignment: .leading, spacing: 0) {
            let segments = Self.iosSegments(pieces)
            ForEach(segments.indices, id: \.self) { s in
                iosSegmentView(segments[s].kind)
                    .padding(.top, segments[s].gap)
            }
        }
        #endif
    }

    #if os(iOS)
    private enum IOSSegmentKind {
        case text([IOSMarkdownText.Item])
        case block(Int)
    }

    private struct IOSSegment {
        var kind: IOSSegmentKind
        let gap: CGFloat
    }

    private static func isIOSRunText(_ b: MarkdownView.Block) -> Bool {
        switch b {
        case .heading, .paragraph, .bullet, .numbered, .quote: return true
        case .code, .table, .rule, .embed, .image, .mentionedImages: return false
        }
    }

    private static func iosSegments(_ pieces: [MarkdownView.Piece]) -> [IOSSegment] {
        var out: [IOSSegment] = []
        for (i, p) in pieces.enumerated() {
            let g = i == 0 ? 0 : iosGap(after: pieces[i - 1].block, before: p.block)
            if isIOSRunText(p.block) {
                if let last = out.last, case .text(var items) = last.kind {
                    items.append(IOSMarkdownText.Item(block: p.block, spacingBefore: g))
                    out[out.count - 1].kind = .text(items)
                } else {
                    out.append(IOSSegment(kind: .text([IOSMarkdownText.Item(block: p.block, spacingBefore: 0)]), gap: g))
                }
            } else {
                out.append(IOSSegment(kind: .block(i), gap: g))
            }
        }
        return out
    }

    @ViewBuilder private func iosSegmentView(_ kind: IOSSegmentKind) -> some View {
        switch kind {
        case .text(let items):
            IOSMarkdownText(items: items, size: size).equatable()
        case .block(let i):
            MarkdownBlockView(block: pieces[i].block, size: size, streamingInline: false, renderState: nil, chromeOpacity: 1)
        }
    }

    private static func iosGap(after previous: MarkdownView.Block, before block: MarkdownView.Block) -> CGFloat {
        switch block {
        case .heading: return 16
        default: break
        }
        if case .heading = previous { return 6 }
        switch (previous, block) {
        case (.bullet, .bullet), (.numbered, .numbered), (.bullet, .numbered), (.numbered, .bullet): return 6
        default: break
        }
        switch block {
        case .code, .table: return 12
        default: break
        }
        switch previous {
        case .code, .table: return 12
        default: return 10
        }
    }
    #endif

    #if os(macOS)
    enum SegmentKind {
        case text([MacMarkdownText.Item])
        case block(Int)
    }

    struct Segment {
        var kind: SegmentKind
        let gap: CGFloat
    }

    static func isRunText(_ b: MarkdownView.Block) -> Bool {
        switch b {
        case .heading, .paragraph, .bullet, .numbered, .quote: return true
        case .code, .table, .rule, .embed, .image, .mentionedImages: return false
        }
    }

    static func segments(_ pieces: [MarkdownView.Piece]) -> [Segment] {
        var out: [Segment] = []
        for (i, p) in pieces.enumerated() {
            let g = i == 0 ? 0 : gap(after: pieces[i - 1].block, before: p.block)
            if isRunText(p.block) {
                if let last = out.last, case .text(var items) = last.kind {
                    items.append(MacMarkdownText.Item(block: p.block, spacingBefore: g))
                    out[out.count - 1].kind = .text(items)
                } else {
                    out.append(Segment(kind: .text([MacMarkdownText.Item(block: p.block, spacingBefore: 0)]), gap: g))
                }
            } else {
                out.append(Segment(kind: .block(i), gap: g))
            }
        }
        return out
    }

    @ViewBuilder private func segmentView(_ kind: SegmentKind) -> some View {
        switch kind {
        case .text(let items):
            MacMarkdownText(items: items, size: size).equatable()
        case .block(let i):
            MarkdownBlockView(block: pieces[i].block, size: size, streamingInline: false, renderState: nil, chromeOpacity: 1)
        }
    }

    static func gap(after previous: MarkdownView.Block, before block: MarkdownView.Block) -> CGFloat {
        switch block {
        case .heading(let level, _): return level == 1 ? 22 : (level == 2 ? 20 : 16)
        default: break
        }
        if case .heading = previous { return 6 }
        switch (previous, block) {
        case (.bullet, .bullet), (.numbered, .numbered), (.bullet, .numbered), (.numbered, .bullet): return 6
        default: break
        }
        switch block {
        case .code, .table: return 16
        default: break
        }
        switch previous {
        case .code, .table: return 16
        default: return 11
        }
    }
    #endif
}
