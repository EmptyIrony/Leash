import SwiftUI

/// A report, pushed over the workspace: ⌘[, Esc or the back chevron leaves it.
struct MacProjectReportPage: View {
    let route: MacProjectReportRoute
    @Environment(\.dismiss) private var dismiss
    private var projects: ProjectsModel { .shared }

    private var project: Project? { projects.project(route.projectId) }
    private var title: String { project?.reports.first { $0.id == route.reportId }?.title ?? String(localized: "Report") }

    var body: some View {
        ProjectReportView(projectId: route.projectId, reportId: route.reportId)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { Theme.macCanvas.ignoresSafeArea() }
            .background { MacSheetShortcut(.cancelAction) { dismiss() } }
            .navigationTitle(Text(verbatim: title))
            .navigationSubtitle(Text(verbatim: project?.name ?? ""))
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    ProjectReportMenu(projectId: route.projectId, reportId: route.reportId)
                }
            }
            // archived or gone while it was open
            .onChange(of: project == nil && projects.availability == .ready) { _, gone in if gone { dismiss() } }
    }
}
