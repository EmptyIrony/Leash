import SwiftUI

/// One markdown block. `shown` runs from 0 to `units + tail`; at the end the block is settled and draws exactly as
/// a static message does (plain text, selectable).
struct MarkdownBlockView: View, Equatable {
    let block: MarkdownView.Block
    let units: Double
    let shown: Double
    /// Reading size (the Mac's text zoom): part of equality, so a zoom redraws every block.
    let size: CGFloat

    private var settled: Bool { shown >= units + StreamReveal.tail }
    /// List markers, quote bars and the code card arrive with their first characters.
    private var chrome: Double { settled ? 1 : min(1, shown / StreamReveal.tail) }
    /// Tables, images, embeds and rules fade in as a whole.
    private var whole: Double { settled ? 1 : min(1, shown / StreamReveal.blockUnits) }

    /// While revealing, the text draws through the renderer (selection would bypass it, and the block is still
    /// changing anyway); once settled it is the plain, selectable text.
    @ViewBuilder private func reveal(_ text: Text) -> some View {
        if settled {
            text
        } else {
            text
                .textRenderer(RevealRenderer(shown: shown, total: units))
                .textSelection(.disabled)
        }
    }

    #if os(macOS)
    var body: some View {
        let spacing = Theme.MacFont.readingLineSpacing
        switch block {
        case .heading(let l, let t):
            reveal(Text(MarkdownView.inline(t, size: size)).font(.system(size: size + (l == 1 ? 4 : (l == 2 ? 2 : 0.5)), weight: .semibold)))
                .lineSpacing(4)
        case .paragraph(let t):
            reveal(Text(MarkdownView.inline(t, size: size))).lineSpacing(spacing).fixedSize(horizontal: false, vertical: true)
        case .bullet(let t, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Circle().fill(Theme.textSecondary).frame(width: 4.5, height: 4.5).opacity(chrome)
                    .alignmentGuide(.firstTextBaseline) { d in d[.bottom] + size * 0.25 }
                reveal(Text(MarkdownView.inline(t, size: size))).lineSpacing(spacing).fixedSize(horizontal: false, vertical: true)
            }.padding(.leading, 6 + CGFloat(indent) * 18)
        case .numbered(let n, let t, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(n + ".").foregroundStyle(Theme.textSecondary).monospacedDigit().opacity(chrome)
                reveal(Text(MarkdownView.inline(t, size: size))).lineSpacing(spacing).fixedSize(horizontal: false, vertical: true)
            }.padding(.leading, 2 + CGFloat(indent) * 18)
        case .quote(let t):
            HStack(spacing: 10) {
                Capsule().fill(Theme.accent.opacity(0.35)).frame(width: 2.5).opacity(chrome)
                reveal(Text(MarkdownView.inline(t, size: size))).lineSpacing(spacing).foregroundStyle(Theme.textSecondary)
            }
            .padding(.vertical, 2)
        case .code(let c, let lang):
            CodeBlockView(code: c, lang: lang) {
                reveal(Text(c).font(.system(size: size - 1.5, design: .monospaced)))
                    .foregroundStyle(Theme.textPrimary)
                    .lineSpacing(4)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(12)
            }
            .opacity(chrome)
        case .rule:
            Rectangle().fill(Theme.macHairline).frame(height: 1).padding(.vertical, 4).opacity(whole)
        case .table(let header, let rows, let align):
            MarkdownTable(header: header, rows: rows, align: align).opacity(whole)
        case .embed(let src):
            AgentEmbedView(src: src).padding(.vertical, 2).opacity(whole)
        case .image(let src, let alt):
            MarkdownImage(src: src, alt: alt).padding(.vertical, 2).opacity(whole)
        case .mentionedImages(let srcs):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(srcs, id: \.self) { MarkdownImage(src: $0, quiet: true) }
            }
            .opacity(whole)
        }
    }
    #else
    var body: some View {
        switch block {
        case .heading(let l, let t):
            reveal(Text(MarkdownView.inline(t)).font(.system(size: l == 1 ? 19 : (l == 2 ? 17 : 16), weight: .semibold))).padding(.top, 6)
        case .paragraph(let t):
            reveal(Text(MarkdownView.inline(t))).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
        case .bullet(let t, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(Theme.textTertiary).frame(width: 4, height: 4).opacity(chrome)
                    .alignmentGuide(.firstTextBaseline) { d in d[.bottom] + 5 }
                reveal(Text(MarkdownView.inline(t))).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            }.padding(.leading, 4 + CGFloat(indent) * 16)
        case .numbered(let n, let t, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(n + ".").foregroundStyle(Theme.textTertiary).monospacedDigit().opacity(chrome)
                reveal(Text(MarkdownView.inline(t))).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            }.padding(.leading, CGFloat(indent) * 16)
        case .quote(let t):
            HStack(spacing: 10) {
                Capsule().fill(Theme.accent.opacity(0.35)).frame(width: 2).opacity(chrome)
                reveal(Text(MarkdownView.inline(t))).lineSpacing(4).foregroundStyle(Theme.textSecondary)
            }
            .padding(.vertical, 2)
        case .code(let c, let lang):
            CodeBlockView(code: c, lang: lang) {
                reveal(Text(c).font(.system(size: 13, design: .monospaced)))
                    .foregroundStyle(Theme.textPrimary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(10)
            }
            .opacity(chrome)
        case .rule:
            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.vertical, 4).opacity(whole)
        case .table(let header, let rows, let align):
            MarkdownTable(header: header, rows: rows, align: align).opacity(whole)
        case .embed(let src):
            AgentEmbedView(src: src).padding(.vertical, 2).opacity(whole)
        case .image(let src, let alt):
            MarkdownImage(src: src, alt: alt).padding(.vertical, 2).opacity(whole)
        case .mentionedImages(let srcs):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(srcs, id: \.self) { MarkdownImage(src: $0, quiet: true) }
            }
            .opacity(whole)
        }
    }
    #endif
}

