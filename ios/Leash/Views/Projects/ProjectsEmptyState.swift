import SwiftUI

// STUB: the signatures are fixed; the owner of this file writes the views.

struct ProjectsEmptyState: View {
    enum Kind: Equatable { case notPaired, offline, unsupported, unreadable(String), noProjects, noTasks, noReports, noNotes }
    let kind: Kind
    var action: (() -> Void)? = nil       // the kind's button: Open Settings, Open Chats / Launchpad, New Project, Write Notes

    var body: some View { EmptyView() }
}
