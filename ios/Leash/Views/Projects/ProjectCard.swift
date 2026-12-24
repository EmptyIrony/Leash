import SwiftUI

// STUB: the signatures are fixed; the owner of this file writes the views.

struct ProjectCard: View {
    enum Style { case row, tile, compact }   // iPhone Home, Mac Home, Mac list column
    let project: Project
    var style: Style = .row
    var selected = false

    var body: some View { EmptyView() }
}
