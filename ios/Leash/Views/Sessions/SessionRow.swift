import SwiftUI

extension View {
    /// Mail's leading swipe (full swipe toggles) and the same action in the context menu.
    func readStateActions(_ sessionId: String, unread: Bool) -> some View {
        modifier(ReadStateActions(sessionId: sessionId, unread: unread))
    }
}

private struct ReadStateActions: ViewModifier {
    @Environment(AppModel.self) private var model
    let sessionId: String
    let unread: Bool

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                button.tint(Theme.accent)
            }
            .contextMenu { button }
    }

    private var button: some View {
        Button {
            withAnimation(Motion.quick) { model.setUnread(sessionId, !unread) }
        } label: {
            if unread { Label("Mark as Read", systemImage: "envelope.open.fill") } else { Label("Mark as Unread", systemImage: "envelope.badge.fill") }
        }
    }
}

/// Push target for a folder's "Show All".
struct FolderRoute: Hashable {
    let agent: String
    let folder: String
}

extension AppModel {
    /// Section title for a working folder; the agent's home directory is "General".
    func folderTitle(_ folder: String, agent: String) -> (title: String, isGeneral: Bool) {
        let isGeneral = folder.isEmpty || folder == home(for: agent)
        return (isGeneral ? String(localized: "General") : (folder as NSString).lastPathComponent, isGeneral)
    }
}

#if os(iOS)
/// Every conversation in one folder, newest first.
struct FolderSessionsView: View {
    @Environment(AppModel.self) private var model
    let route: FolderRoute
    @State private var search = ""

