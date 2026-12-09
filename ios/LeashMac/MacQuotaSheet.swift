import SwiftUI

// The Mac's Quota sheet: each agent's pools in one raised card, buckets two to a row, so Antigravity, Claude Code and
// Codex fit on screen together. Percentages are the loudest ink (the bars only back them up), and a cell without a
// reset time keeps its line so the two cells of a row stand level.

struct MacQuotaSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var refreshing = false
    @State private var refreshingAgents: Set<String> = []
    @State private var contentHeight: CGFloat = 0

    private var agentIds: [String] { model.agents.isEmpty ? ["agy"] : model.agents.map(\.id) }

    /// Avoids a frame-0 jump before onGeometryChange measures the real stack height.
    private var estimatedHeight: CGFloat {
        let blocks = agentIds.reduce(CGFloat(0)) { total, id in
            let pools = model.quotas[id]?.pools ?? []
            if pools.isEmpty { return total + 84 }
            let poolHeight = pools.reduce(CGFloat(0)) { sum, pool in
                let rows = CGFloat(max(1, (pool.buckets.count + 1) / 2))
                let titled = pools.count > 1 || pool.model != nil || !Self.label(pool.label, matchesAgent: model.agentLabel(id))
                return sum + (titled ? 24 : 0) + rows * 68 + (rows - 1) * 8
            }
            let dividers = CGFloat(max(0, pools.count - 1)) * 25
            return total + 30 + 24 + poolHeight + dividers
        }
        let gaps = CGFloat(max(0, agentIds.count - 1)) * 14
        return blocks + gaps + 20
    }

    private var bodyHeight: CGFloat {
        let measured = contentHeight > 0 ? contentHeight : estimatedHeight
        return min(max(measured, 200), 580)
    }

    var body: some View {
        VStack(spacing: 0) {
            MacSheetHeader("Quota", subtitle: "Remaining capacity and reset windows across agents", cancelShortcut: true) { dismiss() }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(agentIds, id: \.self) { id in agentBlock(id) }
                }
                .padding(.horizontal, 20)
                .padding(.top, 2)
                .padding(.bottom, 18)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                    if abs(h - contentHeight) > 0.5 { contentHeight = h }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollEdgeEffectStyle(.soft, for: .top)
            // fits 3 typical agents (Antigravity 2 pools + Claude Code + Codex) without a scrollbar; beyond 580 it scrolls
            .frame(height: bodyHeight)
            MacSheetFooter {
                if refreshing {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Refreshing…").foregroundStyle(Theme.textSecondary)
                    }
                } else {
                    Text("⌘R to refresh")
                }
            } actions: {
                Button(action: refreshAll) { Label("Refresh", systemImage: "arrow.clockwise") }
                    .keyboardShortcut("r", modifiers: .command)
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .disabled(refreshing || !model.isConnected)
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
            }
        }
        .frame(width: 564)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.bgBase)
        .animation(Motion.layout, value: model.quotaErrors)
        .task { await model.refreshQuotaIfStale(olderThan: 120) }
    }

    // MARK: Agent

    private func agentBlock(_ id: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            agentHeader(id, quota: model.quotas[id])
            card(id, quota: model.quotas[id])
        }
    }

    private func agentHeader(_ id: String, quota q: QuotaInfo?) -> some View {
        let busy = refreshing || refreshingAgents.contains(id)
        return HStack(spacing: 7) {
            AgentIcon(agent: id, size: 15)
            Text(verbatim: model.agentLabel(id))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            if let tier = q?.planTier, !tier.isEmpty {
                Text(verbatim: tier)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Theme.bgSunken, in: .capsule)
                    .overlay { Capsule().strokeBorder(Theme.hairline) }
            }
            if q == nil && !model.isReady(id) {
                Text("Offline")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textTertiary)
            }
            Spacer(minLength: 8)
            if let q {
                // "16s ago" keeps counting while the sheet stays open
                TimelineView(.periodic(from: .now, by: 15)) { _ in
                    Text("Updated \(q.fetchedAt.formatted(.relative(presentation: .named)))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
            }
            Button { refresh(id) } label: {
                ZStack {
                    if busy {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .macHover(cornerRadius: 5)
            .disabled(busy || !model.isConnected)
            .help(Text("Refresh \(model.agentLabel(id))"))
            .accessibilityLabel(Text("Refresh \(model.agentLabel(id))"))
        }
    }

    /// All of an agent's pools in one card, or what stands in for them.
    private func card(_ id: String, quota q: QuotaInfo?) -> some View {
        let error = model.quotaErrors[id]
        return VStack(alignment: .leading, spacing: 12) {
            if let q, !q.pools.isEmpty {
                ForEach(Array(q.pools.enumerated()), id: \.element.id) { i, pool in
                    if i > 0 { Divider().overlay(Theme.hairline) }
                    poolSection(pool, agent: id, poolCount: q.pools.count)
                }
                if let error { staleWarning(error) }
            } else if let error {
                errorRow(error, agent: id)
            } else if q != nil {
                Text("No quota data")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
            } else if !model.isReady(id) {
                Text("\(model.agentLabel(id)) is not running")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading quota…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .macSheetRaised()
    }

    private func poolSection(_ pool: QuotaPool, agent id: String, poolCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if poolCount > 1 || pool.model != nil || !Self.label(pool.label, matchesAgent: model.agentLabel(id)) {
                Text(verbatim: pool.label)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
            }
            LazyVGrid(columns: Self.columns(pool.buckets.count), alignment: .leading, spacing: 8) {
                ForEach(pool.buckets) { b in MacQuotaBucketCell(bucket: b) }
            }
        }
    }

    /// One full-width cell for a single bucket, two to a row otherwise.
    private static func columns(_ count: Int) -> [GridItem] {
        count <= 1 ? [GridItem(.flexible())] : [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
    }

    /// A lone pool named after its agent ("Codex" under Codex, "Claude" under Claude Code) needs no title of its own.
    static func label(_ label: String, matchesAgent agent: String) -> Bool {
        let l = label.trimmingCharacters(in: .whitespaces).lowercased()
        let a = agent.trimmingCharacters(in: .whitespaces).lowercased()
        guard !l.isEmpty else { return true }
        return l == a || a.hasPrefix(l) || l.hasPrefix(a)
    }

    // MARK: States

    /// A refresh failed but an earlier answer is still on screen.
    private func staleWarning(_ message: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous)
        return Label { Text(verbatim: message).lineLimit(2) } icon: { Image(systemName: "exclamationmark.triangle") }
            .font(.system(size: 11.5))
            .foregroundStyle(Theme.attention)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Theme.attention.opacity(0.09), in: shape)
            .overlay { shape.strokeBorder(Theme.attention.opacity(0.35)) }
            .transition(Motion.reveal)
    }

    /// Nothing to show yet and the last attempt failed.
    private func errorRow(_ message: String, agent id: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 12))
                .foregroundStyle(Theme.attention)
            Text(verbatim: message)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { refresh(id) } label: {
                Text("Retry")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .macHover(cornerRadius: 5)
            .disabled(refreshing || refreshingAgents.contains(id) || !model.isConnected)
        }
    }

    // MARK: Actions

    private func refreshAll() {
        guard !refreshing else { return }
        refreshing = true
        Task {
            await model.refreshQuota(force: true)
            refreshing = false
        }
    }

    private func refresh(_ id: String) {
        guard !refreshing, !refreshingAgents.contains(id), model.isConnected else { return }
        refreshingAgents.insert(id)
        Task {
            await model.refreshQuota(agent: id, force: true)
            refreshingAgents.remove(id)
        }
    }
}

