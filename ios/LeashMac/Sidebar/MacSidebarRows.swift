import SwiftUI

/// A conversation: one line, with its agent's icon and when it was last used. The same row under a folder (`level` 1)
/// and in the lists over the folders (`folder` says where it belongs).
struct MacConversationRow: View {
    let session: SessionSummary
    var level = 0
    /// Named in the lists that are not the folder's own.
    var folder: String?
    let draft: Bool
    let unread: Bool
    let selected: Bool
    var inOtherPane = false
    /// There is room for the time and the folder.
    let showsDetails: Bool
    let selectionNS: Namespace.ID
    let onSelect: () -> Void
    let onOpenInSplit: () -> Void
    let onToggleUnread: () -> Void

    private var needsYou: Bool { session.pendingCount > 0 }

    var body: some View {
        MacSidebarRow(title: Text(verbatim: session.displayTitle), level: level, unread: unread && !needsYou, selected: selected,
                      selectionNS: selectionNS, action: onSelect) {
            icon
        } trailing: {
            trailing
        }
        .help(Text(verbatim: session.displayTitle))
        .accessibilityElement(children: .combine)
        .accessibilityValue(unread ? Text("Unread") : Text(verbatim: ""))
        .contextMenu {
            Button(action: onOpenInSplit) {
                Label("在分屏中打开", systemImage: "rectangle.split.1x2")
            }
            Divider()
            Button(action: onToggleUnread) {
                if unread { Label("Mark as Read", systemImage: "envelope.open.fill") }
                else { Label("Mark as Unread", systemImage: "envelope.badge.fill") }
            }
        }
    }

    @ViewBuilder private var icon: some View {
        if needsYou {
            MacSidebarSymbol(name: "hand.raised.fill", tint: Theme.attention)
        } else if session.running {
            MacLiveEqualizer(tint: AgentAura.color(for: session.agent), height: 11)
                .accessibilityLabel(Text("Working"))
        } else {
            AgentIcon(agent: session.agent, size: 14.5)
        }
    }

    private var trailing: some View {
        HStack(spacing: 5) {
            if inOtherPane {
                mark("rectangle.split.2x1", help: Text("已在另一分屏中打开"))
            } else if session.lockedBy != nil {
                mark("lock.fill", help: Text("Running on your computer"))
            } else if let thread = session.thread {
                mark("arrow.triangle.branch", help: Text(verbatim: thread))
            }
            if needsYou || session.running {
                if showsDetails, let folder { words(Text(verbatim: folder)) }
                if needsYou { MacProjectWaitingCount(count: session.pendingCount) }
            } else if draft {
                if showsDetails {
                    words(Text("Draft"), tint: Theme.attention)
                } else {
                    mark("pencil", help: Text("Draft"), tint: Theme.attention)
                }
            } else if showsDetails, let date = session.updatedAt {
                words(Text(date, format: .relative(presentation: .named)))
            }
        }
        .fixedSize(horizontal: folder == nil, vertical: false)
    }

    private func words(_ text: Text, tint: Color = Theme.textSecondary) -> some View {
        text
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(tint)
            .lineLimit(1)
    }

    private func mark(_ symbol: String, help: Text, tint: Color = Theme.textTertiary) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(tint)
            .help(help)
            .accessibilityLabel(help)
    }
}

/// A folder: the parent of its conversations. Semibold and in the primary colour, one step left of them.
struct MacSidebarFolderRow: View {
    let folder: MacSidebarOutline.Folder
    var peerOnline = true
    let unread: Bool
    let creating: Bool
    let canCreate: Bool
    let selectionNS: Namespace.ID
    let onToggle: () -> Void
    let onNew: () -> Void

    @State private var hovered = false

    private var offersNew: Bool { hovered && canCreate && !creating }

    private var iconName: String {
        if folder.workspace != nil { return "desktopcomputer" }
        return folder.isGeneral ? "tray.fill" : "folder.fill"
    }

    private var iconTint: Color {
        if folder.workspace != nil {
            return peerOnline ? Theme.accent.opacity(0.92) : Theme.textTertiary
        }
        return folder.isGeneral ? Theme.textSecondary : Theme.accent.opacity(0.88)
    }

    var body: some View {
        MacSidebarRow(title: Text(verbatim: folder.title), weight: .semibold, selected: false, selectionNS: selectionNS, action: onToggle) {
            MacSidebarSymbol(name: iconName, tint: iconTint)
        } trailing: {
            HStack(spacing: 6) {
                if let ws = folder.workspace {
                    if !peerOnline {
                        Circle().fill(Theme.attention.opacity(0.85)).frame(width: 6, height: 6)
                            .help(Text("\(ws.peerName ?? ws.peerId) is offline"))
                    }
                    if let peerName = ws.peerName, !peerName.isEmpty, !offersNew {
                        Text(verbatim: peerName)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 68, alignment: .trailing)
                    }
                }
                if unread, !folder.isOpen {
                    Circle().fill(Theme.accent).frame(width: 6, height: 6)
                        .accessibilityLabel(Text("Unread"))
                        .transition(Motion.pop)
                }
                if creating {
                    ProgressView().controlSize(.mini)
                } else {
                    Text(folder.items.count, format: .number)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Theme.textSecondary)
                        .contentTransition(.numericText())
                        .opacity(offersNew ? 0 : 1)
                }
                MacSidebarChevron(open: folder.isOpen)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityHeading(.h3)
        .accessibilityValue(folder.isOpen ? Text("Expanded") : Text("Collapsed"))
        .overlay(alignment: .trailing) {
            if offersNew {
                MacSidebarAddButton(help: Text("New conversation in \(folder.title)"), action: onNew)
                    .padding(.trailing, MacSidebarMetrics.rowInset + MacSidebarMetrics.chevron + 3)
                    .transition(Motion.pop)
            }
        }
        .onHover { inside in withAnimation(Motion.quick) { hovered = inside } }
    }
}

