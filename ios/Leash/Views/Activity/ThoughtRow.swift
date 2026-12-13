import SwiftUI

struct ThoughtRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
        let displayed = shouldTranslate ? (item.translatedText ?? trimmed) : trimmed
        let translating = shouldTranslate && (item.isTranslating || (translator.isPreparingDownload && !live && item.translatedText == nil && ThoughtTranslator.needsEnglishToChinese(trimmed)))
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
                Image(systemName: "brain")
                    #if os(macOS)
                    .font(.system(size: 12.5))
                    #else
                    .font(.footnote)
                    #endif
                    .foregroundStyle((live || translating) ? Theme.accent.opacity(0.85) : Theme.thoughtInk.opacity(0.72))
                    .symbolEffect(.pulse, options: .repeating, isActive: (live || translating) && !reduceMotion)
                    .frame(width: Self.glyphColumn)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 6) {
                    if !displayed.isEmpty {
                        Text(MarkdownView.inline(displayed, size: fontSize))
                            .font(.system(size: fontSize))
                            .italic()
                            .lineSpacing(lineSpacing)
                            .foregroundStyle(translating ? Theme.thoughtInk.opacity(0.78) : Theme.thoughtInk)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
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
                if shouldTranslate && !live {
                    translator.translateIfNeeded(item, live: false)
                }
            }
        }
    }
}

