import SwiftUI

/// A line across the conversation where its context was compacted: above it the agent only knows a summary. The one made
/// while nobody was looking (idle, the prompt cache about to expire) stands out and says why.
struct CompactionDivider: View {
    let title: String
    let detail: String?
    let compaction: ContextCompaction

    private var idle: Bool { compaction.cause == .idle }
    private var tint: Color { idle ? Theme.attention : Theme.textSecondary }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                rule(from: .leading)
                Label(title, systemImage: "arrow.down.right.and.arrow.up.left")
                    .font(titleFont)
                    .foregroundStyle(tint)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                rule(from: .trailing)
            }
            Text(verbatim: facts)
                .font(factsFont)
                .foregroundStyle(Theme.textSecondary)
            if let detail {
                Text(detail)
                    .font(detailFont)
                    .foregroundStyle(Theme.textTertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 420)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    /// Fades in from the edge, full at the words.
    private func rule(from edge: UnitPoint) -> some View {
        Capsule()
            .fill(LinearGradient(colors: [tint.opacity(0.12), tint.opacity(idle ? 0.75 : 0.4)], startPoint: edge,
                                 endPoint: edge == .leading ? .trailing : .leading))
            .frame(minWidth: 20, maxWidth: .infinity)
            .frame(height: idle ? 1.5 : 1)
            .accessibilityHidden(true)
    }

    /// "14:32 · 372k → 19k tok"
    private var facts: String {
        let time = Date(timeIntervalSince1970: compaction.at / 1000)
        var parts = [Calendar.current.isDateInToday(time) ? time.formatted(date: .omitted, time: .shortened) : time.formatted(date: .abbreviated, time: .shortened)]
        if let before = compaction.beforeTokens {
            let after = compaction.afterTokens.map { " → \(compactNumber($0))" } ?? ""
            parts.append("\(compactNumber(before))\(after) tok")
        }
        return parts.joined(separator: " · ")
    }

    #if os(macOS)
    private var titleFont: Font { .system(size: 13, weight: .semibold) }
    private var factsFont: Font { .system(size: 11.5).monospacedDigit() }
    private var detailFont: Font { .system(size: 11.5) }
    #else
    private var titleFont: Font { .subheadline.weight(.semibold) }
    private var factsFont: Font { .caption.monospacedDigit() }
    private var detailFont: Font { .caption }
    #endif
}
