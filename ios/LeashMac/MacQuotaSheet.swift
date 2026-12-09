import SwiftUI

// The Mac's Quota sheet: one raised card per agent with its header built in, and its pools as rows of one table
// whose columns (Pool, then the sheet's two main windows, usually 5-hour and Weekly) line up across every card. No
// boxes inside the cards: thin calm bars, percentages in one right-aligned column, a dash where a pool has no such
// window, and a dot beside a pool that is running low.

struct MacQuotaSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var refreshing = false
    @State private var refreshingAgents: Set<String> = []
    @State private var contentHeight: CGFloat = 0

    private var agentIds: [String] { model.agents.isEmpty ? ["agy"] : model.agents.map(\.id) }

    /// The table's geometry, shared by the column headers and every row.
    static let poolColumn: CGFloat = 128
    static let poolGap: CGFloat = 16
    static let metricGap: CGFloat = 20
    static let inset: CGFloat = 14

    /// The two windows every card shows as columns (in this order), so the columns line up down the sheet: the first
    /// two of 5-hour, daily, weekly, monthly (then any other) that some agent reports. A window a pool lacks is a dash.
    private var primaryWindows: [String] {
        let canonical = ["5h", "daily", "weekly", "monthly"]
        var seen: [String] = []
        for id in agentIds {
            for pool in model.quotas[id]?.pools ?? [] {
                for b in pool.buckets where !seen.contains(b.window) { seen.append(b.window) }
            }
        }
        guard !seen.isEmpty else { return ["5h", "weekly"] }
        let ordered = canonical.filter { seen.contains($0) } + seen.filter { !canonical.contains($0) }
        return Array(ordered.prefix(2))
    }

    /// Avoids a frame-0 jump before onGeometryChange measures the real stack height.
    private var estimatedHeight: CGFloat {
        let windows = primaryWindows
        let cards = agentIds.reduce(CGFloat(0)) { total, id in
            let header: CGFloat = 38 + 1
            let pools = model.quotas[id]?.pools ?? []
            if pools.isEmpty { return total + header + 44 }
            let rows = pools.reduce(CGFloat(0)) { sum, pool in
                let extras = CGFloat(Self.extraBuckets(pool, windows: windows).count)
                return sum + 52 + extras * 34
            }
            let dividers = CGFloat(pools.count - 1)
            let stale: CGFloat = model.quotaErrors[id] == nil ? 0 : 44
            return total + header + 24 + rows + dividers + stale
        }
        let gaps = CGFloat(max(0, agentIds.count - 1)) * 12
        return cards + gaps + 20
    }

    private var bodyHeight: CGFloat {
        let measured = contentHeight > 0 ? contentHeight : estimatedHeight
        return min(max(measured, 200), 600)
    }

    var body: some View {
        let windows = primaryWindows
        VStack(spacing: 0) {
            MacSheetHeader("Quota", subtitle: "Remaining capacity and reset windows across agents", cancelShortcut: true) { dismiss() }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(agentIds, id: \.self) { id in card(id, windows: windows) }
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
            // 3 agents with 5 pools stay well under 600 (no scrollbar); more scroll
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
        .frame(width: 640)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.bgBase)
        .animation(Motion.layout, value: model.quotaErrors)
        .task { await model.refreshQuotaIfStale(olderThan: 120) }
    }

    // MARK: Agent card

    /// The agent's header bar, then its pools as table rows (or what stands in for them).
    private func card(_ id: String, windows: [String]) -> some View {
        let q = model.quotas[id]
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            agentHeader(id, quota: q)
            Divider().overlay(Theme.hairline)
            cardBody(id, quota: q, windows: windows)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bgRaised)
        // the header's tint stays inside the rounded corners; the hairline is drawn over the clipped card
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.hairline).allowsHitTesting(false) }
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
                    .padding(.vertical, 1.5)
                    .background(Theme.bgRaised, in: .capsule)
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
        .padding(.horizontal, Self.inset)
        .padding(.vertical, 9)
        .background(Theme.bgSunken.opacity(0.45))
    }

    @ViewBuilder private func cardBody(_ id: String, quota q: QuotaInfo?, windows: [String]) -> some View {
        let error = model.quotaErrors[id]
        if let q, !q.pools.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                columnHeaders(windows)
                ForEach(Array(q.pools.enumerated()), id: \.element.id) { i, pool in
                    if i > 0 { Divider().overlay(Theme.hairline).padding(.horizontal, Self.inset) }
                    MacQuotaPoolRow(pool: pool, windows: windows, extras: Self.extraBuckets(pool, windows: windows))
                }
                if let error {
                    staleWarning(error)
                        .padding(.horizontal, Self.inset)
                        .padding(.bottom, 12)
                }
            }
        } else {
            Group {
                if let error {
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
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Self.inset)
            .padding(.vertical, 12)
        }
    }

    /// "Pool · 5-hour · Weekly" over the rows, on the same columns as every other card.
    private func columnHeaders(_ windows: [String]) -> some View {
        HStack(spacing: 0) {
            Text("Pool")
                .frame(width: Self.poolColumn, alignment: .leading)
            Spacer().frame(width: Self.poolGap)
            HStack(spacing: Self.metricGap) {
                ForEach(windows, id: \.self) { w in
                    Text(verbatim: Self.windowTitle(w))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(Theme.textTertiary)
        .lineLimit(1)
        .padding(.horizontal, Self.inset)
        .padding(.top, 7)
        .padding(.bottom, 3)
    }

    /// A window's column title, worded as the buckets word it (5-hour, Weekly, …).
    static func windowTitle(_ window: String) -> String {
        QuotaBucket(id: window, window: window, fraction: nil, reset: nil).windowLabel
    }

    /// A pool's buckets that no column shows (a third window, or a second bucket of a shown one).
    static func extraBuckets(_ pool: QuotaPool, windows: [String]) -> [QuotaBucket] {
        let shown = Set(windows.compactMap { w in pool.buckets.first { $0.window == w }?.id })
        return pool.buckets.filter { !shown.contains($0.id) }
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

/// One pool as a table row: its name (with a dot when it runs low), then one metric per column; buckets outside the
/// columns follow underneath, each with its window's name.
struct MacQuotaPoolRow: View {
    let pool: QuotaPool
    let windows: [String]
    let extras: [QuotaBucket]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 0) {
                HStack(spacing: 6) {
                    if let low = pool.minFraction, low < 0.40 {
                        Circle()
                            .fill(low < 0.15 ? Theme.danger : Theme.attention)
                            .frame(width: 5.5, height: 5.5)
                            .accessibilityHidden(true)
                    }
                    Text(verbatim: pool.label)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.top, 1)
                .frame(width: MacQuotaSheet.poolColumn, alignment: .leading)
                Spacer().frame(width: MacQuotaSheet.poolGap)
                HStack(alignment: .top, spacing: MacQuotaSheet.metricGap) {
                    ForEach(windows, id: \.self) { w in
                        if let b = pool.buckets.first(where: { $0.window == w }) {
                            MacQuotaMetricCell(bucket: b)
                        } else {
                            Text(verbatim: "—")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.textTertiary.opacity(0.45))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 1)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
            ForEach(extras) { b in
                HStack(alignment: .top, spacing: 8) {
                    Text(verbatim: b.windowLabel)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                        .frame(width: 64, alignment: .leading)
                        .padding(.top, 2)
                    MacQuotaMetricCell(bucket: b)
                }
                .padding(.leading, MacQuotaSheet.poolColumn + MacQuotaSheet.poolGap)
            }
        }
        .padding(.horizontal, MacQuotaSheet.inset)
        .padding(.vertical, 9)
    }
}

/// One window of a pool, borderless: a calm bar with the percentage right-aligned beside it, the reset under them.
struct MacQuotaMetricCell: View {
    let bucket: QuotaBucket

    var body: some View {
        let f = bucket.fraction
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                MacQuotaBar(fraction: f ?? 0, tint: Self.fill(f))
                Group {
                    if let f { Text(verbatim: "\(Int((f * 100).rounded()))%") } else { Text(verbatim: "—") }
                }
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(Self.ink(f))
                .contentTransition(.numericText())
                .lineLimit(1)
                // one fixed width: percentages line up down the sheet
                .frame(width: 38, alignment: .trailing)
            }
            // the countdown moves on while the sheet stays open
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                resetLine
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.88)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: bucket.windowLabel))
        .accessibilityValue(accessibilitySummary)
    }

    private var accessibilitySummary: Text {
        let pct: Text = if let f = bucket.fraction { Text("\(Int((f * 100).rounded()))% left") } else { Text("Quota unknown") }
        return Text("\(pct), \(resetLine)")
    }

    /// Every cell has this line, so the cells of a row stand level.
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

    /// Healthy bars are a calm accent; low ones amber, then red.
    static func fill(_ f: Double?) -> Color {
        guard let f else { return Theme.accent.opacity(0.85) }
        if f < 0.15 { return Theme.danger }
        if f < 0.40 { return Theme.attention }
        return Theme.accent.opacity(0.85)
    }
}

/// A 4.5 pt capacity track; 0% draws no fill at all.
struct MacQuotaBar: View {
    let fraction: Double
    var tint: Color = Theme.accent

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.textTertiary.opacity(0.15))
                Capsule()
                    .fill(tint)
                    .frame(width: fraction <= 0 ? 0 : max(4.5, geo.size.width * min(1, fraction)))
            }
        }
        .frame(height: 4.5)
        .animation(Motion.layout, value: fraction)
        .accessibilityHidden(true)
    }
}
