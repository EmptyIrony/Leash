import SwiftUI

/// Segmented location switcher + local MCP/Skills summary strip for `MacNewSessionSheet`.
/// Appears cleanly when this Mac has Local Workspace enabled or any desktop peer is online on the bridge. A chosen
/// computer that goes offline stays in the row, marked, until the user picks another place.
struct MacNewSessionWorkspacePicker: View {
    let peers: [WorkspacePeerSummary]
    let localPeerId: String
    let bridgeHostname: String?
    let bridgeIsThisMac: Bool
    /// `nil` = Cloud (bridge host), non-nil = selected desktop peer id.
    @Binding var selectedPeerId: String?
    @Binding var selectedMcpIds: Set<String>
    @Binding var selectedSkillNames: Set<String>
    let onOpenLocalSettings: () -> Void

    @State private var showCapabilities = false

    private var activePeer: WorkspacePeerSummary? {
        guard let id = selectedPeerId else { return nil }
        return peers.first { $0.peerId == id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MacSheetSectionLabel("workspace.location")
            HStack(spacing: 6) {
                ForEach(peers, id: \.peerId) { peer in
                    let isThisMac = peer.peerId == localPeerId
                    locationPill(
                        title: isThisMac ? String(localized: "This Computer") : peer.name,
                        subtitle: !peer.online ? String(localized: "Offline") : isThisMac ? peer.name : platformLabel(peer.platform),
                        symbol: peer.platform == .macos ? "laptopcomputer" : "desktopcomputer",
                        offline: !peer.online,
                        selected: selectedPeerId == peer.peerId
                    ) {
                        selectedPeerId = peer.peerId
                    }
                }
                locationPill(
                    title: bridgeIsThisMac ? String(localized: "This Computer") : String(localized: "Cloud"),
                    subtitle: bridgeHostname ?? String(localized: "Bridge"),
                    symbol: bridgeIsThisMac ? "laptopcomputer" : "cloud",
                    selected: selectedPeerId == nil
                ) {
                    selectedPeerId = nil
                }
            }

            if let peer = activePeer {
                capabilitiesStrip(for: peer)
            }
        }
    }

    private func locationPill(
        title: String,
        subtitle: String,
        symbol: String,
        offline: Bool = false,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: title)
                        .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
                        .lineLimit(1)
                    Text(verbatim: subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(offline ? Theme.attention : Theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? Theme.accent.opacity(0.11) : Theme.bgRaised.opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(selected ? Theme.accent.opacity(0.6) : Theme.hairline, lineWidth: selected ? 1.2 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }

    @ViewBuilder
    private func capabilitiesStrip(for peer: WorkspacePeerSummary) -> some View {
        let readyMcps = peer.mcpServers.filter { $0.error == nil }
        let enabledMcpCount = readyMcps.filter { selectedMcpIds.contains($0.id) }.count
        let enabledSkillCount = peer.skills.filter { selectedSkillNames.contains($0.name) }.count
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(Motion.quick) { showCapabilities.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Label("\(enabledMcpCount) MCP", systemImage: "puzzlepiece.extension")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(enabledMcpCount > 0 ? Theme.textPrimary : Theme.textTertiary)
                        Text(verbatim: "·")
                            .foregroundStyle(Theme.textTertiary)
                        Label("\(enabledSkillCount) Skills", systemImage: "sparkles")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(enabledSkillCount > 0 ? Theme.textPrimary : Theme.textTertiary)
                        Spacer(minLength: 0)
                        if !readyMcps.isEmpty || !peer.skills.isEmpty {
                            Image(systemName: showCapabilities ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Theme.textTertiary)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Theme.bgRaised.opacity(0.55), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
                }
                .buttonStyle(.plain)

                if peer.peerId == localPeerId {
                    Button("Configure…", action: onOpenLocalSettings)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.accent)
                        .buttonStyle(.plain)
                }
            }

            if showCapabilities && (!readyMcps.isEmpty || !peer.skills.isEmpty) {
                VStack(alignment: .leading, spacing: 6) {
                    if !readyMcps.isEmpty {
                        chipRow(title: String(localized: "MCP"), items: readyMcps.map { ($0.id, $0.name) }, selection: $selectedMcpIds)
                    }
                    if !peer.skills.isEmpty {
                        chipRow(title: String(localized: "Skills"), items: peer.skills.map { ($0.name, $0.name) }, selection: $selectedSkillNames)
                    }
                }
                .padding(8)
                .background(Theme.bgRaised.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func chipRow(title: String, items: [(id: String, label: String)], selection: Binding<Set<String>>) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(verbatim: title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
                .frame(width: 40, alignment: .leading)
                .padding(.top, 3)
            FlowWrap(spacing: 5) {
                ForEach(items, id: \.id) { item in
                    let on = selection.wrappedValue.contains(item.id)
                    Button {
                        if on { selection.wrappedValue.remove(item.id) } else { selection.wrappedValue.insert(item.id) }
                    } label: {
                        Text(verbatim: item.label)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(on ? Theme.accent : Theme.textSecondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(on ? Theme.accent.opacity(0.14) : Theme.bgBase, in: Capsule())
                            .overlay(Capsule().strokeBorder(on ? Theme.accent.opacity(0.45) : Theme.hairline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func platformLabel(_ p: WorkspacePeerPlatform) -> String {
        switch p {
        case .macos: return "macOS"
        case .windows: return "Windows"
        case .linux: return "Linux"
        }
    }
}

/// Compact horizontal wrapping layout for MCP/Skill toggle chips.
private struct FlowWrap: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 420
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > maxW {
                x = 0
                y += rowH + spacing
                rowH = 0
            }
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
        return CGSize(width: maxW, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX {
                x = bounds.minX
                y += rowH + spacing
                rowH = 0
            }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
    }
}
