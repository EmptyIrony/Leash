import SwiftUI

extension TeamView {
    // MARK: - Active Mission Deck (replaces empty swimlanes with focused instrument cards)

    func orderedThreads(_ b: TeamBoard) -> [TeamThread] {
        let now = Date()
        let active = b.open.filter { t in
            guard let f = filterAgent else { return true }
            return t.holder == f || t.participants.contains(f)
        }
        return active.sorted { a, c in
            let aUrgent = a.approval != nil || a.waiting || a.flag(now: now) != nil
            let cUrgent = c.approval != nil || c.waiting || c.flag(now: now) != nil
            if aUrgent != cUrgent { return aUrgent }
            if a.running != c.running { return a.running }
            if (a.handoff != nil) != (c.handoff != nil) { return a.handoff != nil }
            return a.heldSince > c.heldSince
        }
    }

    @ViewBuilder func missionDeck(_ b: TeamBoard) -> some View {
        let items = orderedThreads(b)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(filterAgent.map { String(localized: "Threads with \(b.name($0))") } ?? String(localized: "Active Missions"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.textSecondary)
                Text("\(items.count)")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Theme.bgSunken, in: .capsule)
                Spacer()
                if filterAgent != nil {
                    Button("Show All") { withAnimation(Motion.quick) { filterAgent = nil } }
                        .buttonStyle(.borderless)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.accent)
                }
            }
            .padding(.horizontal, 2)

            if items.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: filterAgent == nil ? "sparkles" : "line.3.horizontal.decrease.circle")
                        .font(.title2)
                        .foregroundStyle(Theme.textTertiary)
                    Text(filterAgent == nil ? "All agents are standing by" : "No active threads for \(b.name(filterAgent))")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Theme.textSecondary)
                    HStack(spacing: 10) {
                        if filterAgent != nil {
                            Button("Show All") { withAnimation(Motion.quick) { filterAgent = nil } }
                                .buttonStyle(.glass)
                        }
                        Button("New Thread…") { openNewThread(agent: filterAgent) }
                            .buttonStyle(.glassProminent)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 44)
                .background(Theme.bgSunken.opacity(0.45), in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        .strokeBorder(Theme.hairline, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                }
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 340, maximum: 540), spacing: 14, alignment: .top)],
                    alignment: .leading,
                    spacing: 14
                ) {
                    ForEach(items) { t in
                        card(t, b)
                            .modifier(CardMotion(id: t.id, namespace: cards, enabled: !reduceMotion))
                            .transition(Motion.pop)
                    }
                }
            }
        }
    }

    // MARK: - Instrument Thread Card

    func card(_ t: TeamThread, _ b: TeamBoard) -> some View {
        let flag = t.flag(now: Date())
        let isHovered = hoveredCard == t.id
        let isAlertLinked = highlightedThread == t.id
        let holderAura = t.holder.map { AgentAura.color(for: $0) } ?? Theme.accent
        let accentColor: Color = {
            if t.approval != nil || t.waiting || flag != nil || isAlertLinked { return Theme.attention }
            return holderAura
        }()
        let others = b.members.filter { $0.id != t.holder }

        // a plain view, not a button: a Mac button takes the mouse-down a drag starts with
        return VStack(alignment: .leading, spacing: 0) {
            // Top branded aura bar
            Group {
                if let holder = t.holder {
                    AgentAura.gradient(for: holder)
                        .opacity(t.running || t.handoff != nil || isHovered ? 0.95 : 0.45)
                } else {
                    LinearGradient(colors: [Theme.attention, Theme.attention.opacity(0.4)], startPoint: .leading, endPoint: .trailing)
                }
            }
            .frame(height: 2.5)

            VStack(alignment: .leading, spacing: 9) {
                // Row 1: Ref + Title + Flag + Mark Done on hover
                HStack(spacing: 6) {
                    if let ref = t.ref {
                        Text(verbatim: ref)
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(holderAura)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(holderAura.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    if t.scheduled {
                        Image(systemName: "clock")
                            .font(.caption)
                            .foregroundStyle(Theme.textTertiary)
                            .help(Text("Started by a schedule"))
                            .accessibilityLabel(Text("Started by a schedule"))
                    }
                    Text(verbatim: t.title)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let flag {
                        TeamFlagBadge(flag: flag)
                    }
                    if isHovered {
                        Button { markDone(t) } label: {
                            Image(systemName: "checkmark.circle")
                                .font(.callout)
                                .foregroundStyle(Theme.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .help(Text("Mark as Done"))
                        .transition(.opacity)
                    }
                }

                // Row 2: Branded Relay Chain
                TeamRelayChain(thread: t, board: b)

                // Row 3: Embedded Console Ticker / Live Telemetry / Step
                stepLine(t, b)

                if let error = t.error, t.handoff == nil {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.danger)
                        .lineLimit(2)
                        .transition(Motion.reveal)
                }

                // Row 4: Footer — hold duration + auto dots + direct 1-click Hand Over buttons
                HStack(spacing: 8) {
                    if let home = t.borrowedFrom {
                        Button {
                            cardProposal = TeamHandover(thread: t.id, to: home)
                        } label: {
                            Label("Return to \(b.name(home))", systemImage: "arrow.uturn.backward")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(AgentAura.color(for: home))
                        }
                        .buttonStyle(.plain)
                        .disabled(t.handoff != nil)
                        Text(verbatim: "·").foregroundStyle(Theme.textTertiary)
                    }
                    TimelineView(.periodic(from: .now, by: 30)) { tl in
                        Text("held \(heldText(t.heldSince, now: tl.date))")
                            .monospacedDigit()
                            .foregroundStyle(Theme.textTertiary)
                    }
                    if t.auto > 0 && b.autoLimit > 0 {
                        TeamAutoDots(used: t.auto, limit: b.autoLimit)
                    }
                    Spacer(minLength: 4)
                    if !others.isEmpty && t.handoff == nil {
                        HStack(spacing: 4) {
                            Text("Hand to")
                                .font(.caption2)
                                .foregroundStyle(Theme.textTertiary)
                            ForEach(others) { target in
                                Button {
                                    previewHandOver = nil
                                    cardProposal = TeamHandover(thread: t.id, to: target.id)
                                } label: {
                                    AgentIcon(agent: target.id, size: 14)
                                        .frame(width: 24, height: 22)
                                        .background(AgentAura.color(for: target.id).opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .strokeBorder(AgentAura.color(for: target.id).opacity(0.35), lineWidth: 0.75)
                                        }
                                }
                                .buttonStyle(.pressable)
                                .help(Text("Hand over to \(target.name)"))
                                .onHover { inside in
                                    withAnimation(Motion.quick) {
                                        if inside, let from = t.holder {
                                            previewHandOver = (from: from, to: target.id)
                                        } else if previewHandOver?.to == target.id && previewHandOver?.from == t.holder {
                                            previewHandOver = nil
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .font(.caption2)
                .lineLimit(1)
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .fill(isHovered ? Theme.bgRaised : Theme.bgRaised.opacity(0.86))
                if t.running || isHovered {
                    LinearGradient(
                        colors: [accentColor.opacity(isHovered ? 0.11 : 0.06), .clear],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(
                    isAlertLinked ? Theme.attention :
                    isHovered ? accentColor.opacity(0.55) :
                    (flag != nil || t.approval != nil) ? Theme.attention.opacity(0.45) :
                    Theme.hairline,
                    lineWidth: (isHovered || isAlertLinked) ? 1.25 : 1
                )
        }
        .shadow(color: isHovered ? accentColor.opacity(0.14) : .clear, radius: 12, y: 4)
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .onTapGesture { navigation.openThread(t.id) }
        .onHover { inside in
            withAnimation(Motion.quick) {
                hoveredCard = inside ? t.id : (hoveredCard == t.id ? nil : hoveredCard)
                if !inside && previewHandOver?.from == t.holder { previewHandOver = nil }
            }
        }
        .accessibilityAddTraits(.isButton)
        .draggable(t.id)
        .contextMenu { handOverMenu(t, b) }
        .popover(item: cardProposalBinding(for: t.id), arrowEdge: .bottom) { h in
            if let to = b.member(h.to) {
                TeamHandoverPopover(thread: t, to: to, fromName: t.holder.map { b.name($0) }, fresh: h.fresh) { q, folder in
                    try await team.handOver(h.thread, to: h.to, question: q, folder: folder, fresh: h.fresh)
                    cardProposal = nil
                } cancel: { cardProposal = nil }
            }
        }
        .accessibilityAction(named: Text("Hand Over")) {
            if let to = b.members.first(where: { $0.id != t.holder })?.id { cardProposal = TeamHandover(thread: t.id, to: to) }
        }
    }

    /// Embedded console ticker for active/handoff work, or crisp status inset for waiting threads.
    @ViewBuilder func stepLine(_ t: TeamThread, _ b: TeamBoard) -> some View {
        let aura = t.holder.map { AgentAura.color(for: $0) } ?? Theme.accent
        Group {
            if case .writing(let from, _)? = t.handoff {
                HStack(spacing: 6) {
                    Image(systemName: "doc.text.fill")
                        .font(.caption2)
                        .foregroundStyle(AgentAura.color(for: from))
                    Text("Writing handoff note (\(b.name(from)))…")
                        .font(Theme.mono)
                        .foregroundStyle(Theme.textPrimary)
                        .shimmer()
                    Spacer(minLength: 4)
                    Button("Stop") { act { try await team.cancelHandOver(t.id) } }
                        .buttonStyle(.plain)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.danger)
                }
                .padding(.horizontal, 9).padding(.vertical, 7)
                .background(Theme.codeBg.opacity(0.85), in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous).strokeBorder(AgentAura.color(for: from).opacity(0.35)) }
            } else if let a = t.approval {
                HStack(spacing: 6) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(Theme.attention)
                    Text("Hand-over to \(b.name(a.to)) awaits approval")
                        .foregroundStyle(Theme.attention)
                }
                .font(.caption.weight(.medium))
                .padding(.horizontal, 9).padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.attention.opacity(0.09), in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
            } else if t.running, let holder = t.holder {
                TeamCardLiveLine(sessionID: t.sessions[holder], agent: holder, fallback: t.step.isEmpty ? String(localized: "Working…") : t.step)
                    .padding(.horizontal, 9).padding(.vertical, 7)
                    .background(Theme.codeBg.opacity(0.85), in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous).strokeBorder(aura.opacity(0.28)) }
            } else if case .handOver(let to)? = t.next {
                Label("Hands to \(b.name(to)) when this turn ends", systemImage: "arrow.turn.down.right")
                    .font(.caption)
                    .foregroundStyle(AgentAura.color(for: to))
            } else if t.next == .finish {
                Label("Finishes when this turn ends", systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
            } else if t.step.isEmpty {
                Text("Waiting for you")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
            } else {
                Text(verbatim: t.step)
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
            }
        }
    }

    /// Hand Back first when it is borrowed, then every other agent (the usual one marked), then the thread itself.
    @ViewBuilder func handOverMenu(_ t: TeamThread, _ b: TeamBoard) -> some View {
        if t.handoff != nil {
            Button("Stop Hand-Over", systemImage: "stop.circle") { act { try await team.cancelHandOver(t.id) } }
        }
        if let home = t.borrowedFrom, t.handoff == nil {
            Button("Hand Back to \(b.name(home))", systemImage: "arrow.uturn.backward") { cardProposal = TeamHandover(thread: t.id, to: home) }
        }
        if let holder = t.holder, t.handoff == nil, t.sessions[holder] != nil || team.isSample {
            Button("Continue in New Conversation", systemImage: "plus.bubble") { cardProposal = TeamHandover(thread: t.id, to: holder, fresh: true) }
        }
        Menu("Hand Over To") {
            ForEach(b.members.filter { $0.id != t.holder }) { m in
                Button { cardProposal = TeamHandover(thread: t.id, to: m.id) } label: {
                    if t.usual == m.id { Text("\(m.name) (usual)") } else { Text(verbatim: m.name) }
                }
            }
        }
        .disabled(t.handoff != nil)
        Divider()
        Button("Open Thread", systemImage: "text.bubble") { navigation.openThread(t.id) }
        if let holder = t.holder, let sid = t.sessions[holder] {
            Button("Open \(b.name(holder))’s Standalone Chat", systemImage: "bubble.left") { navigation.selection = sid }
        }
        Button("Mark as Done", systemImage: "checkmark.circle") { markDone(t) }
    }

    /// Runs an action on the bridge; a refusal is said in an alert.
    func act(_ work: @escaping () async throws -> Void) {
        Task {
            do { try await work() } catch { problem = error.localizedDescription }
        }
    }
}
