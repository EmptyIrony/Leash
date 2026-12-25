import SwiftUI

/// Single-line connection status subtitle: `<bridge> · <path · ms> · <agents>`.
/// Never wraps; when width is tight (e.g. 375 pt iPhone), drops the agents count first, then truncates the bridge name
/// while keeping the Tailscale path + latency badge intact. Relayed paths use `Theme.attention` without alarm styling.
struct LinkStatusSubtitle: View {
    let bridge: String
    let path: LinkPathPush?
    let latencyMs: Int?
    let readyCount: Int
    let totalCount: Int
    let agentState: String
    let disconnectedText: String?

    @Environment(\.locale) private var locale

    init(
        bridge: String,
        path: LinkPathPush?,
        latencyMs: Int?,
        readyCount: Int,
        totalCount: Int,
        agentState: String = "ready",
        disconnectedText: String? = nil
    ) {
        self.bridge = bridge
        self.path = path
        self.latencyMs = latencyMs
        self.readyCount = readyCount
        self.totalCount = totalCount
        self.agentState = agentState
        self.disconnectedText = disconnectedText
    }

    init(model: AppModel) {
        let mac = model.macName.isEmpty ? "Bridge" : model.macName
        self.bridge = mac
        self.path = model.isConnected ? model.linkPath : nil
        self.latencyMs = model.isConnected ? model.linkLatencyMs : nil
        self.readyCount = model.agents.filter(\.isReady).count
        self.totalCount = model.agents.count
        self.agentState = model.agentState
        self.disconnectedText = model.isConnected ? nil : model.statusText
    }

    var body: some View {
        if let disconnectedText {
            Text(verbatim: disconnectedText)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
        } else {
            let badge = LinkPathDisplay.badgeText(path: path, latencyMs: latencyMs, locale: locale)
            let relayed = LinkPathDisplay.isRelayed(path)
            let agents = LinkPathDisplay.agentsSummary(
                readyCount: readyCount,
                totalCount: totalCount,
                agentState: agentState,
                locale: locale
            )
            if let badge {
                ViewThatFits(in: .horizontal) {
                    // 1. Full line: chosen only when bridge + path + agents all fit with zero truncation.
                    HStack(spacing: 0) {
                        Text(verbatim: bridge).foregroundStyle(Theme.textSecondary)
                        dot
                        badgeView(badge, relayed: relayed)
                        dot
                        Text(verbatim: agents).foregroundStyle(Theme.textSecondary)
                    }
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                    // 2. Agents count gives way first; bridge name truncates before the path badge ever does.
                    HStack(spacing: 0) {
                        Text(verbatim: bridge)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(0)
                        dot.layoutPriority(1)
                        badgeView(badge, relayed: relayed)
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(2)
                    }
                    .lineLimit(1)
                }
            } else {
                HStack(spacing: 0) {
                    Text(verbatim: bridge)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(0)
                    dot.layoutPriority(1)
                    Text(verbatim: agents)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)
                }
                .lineLimit(1)
            }
        }
    }

    private var dot: some View {
        Text(verbatim: " · ")
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: true, vertical: false)
    }

    private func badgeView(_ text: String, relayed: Bool) -> some View {
        Text(verbatim: text)
            .monospacedDigit()
            .foregroundStyle(relayed ? Theme.attention : Theme.textSecondary)
            .lineLimit(1)
    }
}

/// Compact link path + latency pill segment for sidebar footers and settings rows.
struct LinkPathBadgeText: View {
    let path: LinkPathPush?
    let latencyMs: Int?
    @Environment(\.locale) private var locale

    var body: some View {
        if let text = LinkPathDisplay.badgeText(path: path, latencyMs: latencyMs, locale: locale) {
            Text(verbatim: text)
                .monospacedDigit()
                .foregroundStyle(LinkPathDisplay.isRelayed(path) ? Theme.attention : Theme.textSecondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }
}
