import SwiftUI

/// A report under its hero.
struct ProjectReportSections: View {
    let report: ProjectReport
    let project: Project?
    let wide: Bool
    let drawn: Bool
    let openTask: (String) -> Void

    @State private var allOutputs = false

    private static let mostOutputs = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            if !report.lanes.isEmpty {
                ProjectReportSection("Who Worked When") {
                    ProjectLanesChart(lanes: report.lanes, until: Date(ms: report.head.at), tint: project?.tint ?? .indigo, drawn: drawn,
                                      onOpenTask: project == nil ? nil : { id in if known(id) { openTask(id) } })
                        .projectCard(padding: 16, radius: ProjectReportFont.radius)
                }
            }
            ProjectStatsBand(stats: report.stats, wide: wide)
            if !report.outputs.isEmpty { outputs }
            if !report.body.isEmpty {
                ProjectReportSection("Report") {
                    MarkdownView(text: report.body)
                        .environment(\.embedAgent, project?.agent ?? "agy")
                        .frame(maxWidth: Theme.readingWidth, alignment: .leading)
                }
            }
            footer
        }
    }

    private func known(_ taskId: String) -> Bool { project?.tasks.contains { $0.id == taskId } ?? false }

    // MARK: outputs

    /// In the order they matter: did it pass, what was committed, then the files and papers.
    private static let kinds: [ProjectOutputKind] = [.check, .commit, .branch, .file, .doc, .link]

    private var outputs: some View {
        let sorted = Self.kinds.flatMap { kind in report.outputs.filter { $0.kind == kind } }
        let shown = allOutputs ? sorted : Array(sorted.prefix(Self.mostOutputs))
        return ProjectReportSection("Outputs") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Self.kinds.filter { kind in shown.contains { $0.kind == kind } }, id: \.self) { kind in
                    kindTitle(kind)
                    ForEach(shown.filter { $0.kind == kind }) { output in row(output) }
                }
                if shown.count < sorted.count { more(sorted.count) }
            }
            .projectCard(padding: 12, radius: ProjectReportFont.radius)
        }
    }

    private func kindTitle(_ kind: ProjectOutputKind) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: kind.title)
            Text(verbatim: "\(report.outputs.filter { $0.kind == kind }.count)").monospacedDigit().foregroundStyle(Theme.textTertiary)
        }
        .font(ProjectReportFont.caption.weight(.semibold))
        .foregroundStyle(Theme.textSecondary)
        .padding(.top, 8).padding(.bottom, 2)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    /// A file is on the computer of the agent that made it.
    private func row(_ output: ProjectOutput) -> some View {
        let maker = project?.tasks.first { task in task.outputs.contains { $0.id == output.id } }
        return ProjectOutputRow(output: output, agent: maker?.agent ?? project?.agent ?? "", sessionId: maker?.sessionId)
    }

    private func more(_ n: Int) -> some View {
        Button { withAnimation(Motion.disclose) { allOutputs = true } } label: {
            Text("Show All \(n)")
                .font(ProjectReportFont.caption.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .frame(maxWidth: .infinity, minHeight: ProjectReportFont.target, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable(scale: 1))
    }

    private var footer: some View {
        let when = Date(ms: report.head.at).formatted(.dateTime.year().month().day().hour().minute())
        return Group {
            if let project {
                Text("Written by the coordinator (\(ProjectsModel.shared.agentLabel(project.agent))) · \(when)")
            } else {
                Text(verbatim: when)
            }
        }
        .font(ProjectReportFont.caption)
        .foregroundStyle(Theme.textTertiary)
    }
}

/// A headed part of the page; the heading sits on the page itself.
struct ProjectReportSection<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: () -> Content

    init(_ title: LocalizedStringKey, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(ProjectReportFont.section)
                .foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
