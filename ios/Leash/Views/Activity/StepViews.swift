import SwiftUI

struct StepList: View {
    let rows: [StepRowModel]
    var live = false
    let store: ChatStore
    var translateThoughts = false
    var openFile: (String) -> Void
    @State private var showAllSteps = false

    var body: some View {
        let all = rows
        let collapsed = all.count > 30 && !showAllSteps
        let head = collapsed ? Array(all.prefix(3)) : all
        let tail = collapsed ? Array(all.suffix(10)) : []
        HStack(alignment: .top, spacing: 0) {
            #if os(macOS)
            Rectangle().fill(Theme.macHairline).frame(width: 1.5).padding(.leading, 7).padding(.vertical, 4)
            #else
            Rectangle().fill(Theme.hairline).frame(width: 1.5).padding(.leading, 9).padding(.vertical, 4)
            #endif
            VStack(alignment: .leading, spacing: 2) {
                ForEach(head) { r in
                    let rowLive = live && r.id == all.last?.id
                    StepRow(row: r, store: store, live: rowLive, translateThoughts: translateThoughts, openFile: openFile)
                        .transition(Motion.reveal)
                }
                if collapsed {
                    Button("Show \(all.count - 13) earlier steps") { withAnimation(Motion.disclose) { showAllSteps = true } }
                        #if os(macOS)
                        .font(Theme.MacFont.activityDetail)
                        #else
                        .font(.footnote)
                        #endif
                        .padding(.vertical, 6).padding(.leading, 12)
                    ForEach(tail) { r in
                        let rowLive = live && r.id == all.last?.id
                        StepRow(row: r, store: store, live: rowLive, translateThoughts: translateThoughts, openFile: openFile)
                            .transition(Motion.reveal)
                    }
                }
            }
        }
        // only a live turn's new steps rise in (the rail grows with them); a finished turn never animates here, and
        // the >30 head/tail split stays instant so crossing it doesn't fade every row out and back in
        .animation(live && !collapsed ? Motion.layout : nil, value: all.count)
    }
}

/// Rows in the expanded list; consecutive reads coalesce into "Read N files".
struct StepRowModel: Identifiable {
    enum Kind { case thought(MessageItem), note(MessageItem), tool(ToolItem), reads([ToolItem]), subagent(SubagentItem) }
    let id: UUID
    let kind: Kind

    static func build(_ steps: [ChatEntry]) -> [StepRowModel] {
        var out: [StepRowModel] = []
        var reads: [ToolItem] = []
        func flushReads() {
            if reads.count == 1 { out.append(StepRowModel(id: reads[0].id, kind: .tool(reads[0]))) }
            else if reads.count > 1 { out.append(StepRowModel(id: reads[0].id, kind: .reads(reads))) }
            reads = []
        }
        for s in steps {
            switch s {
            case .tool(let t):
                if t.isStepsTool { continue }
                if t.kind == "read" && t.status != "failed" { reads.append(t); continue }
                flushReads(); out.append(StepRowModel(id: t.id, kind: .tool(t)))
            case .message(let m):
                if !m.hasVisibleContent { continue }
                flushReads()
                out.append(StepRowModel(id: m.id, kind: m.role == .thought ? .thought(m) : .note(m)))
            case .subagent(let s):
                flushReads(); out.append(StepRowModel(id: s.id, kind: .subagent(s)))
            default: break
            }
        }
        flushReads()
        return out
    }
}

struct StepRow: View {
    let row: StepRowModel
    let store: ChatStore
    var live = false
    var translateThoughts = false
    var openFile: (String) -> Void
    private var open: Bool { store.expandedSteps.contains(row.id) }
    private var textStepMessage: MessageItem? {
        switch row.kind {
        case .thought(let m), .note(let m): return m
        case .reads, .tool, .subagent: return nil
        }
    }

    private func toggle() {
        Haptics.selection()
        withAnimation(Motion.disclose) {
            if open { store.expandedSteps.remove(row.id) } else { store.expandedSteps.insert(row.id) }
        }
    }

