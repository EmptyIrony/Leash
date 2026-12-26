import AppKit
import Foundation
import Observation
import SwiftUI
import XCTest
@testable import Leash

/// Regression tests for bc5f0ec ("iOS/macOS: derive unique ActivityGroup IDs to prevent duplicate row crash on live turns").
/// Must FAIL (red) on the parent commit 1ee834b and PASS (green) on bc5f0ec and later.
@MainActor
final class CrashRegressionTests: XCTestCase {

    /// Reproduces the exact crash on opening a live conversation whose turn starts with a thought:
    /// before bc5f0ec, ActivityGroup used `m.id` directly, so `liveTimeline` emitted both
    /// `.activity(id: m.id)` and `.thought(id: m.id)`, causing `Dictionary(uniqueKeysWithValues:)`
    /// in IOSTranscriptCoordinator to trap with a fatal error.
    func testLiveTurnStartingWithThoughtHasUniqueDisplayItemIDs() throws {
        let fixture = try TestFixtures.loadJSON("live-thought-crash")
        let attach = try XCTUnwrap(fixture["attach"])
        let events = try XCTUnwrap(attach["events"]?.array)

        let store = ChatStore(sessionId: "live-thought-crash")
        store.running = attach["running"]?.bool ?? true
        store.reset(events: events)

        let items = store.displayItems()
        XCTAssertGreaterThanOrEqual(items.count, 4, "Live turn should unfold into user + activity + thought/segments")

        let ids = items.map(\.id)
        let unique = Set(ids)
        XCTAssertEqual(
            ids.count,
            unique.count,
            "Duplicate DisplayItem IDs detected on live turn (reproduces bc5f0ec crash): \(ids)"
        )

        // Verify the activity header and the first thought row specifically have distinct IDs.
        guard case .activity(let group) = items[1] else {
            return XCTFail("Expected live ActivityGroup at index 1, got \(items[1])")
        }
        guard case .thought(let firstThought) = items[2] else {
            return XCTFail("Expected first visible thought at index 2, got \(items[2])")
        }
        XCTAssertTrue(group.live)
        XCTAssertNotEqual(group.id, firstThought.id, "ActivityGroup.id must not equal its first thought's id")
        XCTAssertEqual(group.id, firstThought.id.derived(1))
    }

    /// Reproduces the duplicate-ID bug when a turn starts with a markdown `plan_update`:
    /// before bc5f0ec, `ActivityGroup(id: p.id)` collided with `.planDoc(p)` (also `p.id`).
    func testMarkdownPlanTurnHasUniqueDisplayItemIDs() throws {
        let fixture = try TestFixtures.loadJSON("live-thought-crash")
        let events = try XCTUnwrap(fixture["planMarkdownEvents"]?.array)

        let store = ChatStore(sessionId: "plan-doc-turn")
        store.running = false
        store.reset(events: events)

        let items = store.displayItems()
        let ids = items.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "planDoc and ActivityGroup must not share the same UUID")

