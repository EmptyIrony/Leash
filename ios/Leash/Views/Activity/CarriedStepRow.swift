import SwiftUI

/// The step the agent is still at above the user's latest message (ChatStore+Carried.swift), where the wait for its answer
/// would stand. A tap unfolds the group that step is listed in.
struct CarriedStepRow: View {
    let carried: CarriedStep
    let listedIn: UUID?
    let store: ChatStore

    private static let glyphColumn: CGFloat = 18
    private static let glyphSpacing: CGFloat = 8

    var body: some View {
        Button {
            guard let id = listedIn else { return }
            Haptics.selection()
            withAnimation(Motion.disclose) {
                if store.expandedGroups.contains(id) { store.expandedGroups.remove(id) } else { store.expandedGroups.insert(id) }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .center, spacing: Self.glyphSpacing) {
                    OrbitLiveBeacon(size: 4.5).frame(width: Self.glyphColumn)
                    HStack(alignment: .center, spacing: 6) {
                        action
                        if let start = carried.startedAt {
                            Text(verbatim: "·")
                                .foregroundStyle(Theme.textTertiary.opacity(0.75))
                            ActivityTimer(since: start).fixedSize()
                        }
                    }
                    Spacer(minLength: 4)
                }
                .frame(minHeight: 20)
                if carried.messageNext {
                    Text("Your message is next, after this step")
                        #if os(macOS)
                        .font(Theme.MacFont.meta)
                        #else
                        .font(.caption)
                        #endif
                        .foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, Self.glyphColumn + Self.glyphSpacing)
                }
            }
            #if os(macOS)
            .padding(.vertical, 4).padding(.horizontal, 6)
            .macHover(cornerRadius: 6)
            .padding(.horizontal, -6)
            #else
            .padding(.vertical, 2)
            #endif
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable(scale: 1))
        .allowsHitTesting(listedIn != nil)
        .animation(Motion.quick, value: carried.action)
    }

    /// Cross-fades when an earlier of several steps takes over.
    private var action: some View {
        ZStack(alignment: .leading) {
            Text(carried.action).id(carried.action).transition(Motion.swap)
        }
        #if os(macOS)
        .font(Theme.MacFont.activityDetail)
        #else
        .font(.footnote)
        #endif
        .foregroundStyle(Theme.textSecondary)
        .lineLimit(1)
        .truncationMode(.middle)
        .shimmer(true, leadingInset: 26)
    }
}

/// How long the turn, or a step of it, has been running.
struct ActivityTimer: View {
    let start: Date
    @Environment(\.isWindowVisible) private var windowVisible
    init(since start: Date) { self.start = start }

    var body: some View {
        #if os(iOS)
        if IOSPowerPolicy.shared.isActive {
            TimelineView(.periodic(from: .now, by: 1)) { tl in
                let secs = tl.date.timeIntervalSince(start).rounded()
                Text(durationText(secs))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                    .contentTransition(.numericText(countsDown: false))
                    .animation(Motion.quick, value: secs)
            }
        } else {
            Text(durationText(Date().timeIntervalSince(start).rounded()))
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
        }
        #else
        if windowVisible {
            TimelineView(.periodic(from: .now, by: 1)) { tl in
                let secs = tl.date.timeIntervalSince(start).rounded()
                Text(durationText(secs))
                    .font(Theme.MacFont.meta.monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                    .contentTransition(.numericText(countsDown: false))
                    .animation(Motion.quick, value: secs)
            }
        } else {
            Text(durationText(Date().timeIntervalSince(start).rounded()))
                .font(Theme.MacFont.meta.monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
        }
        #endif
    }
}
