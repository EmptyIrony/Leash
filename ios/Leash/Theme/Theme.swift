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

/// A specular optical glint sweeping across live status text on the same clock as `LiveDots`.
/// Painted source-atop onto the content's own pixels so middle-truncated or transitioning lines never ghost.
struct Shimmer: ViewModifier {
    static let period: Double = 2.4
    private static let sweepStart: Double = 0.16
    private static let sweepEnd: Double = 0.88

    /// Normalized cycle phase in [0, 1) on the shared master clock.
    static func phase(at date: Date) -> Double {
        let raw = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
        return raw < 0 ? raw + 1 : raw
    }

    /// Eased sweep progress in [0, 1] inside the active window (smoothstep with calm breathing pause).
    static func sweepProgress(phase t: Double) -> Double {
        if t <= sweepStart { return 0 }
        if t >= sweepEnd { return 1 }
        let u = (t - sweepStart) / (sweepEnd - sweepStart)
        return u * u * (3 - 2 * u)
    }

    /// The band at `phase` in a span `span` wide: its leading edge (0 = the span's leading edge) and its width.
    static func band(span: CGFloat, phase t: Double) -> (lead: CGFloat, width: CGFloat) {
        let p = sweepProgress(phase: t)
        let width = max(span * 0.56, 76)
        return (-width + (span + width * 2) * CGFloat(p), width)
    }

    static func band(span: CGFloat, at date: Date) -> (lead: CGFloat, width: CGFloat) {
        band(span: span, phase: phase(at: date))
    }

