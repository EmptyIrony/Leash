import SwiftUI
#if os(iOS)
import UIKit
typealias PlatformImage = UIImage
typealias PlatformFont = UIFont
typealias PlatformViewRepresentable = UIViewRepresentable
#else
import AppKit
typealias PlatformImage = NSImage
typealias PlatformFont = NSFont
typealias PlatformViewRepresentable = NSViewRepresentable
#endif

// Leash for iPhone and Leash for Mac share their models and views. What UIKit and AppKit name differently is said
// once here, so a shared file never has to pick one.

enum Platform {
    /// Puts text on the system clipboard.
    static func copy(_ text: String?) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        let board = NSPasteboard.general
        board.clearContents()
        if let text { board.setString(text, forType: .string) }
        #endif
    }

    static func copy(image: PlatformImage) {
        #if os(iOS)
        UIPasteboard.general.image = image
        #else
        let board = NSPasteboard.general
        board.clearContents()
        _ = board.writeObjects([image])
        #endif
    }

    static var clipboardText: String? {
        #if os(iOS)
        return UIPasteboard.general.string
        #else
        return NSPasteboard.general.string(forType: .string)
        #endif
    }

    /// Opens a web link in the default browser.
    @MainActor static func open(_ url: URL) {
        #if os(iOS)
        UIApplication.shared.open(url)
        #else
        _ = NSWorkspace.shared.open(url)
        #endif
    }

    static var reduceMotion: Bool {
        #if os(iOS)
        return UIAccessibility.isReduceMotionEnabled
        #else
        return NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #endif
    }

    /// VoiceOver or Switch Control is on: reaching a control takes longer than a glance and a tap.
    static var assistiveNavigation: Bool {
        #if os(iOS)
        return UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning
        #else
        return NSWorkspace.shared.isVoiceOverEnabled || NSWorkspace.shared.isSwitchControlEnabled
        #endif
    }

    /// Someone is at this device to see an alert Leash posts. An iPhone is with its owner. A Mac can sit running on a
    /// desk with nobody there: it counts only while keyboard or pointer input is recent, so the bridge keeps pushing
    /// to the phone (Bark) when the Mac has been left alone.
    static var userIsPresent: Bool {
        #if os(iOS)
        return true
        #else
        let inputs: [CGEventType] = [.mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown, .flagsChanged]
        let idle = inputs.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
        return idle < 120
        #endif
    }
}

extension PlatformImage {
    /// A decoded bitmap as an image, one pixel per point.
    static func bitmap(_ image: CGImage) -> PlatformImage {
        #if os(iOS)
        return UIImage(cgImage: image)
        #else
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        #endif
    }

    /// The size a transcript tile is laid out from: the image's pixels as points.
    var tileSize: CGSize {
        #if os(iOS)
        return size
        #else
        // NSImage.size follows the file's DPI (a Retina screenshot reports half its pixels)
        if let rep = representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        }
        return size
        #endif
    }
}

#if os(macOS)
extension NSImage {
    var cgImage: CGImage? { cgImage(forProposedRect: nil, context: nil, hints: nil) }
}
#endif

extension Image {
    init(platformImage: PlatformImage) {
        #if os(iOS)
        self.init(uiImage: platformImage)
        #else
        self.init(nsImage: platformImage)
        #endif
    }
}

extension Color {
    /// The system's fills and separator, which UIKit and AppKit keep under different names.
    static var secondaryFill: Color {
        #if os(iOS)
        return Color(uiColor: .secondarySystemFill)
        #else
        return Color(nsColor: .secondarySystemFill)
        #endif
    }

    static var tertiaryFill: Color {
        #if os(iOS)
        return Color(uiColor: .tertiarySystemFill)
        #else
        return Color(nsColor: .tertiarySystemFill)
        #endif
    }

    static var separatorLine: Color {
        #if os(iOS)
        return Color(uiColor: .separator)
        #else
        return Color(nsColor: .separatorColor)
        #endif
    }
}

extension ToolbarItemPlacement {
    /// The leading and trailing ends of the bar above the content: the navigation bar on iPhone, the window toolbar
    /// on the Mac.
    static var leadingBar: ToolbarItemPlacement {
        #if os(iOS)
        return .topBarLeading
        #else
        return .navigation
        #endif
    }

    static var trailingBar: ToolbarItemPlacement {
        #if os(iOS)
        return .topBarTrailing
        #else
        return .primaryAction
        #endif
    }
}

extension View {
    /// A small centred title on iPhone. The Mac's title bar has only one kind.
    func inlineNavigationTitle() -> some View {
        #if os(iOS)
        return navigationBarTitleDisplayMode(.inline)
        #else
        return self
        #endif
    }

    /// How tall a sheet stands: detents on iPhone. A Mac sheet takes the size of its content, so there it gets a
    /// fixed one (taller when the sheet only ever opens large).
    func sheetDetents(_ detents: Set<PresentationDetent>) -> some View {
        #if os(iOS)
        return presentationDetents(detents)
        #else
        let tall = !detents.contains(.medium)
        return frame(width: tall ? 640 : 540, height: tall ? 680 : 520)
        #endif
    }

    /// A sheet or cover that zooms out of the control that opened it (iPhone). The Mac has no zoom transition.
    func zoomTransition(sourceID: String, in namespace: Namespace.ID) -> some View {
        #if os(iOS)
        return navigationTransition(.zoom(sourceID: sourceID, in: namespace))
        #else
        return self
        #endif
    }

    /// A Menu whose label is one of Leash's own chips or glyphs: on the Mac a menu otherwise draws the system's
    /// pull-down button around it.
    func customLabelMenu() -> some View {
        #if os(iOS)
        return self
        #else
        return menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        #endif
    }
}