    var body: some View {
        // a subagent's row navigates to its transcript instead of opening in place
        if case .subagent(let s) = row.kind { SubagentStepRow(item: s, rootSessionId: store.sessionId) }
        else if let m = textStepMessage { textStepBody(m) }
        else { stepBody }
    }

    private func textStepBody(_ m: MessageItem) -> some View {
        let translator = ThoughtTranslator.shared
        let shouldTranslate = m.role == .thought && translateThoughts && translator.enabled
        let displayed = m.role == .thought ? m.displayedThoughtText(translate: shouldTranslate) : m.text
        let preparing = shouldTranslate && translator.isPreparingDownload && m.translatedText == nil && ThoughtTranslator.needsEnglishToChinese(m.text)
        let translating = shouldTranslate && ((!live && m.isTranslating) || preparing)
        let iconTint = translating ? Theme.accent.opacity(0.85) : (m.role == .thought ? Theme.thoughtInk.opacity(0.72) : Theme.textTertiary)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            #if os(macOS)
            icon.font(.system(size: 12)).foregroundStyle(iconTint).frame(width: 16)
            #else
            icon.font(.caption).foregroundStyle(iconTint).frame(width: 16)
            #endif
            VStack(alignment: .leading, spacing: 4) {
                title
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .environment(\.openURL, OpenURLAction { url in
                        guard let path = MarkdownImages.localPath(of: url) else { return .systemAction }
                        openFile(path)
                        return .handled
                    })
                    .messageMenu(displayed)
                if translating {
                    HStack(spacing: 5) {
                        ActivitySpinner(size: 10, color: Theme.textTertiary)
                        Text(translator.isPreparingDownload ? "正在下载本地翻译语言包…" : "正在翻译…")
                            #if os(macOS)
                            .font(Theme.MacFont.meta)
                            #else
                            .font(.caption2)
                            #endif
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .transition(.opacity)
                }
            }
            .animation(Motion.quick, value: translating)
            Spacer(minLength: 4)
        }
        .padding(.vertical, 4)
        .padding(.leading, 6)
        .task(id: "\(m.id.uuidString)|\(live)|\(shouldTranslate)|\(translator.readinessVersion)") {
            guard shouldTranslate else { return }
            if live {
                translator.translateCompletedParagraphsIfNeeded(m)
            } else {
                translator.translateIfNeeded(m, live: false)
            }
        }
    }

    private var stepBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(action: toggle) {
                HStack(spacing: 8) {
                    #if os(macOS)
                    icon.font(.system(size: 12)).foregroundStyle(Theme.textTertiary).frame(width: 16)
                    #else
                    icon.font(.caption).foregroundStyle(Theme.textTertiary).frame(width: 16)
                    #endif
                    title.lineLimit(open ? nil : 1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    trailing
                }
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            // an open step's title is a tall text block: opacity only then
            .buttonStyle(.pressable(scale: open ? 1 : 0.98))
            if open && hasDetail { detail.padding(.leading, 24).padding(.bottom, 4).transition(Motion.reveal) }
        }
        .padding(.leading, 6)
    }

    @ViewBuilder private var icon: some View {
        switch row.kind {
        case .thought: Image(systemName: "brain")
        case .note: Image(systemName: "text.bubble")
        case .reads: Image(systemName: "doc.text")
        case .tool(let t): Image(systemName: ToolIcon.name(t.kind))
        case .subagent: Image(systemName: "arrow.triangle.branch")
        }
    }

    private func thoughtDisplayText(_ m: MessageItem) -> String {
        m.displayedThoughtText(translate: translateThoughts && ThoughtTranslator.shared.enabled)
    }

