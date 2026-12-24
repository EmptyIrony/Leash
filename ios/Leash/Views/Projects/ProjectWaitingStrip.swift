import SwiftUI

/// One line while something in a project waits on the user and the tasks are not on screen: how many, what has waited the
/// longest, and the way there. Nothing when nothing waits.
struct ProjectWaitingStrip: View {
    let project: Project
    let onReview: (ProjectWaitingItem) -> Void
    var onDismiss: (() -> Void)? = nil

    #if os(macOS)
    private static let font = Theme.MacFont.trayDetail
    private static let height: CGFloat = 36
    #else
    private static let font = Font.footnote
    private static let height: CGFloat = 44
    #endif

    var body: some View {
        let items = ProjectsModel.shared.waiting(in: project)
        if let first = items.first {
            HStack(spacing: 6) {
                review(first, count: items.count)
                if let onDismiss { dismiss(onDismiss) }
            }
            .padding(.leading, 12).padding(.trailing, onDismiss == nil ? 6 : 2)
            .frame(minHeight: Self.height)
            .background(Theme.attention.opacity(0.10), in: shape)
            .overlay { shape.strokeBorder(Theme.attention.opacity(0.35), lineWidth: 1).allowsHitTesting(false) }
            .animation(Motion.quick, value: items.map(\.id))
            .accessibilityElement(children: .contain)
        }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous) }

    private func review(_ item: ProjectWaitingItem, count: Int) -> some View {
        Button { onReview(item) } label: {
            HStack(spacing: 7) {
                Image(systemName: "hand.raised.fill").imageScale(.small).foregroundStyle(Theme.attention)
                Text("\(count) waiting on you")
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textPrimary)
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .layoutPriority(1)
                Text(verbatim: "· " + title(item))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .id(item.id)
                    .transition(Motion.swap)
                Spacer(minLength: 4)
                Text("Review")
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Theme.accent.opacity(0.12), in: .capsule)
                    .fixedSize()
            }
            .font(Self.font)
            .frame(minHeight: Self.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable(scale: 1))
    }

    private func dismiss(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: Self.height - 4, height: Self.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityLabel("Dismiss")
    }

    private func title(_ item: ProjectWaitingItem) -> String { item.task?.title ?? String(localized: "Coordinator") }
}
