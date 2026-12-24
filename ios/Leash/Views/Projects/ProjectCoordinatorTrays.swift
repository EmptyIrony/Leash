import SwiftUI

// STUB: the signatures are fixed; the owner of this file writes the views.

struct ProjectCoordinatorTrays: View {
    // docked above the coordinator's composer; EmptyView when there is nothing to say
    let project: Project

    var body: some View { EmptyView() }
}

struct ProjectFreshCoordinatorButton: View {
    // the context ring, plus.bubble and its confirmation
    let project: Project
    var showsLabel = false

    var body: some View { EmptyView() }
}

struct ProjectCoordinatorPlaceholder: View {
    // instead of the chat while coordinator.sessionId is nil: starting, or could not start (Try Again), or the sample
    let project: Project

    var body: some View { EmptyView() }
}

struct ProjectHeldCard: View {
    // wakes.held, at the top of Tasks
    let project: Project

    var body: some View { EmptyView() }
}