    #if os(macOS)
    @ViewBuilder private var title: some View {
        switch row.kind {
        case .thought(let m):
            StreamTextSurface(
                text: thoughtDisplayText(m).trimmingCharacters(in: .whitespacesAndNewlines),
                live: live,
                style: .thought,
                inlineMarkdown: true,
                fontSize: 12.5 + Theme.MacFont.zoom / 2,
                ink: Theme.thoughtInk
            )
            .font(Theme.MacFont.stepTitle).foregroundStyle(Theme.thoughtInk).italic()
        case .note(let m):
            StreamTextSurface(
                text: m.text.trimmingCharacters(in: .whitespacesAndNewlines),
                live: live,
                style: .chatProse,
                inlineMarkdown: true,
                fontSize: 12.5 + Theme.MacFont.zoom / 2,
                ink: Theme.textSecondary
            )
            .font(Theme.MacFont.stepTitle).foregroundStyle(Theme.textSecondary)
        case .reads(let ts): Text("Read \(ts.count) files").font(Theme.MacFont.stepTitle).foregroundStyle(Theme.textSecondary)
        case .tool(let t):
            if t.kind == "execute", let cmd = t.commandPreview {
                Text(cmd).font(Theme.MacFont.stepMono).foregroundStyle(Theme.textPrimary)
            } else if ["edit", "delete", "move"].contains(t.kind), let p = t.firstDiff?.path ?? t.locations.first {
                Text((p as NSString).lastPathComponent).font(Theme.MacFont.stepMono).foregroundStyle(Theme.textPrimary)
            } else {
                Text(t.title).font(Theme.MacFont.stepTitle).foregroundStyle(Theme.textPrimary)
            }
        case .subagent(let s): Text(s.displayTitle).font(Theme.MacFont.stepTitle).foregroundStyle(Theme.textPrimary)
        }
    }
    #else
    @ViewBuilder private var title: some View {
        switch row.kind {
        case .thought(let m):
            StreamTextSurface(
                text: thoughtDisplayText(m).trimmingCharacters(in: .whitespacesAndNewlines),
                live: live,
                style: .thought,
                inlineMarkdown: true,
                fontSize: 13,
                ink: Theme.thoughtInk
            )
            .font(.footnote).foregroundStyle(Theme.thoughtInk).italic()
        case .note(let m):
            StreamTextSurface(
                text: m.text.trimmingCharacters(in: .whitespacesAndNewlines),
                live: live,
                style: .chatProse,
                inlineMarkdown: true,
                fontSize: 13,
                ink: Theme.textSecondary
            )
            .font(.footnote).foregroundStyle(Theme.textSecondary)
        case .reads(let ts): Text("Read \(ts.count) files").font(.footnote).foregroundStyle(Theme.textSecondary)
        case .tool(let t):
            if t.kind == "execute", let cmd = t.commandPreview {
                Text(cmd).font(Theme.mono).foregroundStyle(Theme.textPrimary)
            } else if ["edit", "delete", "move"].contains(t.kind), let p = t.firstDiff?.path ?? t.locations.first {
                Text((p as NSString).lastPathComponent).font(Theme.mono).foregroundStyle(Theme.textPrimary)
            } else {
                Text(t.title).font(.footnote).foregroundStyle(Theme.textPrimary)
            }
        case .subagent(let s): Text(s.displayTitle).font(.footnote).foregroundStyle(Theme.textPrimary)
        }
    }
    #endif

    @ViewBuilder private var trailing: some View {
        if case .tool(let t) = row.kind {
            HStack(spacing: 6) {
                if t.firstDiff != nil {
                    Text("+\(t.diffAdds)").foregroundStyle(Theme.success)
                    Text("−\(t.diffDels)").foregroundStyle(Theme.danger)
                }
                if t.autoApproved { Image(systemName: "bolt.fill").font(.system(size: 9)).foregroundStyle(Theme.turbo) }
                if t.status == "failed" { Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(Theme.danger) }
                else if t.status == "in_progress" { ActivitySpinner(size: 11) }
            }
            .font(Theme.monoSmall)
        }
    }

    /// A thought or note opens in place (its title drops the line limit): a second copy below would repeat it.
    private var hasDetail: Bool {
        switch row.kind {
        case .thought, .note, .subagent: return false
        case .reads, .tool: return true
        }
    }