/// Fenced code block with horizontal scroll-edge fades only on edges that actually overflow.
struct CodeBlockView<Content: View>: View {
    let code: String
    let lang: String
    @ViewBuilder let content: () -> Content

    private struct EdgeOverflow: Equatable {
        var leading = false
        var trailing = false
    }

    @State private var overflow = EdgeOverflow()
    @State private var copied = false

    #if os(macOS)
    /// A 30 pt bar over the code: its language, and Copy in words that turn into "Copied" for a moment.
    private var header: some View {
        HStack(spacing: 8) {
            Text(lang.isEmpty ? "code" : lang).font(Theme.MacFont.codeMeta).foregroundStyle(Theme.textSecondary)
            Spacer()
            Button {
                Platform.copy(code)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .contentTransition(.symbolEffect(.replace))
                    if copied { Text("Copied") } else { Text("Copy") }
                }
                .font(Theme.MacFont.codeMeta)
                .foregroundStyle(copied ? Theme.success : Theme.textSecondary)
                .padding(.horizontal, 7).frame(height: 22)
                .macHover(cornerRadius: 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .animation(Motion.quick, value: copied)
        }
        .padding(.leading, 12).padding(.trailing, 5)
        .frame(height: 30)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.macHairline).frame(height: 1) }
    }
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            #if os(macOS)
            header
            #else
            HStack {
                Text(lang.isEmpty ? "code" : lang).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                Button {
                    Platform.copy(code)
                    Haptics.impact(.light, intensity: 0.65)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.4))
                        copied = false
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .contentTransition(.symbolEffect(.replace))
                        if copied { Text("Copied") }
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(copied ? Theme.success : Theme.textSecondary)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .animation(Motion.quick, value: copied)
            }
            .padding(.horizontal, 10).padding(.top, 6)
            #endif
            ScrollView(.horizontal, showsIndicators: false) {
                content()
            }
            .onScrollGeometryChange(for: EdgeOverflow.self) { g in
                let hasOverflow = g.contentSize.width > g.containerSize.width + 1
                let visibleLeading = g.contentOffset.x + g.contentInsets.leading
                let visibleTrailing = visibleLeading + g.containerSize.width
                return EdgeOverflow(
                    leading: hasOverflow && visibleLeading > 1,
                    trailing: hasOverflow && visibleTrailing < g.contentSize.width - 1
                )
            } action: { _, next in
                if overflow != next { overflow = next }
            }
            .mask {
                HStack(spacing: 0) {
                    if overflow.leading {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 18)
                    }
                    Rectangle().fill(.black)
                    if overflow.trailing {
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 24)
                    }
                }
            }
        }
        .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
        #if os(macOS)
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous).strokeBorder(Theme.macSunkenBorder, lineWidth: 1))
        #else
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
        #endif
    }
}
