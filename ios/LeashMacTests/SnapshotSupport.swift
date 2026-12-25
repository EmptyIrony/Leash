import AppKit
import SwiftUI
import XCTest
@testable import Leash

/// Off-screen pictures of views and of whole windows. Set `LEASH_SNAPSHOT_DIR=/path/to/dir` (or write the path into
/// `/tmp/leash_snapshot_target.txt`) to keep them as 2x PNGs.
@MainActor
extension XCTestCase {
    var snapshotDir: URL? {
        let raw = ProcessInfo.processInfo.environment["LEASH_SNAPSHOT_DIR"]
            ?? (try? String(contentsOfFile: "/tmp/leash_snapshot_target.txt", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
        guard let raw, !raw.isEmpty else { return nil }
        let url = URL(fileURLWithPath: raw, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Renders a SwiftUI view inside an offscreen AppKit `NSHostingView` with exact `NSAppearance`
    /// and validates pixel output (non-blank, non-uniform) while optionally exporting a 2x Retina PNG.
    @discardableResult
    func renderSnapshot<V: View>(
        _ name: String,
        size: CGSize,
        dark: Bool,
        view: V
    ) -> NSBitmapImageRep {
        let appearanceName: NSAppearance.Name = dark ? .darkAqua : .aqua
        let appearance = NSAppearance(named: appearanceName)!
        let wrapped = view
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, dark ? .dark : .light)

        var rep: NSBitmapImageRep!
        appearance.performAsCurrentDrawingAppearance {
            let hosting = NSHostingView(rootView: wrapped)
            hosting.appearance = appearance
            hosting.frame = CGRect(origin: .zero, size: size)
            hosting.layoutSubtreeIfNeeded()

            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.appearance = appearance
            window.backgroundColor = dark ? NSColor(srgbRed: 0.03, green: 0.035, blue: 0.055, alpha: 1) : NSColor.windowBackgroundColor
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))
            hosting.layoutSubtreeIfNeeded()

            let pixelW = Int(size.width * 2)
            let pixelH = Int(size.height * 2)
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixelW,
                pixelsHigh: pixelH,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )!
            bitmap.size = size
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            rep = bitmap
            window.orderOut(nil)
        }

        XCTAssertEqual(rep.pixelsWide, Int(size.width * 2), "\(name): expected 2x width")
        XCTAssertEqual(rep.pixelsHigh, Int(size.height * 2), "\(name): expected 2x height")
        assertNotBlank(rep, name: name)

        if let dir = snapshotDir, let png = rep.representation(using: .png, properties: [:]) {
            let out = dir.appendingPathComponent("\(name).png")
            try? png.write(to: out)
        }
        return rep
    }

    /// The same for a window with its toolbar and sidebar. `settle`: how long its first animations get.
    @discardableResult
    func renderWindow(_ name: String, size: CGSize, dark: Bool, settle: TimeInterval = 0.8, view: some View) throws -> NSBitmapImageRep {
        let host = NSHostingController(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
        host.sizingOptions = []
        host.sceneBridgingOptions = [.toolbars, .title]
        let window = UnconstrainedWindow(contentRect: CGRect(origin: .zero, size: size),
                                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                         backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.toolbarStyle = .unified
        window.contentViewController = host
        window.setFrame(CGRect(origin: .zero, size: size), display: true)
        defer { window.close() }

        // the frame view holds the toolbar too
        let frame = try XCTUnwrap(window.contentView?.superview, name)
        frame.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(settle))
        frame.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), name)
        rep.size = size
        window.effectiveAppearance.performAsCurrentDrawingAppearance { frame.cacheDisplay(in: frame.bounds, to: rep) }
        XCTAssertEqual(frame.bounds.size, size, "\(name): the content must not push the window larger")
        assertNotBlank(rep, name: name)
        if let dir = snapshotDir, let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: dir.appendingPathComponent("\(name).png"))
        }
        return rep
    }

    private func assertNotBlank(_ rep: NSBitmapImageRep, name: String) {
        guard let data = rep.bitmapData else {
            XCTFail("\(name): missing bitmap data")
            return
        }
        let step = max(1, (rep.pixelsWide * rep.pixelsHigh) / 4000)
        var minLum = 255
        var maxLum = 0
        for px in stride(from: 0, to: rep.pixelsWide * rep.pixelsHigh, by: step) {
            let off = px * 4
            let lum = (Int(data[off]) * 299 + Int(data[off + 1]) * 587 + Int(data[off + 2]) * 114) / 1000
            if lum < minLum { minLum = lum }
            if lum > maxLum { maxLum = lum }
        }
        XCTAssertGreaterThan(maxLum - minLum, 12, "\(name): rendered image appears blank or flat (lum range \(minLum)...\(maxLum))")
    }
}

/// Taller than the screen if the test asks for it: AppKit moves and shrinks titled windows to fit.
private final class UnconstrainedWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
