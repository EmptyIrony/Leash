import SwiftUI

// Schedules: a thread one agent starts on its own at a time of day, every day or on some weekdays ("every day at 8:30,
// Codex audits yesterday's commits"). The bridge keeps and runs them (team.mjs) on its own computer's clock, so they
// run whether or not this app is open. On the board they sit at the bottom of their agent's lane, under Scheduled;
// clicking one edits it, and its menu has Run Now, Pause / Resume and Delete (the edit sheet has them too).

/// A schedule as the board shows it.
struct TeamSchedule: Identifiable, Hashable {
    let id: String
    var agent: String
    var title: String
    var text: String
    var folder: String
    var hour: Int
    var minute: Int
    /// nil: every day; otherwise weekday numbers, 0 = Sunday (the bridge's numbering, not Calendar's).
    var days: [Int]?
    var enabled = true
    /// When it runs next (nil: paused).
    var next: Date?
    var lastRun: Date?
    var lastThread: String?
    /// Why its last run could not start (it tries again a few minutes later).
    var error: String?
    /// Its thread is being started right now.
    var starting = false

    /// "8:30 AM"
    var timeText: String {
        let d = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date()
        return d.formatted(date: .omitted, time: .shortened)
    }

    var repeatRule: TeamRepeat { TeamRepeat(days) }

    /// "Every day 8:30 AM"
    var whenText: String { repeatRule.text + " " + timeText }

    /// When a schedule with these settings made now runs first (the sample's stand-in for the bridge's reckoning).
    static func firstRun(hour: Int, minute: Int, days: [Int]?, after now: Date = Date()) -> Date? {
        let cal = Calendar.current
        for i in 0...7 {
            guard let day = cal.date(byAdding: .day, value: i, to: now),
                  let slot = cal.date(bySettingHour: hour, minute: minute, second: 0, of: day), slot > now else { continue }
            if let days, !days.contains(cal.component(.weekday, from: slot) - 1) { continue }
            return slot
        }
        return nil
    }
}

/// How often a schedule runs.
enum TeamRepeat: Hashable {
    case everyDay, weekdays, weekends
    /// Other weekdays (set on the bridge directly): kept as they are.
    case custom([Int])

    init(_ days: [Int]?) {
        switch days {
        case nil: self = .everyDay
        case [1, 2, 3, 4, 5]?: self = .weekdays
        case [0, 6]?: self = .weekends
        case let d?: self = .custom(d)
        }
    }

    var days: [Int]? {
        switch self {
        case .everyDay: nil
        case .weekdays: [1, 2, 3, 4, 5]
        case .weekends: [0, 6]
        case .custom(let d): d
        }
    }

    var text: String {
        switch self {
        case .everyDay: return String(localized: "Every day")
        case .weekdays: return String(localized: "Weekdays")
        case .weekends: return String(localized: "Weekends")
        case .custom(let d):
            let names = Calendar.current.shortWeekdaySymbols
            return d.compactMap { names.indices.contains($0) ? names[$0] : nil }.formatted(.list(type: .and, width: .narrow))
        }
    }
}

/// What the schedule sheet opens for.
enum TeamScheduleEditor: Identifiable, Hashable {
    /// A new schedule, for that agent if one is named.
    case new(agent: String?)
    case edit(TeamSchedule)

    var id: String {
        switch self {
        case .new(let a): "new " + (a ?? "")
        case .edit(let s): s.id
        }
    }
}

/// Dedicated Schedules tab: shows every agent's scheduled threads in one overview, with Run Now, Pause/Resume, Edit and Delete.
struct TeamSchedulesTabView: View {
    let board: TeamBoard
    var edit: (TeamScheduleEditor) -> Void
    var openThread: (String) -> Void
    var act: (@escaping () async throws -> Void) -> Void