/// "Show all 134" on the children's text edge.
struct MacSidebarShowMoreRow: View {
    let total: Int
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text("展开全部 \(total) 条")
                .font(.system(size: 12))
                .foregroundStyle(hovered ? Theme.accent : Theme.textSecondary)
                .lineLimit(1)
                .padding(.leading, MacSidebarMetrics.rowInset + 2 * MacSidebarMetrics.indent)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: MacSidebarMetrics.childHeight)
                .macHover(cornerRadius: Theme.Radius.row)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(Motion.quick, value: hovered)
    }
}

/// "Projects": opens the page of all projects; its chevron folds the projects under it.
struct MacSidebarProjectsRow: View {
    let open: Bool
    /// nil: there is nothing under it to fold.
    let onToggle: (() -> Void)?
    let waiting: Int
    let canCreate: Bool
    let selected: Bool
    let selectionNS: Namespace.ID
    let onSelect: () -> Void
    let onNew: () -> Void

    @State private var hovered = false

    var body: some View {
        MacSidebarRow(title: Text("Projects"), weight: .semibold, selected: selected, selectionNS: selectionNS, action: onSelect) {
            MacSidebarSymbol(name: "point.3.filled.connected.trianglepath.dotted")
        } trailing: {
            HStack(spacing: 8) {
                // the projects say it themselves while they are listed
                if waiting > 0, !open { MacProjectWaitingCount(count: waiting).transition(Motion.pop) }
                Color.clear.frame(width: MacSidebarMetrics.chevron, height: 1)
            }
        }
        .accessibilityAddTraits(.isHeader)
        .accessibilityHeading(.h2)
        .overlay(alignment: .trailing) {
            HStack(spacing: 0) {
                if hovered, canCreate, open || waiting == 0 {
                    MacSidebarAddButton(help: Text("New Project…"), action: onNew).transition(Motion.pop)
                }
                if let onToggle {
                    Button(action: onToggle) {
                        MacSidebarChevron(open: open)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(open ? Text("Collapse") : Text("Expand"))
                    .padding(.trailing, 2)
                }
            }
        }
        .onHover { inside in withAnimation(Motion.quick) { hovered = inside } }
        .animation(Motion.quick, value: waiting)
        .contextMenu {
            Button("New Project…", systemImage: "plus", action: onNew).disabled(!canCreate)
        }
    }
}

/// A project under "Projects": its letter on its colour, and what waits on the user or that it is at work.
struct MacSidebarProjectRow: View {
    let project: Project
    let waiting: Int
    let selected: Bool
    let selectionNS: Namespace.ID
    let onSelect: () -> Void

    var body: some View {
        MacSidebarRow(title: Text(verbatim: project.name), level: 1, selected: selected, selectionNS: selectionNS, action: onSelect) {
            ProjectTintTile(tint: project.tint, name: project.name, size: MacSidebarMetrics.iconColumn)
        } trailing: {
            if waiting > 0 {
                MacProjectWaitingCount(count: waiting).transition(Motion.pop)
            } else if project.counts.working > 0 || project.coordinator.running {
                MacLiveEqualizer(tint: Theme.running, height: 10)
                    .accessibilityLabel(Text("Working"))
            }
        }
        .animation(Motion.quick, value: waiting)
        .accessibilityElement(children: .combine)
    }
}

/// An open Team thread: who holds it and whether it waits on the user.
struct MacSidebarThreadRow: View {
    let thread: TeamThread
    let board: TeamBoard
    let selected: Bool
    let showsDetails: Bool
    let selectionNS: Namespace.ID
    let onSelect: () -> Void

    private var waits: Bool {
        thread.approval != nil || thread.waiting || board.prompts.contains { $0.thread == thread.id }
    }

    var body: some View {
        MacSidebarRow(title: Text(verbatim: thread.label), selected: selected, selectionNS: selectionNS, action: onSelect) {
            if thread.running || thread.handoff != nil {
                MacLiveEqualizer(tint: thread.holder.map { AgentAura.color(for: $0) } ?? Theme.running, height: 11)
                    .accessibilityLabel(Text("Working"))
            } else if let holder = thread.holder {
                AgentIcon(agent: holder, size: 14.5)
            } else {
                MacSidebarSymbol(name: "tray")
            }
        } trailing: {
            HStack(spacing: 6) {
                if showsDetails {
                    detail
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                if waits {
                    Circle().fill(Theme.attention).frame(width: 7, height: 7)
                        .accessibilityLabel(Text("Needs Approval"))
                }
            }
        }
        .help(Text(verbatim: thread.label))
        .accessibilityElement(children: .combine)
    }

    private var detail: Text {
        if case .writing(let from, _)? = thread.handoff { return Text("Handing off from \(board.name(from))…") }
        if let approval = thread.approval { return Text("Approve → \(board.name(approval.to))") }
        if let holder = thread.holder { return Text(verbatim: board.name(holder)) }
        return Text("Unassigned")
    }
}
