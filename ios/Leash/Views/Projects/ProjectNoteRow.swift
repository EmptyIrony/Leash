import SwiftUI

/// A message a project sent into a conversation (a task's brief, task news for the coordinator, …): not the user's words
/// from here, so it reads as a quiet card on the answer's rail, with who speaks on top and long words folded.
struct ProjectNoteRow: View {
    let item: MessageItem
    let note: ProjectNote
    @State private var expanded = false
    @Environment(\.projectRouter) private var router

    private var text: String { item.text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var folds: Bool { text.count > 280 || text.split(separator: "\n", omittingEmptySubsequences: false).count > 5 }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous) }

    #if os(macOS)
    private static let header = Font.system(size: 12, weight: .semibold)
    private static let words = Font.system(size: 13)
    #else
    private static let header = Font.footnote.weight(.semibold)
    private static let words = Font.subheadline
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(note.kind.title, systemImage: note.kind.symbol)
                .font(Self.header)
                .foregroundStyle(Theme.accent)
            if let events = note.events, !events.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(events.enumerated()), id: \.offset) { _, e in event(e) }
                }
            }
            if !text.isEmpty, note.events?.isEmpty ?? true || expanded { words }
            if folds || (note.events?.isEmpty == false && !text.isEmpty) { more }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.accent.opacity(0.07), in: shape)
        .overlay(shape.strokeBorder(Theme.accent.opacity(0.18), lineWidth: 1))
        .contextMenu {
            if !text.isEmpty { Button { Platform.copy(text) } label: { Label("Copy", systemImage: "doc.on.doc") } }
        }
        .accessibilityElement(children: .contain)
    }

    private var words: some View {
        Text(text)
            .font(Self.words)
            .lineSpacing(2)
            .foregroundStyle(Theme.textPrimary)
            .lineLimit(folds && !expanded ? 4 : nil)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var more: some View {
        Button { withAnimation(Motion.disclose) { expanded.toggle() } } label: {
            HStack(spacing: 4) {
                Text(expanded ? "Show less" : "Show more")
                Image(systemName: "chevron.down").imageScale(.small).rotationEffect(.degrees(expanded ? 180 : 0))
            }
            .font(Self.header)
            .foregroundStyle(Theme.textSecondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable(scale: 1))
    }

    /// A task that is still on the board opens from its news.
    @ViewBuilder private func event(_ e: ProjectEvent) -> some View {
        if let project = ProjectsModel.shared.projects.first(where: { p in p.tasks.contains { $0.id == e.taskId } }) {
            Button { router.openTask(project.id, e.taskId) } label: { eventLine(e).contentShape(Rectangle()) }
                .buttonStyle(.pressable(scale: 1))
        } else {
            eventLine(e)
        }
    }

    private func eventLine(_ e: ProjectEvent) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: ProjectStatusStyle(e.status, reason: e.reason).symbol).foregroundStyle(ProjectStatusStyle(e.status, reason: e.reason).color).imageScale(.small)
            Text(e.title).font(Self.words).foregroundStyle(Theme.textPrimary).lineLimit(2)
            Spacer(minLength: 8)
            Text(ProjectStatusStyle(e.status, reason: e.reason).label).font(Self.header).foregroundStyle(Theme.textSecondary).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}
