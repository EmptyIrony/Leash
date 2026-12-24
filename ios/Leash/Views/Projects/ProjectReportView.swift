import SwiftUI

/// A report as a page: the hero, who worked when, what it came to, what was made, and the coordinator's words. The first
/// time it is opened on this device it makes an entrance; a scroll or a tap ends that at once.
struct ProjectReportView: View {
    let projectId: String
    let reportId: String

    var body: some View {
        ProjectReportPage(projectId: projectId, reportId: reportId).id(reportId)
    }
}

/// What of the page has arrived. Stats, outputs and the text are there from the start.
private enum ProjectReportStage: Int, Comparable {
    case blank, hero, ring, metrics, all
    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

private struct ProjectReportPage: View {
    let projectId: String
    let reportId: String

    @State private var stage: ProjectReportStage
    @State private var width: CGFloat = 0
    @State private var error: String?
    @State private var attempt = 0
    @Environment(\.projectRouter) private var router

    private var projects: ProjectsModel { .shared }
    private var project: Project? { projects.project(projectId) }
    private var report: ProjectReport? { projects.fullReports[reportId] }
    private var head: ProjectReportHead? { report?.head ?? project?.reports.first { $0.id == reportId } }
    private var wide: Bool { width >= 600 }

    init(projectId: String, reportId: String) {
        self.projectId = projectId
        self.reportId = reportId
        _stage = State(initialValue: ProjectsModel.shared.seenReports.contains(reportId) ? .all : .blank)
    }

    #if os(iOS)
    private static let margin: CGFloat = 16
    #else
    private static let margin: CGFloat = 24
    #endif

    var body: some View {
        ScrollView {
            page
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .frame(maxWidth: 760)
                .padding(.horizontal, Self.margin)
                .padding(.top, 12)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity)
        }
        .onScrollPhaseChange { _, phase in
            if phase != .idle { settle() }
        }
        .simultaneousGesture(TapGesture().onEnded { settle() }, including: stage < .all ? .all : .subviews)
        .task(id: attempt) { await arrive() }
        .onDisappear { if report != nil { projects.markSeen(report: reportId) } }
    }

    @ViewBuilder private var page: some View {
        if let head {
            VStack(alignment: .leading, spacing: 26) {
                ProjectReportHero(head: head, name: project?.name ?? "", tint: project?.tint ?? .indigo, report: report, wide: wide,
                                  ringDrawn: stage >= .ring, metricsShown: stage >= .metrics)
                    .opacity(stage >= .hero ? 1 : 0)
                    .offset(y: stage >= .hero || Platform.reduceMotion ? 0 : -6)
                if let report {
                    ProjectReportSections(report: report, project: project, wide: wide, drawn: stage >= .all,
                                          openTask: { router.openTask(projectId, $0) })
                } else {
                    missing
                }
            }
        } else {
            missing.padding(.top, 40)
        }
    }

    @ViewBuilder private var missing: some View {
        if let error {
            VStack(spacing: 12) {
                Label { Text(verbatim: error) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger) }
                    .font(ProjectReportFont.detail)
                    .foregroundStyle(Theme.textPrimary)
                Button("Try Again") { attempt += 1 }
                    .buttonStyle(.glass)
                    .disabled(projects.isStale)
            }
            .frame(maxWidth: .infinity)
            .transition(Motion.reveal)
        } else {
            ActivitySpinner(size: 18).frame(maxWidth: .infinity, minHeight: 60)
        }
    }

    // MARK: the entrance

    private func arrive() async {
        if error != nil { withAnimation(Motion.disclose) { error = nil } }
        if stage == .blank { withAnimation(Motion.layout) { stage = .hero } }
        do {
            try await projects.loadReport(reportId, in: projectId)
        } catch is CancellationError {
            return
        } catch {
            withAnimation(Motion.disclose) { self.error = error.localizedDescription }
            return
        }
        guard stage < .all else { return }
        if Platform.reduceMotion {
            withAnimation(Motion.quick) { stage = .all }
            projects.markSeen(report: reportId)
            return
        }
        guard await pause(100, before: .ring) else { return }
        Haptics.success()
        withAnimation(Motion.draw) { stage = .ring }
        guard await pause(150, before: .metrics) else { return }
        stage = .metrics
        guard await pause(200, before: .all) else { return }
        stage = .all
        try? await Task.sleep(for: .milliseconds(700))
        projects.markSeen(report: reportId)
    }

    /// Waits for the next stage's turn; false when the page left or was settled meanwhile.
    private func pause(_ ms: Int, before next: ProjectReportStage) async -> Bool {
        try? await Task.sleep(for: .milliseconds(ms))
        return !Task.isCancelled && stage < next
    }

    /// Everything at once, still: the reader has moved on.
    private func settle() {
        guard stage < .all, report != nil else { return }
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { stage = .all }
        projects.markSeen(report: reportId)
    }
}
