import SwiftUI

/// A project at a glance: its name, who runs it and where, what the coordinator last said, the dispatch graph and the
/// counts. It only draws: whoever lists it makes it a button or a link.
struct ProjectCard: View {
    enum Style { case row, tile, compact }   // iPhone Home, Mac Home, Mac list column
    let project: Project
    var style: Style = .row
    var selected = false

    @Environment(\.dynamicTypeSize) private var typeSize
    #if os(macOS)
    @State private var hovering = false
    private static let nameFont = Theme.MacFont.trayTitle
    private static let stepFont = Theme.MacFont.trayBody
    private static let metaFont = Theme.MacFont.meta
    private static let selection = Theme.macSelectedBg
    #else
    private static let nameFont = Font.body.weight(.semibold)
    private static let stepFont = Font.subheadline
    private static let metaFont = Font.caption
    private static let selection = Theme.accent.opacity(0.12)
    #endif

    private var waiting: Int { project.counts.waiting + (project.coordinator.pending > 0 ? 1 : 0) }

    var body: some View {
        Group {
            switch style {
            case .row, .tile: full
            case .compact: compact
            }
        }
        .animation(Motion.quick, value: waiting)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: row and tile

    private var full: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            step
            if style == .tile || !project.tasks.isEmpty {
                ProjectDispatchGraph(project: project, style: .compact).accessibilityHidden(true)
            }
            footer
        }
        .projectCard(attention: waiting > 0, padding: 14, radius: style == .tile ? 14 : Theme.Radius.card)
        .overlay { edge }
        .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        #if os(macOS)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        #endif
    }

    private var radius: CGFloat { style == .tile ? 14 : Theme.Radius.card }

    /// Selected, or under the pointer.
    @ViewBuilder private var edge: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if selected {
            shape.strokeBorder(Theme.accent, lineWidth: 1.5).allowsHitTesting(false)
        } else {
            #if os(macOS)
            shape.fill(Theme.macHoverBg).opacity(hovering ? 0.6 : 0).allowsHitTesting(false)
            #endif
        }
    }

    @ViewBuilder private var header: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                identity(tile: 36)
                standing
            }
        } else {
            HStack(spacing: 10) {
                identity(tile: 36)
                Spacer(minLength: 4)
                standing
            }
        }
    }

    private func identity(tile: CGFloat) -> some View {
        HStack(spacing: 10) {
            ProjectTintTile(tint: project.tint, name: project.name, size: tile)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: project.name)
                    .font(Self.nameFont)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                Text(verbatim: ProjectsModel.shared.agentLabel(project.agent) + " · " + project.folderName)
                    .font(Self.metaFont)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    /// What waits on the user, else when something last happened.
    @ViewBuilder private var standing: some View {
        if waiting > 0 {
            HStack(spacing: 4) {
                Image(systemName: "hand.raised.fill").imageScale(.small).foregroundStyle(Theme.attention)
                Text(verbatim: "\(waiting)").monospacedDigit().foregroundStyle(Theme.textPrimary).contentTransition(.numericText())
            }
            .font(Self.metaFont.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Theme.attention.opacity(0.14), in: .capsule)
            .fixedSize()
            .transition(Motion.pop)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(waiting) waiting on you")
        } else {
            Text(project.updatedDate, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                .font(Self.metaFont)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .fixedSize()
        }
    }

    // MARK: the coordinator's line

    @ViewBuilder private var step: some View {
        let c = project.coordinator
        if c.sessionId == nil, c.error != nil {
            Label { Text("The coordinator could not start").lineLimit(2) } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
            }
            .font(Self.stepFont)
            .foregroundStyle(Theme.textSecondary)
        } else if c.step.isEmpty {
            Text("The coordinator has not answered yet")
                .font(Self.stepFont)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(2, reservesSpace: style == .tile)
        } else {
            Text(verbatim: c.step)
                .font(Self.stepFont)
                .foregroundStyle(c.running ? Theme.textPrimary : Theme.textSecondary)
                .lineLimit(2, reservesSpace: style == .tile)
                .multilineTextAlignment(.leading)
                .shimmer(c.running && !ProjectsModel.shared.isStale)
                .id(c.step)
                .transition(Motion.swap)
                .animation(Motion.quick, value: c.step)
        }
    }

    // MARK: footer

    @ViewBuilder private var footer: some View {
        let s = project.stats
        let changed = s.adds > 0 || s.dels > 0
        if project.counts.total > 0 || project.wakes.held || changed {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    chips
                    Spacer(minLength: 8)
                    if changed { lines(s) }
                }
                VStack(alignment: .leading, spacing: 6) {
                    chips
                    if changed { lines(s) }
                }
            }
        } else if style == .tile {
            Text("No Tasks Yet").font(Self.metaFont).foregroundStyle(Theme.textTertiary)
        }
    }

    private var chips: some View { ProjectCountChips(counts: project.counts, paused: project.wakes.held) }

    private func lines(_ s: ProjectStats) -> some View {
        HStack(spacing: 5) {
            if s.adds > 0 { Text(verbatim: "+" + compactNumber(s.adds)).foregroundStyle(Theme.success) }
            if s.dels > 0 { Text(verbatim: "−" + compactNumber(s.dels)).foregroundStyle(Theme.danger) }
        }
        .font(Self.metaFont)
        .monospacedDigit()
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(s.adds) lines added, \(s.dels) removed")
    }

    // MARK: the list column's row

    private var compact: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
        return HStack(spacing: 10) {
            ProjectTintTile(tint: project.tint, name: project.name, size: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: project.name)
                    .font(Self.nameFont)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                if project.counts.total > 0 || project.wakes.held {
                    ProjectCountChips(counts: project.counts, paused: project.wakes.held, compact: true)
                } else {
                    Text(verbatim: ProjectsModel.shared.agentLabel(project.agent))
                        .font(Self.metaFont)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            standing
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        .background(selected ? Self.selection : Color.clear, in: shape)
        #if os(macOS)
        .background(hovering && !selected ? Theme.macHoverBg : Color.clear, in: shape)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        #endif
        .contentShape(shape)
    }
}
