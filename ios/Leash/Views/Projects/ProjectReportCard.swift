import SwiftUI

// STUB: the signatures are fixed; the owner of this file writes the views.

struct ProjectReportCard: View {
    // tap / click → projectRouter.openReport
    let project: Project
    let head: ProjectReportHead

    var body: some View { EmptyView() }
}

struct ProjectReportsList: View {
    // every report of a project, newest first, with its empty state (rows only, for a ScrollView)
    let project: Project

    var body: some View { EmptyView() }
}
