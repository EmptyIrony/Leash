import SwiftUI

/// How a project's workspace is laid out in the area it has: side by side, stacked (a portrait monitor, a narrow window),
/// or one page at a time. Pure, so it can be checked without a window.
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

    static let pagingBelow: CGFloat = 600
    static let sideFrom: CGFloat = 1080
    /// Side by side is kept down to here when the user asked for it.
    static let forcedSideFrom: CGFloat = 760
    static let paneMin: CGFloat = 340
    static let paneMax: CGFloat = 460
    static let coordinatorMin: CGFloat = 460
    /// The pane shows its task list and a task beside each other from this width.
    static let splitPaneFrom: CGFloat = 720
    static let taskListWidth: CGFloat = 320
    static let tabBarHeight: CGFloat = 36
    static let ratios: ClosedRange<CGFloat> = 0.24...0.64
    static let paneMinHeight: CGFloat = 220

    static func resolve(size: CGSize, placement: MacInspectorPlacement, ownList: Bool, listCollapsed: Bool) -> MacProjectLayout {
        if size.width < pagingBelow { return MacProjectLayout(kind: .paging) }
        let wide = size.width >= sideFrom && size.width >= size.height
        switch placement {
        case .bottom:
            return MacProjectLayout(kind: .stacked)
        case .trailing:
            guard size.width >= forcedSideFrom else { return MacProjectLayout(kind: .stacked) }
            return side(width: size.width, ownList: ownList, listCollapsed: listCollapsed)
        case .auto:
            guard wide else { return MacProjectLayout(kind: .stacked) }
            let layout = side(width: size.width, ownList: ownList, listCollapsed: listCollapsed)
            let coordinator = size.width - layout.list.width - layout.paneWidth
            return coordinator >= coordinatorMin ? layout : MacProjectLayout(kind: .stacked)
        }
    }

    /// Room runs out in this order: the list becomes a rail, then the pane goes to its minimum.
    private static func side(width: CGFloat, ownList: Bool, listCollapsed: Bool) -> MacProjectLayout {
        var list: List = ownList ? (listCollapsed ? .rail : .full) : .none
        var pane = min(max(width * 0.36, paneMin), paneMax)
        if list == .full, width - list.width - pane < coordinatorMin { list = .rail }
        let left = width - list.width - pane
        if left < coordinatorMin { pane = max(paneMin, pane - (coordinatorMin - left)) }
        return MacProjectLayout(kind: .side, list: list, paneWidth: pane)
    }

    /// The pane's height under the coordinator: the user's ratio, with room left for both.
    static func paneHeight(total: CGFloat, ratio: CGFloat) -> CGFloat {
        guard total >= paneMinHeight * 2 else { return max(0, total / 2) }
        let clamped = min(max(ratio, ratios.lowerBound), ratios.upperBound)
        return min(max(total * clamped, paneMinHeight), total - paneMinHeight)
    }
}

/// Where the pane docks and how tall it is: the same in both windows, kept on this Mac.
@Observable
@MainActor
final class MacProjectPanePrefs {
    static let shared = MacProjectPanePrefs()
    static let defaultRatio: CGFloat = 0.42

    var placement: MacInspectorPlacement = {
        MacInspectorPlacement(rawValue: UserDefaults.standard.string(forKey: "projectsPanePlacement") ?? "") ?? .auto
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
