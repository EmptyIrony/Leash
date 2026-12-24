#if os(iOS)
import SwiftUI

// What the Projects tab's pages share: full-width card rows, group headers, the offline banner, the Undo pill, and what
// stands in for a project or task that is not there.

extension View {
    /// A card as a row of a plain list: no separator, the space background through it, and borderless button style so the
    /// List never hoists inner buttons to a cell-wide tap action.
    func projectCardRow() -> some View {
        listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .buttonStyle(.borderless)
    }

    /// The plain list those rows sit in.
    func projectCardList() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background { SpaceBackground() }
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
    }
}

/// Cards as list rows: one to a row, or side by side where the screen is wide (landscape).
struct IOSProjectCardRows<Item: Identifiable, Card: View>: View {
    let items: [Item]
    let columns: Int
    @ViewBuilder let card: (Item) -> Card

    private struct Line: Identifiable {
        let id: Item.ID
        let items: [Item]
    }

    private var lines: [Line] {
        stride(from: 0, to: items.count, by: max(1, columns)).map { start in
            Line(id: items[start].id, items: Array(items[start..<min(start + columns, items.count)]))
        }
    }

    var body: some View {
        if columns < 2 {
            ForEach(items) { item in card(item).projectCardRow() }
        } else {
            ForEach(lines) { line in
                HStack(alignment: .top, spacing: 12) {
                    ForEach(line.items) { item in
                        card(item).frame(maxWidth: .infinity)
                    }
                    ForEach(line.items.count..<max(columns, line.items.count), id: \.self) { _ in
                        Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                    }
                }
                .projectCardRow()
            }
        }
    }
}

/// A group's title over its cards. With `collapsed` it folds them.
struct IOSProjectGroupHeader: View {
    let title: String
    let count: Int
    var symbol: String? = nil
    var color: Color = Theme.textSecondary
    /// What waits on the user: the count stands on the colour.
    var prominent = false
    var collapsed: Binding<Bool>? = nil

    var body: some View {
        if let collapsed {
            Button {
                Haptics.selection()
                withAnimation(Motion.disclose) { collapsed.wrappedValue.toggle() }
            } label: {
                line(chevron: collapsed.wrappedValue)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressable(scale: 1))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(collapsed.wrappedValue ? Text("Collapsed") : Text("Expanded"))
        } else {
            line(chevron: nil)
                .padding(.top, 6)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private func line(chevron folded: Bool?) -> some View {
        HStack(spacing: 8) {
            if let symbol { Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true) }
            Text(verbatim: title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(prominent ? Theme.textPrimary : Theme.textSecondary)
            Text(count, format: .number)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(prominent ? Color.white : Theme.textTertiary)
                .contentTransition(.numericText())
                .padding(.horizontal, 7).padding(.vertical, 1)
                .background(prominent ? Theme.attention : Theme.bgSunken, in: .capsule)
            Spacer(minLength: 0)
            if let folded {
                Image(systemName: "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .rotationEffect(.degrees(folded ? -90 : 0))
            }
        }
    }
}

/// A call from a page's own menu that failed (a card shows its own).
struct IOSProjectErrorLine: View {
    let card: String

    var body: some View {
        if let message = ProjectsModel.shared.cardErrors[card] {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
                Spacer(minLength: 4)
                Button {
                    withAnimation(Motion.disclose) { ProjectsModel.shared.cardErrors[card] = nil }
                } label: {
                    Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary)
                        .projectHitArea()
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("Dismiss")
            }
            .projectCard(padding: 12)
            .transition(Motion.reveal)
        }
    }
}

/// The connection is down and the last board is still on screen.
struct IOSProjectsOfflineBanner: View {
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            Label("Not connected. Showing the last state.", systemImage: "wifi.slash")
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            ConnectionPill()
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .transition(Motion.banner)
    }
}

/// "Archived “…” · Undo", over Home (a task's own is ProjectTaskHost's).
struct IOSProjectUndoPill: View {
    let nav: IOSProjectsNavigator

    var body: some View {
        if let u = nav.undo {
            HStack(spacing: 12) {
                Image(systemName: "archivebox.fill").foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
                Text("Archived “\(u.name)”")
                    .font(.subheadline)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button { takeBack(u) } label: {
                    Text("Undo").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
            }
            .padding(.leading, 16).padding(.trailing, 8)
            .frame(minHeight: 50)
            .glassEffect(.regular, in: .capsule)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .transition(Motion.pop)
            .accessibilityElement(children: .combine)
            .accessibilityAction(named: Text("Undo")) { takeBack(u) }
        }
    }

    private func takeBack(_ u: IOSProjectUndo) {
        Haptics.selection()
        nav.restore(u.id)
    }
}

/// A page whose project (or task) is not on the board: still on its way (just made, or the app was opened from a
/// notification), archived, or gone.
struct IOSProjectMissing: View {
    let projectId: String
    var taskId: String? = nil
    @Environment(AppModel.self) private var model
    @State private var waited = false
    private var projects: ProjectsModel { .shared }

    private var archived: ArchivedProject? { projects.board.archived.first { $0.id == projectId } }
    private var card: String { IOSProjectsNavigator.archiveCard(projectId) }

    var body: some View {
        Group {
            if let archived {
                ContentUnavailableView {
                    Label("This project is archived", systemImage: "archivebox")
                } description: {
                    Text(verbatim: archived.name)
                } actions: {
                    Button("Restore") {
                        Task { await projects.perform(card) { try await projects.restore(projectId) } }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(projects.isStale || projects.busy.contains(card))
                    IOSProjectErrorLine(card: card)
                }
            } else if projects.availability != .ready || !waited {
                ActivitySpinner(size: 22)
            } else if taskId != nil {
                ContentUnavailableView("This task no longer exists.", systemImage: "questionmark.square.dashed")
            } else {
                ContentUnavailableView("This project no longer exists.", systemImage: "questionmark.folder")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { SpaceBackground() }
        .task {
            // a new project's board follows the call that made it
            try? await Task.sleep(for: .seconds(2))
            withAnimation(Motion.quick) { waited = true }
        }
    }
}
#endif
