import SwiftUI

/// A report in a list: its title and what it comes to, with a dot until it was opened on this device.
struct ProjectReportCard: View {
    let project: Project
    let head: ProjectReportHead

    @Environment(\.projectRouter) private var router
    @Environment(\.dynamicTypeSize) private var typeSize

    private var unseen: Bool { ProjectsModel.shared.isNew(head) }
    private var large: Bool { typeSize.isAccessibilitySize }

    #if os(iOS)
    private static let title = Font.body.weight(.semibold)
    private static let words = Font.subheadline
    #else
    private static let title = Theme.MacFont.trayTitle
    private static let words = Theme.MacFont.trayBody
    #endif

    var body: some View {
        Button { router.openReport(project.id, head.id) } label: {
            HStack(alignment: .top, spacing: 12) {
                if !large { ProjectReportTile(tint: project.tint) }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: head.title).font(Self.title).foregroundStyle(Theme.textPrimary).lineLimit(2)
                        if unseen { Circle().fill(Theme.accent).frame(width: 8, height: 8).transition(Motion.pop) }
                    }
                    if !head.headline.isEmpty {
                        Text(verbatim: head.headline).font(Self.words).foregroundStyle(Theme.textSecondary).lineLimit(3)
                    }
                    Text(Date(ms: head.at), format: .relative(presentation: .named))
                        .font(ProjectReportFont.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.top, 3)
            }
            .projectCard()
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        }
        .buttonStyle(.pressable(scale: 0.98))
        .accessibilityElement(children: .combine)
        .accessibilityValue(unseen ? Text("Not opened yet") : Text(verbatim: ""))
        .accessibilityAddTraits(.isButton)
    }
}

/// The report's mark on its project's tint.
struct ProjectReportTile: View {
    let tint: ProjectTint
    var size: CGFloat = 32

    var body: some View {
        Image(systemName: "chart.bar.doc.horizontal.fill")
            .font(.system(size: size * 0.48, weight: .medium))
            .foregroundStyle(tint.color)
            .frame(width: size, height: size)
            .background(tint.color.opacity(0.16), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Every report of a project, newest first: rows for a ScrollView.
struct ProjectReportsList: View {
    let project: Project

    var body: some View {
        if project.reports.isEmpty {
            ProjectsEmptyState(kind: .noReports)
        } else {
            VStack(spacing: 10) {
                ForEach(project.reports) { head in ProjectReportCard(project: project, head: head) }
            }
        }
    }
}
