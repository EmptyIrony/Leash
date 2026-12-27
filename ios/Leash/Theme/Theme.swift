import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

// "Orbit" design tokens: a dark instrument panel floating over deep space. The values live in `LeashPalette`
// (SharedDesign), shared with the watch and the Live Activity.
extension Color {
    /// A dynamic colour: the role's light value in light mode, its dark value in dark mode.
    init(palette p: PaletteColor) {
        #if os(iOS)
        self.init(uiColor: UIColor { t in
            t.userInterfaceStyle == .dark ? UIColor(hex: p.dark, alpha: CGFloat(p.darkAlpha)) : UIColor(hex: p.light, alpha: CGFloat(p.lightAlpha))
        })
        #else
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(hex: p.dark, alpha: CGFloat(p.darkAlpha)) : NSColor(hex: p.light, alpha: CGFloat(p.lightAlpha))
        })
        #endif
    }
}

#if os(iOS)
extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}
#else
extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}
#endif

enum Theme {
    static let bgBase = Color(palette: LeashPalette.bgBase)
    #if os(macOS)
    // "Crisp Mac" (docs/mac-ui-redesign.md): solid neutral surfaces and higher-contrast inks on the Mac only; the
    // phone, the watch and the Live Activity keep LeashPalette's values.
    static let bgRaised = Color(palette: PaletteColor(light: 0xFFFFFF, dark: 0x1A1D26))
    static let bgSunken = Color(palette: PaletteColor(light: 0xF7F8FA, dark: 0x161820))
    #else
    static let bgRaised = Color(palette: LeashPalette.bgRaised)
    static let bgSunken = Color(palette: LeashPalette.bgSunken)
    #endif
    static let hairline = Color(palette: LeashPalette.hairline)
    #if os(macOS)
    static let textPrimary = Color(palette: PaletteColor(light: 0x111318, dark: 0xF2F4F8))
    static let textSecondary = Color(palette: PaletteColor(light: 0x4B5263, dark: 0xA4AABF))
    /// ≥ 4.5:1 on the white canvas (WCAG AA), for stats, timestamps and counts.
    static let textTertiary = Color(palette: PaletteColor(light: 0x6E7485, dark: 0x7B8299))
    #else
    static let textPrimary = Color(palette: LeashPalette.textPrimary)
    static let textSecondary = Color(palette: LeashPalette.textSecondary)
    static let textTertiary = Color(palette: LeashPalette.textTertiary)
    #endif
    static let thoughtInk = Color(palette: LeashPalette.thoughtInk)
    static let accent = Color(palette: LeashPalette.accent)
    static let running = Color(palette: LeashPalette.running)
    static let attention = Color(palette: LeashPalette.attention)
    static let success = Color(palette: LeashPalette.success)
    static let danger = Color(palette: LeashPalette.danger)
    static let turbo = Color(palette: LeashPalette.turbo)
    #if os(macOS)
    static let codeInk = Color(palette: PaletteColor(light: 0x3730A3, dark: 0xB9BDFF))
    static let codeBg = Color(palette: PaletteColor(light: 0xF0F1F7, dark: 0xFFFFFF, darkAlpha: 0.09))
    #else
    static let codeInk = Color(palette: LeashPalette.codeInk)
    static let codeBg = Color(palette: LeashPalette.codeBg)
    #endif
    /// "!" shell mode (composer, command bubbles).
    static let shell = Color(palette: LeashPalette.shell)

    private static let agentClaude = Color(palette: LeashPalette.agentClaude)
    private static let agentCodex = Color(palette: LeashPalette.agentCodex)
    private static let agentAgy = Color(palette: LeashPalette.agentAgy)

    /// An agent's own tint (Team accents only; see LeashPalette): the accent for an agent without one.
    static func agentTint(for id: String) -> Color {
        switch id {
        case "claude": agentClaude
        case "codex": agentCodex
        case "agy": agentAgy
        default: accent
        }
    }

    #if os(macOS)
    // MARK: Crisp Mac surfaces
    /// The chat's canvas: plain white / deep neutral, no gradient behind the text.
    static let macCanvas = Color(palette: PaletteColor(light: 0xFFFFFF, dark: 0x13151B))
    /// A sent prompt's card in the transcript.
    static let macPromptBg = Color(palette: PaletteColor(light: 0xF4F5F8, dark: 0x1C1F29))
    static let macPromptBorder = Color(palette: PaletteColor(light: 0xE6E8F0, dark: 0xFFFFFF, darkAlpha: 0.08))
    /// The composer and the trays docked above it.
    static let macCardBg = Color(palette: PaletteColor(light: 0xFFFFFF, dark: 0x1A1D26))
    static let macCardBorder = Color(palette: PaletteColor(light: 0xD5D9E4, dark: 0xFFFFFF, darkAlpha: 0.12))
    /// Code blocks, diffs, shell output, the changes row.
    static let macSunkenBg = Color(palette: PaletteColor(light: 0xF7F8FA, dark: 0x161820))
    static let macSunkenBorder = Color(palette: PaletteColor(light: 0xE4E6EE, dark: 0xFFFFFF, darkAlpha: 0.08))
    /// Pointer hover on rows and flat controls.
    static let macHoverBg = Color(palette: PaletteColor(light: 0x0F172A, dark: 0xFFFFFF, lightAlpha: 0.05, darkAlpha: 0.07))
    /// A selected sidebar row: a calm tint instead of the solid accent.
    static let macSelectedBg = Color(palette: PaletteColor(light: 0x4B50E6, dark: 0x8088FF, lightAlpha: 0.11, darkAlpha: 0.16))
    /// A sidebar row's title under its parent: one step quieter than the parent's, still far over 4.5:1.
    static let macSidebarChild = textPrimary.opacity(0.86)
    /// What stands on the attention colour: white on its amber in the dark is hard to read.
    static let macOnAttention = Color(palette: PaletteColor(light: 0xFFFFFF, dark: 0x1A1204))
    /// Title bar separator, composer and table rules.
    static let macHairline = Color(palette: PaletteColor(light: 0xE6E8EF, dark: 0xFFFFFF, darkAlpha: 0.09))
    #endif

