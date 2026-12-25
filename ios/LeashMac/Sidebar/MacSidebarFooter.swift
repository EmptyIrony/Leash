import SwiftUI

/// How this Mac reaches the computer that runs the agents, worded for the footer.
struct MacSidebarLink: Equatable {
    /// "Direct" or "Relay": what stays when there is no room for the rest.
    var path: String
    var latency: String?
    /// Through a relay: slower than it could be, so in the attention colour.
    var relayed = false
}

/// The bar under the list (never over it): what the agents are up to, how the Mac is connected, Settings.
struct MacSidebarFooter: View {
    let status: String
    let statusColor: Color
    let help: String
    var link: MacSidebarLink?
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

    /// The agents' state goes first, then the latency; the path itself stays the longest.
    @ViewBuilder private var words: some View {
        if let link {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    agents
                    Spacer(minLength: 0)
                    route(link, latency: true)
                }
                route(link, latency: true).frame(maxWidth: .infinity, alignment: .leading)
                route(link, latency: false).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.trailing, 4)
        } else {
            agents.truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var agents: some View {
        Text(verbatim: status).foregroundStyle(Theme.textPrimary)
    }

    private func route(_ link: MacSidebarLink, latency: Bool) -> some View {
        Text(verbatim: latency ? [link.path, link.latency].compactMap(\.self).joined(separator: " · ") : link.path)
            .foregroundStyle(link.relayed ? Theme.attention : Theme.textSecondary)
            .fixedSize()
    }
}
