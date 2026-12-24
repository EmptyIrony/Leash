#if os(iOS)
import SwiftUI

/// What changes in the projects, felt while the app is in front (away from it ProjectAlerts speaks). It draws nothing;
/// RootView keeps one, so a change counts once whichever tab shows it.
struct IOSProjectFeedback: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var inFrontSince: Date?

    private struct Marks: Equatable {
        var sample = false
        /// The bridge (or the sample) has said what there is: only what comes after that is news.
        var known = false
        var waits: Set<String> = []
        var reviews: Set<String> = []
        var reports: Set<String> = []
        /// Projects with nothing left to do.
        var finished: Set<String> = []
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: scenePhase, initial: true) { _, phase in inFrontSince = phase == .active ? (inFrontSince ?? Date()) : nil }
            .onChange(of: marks) { old, new in react(old, new) }
    }

    private var marks: Marks {
        let model = ProjectsModel.shared
        var m = Marks()
        m.sample = model.isSample
        m.known = model.availability == .ready
        for p in model.projects {
            for t in p.tasks {
                let at = p.id + "." + t.id + "." + String(Int(t.statusAt))
                switch t.status {
                // a permission or a question already announces itself as a request; a stop is the user's own doing
                case .waitingOnYou: if t.wait?.requestKey == nil, t.wait?.reason != .stopped { m.waits.insert(at) }
                case .readyForReview: m.reviews.insert(at)
                case .working, .done: break
                }
            }
            for r in p.reports { m.reports.insert(r.id) }
            if p.counts.done > 0, p.counts.done == p.counts.total { m.finished.insert(p.id) }
        }
        return m
    }

    private func react(_ old: Marks, _ new: Marks) {
        guard old.known, new.known, old.sample == new.sample else { return }
        // what happened while the app was away arrives in its first moments in front: that is on screen, not news
        guard let since = inFrontSince, Date().timeIntervalSince(since) > 3 else { return }
        if !new.waits.isSubset(of: old.waits) {
            Haptics.warning()
        } else if !ProjectsModel.shared.busy.isEmpty {
            // the user's own tap brought this about, and its call answers for itself
        } else if !new.reviews.isSubset(of: old.reviews) || !new.reports.isSubset(of: old.reports) || !new.finished.isSubset(of: old.finished) {
            Haptics.success()
        }
    }
}
#endif
