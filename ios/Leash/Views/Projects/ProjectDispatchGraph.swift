import SwiftUI

// STUB: the signatures are fixed; the owner of this file writes the views.

struct ProjectDispatchGraph: View {
    enum Style { case compact, hero, placeholder }
    var project: Project? = nil          // nil only for .placeholder
    var style: Style = .compact
    var onOpenTask: ((String) -> Void)? = nil   // a task id (.hero)

    var body: some View { EmptyView() }
}