        let planDocs = items.compactMap { if case .planDoc(let p) = $0 { return p }; return nil }
        let groups = items.compactMap { if case .activity(let g) = $0 { return g }; return nil }
        XCTAssertEqual(planDocs.count, 1)
        XCTAssertEqual(groups.count, 1)
        XCTAssertNotEqual(planDocs[0].id, groups[0].id)
    }

    /// Verifies that TurnChanges derived ID uses salt 4 (so `base.derived(1).derived(4)` != `base.derived(2)`).
    func testDerivedIDsForGroupSegmentAndChangesArePairwiseDistinct() {
        let base = UUID()
        let groupID = base.derived(1)
        let segmentID = base.derived(2)
        let changesID = groupID.derived(4)

        let all = [base, groupID, segmentID, changesID]
        XCTAssertEqual(Set(all).count, 4, "Base, group, segment, and changes UUIDs must all be distinct")

        // Verify live tool + finished TurnChanges produces distinct IDs in actual ChatStore output.
        let store = ChatStore(sessionId: "edit-turn")
        store.ingest(seq: 1, update: ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "Edit file"]])
        store.ingest(seq: 2, update: [
            "sessionUpdate": "tool_call",
            "toolCallId": "e1",
            "kind": "edit",
            "title": "Edit a.swift",
            "status": "completed",
            "content": [["type": "diff", "path": "/tmp/a.swift", "oldText": "a", "newText": "b"]],
            "_meta": ["leash": ["tool": ["editedPath": "/tmp/a.swift", "adds": 1, "dels": 1, "created": false, "commit": false]]],
        ])

        store.running = true
        let liveIDs = store.displayItems().map(\.id)
        XCTAssertEqual(liveIDs.count, Set(liveIDs).count)

        store.running = false
        let doneItems = store.displayItems()
        let doneIDs = doneItems.map(\.id)
        XCTAssertEqual(doneIDs.count, Set(doneIDs).count)

        let group = doneItems.compactMap { if case .activity(let g) = $0 { return g }; return nil }.first
        let changes = doneItems.compactMap { if case .changes(let c) = $0 { return c }; return nil }.first
        XCTAssertNotNil(group)
        XCTAssertNotNil(changes)
        if let group, let changes {
            XCTAssertEqual(changes.id, group.id.derived(4))
        }
    }

    // MARK: - macOS NSDisplayCycle / NSSegmentedControl crash regression (Leash-2026-12-14-134139.ips)

    /// Reproduces the root cause of the 2026-12-14 macOS crash (`NSGenericException` in
    /// `-[NSWindow(NSDisplayCycle) _postWindowNeedsUpdateConstraints]` after 256 constraint passes):
    /// `TeamApprovalCard` used `Menu(..., primaryAction:)` with `.buttonStyle(.glassProminent).controlSize(.small)`,
    /// which SwiftUI bridged to `AppKitSegmentedControlAdaptor` -> `SwiftUI.SwiftUISegmentedControl` (height 20pt).
    /// Under a scale transition (`Motion.pop`), `NSSegmentedControl.updateConstraints` divided backing-aligned sizes by
    /// the animating scale (`18.5 / scale = 20.00..20.48`), mutating `NSContentSizeLayoutConstraint` every pass and
    /// triggering a fatal `AppKitPlatformViewHost` <-> `NSHostingView` display-cycle loop.
    func testTeamApprovalCardDoesNotEmbedNSSegmentedControlHost() {
        let (board, thread) = Self.makeApprovalFixture()

        for docked in [false, true] {
            let root = NavigationSplitView {
                Text("Sidebar")
            } detail: {
                NavigationStack {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 10, alignment: .top)]) {
                            TeamApprovalCard(thread: thread, board: board, openThread: {}, docked: docked)
                        }
                        .padding(12)
                    }
                }
            }
            .environment(AppModel.shared)
            .environment(MacNavigation())

            let window = Self.makeHostedWindow(rootView: root)
            defer { window.orderOut(nil) }
            Self.pumpLayout(window, seconds: 0.15)

            let scrollViews = Self.findViews(in: window.contentView) { $0 is NSScrollView }
            XCTAssertFalse(scrollViews.isEmpty, "Expected detail ScrollView to be mounted (docked=\(docked))")

            let segmentedControls = scrollViews.flatMap { sv in
                Self.findViews(in: sv) { view in
                    view is NSSegmentedControl || NSStringFromClass(type(of: view)).contains("AppKitSegmentedControlAdaptor")
                }
            }
            XCTAssertTrue(
                segmentedControls.isEmpty,
                "TeamApprovalCard (docked=\(docked)) must not embed NSSegmentedControl / AppKitSegmentedControlAdaptor inside scrollable SwiftUI layout (found: \(segmentedControls.map { NSStringFromClass(type(of: $0)) }))"
            )
        }
    }

    /// Exercises real `TeamView` approval insertion and removal transitions inside a portrait `1080x1918` macOS window
    /// (matching the crash report window geometry) and verifies no `NSSegmentedControl` host is mounted in the board
    /// scroll hierarchy and no runaway `NSDisplayCycle` constraint loop occurs.
    func testTeamViewApprovalTransitionsDoNotEmbedSegmentedControlOrLoop() {
        let team = TeamModel.shared
        let prevSample = team.sample
        let prevForces = team.forcesSample
        defer {
            team.sample = prevSample
            team.forcesSample = prevForces
        }

        let (baseBoard, approvalThread) = Self.makeApprovalFixture()
        var emptyBoard = baseBoard
        emptyBoard.threads = []

        var twoApprovalThread = approvalThread
        twoApprovalThread = TeamThread(
            id: "t-approval-2",
            ref: "#42",
            title: "Second approval thread",
            holder: "codex",
            usual: "claude",
            step: "Waiting for approval",
            heldSince: Date(),
            participants: ["codex"],
            approval: TeamApproval(
                from: "codex",
                to: "claude",
                note: "Please verify fix.",
                question: "Check edge cases",
                reason: .limit
            )
        )

        team.forcesSample = true
        team.sample = emptyBoard

        let navigation = MacNavigation()
        navigation.selection = MacNavigation.teamTag

        let root = NavigationSplitView {
            Text("Sidebar")
                .navigationSplitViewColumnWidth(min: 204, ideal: 226, max: 300)
        } detail: {
            NavigationStack {
                TeamView()
            }
        }
        .environment(AppModel.shared)
        .environment(navigation)

        let window = Self.makeHostedWindow(rootView: root)
        defer { window.orderOut(nil) }
        Self.pumpLayout(window, seconds: 0.15)

        // Drive 0 -> 1 -> 2 -> 1 -> 0 approval transitions (triggers insertion & removal animations).
        let stages: [[TeamThread]] = [
            [approvalThread],
            [approvalThread, twoApprovalThread],
            [twoApprovalThread],
            [],
            [approvalThread],
            [],
        ]
        for (idx, threads) in stages.enumerated() {
            var next = baseBoard
            next.threads = threads
            team.sample = next
            Self.pumpLayout(window, seconds: 0.18)

            // Verify no NSSegmentedControl / AppKitSegmentedControlAdaptor appears inside any ScrollView content
            // (toolbar segmented picker lives in NSTitlebarContainerView, outside detail HostingScrollView).
            let scrollViews = Self.findViews(in: window.contentView) { $0 is NSScrollView }
            let offending = scrollViews.flatMap { sv in
                Self.findViews(in: sv) { view in
                    view is NSSegmentedControl || NSStringFromClass(type(of: view)).contains("AppKitSegmentedControlAdaptor")
                }
            }
            XCTAssertTrue(
                offending.isEmpty,
                "Stage \(idx): TeamView board ScrollView must not host NSSegmentedControl / AppKitSegmentedControlAdaptor (found: \(offending.map { NSStringFromClass(type(of: $0)) }))"
            )
        }
    }

    // MARK: - macOS MacTranscriptList + tall safeAreaBar layout loop regression (Leash-2026-12-26-002417.ips)

    /// Reproduces the 2026-12-26 macOS crash (`NSGenericException` in
    /// `-[NSWindow(NSDisplayCycle) _postWindowNeedsUpdateConstraints]`):
    /// when a short conversation (`tableHeight < topSafeArea + bottomSafeArea`) sits inside
    /// `GeometryReader` + `.ignoresSafeArea(.container, edges: .vertical)` with a tall bottom `.safeAreaBar`
    /// (such as `MacQuestionTray` above the composer), `MacTranscriptList` previously omitted `sizeThatFits`,
    /// so `AppKitPlatformViewHost` reported `NSClipView`'s frame-dependent bottom autoresizing margin
    /// (`clipH - tableH`) back to SwiftUI, oscillating the transcript host between 860 pt and 710 pt forever.
    func testMacTranscriptListWithTallBottomSafeAreaBarDoesNotOscillate() {
        let harness = SafeAreaBarHarness()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 860),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let root = NavigationSplitView {
            Text("Sidebar")
                .navigationSplitViewColumnWidth(min: 204, ideal: 226, max: 300)
        } detail: {
            SafeAreaBarTranscriptHost(harness: harness)
        }
        window.contentView = NSHostingView(rootView: root)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }

        let expectedHeight = window.contentView?.bounds.height ?? 860
        for height in [CGFloat(150), 444, 150, 444] {
            harness.barHeight = height
            Self.pumpLayout(window, seconds: 0.2)
            let scroll = Self.findViews(in: window.contentView) { $0 is TranscriptScrollView }.first
            XCTAssertNotNil(scroll, "Expected TranscriptScrollView to be mounted")
            if let scroll {
                XCTAssertEqual(
                    scroll.frame.height,
                    expectedHeight,
                    accuracy: 2.0,
                    "TranscriptScrollView must stay at full window height when bottom safeAreaBar is \(height) pt"
                )
            }
        }
    }

    // MARK: - Helpers

    private static func makeApprovalFixture() -> (TeamBoard, TeamThread) {
        let members = [
            TeamMember(id: "claude", name: "Claude", role: "Architecture"),
            TeamMember(id: "codex", name: "Codex", role: "Implementation"),
            TeamMember(id: "agy", name: "Antigravity", role: "Review"),
        ]
        let thread = TeamThread(
            id: "t-approval-1",
            ref: "#41",
            title: "Investigate macOS layout loop crash",
            holder: "claude",
            usual: "codex",
            step: "Awaiting handoff approval",
            heldSince: Date(),
            participants: ["claude"],
            approval: TeamApproval(
                from: "claude",
                to: "codex",
                note: "Root cause isolated to NSSegmentedControl inside TeamApprovalCard.",
                question: "Verify fix and regression tests",
                reason: .limit
            )
        )
        let board = TeamBoard(
            members: members,
            states: ["claude": .idle, "codex": .idle, "agy": .idle],
            threads: [thread],
            autoLimit: 0
        )
        return (board, thread)
    }

    private static func makeHostedWindow<V: View>(rootView: V) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1080, height: 1918),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = NSHostingView(rootView: rootView)
        window.makeKeyAndOrderFront(nil)
        return window
    }

    private static func pumpLayout(_ window: NSWindow, seconds: TimeInterval) {
        window.updateConstraintsIfNeeded()
        window.layoutIfNeeded()
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.016))
        }
        window.updateConstraintsIfNeeded()
        window.layoutIfNeeded()
    }

    private static func findViews(in root: NSView?, matching predicate: (NSView) -> Bool) -> [NSView] {
        guard let root else { return [] }
        var matches: [NSView] = []
        if predicate(root) { matches.append(root) }
        for child in root.subviews {
            matches.append(contentsOf: findViews(in: child, matching: predicate))
        }
        return matches
    }
}

@MainActor
@Observable
private final class SafeAreaBarHarness {
    var barHeight: CGFloat = 150
    var pinned = true
}

private struct SafeAreaBarTranscriptHost: View {
    @Bindable var harness: SafeAreaBarHarness

    var body: some View {
        GeometryReader { geo in
            MacTranscriptList(
                ids: (0..<5).map { AnyHashable("row-\($0)") },
                content: { i in
                    AnyView(
                        Text("Short message \(i)")
                            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                            .padding(.bottom, 10)
                    )
                },
                pinned: $harness.pinned,
                scrollToEndTick: 0,
                conversation: AnyHashable("short-session"),
                insets: EdgeInsets(
                    top: geo.safeAreaInsets.top + 16,
                    leading: 0,
                    bottom: geo.safeAreaInsets.bottom + 6,
                    trailing: 0
                )
            )
            .ignoresSafeArea(.container, edges: .vertical)
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            Color.clear.frame(height: harness.barHeight)
        }
    }
}
