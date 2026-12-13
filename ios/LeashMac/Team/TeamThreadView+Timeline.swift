import SwiftUI

extension TeamThreadView {
    // MARK: - Content Body (Timeline vs Embedded Live Chat)

    @ViewBuilder func contentBody(_ t: TeamThread, _ b: TeamBoard) -> some View {
        switch mode {
        case .timeline:
            timelineBody(t, b)
        case .session(_, let sid):
            ChatView(store: model.store(for: sid), openSession: { navigation.selection = $0 }, embedded: true)
                .id(sid)
        }
    }

    func timelineBody(_ t: TeamThread, _ b: TeamBoard) -> some View {
        timelineScroll(t, b)
            // files in the timeline open from the holder's computer, relative paths from its conversation's folder
            .environment(\.embedAgent, t.holder ?? t.usual ?? "agy")
            .environment(\.transcriptSession, t.holder.flatMap { t.sessions[$0] })
            // floats over the timeline, laid out in the safe area so it rides just above the dock (as in ChatView)
            .overlay(alignment: .bottom) { jumpButton }
            .safeAreaBar(edge: .bottom, spacing: 0) { dock(t, b) }
    }

    /// Shown while not following the end of the timeline: an interactive glass circle over the reading column.
    var jumpButton: some View {
        ZStack {
            if !timelinePinned {
                Button {
                    timelinePinned = true
                    timelineTick += 1
                } label: {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .frame(width: 34, height: 34)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Scroll to bottom")
                .transition(Motion.pop)
            }
        }
        .padding(.bottom, 10)
        .animation(Motion.quick, value: timelinePinned)
    }

    /// What docks over the timeline's bottom edge, in one glass container: what waits for you here, the hand-over
    /// you are setting up, and the composer.
    func dock(_ t: TeamThread, _ b: TeamBoard) -> some View {
        let prompts = b.prompts.filter { $0.thread == t.id }
        return GlassEffectContainer(spacing: 8) {
            VStack(spacing: 8) {
                if t.approval != nil {
                    TeamApprovalCard(thread: t, board: b, docked: true)
                        .glassEffectID("approval", in: glassNS)
                        .glassEffectTransition(.materialize)
                        .transition(Motion.tray)
                }
                ForEach(prompts) { p in
                    TeamPromptCard(prompt: p, board: b, docked: true)
                        .glassEffectID("prompt." + p.id, in: glassNS)
                        .glassEffectTransition(.materialize)
                        .transition(Motion.tray)
                }
                if !t.merged {
                    if let to = handOverTarget, let target = b.member(to) {
                        inlineHandOverBanner(t, b, target: target)
                            .glassEffectID("handover", in: glassNS)
                            .glassEffectTransition(.materialize)
                            .transition(Motion.tray)
                    }
                    composerCard(t, b)
                }
            }
        }
        .padding(.horizontal, sideMargin)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .frame(maxWidth: Theme.readingWidth)
        .frame(maxWidth: .infinity)
        .animation(Motion.layout, value: prompts.count)
        .animation(Motion.layout, value: t.approval)
        .animation(Motion.layout, value: handOverTarget)
    }

    @ViewBuilder func timelineScroll(_ t: TeamThread, _ b: TeamBoard) -> some View {
        if macNativeTranscript { nativeTimeline(t, b) } else { swiftUITimeline(t, b) }
    }

    /// One row of the timeline: an entry, or the trailing "writing the handoff note" / working line.
    enum TimelineRow: Identifiable {
        case entry(TeamEntry)
        case writing(String)
        case working(String)

        var id: AnyHashable {
            switch self {
            case .entry(let e): return AnyHashable(e.id)
            case .writing: return AnyHashable("timeline.writing")
            case .working: return AnyHashable("timeline.working")
            }
        }
    }

    func timelineRows(_ t: TeamThread) -> [TimelineRow] {
        var rows = t.entries.map(TimelineRow.entry)
        if case .writing(let from, _)? = t.handoff {
            rows.append(.writing(from))
        } else if t.running, let holder = t.holder {
            rows.append(.working(holder))
        }
        return rows
    }

    @ViewBuilder func timelineRow(_ row: TimelineRow, _ t: TeamThread, _ b: TeamBoard, isFirst: Bool) -> some View {
        switch row {
        case .entry(let e): entry(e, b, isFirst: isFirst)
        case .writing(let from): writingRow(from, b)
        case .working(let holder): workingRow(holder, t, b)
        }
    }

    func writingRow(_ from: String, _ b: TeamBoard) -> some View {
        HStack(spacing: 8) {
            AgentIcon(agent: from, size: 16)
            Text("\(b.name(from)) is writing the handoff note…")
                .font(Theme.MacFont.activityDetail)
                .foregroundStyle(Theme.textSecondary)
                .shimmer()
        }
    }

    func workingRow(_ holder: String, _ t: TeamThread, _ b: TeamBoard) -> some View {
        TeamWorkingRow(agent: holder, name: b.name(holder), sessionID: t.sessions[holder]) {
            if let sid = t.sessions[holder] {
                withAnimation(Motion.quick) { mode = .session(agent: holder, sessionId: sid) }
            }
        }
    }

    /// The timeline on the AppKit transcript list (MacTranscriptList), like a conversation: rows measured before they
    /// are placed, the end followed by one continuous glide while the reader is there.
    func nativeTimeline(_ t: TeamThread, _ b: TeamBoard) -> some View {
        let rows = timelineRows(t)
        return GeometryReader { geo in
            MacTranscriptList(
                ids: rows.map(\.id),
                content: { i in
                    // the same row wrapper as a conversation's (ChatView.macRow)
                    AnyView(
                        timelineRow(rows[i], t, b, isFirst: i == 0)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, sideMargin)
                            .frame(maxWidth: Theme.readingWidth)
                            .frame(maxWidth: .infinity)
                            .padding(.bottom, 10)   // the stack's spacing; the last row's is part of the bottom inset
                    )
                },
                pinned: $timelinePinned,
                scrollToEndTick: timelineTick,
                // ⌘= / ⌘- / ⌘0 re-measure every row
                layoutVersion: MacTextScale.shared.step,
                insets: EdgeInsets(top: geo.safeAreaInsets.top + 16, leading: 0, bottom: geo.safeAreaInsets.bottom + 6, trailing: 0)
            )
            .ignoresSafeArea(.container, edges: .vertical)
        }
        // something you wrote takes you to the end even from further up; the rest follows only while you are there
        .onChange(of: t.entries.last?.id) { _, _ in
            if case .you? = t.entries.last?.kind { timelineTick += 1 }
        }
    }