    @State private var deleting: TeamSchedule?
    private var team: TeamModel { .shared }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if board.schedules.isEmpty {
                    ContentUnavailableView {
                        Label("No Schedules Yet", systemImage: "clock.badge.plus")
                    } description: {
                        Text("Schedules start a new thread on the bridge computer’s clock—like a daily code audit or morning status check.")
                    } actions: {
                        Button("New Schedule…") { edit(.new(agent: board.members.first?.id)) }
                            .buttonStyle(.glassProminent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 64)
                } else {
                    ForEach(board.members) { m in
                        let items = board.schedules(of: m.id)
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                AgentIcon(agent: m.id, size: 18)
                                Text(verbatim: m.name).font(.headline)
                                if !items.isEmpty {
                                    Text("\(items.count)")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Theme.textSecondary)
                                        .padding(.horizontal, 6).padding(.vertical, 1)
                                        .background(Theme.bgSunken, in: .capsule)
                                }
                                Spacer()
                                Button { edit(.new(agent: m.id)) } label: {
                                    Label("Add", systemImage: "plus")
                                        .font(.caption.weight(.medium))
                                }
                                .buttonStyle(.glass)
                                .controlSize(.small)
                            }
                            if items.isEmpty {
                                Text("No scheduled runs for \(m.name)")
                                    .font(.callout)
                                    .foregroundStyle(Theme.textTertiary)
                                    .padding(.vertical, 6)
                                    .padding(.horizontal, 4)
                            } else {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 10, alignment: .top)], alignment: .leading, spacing: 10) {
                                    ForEach(items) { s in scheduleCard(s) }
                                }
                            }
                        }
                        .padding(14)
                        .background(Theme.bgSunken.opacity(0.55), in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                                .strokeBorder(Theme.hairline)
                        }
                    }
                }
            }
            .padding(20)
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .confirmationDialog(Text("Delete “\(deleting?.title ?? "")”?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { s in
            Button("Delete Schedule", role: .destructive) { act { try await team.removeSchedule(s.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Threads it started stay on the board.")
        }
    }

    private func scheduleCard(_ s: TeamSchedule) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: s.error != nil ? "exclamationmark.triangle.fill" : s.enabled ? "clock.fill" : "pause.circle.fill")
                    .foregroundStyle(s.error != nil ? Theme.danger : s.enabled ? Theme.accent : Theme.textTertiary)
                Text(verbatim: s.title).font(.callout.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 4)
                if s.starting {
                    ProgressView().controlSize(.small)
                } else {
                    Text(verbatim: s.whenText)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(s.enabled ? Theme.textSecondary : Theme.textTertiary)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Theme.bgSunken, in: .capsule)
                }
            }
            if !s.text.isEmpty {
                Text(verbatim: s.text)
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
            }
            if let error = s.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.danger)
                    .lineLimit(2)
            }
            HStack(spacing: 8) {
                if let next = s.next, s.enabled {
                    Label {
                        Text("Next \(next, format: .relative(presentation: .named))")
                    } icon: {
                        Image(systemName: "calendar.badge.clock")
                    }
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
                } else if !s.enabled {
                    Text("Paused").font(.caption).foregroundStyle(Theme.textTertiary)
                }
                if let last = s.lastRun {
                    Text("· Last \(last.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if let tid = s.lastThread, board.thread(tid) != nil {
                    Button("Last Thread") { openThread(tid) }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                }
                Button("Run Now") { act { try await team.runSchedule(s.id) } }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .disabled(s.starting)
                Button(s.enabled ? "Pause" : "Resume") { act { try await team.setSchedule(s.id, enabled: !s.enabled) } }
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
        }
        .padding(12)
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                .strokeBorder(s.error != nil ? Theme.danger.opacity(0.45) : Theme.hairline)
        }
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .onTapGesture { edit(.edit(s)) }
        .contextMenu {
            Button("Run Now", systemImage: "play") { act { try await team.runSchedule(s.id) } }.disabled(s.starting)
            Button(s.enabled ? "Pause" : "Resume", systemImage: s.enabled ? "pause" : "play.circle") {
                act { try await team.setSchedule(s.id, enabled: !s.enabled) }
            }
            Button("Edit…", systemImage: "pencil") { edit(.edit(s)) }
            Divider()
            Button("Delete…", systemImage: "trash", role: .destructive) { deleting = s }
        }
    }
}

