import SwiftUI

/// The notes changed under an edit: both versions, side by side where there is room. Nothing merges on its own.
struct ProjectNotesConflictSheet: View {
    let current: String
    @Binding var mine: String
    let busy: Bool
    let card: String
    let save: () -> Void
    let discard: () -> Void
    let cancel: () -> Void

    private enum Side: Hashable { case current, mine }

    @State private var side: Side = .mine
    @State private var width: CGFloat = 0

    #if os(iOS)
    private static let words = Font.body
    #else
    private static var words: Font { Theme.MacFont.composer }
    #endif

    var body: some View {
        NewProjectSheet(title: "Notes Changed", confirm: "Save Mine", width: 820, height: 560, ready: !ProjectsModel.shared.isStale, busy: busy,
                        cancel: cancel, action: save) {
            VStack(spacing: 12) {
                ProjectCallError(card: card)
                if width >= 720 {
                    HStack(alignment: .top, spacing: 16) {
                        column("Current") { currentText }
                        column("Yours") { mineText }
                    }
                } else {
                    Picker("Version", selection: $side) {
                        Text("Current").tag(Side.current)
                        Text("Yours").tag(Side.mine)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    if side == .current { currentText } else { mineText }
                }
                Button("Discard Mine", role: .destructive, action: discard)
                    .buttonStyle(.glass)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        }
    }

    private func column<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).sectionLabelStyle().accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private var currentText: some View {
        ScrollView {
            Text(verbatim: current)
                .font(Self.words)
                .lineSpacing(3)
                .foregroundStyle(Theme.textPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(12)
        }
        .background(Theme.bgSunken, in: box)
    }

    private var mineText: some View {
        TextEditor(text: $mine)
            .font(Self.words)
            .lineSpacing(3)
            .scrollContentBackground(.hidden)
            .padding(7)
            .background(Theme.bgRaised, in: box)
            .overlay { box.strokeBorder(Theme.accent.opacity(0.35), lineWidth: 1).allowsHitTesting(false) }
            .accessibilityLabel(Text("Yours"))
    }

    private var box: RoundedRectangle { RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous) }
}
