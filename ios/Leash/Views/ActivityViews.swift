import SwiftUI

/// One collapsible row per agent turn: sculpted Orbit telemetry pill while live, calming into a quiet summary line when done.
struct ActivityRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    let group: ActivityGroup
    let store: ChatStore
    var blocked = false
    var turnStartedAt: Date?
    var openFile: (String) -> Void

    /// The glyph column and the gap after it — shared across live header, live segment beacon, and finished summary.
    #if os(macOS)
    private static let glyphColumn: CGFloat = 18
    private static let liveMatrixSize: CGFloat = 16
    #else
    private static let glyphColumn: CGFloat = 18
    private static let liveMatrixSize: CGFloat = 17
    #endif
    private static let glyphSpacing: CGFloat = 8

    /// A finished turn on the Mac is one line: "✓ Worked for 22s · ran 1 command ⌄".
    private var inlineSummary: Bool {
        #if os(macOS)
        return !group.live
        #else
        return false
        #endif
    }

    private var expanded: Bool { store.expandedGroups.contains(group.id) }
    private var hasSteps: Bool { group.hasVisibleSteps }
    private var hasExpandableSteps: Bool { !group.visibleTools.isEmpty || !group.subagents.isEmpty || (group.answerFollows && hasSteps) }
    private var canExpand: Bool { !group.live || hasExpandableSteps || expanded }
    private var isPureThinking: Bool { group.live && !blocked && !hasSteps && !group.answerFollows }
    private var showChecklist: Bool { store.isChecklistExpanded(groupID: group.id, live: group.live) }
    /// Finished turns show their summary sub-line on iOS; live turns carry their primary status inside the Orbit pill.
    private var showsSubLine: Bool { !group.live }

    var body: some View {
        let checklist = group.visibleChecklist
        let completedCount = checklist.reduce(0) { $0 + ($1.status == "completed" ? 1 : 0) }
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                if group.live {
                    liveHeaderButton
                        .transition(Motion.swap)
                    Spacer(minLength: 4)
                } else {
                    doneHeaderButton
                        .transition(doneTransition)
                }

                if !checklist.isEmpty {
                    checklistButton(checklist, completedCount: completedCount)
                }
            }

            if showChecklist && !checklist.isEmpty {
                ChecklistView(steps: checklist).padding(.leading, Self.glyphColumn + Self.glyphSpacing)
                    .transition(Motion.reveal)
            }

            if expanded {
                StepList(rows: StepRowModel.build(group.steps), live: group.live, store: store,
                         translateThoughts: store.isGeminiTurn(group), openFile: openFile)
                    .padding(.leading, 8)
                    .transition(Motion.reveal)
            }
        }
        .padding(.vertical, 2)
        .animation(Motion.quick, value: group.live)
        .animation(Motion.quick, value: blocked)
        .animation(Motion.quick, value: hasSteps)
        .animation(Motion.quick, value: group.liveAction)
        .animation(Motion.disclose, value: checklist.isEmpty)
        .animation(Motion.quick, value: completedCount)
        .haptic(.increase, trigger: completedCount) { old, new in group.live && new > old }
    }

    private var liveHeaderButton: some View {
        Button {
            guard canExpand else { return }
            Haptics.selection()
            withAnimation(Motion.disclose) {
                if expanded { store.expandedGroups.remove(group.id) } else { store.expandedGroups.insert(group.id) }
            }
        } label: {
            HStack(alignment: .center, spacing: Self.glyphSpacing) {
                ZStack {
                    if blocked {
                        Image(systemName: "hand.raised.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.attention)
                            .symbolEffect(.pulse, options: .repeating)
                            .transition(Motion.pop)
                    } else {
                        LiveDots(size: Self.liveMatrixSize)
                            .transition(Motion.swap)
                    }
                }
                .frame(width: Self.glyphColumn, height: Self.glyphColumn)

                HStack(alignment: .center, spacing: 6) {
                    liveLabel
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let start = turnStartedAt {
                        Text(verbatim: "·")
                            .foregroundStyle(Theme.textTertiary.opacity(0.75))
                        liveTimer(since: start)
                    }

                    if hasExpandableSteps || expanded {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Theme.textTertiary)
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                            .transition(Motion.pop)
                    }
                }
            }
            #if os(macOS)
            .padding(.vertical, 4).padding(.horizontal, 6)
            .macHover(cornerRadius: 6)
            .padding(.horizontal, -6)
            #else
            .padding(.vertical, 2)
            #endif
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable(scale: 1))
        .allowsHitTesting(canExpand)
    }

    @ViewBuilder private var liveLabel: some View {
        let ink = blocked ? Theme.attention : Theme.textPrimary.opacity(scheme == .dark ? 0.68 : 0.70)
        Group {
            if blocked {
                Text("Waiting for your approval")
            } else if isPureThinking {
                ZStack(alignment: .leading) {
                    Text(group.liveAction).id(group.liveAction).transition(Motion.swap)
                }
            } else {
                Text("Working")
            }
        }
        #if os(macOS)
        .font(Theme.MacFont.activityHeader)
        #else
        .font(.subheadline.weight(.medium))
        #endif
        .foregroundStyle(ink)
        .shimmer(!blocked, leadingInset: 30)
    }

    @ViewBuilder private func liveTimer(since start: Date) -> some View {
        #if os(iOS)
        if IOSPowerPolicy.shared.isActive {
            TimelineView(.periodic(from: .now, by: 1)) { tl in
                let secs = tl.date.timeIntervalSince(start).rounded()
                Text(durationText(secs))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                    .contentTransition(.numericText(countsDown: false))
                    .animation(Motion.quick, value: secs)
            }
        } else {
            Text(durationText(Date().timeIntervalSince(start).rounded()))
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
        }
        #else
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let secs = tl.date.timeIntervalSince(start).rounded()
            Text(durationText(secs))
                .font(Theme.MacFont.meta.monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
                .contentTransition(.numericText(countsDown: false))
                .animation(Motion.quick, value: secs)
        }
        #endif
    }

    private var doneHeaderButton: some View {
        Button {
            Haptics.selection()
            withAnimation(Motion.disclose) {
                if expanded { store.expandedGroups.remove(group.id) } else { store.expandedGroups.insert(group.id) }
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: Self.glyphSpacing) {
                doneGlyph.frame(width: Self.glyphColumn)
                VStack(alignment: .leading, spacing: 3) {
                    #if os(macOS)
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        doneText
                            .font(Theme.MacFont.activityHeader)
                            .foregroundStyle(Theme.textSecondary)
                            .layoutPriority(1)
                        if inlineSummary && !group.summary.isEmpty {
                            Text(verbatim: "·").foregroundStyle(Theme.textTertiary)
                            Text(group.summary)
                                .foregroundStyle(Theme.textTertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .transition(Motion.swap)
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.textTertiary)
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                    }
                    .font(Theme.MacFont.activityDetail)
                    #else
                    HStack(spacing: 4) {
                        doneText
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Theme.textSecondary)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Theme.textTertiary)
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                    }
                    #endif
                    if showsSubLine && !inlineSummary {
                        subLine
                            #if os(macOS)
                            .font(Theme.MacFont.activityDetail)
                            #else
                            .font(.footnote)
                            #endif
                            .foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .transition(Motion.swap)
                    }
                }
                Spacer(minLength: 6)
            }
            #if os(macOS)
            // one hoverable line, its glyph still flush with the reading rail
            .padding(.vertical, 4).padding(.horizontal, 6)
            .macHover(cornerRadius: 6)
            .padding(.horizontal, -6)
            #endif
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable(scale: 1))
    }

    private func checklistButton(_ checklist: [ChecklistStep], completedCount: Int) -> some View {
        Button {
            Haptics.selection()
            withAnimation(Motion.disclose) { store.toggleChecklist(groupID: group.id, live: group.live) }
        } label: {
            HStack(spacing: 5) {
                RingGauge(fraction: Double(completedCount) / Double(max(1, checklist.count)), size: 13, lineWidth: 1.8, tint: group.live ? Theme.accent : Theme.textTertiary)
                Text("\(completedCount)/\(checklist.count) steps")
                    #if os(macOS)
                    .font(Theme.MacFont.meta.monospacedDigit())
                    #else
                    .font(.footnote.monospacedDigit())
                    #endif
                    .contentTransition(.numericText())
                    .foregroundStyle(Theme.textSecondary)
            }
            #if os(macOS)
            .padding(.vertical, 4)
            #else
            .padding(.vertical, 2)
            #endif
        }
        .buttonStyle(.pressable)
    }

    private var doneGlyph: some View {
        Image(systemName: glyphName)
            .font(glyphFont)
            .foregroundStyle(glyphColor)
            .contentTransition(glyphSwap)
            .accessibilityLabel(glyphLabel ?? Text(verbatim: ""))
            .accessibilityHidden(glyphLabel == nil)
    }

    /// The header already says working / worked; only failure and a stop need saying.
    private var glyphLabel: Text? {
        if group.live { return nil }
        if group.failedCount > 0 { return Text("Failed") }
        if group.stats?.stopReason == "cancelled" { return Text("Stopped") }
        return nil
    }

    private var glyphName: String {
        if group.failedCount > 0 { return "exclamationmark.circle" }
        if group.stats?.stopReason == "cancelled" { return "stop.circle" }
        return "checkmark.circle"
    }

    private var glyphColor: Color {
        group.failedCount > 0 ? Theme.attention : Theme.textTertiary
    }

    #if os(macOS)
    private var glyphFont: Font { .system(size: 13) }
    #else
    private var glyphFont: Font { .footnote }
    #endif

    private var glyphSwap: ContentTransition { reduceMotion ? .opacity : .symbolEffect(.replace) }

    /// Working → done is one calm swap: the live pill blurs away, then the summary resolves in a beat later.
    private var doneTransition: AnyTransition {
        .asymmetric(insertion: Motion.swap.animation(Motion.quick.delay(0.12)), removal: Motion.swap)
    }

    @ViewBuilder private var doneText: some View {
        if let ms = group.stats?.durationMs {
            Text("Worked for \(durationText(Double(ms) / 1000))") + (group.failedCount > 0 ? Text(" · \(group.failedCount) failed") : Text(verbatim: ""))
        } else {
            if group.visibleTools.count == 1 { Text("1 step") } else { Text("\(group.visibleTools.count) steps") }
        }
    }

    /// Summary line under finished iOS headers.
    private var subLine: some View {
        let line: String = group.summary.isEmpty ? " " : group.summary + "  ›"
        return ZStack(alignment: .leading) {
            Text(line).id(line).transition(Motion.swap)
        }
        .foregroundStyle(Theme.textTertiary)
        .animation(Motion.quick, value: line)
    }
}

