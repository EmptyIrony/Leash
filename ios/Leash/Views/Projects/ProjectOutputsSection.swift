import SwiftUI

/// What a task produced, by kind: how its checks went first, then what it left in git, its files, its documents, links.
struct ProjectOutputsSection: View {
    let outputs: [ProjectOutput]
    let agent: String
    let sessionId: String?
    /// Rows of a kind before "Show All".
    var limit = 6

    private static let order: [ProjectOutputKind] = [.check, .commit, .branch, .file, .doc, .link]

    var body: some View {
        if !outputs.isEmpty {
            ProjectTaskSection(title: "Outputs", count: outputs.count) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Self.order, id: \.self) { kind in
                        let items = outputs.filter { $0.kind == kind }
                        if !items.isEmpty {
                            ProjectOutputGroup(kind: kind, items: items, agent: agent, sessionId: sessionId, limit: limit)
                        }
                    }
                }
                .projectPageBlock(padding: ProjectTaskMetrics.cardInset - 4, outset: 6)
            }
        }
    }
}

private struct ProjectOutputGroup: View {
    let kind: ProjectOutputKind
    let items: [ProjectOutput]
    let agent: String
    let sessionId: String?
    let limit: Int
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Text(verbatim: kind.title)
                Text(items.count, format: .number).monospacedDigit().foregroundStyle(Theme.textTertiary)
            }
            .font(ProjectTaskFont.meta.weight(.semibold))
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 6)
            .padding(.bottom, 2)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ForEach(expanded ? items : Array(items.prefix(limit))) { item in
                ProjectOutputRow(output: item, agent: agent, sessionId: sessionId)
            }
            if items.count > limit, !expanded {
                Button { withAnimation(Motion.disclose) { expanded = true } } label: {
                    Text("Show All \(items.count)")
                        .font(ProjectTaskFont.detail.weight(.medium))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, minHeight: ProjectTaskMetrics.row, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable(scale: 1))
            }
        }
    }
}

/// One output: a tap opens what can be opened and copies the rest.
struct ProjectOutputRow: View {
    let output: ProjectOutput
    let agent: String
    let sessionId: String?
    @Environment(\.projectRouter) private var router
    @Environment(\.dynamicTypeSize) private var typeSize

    private var url: URL? {
        guard output.kind == .link, let u = URL(string: output.target), let scheme = u.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return nil }
        return u
    }

    var body: some View {
        Button(action: act) {
            HStack(spacing: 8) {
                symbol.frame(width: 20).accessibilityHidden(true)
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 2) { words; trailing }
                } else {
                    words
                    Spacer(minLength: 6)
                    trailing.layoutPriority(1)
                }
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: ProjectTaskMetrics.row, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable(scale: 0.98))
        #if os(macOS)
        .macHover(cornerRadius: 6)
        .help(Text(verbatim: output.target))
        #endif
        .contextMenu { menu }
        .accessibilityElement(children: .combine)
        .accessibilityHint(hint)
    }

    // MARK: how it looks

    private var symbol: some View {
        Group {
            if output.kind == .check {
                switch output.passed {
                case .some(true): Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.success)
                case .some(false): Image(systemName: "xmark.seal.fill").foregroundStyle(Theme.danger)
                case .none: Image(systemName: "seal").foregroundStyle(Theme.textTertiary)
                }
            } else {
                Image(systemName: output.kind.symbol).foregroundStyle(Theme.textSecondary)
            }
        }
        .font(ProjectTaskFont.text)
    }

    /// The target under (Mac: after) the label, when it says more than the label does.
    private var detail: String? {
        output.target == output.label || output.kind == .commit ? nil : output.target
    }

    private var words: some View {
        #if os(macOS)
        let layout = AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        #else
        let layout = AnyLayout(VStackLayout(alignment: .leading, spacing: 1))
        #endif
        return layout {
            Text(verbatim: output.label)
                .font(ProjectTaskFont.text)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
            if let detail {
                Text(verbatim: detail)
                    .font(Theme.monoSmall)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    private var trailing: some View {
        HStack(spacing: 8) {
            value
            Text(ProjectRecordTime.ago(Date(ms: output.at))).foregroundStyle(Theme.textTertiary)
        }
        .font(ProjectTaskFont.stats)
        .foregroundStyle(Theme.textSecondary)
        .lineLimit(1)
        .fixedSize()
    }

    @ViewBuilder private var value: some View {
        switch output.kind {
        case .check:
            if let passed = output.passed {
                if passed { Text("Passed") } else { Text("Failed") }
            }
        case .commit:
            Text(verbatim: String(output.target.prefix(7))).font(Theme.monoSmall)
        case .file:
            ProjectDiffStat(adds: output.adds ?? 0, dels: output.dels ?? 0)
        case .link:
            if let host = url?.host() { Text(verbatim: host) }
        case .branch, .doc:
            EmptyView()
        }
    }

    // MARK: what it does

    private var hint: Text {
        switch output.kind {
        case .check: Text("Copy Command")
        case .commit: Text("Copy Hash")
        case .branch: Text("Copy Name")
        case .file, .doc, .link: Text("Open")
        }
    }

    private func act() {
        switch output.kind {
        case .check, .commit, .branch:
            ProjectTaskToast.copy(output.target)
        case .file, .doc:
            router.openFile(output.target, agent, sessionId)
        case .link:
            if let url { Platform.open(url) } else { ProjectTaskToast.copy(output.target) }
        }
    }

    @ViewBuilder private var menu: some View {
        switch output.kind {
        case .check: copy("Copy Command")
        case .commit: copy("Copy Hash")
        case .branch: copy("Copy Name")
        case .file, .doc:
            #if os(macOS)
            ShowInFinderButton(path: output.target, agent: agent, sessionId: sessionId)
            #endif
            copy("Copy Path")
        case .link: copy("Copy Link")
        }
    }

    private func copy(_ title: LocalizedStringKey) -> some View {
        Button { ProjectTaskToast.copy(output.target) } label: { Label(title, systemImage: "doc.on.doc") }
    }
}