    func swiftUITimeline(_ t: TeamThread, _ b: TeamBoard) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(Array(t.entries.enumerated()), id: \.element.id) { i, e in
                    entry(e, b, isFirst: i == 0)
                        .transition(Motion.sent)
                }
                if case .writing(let from, _)? = t.handoff {
                    writingRow(from, b).transition(Motion.reveal)
                } else if t.running, let holder = t.holder {
                    workingRow(holder, t, b).transition(Motion.reveal)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, sideMargin)
            .padding(.vertical, 16)
            .frame(maxWidth: Theme.readingWidth)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom)
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .onChange(of: t.entries.count) { _, _ in withAnimation(Motion.layout) { position.scrollTo(edge: .bottom) } }
        .onChange(of: t.running) { _, _ in withAnimation(Motion.layout) { position.scrollTo(edge: .bottom) } }
    }

    // MARK: - Timeline Entries

    @ViewBuilder func entry(_ e: TeamEntry, _ b: TeamBoard, isFirst: Bool) -> some View {
        switch e.kind {
        case .you(let text, let files, let imageCount):
            // the same left rail as a conversation: attachments above, the prompt card; turns set apart above
            VStack(alignment: .leading, spacing: 8) {
                if !files.isEmpty || imageCount > 0 {
                    VStack(alignment: .leading, spacing: 6) {
                        if imageCount > 0 { imageBadge(imageCount) }
                        ForEach(files) { FileChip(ref: $0) }
                    }
                }
                if !text.isEmpty { MacPromptCard(text: text) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, isFirst ? 0 : 20)
        case .agent(let who, let text, let work, let note):
            TeamAgentEntry(who: who, name: b.name(who), at: e.at, text: text, work: work, note: note)
        case .handoff(let from, let to, let question):
            handoffBridge(from: from, to: to, badge: from == nil ? String(localized: "Assigned") : String(localized: "Handed Over"), question: question, at: e.at, board: b)
        case .passed(let from, let to, let question):
            handoffBridge(from: from, to: to, badge: from == to ? String(localized: "Fresh Context") : String(localized: "Auto Relay"), question: question, at: e.at, board: b)
        case .restart(let who, let question):
            handoffBridge(from: who, to: who, badge: String(localized: "New Conversation"), question: question, at: e.at, board: b)
        case .round(let n, let text):
            HStack(spacing: 10) {
                Text("↻ Round \(n)")
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(n >= 3 ? Theme.attention : Theme.textSecondary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background((n >= 3 ? Theme.attention : Theme.textTertiary).opacity(0.14), in: .capsule)
                Text(verbatim: text)
                    .font(Theme.MacFont.activityDetail)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous)
                    .strokeBorder(n >= 3 ? Theme.attention.opacity(0.5) : Theme.macSunkenBorder)
            }
        case .problem(let text):
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(Theme.MacFont.activityDetail)
                .foregroundStyle(Theme.danger)
        case .event(let who, let text):
            HStack(spacing: 6) {
                if let who { AgentIcon(agent: who, size: 13) } else { Image(systemName: "person.fill").font(.system(size: 11)) }
                Text(verbatim: text).font(Theme.MacFont.activityDetail)
                Text(e.at, format: .dateTime.hour().minute()).font(Theme.MacFont.meta).foregroundStyle(Theme.textTertiary)
            }
            .foregroundStyle(Theme.textSecondary)
        }
    }

    /// Pictures sent with a message: the timeline keeps how many, not the pictures.
    func imageBadge(_ n: Int) -> some View {
        Label {
            if n == 1 { Text("1 image") } else { Text("\(n) images") }
        } icon: {
            Image(systemName: "photo")
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.macSunkenBorder, lineWidth: 1))
    }

    /// Dual-brand gradient bridge card visualizing a baton hand-over between two agents.
    func handoffBridge(from: String?, to: String, badge: String, question: String, at: Date, board b: TeamBoard) -> some View {
        let leftColor = from.map { AgentAura.color(for: $0) } ?? Theme.accent
        let rightColor = AgentAura.color(for: to)
        let grad = LinearGradient(colors: [leftColor, rightColor], startPoint: .leading, endPoint: .trailing)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let from {
                    HStack(spacing: 4) {
                        AgentIcon(agent: from, size: 14)
                        Text(verbatim: b.name(from))
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .padding(.horizontal, 7).padding(.vertical, 2.5)
                    .background(leftColor.opacity(0.14), in: .capsule)
                }
                HStack(spacing: 4) {
                    Rectangle().fill(grad).frame(height: 1.5).frame(maxWidth: 28)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(rightColor)
                }
                HStack(spacing: 4) {
                    AgentIcon(agent: to, size: 14)
                    Text(verbatim: b.name(to))
                        .font(.system(size: 12, weight: .semibold))
                }
                .padding(.horizontal, 7).padding(.vertical, 2.5)
                .background(rightColor.opacity(0.16), in: .capsule)

                Text(verbatim: badge)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                Spacer(minLength: 4)
                Text(at, format: .dateTime.hour().minute())
                    .font(Theme.MacFont.meta)
                    .foregroundStyle(Theme.textTertiary)
            }
            if !question.isEmpty {
                Text(verbatim: question)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 2)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background {
            RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [leftColor.opacity(0.08), rightColor.opacity(0.08)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
        }
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                .strokeBorder(grad.opacity(0.4), lineWidth: 1)
        }
    }
}
