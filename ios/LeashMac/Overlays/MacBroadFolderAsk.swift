import SwiftUI

/// The user is about to open their home folder or a whole volume of this Mac to agents; `proceed` goes on once they agree.
struct MacBroadFolderAsk {
    let folder: String
    let proceed: () -> Void
}

extension View {
    func asksForBroadFolder(_ ask: Binding<MacBroadFolderAsk?>) -> some View {
        alert("Allow agents to use all of this folder?",
              isPresented: Binding(get: { ask.wrappedValue != nil }, set: { if !$0 { ask.wrappedValue = nil } }),
              presenting: ask.wrappedValue) { asked in
            Button("Allow and Continue") { asked.proceed() }
            Button("Cancel", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
        } message: { asked in
            Text("\(asked.folder) is your home folder or a whole drive. Agents will be able to read everything in it without asking, including saved keys and passwords. It’s safer to choose just the project’s folder.")
        }
    }
}
