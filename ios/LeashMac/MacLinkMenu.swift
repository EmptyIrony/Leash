import AppKit
import OSLog

/// Right-click (or Control-click) on a link to a file in the transcript ([report](out/report.pdf), `src/App.swift:42`,
/// file:///…): the text's usual menu, with Show in Finder on top. SwiftUI's selectable Text has no menu hook and draws
/// no NSTextView of its own, so the link under the pointer is found the way VoiceOver finds it (its accessibility
/// elements: a link's URL, or the link attribute on the clicked character), with an NSTextView read directly when
/// there is one, and the path-like word at the pointer as the last resort.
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
        let screen = window.convertPoint(toScreen: event.locationInWindow)
        // temporary: ⌥ right-click shows what the pointer is over, to copy into a bug report
        if event.modifierFlags.contains(.option) {
            showDiagnostics(hit: hit, content: content, screen: screen, event: event)
            return true
        }
        let textView = sequence(first: hit, next: { $0.superview }).first(where: { $0 is NSTextView }) as? NSTextView
        guard let raw = textView.flatMap({ linkedPath(in: $0, screen: screen) }) ?? accessibilityLink(at: screen, in: content).path
        else { return false }
        guard let path = absolute(raw) else {
            log.info("link \(raw, privacy: .private) is relative and no conversation folder is known")
            return false
        }
        // the menu the click would have opened (the text's Copy, Services…), from the view that would have opened it
        let owner: NSView = textView ?? hit
        let menu = sequence(first: owner, next: { $0.superview }).lazy.compactMap { $0.menu(for: event) }.first ?? NSMenu()
        let item = NSMenuItem(title: String(localized: "Show in Finder"), action: #selector(Target.reveal(_:)), keyEquivalent: "")
        item.target = target
        item.representedObject = path
        item.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        menu.insertItem(item, at: 0)
        if menu.items.count > 1 { menu.insertItem(.separator(), at: 1) }
        NSMenu.popUpContextMenu(menu, with: event, for: owner)
        return true
    }

    // MARK: NSTextView

    /// The file the clicked character links to (any URL attribute on it), or the path-like word it is part of.
    private static func linkedPath(in textView: NSTextView, screen: NSPoint) -> String? {
        guard let storage = textView.textStorage, storage.length > 0 else { return nil }
        let idx = textView.characterIndex(for: screen)
        guard idx != NSNotFound else { return nil }
        // the character itself or the one before it, and only when the point is on it
        let onGlyph = [idx, idx - 1].first { i in
            guard i >= 0, i < storage.length else { return false }
            return textView.firstRect(forCharacterRange: NSRange(location: i, length: 1), actualRange: nil)
                .insetBy(dx: -1, dy: -1).contains(screen)
        }
        guard let i = onGlyph else { return nil }
        return path(inAttributes: storage.attributes(at: i, effectiveRange: nil))
            ?? word(in: storage.string as NSString, at: i).flatMap(pathFromWord)
    }

    // MARK: Accessibility

    private static let selURL = NSSelectorFromString("accessibilityURL")
    private static let selRole = NSSelectorFromString("accessibilityRole")
    private static let selParent = NSSelectorFromString("accessibilityParent")
    private static let selChildren = NSSelectorFromString("accessibilityChildren")
    private static let selFrame = NSSelectorFromString("accessibilityFrame")
    private static let selValue = NSSelectorFromString("accessibilityValue")
    private static let selRangeAt = NSSelectorFromString("accessibilityRangeForPosition:")
    private static let selAttributed = NSSelectorFromString("accessibilityAttributedStringForRange:")

    private static func can(_ e: NSAccessibilityProtocol, _ sel: Selector) -> Bool { (e as AnyObject).responds(to: sel) }

    /// The element under the point and its ancestors: a link's URL, a link child under the point, or the link
    /// attribute / path-like word at the clicked character of a text element. `trail` describes what was seen.
    private static func accessibilityLink(at screen: NSPoint, in content: NSView) -> (path: String?, trail: [String]) {
        var trail: [String] = []
        var el: Any? = content.accessibilityHitTest(screen)
        for _ in 0..<8 {
            guard let e = el as? NSAccessibilityProtocol else {
                if let el { trail.append("not an accessibility element: \(type(of: el))") }
                break
            }
            trail.append(describe(e, screen: screen))
            if let p = linkURL(e) { return (p, trail) }
            if can(e, selChildren), let kids = e.accessibilityChildren() {
                for case let k as NSAccessibilityProtocol in kids where can(k, selFrame) && k.accessibilityFrame().contains(screen) {
                    if let p = linkURL(k) { trail.append("child " + describe(k, screen: screen)); return (p, trail) }
                }
            }
            if let p = textPath(e, screen: screen) { return (p, trail) }
            el = can(e, selParent) ? e.accessibilityParent() : nil
        }
        return (nil, trail)
    }

    private static func linkURL(_ e: NSAccessibilityProtocol) -> String? {
        guard can(e, selURL), let url = e.accessibilityURL() else { return nil }
        return MarkdownImages.localPath(of: url)
    }

    /// The clicked character of a text element: the link attribute on it, or the path-like word around it.
    private static func textPath(_ e: NSAccessibilityProtocol, screen: NSPoint) -> String? {
        guard can(e, selRangeAt) else { return nil }
        let r = e.accessibilityRange(for: screen)
        guard r.location != NSNotFound else { return nil }
        if can(e, selAttributed), let s = e.accessibilityAttributedString(for: NSRange(location: r.location, length: max(r.length, 1))),
           s.length > 0, let p = path(inAttributes: s.attributes(at: 0, effectiveRange: nil)) {
            return p
        }
        if can(e, selValue), let v = e.accessibilityValue() as? String, r.location < (v as NSString).length {
            return word(in: v as NSString, at: r.location).flatMap(pathFromWord)
        }
        return nil
    }

    // MARK: Paths

    /// A file URL among a character's attributes (`.link`, the accessibility link, whatever key carries it).
    private static func path(inAttributes attrs: [NSAttributedString.Key: Any]) -> String? {
        for value in attrs.values {
            let url = (value as? URL) ?? (value as? String).flatMap { URL(string: $0) }
                ?? (value as? NSAccessibilityProtocol).flatMap { can($0, selURL) ? $0.accessibilityURL() : nil }
            if let url, let p = MarkdownImages.localPath(of: url) { return p }
        }
        return nil
    }

    private static func pathFromWord(_ w: String) -> String? {
        MarkdownImages.fileLink(w).flatMap(MarkdownImages.localPath(of:))
    }

    /// Characters that end a path in prose: whitespace and the punctuation Chinese text puts right against it.
    private static let breaks = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，。；：！？、“”‘’（）《》「」【】"))

    /// The word around `i`, without the quotes, brackets and punctuation prose puts around a path.
    private static func word(in s: NSString, at i: Int) -> String? {
        func isBreak(_ j: Int) -> Bool { UnicodeScalar(s.character(at: j)).map(breaks.contains) ?? false }
        guard i >= 0, i < s.length, !isBreak(i) else { return nil }
        var lo = i, hi = i
        while lo > 0, !isBreak(lo - 1) { lo -= 1 }
        while hi + 1 < s.length, !isBreak(hi + 1) { hi += 1 }
        let w = s.substring(with: NSRange(location: lo, length: hi - lo + 1))
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'`()[]<>{},;:.!?"))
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

    // MARK: Diagnostics (temporary)

    private static func describe(_ e: NSAccessibilityProtocol, screen: NSPoint) -> String {
        var parts = [String(describing: type(of: e))]
        if can(e, selRole), let role = e.accessibilityRole() { parts.append(role.rawValue) }
        if can(e, selURL), let url = e.accessibilityURL() { parts.append("url=\(url.absoluteString)") }
        if can(e, selValue), let v = e.accessibilityValue() { parts.append("value=\(String(describing: v).prefix(40))") }
        if can(e, selChildren) { parts.append("children=\(e.accessibilityChildren()?.count ?? 0)") }
        if can(e, selRangeAt) {
            let r = e.accessibilityRange(for: screen)
            parts.append("range=\(r.location),\(r.length)")
            if r.location != NSNotFound, can(e, selAttributed),
               let s = e.accessibilityAttributedString(for: NSRange(location: r.location, length: max(r.length, 1))), s.length > 0 {
                parts.append("attrs=" + s.attributes(at: 0, effectiveRange: nil).keys.map(\.rawValue).joined(separator: "|"))
            }
        }
        return parts.joined(separator: " ")
    }

    private static func showDiagnostics(hit: NSView, content: NSView, screen: NSPoint, event: NSEvent) {
        var lines = ["views: " + sequence(first: hit, next: { $0.superview }).prefix(8).map { String(describing: type(of: $0)) }.joined(separator: " < ")]
        if let tv = sequence(first: hit, next: { $0.superview }).first(where: { $0 is NSTextView }) as? NSTextView {
            lines.append("text view: \(type(of: tv)) path=\(linkedPath(in: tv, screen: screen) ?? "nil")")
        }
        let ax = accessibilityLink(at: screen, in: content)
        lines.append("ax path=\(ax.path ?? "nil")")
        lines += ax.trail.map { "ax: " + $0 }
        lines.append("session=\(sessionId ?? "nil")")
        let report = lines.joined(separator: "\n")
        log.notice("\(report, privacy: .public)")
        let menu = NSMenu()
        for l in lines {
            let item = NSMenuItem(title: String(l.prefix(160)), action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let copy = NSMenuItem(title: "Copy Diagnostics", action: #selector(Target.copy(_:)), keyEquivalent: "")
        copy.target = target
        copy.representedObject = report
        menu.addItem(copy)
        NSMenu.popUpContextMenu(menu, with: event, for: hit)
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

        @objc func copy(_ sender: NSMenuItem) {
            guard let s = sender.representedObject as? String else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(s, forType: .string)
        }
    }
}
