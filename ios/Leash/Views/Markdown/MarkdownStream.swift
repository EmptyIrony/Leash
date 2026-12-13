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
    @State private var revealing = false
    @State private var settleTask: Task<Void, Never>?

    private var canReveal: Bool { live && !reduceMotion && !voiceOver }

    var body: some View {
        MarkdownReveal(pieces: pieces, cursor: cursor, full: !revealing, size: size)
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
        snap {
            cursor = total + StreamReveal.tail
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
        if delta > StreamReveal.snapUnits {
            settleTask?.cancel(); settleTask = nil
            snap { cursor = target }   // a catch-up burst: show it, don't type it out
            return
        }
        let duration = min(0.35, max(0.10, delta / 120))
        withAnimation(.linear(duration: duration)) { cursor = target }
        settleTask?.cancel()
        settleTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(duration + 0.15))
            guard !Task.isCancelled, revealing, cursor == target else { return }
            snap { cursor = target + 0.001 }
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

/// The message's blocks, each shown as far as the cursor has reached. Animatable: SwiftUI interpolates `cursor`
/// frame by frame, and blocks the cursor is not passing through compare equal and are skipped.
struct MarkdownReveal: View, Animatable {
    let pieces: [MarkdownView.Piece]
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
                ForEach(pieces.indices, id: \.self) { i in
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
                ForEach(pieces.indices, id: \.self) { i in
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
                    var c = ctx
                    c.opacity = alpha
                    if alpha < 1 {
                        #if os(iOS)
                        // Micro-vertical rise avoids 8 offscreen Metal Gaussian blur passes per frame on iPhone GPU
                        c.translateBy(x: 0, y: CGFloat(1 - alpha) * 1.4)
                        #else
                        let radius = slice.typographicBounds.rect.height / 14 * CGFloat(1 - alpha)
                        c.addFilter(.blur(radius: radius))
                        #endif
                    }
                    c.draw(slice, options: .disablesSubpixelQuantization)
                }
            }
        }
    }
}