    private var all: [SessionSummary] { model.sessions.filter { $0.agent == route.agent && $0.cwd == route.folder } }
    private var shown: [SessionSummary] {
        search.isEmpty ? all : all.filter { $0.displayTitle.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List {
            ForEach(shown) { s in
                let unread = model.isUnread(s)
                NavigationLink(value: s.id) { SessionRow(session: s, draft: model.drafts[s.id], unread: unread) }
                    .listRowBackground(Theme.bgRaised)
                    .readStateActions(s.id, unread: unread)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background { SpaceBackground() }
        .refreshable { await model.refreshSessions() }
        .overlay {
            if !search.isEmpty && shown.isEmpty { ContentUnavailableView.search(text: search) }
        }
        .navigationTitle(model.folderTitle(route.folder, agent: route.agent).title)
        .navigationSubtitle(String(localized: "\(all.count) conversations"))
        .searchable(text: $search, prompt: "Search conversations")
    }
}
#endif

struct FolderGroup: Identifiable {
    let id: String          // agent + "|" + cwd (iPhone); the folder alone, or "General" (Mac)
    let agent: String
    let folder: String
    let items: [SessionSummary]
}

struct SessionRow: View, Equatable {
    let session: SessionSummary
    var showAgent = false
    /// Text left unsent in the composer (AppModel.drafts).
    var draft: String?
    /// A turn ended here since it was last opened (AppModel.isUnread).
    var unread = false
    #if os(macOS)
    /// The Mac's sidebar row is selected: the title takes a heavier weight on the calm selection tint.
    var selected = false
    #endif
    /// Project folder name shown when the row is promoted above its folder ("Needs you", "Working").
    var folderLabel: String? = nil
    /// The row sits on the accent fill of a selected sidebar row (the Mac): ink turns white, as the system's rows do.
    @Environment(\.backgroundProminence) private var prominence

    static func == (lhs: SessionRow, rhs: SessionRow) -> Bool {
        #if os(macOS)
        return lhs.session == rhs.session && lhs.showAgent == rhs.showAgent && lhs.draft == rhs.draft
            && lhs.unread == rhs.unread && lhs.selected == rhs.selected && lhs.folderLabel == rhs.folderLabel
        #else
        return lhs.session == rhs.session && lhs.showAgent == rhs.showAgent && lhs.draft == rhs.draft
            && lhs.unread == rhs.unread && lhs.folderLabel == rhs.folderLabel
        #endif
    }
    private var onAccent: Bool { prominence == .increased }
    #if os(macOS)
    // the Mac's own sidebar draws a calm selection tint, so the inks stay as they are
    private var ink: Color { Theme.textPrimary }
    private var quietInk: Color { Theme.textTertiary }
    #else
    private var ink: Color { Theme.textPrimary }
    private var quietInk: Color { Theme.textSecondary }
    #endif

    #if os(macOS)
    /// Title over "agent · time"; no gutter is kept for the unread dot, it leads the title only when unread.
    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if unread {
                        Circle().fill(Theme.accent)
                            .frame(width: 6, height: 6)
                            .alignmentGuide(.firstTextBaseline) { d in d[.bottom] + 3 }
                            .accessibilityLabel(Text("Unread"))
                            .transition(Motion.pop)
                    }
                    Text(session.displayTitle)
                        .font(selected ? Theme.MacFont.sidebarTitle.weight(.semibold) : Theme.MacFont.sidebarTitle)
                        .foregroundStyle(ink)
                        .lineLimit(1)
                }
                HStack(spacing: 5) {
                    if showAgent { AgentIcon(agent: session.agent, size: 12) }
                    if let folderLabel {
                        Text(verbatim: folderLabel)
                            .foregroundStyle(quietInk)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if session.thread != nil || draft != nil || session.updatedAt != nil {
                            Text(verbatim: "·").foregroundStyle(quietInk)
                        }
                    }
                    if let thread = session.thread { threadLine(thread) }
                    if let draft { draftLine(draft) }
                    if let d = session.updatedAt {
                        Text(d, format: .relative(presentation: .named))
                            .foregroundStyle(quietInk)
                            .fixedSize()
                            .layoutPriority(1)
                    }
                }
                .font(Theme.MacFont.sidebarMeta)
                .lineLimit(1)
            }
            .animation(Motion.quick, value: unread)
            Spacer(minLength: 4)
            ZStack { statusGlyph }
                .animation(Motion.quick, value: status)
        }
    }
    #else
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            // Mail's unread dot, in a gutter every row keeps so titles never shift; it sits on the title's first line
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Circle().fill(onAccent ? .white : Theme.accent)
                    .frame(width: 9, height: 9)
                    .scaleEffect(unread ? 1 : 0.35)
                    .opacity(unread ? 1 : 0)
                    .animation(.spring(response: 0.32, dampingFraction: 0.56), value: unread)
                    .accessibilityLabel(Text("Unread"))
                    .accessibilityHidden(!unread)
                VStack(alignment: .leading, spacing: 3) {
                    #if os(macOS)
                    // Single-line title keeps NSOutlineView row height deterministic across sidebar/inspector resizes.
                    Text(session.displayTitle).font(.body.weight(.medium)).foregroundStyle(ink).lineLimit(1)
                    #else
                    Text(session.displayTitle).font(.body.weight(.medium)).foregroundStyle(ink).lineLimit(2)
                    #endif
                    HStack(spacing: 5) {
                        if showAgent { AgentIcon(agent: session.agent, size: 11) }
                        if let folderLabel {
                            Text(verbatim: folderLabel)
                                .foregroundStyle(quietInk)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            if session.thread != nil || draft != nil || session.updatedAt != nil {
                                Text(verbatim: "·").foregroundStyle(quietInk)
                            }
                        }
                        if let thread = session.thread { threadLine(thread) }
                        if let draft { draftLine(draft) }
                        if let d = session.updatedAt {
                            Text(d, format: .relative(presentation: .named))
                                .foregroundStyle(quietInk)
                                .fixedSize()
                                .layoutPriority(1)
                        }
                    }
                    .font(.footnote)
                    .lineLimit(1)
                }
            }
            .animation(Motion.quick, value: unread)
            Spacer(minLength: 4)
            ZStack { statusGlyph }
                .animation(Motion.quick, value: status)
        }
        .padding(.vertical, 3)
    }
    #endif

    /// The Team thread this conversation is one agent's part of: its title after a team glyph.
    @ViewBuilder private func threadLine(_ title: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "person.3.fill").imageScale(.small)
            Text(verbatim: title).lineLimit(1).truncationMode(.tail)
        }
        .foregroundStyle(quietInk)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("In thread \(title)"))
        if session.updatedAt != nil { Text(verbatim: "·").foregroundStyle(quietInk) }
    }

    /// "Draft: first line of it ·" before the date, as Messages does: the word and its weight say it, no colour;
    /// only the snippet truncates.
    @ViewBuilder private func draftLine(_ text: String) -> some View {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let snippet = Text(verbatim: String(first.trimmingCharacters(in: .whitespaces).prefix(120)))
            .fontWeight(.regular)
            .foregroundStyle(quietInk)
        Text("Draft: \(snippet)")
            .fontWeight(.semibold)
            .foregroundStyle(ink)
            .lineLimit(1)
            .truncationMode(.tail)
        if session.updatedAt != nil { Text(verbatim: "·").foregroundStyle(quietInk) }
    }

    private enum Status: Equatable { case none, needsYou, running, locked }

    private var status: Status {
        if session.pendingCount > 0 { return .needsYou }
        if session.running { return .running }
        return session.lockedBy != nil ? .locked : .none
    }

    /// The trailing glyph cross-fades in place (ZStack, so old and new overlap) instead of popping.
    @ViewBuilder private var statusGlyph: some View {
        #if os(macOS)
        switch status {
        case .needsYou:
            Image(systemName: "hand.raised.fill").font(.system(size: 10.5)).foregroundStyle(Theme.attention)
                .frame(width: 22, height: 22)
                .background(Theme.attention.opacity(0.15), in: Circle())
                .transition(Motion.pop)
        case .running:
            ActivitySpinner(size: 14, color: Theme.textSecondary)
                .transition(.opacity)
        case .locked:
            Image(systemName: "lock.fill").font(.system(size: 12)).foregroundStyle(Theme.textTertiary)
                .frame(width: 22, height: 22)
                .accessibilityLabel(Text("Running on your computer"))
                .transition(Motion.pop)
        case .none:
            EmptyView()
        }
        #else
        switch status {
        case .needsYou:
            Image(systemName: "hand.raised.fill").font(.caption).foregroundStyle(onAccent ? .white : Theme.attention)
                .frame(width: 26, height: 26)
                .background(onAccent ? Color.white.opacity(0.2) : Theme.attention.opacity(0.16), in: Circle())
                .overlay(Circle().stroke(Theme.attention.opacity(onAccent ? 0.45 : 0.38), lineWidth: 1))
                .transition(Motion.pop)
        case .running:
            let tint = Theme.agentTint(for: session.agent)
            ActivitySpinner(size: 14, color: onAccent ? .white.opacity(0.9) : tint)
                .frame(width: 26, height: 26)
                .background(onAccent ? Color.white.opacity(0.14) : tint.opacity(0.13), in: Circle())
                .overlay(Circle().stroke((onAccent ? Color.white : tint).opacity(0.28), lineWidth: 0.8))
                .transition(Motion.pop)
        case .locked:
            Image(systemName: "lock.fill").font(.caption).foregroundStyle(onAccent ? .white.opacity(0.8) : Theme.textTertiary)
                .frame(width: 26, height: 26)
                .accessibilityLabel(Text("Running on your computer"))
                .transition(Motion.pop)
        case .none:
            EmptyView()
        }
        #endif
    }
}

