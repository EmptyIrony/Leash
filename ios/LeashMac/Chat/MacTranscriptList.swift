import AppKit
import SwiftUI
import WebKit

/// The Mac transcript: an `NSTableView` whose rows host the shared SwiftUI row views (ChatView's `transcriptRow`).
///
/// Why not `ScrollView` + `LazyVStack` here: a lazy stack lays a row out at an estimated height and measures it a
/// pass later. Measured on the Mac (2026-12-09), a row appended at the end (the sent bubble, "Thinking…") first grew
/// the content by ~140 pt and then shrank it by ~80 pt, so the follow scroll stepped back mid-flight; a turn folding
/// its live rows left the scroll past the end, blank until touched. Here every row's height is measured before the
/// table uses it, a height change above the viewport is offset in the same pass, and following the end is a spring
/// stepped on the display link. On open only the rows near the end are measured; rows further up start at an estimate
/// and are measured between frames or when they come on screen, the view moving with any change above its top.
struct MacTranscriptList: NSViewRepresentable {
    /// One per row, in order; a row keeps its id while its content changes.
    var ids: [AnyHashable]
    /// The SwiftUI view for the row at an index of `ids`, padded and width-limited as it sits in the list.
    var content: (Int) -> AnyView
    /// Following the newest output. The list owns it (set from where the user scrolls) and reports it here; the host
    /// asks for the end with `scrollToEndTick`.
    @Binding var pinned: Bool
    /// Bumped by the host for an animated scroll to the end that also re-pins (send, the jump button).
    var scrollToEndTick: Int
    /// Bumped (or changed, e.g. text zoom step) when cached row heights must be re-measured at the current width.
    var layoutVersion: Int = 0
    /// When non-zero, only refreshes visible cells when this version changes (avoids rebuilding every visible SwiftUI
    /// cell when unrelated parent state like composer typing or popovers changes).
    var contentVersion: Int = 0
    /// Which conversation the rows belong to: a change starts the list over (at the end, fading in) instead of
    /// diffing one conversation's rows into another's (the Mac keeps one chat view across the sidebar selection).
    var conversation: AnyHashable? = nil
    /// Rows (such as the live turn's ActivityRow header) that should still refresh on pure end-appends.
    var activeRowIDs: Set<AnyHashable> = []
    /// Top history loader row excluded from scroll-position anchoring so prepending older pages never jumps to row 0.
    var loaderRowID: AnyHashable? = nil
    /// Called when the user scrolls near the top of the transcript so older history pages can load lazily.
    var onNearTop: (() -> Void)? = nil
    /// Room under the title bar and above the composer bar: rows scroll beneath both.
    var insets: EdgeInsets
    /// Max width of the centered reading column inside each row; changes above this width do not re-measure rows.
    var maxRowWidth: CGFloat = Theme.readingWidth
    /// Optional Mac project thread probe for `rect(ofRow:)` endpoints and user-scroll interruption.
    var threadProbe: MacTranscriptThreadProbe? = nil

    func makeCoordinator() -> MacTranscriptCoordinator { MacTranscriptCoordinator() }

    func makeNSView(context: Context) -> TranscriptScrollView {
        context.coordinator.build()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TranscriptScrollView, context: Context) -> CGSize? {
        // Always fill the space SwiftUI proposes. Without this override, AppKit's NSClipView/NSTableView
        // autoresizing constraint (`V:[table]-(clipH - tableH)-|`) feeds a frame-dependent fitting height
        // back to SwiftUI whenever a tall bottom safeAreaBar leaves `tableH < topInset + bottomInset`,
        // oscillating between full and reduced heights until NSDisplayCycle throws NSGenericException.
        CGSize(
            width: proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? max(0, nsView.bounds.width),
            height: proposal.height.flatMap { $0.isFinite ? max(0, $0) : nil } ?? max(0, nsView.bounds.height)
        )
    }

    func updateNSView(_ view: TranscriptScrollView, context: Context) {
        let c = context.coordinator
        let binding = $pinned
        c.publishPinned = { value in
            guard binding.wrappedValue != value else { return }
            DispatchQueue.main.async { binding.wrappedValue = value }
        }
        c.environment = context.environment
        c.maxRowWidth = maxRowWidth
        c.setLiveResizing(context.environment.isLiveResizing)
        c.currentLayoutVersion = layoutVersion
        c.activeRowIDs = activeRowIDs
        c.loaderRowID = loaderRowID
        c.onNearTop = onNearTop
        c.threadProbe = threadProbe
        threadProbe?.transcript = c
        c.show(conversation: conversation)
        // the rows before the insets: a changed inset scrolls the table, which builds the cells coming on screen
        c.update(ids: ids, content: content, contentVersion: contentVersion)
        c.apply(insets: insets)
        if let prev = c.lastLayoutVersion, prev != layoutVersion { c.invalidateHeights() }
        c.lastLayoutVersion = layoutVersion
        if let last = c.lastTick, last != scrollToEndTick { c.followEnd() }
        c.lastTick = scrollToEndTick
    }

    static func dismantleNSView(_ view: TranscriptScrollView, coordinator: MacTranscriptCoordinator) {
        coordinator.teardown()
    }
}

/// The scroll view, reporting what the coordinator needs to tell a person's scrolling from its own.
final class TranscriptScrollView: NSScrollView {
    var onWillUserScroll: (() -> Void)?
    var onDidUserScroll: ((NSEvent) -> Void)?
    var onLayout: (() -> Void)?
    var onEndLiveResize: (() -> Void)?

    override func scrollWheel(with event: NSEvent) {
        onWillUserScroll?()
        super.scrollWheel(with: event)
        onDidUserScroll?(event)
    }

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        onEndLiveResize?()
    }
}

/// The transcript's table. NSTableView may refuse first responder to views inside a cell other than its own controls
/// (validateProposedFirstResponder); rows are never selected here, so any view in a row may take focus. An answer's
/// text runs (MarkdownTextView) may need it to keep a selection and take Copy.
final class TranscriptTableView: NSTableView {
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool { true }
}

/// A table cell hosting one row's SwiftUI view. A hosting controller rather than a bare hosting view: it can also
/// measure the row it shows, so the rows measured on open are built once and the table is handed those very cells.
final class TranscriptHostCell: NSView {
    let hosting = NSHostingController(rootView: AnyView(EmptyView()))

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        // the table sets the cell's height from the measured row; the hosted view neither sizes the cell nor takes the
        // window's safe area (title bar, composer bar) as padding of its own
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        let host = hosting.view
        host.autoresizingMask = [.width, .height]
        host.frame = bounds
        addSubview(host)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ view: AnyView) { hosting.rootView = view }

    /// The shown row's height at `width`.
    func fittingHeight(width: CGFloat) -> CGFloat {
        max(1, ceil(hosting.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height))
    }
}

/// A cell's row: as tall as the cell it is shown in, its content at the top (a height change shows before the table
/// catches up without the content jumping to the middle); asked for its size with no real height (the cell measuring
/// it), as tall as its content.
struct TopFill: Layout {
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

extension EnvironmentValues {
    /// True while a surrounding split divider is being dragged, so the transcript defers off-screen re-measurement.
    @Entry var isLiveResizing = false
}