    #if os(iOS)
    /// Reading size for agent text (a notch below .body keeps long answers calm).
    static let readingSize: CGFloat = 16
    /// The transcript and the composer span the screen.
    static let readingWidth: CGFloat = .infinity
    #else
    /// Reading size for agent text: 15 pt (the Mac's .body is 13), plus the View menu's text zoom (⌘+ / ⌘−).
    static var readingSize: CGFloat { 15 + MacTextScale.shared.delta }
    /// In a wide window the transcript and the composer keep to a readable column.
    static let readingWidth: CGFloat = 700
    #endif

    #if os(macOS)
    // the Mac's .footnote / .caption2 are 10 pt: too small and soft for code, commands and stats
    static let mono = Font.system(size: 12, design: .monospaced)
    static let monoSmall = Font.system(size: 11.5, design: .monospaced)
    #else
    static let mono = Font.system(.footnote, design: .monospaced)
    static let monoSmall = Font.system(.caption2, design: .monospaced)
    #endif

    #if os(macOS)
    /// The Mac's type scale. Semantic styles map 3–4 pt smaller on the Mac than on the iPhone (.subheadline 11 pt,
    /// .footnote / .caption 10 pt), so the Mac names its sizes. Reading text follows the text zoom fully, the
    /// transcript's secondary lines by half; window chrome (sidebar, composer controls, stats) stays put.
    enum MacFont {
        static var zoom: CGFloat { MacTextScale.shared.delta }

        static var reading: Font { .system(size: Theme.readingSize) }
        static let readingLineSpacing: CGFloat = 5.5
        static func heading(_ level: Int) -> Font {
            .system(size: (level == 1 ? 19 : (level == 2 ? 17 : 15.5)) + zoom, weight: .semibold)
        }
        /// Inline code: 2 pt under the text around it.
        static func inlineCodeSize(reading size: CGFloat) -> CGFloat { size - 2 }
        static var codeBlock: Font { .system(size: 13.5 + zoom, design: .monospaced) }
        /// Code block language, diff and shell headers.
        static var codeMeta: Font { .system(size: 11.5 + zoom / 2, weight: .medium) }
        static var codeMetaMono: Font { .system(size: 11.5 + zoom / 2, weight: .regular, design: .monospaced) }
        static var composer: Font { .system(size: 14.5 + zoom) }
        static var composerMono: Font { .system(size: 14 + zoom, design: .monospaced) }
        static var composerNSFont: NSFont { .systemFont(ofSize: 14.5 + zoom) }
        static var composerMonoNSFont: NSFont { .monospacedSystemFont(ofSize: 14 + zoom, weight: .regular) }
        static let composerControl = Font.system(size: 12, weight: .medium)
        static let composerStatus = Font.system(size: 12, weight: .medium)
        static var activityHeader: Font { .system(size: 12.5 + zoom / 2, weight: .medium) }
        static var activityDetail: Font { .system(size: 12 + zoom / 2) }
        static var stepTitle: Font { .system(size: 12.5 + zoom / 2) }
        static var stepMono: Font { .system(size: 12 + zoom / 2, design: .monospaced) }
        static var toolOutput: Font { .system(size: 12.5 + zoom / 2, design: .monospaced) }
        static var changesTitle: Font { .system(size: 13 + zoom / 2, weight: .medium) }
        static var promptMono: Font { .system(size: 13.5 + zoom, design: .monospaced) }
        static var commandMono: Font { .system(size: 12.5 + zoom / 2, design: .monospaced) }
        static var diff: Font { .system(size: 12.5 + zoom / 2, design: .monospaced) }
        static let stats = Font.system(size: 11.5, design: .monospaced)
        /// Timestamps, notices, captions in the transcript and trays.
        static let meta = Font.system(size: 11.5)
        static let sidebarSection = Font.system(size: 12, weight: .semibold)
        static let sidebarTitle = Font.system(size: 13)
        static let sidebarMeta = Font.system(size: 11.5)
        static let sidebarFooter = Font.system(size: 11.5).monospacedDigit()
        static let trayTitle = Font.system(size: 13.5, weight: .semibold)
        static let trayBody = Font.system(size: 13)
        static let trayDetail = Font.system(size: 12)
    }
    #endif