    @ViewBuilder private var detail: some View {
        switch row.kind {
        case .thought, .note, .subagent:
            EmptyView()
        case .reads(let ts):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(ts) { t in ReadDetail(tool: t, openFile: openFile) }
            }
        case .tool(let t):
            VStack(alignment: .leading, spacing: 6) {
                #if os(macOS)
                if t.kind != "execute", let cmd = t.commandPreview { Text(cmd).font(Theme.MacFont.stepMono).foregroundStyle(Theme.textSecondary).textSelection(.enabled) }
                #else
                if t.kind != "execute", let cmd = t.commandPreview { Text(cmd).font(Theme.monoSmall).foregroundStyle(Theme.textSecondary).textSelection(.enabled) }
                #endif
                if let d = t.firstDiff { DiffView(path: d.path, old: d.old, new: d.new, openFile: openFile, maxCollapsedLines: 12) }
                // text and images in the tool's own order (by position: two blocks can be identical)
                let toolLive = live && (t.status == "in_progress" || t.status == "pending" || t.status.isEmpty)
                ForEach(Array(t.content.enumerated()), id: \.offset) { i, c in
                    ToolOutputBlock(content: c, number: i + 1, live: toolLive)
                }
                if t.content.isEmpty, let out = t.rawOutput, !out.pretty.isEmpty { CodeText(text: out.pretty, maxLines: 12, live: toolLive) }
                ForEach(t.locations.prefix(3), id: \.self) { loc in
                    #if os(macOS)
                    Button { openFile(loc) } label: { Label(loc, systemImage: "doc").font(Theme.MacFont.meta).lineLimit(1).truncationMode(.head) }
                        .buttonStyle(.pressable(scale: 1)).foregroundStyle(Theme.accent)
                        .fileMenu(loc)
                    #else
                    Button { openFile(loc) } label: { Label(loc, systemImage: "doc").font(.caption2).lineLimit(1).truncationMode(.head) }
                        .buttonStyle(.pressable(scale: 1)).foregroundStyle(Theme.accent)
                    #endif
                }
            }
        }
    }
}

/// One file of a "Read N files" row: its path, and the images reading it returned (a screenshot).
private struct ReadDetail: View {
    let tool: ToolItem
    var openFile: (String) -> Void

    var body: some View {
        let p = tool.locations.first ?? tool.commandPreview ?? tool.title
        VStack(alignment: .leading, spacing: 4) {
            Button { openFile(p) } label: { Text(p).font(Theme.monoSmall).lineLimit(1).truncationMode(.head) }.buttonStyle(.pressable(scale: 1))
                .fileMenu(tool.locations.first)   // without one the row shows a command or a title, not a path
                .foregroundStyle(Theme.accent)
            ForEach(Array(tool.images.enumerated()), id: \.offset) { i, image in
                TranscriptImage(source: image, number: i + 1)
            }
        }
    }
}

/// A block of an opened tool step's output; diffs are drawn on their own, above.
private struct ToolOutputBlock: View {
    let content: ToolContent
    let number: Int
    var live = false

    var body: some View {
        switch content {
        case .text(let s): CodeText(text: s, maxLines: 12, live: live)
        case .image(let image): TranscriptImage(source: image, number: number)
        case .diff, .terminal: EmptyView()
        }
    }
}

enum ToolIcon {
    static func name(_ kind: String) -> String {
        switch kind {
        case "read": return "doc.text"
        case "edit": return "pencil"
        case "delete": return "trash"
        case "move": return "arrow.right.doc.on.clipboard"
        case "search": return "magnifyingglass"
        case "execute": return "terminal"
        case "think": return "brain"
        case "fetch": return "globe"
        default: return "wrench.and.screwdriver"
        }
    }
}

