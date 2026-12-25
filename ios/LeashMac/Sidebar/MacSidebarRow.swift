import SwiftUI

/// The sidebar's one grid: an icon column and a text edge, the same for every row, and one step to the right for what
/// belongs to the row above it.
enum MacSidebarMetrics {
    static let margin: CGFloat = 10
    static let rowInset: CGFloat = 8
    static let iconColumn: CGFloat = 18
    static let iconGap: CGFloat = 8
    /// How far a child sits below its parent: its icon starts on the parent's text edge. The only indent there is.
    static let indent = iconColumn + iconGap
    static let rowHeight: CGFloat = 28
    /// Children are a little closer to each other, and to their parent, than one folder is to the next.
    static let childHeight: CGFloat = 26
    static let afterChildren: CGFloat = 6
    static let sectionGap: CGFloat = 12
    static let labelHeight: CGFloat = 26
    static let footerHeight: CGFloat = 40
    static let chevron: CGFloat = 10
    /// Below this width the times and folder names go, so that titles keep their room.
    static let detailsFrom: CGFloat = 244

    static func height(level: Int) -> CGFloat { level > 0 ? childHeight : rowHeight }
}

/// One line of the sidebar: icon, title, what trails it. Selection and hover fill the whole width; only what is in it
/// moves right with its level.
struct MacSidebarRow<Icon: View, Trailing: View>: View {
    let title: Text
    var level = 0
    var weight: Font.Weight = .regular
    /// Unread: a dot in the gutter before the icon.
    var unread = false
    let selected: Bool
    let selectionNS: Namespace.ID
    let action: () -> Void
    @ViewBuilder let icon: Icon
    @ViewBuilder let trailing: Trailing
    @State private var hovering = false

    private var strong: Bool { selected || unread }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
        Button(action: action) {
            HStack(spacing: MacSidebarMetrics.iconGap) {
                icon.frame(width: MacSidebarMetrics.iconColumn, height: MacSidebarMetrics.iconColumn)
                title
                    .font(Theme.MacFont.sidebarTitle.weight(strong ? .semibold : weight))
                    .foregroundStyle(level > 0 && !strong ? Theme.macSidebarChild : Theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                trailing
            }
            .padding(.leading, CGFloat(level) * MacSidebarMetrics.indent)
            .padding(.horizontal, MacSidebarMetrics.rowInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: MacSidebarMetrics.height(level: level))
            .overlay(alignment: .leading) {
                if unread {
                    Circle().fill(Theme.accent)
                        .frame(width: 6, height: 6)
                        .offset(x: CGFloat(level) * MacSidebarMetrics.indent - (level > 0 ? 2 : 0))
                        .transition(Motion.pop)
                }
            }
            .background {
                if selected {
                    shape.fill(Theme.macSelectedBg)
                        .matchedGeometryEffect(id: "sidebar.selection", in: selectionNS)
                } else if hovering {
                    shape.fill(Theme.macHoverBg)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.pressable(scale: 0.985))
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension MacSidebarRow where Trailing == EmptyView {
    init(title: Text, selected: Bool, selectionNS: Namespace.ID, action: @escaping () -> Void, @ViewBuilder icon: () -> Icon) {
        self.init(title: title, selected: selected, selectionNS: selectionNS, action: action, icon: icon) { EmptyView() }
    }
}

/// A symbol in the icon column.
struct MacSidebarSymbol: View {
    let name: String
    var tint = Theme.textSecondary

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(tint)
            .accessibilityHidden(true)
    }
}

/// The small words over a group of rows that no row stands for ("Working Now 1").
struct MacSidebarLabel<Trailing: View>: View {
    let title: LocalizedStringKey
    var count: Int?
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title).font(Theme.MacFont.sidebarSection)
                if let count {
                    Text(count, format: .number)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .contentTransition(.numericText())
                }
            }
            .foregroundStyle(Theme.textSecondary)
            .lineLimit(1)
            .fixedSize()
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityHeading(.h2)
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, MacSidebarMetrics.rowInset)
        .frame(height: MacSidebarMetrics.labelHeight)
        .padding(.top, MacSidebarMetrics.sectionGap)
    }
}

extension MacSidebarLabel where Trailing == EmptyView {
    init(title: LocalizedStringKey, count: Int? = nil) {
        self.init(title: title, count: count) { EmptyView() }
    }
}

/// The chevron of a row that folds, on the rows' common trailing edge.
struct MacSidebarChevron: View {
    let open: Bool

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(Theme.textTertiary)
            .rotationEffect(.degrees(open ? 90 : 0))
            .frame(width: MacSidebarMetrics.chevron)
            .accessibilityHidden(true)
    }
}

/// The + that appears on a parent row while the pointer is on it.
struct MacSidebarAddButton: View {
    let help: Text
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Theme.accent)
                .frame(width: 22, height: 22)
                .macHover(cornerRadius: 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The rows under a parent. They fold as one: the group's height closes over them while the rows stay where they are.
/// It is as tall as its rows from the start, so a folder of hundreds builds only what is on screen, without the list
/// guessing (and correcting) its length while it scrolls.
struct MacSidebarChildren<Content: View>: View {
    let open: Bool
    let count: Int
    let label: Text
    /// The selected row among them. Rows out of sight do not exist yet, so a scroll to one goes to this stand-in.
    var marked: (index: Int, row: MacSidebarOutline.Row)?
    @ViewBuilder let content: Content

    private var height: CGFloat { open ? CGFloat(count) * MacSidebarMetrics.childHeight : 0 }

    var body: some View {
        ZStack(alignment: .top) {
            if open {
                LazyVStack(alignment: .leading, spacing: 0) { content }
                    .transition(.opacity)
                if let marked {
                    Color.clear
                        .frame(width: 1, height: MacSidebarMetrics.childHeight)
                        .id(marked.row)
                        .padding(.top, CGFloat(marked.index) * MacSidebarMetrics.childHeight)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .frame(height: height, alignment: .top)
        .clipShape(MacSidebarFold(open: open ? 1 : 0))
        .padding(.bottom, open ? MacSidebarMetrics.afterChildren : 0)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
        .accessibilityHidden(!open)
    }
}

/// Cuts at the group's edges while it folds, and nowhere once it is open: the selection glides in from other rows.
private struct MacSidebarFold: Shape {
    var open: CGFloat
    var animatableData: CGFloat {
        get { open }
        set { open = newValue }
    }

    func path(in rect: CGRect) -> Path {
        Path(open >= 1 ? rect.insetBy(dx: 0, dy: -10_000) : rect)
    }
}
