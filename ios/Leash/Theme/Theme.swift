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
        static let sidebarTitle = Font.system(size: 13.5, weight: .medium)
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

/// Gradient + soft accent glow (+ a fixed starfield in dark mode).
struct SpaceBackground: View {
    var stars = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency {
            Theme.bgBase.ignoresSafeArea()
        } else {
            ZStack {
                LinearGradient(colors: [Theme.bgBase, Color(paletteHex: scheme == .dark ? LeashPalette.bgGradientEnd.dark : LeashPalette.bgGradientEnd.light)],
                               startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [Theme.accent.opacity(0.10), .clear], center: .topTrailing, startRadius: 0, endRadius: 320)
                if stars && scheme == .dark { Starfield() }
            }
            .ignoresSafeArea()
        }
    }
}

struct Starfield: View {
    var body: some View {
        Canvas { ctx, size in
            var rng = SeededRandom(seed: 42)
            for _ in 0..<60 {
                let x = rng.next() * size.width, y = rng.next() * size.height
                let r = 0.5 + rng.next() * 0.25
                let o = 0.25 + rng.next() * 0.35
                ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r * 2, height: r * 2)), with: .color(.white.opacity(o)))
            }
        }
        .allowsHitTesting(false)
    }
}

struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double((state >> 33) & 0xFFFFFF) / Double(0xFFFFFF)
    }
}

// MARK: - Motion

/// The app's only animation vocabulary. Every withAnimation / .animation / .transition uses these, so trays,
/// disclosures and small state changes move the same way everywhere. With Reduce Motion on, movement becomes
/// a short cross-fade (Apple HIG).
enum Motion {
    private static var reduced: Bool { Platform.reduceMotion }

    // The curves themselves are in `LeashMotionCurves` (SharedDesign), shared with the watch and the Live Activity.
    /// Things entering or leaving the layout: trays, banners, the scroll-to-bottom button.
    static var layout: Animation { LeashMotionCurves.layout(reduced: reduced) }
    /// Expanding and collapsing rows, checklists, details.
    static var disclose: Animation { LeashMotionCurves.disclose(reduced: reduced) }
    /// Small state feedback: enabled ↔ disabled, a label or symbol changing.
    static var quick: Animation { LeashMotionCurves.quick(reduced: reduced) }
    /// Touch-down feedback on custom buttons: in fast, settles without a bounce.
    static var press: Animation { LeashMotionCurves.press(reduced: reduced) }

    /// Glass docked above the composer (approval / question trays): the glass itself materializes through
    /// `glassEffectTransition(.materialize)`; this is only for its contents.
    static var tray: AnyTransition { reduced ? .opacity : AnyTransition(.blurReplace) }
    /// Under the navigation bar (other-conversation banner).
    static var banner: AnyTransition { reduced ? .opacity : .move(edge: .top).combined(with: .opacity) }
    /// Content revealed by a disclosure.
    static var reveal: AnyTransition { reduced ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: -6)), removal: .opacity) }
    /// A control appearing in place (stop button, scroll button).
    static var pop: AnyTransition { reduced ? .opacity : .scale(scale: 0.9).combined(with: .opacity) }
    /// One line of text replaced by another (live status).
    static var swap: AnyTransition { reduced ? .opacity : AnyTransition(.blurReplace) }
    /// A message the user just sent rising from the composer into the transcript.
    static var sent: AnyTransition { reduced ? .opacity : .asymmetric(insertion: .offset(y: 24).combined(with: .opacity), removal: .opacity) }
    /// A secondary control sliding out from behind the control at its trailing side (stop next to send).
    static var trailingPop: AnyTransition { reduced ? .opacity : .scale(scale: 0.6, anchor: .trailing).combined(with: .opacity) }
}

// MARK: - Press feedback

