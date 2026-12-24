import CoreGraphics

/// Pure vertical inset and scroll-offset arithmetic for the iOS native transcript table.
///
/// `GeometryReader`'s `safeAreaInsets.bottom` includes both the bottom `.safeAreaBar` (composer dock) and the
/// software keyboard. When the table spans the full vertical height (`.ignoresSafeArea(.all, edges: .vertical)`),
/// `bottom` is `bottomSafeInset + bottomPadding`. If a host container ever shortens `tableHeight` by part or all
/// of the bottom safe area (such as the keyboard), subtracting `max(0, fullHeight - tableHeight)` avoids
/// double-counting it so the last row still lands `bottomPadding` above the composer.
struct TranscriptScrollGeometry: Equatable {
    struct Viewport: Equatable {
        var topSafeInset: CGFloat
        var bottomSafeInset: CGFloat
        var safeHeight: CGFloat
        var topPadding: CGFloat
        var bottomPadding: CGFloat

        var fullHeight: CGFloat { topSafeInset + safeHeight + bottomSafeInset }
    }

    struct VerticalInsets: Equatable {
        var top: CGFloat
        var bottom: CGFloat
    }

    /// Computes effective top/bottom `contentInset` values for a table of height `tableHeight`.
    static func effectiveInsets(for viewport: Viewport, tableHeight: CGFloat) -> VerticalInsets {
        let top = max(0, viewport.topSafeInset) + viewport.topPadding
        let rawBottom = max(0, viewport.bottomSafeInset)
        let shortened = tableHeight > 0 ? max(0, viewport.fullHeight - tableHeight) : 0
        let bottom = max(0, rawBottom - shortened) + viewport.bottomPadding
        return VerticalInsets(top: top, bottom: bottom)
    }

    /// Top-most resting `contentOffset.y` (`-contentInset.top`).
    static func minY(topInset: CGFloat) -> CGFloat {
        -topInset
    }

    /// Bottom-most resting `contentOffset.y` where the last row sits flush above `insets.bottom`
    /// (or at `minY` when the conversation fits on screen).
    static func endY(contentHeight: CGFloat, tableHeight: CGFloat, insets: VerticalInsets) -> CGFloat {
        max(minY(topInset: insets.top), contentHeight + insets.bottom - tableHeight)
    }

    static func clampedY(_ y: CGFloat, contentHeight: CGFloat, tableHeight: CGFloat, insets: VerticalInsets) -> CGFloat {
        let lo = minY(topInset: insets.top)
        let hi = endY(contentHeight: contentHeight, tableHeight: tableHeight, insets: insets)
        return min(max(y, lo), hi)
    }

    /// Minimum `contentInset.bottom` that keeps `offsetY` in-bounds without UIKit synchronously clamping it during a
    /// downward spring glide (keyboard closing, composer shrinking, or tray dismissing).
    static func glideBottomInset(
        offsetY: CGFloat,
        contentHeight: CGFloat,
        tableHeight: CGFloat,
        targetBottomInset: CGFloat
    ) -> CGFloat {
        max(targetBottomInset, offsetY + tableHeight - contentHeight)
    }
}