/// One collapsible run of tools/subagents between thoughts or agent messages: "✓ Used 2 tools ⌄" once done,
/// or the live action with a breathing Orbit beacon while running.
struct SegmentRow: View {
    let segment: StepSegment
    let store: ChatStore
    var blocked = false                  // an approval waits: the header says so, this line holds still
    var openFile: (String) -> Void

    private static let glyphColumn: CGFloat = 18
    private static let glyphSpacing: CGFloat = 8
    private var open: Bool { store.expandedGroups.contains(segment.id) }

    var body: some View {
        let rows = StepRowModel.build(segment.steps)
        let active = segment.liveLine != nil
        let failed = segment.failedCount
        let line = segment.liveLine ?? segment.summary
        VStack(alignment: .leading, spacing: 6) {
            Button {
                Haptics.selection()
                withAnimation(Motion.disclose) {
                    if open { store.expandedGroups.remove(segment.id) } else { store.expandedGroups.insert(segment.id) }
                }
            } label: {
                HStack(alignment: .center, spacing: Self.glyphSpacing) {
                    leadingGlyph(active: active, failed: failed)
                        .frame(width: Self.glyphColumn)
                    HStack(alignment: .center, spacing: 5) {
                        if active {
                            // the active line cross-fades as the agent moves to its next action
                            ZStack(alignment: .leading) {
                                Text(line).id(line).transition(Motion.swap)
                            }
                            #if os(macOS)
                            .font(Theme.MacFont.activityDetail)
                            #else
                            .font(.footnote)
                            #endif
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .shimmer(!blocked, leadingInset: 26)
                        } else {
                            Text("\(segment.summary)\(failed > 0 ? String(localized: " · \(failed) failed") : "")")
                                #if os(macOS)
                                .font(Theme.MacFont.activityHeader)
                                #else
                                .font(.footnote.weight(.medium))
                                #endif
                                .foregroundStyle(Theme.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if !rows.isEmpty {
                            Image(systemName: "chevron.down")
                                #if os(macOS)
                                .font(.system(size: 10, weight: .semibold))
                                #else
                                .font(.caption2.weight(.semibold))
                                #endif
                                .foregroundStyle(Theme.textTertiary)
                                .rotationEffect(.degrees(open ? 180 : 0))
                        }
                    }
                    Spacer(minLength: 6)
                }
                #if os(macOS)
                .padding(.vertical, 4).padding(.horizontal, 6)
                .macHover(cornerRadius: 6)
                .padding(.horizontal, -6)
                #else
                .frame(minHeight: 24)
                #endif
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable(scale: 1))
            .disabled(rows.isEmpty)

            if open && !rows.isEmpty {
                StepList(rows: rows, live: active, store: store, translateThoughts: store.isGemini, openFile: openFile)
                    .padding(.leading, 8)
                    .transition(Motion.reveal)
            }
        }
        .animation(Motion.quick, value: line)
        .animation(Motion.quick, value: active)
    }

    @ViewBuilder private func leadingGlyph(active: Bool, failed: Int) -> some View {
        if active && !blocked {
            OrbitLiveBeacon(size: 4.5)
                .transition(Motion.pop)
        } else if active {
            Circle()
                .fill(Theme.attention.opacity(0.75))
                .frame(width: 5, height: 5)
        } else {
            Image(systemName: failed > 0 ? "exclamationmark.circle" : "checkmark.circle")
                #if os(macOS)
                .font(.system(size: 13))
                #else
                .font(.footnote)
                #endif
                .foregroundStyle(failed > 0 ? Theme.attention : Theme.textTertiary)
        }
    }
}

/// An agent thought lifted directly into the transcript timeline so reasoning and progress notes stay visible
/// between collapsed tool runs without needing to expand a disclosure group.
struct ThoughtRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: MessageItem
    var live = false
    var translateToChinese = false
    var openFile: (String) -> Void = { _ in }

    private static let glyphColumn: CGFloat = 18
    private static let glyphSpacing: CGFloat = 8

    var body: some View {
        let translator = ThoughtTranslator.shared
        let shouldTranslate = translateToChinese && translator.enabled
        let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayed = shouldTranslate ? (item.translatedText ?? trimmed) : trimmed
        let translating = shouldTranslate && (item.isTranslating || (translator.isPreparingDownload && !live && item.translatedText == nil && ThoughtTranslator.needsEnglishToChinese(trimmed)))
        let hasAttachments = !item.images.isEmpty || !item.files.isEmpty
        if !displayed.isEmpty || hasAttachments {
            #if os(macOS)
            let fontSize: CGFloat = 13 + Theme.MacFont.zoom / 2
            let lineSpacing: CGFloat = 4
            #else
            let fontSize: CGFloat = 14
            let lineSpacing: CGFloat = 3
            #endif
            HStack(alignment: .firstTextBaseline, spacing: Self.glyphSpacing) {
                Image(systemName: "brain")
                    #if os(macOS)
                    .font(.system(size: 12.5))
                    #else
                    .font(.footnote)
                    #endif
                    .foregroundStyle((live || translating) ? Theme.accent.opacity(0.85) : Theme.thoughtInk.opacity(0.72))
                    .symbolEffect(.pulse, options: .repeating, isActive: (live || translating) && !reduceMotion)
                    .frame(width: Self.glyphColumn)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 6) {
                    if !displayed.isEmpty {
                        Text(MarkdownView.inline(displayed, size: fontSize))
                            .font(.system(size: fontSize))
                            .italic()
                            .lineSpacing(lineSpacing)
                            .foregroundStyle(translating ? Theme.thoughtInk.opacity(0.78) : Theme.thoughtInk)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .environment(\.openURL, OpenURLAction { url in
                                guard let path = MarkdownImages.localPath(of: url) else { return .systemAction }
                                openFile(path)
                                return .handled
                            })
                            .messageMenu(displayed)
                    }
                    if translating {
                        HStack(spacing: 5) {
                            ActivitySpinner(size: 11, color: Theme.textTertiary)
                            Text(translator.isPreparingDownload ? "正在下载本地翻译语言包…" : "正在翻译…")
                                #if os(macOS)
                                .font(Theme.MacFont.meta)
                                #else
                                .font(.caption)
                                #endif
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .transition(.opacity)
                    }
                    if hasAttachments {
                        MessageAttachments(images: item.images, files: item.files)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(Motion.quick, value: translating)
            }
            .padding(.vertical, 3)
            .task(id: "\(item.id.uuidString)|\(live)|\(shouldTranslate)|\(translator.readinessVersion)") {
                if shouldTranslate && !live {
                    translator.translateIfNeeded(item, live: false)
                }
            }
        }
    }
}

/// The rail of steps under an opened turn or run; a long list shows its first and last steps until asked for all.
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
                if m.role == .thought && !m.hasVisibleContent { continue }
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
        let displayed = shouldTranslate ? (m.translatedText ?? m.text) : m.text
        let translating = shouldTranslate && (m.isTranslating || (translator.isPreparingDownload && !live && m.translatedText == nil && ThoughtTranslator.needsEnglishToChinese(m.text)))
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
            if shouldTranslate && !live {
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
        if translateThoughts && ThoughtTranslator.shared.enabled {
            return m.translatedText ?? m.text
        }
        return m.text
    }

    #if os(macOS)
    @ViewBuilder private var title: some View {
        switch row.kind {
        case .thought(let m): Text(Self.inline(thoughtDisplayText(m))).font(Theme.MacFont.stepTitle).foregroundStyle(Theme.thoughtInk).italic()
        case .note(let m): Text(Self.inline(m.text)).font(Theme.MacFont.stepTitle).foregroundStyle(Theme.textSecondary)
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
        case .thought(let m): Text(Self.inline(thoughtDisplayText(m))).font(.footnote).foregroundStyle(Theme.thoughtInk).italic()
        case .note(let m): Text(Self.inline(m.text)).font(.footnote).foregroundStyle(Theme.textSecondary)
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

    /// Inline markdown only (bold, code, links), backed by MarkdownView's LRU cache.
    private static func inline(_ s: String) -> AttributedString {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return AttributedString() }
        return MarkdownView.inline(t, size: 13)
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
                ForEach(Array(t.content.enumerated()), id: \.offset) { i, c in
                    ToolOutputBlock(content: c, number: i + 1)
                }
                if t.content.isEmpty, let out = t.rawOutput, !out.pretty.isEmpty { CodeText(text: out.pretty, maxLines: 12) }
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

    var body: some View {
        switch content {
        case .text(let s): CodeText(text: s, maxLines: 12)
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
                        .foregroundStyle(s.status == "completed" ? Theme.textTertiary : Theme.textPrimary)
                        .strikethrough(s.status == "completed", color: Theme.textTertiary)
                    #else
                    Text(s.title).font(.footnote)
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
                    if let t = stats.thoughtTokens { GridRow { label("Thinking"); value(compactNumber(t) + " tok") } }
                    if let c = stats.cachedTokens, c > 0 { GridRow { label("Cached"); value(compactNumber(c) + " tok") } }
                    if let r = stats.stopReason { GridRow { label("Stop"); value(r) } }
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
    #else
    private func label(_ s: LocalizedStringKey) -> some View { Text(s).font(.caption2).foregroundStyle(Theme.textTertiary) }
    #endif
    private func value(_ s: String) -> some View { Text(s).font(Theme.monoSmall).foregroundStyle(Theme.textSecondary) }
}
