import SwiftUI

/// The size of an image tile: the image's pixels as points, never upscaled, fitted into the caps and the width offered.
/// The loaded tile and its placeholder both use it.
struct ImageFit: Layout {
    let pixelSize: CGSize
    let maxWidth: CGFloat
    let maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard pixelSize.width > 0, pixelSize.height > 0 else { return .zero }
        let width = min(maxWidth, proposal.width ?? maxWidth)
        let scale = max(0, min(1, width / pixelSize.width, maxHeight / pixelSize.height))
        return CGSize(width: pixelSize.width * scale, height: pixelSize.height * scale)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews { view.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }
}

/// A skeleton tile for an image on its way: same rounded corners and hairline border as `ImageTile`, soft neutral fill,
/// calm shimmer synced to `Shimmer`'s clock while on screen (still under Reduce Motion), and a quiet photo glyph + name.
struct ImageLoadingBox: View {
    static let defaultMaxWidth: CGFloat = 320
    static let defaultHeight: CGFloat = 180

    var fileName: String? = nil
    var cornerRadius: CGFloat = Theme.Radius.row
    /// Optional fixed shimmer phase (0..<1) for deterministic visual previews.
    var fixedPhase: Double? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var onScreen = false

    private var fillColor: Color {
        Theme.textPrimary.opacity(scheme == .dark ? 0.065 : 0.048)
    }

    private var sweepStops: [Gradient.Stop] {
        if scheme == .dark {
            [
                .init(color: .clear, location: 0.0),
                .init(color: Theme.accent.opacity(0.09), location: 0.24),
                .init(color: Color(paletteHex: 0xF0FBFF, opacity: 0.14), location: 0.50),
                .init(color: Theme.running.opacity(0.08), location: 0.76),
                .init(color: .clear, location: 1.0),
            ]
        } else {
            // Keep RGB near-white across every stop (never transparent black `.clear` or saturated low-alpha hues)
            // so straight-RGBA gradient interpolation cannot bleed dark/violet/teal stripes, and follow a raised-cosine
            // bell for zero visible edge.
            [
                .init(color: Color(paletteHex: 0xF8FAFF, opacity: 0.000), location: 0.00),
                .init(color: Color(paletteHex: 0xF7F9FF, opacity: 0.045), location: 0.12),
                .init(color: Color(paletteHex: 0xF9FAFF, opacity: 0.160), location: 0.25),
                .init(color: Color(paletteHex: 0xFDFEFF, opacity: 0.330), location: 0.37),
                .init(color: Color(paletteHex: 0xFFFFFF, opacity: 0.420), location: 0.50),
                .init(color: Color(paletteHex: 0xFBFEFF, opacity: 0.330), location: 0.63),
                .init(color: Color(paletteHex: 0xF6FCFE, opacity: 0.160), location: 0.75),
                .init(color: Color(paletteHex: 0xF6FCFE, opacity: 0.045), location: 0.88),
                .init(color: Color(paletteHex: 0xF6FCFE, opacity: 0.000), location: 1.00),
            ]
        }
    }

    private var cleanName: String? {
        guard let fileName else { return nil }
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            shape.fill(fillColor)
            if !reduceMotion {
                shimmerLayer
                    .clipShape(shape)
                    .allowsHitTesting(false)
            }
            centerLabel
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
        .overlay(shape.strokeBorder(Color.separatorLine, lineWidth: 0.5))
        .onAppear { onScreen = true }
        .onDisappear { onScreen = false }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(cleanName.map { Text("Loading image \($0)") } ?? Text("Loading image"))
    }

    @ViewBuilder private var shimmerLayer: some View {
        if let fixedPhase {
            sweepCanvas(phase: fixedPhase)
        } else {
            #if os(iOS)
            let power = IOSPowerPolicy.shared
            TimelineView(.animation(minimumInterval: power.ambientFrameInterval, paused: !onScreen || power.pauseAmbientAnimations)) { tl in
                sweepCanvas(phase: Shimmer.phase(at: tl.date))
            }
            #else
            TimelineView(.animation(paused: !onScreen)) { tl in
                sweepCanvas(phase: Shimmer.phase(at: tl.date))
            }
            #endif
        }
    }

    private func sweepCanvas(phase: Double) -> some View {
        let stops = sweepStops
        let isDark = scheme == .dark
        return Canvas { ctx, size in
            let progress = Shimmer.sweepProgress(phase: phase)
            guard progress > 0 && progress < 1, size.width > 0, size.height > 0 else { return }
            let x0: CGFloat
            let bandWidth: CGFloat
            if isDark {
                let band = Shimmer.band(span: size.width, phase: phase)
                x0 = band.lead
                bandWidth = band.width
            } else {
                bandWidth = max(size.width * 1.15, 200)
                x0 = -bandWidth + (size.width + bandWidth) * CGFloat(progress)
            }
            let rect = CGRect(x: 0, y: 0, width: size.width, height: size.height)
            ctx.fill(
                Path(rect),
                with: .linearGradient(
                    Gradient(stops: stops),
                    startPoint: CGPoint(x: x0, y: 0),
                    endPoint: CGPoint(x: x0 + bandWidth, y: bandWidth * 0.18)
                )
            )
        }
    }

    private var nameFont: Font {
        #if os(macOS)
        Theme.MacFont.meta
        #else
        .caption
        #endif
    }

    private var centerLabel: some View {
        ViewThatFits(in: .vertical) {
            VStack(spacing: 6) {
                Image(systemName: "photo")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(Theme.textTertiary)
                if let name = cleanName {
                    Text(verbatim: name)
                        .font(nameFont)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Image(systemName: "photo")
                .font(.system(size: 18, weight: .light))
                .foregroundStyle(Theme.textTertiary)
        }
    }
}

/// A connection-failed image tile keeping the skeleton's silhouette and footprint; tapping anywhere retries.
struct ImageFailureTile: View {
    let fileName: String?
    let reason: InlineImageRetryReason
    var cornerRadius: CGFloat = Theme.Radius.row
    let retry: () -> Void

    @Environment(\.colorScheme) private var scheme

    private var fillColor: Color {
        Theme.textPrimary.opacity(scheme == .dark ? 0.065 : 0.048)
    }

    private var cleanName: String? {
        guard let fileName else { return nil }
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var titleFont: Font {
        #if os(macOS)
        Theme.MacFont.meta.weight(.medium)
        #else
        .footnote.weight(.medium)
        #endif
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Button(action: retry) {
            ZStack {
                shape.fill(fillColor)
                VStack(spacing: 5) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(Theme.attention)
                    if let name = cleanName {
                        Text(verbatim: name)
                            .font(titleFont)
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text(reason.localizedKey)
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                    Label("Retry", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Theme.accent.opacity(scheme == .dark ? 0.14 : 0.10), in: Capsule())
                        .padding(.top, 2)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .overlay(shape.strokeBorder(Color.separatorLine, lineWidth: 0.5))
            .contentShape(shape)
        }
        .buttonStyle(.pressable(scale: 0.99))
    }
}

/// An image that could not be loaded: what, why, and Retry (plus Open for a file on the agent's host).
struct ImageFailureRow: View {
    let title: String
    let reason: String
    var open: (() -> Void)? = nil
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.attention)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title).font(.footnote.weight(.medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                Text(reason).font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(2)
            }
            Spacer()
            if let open { Button("Open", action: open).font(.footnote) }
            Button("Retry", action: retry).font(.footnote)
        }
        .padding(12)
        .frame(maxWidth: 480, alignment: .leading)
        .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
    }
}
