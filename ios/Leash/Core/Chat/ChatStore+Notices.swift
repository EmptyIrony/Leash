import Foundation

extension ChatStore {
    /// A notice of the bridge. A compaction's takes the place of the tool call that showed it running.
    func appendNotice(_ u: JSON) {
        let notice = NoticeItem(update: u)
        if let id = notice.compaction?.toolCallId, let running = toolIndex.removeValue(forKey: id) {
            entries.removeAll { if case .tool(let t) = $0 { return t === running }; return false }
        }
        entries.append(.notice(notice))
    }
}