    /// Corner radii by role (always drawn continuous). Pills, capsules and circles are shapes, not radii.
    #if os(macOS)
    /// The Mac's desktop geometry: tighter radii, no bubble tail.
    enum Radius {
        /// Floating chrome (Liquid Glass): a touch rounder than content so the glass refracts cleanly at its edge.
        static let composer: CGFloat = 16
        static let tray: CGFloat = 14
        static let bubble: CGFloat = 10
        static let bubbleTail: CGFloat = 10
        static let card: CGFloat = 10
        static let row: CGFloat = 8
        static let inset: CGFloat = 8
    }
    #else
    enum Radius {
        /// The composer's glass slab.
        static let composer: CGFloat = 26
        /// Glass trays docked above the composer: approval / question, queue, side question, command palette.
        static let tray: CGFloat = 22
        /// A sent message bubble; `bubbleTail` is its corner nearest the sender.
        static let bubble: CGFloat = 20
        static let bubbleTail: CGFloat = 6
        /// Raised blocks in the transcript: plan, tables, quota, load and lock notices; images in a bubble.
        static let card: CGFloat = 16
        /// Selectable rows, chips, thumbnails and inline images.
        static let row: CGFloat = 12
        /// Sunken boxes inside content: code blocks, diffs, shell output, inline errors.
        static let inset: CGFloat = 10
    }
    #endif
}

#if os(macOS)
/// The View menu's text zoom (⌘+ / ⌘− / ⌘0): whole points added to reading text, -1…3, remembered across launches.
/// Views read `delta` (through `Theme.readingSize` / `Theme.MacFont`) in their body, so a change redraws them.
@Observable
final class MacTextScale {
    static let shared = MacTextScale()
    static let range = -1...3
    private static let key = "macTextZoomStep"

    private(set) var step: Int
    var delta: CGFloat { CGFloat(step) }

    private init() {
        step = min(max(UserDefaults.standard.integer(forKey: Self.key), Self.range.lowerBound), Self.range.upperBound)
    }

    func zoomIn() { set(step + 1) }
    func zoomOut() { set(step - 1) }
    func reset() { set(0) }

    private func set(_ value: Int) {
        let clamped = min(max(value, Self.range.lowerBound), Self.range.upperBound)
        guard clamped != step else { return }
        step = clamped
        UserDefaults.standard.set(clamped, forKey: Self.key)
    }
}
#endif

extension View {
    /// Uppercase, tracked, expanded section label.
    func sectionLabelStyle() -> some View {
        #if os(macOS)
        self.font(Theme.MacFont.sidebarSection).textCase(nil).foregroundStyle(Theme.textSecondary)
        #else
        self.font(.subheadline.weight(.semibold)).textCase(nil).foregroundStyle(Theme.textSecondary)
        #endif
    }

    #if os(macOS)
    /// What docks above the Mac's composer (approval, question, queue, side question, subagents, commands): floating
    /// chrome, so Liquid Glass like the composer, with an optional edge stroke. The transcript under it stays solid.
    func macDockedCard(tint: Color = .clear, border: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.tray, style: .continuous)
        return self
            .clipShape(shape)
            .glassEffect(.regular.tint(tint), in: .rect(cornerRadius: Theme.Radius.tray))
            .overlay {
                if let border {
                    shape.strokeBorder(border, lineWidth: 1).allowsHitTesting(false)
                }
            }
    }
    #endif
}

#if os(macOS)
/// Tracks pointer hover for a flat Mac control (rows, toolbar pills); the fill comes and goes quickly.
struct MacHoverFill: ViewModifier {
    var cornerRadius: CGFloat = 7
    var active = false
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(active ? Theme.macSelectedBg : (hovering ? Theme.macHoverBg : Color.clear)))
            .onHover { hovering = $0 }
            .animation(Motion.quick, value: hovering)
    }
}

extension View {
    func macHover(cornerRadius: CGFloat = 7, active: Bool = false) -> some View {
        modifier(MacHoverFill(cornerRadius: cornerRadius, active: active))
    }
}
#endif

/// "12k", "1.2M", "13.8B", "124B"
func compactNumber(_ n: Int) -> String {
    let d = Double(n)
    if d >= 9_999_500_000 { return String(format: d >= 99_950_000_000 ? "%.0fB" : "%.1fB", d / 1_000_000_000) }
    if d >= 1_000_000 { return String(format: d >= 10_000_000 ? "%.0fM" : "%.1fM", d / 1_000_000) }
    if d >= 1_000 { return String(format: d >= 10_000 ? "%.0fk" : "%.1fk", d / 1_000) }
    return "\(n)"
}

/// "48s", "2m 14s", "1h 3m" — localized by the system ("2分钟14秒").
func durationText(_ seconds: Double) -> String {
    let s = max(0, Int64(seconds.rounded()))
    return Duration.seconds(s).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2))
}
