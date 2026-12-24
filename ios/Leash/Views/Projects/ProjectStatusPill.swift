import SwiftUI

/// Where a task stands: symbol and label in a tinted capsule. A task being handed over shows that instead.
struct ProjectStatusPill: View {
    let task: ProjectTask
    @Environment(\.dynamicTypeSize) private var typeSize

    private enum Mark: Equatable {
        case spinner, beacon
        case symbol(String)
    }

    #if os(macOS)
    private static let font = Theme.MacFont.meta.weight(.semibold)
    #else
    private static let font = Font.caption.weight(.semibold)
    #endif

    private var handoff: ProjectHandoff? { task.handoff }
    private var starts: Bool { task.status == .working && task.sessionId == nil && !task.running }
    private var works: Bool { task.status == .working && task.running }

    private var mark: Mark {
        if handoff != nil { return .symbol("arrow.triangle.swap") }
        if starts { return .spinner }
        return works ? .beacon : .symbol(task.statusStyle.symbol)
    }

    private var label: String {
        if let handoff { return String(localized: "Handing to \(ProjectsModel.shared.agentLabel(handoff.to))…") }
        return starts ? String(localized: "Starting…") : task.statusStyle.label
    }

    var body: some View {
        let color: Color = handoff == nil ? task.statusStyle.color : Theme.accent
        HStack(spacing: 5) {
            symbol(color)
            Text(verbatim: label)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .shimmer((works || handoff != nil) && !ProjectsModel.shared.isStale)
                .id(label)
                .transition(Motion.swap)
        }
        .font(Self.font)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(color.opacity(0.14), in: .capsule)
        .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
        .animation(Motion.quick, value: label)
        .animation(Motion.quick, value: mark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label))
    }

    @ViewBuilder private func symbol(_ color: Color) -> some View {
        switch mark {
        case .spinner: ActivitySpinner(size: 12, color: color)
        case .beacon: OrbitLiveBeacon(size: 5)
        case .symbol(let name):
            Image(systemName: name)
                .imageScale(.small)
                .foregroundStyle(color)
                .contentTransition(.symbolEffect(.replace))
        }
    }
}

/// How many tasks stand where. Zeros are left out; when everything is through it says so. `compact` has no labels.
struct ProjectCountChips: View {
    let counts: ProjectCounts
    var paused = false                    // wakes.held
    var compact = false

    private struct Chip: Identifiable {
        let id: String
        let symbol: String
        let color: Color
        let count: Int
        let label: String
        let short: String
    }

    #if os(macOS)
    private static let font = Theme.MacFont.meta
    #else
    private static let font = Font.caption
    #endif

    private var chips: [Chip] {
        let all: [(ProjectTaskStatus, String, String)] = [
            (.waitingOnYou, String(localized: "\(counts.waiting) waiting"), String(localized: "count.short.waiting", defaultValue: "\(counts.waiting) waiting")),
            (.working, String(localized: "\(counts.working) working"), String(localized: "count.short.working", defaultValue: "\(counts.working) working")),
            (.readyForReview, String(localized: "\(counts.review) in review"), String(localized: "count.short.review", defaultValue: "\(counts.review) review")),
            (.done, String(localized: "\(counts.done) done"), String(localized: "count.short.done", defaultValue: "\(counts.done) done")),
        ]
        return all.filter { counts[$0.0] > 0 }
            .map { Chip(id: $0.0.rawValue, symbol: $0.0.symbol, color: $0.0.color, count: counts[$0.0], label: $0.1, short: $0.2) }
    }

    var body: some View {
        Group {
            if counts.isThrough {
                HStack(spacing: 10) {
                    Label { Text("All done") } icon: { Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.success) }
                        .labelStyle(ProjectChipLabelStyle())
                        .transition(Motion.pop)
                    if paused { pausedChip }
                }
            } else if compact {
                row(chips)
            } else {
                ViewThatFits(in: .horizontal) {
                    row(chips)
                    row(chips, short: true)
                    VStack(alignment: .leading, spacing: 4) {
                        row(Array(chips.prefix(2)), last: false)
                        row(Array(chips.dropFirst(2)))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(chips) { chip($0) }
                        if paused { pausedChip }
                    }
                }
            }
        }
        .font(Self.font)
        .foregroundStyle(Theme.textSecondary)
        .animation(Motion.quick, value: counts)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
    }

    private var spoken: String {
        let words = counts.isThrough ? String(localized: "All done") : counts.spoken
        return paused ? words + ", " + String(localized: "Paused") : words
    }

    private func row(_ chips: [Chip], last: Bool = true, short: Bool = false) -> some View {
        HStack(spacing: compact || short ? 8 : 10) {
            ForEach(chips) { chip($0, short: short) }
            if paused, last { pausedChip }
        }
    }

    private func chip(_ c: Chip, short: Bool = false) -> some View {
        Label {
            Text(verbatim: compact ? "\(c.count)" : (short ? c.short : c.label))
                .monospacedDigit()
                .contentTransition(.numericText())
                .lineLimit(1)
        } icon: {
            Image(systemName: c.symbol).foregroundStyle(c.color)
        }
        .labelStyle(ProjectChipLabelStyle())
        .transition(Motion.pop)
    }

    private var pausedChip: some View {
        Label {
            if !compact { Text("Paused").lineLimit(1) }
        } icon: {
            Image(systemName: "pause.circle.fill").foregroundStyle(Theme.attention)
        }
        .labelStyle(ProjectChipLabelStyle())
        .transition(Motion.pop)
    }
}

private struct ProjectChipLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
        .fixedSize()
    }
}

extension ProjectCounts {
    /// Nothing works, waits or is left to check, and there was something.
    var isThrough: Bool { working == 0 && waiting == 0 && review == 0 && done > 0 }

    /// For VoiceOver.
    var spoken: String {
        String(localized: "\(working) working, \(waiting) waiting on you, \(review) ready for review, \(done) done")
    }
}
