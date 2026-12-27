import SwiftUI

/// Where the user wants the pane (Tasks, Notes, Reports): by the window's shape, or always in one place.
enum MacProjectPanePlacement: String, CaseIterable {
    case auto, trailing, top
}

/// How a project's workspace is laid out in the area it has: the pane beside the coordinator (a landscape window), the
/// pane over it (a portrait one, so that the composer stands at the window's lower edge), or one page at a time. Pure,
/// so it can be checked without a window.
struct MacProjectLayout: Equatable {
    enum Kind: Equatable { case side, stacked, paging }
    /// The Projects window's own list of projects (the main window has the app's sidebar).
    enum List: Equatable {
        case none, rail, full

        var width: CGFloat {
            switch self {
            case .none: 0
            case .rail: 56
            case .full: 232
            }
        }
    }

    var kind: Kind
    var list: List = .none
    /// The pane beside the coordinator (.side).
    var paneWidth: CGFloat = 0

    static let pagingBelow: CGFloat = 440
    static let paneDefault: CGFloat = 360
    static let paneMin: CGFloat = 300
    static let paneMax: CGFloat = 560
    static let coordinatorMin: CGFloat = 460
    /// Minimum workspace width for auto side-by-side (and for the Projects window's full list beside it).
    static let sideMinWidth: CGFloat = 800
    /// Side by side is kept down to here when the user asked for it.
    static let forcedSideFrom: CGFloat = 760
    /// How far past the turning point a window goes before the pane moves beside the coordinator by itself. It leaves at
    /// the turning point, so a window resized around it does not flip back and forth, and a portrait one never has the
    /// pane at its side.
    static let squareSlack: CGFloat = 1.04
    static let widthSlack: CGFloat = 24
    static let tabBarHeight: CGFloat = 36
    /// Where the divider can be dragged to.
    static let ratios: ClosedRange<CGFloat> = 0.06...0.64
    /// Room for the composer and the last lines above it.
    static let coordinatorMinHeight: CGFloat = 300

    /// `size`: the workspace's own area, which says what fits. `window`: the whole window, whose shape says where the
    /// pane goes, so hiding the sidebar moves nothing. `current`: the layout on screen.
    static func resolve(size: CGSize, window: CGSize, placement: MacProjectPanePlacement, current: Kind? = nil,
                        ownList: Bool = false, listCollapsed: Bool = false, preferredPaneWidth: CGFloat? = nil) -> MacProjectLayout {
        if size.width < pagingBelow { return MacProjectLayout(kind: .paging) }
        let beside = switch placement {
        case .top: false
        case .trailing: size.width >= forcedSideFrom
        case .auto: goesBeside(size: size, window: window, current: current, ownList: ownList)
        }
        guard beside else { return MacProjectLayout(kind: .stacked) }
        return side(width: size.width, ownList: ownList, listCollapsed: listCollapsed, preferredPaneWidth: preferredPaneWidth)
    }

    private static func goesBeside(size: CGSize, window: CGSize, current: Kind?, ownList: Bool) -> Bool {
        let room = sideMinWidth + (ownList ? List.rail.width : 0)
        // the first layout has nothing to flip back to
        let entering = current == .stacked || current == .paging
        let shape = window.width > window.height * (entering ? squareSlack : 1)
        return shape && size.width >= room + (entering ? widthSlack : 0)
    }

    /// The pane's width beside the coordinator: `target` clamped to its bounds while leaving at least `coordinatorMin`
    /// for the conversation.
    static func clampedPaneWidth(_ target: CGFloat, available: CGFloat) -> CGFloat {
        let ceiling = min(paneMax, max(0, available - coordinatorMin))
        return min(max(target, paneMin), ceiling).rounded()
    }

