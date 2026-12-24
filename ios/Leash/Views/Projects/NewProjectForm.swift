import SwiftUI

/// A new project: a name and an agent are enough; the rest has a default or can be said later.
struct NewProjectForm: View {
    let created: (String) -> Void
    let cancel: () -> Void

    @State private var name = ""
    @State private var agent = ""
    @State private var folder: String?
    @State private var tint: ProjectTint = .indigo
    @State private var goal = ""
    @State private var notes = ""
    @State private var notesOpen = false
    @State private var browsing = false
    @FocusState private var nameFocused: Bool
    @AppStorage("lastNewAgent") private var lastAgent = "agy"

    private static let card = "project.new"

    private var projects: ProjectsModel { .shared }
    private var busy: Bool { projects.busy.contains(Self.card) }
    private var agents: [String] { projects.isSample ? ["claude", "codex", "agy"] : projects.app.agents.map(\.id) }
    private var canCreate: Bool { !name.trimmed.isEmpty && ready(agent) && !projects.isStale }

    private func ready(_ id: String) -> Bool { projects.isSample ? !id.isEmpty : projects.app.isReady(id) }

    var body: some View {
        NewProjectSheet(title: "New Project", confirm: "Create", ready: canCreate, busy: busy, cancel: cancel, action: create) {
            form
        }
        .onAppear(perform: prepare)
        .task { @MainActor in nameFocused = true }
        .onChange(of: agent) { _, _ in folder = nil }   // another agent may be on another computer
        .onDisappear { projects.cardErrors[Self.card] = nil }
    }

    private var form: some View {
        Form {
            if projects.cardErrors[Self.card] != nil { Section { ProjectCallError(card: Self.card) } }
            Section {
                TextField("Name", text: $name, prompt: Text("e.g. Combat and balance"))
                    .focused($nameFocused)
                    .submitLabel(.done)
                LabeledContent("Color") { NewProjectTints(tint: $tint) }
            }
            Section("Agent") {
                if agents.isEmpty { Text("Start an agent first").foregroundStyle(Theme.textSecondary) }
                ForEach(agents, id: \.self) { id in agentRow(id) }
            }
            Section {
                NewProjectFolderRow(agent: agent, folder: folder, fallback: "Agent's home folder", browsing: $browsing, clear: { folder = nil })
            }
            Section("First Message") {
                TextField("First Message", text: $goal, prompt: Text("What should the coordinator start on?"), axis: .vertical)
                    .lineLimit(3...8)
                    .formFieldLabelHidden()
            }
            Section {
                DisclosureGroup(isExpanded: $notesOpen) {
                    TextField("Notes", text: $notes, prompt: Text("Goals, house rules, anything every task should know"), axis: .vertical)
                        .lineLimit(4...14)
                        .formFieldLabelHidden()
                } label: {
                    Text("Notes")
                }
            }
        }
        .formStyle(.grouped)
        #if os(macOS)
        .scrollContentBackground(.hidden)
        #else
        .scrollDismissesKeyboard(.interactively)
        #endif
        .projectFolderBrowser($browsing, from: folder, agent: agent) { folder = $0 }
    }

    private func agentRow(_ id: String) -> some View {
        let up = ready(id)
        return Button { agent = id; Haptics.selection() } label: {
            HStack(spacing: 10) {
                AgentIcon(agent: id, size: 18)
                Text(verbatim: projects.agentLabel(id)).foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 8)
                if !up {
                    Text("Not running").foregroundStyle(Theme.textTertiary)
                } else if id == agent {
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Theme.accent)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!up)
        .opacity(up ? 1 : 0.55)
        .accessibilityAddTraits(id == agent ? .isSelected : [])
    }

    /// The agent used last when it is up, and a colour no project has yet.
    private func prepare() {
        guard agent.isEmpty else { return }
        agent = agents.contains(lastAgent) && ready(lastAgent) ? lastAgent : agents.first(where: ready) ?? ""
        let taken = Set(projects.projects.map(\.tint))
        tint = ProjectTint.allCases.first { !taken.contains($0) } ?? .indigo
    }

    private func create() {
        guard canCreate, !busy else { return }
        Task {
            await projects.perform(Self.card) {
                let made = try await projects.create(name: name, agent: agent, folder: folder, tint: tint, notes: notes, goal: goal)
                created(made.id)
            }
        }
    }
}
