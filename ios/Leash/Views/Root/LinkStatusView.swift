import SwiftUI

/// Compact link path + latency pill segment for sidebar footers and settings rows.
struct LinkPathBadgeText: View {
    let path: LinkPathPush?
    let latencyMs: Int?
    @Environment(\.locale) private var locale

    var body: some View {
        if let text = LinkPathDisplay.badgeText(path: path, latencyMs: latencyMs, locale: locale) {
            Text(verbatim: text)
                .monospacedDigit()
                .foregroundStyle(LinkPathDisplay.isRelayed(path) ? Theme.attention : Theme.textSecondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }
}