    var active = true
    /// Where this content starts inside the span the band crosses.
    var leadingInset: CGFloat = 0
    /// Optional fixed phase (0..<1) for previews and deterministic renders.
    var fixedPhase: Double? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    private var gradient: LinearGradient {
        if scheme == .dark {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: Theme.accent.opacity(0.42), location: 0.26),
                    .init(color: Color(paletteHex: 0xF0FBFF, opacity: 0.98), location: 0.50),
                    .init(color: Theme.running.opacity(0.62), location: 0.74),
                    .init(color: .clear, location: 1.0),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        } else {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: Theme.accent.opacity(0.45), location: 0.24),
                    .init(color: Color(paletteHex: 0x0EA5C6, opacity: 0.96), location: 0.50),
                    .init(color: Theme.accent.opacity(0.50), location: 0.76),
                    .init(color: .clear, location: 1.0),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
    }

    func body(content: Content) -> some View {
        if active && !reduceMotion {
            content.overlay {
                Group {
                    if let fixedPhase {
                        sweepLayer(phase: fixedPhase)
                    } else {
                        TimelineView(.animation) { tl in
                            sweepLayer(phase: Shimmer.phase(at: tl.date))
                        }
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

    private func sweepLayer(phase: Double) -> some View {
        GeometryReader { g in
            let band = Shimmer.band(span: leadingInset + g.size.width, phase: phase)
            gradient
                .frame(width: band.width)
                .offset(x: band.lead - leadingInset)
        }
    }
}

extension View {
    func shimmer(_ active: Bool = true, leadingInset: CGFloat = 0, fixedPhase: Double? = nil) -> some View {
        modifier(Shimmer(active: active, leadingInset: leadingInset, fixedPhase: fixedPhase))
    }
}

/// Leash's Orbit telemetry micro-matrix: 21 micro-squircle LED cells (a concentric 5×5 circular aperture with a center
/// nucleus, 8-cell inner ring, and 12-cell outer rim). A clockwise orbital comet with phosphor trail, a counter-rotating
/// inner harmonic, and a periodic core-to-rim radial ping run continuously on `Shimmer.period`, handing energy directly
/// into the synchronized text shimmer. With Reduce Motion, the aperture holds a calm concentric glow that breathes softly.
struct LiveDots: View {
    var textWidth: CGFloat = 0
    var textInset: CGFloat = 0
    var columnWidth: CGFloat = 18
    /// Explicit square dimension when used inside `OrbitLivePill`; nil sizes to the environment font.
    var size: CGFloat? = nil
    /// Optional fixed phase (0..<1) for deterministic renders and previews.
    var fixedPhase: Double? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Group {
            if let size {
                matrixCanvas.frame(width: size, height: size)
            } else {
                Image(systemName: "smallcircle.filled.circle")
                    .hidden()
                    .overlay { matrixCanvas }
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private var matrixCanvas: some View {
        if let fixedPhase {
            Canvas { ctx, sz in draw(&ctx, size: sz, phase: fixedPhase) }
        } else {
            TimelineView(.animation) { tl in
                Canvas { ctx, sz in draw(&ctx, size: sz, phase: Shimmer.phase(at: tl.date)) }
            }
        }
    }

    /// Evaluates one cell's normalized energy [0, 1] and cyan-vs-indigo temperature [0, 1].
    static func cellState(row: Int, col: Int, phase t: Double, reduceMotion: Bool) -> (energy: Double, temp: Double) {
        let dx = Double(col) - 2.0
        let dy = Double(row) - 2.0
        let r = hypot(dx, dy)

        if reduceMotion {
            let breath = 0.5 + 0.5 * sin(2 * .pi * t - .pi / 2)
            let radial = exp(-pow(r / 1.85, 2))
            let energy = min(1.0, (0.28 + 0.62 * radial) * (0.68 + 0.32 * breath))
            return (energy, 0.35 + 0.45 * radial)
        }

        let angle = atan2(dy, dx)

        // 1. Outer orbital comet (clockwise, passes 3 o'clock at t = 0.25 to launch the shimmer)
        let alpha1 = 2 * .pi * t - .pi / 2
        let signed1 = atan2(sin(alpha1 - angle), cos(alpha1 - angle))
        let comet1 = signed1 >= 0 ? exp(-signed1 / 1.05) : exp(-pow(signed1 / 0.28, 2))
        let outerMask = exp(-pow((r - 2.08) / 0.52, 2))
        let outerEnergy = outerMask * comet1 * 0.94

        // 2. Inner counter-rotating harmonic (gentle intelligent interference)
        let alpha2 = -2 * .pi * t + .pi / 4
        let signed2 = atan2(sin(alpha2 - angle), cos(alpha2 - angle))
        let comet2 = signed2 >= 0 ? exp(-signed2 / 1.15) : exp(-pow(signed2 / 0.35, 2))
        let innerMask = exp(-pow((r - 1.18) / 0.50, 2))
        let innerEnergy = innerMask * comet2 * 0.72

        // 3. Center nucleus pulse & outward radial ping (t = 0.05..0.48)
        let coreGather = r < 0.1 ? (0.42 + 0.54 * (0.5 + 0.5 * cos(2 * .pi * (t - 0.14)))) : 0.0
        var ping = 0.0
        if t >= 0.05 && t <= 0.49 {
            let u = (t - 0.05) / 0.44
            let waveR = u * 2.75
            let env = sin(.pi * u)
            ping = 0.80 * env * exp(-pow((r - waveR) / 0.52, 2))
        }

        let energy = min(1.0, max(outerEnergy, max(innerEnergy, max(ping, coreGather))))
        let cyanSignal = max(outerEnergy, ping)
        let indigoSignal = max(innerEnergy, coreGather * 0.5)
        let temp = (cyanSignal + indigoSignal) > 0.001
            ? min(1.0, max(0.0, cyanSignal / (cyanSignal + indigoSignal * 0.85)))
            : 0.5
        return (energy, temp)
    }

    private func draw(_ ctx: inout GraphicsContext, size: CGSize, phase t: Double) {
        let pitch = min(size.width, size.height) / 5
        let origin = CGPoint(x: (size.width - pitch * 5) / 2, y: (size.height - pitch * 5) / 2)
        let isDark = scheme == .dark
        let substrateAlpha = (isDark ? 0.15 : 0.14) + (contrast == .increased ? 0.08 : 0)

        for row in 0..<5 {
            for col in 0..<5 where !((row == 0 || row == 4) && (col == 0 || col == 4)) {
                let cx = origin.x + (CGFloat(col) + 0.5) * pitch
                let cy = origin.y + (CGFloat(row) + 0.5) * pitch
                let (energy, temp) = Self.cellState(row: row, col: col, phase: t, reduceMotion: reduceMotion)

                // Soft emissive bloom behind active cells (zero blur-filter cost)
                if energy > 0.28 {
                    let haloStrength = (energy - 0.28) / 0.72
                    let haloAlpha = (isDark ? 0.30 : 0.18) * haloStrength * haloStrength
                    let haloRadius = pitch * (0.80 + 0.55 * CGFloat(energy))
                    let haloColor = cellColor(energy: energy, temp: temp, isDark: isDark)
                    let haloRect = CGRect(x: cx - haloRadius, y: cy - haloRadius, width: haloRadius * 2, height: haloRadius * 2)
                    ctx.fill(
                        Path(ellipseIn: haloRect),
                        with: .radialGradient(
                            Gradient(colors: [haloColor.opacity(haloAlpha), haloColor.opacity(0)]),
                            center: CGPoint(x: cx, y: cy),
                            startRadius: 0,
                            endRadius: haloRadius
                        )
                    )
                }

                // Precision micro-squircle cell: substrate always present, active light scales cleanly on top
                let d = pitch * (0.48 + 0.29 * CGFloat(energy))
                let rect = CGRect(x: cx - d / 2, y: cy - d / 2, width: d, height: d)
                let corner = d * 0.34
                let cellPath = Path(roundedRect: rect, cornerRadius: corner, style: .continuous)

                ctx.fill(cellPath, with: .color(Theme.accent.opacity(substrateAlpha)))

                if energy > 0.02 {
                    let activeAlpha = min(1.0, (isDark ? 0.20 : 0.24) + (isDark ? 0.80 : 0.76) * pow(energy, 0.84))
                    ctx.fill(cellPath, with: .color(cellColor(energy: energy, temp: temp, isDark: isDark).opacity(activeAlpha)))
                }
            }
        }
    }

    private func cellColor(energy: Double, temp: Double, isDark: Bool) -> Color {
        if isDark {
            // Orbit Indigo (#8088FF) → Orbit Cyan (#4FD8EE) → Starlight Ice (#EFFAFF)
            let base = lerpRGB(r0: 0.502, g0: 0.533, b0: 1.000, r1: 0.310, g1: 0.847, b1: 0.933, t: temp)
            let hot = max(0, (energy - 0.62) / 0.38)
            return lerpColor(base, r1: 0.937, g1: 0.980, b1: 1.000, t: hot * 0.88)
        } else {
            // Jewel Indigo (#4B50E6) → Orbit Cyan (#0A9CB8) → Backlit Cyan Core (#22C1DC)
            let base = lerpRGB(r0: 0.294, g0: 0.314, b0: 0.902, r1: 0.039, g1: 0.612, b1: 0.722, t: temp)
            let hot = max(0, (energy - 0.66) / 0.34)
            return lerpColor(base, r1: 0.133, g1: 0.757, b1: 0.863, t: hot * 0.65)
        }
    }

    private func lerpRGB(r0: Double, g0: Double, b0: Double, r1: Double, g1: Double, b1: Double, t: Double) -> (Double, Double, Double) {
        let c = min(1, max(0, t))
        return (r0 + (r1 - r0) * c, g0 + (g1 - g0) * c, b0 + (b1 - b0) * c)
    }

    private func lerpColor(_ c0: (Double, Double, Double), r1: Double, g1: Double, b1: Double, t: Double) -> Color {
        let k = min(1, max(0, t))
        return Color(.sRGB, red: c0.0 + (r1 - c0.0) * k, green: c0.1 + (g1 - c0.1) * k, blue: c0.2 + (b1 - c0.2) * k, opacity: 1)
    }
}

/// Sculpted Orbit telemetry capsule for live thinking/working rows: machined capsule shell, concentric circular optical
/// aperture well around the orbital matrix, directional hairline rim, and a synchronized traveling specular edge glint.
struct OrbitLivePill<Glyph: View, Content: View>: View {
    var blocked: Bool = false
    var compact: Bool = false
    var fixedPhase: Double? = nil
    @ViewBuilder var glyph: () -> Glyph
    @ViewBuilder var content: () -> Content

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var wellSize: CGFloat {
        #if os(macOS)
        compact ? 21 : 23
        #else
        compact ? 23 : 25
        #endif
    }

    private var edgePadding: CGFloat { compact ? 3.5 : 4 }

    var body: some View {
        let isDark = scheme == .dark
        HStack(spacing: compact ? 7 : 8) {
            ZStack {
                Circle()
                    .fill(apertureFill(isDark: isDark))
                    .overlay {
                        Circle()
                            .strokeBorder(apertureStroke(isDark: isDark), lineWidth: 0.6)
                    }
                glyph()
            }
            .frame(width: wellSize, height: wellSize)

            content()
        }
        .padding(.leading, edgePadding)
        .padding(.trailing, compact ? 10 : 12)
        .padding(.vertical, edgePadding)
        .background {
            Capsule()
                .fill(surfaceFill(isDark: isDark))
                .overlay {
                    // Subtle inner top sheen for crisp hardware tactility
                    Capsule()
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(isDark ? 0.08 : 0.85), .clear],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                        .padding(0.75)
                }
        }
        .overlay {
            Capsule()
                .strokeBorder(rimGradient(isDark: isDark), lineWidth: 0.85)
        }
        .overlay {
            if !blocked && !reduceMotion {
                Group {
                    if let fixedPhase {
                        edgeGlint(phase: fixedPhase, isDark: isDark)
                    } else {
                        TimelineView(.animation) { tl in
                            edgeGlint(phase: Shimmer.phase(at: tl.date), isDark: isDark)
                        }
                    }
                }
                .allowsHitTesting(false)
            }
        }
        .shadow(
            color: isDark ? Color.black.opacity(0.32) : Color(paletteHex: 0x0B1020, opacity: 0.055),
            radius: isDark ? 6 : 5,
            y: 2
        )
        .shadow(
            color: (blocked ? Theme.attention : (isDark ? Theme.running : Theme.accent)).opacity(isDark ? 0.09 : 0.055),
            radius: 11,
            y: 2
        )
    }

    private func surfaceFill(isDark: Bool) -> LinearGradient {
        if blocked {
            return LinearGradient(
                colors: isDark
                    ? [Color(paletteHex: 0x221A10), Color(paletteHex: 0x17120C)]
                    : [Color(paletteHex: 0xFFFBF3), Color(paletteHex: 0xFFF5E6)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        if isDark {
            return LinearGradient(
                colors: [Color(paletteHex: 0x171B2A), Color(paletteHex: 0x0F121D)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        #if os(macOS)
        return LinearGradient(
            colors: [Color(paletteHex: 0xF8F9FD), Color(paletteHex: 0xF1F3FA)],
            startPoint: .top,
            endPoint: .bottom
        )
        #else
        return LinearGradient(
            colors: [Color(paletteHex: 0xFFFFFF), Color(paletteHex: 0xF7F8FD)],
            startPoint: .top,
            endPoint: .bottom
        )
        #endif
    }

    private func apertureFill(isDark: Bool) -> Color {
        if blocked {
            return Theme.attention.opacity(isDark ? 0.16 : 0.13)
        }
        return isDark ? Color(paletteHex: 0x080A12, opacity: 0.80) : Color(paletteHex: 0xE9ECF7, opacity: 0.88)
    }

    private func apertureStroke(isDark: Bool) -> Color {
        if blocked {
            return Theme.attention.opacity(isDark ? 0.34 : 0.28)
        }
        return Theme.accent.opacity(isDark ? 0.22 : 0.16)
    }

    private func rimGradient(isDark: Bool) -> LinearGradient {
        if blocked {
            return LinearGradient(
                colors: [Theme.attention.opacity(isDark ? 0.48 : 0.42), Theme.attention.opacity(isDark ? 0.16 : 0.18)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        if isDark {
            return LinearGradient(
                stops: [
                    .init(color: Theme.running.opacity(0.32), location: 0.0),
                    .init(color: Theme.accent.opacity(0.24), location: 0.42),
                    .init(color: Color.white.opacity(0.08), location: 1.0),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        return LinearGradient(
            stops: [
                .init(color: Theme.accent.opacity(0.24), location: 0.0),
                .init(color: Theme.running.opacity(0.18), location: 0.42),
                .init(color: Color(paletteHex: 0x0B1020, opacity: 0.09), location: 1.0),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private func edgeGlint(phase: Double, isDark: Bool) -> some View {
        GeometryReader { g in
            let band = Shimmer.band(span: g.size.width, phase: phase)
            LinearGradient(
                colors: [
                    .clear,
                    (isDark ? Color(paletteHex: 0xB8F3FF) : Theme.running).opacity(isDark ? 0.56 : 0.42),
                    .clear,
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: band.width)
            .offset(x: band.lead)
        }
        .mask {
            LinearGradient(
                colors: [.white, .white.opacity(0.28)],
                startPoint: .top,
                endPoint: .bottom
            )
            .mask { Capsule().strokeBorder(lineWidth: 1.0) }
        }
    }
}

/// Delicate breathing cyan-indigo beacon dot for active mid-turn segment rows underneath the main telemetry pill.
struct OrbitLiveBeacon: View {
    var size: CGFloat = 5.5
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if reduceMotion {
            Circle()
                .fill(Theme.running.opacity(0.85))
                .frame(width: size, height: size)
        } else {
            TimelineView(.animation) { tl in
                let t = Shimmer.phase(at: tl.date)
                let wave = 0.5 + 0.5 * sin(2 * .pi * t - .pi / 2)
                let isDark = scheme == .dark
                ZStack {
                    Circle()
                        .fill(Theme.running.opacity((isDark ? 0.34 : 0.22) * wave))
                        .frame(width: size * (1.7 + 0.6 * wave), height: size * (1.7 + 0.6 * wave))
                    Circle()
                        .fill(Theme.accent.mix(with: Theme.running, by: 0.35 + 0.55 * wave))
                        .frame(width: size, height: size)
                }
                .frame(width: size * 2.4, height: size * 2.4)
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
