#if os(iOS)
import SwiftUI
import UIKit

/// High-performance native `UITableView` transcript engine for iOS.
///
/// Replaces SwiftUI `ScrollView` + `LazyVStack` + `ScrollViewReader` for iPhone chats:
/// - True `UITableViewCell` recycling with pooled `UIHostingController`s
/// - Exact height caching + static cross-navigation LRU snapshot cache (<1ms re-entry into recent chats)
/// - Bottom-out synchronous priming of only the bottom 1.5 viewports (zero initial flash, zero 80/400ms settle jumps)
/// - Idle RunLoop refinement of upper rows with scroll-offset compensation (zero jump while scrolling up)
/// - 120Hz ProMotion `CADisplayLink` critically-damped spring auto-follower that yields instantly to finger touch
/// - Pure end-append fast path on send/turn start (zero rebuild of existing visible cells)
/// - Interactive keyboard dismissal (`keyboardDismissMode = .interactive`) and status-bar scroll-to-top
struct IOSTranscriptList: UIViewControllerRepresentable {
    var ids: [AnyHashable]
    var content: (Int) -> AnyView
    @Binding var pinned: Bool
    var scrollToEndTick: Int
    var layoutVersion: Int = 0
    var contentVersion: Int = 0
    var conversation: AnyHashable? = nil
    var activeRowIDs: Set<AnyHashable> = []
    var loaderRowID: AnyHashable? = nil
    var onNearTop: (() -> Void)? = nil
    var viewport: TranscriptScrollGeometry.Viewport

    func makeCoordinator() -> IOSTranscriptCoordinator { IOSTranscriptCoordinator() }

    func makeUIViewController(context: Context) -> IOSTranscriptViewController {
        let vc = IOSTranscriptViewController()
        context.coordinator.attach(to: vc)
        return vc
    }

    func updateUIViewController(_ vc: IOSTranscriptViewController, context: Context) {
        let c = context.coordinator
        let binding = $pinned
        c.publishPinned = { value in
            guard binding.wrappedValue != value else { return }
            DispatchQueue.main.async { binding.wrappedValue = value }
        }
        c.environment = context.environment
        c.currentLayoutVersion = layoutVersion
        c.activeRowIDs = activeRowIDs
        c.loaderRowID = loaderRowID
        c.onNearTop = onNearTop
        c.show(conversation: conversation)
        c.update(ids: ids, content: content, contentVersion: contentVersion)
        c.apply(viewport: viewport)
        if let prev = c.lastLayoutVersion, prev != layoutVersion { c.invalidateHeights() }
        c.lastLayoutVersion = layoutVersion
        if let last = c.lastTick, last != scrollToEndTick { c.followEnd() }
        c.lastTick = scrollToEndTick
    }

    static func dismantleUIViewController(_ vc: IOSTranscriptViewController, coordinator: IOSTranscriptCoordinator) {
        coordinator.teardown()
    }
}

/// Hosts the `UITableView` inside the UIKit view controller hierarchy so SwiftUI `NavigationLink`, `.sheet`,
/// QuickLook, and `.contextMenu` inside recycled cell `UIHostingController`s work natively.
final class IOSTranscriptViewController: UIViewController {
    let tableView = UITableView(frame: .zero, style: .plain)
    var onLayout: (() -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.allowsSelection = false
        tableView.showsVerticalScrollIndicator = true
        tableView.showsHorizontalScrollIndicator = false
        tableView.contentInsetAdjustmentBehavior = .never
        tableView.automaticallyAdjustsScrollIndicatorInsets = false
        tableView.keyboardDismissMode = .interactive
        tableView.scrollsToTop = true
        tableView.alwaysBounceVertical = true
        tableView.estimatedRowHeight = 0
        tableView.estimatedSectionHeaderHeight = 0
        tableView.estimatedSectionFooterHeight = 0
        tableView.sectionHeaderTopPadding = 0
        tableView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tableView.frame = view.bounds
        view.addSubview(tableView)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if tableView.frame != view.bounds {
            tableView.frame = view.bounds
        }
        onLayout?()
    }
}

/// Reusable `UITableViewCell` hosting one SwiftUI transcript row.
final class IOSTranscriptCell: UITableViewCell {
    static let reuseID = "iosTranscriptRow"
    let hosting = UIHostingController(rootView: AnyView(EmptyView()))
    private var mounted = false
    private(set) var currentRowID: AnyHashable?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        hosting.view.backgroundColor = .clear
        hosting.view.isOpaque = false
        hosting.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func mountIfNeeded(in parent: UIViewController) {
        guard !mounted else { return }
        mounted = true
        parent.addChild(hosting)
        hosting.view.frame = contentView.bounds
        contentView.addSubview(hosting.view)
        hosting.didMove(toParent: parent)
    }

    func show(_ view: AnyView, rowID: AnyHashable) {
        currentRowID = rowID
        hosting.rootView = view
    }

    func fittingHeight(width: CGFloat) -> CGFloat {
        let size = hosting.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        return max(1, ceil(size.height))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if hosting.view.frame != contentView.bounds {
            hosting.view.frame = contentView.bounds
        }
    }
}

/// Locks a hosted SwiftUI row to the top edge of its cell while still reporting its intrinsic height during measurement.
struct IOSTopFill: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? content.sizeThatFits(.unspecified).width
        if let h = proposal.height, h.isFinite, h < 100_000 { return CGSize(width: width, height: h) }
        return CGSize(width: width, height: content.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

#endif
