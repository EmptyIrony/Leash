import SwiftUI

/// Drives the reveal cursor of one message: seeds it to what is on screen, then eases it to the end of each chunk.
/// Static (every block settled) when the message isn't live, with Reduce Motion, and with VoiceOver.
struct MarkdownStream: View {
    let pieces: [MarkdownView.Piece]
    let total: Double
    let live: Bool
    let size: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    /// Reveal progress through the whole message, in units (see `MarkdownView.units(_:)`); only read while `revealing`.
    @State private var cursor: Double = 0
    /// Conservative lower bound guaranteed already passed by the live reveal cursor, so completed prefix blocks
    /// stay outside the per-frame `Animatable` subtree (O(1) per frame at 120-144Hz instead of O(N) block diffs).
    @State private var settledCursor: Double = 0
    @State private var animStart: Double = 0
    @State private var animTarget: Double = 0
    @State private var animStartTime: TimeInterval = 0
    @State private var animDuration: TimeInterval = 0
    @State private var revealing = false
    @State private var settleTask: Task<Void, Never>?

    private var canReveal: Bool { live && !reduceMotion && !voiceOver }

    /// Index of the first piece that may still be animating under `cursor`.
    /// Always keeps at least the trailing piece inside `MarkdownReveal` so its `Animatable` identity persists smoothly.
    private var activeSplitIndex: Int {
        guard revealing, pieces.count > 1 else { return 0 }
        let limit = pieces.count - 1
        var idx = 0
        while idx < limit {
            let p = pieces[idx]
            if p.start + p.units + StreamReveal.tail <= settledCursor {
                idx += 1
            } else {
                break
            }
        }
        return idx
    }

    var body: some View {
        Group {
            if !revealing {
                MarkdownReveal(pieces: pieces, startIndex: 0, cursor: cursor, full: true, size: size)
            } else {
                let split = activeSplitIndex
                VStack(alignment: .leading, spacing: 0) {
                    if split > 0 {
                        MarkdownSettledPrefix(pieces: Array(pieces[0..<split]), size: size)
                            .equatable()
                    }
                    if split < pieces.count {
                        MarkdownReveal(pieces: pieces, startIndex: split, cursor: cursor, full: false, size: size)
                    }
                }
            }
        }
            // what is on screen when the view appears (history, replay, a lazy row scrolled back in) shows at once
            .onAppear { if canReveal { seed(total) } }
            .onDisappear { settleTask?.cancel(); settleTask = nil }
            .onChange(of: live) { _, now in
                if now && canReveal && !revealing { seed(total) }
                // done streaming (a tool call came after it, the turn ended): the plain, selectable text, even if a
                // reveal frame was left behind
                else if !now && revealing {
                    settleTask?.cancel(); settleTask = nil
                    snap { revealing = false }
                }
            }
            .onChange(of: reduceMotion || voiceOver) { _, off in if off && revealing { settleTask?.cancel(); settleTask = nil; snap { revealing = false } } }
            .onChange(of: total) { _, newTotal in advance(to: newTotal) }
    }

    private func snap(_ change: () -> Void) {
        var t = Transaction(animation: nil)
        t.disablesAnimations = true
        withTransaction(t, change)
    }

    /// Starts revealing from what is already shown (never seed and animate in one update: the animation would
    /// start from the unseeded value).
    private func seed(_ total: Double) {
        let target = total + StreamReveal.tail
        snap {
            cursor = target
            settledCursor = target
            animStart = target
            animTarget = target
            animStartTime = ProcessInfo.processInfo.systemUptime
            animDuration = 0
            revealing = true
        }
    }

