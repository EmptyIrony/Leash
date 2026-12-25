#if os(iOS)
import SwiftUI

/// Foreground project haptics (away from the app `ProjectAlerts` speaks). Drawn invisibly in `RootView` so a change
/// counts once whichever tab is open. Only fires a warning for newly failed/agent-down tasks when the coordinator
/// cannot answer (fallback); when the coordinator is working, its own answer signals instead.
struct IOSProjectFeedback: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var inFrontSince: Date?

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: scenePhase, initial: true) { _, phase in inFrontSince = phase == .active ? (inFrontSince ?? Date()) : nil }
            .onChange(of: marks) { old, new in react(old, new) }
    }

    private var marks: ProjectAlertPolicy.FeedbackMarks {
        let model = ProjectsModel.shared
        return ProjectAlertPolicy.FeedbackMarks.from(
            projects: model.projects,
            known: model.availability == .ready,
            sample: model.isSample,
            isAgentReady: { model.app.isReady($0) }
        )
    }

    private func react(_ old: ProjectAlertPolicy.FeedbackMarks, _ new: ProjectAlertPolicy.FeedbackMarks) {
        // what happened while the app was away arrives in its first moments in front: that is on screen, not news
        guard let since = inFrontSince, Date().timeIntervalSince(since) > 3 else { return }
        switch ProjectAlertPolicy.feedback(from: old, to: new) {
        case .warning: Haptics.warning()
        case nil: break
        }
    }
}
#endif
