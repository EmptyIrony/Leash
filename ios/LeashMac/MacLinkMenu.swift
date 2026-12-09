import AppKit
import OSLog

/// Right-click (or Control-click) on a link to a file in the transcript ([report](out/report.pdf), `src/App.swift:42`,
/// file:///…): the text's usual menu, with Show in Finder on top. SwiftUI's selectable Text has no menu hook, so the
/// click is read off the text view under it: the link at the clicked character, or else the path-like word there.
@MainActor
enum MacLinkMenu {
    /// The conversation on screen: relative links are taken from its folder.
    static var sessionId: String?

    private static var monitor: Any?
    private static let target = Target()
    private static let log = Logger(subsystem: "Leash", category: "LinkMenu")

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { event in
            if event.type == .leftMouseDown, !event.modifierFlags.contains(.control) { return event }
            let took = MainActor.assumeIsolated { handle(event) }
            return took ? nil : event
        }
    }

    private static func handle(_ event: NSEvent) -> Bool {
        guard let window = event.window, let content = window.contentView else { return false }
        let inSuper = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        guard let hit = content.hitTest(inSuper) else { return false }
        guard let textView = sequence(first: hit, next: { $0.superview }).first(where: { $0 is NSTextView }) as? NSTextView else {
            let views = chain(hit)
            log.debug("no text view under the click: \(views, privacy: .public)")
            return false
        }
        guard let raw = linkedPath(in: textView, event: event) else { return false }
        guard let path = absolute(raw) else {
            log.info("link \(raw, privacy: .private) is relative and no conversation folder is known")
            return false
        }
        let menu = textView.menu(for: event) ?? NSMenu()
        let item = NSMenuItem(title: String(localized: "Show in Finder"), action: #selector(Target.reveal(_:)), keyEquivalent: "")
        item.target = target
        item.representedObject = path
        item.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        menu.insertItem(item, at: 0)
        if menu.items.count > 1 { menu.insertItem(.separator(), at: 1) }
        NSMenu.popUpContextMenu(menu, with: event, for: textView)
        return true
    }

    /// The file the clicked character links to (any URL attribute on it), or the path-like word it is part of.
    private static func linkedPath(in textView: NSTextView, event: NSEvent) -> String? {
        guard let window = event.window, let storage = textView.textStorage, storage.length > 0 else { return nil }
        let screen = window.convertPoint(toScreen: event.locationInWindow)
        let idx = textView.characterIndex(for: screen)
        guard idx != NSNotFound else { return nil }
        // the index nearest the point: the character itself or the one before it, and only when the point is on it
        let onGlyph = [idx, idx - 1].first { i in
            guard i >= 0, i < storage.length else { return false }
            return textView.firstRect(forCharacterRange: NSRange(location: i, length: 1), actualRange: nil)
                .insetBy(dx: -1, dy: -1).contains(screen)
        }
        guard let i = onGlyph else { return nil }
        var found: String?
        for value in storage.attributes(at: i, effectiveRange: nil).values {
            let url = (value as? URL) ?? (value as? String).flatMap { URL(string: $0) }
            if let url, let p = MarkdownImages.localPath(of: url) { found = p; break }
        }
        if found == nil, let word = word(in: storage.string as NSString, at: i), let url = MarkdownImages.fileLink(word) {
            found = MarkdownImages.localPath(of: url)
        }
        if found == nil {
            let keys = storage.attributes(at: i, effectiveRange: nil).keys.map(\.rawValue).joined(separator: ", ")
            let kind = String(describing: type(of: textView))
            log.debug("no file link at the click in \(kind, privacy: .public); attributes: \(keys, privacy: .public)")
        }
        return found
    }

    /// The whitespace-delimited word around `i`, without the quotes, brackets and punctuation prose puts around a path.
    private static func word(in s: NSString, at i: Int) -> String? {
        let ws = CharacterSet.whitespacesAndNewlines
        func isSpace(_ j: Int) -> Bool { UnicodeScalar(s.character(at: j)).map(ws.contains) ?? false }
        guard !isSpace(i) else { return nil }
        var lo = i, hi = i
        while lo > 0, !isSpace(lo - 1) { lo -= 1 }
        while hi + 1 < s.length, !isSpace(hi + 1) { hi += 1 }
        let w = s.substring(with: NSRange(location: lo, length: hi - lo + 1))
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'`()[]<>{},;:.!?，。；：！？、“”‘’（）《》「」"))
        return w.isEmpty ? nil : w
    }

    /// An absolute path on this Mac: "~" is the user's real home (not the sandbox container), a relative path is taken
    /// from the conversation's folder, and a ":42" line suffix is dropped.
    private static func absolute(_ raw: String) -> String? {
        var p = raw
        if let r = p.range(of: ":\\d+$", options: .regularExpression) { p = String(p[..<r.lowerBound]) }
        if p == "~" || p.hasPrefix("~/") {
            guard let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir else { return nil }
            p = String(cString: dir) + p.dropFirst()
        } else if !p.hasPrefix("/") {
            let model = AppModel.shared
            guard let sid = sessionId,
                  let cwd = model.existingStore(sid)?.cwd ?? model.sessions.first(where: { $0.id == sid })?.cwd,
                  !cwd.isEmpty else { return nil }
            p = (cwd as NSString).appendingPathComponent(p)
        }
        return (p as NSString).standardizingPath
    }

    private static func chain(_ view: NSView) -> String {
        sequence(first: view, next: { $0.superview }).prefix(6).map { String(describing: type(of: $0)) }.joined(separator: " < ")
    }

    @MainActor private final class Target: NSObject {
        /// The file selected in a Finder window; a beep when it isn't on this Mac (the agent's host is another
        /// computer) or Leash may not reach it.
        @objc func reveal(_ sender: NSMenuItem) {
            guard let path = sender.representedObject as? String else { return }
            if !NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "") {
                MacLinkMenu.log.info("Finder could not show \(path, privacy: .private)")
                NSSound.beep()
            }
        }
    }
}