/// One window of a pool: its name and what is left, a thin bar, and when it resets.
struct MacQuotaBucketCell: View {
    let bucket: QuotaBucket

    var body: some View {
        let f = bucket.fraction
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: bucket.windowLabel)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Group {
                    if let f { Text(verbatim: "\(Int((f * 100).rounded()))%") } else { Text(verbatim: "—") }
                }
                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                .foregroundStyle(Self.ink(f))
                .contentTransition(.numericText())
            }
            MacQuotaBar(fraction: f ?? 0, tint: Self.fill(f))
            // the countdown moves on while the sheet stays open
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                resetLine
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .macSheetSunken()
        .accessibilityElement(children: .combine)
    }

    /// Every cell has this line, so the two cells of a row are the same height.
    private var resetLine: Text {
        if let r = bucket.reset {
            let s = r.timeIntervalSinceNow
            if s <= 0 { return Text("Resetting now") }
            let day = Calendar.current.isDateInToday(r) ? r.formatted(date: .omitted, time: .shortened)
                : r.formatted(.dateTime.weekday(.abbreviated).hour().minute())
            let left = durationText(s)
            return Text("Resets \(day) · \(left)")
        }
        if (bucket.fraction ?? 0) >= 0.995 { return Text("Full capacity") }
        return Text(verbatim: " ")
    }

    /// Healthy numbers are crisp primary ink; low ones turn amber, then red.
    static func ink(_ f: Double?) -> Color {
        guard let f else { return Theme.textTertiary }
        if f < 0.15 { return Theme.danger }
        if f < 0.40 { return Theme.attention }
        return Theme.textPrimary
    }

    static func fill(_ f: Double?) -> Color {
        guard let f else { return Theme.accent }
        if f < 0.15 { return Theme.danger }
        if f < 0.40 { return Theme.attention }
        return Theme.accent
    }
}

/// A 5 pt capacity track; 0% draws no fill at all.
struct MacQuotaBar: View {
    let fraction: Double
    var tint: Color = Theme.accent

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.textTertiary.opacity(0.18))
                Capsule()
                    .fill(tint)
                    .frame(width: fraction <= 0 ? 0 : max(5, geo.size.width * min(1, fraction)))
            }
        }
        .frame(height: 5)
        .animation(Motion.layout, value: fraction)
        .accessibilityHidden(true)
    }
}
