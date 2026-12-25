import SwiftUI

struct ThoughtRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isWindowVisible) private var windowVisible
    let item: MessageItem
    var live = false
    var translateToChinese = false
    var openFile: (String) -> Void = { _ in }

    private static let glyphColumn: CGFloat = 18
    private static let glyphSpacing: CGFloat = 8

    var body: some View {
        let translator = ThoughtTranslator.shared
        let shouldTranslate = translateToChinese && translator.enabled
        let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayed = item.displayedThoughtText(translate: shouldTranslate)
        // While still live, completed paragraphs translate silently in place without toggling a spinner row
        // on every paragraph boundary (prevents height jitter). Show the spinner once streaming moves on,
        // or while an explicit language pack download is preparing.
        let preparing = shouldTranslate && translator.isPreparingDownload && item.translatedText == nil && ThoughtTranslator.needsEnglishToChinese(trimmed)
        let translating = shouldTranslate && ((!live && item.isTranslating) || preparing)
        let dimForTranslation = translating && item.translatedText == nil
        let hasAttachments = !item.images.isEmpty || !item.files.isEmpty
        if !displayed.isEmpty || hasAttachments {
            #if os(macOS)
            let fontSize: CGFloat = 13 + Theme.MacFont.zoom / 2
            let lineSpacing: CGFloat = 4
            #else
            let fontSize: CGFloat = 14
            let lineSpacing: CGFloat = 3
            #endif
            HStack(alignment: .firstTextBaseline, spacing: Self.glyphSpacing) {
                #if os(macOS)
                MacPulsingSymbolView(
                    systemName: "brain",
                    pointSize: 12.5,
                    color: (live || translating) ? Theme.accent.opacity(0.85) : Theme.thoughtInk.opacity(0.72),
                    pulsing: (live || translating) && !reduceMotion && windowVisible
                )
                .fixedSize()
                .frame(width: Self.glyphColumn)
                .accessibilityHidden(true)
                #else
                Image(systemName: "brain")
                    .font(.footnote)
                    .foregroundStyle((live || translating) ? Theme.accent.opacity(0.85) : Theme.thoughtInk.opacity(0.72))
                    .symbolEffect(.pulse, options: .repeating, isActive: (live || translating) && !reduceMotion)
                    .frame(width: Self.glyphColumn)
                    .accessibilityHidden(true)
                #endif

                VStack(alignment: .leading, spacing: 6) {
                    if !displayed.isEmpty {
                        let thoughtColor = dimForTranslation ? Theme.thoughtInk.opacity(0.78) : Theme.thoughtInk
                        StreamTextSurface(
                            text: displayed,
                            live: live,
                            style: .thought,
                            inlineMarkdown: true,
                            fontSize: fontSize,
                            ink: thoughtColor
                        )
                            .font(.system(size: fontSize))
                            .italic()
                            .lineSpacing(lineSpacing)
                            .foregroundStyle(thoughtColor)
                            .fixedSize(horizontal: false, vertical: true)
                            .environment(\.openURL, OpenURLAction { url in
                                guard let path = MarkdownImages.localPath(of: url) else { return .systemAction }
                                openFile(path)
                                return .handled
                            })
                            .messageMenu(displayed)
                    }
                    if translating {
                        HStack(spacing: 5) {
                            ActivitySpinner(size: 11, color: Theme.textTertiary)
                            Text(translator.isPreparingDownload ? "正在下载本地翻译语言包…" : "正在翻译…")
                                #if os(macOS)
                                .font(Theme.MacFont.meta)
                                #else
                                .font(.caption)
                                #endif
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .transition(.opacity)
                    }
                    if hasAttachments {
                        MessageAttachments(images: item.images, files: item.files)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(Motion.quick, value: translating)
            }
            .padding(.vertical, 3)
            .task(id: "\(item.id.uuidString)|\(live)|\(shouldTranslate)|\(translator.readinessVersion)") {
                guard shouldTranslate else { return }
                if live {
                    translator.translateCompletedParagraphsIfNeeded(item)
                } else {
                    translator.translateIfNeeded(item, live: false)
                }
            }
        }
    }
}

