import SwiftUI

// STUB: the signatures are fixed; the owner of this file writes the views.

struct ProjectStatusPill: View {
    let task: ProjectTask

    var body: some View { EmptyView() }
}

struct ProjectCountChips: View {
    let counts: ProjectCounts
    var paused = false                    // wakes.held
    var compact = false

    var body: some View { EmptyView() }
}
