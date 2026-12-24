import SwiftUI

// STUB: the signatures are fixed; the owner of this file writes the views.

struct NewProjectForm: View {
    // the whole sheet with its own Cancel / Create; `created` gets the new project's id
    let created: (String) -> Void
    let cancel: () -> Void

    var body: some View { EmptyView() }
}
