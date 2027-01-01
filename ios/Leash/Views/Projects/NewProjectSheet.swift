import SwiftUI

/// The sheet around a project's forms: Cancel and the action in the navigation bar on iPhone, New Conversation's header
/// and footer on the Mac.
struct NewProjectSheet<Content: View>: View {
    let title: LocalizedStringKey
    let confirm: LocalizedStringKey
    var width: CGFloat = 540
    var height: CGFloat = 520
    var ready = true
    var busy = false
    let cancel: () -> Void
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(iOS)
        NavigationStack {
            content()
                .disabled(busy)
                .navigationTitle(title)
                .inlineNavigationTitle()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel, action: cancel).disabled(busy) }
                    ToolbarItem(placement: .confirmationAction) {
                        if busy { ActivitySpinner(size: 18) } else { Button(confirm, action: action).disabled(!ready) }
                    }
                }
        }
        .interactiveDismissDisabled(busy)
        #else
        VStack(spacing: 0) {
            MacSheetHeader(title, close: cancel) { EmptyView() }
            content()
                .disabled(busy)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            MacSheetFooter {
                if busy { ProgressView().controlSize(.small) }
            } actions: {
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .disabled(busy)
                Button(confirm, action: action)
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .disabled(!ready || busy)
            }
        }
        .frame(minWidth: 420, idealWidth: width, minHeight: 320, idealHeight: height)
        .background(Theme.bgBase)
        .interactiveDismissDisabled(busy)
        #endif
    }
}

/// What a call from this place failed with (`ProjectsModel.cardErrors`), until it is put away or tried again.
struct ProjectCallError: View {
    let card: String

    private var projects: ProjectsModel { .shared }

    var body: some View {
        if let message = projects.cardErrors[card] {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
                Text(verbatim: message).foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { withAnimation(Motion.disclose) { projects.cardErrors[card] = nil } } label: {
                    Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(Theme.textSecondary)
                        .padding(14).contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .padding(-14)
                .accessibilityLabel(Text("Dismiss"))
            }
            #if os(iOS)
            .font(.footnote)
            #else
            .font(Theme.MacFont.trayDetail)
            #endif
            .transition(Motion.reveal)
        }
    }
}

// MARK: - fields the forms share

/// The six colours in a row; the chosen one wears a ring.
struct NewProjectTints: View {
    @Binding var tint: ProjectTint

    #if os(iOS)
    private static let dot: CGFloat = 32
    private static let target: CGFloat = 44
    #else
    private static let dot: CGFloat = 20
    private static let target: CGFloat = 28
    #endif

    var body: some View {
        HStack(spacing: 0) {
            ForEach(ProjectTint.allCases, id: \.self) { t in
                Button { tint = t; Haptics.selection() } label: { swatch(t) }
                    .buttonStyle(.pressable)
                    .help(Text(verbatim: t.title))
                    .accessibilityLabel(Text(verbatim: t.title))
                    .accessibilityAddTraits(t == tint ? .isSelected : [])
                #if os(iOS)
                if t != ProjectTint.allCases.last { Spacer(minLength: 0) }
                #endif
            }
        }
        .animation(Motion.quick, value: tint)
    }

    private func swatch(_ t: ProjectTint) -> some View {
        Circle()
            .fill(t.color)
            .padding(t == tint ? 4 : 0)
            .overlay { if t == tint { Circle().strokeBorder(t.color, lineWidth: 2) } }
            .frame(width: Self.dot, height: Self.dot)
            .frame(width: Self.target, height: Self.target)
            .contentShape(Rectangle())
    }
}

/// A folder on an agent's computer, chosen in the folder browser (pushed on iPhone, a sheet on the Mac).
struct NewProjectFolderRow: View {
    let agent: String
    let folder: String?
    /// What it is without a choice.
    let fallback: LocalizedStringKey
    @Binding var browsing: Bool
    var clear: (() -> Void)? = nil
    var onPick: (() -> Void)? = nil

    var body: some View {
        LabeledContent("Folder") {
            HStack(spacing: 8) {
                Button {
                    if let onPick { onPick() } else { browsing = true }
                } label: {
                    HStack(spacing: 5) {
                        Group {
                            if let folder { Text(verbatim: AppModel.shared.shortPath(folder, agent: agent)) } else { Text(fallback) }
                        }
                        .lineLimit(1)
                        .truncationMode(.head)
                        Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).foregroundStyle(Theme.textTertiary)
                    }
                    .foregroundStyle(Theme.textSecondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(onPick == nil && !AppModel.shared.isReady(agent))
                if folder != nil, let clear {
                    Button(action: clear) {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.textTertiary).padding(12).contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .padding(-12)
                    .accessibilityLabel(Text("Clear"))
                }
            }
        }
    }
}

extension View {
    /// The folder browser behind `NewProjectFolderRow`; goes on the form, inside its navigation stack.
    func projectFolderBrowser(_ shown: Binding<Bool>, from folder: String?, agent: String, pick: @escaping (String) -> Void) -> some View {
        #if os(iOS)
        navigationDestination(isPresented: shown) {
            FolderBrowser(path: folder, agent: agent, pick: { path in pick(path); shown.wrappedValue = false },
                          actionTitle: "Use This Folder", actionIcon: "checkmark.circle.fill")
                .environment(AppModel.shared)
        }
        #else
        sheet(isPresented: shown) {
            MacFolderBrowserSheet(initialPath: folder, agent: agent, onPick: pick).environment(AppModel.shared)
        }
        #endif
    }
}
