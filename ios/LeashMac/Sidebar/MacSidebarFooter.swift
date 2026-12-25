import SwiftUI

/// The bar under the list (never over it): what the agents are up to, how the Mac is connected, Settings.
struct MacSidebarFooter: View {
    let status: String
    let statusColor: Color
    let help: String
    /// How this Mac reaches the bridge, and the round trip (nil while that is not known).
    var path: LinkPathPush?
    var latencyMs: Int?
    let onSettings: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Circle().fill(statusColor)
                .frame(width: 7, height: 7)
                .frame(width: MacSidebarMetrics.iconColumn)
                .padding(.trailing, MacSidebarMetrics.iconGap)
                .help(Text(verbatim: help))
                .accessibilityLabel(Text(verbatim: help))
            words
                .font(Theme.MacFont.sidebarFooter)
                .lineLimit(1)
            Button(action: onSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 28, height: 28)
                    .macHover(cornerRadius: 7)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(Text("Settings (⌘,)"))
            .accessibilityLabel(Text("Settings"))
        }
        .padding(.leading, MacSidebarMetrics.margin + MacSidebarMetrics.rowInset)
        .padding(.trailing, 8)
        .frame(height: MacSidebarMetrics.footerHeight)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.macHairline).frame(height: 1)
        }
    }

    /// The agents' state goes first, then the latency, then the relay's place; "Direct" or "Relayed" stays the longest.
    @ViewBuilder private var words: some View {
        if LinkPathDisplay.badgeText(path: path, latencyMs: latencyMs) != nil {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    agents
                    Spacer(minLength: 0)
                    LinkPathBadgeText(path: path, latencyMs: latencyMs)
                }
                LinkPathBadgeText(path: path, latencyMs: latencyMs).frame(maxWidth: .infinity, alignment: .leading)
                LinkPathBadgeText(path: path, latencyMs: nil).frame(maxWidth: .infinity, alignment: .leading)
                LinkPathBadgeText(path: path.map { LinkPathPush(kind: $0.kind, relay: nil) }, latencyMs: nil).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.trailing, 4)
        } else {
            agents.truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var agents: some View {
        Text(verbatim: status).foregroundStyle(Theme.textPrimary)
    }
}