/// The Scheduled part at the bottom of an agent's lane.
struct TeamLaneSchedules: View {
    let agent: String
    let schedules: [TeamSchedule]
    var edit: (TeamScheduleEditor) -> Void
    /// Runs an action on the bridge; a refusal is said by the board.
    var act: (@escaping () async throws -> Void) -> Void

    @State private var hovered: String?
    @State private var deleting: TeamSchedule?
    private var team: TeamModel { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text("Scheduled")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.textSecondary)
                Spacer(minLength: 4)
                Button { edit(.new(agent: agent)) } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help(Text("New Schedule…"))
                    .accessibilityLabel(Text("New Schedule…"))
            }
            .padding(.horizontal, 6)
            ForEach(schedules) { s in row(s).transition(Motion.reveal) }
        }
        .padding(.top, 6)
        .confirmationDialog(Text("Delete “\(deleting?.title ?? "")”?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { s in
            Button("Delete Schedule", role: .destructive) { act { try await team.removeSchedule(s.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Threads it started stay on the board.")
        }
    }

    private func row(_ s: TeamSchedule) -> some View {
        HStack(spacing: 8) {
            Image(systemName: s.error != nil ? "exclamationmark.triangle.fill" : s.enabled ? "clock" : "pause.circle")
                .foregroundStyle(s.error != nil ? Theme.danger : Theme.textSecondary)
                .frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: s.title).font(.callout).lineLimit(1)
                Group {
                    if let error = s.error {
                        Text(verbatim: error).foregroundStyle(Theme.danger)
                    } else if !s.enabled {
                        Text("Paused · \(s.whenText)")
                    } else {
                        Text(verbatim: s.whenText)
                    }
                }
                .font(.caption)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(2)
            }
            Spacer(minLength: 4)
            if s.starting { ProgressView().controlSize(.small) }
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(hovered == s.id ? Theme.bgSunken : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .onTapGesture { edit(.edit(s)) }
        .onHover { inside in withAnimation(Motion.quick) { hovered = inside ? s.id : (hovered == s.id ? nil : hovered) } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .contextMenu {
            Button("Run Now", systemImage: "play") { act { try await team.runSchedule(s.id) } }
                .disabled(s.starting)
            if s.enabled {
                Button("Pause", systemImage: "pause") { act { try await team.setSchedule(s.id, enabled: false) } }
            } else {
                Button("Resume", systemImage: "play.circle") { act { try await team.setSchedule(s.id, enabled: true) } }
            }
            Button("Edit…", systemImage: "pencil") { edit(.edit(s)) }
            Divider()
            Button("Delete…", systemImage: "trash", role: .destructive) { deleting = s }
        }
    }
}

/// Makes or changes a schedule.
struct TeamScheduleSheet: View {
    let editor: TeamScheduleEditor
    let members: [TeamMember]
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model

    @State private var agent = ""
    @State private var folder = ""
    @State private var time = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var rule = TeamRepeat.everyDay
    @State private var title = ""
    @State private var text = ""
    @State private var enabled = true
    @State private var busy = false
    @State private var error: String?
    @State private var confirmDelete = false
    @State private var loaded = false

    private var existing: TeamSchedule? {
        switch editor {
        case .edit(let s): s
        case .new: nil
        }
    }
    /// The schedule as it is on the board now (its last run and error change while the sheet is open).
    private var live: TeamSchedule? { existing.flatMap { e in TeamModel.shared.board.schedules.first { $0.id == e.id } } }

    private var ready: Bool { !agent.isEmpty && !busy && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Agent", selection: $agent) {
                        ForEach(members) { m in
                            Label { Text(verbatim: m.name) } icon: { AgentIcon(agent: m.id, size: 14) }.tag(m.id)
                        }
                    }
                    TextField("Folder", text: $folder)
                    DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                    Picker("Repeat", selection: $rule) {
                        Text("Every day").tag(TeamRepeat.everyDay)
                        Text("Weekdays").tag(TeamRepeat.weekdays)
                        Text("Weekends").tag(TeamRepeat.weekends)
                        if case .custom = rule { Text(verbatim: rule.text).tag(rule) }
                    }
                    TextField("Title", text: $title, prompt: Text(verbatim: firstLine.isEmpty ? String(localized: "Its message’s first line") : firstLine))
                    if existing != nil { Toggle("Enabled", isOn: $enabled) }
                } footer: {
                    Text("Runs on the bridge computer’s clock, whether or not Leash is open. If that computer is asleep then, it runs when it wakes, the same day.")
                        .foregroundStyle(Theme.textSecondary)
                }
                // its own section, full width and leading: a grouped form right-aligns a field beside its label
                Section("Message") {
                    TextField("Message", text: $text, prompt: Text("What should it do each time?"), axis: .vertical)
                        .labelsHidden()
                        .multilineTextAlignment(.leading)
                        .lineLimit(4...10)
                }
                if let s = live {
                    Section {
                        LabeledContent("Next Run") {
                            if let next = s.next { Text(next.formatted(date: .abbreviated, time: .shortened)) } else { Text("Paused") }
                        }
                        LabeledContent("Last Run") {
                            if let last = s.lastRun { Text(last.formatted(date: .abbreviated, time: .shortened)) } else { Text("Never") }
                        }
                        if let e = s.error {
                            Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
                        }
                        HStack {
                            Button("Run Now") { run(s.id) }
                                .disabled(busy || s.starting)
                            Spacer()
                            Button("Delete Schedule…", role: .destructive) { confirmDelete = true }
                        }
                    }
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.danger)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(existing == nil ? Text("New Schedule") : Text("Edit Schedule"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(existing == nil ? LocalizedStringKey("Schedule") : LocalizedStringKey("Save")) { save() }
                        .disabled(!ready)
                }
            }
            .confirmationDialog(Text("Delete “\(existing?.title ?? "")”?"), isPresented: $confirmDelete) {
                Button("Delete Schedule", role: .destructive) { remove() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Threads it started stay on the board.")
            }
        }
        .frame(minWidth: 460, minHeight: 420)
        .onAppear(perform: load)
        .onChange(of: agent) { old, a in if loaded, !old.isEmpty, existing == nil { folder = defaultFolder(a) } }
    }

    private var firstLine: String {
        String(text.split(whereSeparator: \.isNewline).first.map { String($0.prefix(60)) } ?? "").trimmingCharacters(in: .whitespaces)
    }

    private func load() {
        guard !loaded else { return }
        switch editor {
        case .new(let a):
            agent = a ?? members.first?.id ?? ""
            folder = defaultFolder(agent)
        case .edit(let s):
            agent = s.agent
            folder = s.folder
            time = Calendar.current.date(bySettingHour: s.hour, minute: s.minute, second: 0, of: Date()) ?? time
            rule = s.repeatRule
            // a title the bridge made from the message's first line shows as the prompt, not as text
            title = s.title == String(s.text.split(whereSeparator: \.isNewline).first.map { String($0.prefix(60)) } ?? "") ? "" : s.title
            text = s.text
            enabled = s.enabled
        }
        loaded = true
    }

    /// The agent's most recent folder, or its home (as New Thread picks it).
    private func defaultFolder(_ a: String) -> String {
        model.sessions.first { $0.agent == a && !$0.cwd.isEmpty }?.cwd ?? members.first { $0.id == a }?.home ?? ""
    }

    private func save() {
        let c = Calendar.current.dateComponents([.hour, .minute], from: time)
        let draft = TeamSchedule(id: existing?.id ?? "", agent: agent, title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                 text: text.trimmingCharacters(in: .whitespacesAndNewlines), folder: folder.trimmingCharacters(in: .whitespacesAndNewlines),
                                 hour: c.hour ?? 9, minute: c.minute ?? 0, days: rule.days, enabled: enabled)
        perform { try await TeamModel.shared.saveSchedule(draft) }
    }

    private func run(_ id: String) { perform(close: false) { try await TeamModel.shared.runSchedule(id) } }
    private func remove() { if let id = existing?.id { perform { try await TeamModel.shared.removeSchedule(id) } } }

    private func perform(close: Bool = true, _ work: @escaping () async throws -> Void) {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                try await work()
                if close { dismiss() }
            } catch { self.error = error.localizedDescription }
        }
    }
}
