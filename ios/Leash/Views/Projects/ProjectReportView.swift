import SwiftUI

// STUB: the signatures are fixed; the owner of this file writes the views.

struct ProjectReportView: View {
    // scroll content; no navigation title or toolbar (ProjectReportMenu has the actions)
    let projectId: String
    let reportId: String

    var body: some View { EmptyView() }
}

struct ProjectReportMenu: View {
    // Share as Image, Copy as Markdown, (Mac) Save Image…: for the shell's toolbar
    let projectId: String
    let reportId: String

    var body: some View { EmptyView() }
}
