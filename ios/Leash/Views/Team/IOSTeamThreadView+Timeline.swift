#if os(iOS)
import SwiftUI

extension IOSTeamThreadView {
    // MARK: Content

    @ViewBuilder func content(_ t: TeamThread, _ b: TeamBoard) -> some View {
        switch mode {
        case .timeline:
            timeline(t, b)
                // files in the timeline open from the holder's computer, relative paths from its conversation's folder
                .environment(\.embedAgent, t.holder ?? t.usual ?? "agy")
                .environment(\.transcriptSession, t.holder.flatMap { t.sessions[$0] })
                .overlay(alignment: .bottomTrailing) { jumpButton(running: t.running) }
                .safeAreaBar(edge: .bottom, spacing: 0) {
                    IOSTeamThreadDock(
                        thread: t,
                        board: b,
                        voiceOwner: voiceOwner,
                        composer: composer,
                        actionError: $actionError,
                        onOpenSessionMode: { agent, sid in
                            withAnimation(Motion.quick) { mode = .session(agent: agent, sessionId: sid) }
                        },
                        onReopen: { act { try await team.reopen(t.id); Haptics.selection() } },
                        onSent: { pinned = true }
                    )
                }
        case .session(_, let sid):
            ChatView(store: model.store(for: sid), openSession: openSession, embedded: true)
                .id(sid)
        }
    }

    enum Row: Identifiable {
        case entry(TeamEntry)
        case writing(String)
        case working(String)

        var id: String {
            switch self {
            case .entry(let e): e.id
            case .writing: "timeline.writing"
            case .working: "timeline.working"
            }
        }
    }

    func rows(_ t: TeamThread) -> [Row] {
        var r = t.entries.map(Row.entry)
        if case .writing(let from, _)? = t.handoff { r.append(.writing(from)) }
        else if t.running, let h = t.holder { r.append(.working(h)) }
        return r
    }

