import SwiftUI

/// What was asked of a task and what came back, oldest first, on one rail: the brief, words from the coordinator and the
/// user, its agent's answers, each change of status, hand-offs. Replies on their way stand dimmed at the end.
struct ProjectRecordTimeline: View {
    let project: Project
    let entries: [ProjectEntry]
    var sent: [ProjectSentReply] = []

    /// The bridge's record holds this many: older ones are only in the conversation.
    private static let most = 100
    /// Recent entries on show at first, with the brief above them.
    private static let recent = 20
    @State private var showsAll = false

    private var head: [ProjectEntry] { folds ? Array(entries.prefix(1)) : entries }
    private var tail: [ProjectEntry] { folds ? Array(entries.suffix(Self.recent)) : [] }
    private var folds: Bool { !showsAll && entries.count > Self.recent + 5 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(head) { row($0) }
            if folds { showAll }
            ForEach(tail) { row($0) }
            ForEach(sent) { s in
                ProjectSentRow(reply: s).transition(Motion.sent)
            }
            if entries.count >= Self.most {
                Text("Earlier entries are in the full conversation")
                    .font(ProjectTaskFont.meta)
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var lastId: String? { sent.isEmpty ? entries.last?.id : nil }

    private func row(_ e: ProjectEntry) -> some View {
        ProjectRecordRow(project: project, entry: e, isLast: e.id == lastId)
    }

    private var showAll: some View {
        ProjectRecordLine(isLast: false) {
            Image(systemName: "ellipsis").foregroundStyle(Theme.textTertiary)
        } content: {
            Button { withAnimation(Motion.disclose) { showsAll = true } } label: {
                Text("Show All \(entries.count)")
                    .font(ProjectTaskFont.detail.weight(.medium))
                    .foregroundStyle(Theme.accent)
                    .projectHitArea()
            }
            .buttonStyle(.pressable(scale: 1))
        }
    }
}

/// A node on the rail and what belongs to it.
private struct ProjectRecordLine<Node: View, Content: View>: View {
    let isLast: Bool
    @ViewBuilder let node: Node
    @ViewBuilder let content: Content

    private static var nodeSize: CGFloat { 20 }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            node
                .font(.system(size: 11, weight: .semibold))
                .frame(width: Self.nodeSize, height: Self.nodeSize)
                .background(Theme.bgSunken, in: .circle)
                .accessibilityHidden(true)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, isLast ? 0 : 16)
        }
        .background(alignment: .topLeading) {
            if !isLast {
                Rectangle()
                    .fill(Theme.hairline)
                    .frame(width: 1)
                    .padding(.leading, Self.nodeSize / 2 - 0.5)
                    .padding(.top, Self.nodeSize)
            }
        }
    }
}

private struct ProjectRecordRow: View {
    let project: Project
    let entry: ProjectEntry
    let isLast: Bool
    private var projects: ProjectsModel { .shared }

    private var text: String { (entry.text ?? "").trimmed }
    private var status: ProjectStatusStyle? { entry.status.map { ProjectStatusStyle($0, reason: entry.reason) } }