#if os(macOS)
/// A row of the Mac's sidebar: a hover fill, and when selected a calm accent tint with a 3 × 16 pt accent bar on its
/// leading edge that glides between rows via `matchedGeometryEffect` (no white-on-accent inversion).
struct MacSidebarRow<Content: View>: View {
    let selected: Bool
    let selectionNS: Namespace.ID
    let action: () -> Void
    let content: Content
    @State private var hovering = false

    init(selected: Bool, selectionNS: Namespace.ID, action: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.selected = selected
        self.selectionNS = selectionNS
        self.action = action
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
        Button(action: action) {
            content
                .padding(.horizontal, 10).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    if selected {
                        shape.fill(Theme.macSelectedBg)
                            .matchedGeometryEffect(id: "sidebar.selection.bg", in: selectionNS)
                    } else if hovering {
                        shape.fill(Theme.macHoverBg)
                    }
                }
                .overlay(alignment: .leading) {
                    if selected {
                        Capsule().fill(Theme.accent)
                            .frame(width: 3, height: 16)
                            .padding(.leading, 1)
                            .matchedGeometryEffect(id: "sidebar.selection.bar", in: selectionNS)
                    }
                }
                .contentShape(shape)
        }
        .buttonStyle(.pressable(scale: 0.985))
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension View {
    /// A quiet card at the top of the Mac's sidebar (pairing, connection and agent problems).
    func macSidebarCard() -> some View {
        self
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.macSunkenBorder, lineWidth: 1))
            .padding(.top, 8)
    }
}
#endif

#if os(iOS)
/// Search for the conversation list: in the navigation bar next to the Team tab (the tab bar owns the bottom edge),
/// otherwise minimized into the bottom toolbar.
struct ChatsSearch: ViewModifier {
    @Binding var text: String
    let inTabBar: Bool

    func body(content: Content) -> some View {
        if inTabBar {
            content.searchable(text: $text, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search conversations")
        } else {
            content
                .searchable(text: $text, prompt: "Search conversations")
                .searchToolbarBehavior(.minimize)
        }
    }
}
#endif
