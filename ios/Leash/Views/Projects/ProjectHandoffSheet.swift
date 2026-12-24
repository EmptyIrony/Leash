import SwiftUI

/// Gives a task to another agent: who, and what it should do. The one that has it writes a note first. An agent on
/// another computer whose folder the bridge does not know is asked about once.
struct ProjectHandoffSheet: View {
    let project: Project
    let task: ProjectTask
    var done: () -> Void = {}

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var target = ""
    @State private var question = ""
    @State private var folder = ""
    @State private var needsFolder = false
    @State private var browsing = false
    @State private var busy = false
    @State private var error: String?
    private var projects: ProjectsModel { .shared }

    /// Ready ones besides the one that has it.
    private var agents: [String] {
        let all = projects.isSample ? ["claude", "codex", "agy"] : model.agents.filter(\.isReady).map(\.id)
        return all.filter { $0 != task.agent }
    }

    private var targetName: String { projects.agentLabel(target) }
    private var canGo: Bool { !busy && agents.contains(target) && !(needsFolder && folder.trimmed.isEmpty) }

    var body: some View {
        layout
            .animation(Motion.layout, value: needsFolder)
            .animation(Motion.layout, value: error)
            .onAppear { if target.isEmpty { choose(agents.first ?? "") } }
            .onChange(of: agents) { _, now in if !now.contains(target) { choose(now.first ?? "") } }
    }

    // MARK: iPhone: a form; Mac: a small dialog

    #if os(iOS)
    private var layout: some View {
        NavigationStack {
            Form {
                Section {
                    if agents.isEmpty { noAgents } else { ForEach(agents, id: \.self) { agentRow($0) } }
                } header: {
                    Text("Hand To")
                }
                Section {
                    TextField("What should it do? (optional)", text: $question, prompt: Text("What should it do? (optional)"), axis: .vertical)
                        .lineLimit(2...6)
                } footer: {
                    noteFirst
                }
                if needsFolder {
                    Section {
                        IOSTeamFolderField(agent: target, folder: $folder, prompt: Text("Folder on \(targetName)’s computer")) { browsing = true }
                    } header: {
                        Text("Folder on \(targetName)’s computer")
                    } footer: {
                        elsewhere
                    }
                    .transition(Motion.reveal)
                }
                if let error { Section { errorRow(error) } }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Hand Over")
            .navigationSubtitle(Text(verbatim: task.title))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ActivitySpinner() } else { Button("Hand Over", action: go).disabled(!canGo) }
                }
            }
            .navigationDestination(isPresented: $browsing) {
                iosTeamFolderPicker(agent: target) { folder = $0; browsing = false }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
    #else
    private var layout: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Hand Over").font(.headline)
                Text(verbatim: task.title).font(ProjectTaskFont.detail).foregroundStyle(Theme.textSecondary).lineLimit(2)
            }
            if agents.isEmpty {
                noAgents
            } else {
                VStack(spacing: 2) { ForEach(agents, id: \.self) { agentRow($0) } }
            }
            TextField("What should it do? (optional)", text: $question, axis: .vertical)
                .lineLimit(2...5)
                .textFieldStyle(.roundedBorder)
            if needsFolder {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Folder on \(targetName)’s computer", text: $folder)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(go)
                    elsewhere
                        .font(ProjectTaskFont.detail)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .transition(Motion.reveal)
            }
            noteFirst
                .font(ProjectTaskFont.detail)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error { errorRow(error) }
            HStack(spacing: 8) {
                if busy { ActivitySpinner(size: 14) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Hand Over", action: go)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .disabled(!canGo)
            }
        }
        .padding(16)
        .frame(width: 360)
    }
    #endif

    // MARK: pieces

    private func agentRow(_ id: String) -> some View {
        let chosen = id == target
        return Button { Haptics.selection(); choose(id) } label: {
            HStack(spacing: 10) {
                AgentIcon(agent: id, size: 18)
                Text(verbatim: projects.agentLabel(id)).font(ProjectTaskFont.text).foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 4)
                if chosen { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Theme.accent) }
            }
            #if os(macOS)
            .padding(.horizontal, 8)
            .frame(minHeight: 32)
            .macHover(cornerRadius: 6, active: chosen)
            #endif
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private var noAgents: some View {
        Text("No other ready agent available right now.").font(ProjectTaskFont.text).foregroundStyle(Theme.textSecondary)
    }

    private var noteFirst: Text {
        Text("\(projects.agentLabel(task.agent)) writes a handoff note first. Its conversation pauses; nothing is lost.")
    }

    private var elsewhere: Text {
        Text("\(targetName) works on another computer. Name the folder there that has this project; Leash remembers it.")
    }

    private func errorRow(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(ProjectTaskFont.detail)
            .foregroundStyle(Theme.danger)
            .fixedSize(horizontal: false, vertical: true)
            .transition(Motion.reveal)
    }

    // MARK: doing it

    private func choose(_ id: String) {
        guard id != target else { return }
        target = id
        folder = ""
        needsFolder = false
        error = nil
    }

    private func go() {
        guard canGo else { return }
        busy = true
        error = nil
        let to = target, named = needsFolder ? folder : nil
        Task {
            defer { busy = false }
            do {
                try await projects.handOff(task.id, in: project.id, to: to, question: question, folder: named)
                Haptics.success()
                dismiss()
                done()
            } catch let e as BridgeError where e.problem?.kind == .needsFolder {
                needsFolder = true
                Haptics.warning()
            } catch {
                self.error = error.localizedDescription
                Haptics.error()
            }
        }
    }
}