    var body: some View {
        ProjectRecordLine(isLast: isLast) { node } content: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    title
                        .font(ProjectTaskFont.detail.weight(.semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(ProjectRecordTime.ago(Date(ms: entry.at)))
                        .font(ProjectTaskFont.meta)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                        .fixedSize()
                }
                .accessibilityElement(children: .combine)
                words
            }
            .frame(minHeight: 20)
        }
    }

    @ViewBuilder private var node: some View {
        switch entry.kind {
        case .brief: Image(systemName: "text.document").foregroundStyle(Theme.textSecondary)
        case .coordinator: ProjectTintTile(tint: project.tint, name: project.name, size: 20)
        case .you: Image(systemName: "person.fill").foregroundStyle(Theme.accent)
        case .agent: AgentIcon(agent: entry.agent ?? "", size: 14)
        case .status: Image(systemName: status?.symbol ?? "circle").foregroundStyle(status?.color ?? Theme.textTertiary)
        case .handoff: Image(systemName: "arrow.triangle.swap").foregroundStyle(Theme.accent)
        }
    }

    private var title: Text {
        switch entry.kind {
        case .brief: Text("Brief")
        case .coordinator: Text("Coordinator")
        case .you: Text("You")
        case .agent: Text(verbatim: name(entry.agent))
        case .status: Text(verbatim: status?.label ?? "")
        case .handoff: Text(verbatim: name(entry.agent) + " → " + name(entry.to))
        }
    }

    private func name(_ agent: String?) -> String { agent.map { projects.agentLabel($0) } ?? "" }

    @ViewBuilder private var words: some View {
        if !text.isEmpty {
            switch entry.kind {
            case .brief, .handoff:
                ProjectRecordFold(lines: 4) { MarkdownView(text: text) }.messageMenu(text, markdown: true)
            case .agent:
                ProjectRecordFold(lines: 6) { MarkdownView(text: text) }.messageMenu(text, markdown: true)
            case .coordinator, .you:
                ProjectRecordFold(lines: 6) { plain }.messageMenu(text)
            case .status:
                plain
            }
        }
        if let work = entry.work {
            Text("\(durationText(work.ms / 1000)) · \(work.tools) tools")
                .font(ProjectTaskFont.stats)
                .foregroundStyle(Theme.textTertiary)
        }
    }

    private var plain: some View {
        Text(verbatim: text)
            .font(ProjectTaskFont.text)
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The user's words before the bridge has them in the record.
private struct ProjectSentRow: View {
    let reply: ProjectSentReply

    var body: some View {
        ProjectRecordLine(isLast: true) {
            Image(systemName: "person.fill").foregroundStyle(Theme.accent)
        } content: {
            VStack(alignment: .leading, spacing: 4) {
                Text("You").font(ProjectTaskFont.detail.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                if !reply.text.isEmpty {
                    Text(verbatim: reply.text).font(ProjectTaskFont.text).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                if reply.attachments > 0 {
                    Label { Text(reply.attachments, format: .number) } icon: { Image(systemName: "paperclip") }
                        .font(ProjectTaskFont.meta)
                        .foregroundStyle(Theme.textTertiary)
                }
            }
        }
        .opacity(0.55)
    }
}

/// Long words cut to a few lines, with Show More under them.
struct ProjectRecordFold<Content: View>: View {
    let lines: Int
    @ViewBuilder let content: Content
    @State private var expanded = false
    @State private var natural: CGFloat = 0
    @ScaledMetric(relativeTo: .body) private var lineHeight: CGFloat = 22

    private var limit: CGFloat { lineHeight * CGFloat(lines) }
    /// A line more than the limit is not worth a button.
    private var folds: Bool { natural > limit + lineHeight }
    private var cap: CGFloat { expanded || (natural > 0 && !folds) ? .infinity : limit }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            content
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { natural = $0 }
                .frame(maxWidth: .infinity, maxHeight: cap, alignment: .topLeading)
                .clipped()
                .mask { fade }
            if folds {
                Button { withAnimation(Motion.disclose) { expanded.toggle() } } label: {
                    HStack(spacing: 4) {
                        if expanded { Text("Show Less") } else { Text("Show More") }
                        Image(systemName: "chevron.down").imageScale(.small).rotationEffect(.degrees(expanded ? 180 : 0))
                    }
                    .font(ProjectTaskFont.meta.weight(.semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .projectHitArea()
                }
                .buttonStyle(.pressable(scale: 1))
            }
        }
    }

    /// The last line fades out while there is more.
    private var fade: some View {
        VStack(spacing: 0) {
            Rectangle()
            LinearGradient(colors: [.black, folds && !expanded ? .clear : .black], startPoint: .top, endPoint: .bottom)
                .frame(height: lineHeight)
        }
    }
}

enum ProjectRecordTime {
    /// "4 min. ago".
    static func ago(_ date: Date) -> String {
        min(date, Date()).formatted(.relative(presentation: .numeric, unitsStyle: .narrow))
    }
}
