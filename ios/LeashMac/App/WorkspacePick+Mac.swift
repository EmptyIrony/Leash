import Foundation

extension WorkspacePick {
    /// Resolved workspace location state for Mac forms (New Conversation, New Project) given the connected bridge and
    /// selected agent.
    struct MacLocation: Equatable {
        /// True when the bridge runs on this same Mac and the agent runs directly on the Mac (not containerized
        /// Claude Code): this Mac's own peer is omitted and the bridge entry (`nil`) represents this Mac.
        let bridgeIsThisMac: Bool
        /// Effective workspace pick after falling back from this Mac's hidden peer to `nil`.
        let pick: WorkspacePick
        /// Desktop peers offered beside the bridge entry; empty means no location switcher is needed.
        let choices: [WorkspacePeerSummary]

        var effectivePeerId: String? { pick.id }
        var activePeer: WorkspacePeerSummary? { pick.peer }
        var showsPicker: Bool { !choices.isEmpty }

        /// True when picking a folder should open macOS's native `NSOpenPanel`: either this Mac's local workspace peer
        /// is selected (containerized Claude Code), or the conversation runs natively on this same Mac's bridge.
        func usesNativeFolderPicker(localPeerId: String) -> Bool {
            (!localPeerId.isEmpty && activePeer?.peerId == localPeerId) || (activePeer == nil && bridgeIsThisMac)
        }
    }

    /// True only when both the bridge's platform and hostname are known, platform is `darwin`, and the normalized
    /// hostnames match. Unlike `MacAttachmentMapper.isLocalBridge`, unknown values always answer `false`.
    static func isSameMacBridge(
        bridgePlatform: String?,
        bridgeHostname: String?,
        localHostname: String?
    ) -> Bool {
        guard let platform = bridgePlatform?.trimmingCharacters(in: .whitespacesAndNewlines),
              platform.lowercased() == "darwin",
              let remoteHost = MacAttachmentMapper.normalizeHost(bridgeHostname),
              let localHost = MacAttachmentMapper.normalizeHost(localHostname) else {
            return false
        }
        return remoteHost == localHost
    }

    /// Single pure decision for Mac workspace location pickers: hides this Mac's own peer and falls back a remembered
    /// local peer selection to `nil` when the bridge runs on this Mac and the agent runs natively on it.
    static func macLocation(
        selectedPeerId: String?,
        peers: [WorkspacePeerSummary],
        lastPeer: WorkspacePeerSummary?,
        localPeerId: String,
        hostContext: MacAttachmentMapper.HostContext
    ) -> MacLocation {
        let sameMac = isSameMacBridge(
            bridgePlatform: hostContext.bridgePlatform,
            bridgeHostname: hostContext.bridgeHostname,
            localHostname: hostContext.localHostname
        )
        let bridgeIsThisMac = sameMac && !MacAttachmentMapper.isContainerizedCC(hostContext)
        let hidesLocal = bridgeIsThisMac && !localPeerId.isEmpty
        let visiblePeers = hidesLocal ? peers.filter { $0.peerId != localPeerId } : peers
        let effectiveId = (hidesLocal && selectedPeerId == localPeerId) ? nil : selectedPeerId
        let effectiveLast = (hidesLocal && lastPeer?.peerId == localPeerId) ? nil : lastPeer
        let pick = WorkspacePick(id: effectiveId, peers: visiblePeers, last: effectiveLast)
        return MacLocation(
            bridgeIsThisMac: bridgeIsThisMac,
            pick: pick,
            choices: pick.choices(from: visiblePeers)
        )
    }
}
