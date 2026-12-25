import AppKit
import SwiftUI

/// Precision-machined draggable vertical split divider for Portrait Top/Bottom mode.
/// Hover illuminates the capsule pill and switches pointer to `resizeUpDown`; double-click resets to golden 42%.
struct MacVerticalSplitHandle: View {
    static let height: CGFloat = 11
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: () -> Void
    let onReset: () -> Void
    /// On the ground of what is over it, so that one line parts it from what is under it.
    var isQuiet = false

    @State private var hovering = false
    @State private var dragging = false

    var body: some View {
        ZStack(alignment: isQuiet ? .bottom : .center) {
            Rectangle()
                .fill(isQuiet ? Theme.macSunkenBg : Theme.bgRaised)
            Rectangle()
                .fill(hovering || dragging ? Theme.accent.opacity(0.45) : Theme.macHairline)
                .frame(height: hovering || dragging ? 1.5 : 1)
            Capsule()
                .fill(dragging ? Theme.accent : (hovering ? Theme.textSecondary.opacity(0.75) : Theme.textTertiary.opacity(0.35)))
                .frame(width: hovering || dragging ? 48 : 34, height: 3.5)
        }
        .frame(height: Self.height)
        .contentShape(Rectangle())
        .onHover { inside in
            withAnimation(Motion.quick) { hovering = inside }
            if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    dragging = true
                    onDragChanged(value.translation.height)
                }
                .onEnded { _ in
                    dragging = false
                    onDragEnded()
                }
        )
        .onTapGesture(count: 2, perform: onReset)
        .help(Text("拖动调整上下分屏比例 · 双击重置为默认比例"))
    }
}