/// Touch-down feedback for custom (otherwise `.plain`) buttons, so they answer a press the way system buttons do:
/// the label shrinks slightly and dims, then springs back on release. With Reduce Motion on, it only dims.
/// The label is used as is: its own `contentShape` still decides the hit area, and the disabled look is left to the
/// label (as with `.plain`).
///
/// - Compact controls (circles, chips, small icons): `.buttonStyle(.pressable)`.
/// - Full-width rows: `.buttonStyle(.pressable(scale: 0.98))`.
/// - Text links and disclosure headers, where scaling a block of text would wobble: `.pressable(scale: 1)` (dims only).
/// - Not for Menus, `.glassEffect(.interactive())` controls (glass has its own press response) or List rows.
struct PressableButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        PressableButtonLabel(label: configuration.label, pressed: configuration.isPressed, scale: scale)
    }
}

/// Reads Reduce Motion from the environment (a nested view, so the value is current inside the style).
private struct PressableButtonLabel: View {
    let label: ButtonStyleConfiguration.Label
    let pressed: Bool
    let scale: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var currentScale: CGFloat { pressed && !reduceMotion ? scale : 1 }

    var body: some View {
        label
            .scaleEffect(currentScale)
            .opacity(pressed ? 0.85 : 1)
            .animation(Motion.press, value: pressed)
    }
}

extension ButtonStyle where Self == PressableButtonStyle {
    /// Shrink-and-dim press feedback for a compact custom control.
    static var pressable: PressableButtonStyle { .init() }
    /// Press feedback with a custom shrink: 0.98 for full-width rows, 1 to only dim.
    static func pressable(scale: CGFloat) -> PressableButtonStyle { .init(scale: scale) }
}

// MARK: - Activity

/// The system activity indicator, sized for the line it sits in. (Replaces the old orbiting dot.)
struct ActivitySpinner: View {
    var size: CGFloat = 16
    var color: Color = Theme.textSecondary

    var body: some View {
        ProgressView()
            .progressViewStyle(.circular)
            .controlSize(size < 15 ? .mini : (size < 21 ? .small : .regular))
            .tint(color)
            .frame(width: size, height: size)
            .accessibilityLabel("Working")
    }
}

/// A soft highlight sweeping across text, like Apple Intelligence's "thinking" labels.
/// The band is painted source-atop onto the content's own pixels: masking with a second copy of the content laid it
/// out again, and a middle-truncated or mid-transition line came out different there, leaving ghost glyphs.
struct Shimmer: ViewModifier {
    /// Half accent, half ink: the band carries the live glyph's hue across the words.
    static let glint = Theme.accent.mix(with: Theme.textPrimary, by: 0.5)
    static let period = 2.0

    /// The band at `date` in a span `span` wide: its leading edge (0 = the span's leading edge) and its width.
    /// Everything that catches the band reads it from here, on the same clock, so it is one band wherever it lands.
    static func band(span: CGFloat, at date: Date) -> (lead: CGFloat, width: CGFloat) {
        let t = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
        let width = max(span * 0.45, 60)
        return (-width + (span + width * 2) * t, width)
    }

    var active = true
    /// Where this content starts inside the span the band crosses: `LiveDots` before the words shares the sweep.
    var leadingInset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if active && !reduceMotion {
            content.overlay {
                TimelineView(.animation) { tl in
                    GeometryReader { g in
                        let band = Shimmer.band(span: leadingInset + g.size.width, at: tl.date)
                        LinearGradient(colors: [.clear, Shimmer.glint.opacity(0.9), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: band.width)
                            .offset(x: band.lead - leadingInset)
                    }
                }
                .blendMode(.sourceAtop)
                .allowsHitTesting(false)
            }
            .compositingGroup()
        } else {
            content
        }
    }
}

extension View {
    func shimmer(_ active: Bool = true, leadingInset: CGFloat = 0) -> some View {
        modifier(Shimmer(active: active, leadingInset: leadingInset))
    }
}

