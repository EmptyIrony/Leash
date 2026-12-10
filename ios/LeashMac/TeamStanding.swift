import SwiftUI

/// Your standing instructions per agent (Team settings): the bridge sends an agent's with its work in every thread, as
/// your words, at the start of a thread and with every hand-over to it. Where a harness checks the agent's actions
/// against what the user allowed (Codex's auto review reads only the user's own messages), this is how a lasting
/// permission reaches it, e.g. "merge pull requests you approved".
struct TeamStandingSheet: View {
    let members: [TeamMember]
    /// As the board has them when the sheet opens.
    let standing: [String: String]
    @Environment(\.dismiss) private var dismiss

    @State private var drafts: [String: String] = [:]
    @State private var busy = false
    @State private var error: String?

    private static let limit = 4000

    private func trimmed(_ s: String?) -> String { (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Only the agents whose text changed.
    private var changes: [String: String] {
        var c: [String: String] = [:]
        for m in members where trimmed(drafts[m.id]) != trimmed(standing[m.id]) { c[m.id] = trimmed(drafts[m.id]) }
        return c
    }
    private var tooLong: Bool { members.contains { trimmed(drafts[$0.id]).count > Self.limit } }

    var body: some View {
        NavigationStack {
            Form {
                ForEach(members) { m in
                    Section {
                        TextField(String(localized: "Standing instructions for \(m.name)"), text: binding(m.id),
                                  prompt: Text("None"), axis: .vertical)
                            .labelsHidden()
                            .multilineTextAlignment(.leading)
                            .lineLimit(3...10)
                        if trimmed(drafts[m.id]).count > Self.limit {
                            Label("Keep it under \(Self.limit) characters.", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(Theme.danger)
                        }
                    } header: {
                        Label { Text(verbatim: m.name) } icon: { AgentIcon(agent: m.id, size: 14) }
                    }
                }
                Section {
                } footer: {
                    Text("Sent as your words when a thread starts with an agent and with every hand-over to it. Use it for what you allow once and for all, such as “You may merge pull requests you approved.” Some agents only act on permissions that come from you, not from their system prompt.")
                        .foregroundStyle(Theme.textSecondary)
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.danger)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(Text("Standing Instructions"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(busy || changes.isEmpty || tooLong)
                }
            }
        }
        .frame(minWidth: 460, minHeight: 420)
        .onAppear { if drafts.isEmpty { drafts = standing } }
    }

    private func binding(_ id: String) -> Binding<String> {
        Binding(get: { drafts[id] ?? "" }, set: { drafts[id] = $0 })
    }

    private func save() {
        let c = changes
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                try await TeamModel.shared.setStanding(c)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