    /// A new chunk: ease the cursor to the end of everything received (plus the fading tail, so the last characters
    /// settle fully at a pause), linearly, faster for bigger chunks.
    private func advance(to total: Double) {
        guard canReveal else {
            if revealing { snap { revealing = false } }
            return
        }
        guard revealing else { seed(total); return }
        let target = total + StreamReveal.tail
        let delta = target - cursor
        guard delta > 0 else { return }   // never backwards: closing "**" shortens the count
        let now = ProcessInfo.processInfo.systemUptime
        if delta > StreamReveal.snapUnits {
            settleTask?.cancel(); settleTask = nil
            snap {
                cursor = target
                settledCursor = target
                animStart = target
                animTarget = target
                animStartTime = now
                animDuration = 0
            }   // a catch-up burst: show it, don't type it out
            return
        }
        let liveFloor: Double
        if animDuration > 0 {
            let progress = min(1.0, max(0.0, (now - animStartTime) / animDuration))
            liveFloor = animStart + (animTarget - animStart) * progress
        } else {
            liveFloor = animTarget
        }
        let nextSettled = max(settledCursor, liveFloor - StreamReveal.tail)
        let duration = min(0.35, max(0.10, delta / 120))
        if nextSettled > settledCursor {
            snap { settledCursor = nextSettled }
        }
        animStart = liveFloor
        animTarget = target
        animStartTime = now
        animDuration = duration
        withAnimation(.linear(duration: duration)) { cursor = target }
        settleTask?.cancel()
        settleTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(duration + 0.15))
            guard !Task.isCancelled, revealing, cursor == target else { return }
            snap {
                settledCursor = target
                animStart = target
                animTarget = target
                animDuration = 0
                cursor = target + 0.001
            }
        }
    }
}

/// Constants for the streaming reveal, shared by the views and the renderer.
enum StreamReveal {
    /// Characters across which the newest text fades (and un-blurs) in.
    static let tail: Double = 8
    /// What a table, image, embed or rule counts as; it fades in as a whole across this many units.
    static let blockUnits: Double = 12
    /// Chunks bigger than this appear at once.
    static let snapUnits: Double = 1500
}

/// Non-animatable prefix of already-revealed blocks during a live stream. Skipped completely on every 120-144Hz
/// cursor frame so long streaming replies never diff completed blocks frame-by-frame.
private struct MarkdownSettledPrefix: View, Equatable {
    let pieces: [MarkdownView.Piece]
    let size: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(pieces.indices, id: \.self) { i in
                MarkdownBlockView(
                    block: pieces[i].block,
                    units: pieces[i].units,
                    shown: pieces[i].units + StreamReveal.tail,
                    size: size
                )
                .equatable()
                .padding(.top, i == 0 ? 0 : MarkdownReveal.blockGap(after: pieces[i - 1].block, before: pieces[i].block))
            }
        }
    }
}

/// The message's blocks, each shown as far as the cursor has reached. Animatable: SwiftUI interpolates `cursor`
/// frame by frame, and during streaming only the trailing slice starting at `startIndex` lives inside this view.
struct MarkdownReveal: View, Animatable {
    let pieces: [MarkdownView.Piece]
    var startIndex: Int = 0
    var cursor: Double
    let full: Bool
    let size: CGFloat
    #if os(macOS)
    /// Settled text runs drawn by TextKit (MacMarkdownText) so a selection crosses blocks; false: one SwiftUI `Text`
    /// per block, as before.
    @AppStorage("macTextKitMarkdown") private var textKit = true
    #endif

    var animatableData: Double {
        get { cursor }
        set { cursor = newValue }
    }

    private func shown(_ p: MarkdownView.Piece) -> Double {
        let end = p.units + StreamReveal.tail
        if full { return end }
        return min(max(cursor - p.start, 0), end)
    }

    static func blockGap(after previous: MarkdownView.Block, before block: MarkdownView.Block) -> CGFloat {
        #if os(macOS)
        return gap(after: previous, before: block)
        #else
        return iosGap(after: previous, before: block)
        #endif
    }