/// A live turn's glyph: 21 accent dots (a 5×5 grid without its corners, round like the rings it hands off to)
/// that swell as the header's shimmer band passes over them on its way into the words. No clock of its own: it reads
/// `Shimmer.band` on the same span, so glyph and words carry one band of light. With Reduce Motion the band is off;
/// the whole glyph only breathes in opacity on the same period. Boxed and baseline-aligned as the symbol it stands in
/// for, so the row never reflows; sized by the environment's font.
struct LiveDots: View {
    /// Width of the words the band crosses after the glyph, and where they start, from the glyph column's leading edge.
    var textWidth: CGFloat
    var textInset: CGFloat
    /// The column the glyph is centred in (the band's span starts at its leading edge).
    var columnWidth: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Image(systemName: "smallcircle.filled.circle")
            .hidden()
            .overlay {
                TimelineView(.animation) { tl in
                    Canvas { ctx, size in draw(&ctx, size: size, date: tl.date) }
                }
            }
            .accessibilityHidden(true)   // the header already says "Working"
    }

    private func draw(_ ctx: inout GraphicsContext, size: CGSize, date: Date) {
        let pitch = min(size.width, size.height) / 5
        let origin = CGPoint(x: (size.width - pitch * 5) / 2, y: (size.height - pitch * 5) / 2)
        let pad = (columnWidth - size.width) / 2          // the canvas's leading edge inside the column
        let base = contrast == .increased ? 0.7 : 0.5
        let band = Shimmer.band(span: textInset + textWidth, at: date)
        // Reduce Motion: no sweep, one opacity breath for the whole glyph
        let t = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Shimmer.period) / Shimmer.period
        let breath = max(base, 0.55) + (1 - max(base, 0.55)) * (0.5 - 0.5 * cos(2 * .pi * t))
        for row in 0..<5 {
            for col in 0..<5 where !((row == 0 || row == 4) && (col == 0 || col == 4)) {
                let c = CGPoint(x: origin.x + (CGFloat(col) + 0.5) * pitch, y: origin.y + (CGFloat(row) + 0.5) * pitch)
                var v = 0.0                                // how lit: the band's own triangle, 0 at its edges, 1 mid-band
                if !reduceMotion {
                    let u = Double((pad + c.x - band.lead) / band.width)
                    v = max(0, 1 - abs(2 * u - 1))
                }
                let d = pitch * (0.5 + 0.29 * v)          // 1.4pt → 2.2pt at a 2.8pt pitch: dots never touch
                let opacity = reduceMotion ? breath : base + (1 - base) * v
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)),
                         with: .color(Theme.accent.opacity(opacity)))
            }
        }
    }
}

/// Small progress ring (quota, context, steps).
struct RingGauge: View {
    var fraction: Double?        // nil = unknown (dashed)
    var size: CGFloat = 14
    var lineWidth: CGFloat = 2
    var tint: Color = Theme.accent

    var body: some View {
        ZStack {
            Circle().stroke(Theme.textTertiary.opacity(0.35), style: StrokeStyle(lineWidth: lineWidth, dash: fraction == nil ? [2, 2] : []))
            if let f = fraction {
                Circle().trim(from: 0, to: max(0.02, min(1, f)))
                    .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .frame(width: size, height: size)
    }
}

/// "12.4k", "1.2M"
func compactNumber(_ n: Int) -> String {
    let d = Double(n)
    if d >= 1_000_000 { return String(format: d >= 10_000_000 ? "%.0fM" : "%.1fM", d / 1_000_000) }
    if d >= 1_000 { return String(format: d >= 10_000 ? "%.0fk" : "%.1fk", d / 1_000) }
    return "\(n)"
}

/// "48s", "2m 14s", "1h 3m" — localized by the system ("2分钟14秒").
func durationText(_ seconds: Double) -> String {
    let s = max(0, Int64(seconds.rounded()))
    return Duration.seconds(s).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2))
}
