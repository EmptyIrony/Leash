import SwiftUI

// STUB: the signatures are fixed; the owner of this file writes the views.

struct ProjectTaskCard: View {
    // tap / click → projectRouter.openTask
    let project: Project
    let task: ProjectTask
    var selected = false
    var showsFooter = true

    var body: some View { EmptyView() }
}