    var body: some View {
        #if os(macOS)
        // spacing by what meets: list items group tight, headings get room above and hug what follows
        VStack(alignment: .leading, spacing: 0) {
            if full && textKit {
                let segments = Self.segments(pieces)
                ForEach(segments.indices, id: \.self) { s in
                    segmentView(segments[s].kind)
                        .padding(.top, segments[s].gap)
                }
            } else {
                ForEach(startIndex..<pieces.count, id: \.self) { i in
                    MarkdownBlockView(block: pieces[i].block, units: pieces[i].units, shown: shown(pieces[i]), size: size)
                        .equatable()
                        .padding(.top, i == 0 ? 0 : Self.gap(after: pieces[i - 1].block, before: pieces[i].block))
                }
            }
        }
        #else
        VStack(alignment: .leading, spacing: 0) {
            if full {
                let segments = Self.iosSegments(pieces)
                ForEach(segments.indices, id: \.self) { s in
                    iosSegmentView(segments[s].kind)
                        .padding(.top, segments[s].gap)
                }
            } else {
                ForEach(startIndex..<pieces.count, id: \.self) { i in
                    MarkdownBlockView(block: pieces[i].block, units: pieces[i].units, shown: shown(pieces[i]), size: size)
                        .equatable()
                        .padding(.top, i == 0 ? 0 : Self.iosGap(after: pieces[i - 1].block, before: pieces[i].block))
                }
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
            MarkdownBlockView(block: pieces[i].block, units: pieces[i].units, shown: shown(pieces[i]), size: size)
                .equatable()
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
    /// Consecutive text blocks as one TextKit run, or one other block (code, table, image, embed, rule).
    enum SegmentKind {
        case text([MacMarkdownText.Item])
        case block(Int)
    }

    struct Segment {
        var kind: SegmentKind
        /// Space above it (the gap before its first block).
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
            MarkdownBlockView(block: pieces[i].block, units: pieces[i].units, shown: shown(pieces[i]), size: size)
                .equatable()
        }
    }

    /// The space between two blocks of an answer on the Mac.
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

/// Draws a text up to the reveal cursor: glyphs well behind it as usual, the last `tail` of them fading in from a
/// slight blur, the rest not at all (their space is already laid out, so nothing moves). Glyphs are mapped onto the
/// block's character units proportionally, so ligatures, emoji and line breaks don't throw the pace off.
/// Not animatable itself: `MarkdownReveal` interpolates the cursor and hands each frame its value.
struct RevealRenderer: TextRenderer {
    var shown: Double
    var total: Double

    var displayPadding: EdgeInsets { EdgeInsets(top: 2, leading: 2, bottom: 2, trailing: 2) }   // room for the blur

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        let tail = StreamReveal.tail
        if shown >= total + tail {
            for line in layout { ctx.draw(line) }
            return
        }
        var glyphs = 0
        for line in layout {
            for run in line { glyphs += run.count }
        }
        let scale: Double = glyphs > 0 ? total / Double(glyphs) : 1
        var g = 0
        for line in layout {
            for run in line {
                let first = g
                g += run.count
                if Double(first) * scale >= shown { continue }   // not reached yet
                if Double(g) * scale <= shown - tail {            // fully in
                    ctx.draw(run)
                    continue
                }
                for (i, slice) in run.enumerated() {
                    let alpha = min(1, max(0, (shown - Double(first + i) * scale) / tail))
                    if alpha <= 0 { continue }
                    if alpha >= 0.995 {
                        ctx.draw(slice, options: .disablesSubpixelQuantization)
                        continue
                    }
                    var c = ctx
                    c.opacity = alpha
                    #if os(iOS)
                    // Micro-vertical rise avoids 8 offscreen Metal Gaussian blur passes per frame on iPhone GPU
                    c.translateBy(x: 0, y: CGFloat(1 - alpha) * 1.4)
                    #else
                    let radius = slice.typographicBounds.rect.height / 14 * CGFloat(1 - alpha)
                    // Keep the full optical Gaussian reveal while skipping imperceptible sub-0.2pt offscreen passes
                    if radius >= 0.2 {
                        c.addFilter(.blur(radius: radius))
                    }
                    #endif
                    c.draw(slice, options: .disablesSubpixelQuantization)
                }
            }
        }
    }
}
