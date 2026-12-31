#if os(iOS)
import SwiftUI

// The iPhone's Schedules segment: every agent's scheduled threads ("every day at 8:30, Codex audits yesterday's
// commits"), grouped by agent. A row's switch pauses or resumes it; swipe for Run Now and Delete; tap to edit.
// The bridge keeps and runs them on its own computer's clock (team.mjs).

struct IOSTeamSchedulesList: View {
    let board: TeamBoard
    @Binding var segment: IOSTeamSegment
    @Binding var search: String
    var edit: (TeamScheduleEditor) -> Void
    var openThread: (String) -> Void

    @State private var deleting: TeamSchedule?
    @State private var errors: [String: String] = [:]
    private var team: TeamModel { .shared }

    private func matches(_ s: TeamSchedule) -> Bool {
        search.isEmpty || s.title.localizedCaseInsensitiveContains(search) || s.text.localizedCaseInsensitiveContains(search)
            || board.name(s.agent).localizedCaseInsensitiveContains(search)
    }

    var body: some View {
        let shown = board.schedules.filter(matches)
        List {
            IOSTeamSegmentPicker(segment: $segment)
                .iosTeamSegmentRow(horizontal: 0)
            if board.schedules.isEmpty {
                ContentUnavailableView {
                    Label("No Schedules Yet", systemImage: "clock.badge.plus")
                } description: {
                    Text("A schedule starts a thread with an agent at a time of day, such as a review every morning.")
                } actions: {
                    Button("New Schedule") { edit(.new(agent: nil)) }
                        .buttonStyle(.glassProminent)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                ForEach(board.members) { m in
                    let mine = shown.filter { $0.agent == m.id }.sorted { ($0.hour, $0.minute, $0.title) < ($1.hour, $1.minute, $1.title) }
                    if !mine.isEmpty || search.isEmpty {
                        Section {
                            if mine.isEmpty {
                                Text("No scheduled runs")
                                    .font(.subheadline)
                                    .foregroundStyle(Theme.textTertiary)
                                    .listRowBackground(Theme.bgRaised)
                            }
                            ForEach(mine) { s in
                                row(s)
                                    .listRowBackground(Theme.bgRaised)
                            }
                        } header: {
                            header(m)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .iosTeamListChrome(search: $search)
        .overlay {
            if !search.isEmpty && shown.isEmpty && !board.schedules.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .confirmationDialog(Text("Delete “\(deleting?.title ?? "")”?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { s in
            Button("Delete Schedule", role: .destructive) { act(s.id) { try await team.removeSchedule(s.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Threads it started stay on the board.")
        }
    }

    private func header(_ m: TeamMember) -> some View {
        HStack(spacing: 6) {
            AgentIcon(agent: m.id, size: 14)
            Text(verbatim: m.name)
            Spacer()
            Button { edit(.new(agent: m.id)) } label: {
                Label("Add", systemImage: "plus").labelStyle(.iconOnly)
                    .frame(minWidth: 44, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .foregroundStyle(Theme.accent)
            .accessibilityLabel(Text("New Schedule for \(m.name)"))
        }
        .sectionLabelStyle()
    }

    private func row(_ s: TeamSchedule) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: s.error != nil ? "exclamationmark.triangle.fill" : (s.enabled ? "clock.fill" : "pause.circle.fill"))
                .font(.body)
                .foregroundStyle(s.error != nil ? Theme.danger : (s.enabled ? Theme.accent : Theme.textTertiary))
                .frame(width: 24)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: s.title.isEmpty ? s.text : s.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(2)
                Text(verbatim: s.whenText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(Theme.bgSunken, in: .capsule)
                if !s.title.isEmpty && !s.text.isEmpty {
                    Text(verbatim: s.text)
                        .font(.subheadline)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                meta(s)
                if let e = errors[s.id] ?? s.error {
                    Label(e, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(Theme.danger)
                        .lineLimit(3)
                        .transition(Motion.reveal)
                }
            }
            Spacer(minLength: 4)
            if s.starting {
                ActivitySpinner()
                    .frame(minWidth: 44, minHeight: 32)
            } else {
                Toggle(isOn: Binding(get: { s.enabled }, set: { on in act(s.id) { try await team.setSchedule(s.id, enabled: on) } })) {
                    Text(verbatim: s.title)
                }
                .labelsHidden()
                .tint(Theme.accent)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { edit(.edit(s)) }
        .accessibilityAction(named: Text("Edit")) { edit(.edit(s)) }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button { act(s.id) { try await team.runSchedule(s.id); Haptics.success() } } label: { Label("Run Now", systemImage: "play.fill") }
                .tint(Theme.accent)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { deleting = s } label: { Label("Delete", systemImage: "trash") }
        }
        .contextMenu {
            Button { act(s.id) { try await team.runSchedule(s.id) } } label: { Label("Run Now", systemImage: "play.fill") }
            if let tid = s.lastThread, board.thread(tid) != nil {
                Button { openThread(tid) } label: { Label("Open Last Thread", systemImage: "text.bubble") }
            }
            Button { act(s.id) { try await team.setSchedule(s.id, enabled: !s.enabled) } } label: {
                if s.enabled { Label("Pause", systemImage: "pause.circle") } else { Label("Resume", systemImage: "play.circle") }
            }
            Button { edit(.edit(s)) } label: { Label("Edit", systemImage: "pencil") }
            Divider()
            Button(role: .destructive) { deleting = s } label: { Label("Delete", systemImage: "trash") }
        }
        .animation(Motion.layout, value: errors[s.id])
    }

    @ViewBuilder private func meta(_ s: TeamSchedule) -> some View {
        let parts: [String] = [
            s.next.map { String(localized: "Next \($0.formatted(.relative(presentation: .named)))") },
            s.lastRun.map { String(localized: "Last \($0.formatted(.relative(presentation: .named)))") },
        ].compactMap { $0 }
        if !parts.isEmpty {
            Text(verbatim: parts.joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
        } else if !s.enabled {
            Text("Paused").font(.caption).foregroundStyle(Theme.textTertiary)
        }
    }

    private func act(_ id: String, _ work: @escaping () async throws -> Void) {
        errors[id] = nil
        Task {
            do { try await work() } catch { errors[id] = error.localizedDescription; Haptics.error() }
        }
    }
}

/// Makes a schedule or changes one: agent, time, how often, folder, title and what to do each time.
struct IOSTeamScheduleSheet: View {
    let editor: TeamScheduleEditor
    let members: [TeamMember]

    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @State private var agent = ""
    @State private var time = Date()
    @State private var rule: TeamRepeat = .everyDay
    @State private var folder = ""
    @State private var title = ""
    @State private var text = ""
    @State private var enabled = true
    @State private var busy = false
    @State private var error: String?
    @State private var browsing = false
    @State private var confirmDelete = false
    @State private var loaded = false
    private var team: TeamModel { .shared }

    private var existing: TeamSchedule? {
        if case .edit(let s) = editor { return team.board.schedules.first { $0.id == s.id } ?? s }
        return nil
    }

    private var ready: Bool {
        !agent.isEmpty && !busy && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var rules: [TeamRepeat] {
        var r: [TeamRepeat] = [.everyDay, .weekdays, .weekends]
        if case .custom = rule { r.append(rule) }
        return r
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Agent", selection: $agent) {
                        ForEach(members) { m in Text(verbatim: m.name).tag(m.id) }
                    }
                    DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                    Picker("Repeat", selection: $rule) {
                        ForEach(rules, id: \.self) { r in Text(verbatim: r.text).tag(r) }
                    }
                    if existing != nil {
                        Toggle("Enabled", isOn: $enabled).tint(Theme.accent)
                    }
                }
                Section {
                    TextField("Message", text: $text, prompt: Text("What should it do each time?"), axis: .vertical)
                        .lineLimit(4...8)
                } header: { Text("Message") }
                Section {
                    IOSTeamFolderField(agent: agent, folder: $folder) { browsing = true }
                } header: { Text("Folder") }
                Section {
                    TextField("Title", text: $title, prompt: titlePrompt)
                } header: { Text("Title") }

                if let s = existing {
                    Section {
                        if let next = s.next { LabeledContent("Next Run") { Text(next, format: .dateTime.weekday().hour().minute()) } }
                        if let last = s.lastRun { LabeledContent("Last Run") { Text(last, format: .dateTime.weekday().hour().minute()) } }
                        if let e = s.error {
                            Label(e, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Theme.danger)
                        }
                        Button { run(s.id) } label: { Label("Run Now", systemImage: "play.fill") }
                            .disabled(busy || s.starting)
                        Button(role: .destructive) { confirmDelete = true } label: { Label("Delete Schedule…", systemImage: "trash") }
                    }
                }
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
                            .transition(Motion.reveal)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(existing == nil ? Text("New Schedule") : Text("Edit Schedule"))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ActivitySpinner() } else { Button("Save", action: save).disabled(!ready) }
                }
            }
            .navigationDestination(isPresented: $browsing) {
                FolderBrowser(path: nil, agent: agent, pick: { folder = $0; browsing = false }, actionTitle: "Use This Folder", actionIcon: "checkmark.circle.fill")
            }
            .confirmationDialog(Text("Delete “\(existing?.title ?? "")”?"), isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Schedule", role: .destructive) { remove() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Threads it started stay on the board.")
            }
            .animation(Motion.layout, value: error)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onAppear(perform: load)
        .onChange(of: agent) { old, a in
            if loaded, !old.isEmpty, existing == nil { folder = defaultFolder(a) }
        }
    }

    private func defaultFolder(_ a: String) -> String {
        model.recentFolders(agent: a).first ?? members.first { $0.id == a }?.home ?? ""
    }

    private var titlePrompt: Text {
        let first = text.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline).first.map { String($0.prefix(60)) }
        if let first, !first.isEmpty { return Text(verbatim: first) }
        return Text("Optional")
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        switch editor {
        case .new(let a):
            agent = a ?? members.first?.id ?? ""
            folder = defaultFolder(agent)
            time = Calendar.current.date(bySettingHour: 8, minute: 30, second: 0, of: Date()) ?? Date()
        case .edit(let s):
            agent = s.agent
            folder = s.folder
            // a title the bridge made from the message's first line shows as the prompt, not as text
            let autoTitle = String(s.text.split(whereSeparator: \.isNewline).first.map { String($0.prefix(60)) } ?? "")
            title = s.title == autoTitle ? "" : s.title
            text = s.text
            enabled = s.enabled
            rule = s.repeatRule
            time = Calendar.current.date(bySettingHour: s.hour, minute: s.minute, second: 0, of: Date()) ?? Date()
        }
    }

    private func save() {
        guard ready else { return }
        let c = Calendar.current.dateComponents([.hour, .minute], from: time)
        let draft = TeamSchedule(id: existing?.id ?? "", agent: agent, title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                 text: text.trimmingCharacters(in: .whitespacesAndNewlines), folder: folder.trimmingCharacters(in: .whitespacesAndNewlines),
                                 hour: c.hour ?? 0, minute: c.minute ?? 0, days: rule.days, enabled: enabled)
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                try await team.saveSchedule(draft)
                Haptics.success()
                dismiss()
            } catch {
                self.error = error.localizedDescription
                Haptics.error()
            }
        }
    }

    private func run(_ id: String) {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await team.runSchedule(id); Haptics.success() } catch { self.error = error.localizedDescription; Haptics.error() }
        }
    }

    private func remove() {
        guard let s = existing else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                try await team.removeSchedule(s.id)
                dismiss()
            } catch {
                self.error = error.localizedDescription
                Haptics.error()
            }
        }
    }
}
#endif
