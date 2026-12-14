import SwiftUI

/// Inline plan/checklist checkpoint emitted in the live timeline whenever the agent creates or refreshes its plan,
/// so the latest progress stays right at the bottom without scrolling back up to the turn header.
struct LiveChecklistRow: View {
    let item: LiveChecklist
    let store: ChatStore

    private static let glyphColumn: CGFloat = 18
    private static let glyphSpacing: CGFloat = 8

    private var open: Bool { store.isChecklistExpanded(groupID: item.id, live: true) }

    var body: some View {
        let completedCount = item.steps.reduce(0) { $0 + ($1.status == "completed" ? 1 : 0) }
        let total = max(1, item.steps.count)
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            Button {
                Haptics.selection()
                withAnimation(Motion.disclose) {
                    store.toggleChecklist(groupID: item.id, live: true)
                }
            } label: {
                HStack(alignment: .center, spacing: Self.glyphSpacing) {
                    RingGauge(
                        fraction: Double(completedCount) / Double(total),
                        size: 13,
                        lineWidth: 1.8,
                        tint: item.isLatest ? Theme.accent : Theme.textTertiary
                    )
                    .frame(width: Self.glyphColumn)

                    HStack(alignment: .center, spacing: 5) {
                        Text("Plan")
                            #if os(macOS)
                            .font(Theme.MacFont.activityHeader)
                            #else
                            .font(.footnote.weight(.semibold))
                            #endif
                            .foregroundStyle(item.isLatest ? Theme.textPrimary : Theme.textSecondary)

                        Text(verbatim: "·")
                            .foregroundStyle(Theme.textTertiary)

                        Text("\(completedCount)/\(item.steps.count) steps")
                            #if os(macOS)
                            .font(Theme.MacFont.meta.monospacedDigit())
                            #else
                            .font(.footnote.monospacedDigit())
                            #endif
                            .contentTransition(.numericText())
                            .foregroundStyle(Theme.textSecondary)
                    }

                    Spacer(minLength: 6)

                    Image(systemName: "chevron.down")
                        #if os(macOS)
                        .font(.system(size: 10, weight: .semibold))
                        #else
                        .font(.caption2.weight(.semibold))
                        #endif
                        .foregroundStyle(Theme.textTertiary)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable(scale: 1))

            if open {
                ChecklistView(steps: item.steps)
                    .padding(.leading, Self.glyphColumn + Self.glyphSpacing)
                    .transition(Motion.reveal)
            }
        }
        #if os(macOS)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(item.isLatest ? Theme.bgRaised : Theme.bgSunken, in: shape)
        .overlay(shape.strokeBorder(Theme.macSunkenBorder, lineWidth: 1))
        #else
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(item.isLatest ? Theme.bgRaised : Theme.bgSunken, in: shape)
        .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 1))
        #endif
        .opacity(item.isLatest ? 1 : 0.78)
        .animation(Motion.quick, value: item.isLatest)
        .animation(Motion.quick, value: completedCount)
        .haptic(.increase, trigger: completedCount) { old, new in item.isLatest && new > old }
    }
}