    func timeline(_ t: TeamThread, _ b: TeamBoard) -> some View {
        let list = rows(t)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if list.isEmpty {
                    ContentUnavailableView("Nothing Here Yet", systemImage: "text.bubble",
                                           description: Text("Messages, hand-overs and the agents’ answers show here."))
                        .padding(.top, 40)
                }
                ForEach(list) { row in
                    Group {
                        switch row {
                        case .entry(let e): entry(e, b)
                        case .writing(let from): writingRow(from, t, b)
                        case .working(let h): workingCard(h, t, b)
                        }
                    }
                    .transition(Motion.sent)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .onScrollGeometryChange(for: Bool.self) { g in
            // contentOffset is UIKit's (−top inset at the top) and containerSize excludes both insets (as ChatView)
            g.contentOffset.y + g.contentInsets.top + g.containerSize.height >= g.contentSize.height - 48
        } action: { _, atEnd in
            if pinned != atEnd { pinned = atEnd }
        }
        .onChange(of: list.last?.id) { _, _ in
            // something you wrote takes you to the end even from further up; the rest follows only while you are there
            let mine: Bool = { if case .you? = t.entries.last?.kind { return true }; return false }()
            if pinned || mine { withAnimation(Motion.layout) { position.scrollTo(edge: .bottom) } }
        }
    }

    func jumpButton(running: Bool) -> some View {
        ZStack {
            if !pinned {
                Button {
                    Haptics.impact(.light, intensity: 0.7)
                    withAnimation(Motion.layout) { position.scrollTo(edge: .bottom) }
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "arrow.down")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .frame(width: 40, height: 40)
                        if running {
                            Circle()
                                .fill(Theme.running)
                                .frame(width: 8, height: 8)
                                .overlay(Circle().stroke(Theme.bgBase, lineWidth: 1.5))
                                .offset(x: -5, y: 5)
                                .transition(Motion.pop)
                        }
                    }
                    .contentShape(Circle())
                }
                .buttonStyle(.pressable)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Scroll to bottom")
                .transition(Motion.pop)
            }
        }
        .padding(.trailing, 16)
        .padding(.bottom, 10)
        .animation(Motion.quick, value: pinned)
    }

    // MARK: Entries

    static let bubble = UnevenRoundedRectangle(topLeadingRadius: Theme.Radius.bubble, bottomLeadingRadius: Theme.Radius.bubble,
                                                       bottomTrailingRadius: Theme.Radius.bubbleTail, topTrailingRadius: Theme.Radius.bubble, style: .continuous)

    @ViewBuilder func entry(_ e: TeamEntry, _ b: TeamBoard) -> some View {
        switch e.kind {
        case .you(let text, let files, let imageCount):
            VStack(alignment: .trailing, spacing: 6) {
                if imageCount > 0 {
                    Label {
                        if imageCount == 1 { Text("1 image") } else { Text("\(imageCount) images") }
                    } icon: {
                        Image(systemName: "photo")
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Theme.bgSunken, in: .capsule)
                }
                ForEach(files) { FileChip(ref: $0) }
                if !text.isEmpty {
                    HStack {
                        Spacer(minLength: 48)
                        Text(verbatim: text)
                            .font(.system(size: Theme.readingSize))
                            .lineSpacing(3)
                            .foregroundStyle(Theme.textPrimary)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(Theme.accent.opacity(0.16), in: Self.bubble)
                            .messageMenu(text)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.top, 6)
        case .agent(let who, let text, let work, let note):
            agentEntry(who: who, name: b.name(who), at: e.at, text: text, work: work, note: note)
        case .handoff(let from, let to, let question):
            bridge(from: from, to: to, badge: from == nil ? String(localized: "Assigned") : String(localized: "Handed Over"), question: question, at: e.at, b)
        case .passed(let from, let to, let question):
            bridge(from: from, to: to, badge: from == to ? String(localized: "Fresh Context") : String(localized: "Auto Relay"), question: question, at: e.at, b)
        case .restart(let who, let question):
            bridge(from: who, to: who, badge: String(localized: "New Conversation"), question: question, at: e.at, b)
        case .round(let n, let text):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("↻ Round \(n)")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(n >= 3 ? Theme.attention : Theme.textSecondary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background((n >= 3 ? Theme.attention : Theme.textTertiary).opacity(0.14), in: .capsule)
                Text(verbatim: text)
                    .font(.subheadline)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous)
                    .strokeBorder(n >= 3 ? Theme.attention.opacity(0.5) : Theme.hairline)
            }
        case .problem(let text):
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(Theme.danger)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.danger.opacity(0.10), in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
        case .event(let who, let text):
            HStack(spacing: 6) {
                if let who { AgentIcon(agent: who, size: 13) } else { Image(systemName: "person.fill").font(.caption2) }
                Text(verbatim: text).font(.footnote)
                Text(e.at, format: .dateTime.hour().minute()).font(.caption2).foregroundStyle(Theme.textTertiary)
            }
            .foregroundStyle(Theme.textSecondary)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    func agentEntry(who: String, name: String, at: Date, text: String, work: String?, note: Bool) -> some View {
        let tint = Theme.agentTint(for: who)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                AgentIcon(agent: who, size: 16)
                Text(verbatim: name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                if note {
                    Label("Handoff note", systemImage: "doc.text.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(tint.opacity(0.14), in: .capsule)
                }
                Spacer(minLength: 0)
                Text(at, format: .dateTime.hour().minute()).font(.caption2).foregroundStyle(Theme.textTertiary)
            }
            MarkdownView(text: text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(note ? 14 : 0)
                .padding(.leading, note ? 4 : 0)
                .background {
                    if note {
                        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        shape.fill(Theme.bgRaised)
                            .overlay(alignment: .leading) {
                                Capsule().fill(tint).frame(width: 3).padding(.vertical, 10).padding(.leading, 5)
                            }
                            .overlay { shape.strokeBorder(tint.opacity(0.3), lineWidth: 1) }
                    }
                }
                .messageMenu(text, markdown: true)
            if let work {
                Label(work, systemImage: "wrench.and.screwdriver")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
    }

    /// A baton passed between two agents (or to a new conversation of the same one): both tints, quietly.
    func bridge(from: String?, to: String, badge: String, question: String, at: Date, _ b: TeamBoard) -> some View {
        let left = from.map { Theme.agentTint(for: $0) } ?? Theme.accent
        let right = Theme.agentTint(for: to)
        let line = LinearGradient(colors: [left, right], startPoint: .leading, endPoint: .trailing)
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if let from {
                    AgentIcon(agent: from, size: 14)
                        .padding(5)
                        .background(left.opacity(0.14), in: .circle)
                        .accessibilityLabel(Text(verbatim: b.name(from)))
                    Capsule().fill(line).frame(width: 22, height: 1.5)
                    Image(systemName: "arrow.right").font(.caption2.weight(.bold)).foregroundStyle(right)
                }
                HStack(spacing: 4) {
                    AgentIcon(agent: to, size: 14)
                    Text(verbatim: b.name(to)).font(.footnote.weight(.semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                }
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(right.opacity(0.14), in: .capsule)
                Text(verbatim: badge).font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
                Spacer(minLength: 4)
                Text(at, format: .dateTime.hour().minute()).font(.caption2).foregroundStyle(Theme.textTertiary)
            }
            if !question.isEmpty {
                Text(verbatim: question)
                    .font(.subheadline)
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(LinearGradient(colors: [left.opacity(0.07), right.opacity(0.07)], startPoint: .leading, endPoint: .trailing), in: shape)
        .overlay { shape.strokeBorder(line.opacity(0.35), lineWidth: 1) }
    }

    func writingRow(_ from: String, _ t: TeamThread, _ b: TeamBoard) -> some View {
        HStack(spacing: 8) {
            AgentIcon(agent: from, size: 16)
            Text("\(b.name(from)) is writing the handoff note…")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
                .shimmer()
            Spacer(minLength: 4)
            Button("Stop") { act { try await team.cancelHandOver(t.id) } }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.danger)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .buttonStyle(.pressable)
        }
    }

    func workingCard(_ holder: String, _ t: TeamThread, _ b: TeamBoard) -> some View {
        IOSTeamWorkingCard(agent: holder, name: b.name(holder), sessionID: team.isSample ? nil : t.sessions[holder]) {
            if let sid = t.sessions[holder], !team.isSample {
                Haptics.selection()
                withAnimation(Motion.quick) { mode = .session(agent: holder, sessionId: sid) }
            }
        }
    }

    func beginHandOver(to agent: String, _ t: TeamThread, _ b: TeamBoard) {
        Haptics.selection()
        withAnimation(Motion.layout) {
            mode = .timeline
            composer.handOverTarget = agent
            composer.handOverNeedsFolder = false
            composer.handOverError = nil
            composer.handOverFolder = b.member(agent)?.home ?? ""
            if composer.draft.isEmpty, let ask = t.ask { composer.draft = ask }
        }
        composer.focusTick += 1
    }

    /// Runs an action on the bridge; a refusal stays above the composer (or the done bar) until dismissed.
    func act(_ work: @escaping () async throws -> Void) {
        actionError = nil
        Task {
            do { try await work() } catch { withAnimation(Motion.layout) { actionError = error.localizedDescription }; Haptics.error() }
        }
    }
}

#endif