struct ChecklistView: View {
    let steps: [ChecklistStep]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(steps) { s in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: s.status == "completed" ? "checkmark.circle.fill" : (s.status == "in_progress" ? "smallcircle.filled.circle" : "circle"))
                        #if os(macOS)
                        .font(.system(size: 12.5))
                        #else
                        .font(.footnote)
                        #endif
                        .foregroundStyle(s.status == "in_progress" ? Theme.accent : Theme.textTertiary)
                    #if os(macOS)
                    Text(s.title).font(Theme.MacFont.stepTitle)
                        .fontWeight(s.status == "in_progress" ? .medium : .regular)
                        .foregroundStyle(s.status == "completed" ? Theme.textTertiary : Theme.textPrimary)
                        .strikethrough(s.status == "completed", color: Theme.textTertiary)
                    #else
                    Text(s.title).font(.footnote)
                        .fontWeight(s.status == "in_progress" ? .medium : .regular)
                        .foregroundStyle(s.status == "completed" ? Theme.textTertiary : Theme.textPrimary)
                        .strikethrough(s.status == "completed", color: Theme.textTertiary)
                    #endif
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// "Neon · High · ↑12.4k ↓1.8k · 62 tok/s" under the final answer.
struct StatsLine: View {
    let stats: TurnStats
    @State private var open = false
    #if os(macOS)
    @State private var hovering = false
    #endif
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                Haptics.selection()
                withAnimation(Motion.disclose) { open.toggle() }
            } label: {
                #if os(macOS)
                // AA-contrast ink at rest, a notch darker with a hint of the details under the pointer
                HStack(spacing: 4) {
                    Text(summary).font(Theme.MacFont.stats).lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(open ? 180 : 0))
                        .opacity(hovering || open ? 1 : 0)
                }
                .foregroundStyle(hovering ? Theme.textSecondary : Theme.textTertiary)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .animation(Motion.quick, value: hovering)
                #else
                Text(summary).font(Theme.monoSmall).foregroundStyle(Theme.textTertiary).lineLimit(1)
                #endif
            }
            .buttonStyle(.pressable(scale: 1))
            if open {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                    if let t = stats.ttftMs { GridRow { label("First token"); value(durationText(Double(t) / 1000)) } }
                    if let d = stats.durationMs { GridRow { label("Duration"); value(durationText(Double(d) / 1000)) } }
                    if let t = stats.thoughtTokens { GridRow { label(verbatim: String(localized: "stats.thinking", defaultValue: "Thinking", comment: "Turn statistics row label for thinking tokens")); value(compactNumber(t) + " tok") } }
                    if let c = stats.cachedTokens, c > 0 { GridRow { label("Cached"); value(compactNumber(c) + " tok") } }
                    if let usd = stats.costUsd, usd > 0 { GridRow { label("Est. Cost"); value(UsageFormat.usd(usd)) } }
                    if let r = stats.stopReason { GridRow { label(verbatim: String(localized: "stats.stopReason", defaultValue: "Stop", comment: "Turn statistics row label for stop reason")); value(r) } }
                }
                .padding(.leading, 2)
            }
        }
    }
    private var summary: String {
        var parts: [String] = []
        #if os(macOS)
        if let m = stats.model { parts.append(ModelEffortPopover.conciseModelName(m)) }
        #else
        if let m = stats.model { parts.append(m.replacingOccurrences(of: "Gemini 4 ", with: "").replacingOccurrences(of: "Claude ", with: "")) }
        #endif
        if let e = stats.effort { parts.append(e) }
        var tok = ""
        if let i = stats.inputTokens { tok += "↑" + compactNumber(i) }
        if let o = stats.outputTokens { tok += (tok.isEmpty ? "" : " ") + "↓" + compactNumber(o + (stats.thoughtTokens ?? 0)) }
        if !tok.isEmpty { parts.append(tok) }
        if let t = stats.tokensPerSecond { parts.append(String(format: "%.0f tok/s", t)) }
        return parts.joined(separator: " · ")
    }
    #if os(macOS)
    private func label(_ s: LocalizedStringKey) -> some View { Text(s).font(Theme.MacFont.meta).foregroundStyle(Theme.textTertiary) }
    private func label(verbatim s: String) -> some View { Text(verbatim: s).font(Theme.MacFont.meta).foregroundStyle(Theme.textTertiary) }
    #else
    private func label(_ s: LocalizedStringKey) -> some View { Text(s).font(.caption2).foregroundStyle(Theme.textTertiary) }
    private func label(verbatim s: String) -> some View { Text(verbatim: s).font(.caption2).foregroundStyle(Theme.textTertiary) }
    #endif
    private func value(_ s: String) -> some View { Text(s).font(Theme.monoSmall).foregroundStyle(Theme.textSecondary) }
}