    /// Room runs out in this order: the list becomes a rail, then the pane narrows down to its minimum.
    private static func side(width: CGFloat, ownList: Bool, listCollapsed: Bool, preferredPaneWidth: CGFloat?) -> MacProjectLayout {
        var list: List = ownList ? (listCollapsed ? .rail : .full) : .none
        if list == .full, width - list.width < sideMinWidth { list = .rail }
        let left = width - list.width
        let pane = clampedPaneWidth(preferredPaneWidth ?? paneDefault, available: left)
        return MacProjectLayout(kind: .side, list: list, paneWidth: pane)
    }

    /// What the pane over the coordinator shows, which says how much of the window it may take.
    enum Content: Hashable {
        /// The tasks at a glance.
        case overview
        /// Something to read: a task, the notes, the reports.
        case page

        var maxShare: CGFloat { self == .overview ? 1.0 / 3 : 0.45 }
        /// What it gets in a low window, though that is more than its share: two rows; a title over its docked actions.
        var minHeight: CGFloat { self == .overview ? 120 : 260 }
    }

    /// The pane's height over the coordinator: what it shows takes (`needs`, nil: all it can get) up to its share, or
    /// where the user dragged the divider to, with room left for the conversation.
    static func paneHeight(total: CGFloat, content: Content, needs: CGFloat?, dragged: CGFloat?) -> CGFloat {
        let room = total >= content.minHeight + coordinatorMinHeight ? total - coordinatorMinHeight : max(0, total * 0.45)
        if let dragged {
            let share = min(max(dragged, ratios.lowerBound), ratios.upperBound)
            return min(max(total * share, content.minHeight), room).rounded()
        }
        return min(needs ?? .infinity, max(total * content.maxShare, content.minHeight), room).rounded()
    }

    /// The row `step` away from `id`: it stops at the ends, and starts at the first when there is none.
    static func neighbour(of id: String?, step: Int, in ids: [String]) -> String? {
        guard let i = ids.firstIndex(where: { $0 == id }) else { return ids.first }
        return ids[min(max(i + step, 0), ids.count - 1)]
    }

    /// The overview's timeline beside its rows.
    static func timelineWidth(in width: CGFloat) -> CGFloat { min(max(width * 0.4, 170), 344).rounded() }
}

/// Where the pane docks, and how tall the user made it: the same in both windows, kept on this Mac.
@Observable
@MainActor
final class MacProjectPanePrefs {
    static let shared = MacProjectPanePrefs()
    var placement: MacProjectPanePlacement = {
        MacProjectPanePlacement(rawValue: UserDefaults.standard.string(forKey: "projectsPanePlacement") ?? "") ?? .auto
    }() {
        didSet { UserDefaults.standard.set(placement.rawValue, forKey: "projectsPanePlacement") }
    }

    /// The pane's width beside the coordinator, in points; nil: the default (`MacProjectLayout.paneDefault`).
    var paneWidth: CGFloat? = {
        let v = UserDefaults.standard.double(forKey: "projectsPaneWidth")
        return v > 0 ? CGFloat(v) : nil
    }() {
        didSet {
            guard paneWidth != oldValue else { return }
            UserDefaults.standard.set(paneWidth.map(Double.init), forKey: "projectsPaneWidth")
        }
    }

    /// The share of the height the user dragged the divider to, each kind of content for itself; none: as tall as needed.
    var dragged: [MacProjectLayout.Content: CGFloat] = {
        var out: [MacProjectLayout.Content: CGFloat] = [:]
        for content in [MacProjectLayout.Content.overview, .page] {
            let v = UserDefaults.standard.double(forKey: key(content))
            if v > 0 { out[content] = CGFloat(v) }
        }
        return out
    }() {
        didSet {
            for content in [MacProjectLayout.Content.overview, .page] where dragged[content] != oldValue[content] {
                UserDefaults.standard.set(dragged[content].map(Double.init), forKey: Self.key(content))
            }
        }
    }

    private static func key(_ content: MacProjectLayout.Content) -> String {
        content == .overview ? "projectsOverviewShare" : "projectsPageShare"
    }
}
