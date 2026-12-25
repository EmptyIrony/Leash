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
    static let paneShare: CGFloat = 0.42
    static let paneMin: CGFloat = 340
    static let paneMax: CGFloat = 480
    static let coordinatorMin: CGFloat = 460
    /// Side by side is kept down to here when the user asked for it.
    static let forcedSideFrom: CGFloat = 760
    /// How far past the turning point a window goes before the pane moves beside the coordinator by itself. It leaves at
    /// the turning point, so a window resized around it does not flip back and forth, and a portrait one never has the
    /// pane at its side.
    static let squareSlack: CGFloat = 1.04
    static let widthSlack: CGFloat = 24
    /// The pane shows its task list and a task beside each other from this width; below it a task opens in the list's
    /// place.
    static let listAndTaskFrom: CGFloat = 720
    static let taskListWidth: CGFloat = 320
    static let tabBarHeight: CGFloat = 36
    static let ratios: ClosedRange<CGFloat> = 0.24...0.64
    /// Room for a task's title and its docked actions and reply.
    static let paneMinHeight: CGFloat = 260
    /// Room for the composer and the last lines above it.
    static let coordinatorMinHeight: CGFloat = 300

    /// `size`: the workspace's own area, which says what fits. `window`: the whole window, whose shape says where the
    /// pane goes, so hiding the sidebar moves nothing. `current`: the layout on screen.
    static func resolve(size: CGSize, window: CGSize, placement: MacProjectPanePlacement, current: Kind? = nil,
                        ownList: Bool = false, listCollapsed: Bool = false) -> MacProjectLayout {
        if size.width < pagingBelow { return MacProjectLayout(kind: .paging) }
        let beside = switch placement {
        case .top: false
        case .trailing: size.width >= forcedSideFrom
        case .auto: goesBeside(size: size, window: window, current: current, ownList: ownList)
        }
        guard beside else { return MacProjectLayout(kind: .stacked) }
        return side(width: size.width, ownList: ownList, listCollapsed: listCollapsed)
    }

    private static func goesBeside(size: CGSize, window: CGSize, current: Kind?, ownList: Bool) -> Bool {
        let room = paneMin + coordinatorMin + (ownList ? List.rail.width : 0)
        // the first layout has nothing to flip back to
        let entering = current == .stacked || current == .paging
        let shape = window.width > window.height * (entering ? squareSlack : 1)
        return shape && size.width >= room + (entering ? widthSlack : 0)
    }

    /// Room runs out in this order: the list becomes a rail, then the pane goes to its minimum.
    private static func side(width: CGFloat, ownList: Bool, listCollapsed: Bool) -> MacProjectLayout {
        var list: List = ownList ? (listCollapsed ? .rail : .full) : .none
        if list == .full, width - list.width < paneMin + coordinatorMin { list = .rail }
        let left = width - list.width
        let pane = max(paneMin, min(left * paneShare, paneMax, left - coordinatorMin))
        return MacProjectLayout(kind: .side, list: list, paneWidth: pane.rounded())
    }

    /// The pane's height over the coordinator: the user's share, with room left for both.
    static func paneHeight(total: CGFloat, ratio: CGFloat) -> CGFloat {
        guard total >= paneMinHeight + coordinatorMinHeight else { return max(0, total * 0.45) }
        let share = min(max(ratio, ratios.lowerBound), ratios.upperBound)
        return min(max(total * share, paneMinHeight), total - coordinatorMinHeight).rounded()
    }
}

/// Where the pane docks and how tall it is: the same in both windows, kept on this Mac.
@Observable
@MainActor
final class MacProjectPanePrefs {
    static let shared = MacProjectPanePrefs()
    /// The conversation has the larger share.
    static let defaultRatio: CGFloat = 0.40

    var placement: MacProjectPanePlacement = {
        MacProjectPanePlacement(rawValue: UserDefaults.standard.string(forKey: "projectsPanePlacement") ?? "") ?? .auto
    }() {
        didSet { UserDefaults.standard.set(placement.rawValue, forKey: "projectsPanePlacement") }
    }

    var ratio: CGFloat = {
        let v = UserDefaults.standard.double(forKey: "projectsSplitRatio")
        return v > 0 ? CGFloat(v) : MacProjectPanePrefs.defaultRatio
    }() {
        didSet { UserDefaults.standard.set(Double(ratio), forKey: "projectsSplitRatio") }
    }
}
