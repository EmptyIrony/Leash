import SwiftUI

// STUB: the signatures are fixed; the owner of this file writes the views.

struct ProjectWaitingStrip: View {
    let project: Project
    let onReview: (ProjectWaitingItem) -> Void
    var onDismiss: (() -> Void)? = nil

    var body: some View { EmptyView() }
}
