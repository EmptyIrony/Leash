import AppKit
import QuartzCore
import SwiftUI
import XCTest
@testable import Leash

@MainActor
final class MacProjectThreadTests: XCTestCase {
    // MARK: - Fixtures

    private func makeTask(
        id: String,
        agent: String = "claude",
        status: ProjectTaskStatus = .working,
        reason: ProjectWaitReason? = nil,
        createdAt: Double = 1_700_000_000_000,
        statusAt: Double = 1_700_000_000_000
    ) -> ProjectTask {
        let wait: ProjectTaskWait? = reason.map { ProjectTaskWait(reason: $0, at: statusAt, requestKey: nil, detail: "Needs input") }
        return ProjectTask(
            id: id,
            title: "Task \(id)",
            agent: agent,
            sessionId: "sess-\(id)",
            earlier: [],
            status: status,
            statusAt: statusAt,
            wait: status == .waitingOnYou ? wait : nil,
            running: status == .working,
            step: "Working on \(id)",
            summary: status == .readyForReview ? "Done summary" : nil,
            isolation: .shared,
            worktree: nil,
            handoff: nil,
            outputs: [],
            spans: [ProjectSpan(start: createdAt, end: status == .working ? nil : statusAt)],
            stats: ProjectStats(turns: 1, tools: 4, activeMs: 60_000, files: 1, adds: 10, dels: 2, commits: 0, checksPassed: 0, checksFailed: 0),
            createdAt: createdAt,
            updatedAt: statusAt
        )
    }

    private func makeProject(id: String = "proj-1", coordinatorSession: String = "coord-1", tasks: [ProjectTask]) -> Project {
        Project(
            id: id,
            name: "Leash",
            tint: .indigo,
            agent: "claude",
            cwd: "/tmp/leash", workspace: nil,
            coordinator: ProjectCoordinator(
                sessionId: coordinatorSession,
                since: 1_700_000_000_000,
                running: true,
                pending: 0,
                step: "Thinking",
                contextUsed: 10_000,
                contextSize: 200_000,
                crowded: false,
                earlier: [],
                error: nil
            ),
            tasks: tasks,
            counts: ProjectCounts(
                working: tasks.filter { $0.status == .working }.count,
                waiting: tasks.filter { $0.status == .waitingOnYou }.count,
                review: tasks.filter { $0.status == .readyForReview }.count,
                done: tasks.filter { $0.status == .done }.count
            ),
            stats: ProjectStats(turns: 1, tools: 4, activeMs: 60_000, files: 1, adds: 10, dels: 2, commits: 0, checksPassed: 0, checksFailed: 0),
            context: ProjectContextInfo(revision: 1, chars: 10, preview: "", updatedAt: nil, by: nil),
            reports: [],
            wakes: ProjectWakes(enabled: true, used: 0, limit: 12, held: false),
            createdAt: 1_700_000_000_000,
            updatedAt: 1_700_000_000_000
        )
    }

    private func makeHostAndCoordinator(
        project: Project,
        layoutKind: MacProjectLayout.Kind = .side,
        paneMode: MacProjectsState.PaneMode = .split,
        tab: MacProjectsState.Tab = .tasks,
        taskId: String? = nil,
        isWindowVisible: Bool = true,
        transcriptPinned: Bool = true,
        reduceMotion: Bool = false
    ) -> (MacProjectThreadHostView, MacProjectThreadCoordinator) {
        let host = MacProjectThreadHostView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        let coord = MacProjectThreadCoordinator()
        coord.attach(hostView: host)
        coord.updateProject(project)
        coord.updateContext(.init(
            projectId: project.id,
            coordinatorSessionId: project.coordinator.sessionId,
            isOpen: true,
            isWindowVisible: isWindowVisible,
            layoutKind: layoutKind,
            paneMode: paneMode,
            tab: tab,
            taskId: taskId,
            transcriptPinned: transcriptPinned,
            reduceMotion: reduceMotion,
            stageSize: CGSize(width: 1200, height: 800),
            isDraggingDivider: false,
            sideMargin: 24,
            liveRowIDs: []
        ))
        coord.reportPaneViewport(CGRect(x: 840, y: 40, width: 360, height: 760))
        if let sid = project.coordinator.sessionId {
            coord.reportCapsuleFrame(CGRect(x: 340, y: 690, width: 200, height: 28), for: sid)
        }
        return (host, coord)
    }

    // MARK: - 1. Path & Geometry Invariants (120 Hz)

    func testPathInvariantsOutgoingAndReturningNoOvershootNoKinksNeverFullSpan() {
        let cases: [(name: String, flight: MacProjectThreadFlight)] = [
            ("out-land-1", .outgoing(from: CGPoint(x: 540, y: 700), to: CGPoint(x: 870, y: 310), portrait: false)),
            ("out-land-b0", .outgoing(from: CGPoint(x: 540, y: 700), to: CGPoint(x: 870, y: 310), portrait: false, index: 0, count: 3)),
            ("out-land-b1", .outgoing(from: CGPoint(x: 540, y: 700), to: CGPoint(x: 870, y: 380), portrait: false, index: 1, count: 3)),
            ("out-land-b2", .outgoing(from: CGPoint(x: 540, y: 700), to: CGPoint(x: 870, y: 450), portrait: false, index: 2, count: 3)),
            ("out-port-1", .outgoing(from: CGPoint(x: 420, y: 1240), to: CGPoint(x: 510, y: 160), portrait: true)),
            ("back-land-1", .returning(from: CGPoint(x: 870, y: 440), to: CGPoint(x: 760, y: 640), portrait: false)),
            ("back-port-1", .returning(from: CGPoint(x: 510, y: 240), to: CGPoint(x: 110, y: 1120), portrait: true)),
        ]

        let expectedElementCount = 2 * (MacProjectThreadSpec.ribbonSegments + 1) + 2 // move + lines + close

        for (name, flight) in cases {
            XCTAssertGreaterThanOrEqual(flight.landingTime, 0.55, "\(name) landingTime below min")
            XCTAssertLessThanOrEqual(flight.landingTime, 0.75, "\(name) landingTime above max")

            let p0 = flight.curve.p0
            let p3 = flight.curve.p3
            var maxPast: CGFloat = 0
            var maxSpan: Double = 0
            var maxKinkDeg: Double = 0
            var maxAlpha: Double = 0

            let step = 1.0 / 120.0
            var t = 0.0
            while t < flight.duration {
                let s = flight.sample(at: t)
                maxAlpha = max(maxAlpha, s.alpha)
                if s.alpha > 0.05 {
                    maxSpan = max(maxSpan, s.head - s.tail)
                }
                for pt in s.outlinePoints {
                    let past: CGFloat = flight.portrait
                        ? max(min(p0.y, p3.y) - pt.y, pt.y - max(p0.y, p3.y))
                        : max(min(p0.x, p3.x) - pt.x, pt.x - max(p0.x, p3.x))
                    maxPast = max(maxPast, past)
                }
                if s.centerline.count >= 3 {
                    let first = s.centerline.first!, last = s.centerline.last!
                    let chordLen = hypot(last.x - first.x, last.y - first.y)
                    if chordLen > 40 {
                        for k in 1..<(s.centerline.count - 1) {
                            let a = atan2(s.centerline[k].y - s.centerline[k - 1].y, s.centerline[k].x - s.centerline[k - 1].x)
                            let b = atan2(s.centerline[k + 1].y - s.centerline[k].y, s.centerline[k + 1].x - s.centerline[k].x)
                            var diff = abs(b - a)
                            if diff > .pi { diff = 2 * .pi - diff }
                            maxKinkDeg = max(maxKinkDeg, diff * 180 / .pi)
                        }
                    }
                }
                t += step
            }

            // No overshoot beyond half-width tip cap (<= 1.0 pt)
            XCTAssertLessThanOrEqual(maxPast, 1.0, "\(name) overshot endpoints by \(maxPast) pt")
            // Never spans 100% end-to-end while visible
            XCTAssertLessThan(maxSpan, 0.98, "\(name) spanned full path (\(maxSpan))")
            // Smooth curve without kinks
            XCTAssertLessThan(maxKinkDeg, 20.0, "\(name) kinked at \(maxKinkDeg) deg")
            // Portrait uses portraitAlphaScale opacity cap
            let expectedCap = (flight.direction == .outgoing ? MacProjectThreadSpec.Outgoing.peakAlpha : MacProjectThreadSpec.Returning.peakAlpha)
                * (flight.portrait ? MacProjectThreadSpec.portraitAlphaScale : 1.0)
            XCTAssertLessThanOrEqual(maxAlpha, expectedCap + 0.001, "\(name) alpha exceeded cap")

            // Fixed vertex topology across every keyframe for smooth Core Animation path morphing
            let kf = flight.makeKeyframes()
            XCTAssertEqual(kf.paths.count, kf.alphas.count)
            XCTAssertEqual(kf.paths.count, kf.keyTimes.count)
            for path in kf.paths {
                var count = 0
                path.applyWithBlock { _ in count += 1 }
                XCTAssertEqual(count, expectedElementCount, "\(name) keyframe vertex topology mismatch")
            }
        }
    }

    // MARK: - 2. Triggers & Precondition Guards

    func testLiveOutgoingTriggersAndLaunchesMultipleTasksWithStaggerAndDistinctCurves() {
        let e1 = makeTask(id: "e1", agent: "claude", statusAt: 100)
        let b1 = makeTask(id: "b1", agent: "agy", statusAt: 300)
        let b2 = makeTask(id: "b2", agent: "claude", statusAt: 290)
        let b3 = makeTask(id: "b3", agent: "codex", statusAt: 280)
        let project = makeProject(tasks: [b1, b2, b3, e1])
        let (host, coord) = makeHostAndCoordinator(project: project)

        // Pre-report row geometries (collapsed at top of working section, y = 260)
        let geo = MacProjectThreadCoordinator.RowGeometry(
            slotFrame: CGRect(x: 860, y: 260, width: 320, height: 0),
            naturalHeight: 68,
            iconOffset: MacProjectTaskRow.iconCenterOffset
        )
        for id in ["b1", "b2", "b3"] { coord.reportRowGeometry(geo, for: id) }

        var launched: [(MacProjectThreadFlight, Color, CFTimeInterval)] = []
        coord.onFlightLaunched = { f, c, d in launched.append((f, c, d)) }

        coord.handleLiveBoardTasks(projectId: project.id, taskIds: ["b1", "b2", "b3"], project: project)

        XCTAssertEqual(launched.count, 3, "Three new tasks must launch three threads")
        XCTAssertEqual(host.activeFlightCount, 3)
        XCTAssertEqual(launched[0].2, 0.0, accuracy: 0.005)
        XCTAssertEqual(launched[1].2, 0.09, accuracy: 0.005)
        XCTAssertEqual(launched[2].2, 0.18, accuracy: 0.005)
        // Distinct curve handles and stacked target Y coordinates
        XCTAssertNotEqual(launched[0].0.curve.p1.x, launched[2].0.curve.p1.x)
        XCTAssertEqual(launched[1].0.curve.p3.y - launched[0].0.curve.p3.y, 68, accuracy: 0.5)
        XCTAssertEqual(launched[2].0.curve.p3.y - launched[1].0.curve.p3.y, 68, accuracy: 0.5)
        XCTAssertNotNil(coord.taskEntrance(for: "b1"))
        XCTAssertEqual(coord.taskEntrance(for: "b1")?.landed, false)

        coord.interrupt()
        XCTAssertEqual(host.activeFlightCount, 0)
        XCTAssertTrue(coord.stagedTasks.isEmpty)
    }

    func testGuardsBlockTriggerWhenHiddenCollapsedOtherTabTaskDetailPagingOrUnpinned() {
        let t1 = makeTask(id: "t1")
        let project = makeProject(tasks: [t1])
        let geo = MacProjectThreadCoordinator.RowGeometry(
            slotFrame: CGRect(x: 860, y: 260, width: 320, height: 68),
            naturalHeight: 68,
            iconOffset: MacProjectTaskRow.iconCenterOffset
        )

        let blockedConfigs: [(String, MacProjectLayout.Kind, MacProjectsState.PaneMode, MacProjectsState.Tab, String?, Bool, Bool)] = [
            ("windowHidden", .side, .split, .tasks, nil, false, true),
            ("collapsed", .stacked, .collapsed, .tasks, nil, true, true),
            ("maximized", .stacked, .maximized, .tasks, nil, true, true),
            ("paging", .paging, .split, .tasks, nil, true, true),
            ("notesTab", .side, .split, .notes, nil, true, true),
            ("reportsTab", .side, .split, .reports, nil, true, true),
            ("taskDetailOpen", .side, .split, .tasks, "t1", true, true),
            ("scrolledAway", .side, .split, .tasks, nil, true, false),
        ]

        for (label, kind, mode, tab, openTask, visible, pinned) in blockedConfigs {
            let (host, coord) = makeHostAndCoordinator(
                project: project,
                layoutKind: kind,
                paneMode: mode,
                tab: tab,
                taskId: openTask,
                isWindowVisible: visible,
                transcriptPinned: pinned
            )
            coord.reportRowGeometry(geo, for: "t1")
            var launched = 0
            coord.onFlightLaunched = { _, _, _ in launched += 1 }
            coord.handleLiveBoardTasks(projectId: project.id, taskIds: ["t1"], project: project)
            XCTAssertEqual(launched, 0, "Guard \(label) must block flight")
            XCTAssertEqual(host.activeFlightCount, 0, "Guard \(label) must leave zero shape layers")
            XCTAssertTrue(coord.stagedTasks.isEmpty, "Guard \(label) must not hide row")
        }
    }

    func testLoadReconnectRestoreAndProjectSwitchNeverTrigger() throws {
        let model = AppModel(persisting: false)
        let t1 = makeTask(id: "t1")
        let t2 = makeTask(id: "t2")
        let proj1 = makeProject(id: "p1", tasks: [t1])
        let proj1WithT2 = makeProject(id: "p1", tasks: [t1, t2])
        let board1 = ProjectsBoard(projects: [proj1], archived: [], waiting: 0, updatedAt: 100)
        let board2 = ProjectsBoard(projects: [proj1WithT2], archived: [], waiting: 0, updatedAt: 200)

        let (_, coord) = makeHostAndCoordinator(project: proj1)
        coord.startListening()
        defer { coord.stopListening() }
        let geo = MacProjectThreadCoordinator.RowGeometry(
            slotFrame: CGRect(x: 860, y: 260, width: 320, height: 68),
            naturalHeight: 68,
            iconOffset: MacProjectTaskRow.iconCenterOffset
        )
        coord.reportRowGeometry(geo, for: "t1")
        coord.reportRowGeometry(geo, for: "t2")

        var launched = 0
        coord.onFlightLaunched = { _, _, _ in launched += 1 }

        // 1. Initial load via applyProjectsBoard (projects/list / restore) -> NO
        let json1 = try JSON(encoding: board1)
        model.applyProjectsBoard(json1)
        XCTAssertEqual(launched, 0, "Initial board load must not trigger")

        // 2. Restore / refresh via applyProjectsBoard with new task -> NO
        let json2 = try JSON(encoding: board2)
        model.applyProjectsBoard(json2)
        XCTAssertEqual(launched, 0, "Restore/refresh applyProjectsBoard must not trigger")

        // 3. Reconnect via `ready` with new task -> NO
        let t3 = makeTask(id: "t3")
        coord.reportRowGeometry(geo, for: "t3")
        let board3 = ProjectsBoard(projects: [makeProject(id: "p1", tasks: [t1, t2, t3])], archived: [], waiting: 0, updatedAt: 300)
        let hostMeta = BridgeHost(version: "1", protocolVersion: 1, hostname: "mac", home: "/tmp", platform: "darwin",
                                  multiAgent: true, team: false, usage: false, boot: "b1")
        let readyInfo = BridgeInfo(
            bridge: hostMeta,
            agents: [],
            running: [],
            team: nil,
            projects: board3, workspaces: nil,
            desk: true
        )
        var readyMsg = try BridgeFrames.push("ready", readyInfo)
        if case .object(var dict) = readyMsg {
            dict["pending"] = .array([])
            readyMsg = .object(dict)
        }
        model.handle(readyMsg)
        XCTAssertEqual(launched, 0, "Reconnect ready payload must not trigger")

        // 4. Live `projects` push for ANOTHER project -> NO
        let other = makeProject(id: "p-other", tasks: [makeTask(id: "other-1")])
        let board4 = ProjectsBoard(projects: [makeProject(id: "p1", tasks: [t1, t2, t3]), other], archived: [], waiting: 0, updatedAt: 400)
        model.handle(.object(["op": .string("projects"), "board": try JSON(encoding: board4)]))
        XCTAssertEqual(launched, 0, "New project or non-open project must not trigger")

        // 5. Live `projects` push with a new task in the OPEN project -> YES
        let t4 = makeTask(id: "t4")
        coord.reportRowGeometry(geo, for: "t4")
        let board5 = ProjectsBoard(projects: [makeProject(id: "p1", tasks: [t1, t2, t3, t4]), other], archived: [], waiting: 0, updatedAt: 500)
        model.handle(.object(["op": .string("projects"), "board": try JSON(encoding: board5)]))
        XCTAssertEqual(launched, 1, "Live projects push adding task to open project must trigger")
        coord.interrupt()
    }

    func testReturnTriggerFiresOnlyOnLiveProjectEventsNotHistoryOrReset() throws {
        let store = ChatStore(sessionId: "coord-1")
        let t1 = makeTask(id: "e2", agent: "agy", status: .readyForReview)
        let project = makeProject(coordinatorSession: "coord-1", tasks: [t1])
        let (_, coord) = makeHostAndCoordinator(project: project)
        coord.startListening()
        defer { coord.stopListening() }
        coord.reportRowGeometry(
            .init(slotFrame: CGRect(x: 860, y: 420, width: 320, height: 64), naturalHeight: 64, iconOffset: MacProjectTaskRow.iconCenterOffset),
            for: "e2"
        )

        func makeEventUpdate(messageId: String) -> JSON {
            .object([
                "sessionUpdate": .string("user_message_chunk"),
                "messageId": .string(messageId),
                "content": .object(["type": .string("text"), "text": .string("Task finished")]),
                "_meta": .object([
                    "leash": .object([
                        "synthetic": .bool(true),
                        "project": .object([
                            "kind": .string("events"),
                            "events": .array([
                                .object([
                                    "taskId": .string("e2"),
                                    "title": .string("Tailscale status"),
                                    "status": .string("readyForReview"),
                                ]),
                            ]),
                        ]),
                    ]),
                ]),
            ])
        }

        // 1. reset (initial load / reconnect) -> NO
        store.reset(events: [.object(["seq": .number(1), "update": makeEventUpdate(messageId: "m1")])])
        XCTAssertTrue(coord.stagedCards.isEmpty, "reset(events:) must not stage return card")

        // 2. prependHistory (scroll up) -> NO
        store.prependHistory(events: [.object(["seq": .number(0), "update": makeEventUpdate(messageId: "m0")])])
        XCTAssertTrue(coord.stagedCards.isEmpty, "prependHistory must not stage return card")

        // 3. ingest with live: false (catch-up) -> NO
        store.ingest(seq: 2, update: makeEventUpdate(messageId: "m2"), live: false)
        XCTAssertTrue(coord.stagedCards.isEmpty, "non-live ingest must not stage return card")

        // 4. ingest with live: true -> YES (card staged)
        store.ingest(seq: 3, update: makeEventUpdate(messageId: "m3"), live: true)
        XCTAssertNil(store.loadError, "Event JSON must decode cleanly")
        XCTAssertEqual(coord.stagedCards.count, 1, "live ProjectNoteKind.events must stage return card")
        coord.interrupt()
    }

    func testNaturalFlightCompletionCleansUpAllShapeLayers() async {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let host = MacProjectThreadHostView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }

        let flight = MacProjectThreadFlight.outgoing(from: CGPoint(x: 120, y: 300), to: CGPoint(x: 420, y: 120), portrait: false)
        _ = host.launch(flight: flight, color: AgentAura.color(for: "claude"), delay: 0)
        XCTAssertEqual(host.activeFlightCount, 1)
        XCTAssertEqual(host.layer?.sublayers?.count, 1)

        let cleared = await waitUntil(timeout: 2.0, "flight shape layer removed on completion") {
            host.activeFlightCount == 0 && (host.layer?.sublayers?.isEmpty ?? true)
        }
        XCTAssertTrue(cleared, "Completed flight must leave zero shape layers in the layer tree")
    }

    // MARK: - 3. Hard Timeout, Interruption, Cleanup & Reduce Motion

    func testHardTimeoutRevealsUnresolvedStagedRowWithinLimit() async {
        let t1 = makeTask(id: "t-slow")
        let project = makeProject(tasks: [t1])
        let (_, coord) = makeHostAndCoordinator(project: project)
        coord.anchorWaitSeconds = 0.50
        coord.hardTimeoutSeconds = 0.12

        // Do NOT report geometry for t-slow -> stays waiting for anchor until hard timeout fires.
        coord.handleLiveBoardTasks(projectId: project.id, taskIds: ["t-slow"], project: project)
        XCTAssertNotNil(coord.taskEntrance(for: "t-slow"))

        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(coord.taskEntrance(for: "t-slow"), "Hard timeout must reveal staged row even if anchor never resolved")
    }

    func testInterruptionCleansUpLayersAndRevealsStagedRowsImmediately() {
        let t1 = makeTask(id: "t1")
        let project = makeProject(tasks: [t1])
        let (host, coord) = makeHostAndCoordinator(project: project)
        coord.reportRowGeometry(
            .init(slotFrame: CGRect(x: 860, y: 260, width: 320, height: 68), naturalHeight: 68, iconOffset: MacProjectTaskRow.iconCenterOffset),
            for: "t1"
        )

        func launchAndVerifyInterrupt(_ reason: String, trigger: () -> Void) {
            coord.handleLiveBoardTasks(projectId: project.id, taskIds: ["t1"], project: project)
            XCTAssertEqual(host.activeFlightCount, 1, "\(reason): expected active flight")
            XCTAssertEqual(host.layer?.sublayers?.count, 1, "\(reason): expected 1 shape sublayer")
            XCTAssertNotNil(coord.taskEntrance(for: "t1"))

            trigger()

            XCTAssertEqual(host.activeFlightCount, 0, "\(reason): activeFlightCount must be 0")
            XCTAssertEqual(host.layer?.sublayers?.count ?? 0, 0, "\(reason): sublayers must be cleaned up")
            XCTAssertTrue(coord.stagedTasks.isEmpty, "\(reason): staged row must be revealed immediately")
        }

        // Resize
        launchAndVerifyInterrupt("resize") {
            var next = coord.context
            next.stageSize = CGSize(width: 1100, height: 800)
            coord.updateContext(next)
        }
        // Reset size back
        var restored = coord.context
        restored.stageSize = CGSize(width: 1200, height: 800)
        coord.updateContext(restored)

        // Divider drag
        launchAndVerifyInterrupt("dividerDrag") {
            var next = coord.context
            next.isDraggingDivider = true
            coord.updateContext(next)
        }
        restored.isDraggingDivider = false
        coord.updateContext(restored)

        // Window hidden
        launchAndVerifyInterrupt("windowHidden") {
            var next = coord.context
            next.isWindowVisible = false
            coord.updateContext(next)
        }
        restored.isWindowVisible = true
        coord.updateContext(restored)

        // User scroll
        launchAndVerifyInterrupt("userScroll") {
            coord.transcriptProbe.onUserScroll?()
        }

        // Project switch
        launchAndVerifyInterrupt("projectSwitch") {
            var next = coord.context
            next.projectId = "proj-2"
            coord.updateContext(next)
        }
    }

    func testReduceMotionLaunchesZeroShapeLayersAndCleansUp() async {
        let t1 = makeTask(id: "rm1", agent: "claude")
        let project = makeProject(tasks: [t1])
        let (host, coord) = makeHostAndCoordinator(project: project, reduceMotion: true)
        coord.reportRowGeometry(
            .init(slotFrame: CGRect(x: 860, y: 260, width: 320, height: 68), naturalHeight: 68, iconOffset: MacProjectTaskRow.iconCenterOffset),
            for: "rm1"
        )

        var launched = 0
        coord.onFlightLaunched = { _, _, _ in launched += 1 }

        coord.handleLiveBoardTasks(projectId: project.id, taskIds: ["rm1"], project: project)
        XCTAssertEqual(launched, 0, "Reduce Motion must never launch a flight")
        XCTAssertEqual(host.activeFlightCount, 0)
        XCTAssertEqual(host.layer?.sublayers?.count ?? 0, 0)
        XCTAssertNotNil(coord.capsuleTint, "Reduce Motion should tint capsule briefly")
        XCTAssertEqual(coord.taskEntrance(for: "rm1")?.reduceMotion, true)

        try? await Task.sleep(for: .milliseconds(750))
        XCTAssertNil(coord.capsuleTint)
        XCTAssertTrue(coord.stagedTasks.isEmpty)
    }

    func testHostViewIsClickThroughHiddenFromVoiceOverAndReturnColorUsesStatusForFailedOrWaiting() {
        let host = MacProjectThreadHostView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        XCTAssertNil(host.hitTest(NSPoint(x: 100, y: 100)), "Thread host must be click-through")
        XCTAssertFalse(host.isAccessibilityElement(), "Thread host must stay hidden from VoiceOver")

        let agyTask = makeTask(id: "a1", agent: "agy", status: .readyForReview)
        let okEvent = ProjectEvent(taskId: "a1", title: "OK", status: .readyForReview, reason: nil)
        let failEvent = ProjectEvent(taskId: "a1", title: "Fail", status: .waitingOnYou, reason: .failed)
        let waitEvent = ProjectEvent(taskId: "a1", title: "Wait", status: .waitingOnYou, reason: .permission)

        XCTAssertEqual(MacProjectThreadSpec.returnColor(event: okEvent, task: agyTask), AgentAura.color(for: "agy"))
        XCTAssertEqual(MacProjectThreadSpec.returnColor(event: failEvent, task: agyTask), Theme.danger)
        XCTAssertEqual(MacProjectThreadSpec.returnColor(event: waitEvent, task: agyTask), Theme.attention)
    }

    func testInitialMountOrderPreservesCapsuleAndRowAnchorsAcrossInitialUpdateContext() {
        // Real SwiftUI mount order: child views report capsule & row geometry BEFORE `MacProjectColumns.onAppear`
        // transitions `context.projectId` from "" -> "proj-1" and `coordinatorSessionId` from nil -> "coord-1".
        let e1 = makeTask(id: "e1", agent: "claude", statusAt: 100)
        let n1 = makeTask(id: "n1", agent: "claude", statusAt: 200)
        let project = makeProject(id: "proj-1", coordinatorSession: "coord-1", tasks: [n1, e1])
        let host = MacProjectThreadHostView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        let coord = MacProjectThreadCoordinator()
        coord.attach(hostView: host)

        let capsuleRect = CGRect(x: 340, y: 740, width: 220, height: 28)
        let existingRowGeo = MacProjectThreadCoordinator.RowGeometry(
            slotFrame: CGRect(x: 860, y: 310, width: 320, height: 68),
            naturalHeight: 68,
            iconOffset: MacProjectTaskRow.iconCenterOffset
        )
        // Step 1: Child geometry arrives while context still has initial defaults (projectId == "", coordinatorSessionId == nil)
        coord.reportCapsuleFrame(capsuleRect, for: "coord-1")
        coord.reportRowGeometry(existingRowGeo, for: "e1")
        coord.reportPaneViewport(CGRect(x: 840, y: 40, width: 360, height: 760))

        // Step 2: Parent `onAppear` populates context for the open project
        coord.updateProject(project)
        coord.updateContext(.init(
            projectId: project.id,
            coordinatorSessionId: "coord-1",
            isOpen: true,
            isWindowVisible: true,
            layoutKind: .side,
            paneMode: .split,
            tab: .tasks,
            taskId: nil,
            transcriptPinned: true,
            reduceMotion: false,
            stageSize: CGSize(width: 1200, height: 800),
            isDraggingDivider: false,
            sideMargin: 24,
            liveRowIDs: []
        ))

        // Step 3: New task arrives live; capsule anchor must still be present (not wiped by updateContext!)
        let newRowGeo = MacProjectThreadCoordinator.RowGeometry(
            slotFrame: CGRect(x: 860, y: 240, width: 320, height: 0),
            naturalHeight: 68,
            iconOffset: MacProjectTaskRow.iconCenterOffset
        )
        coord.reportRowGeometry(newRowGeo, for: "n1")

        var launched: [MacProjectThreadFlight] = []
        coord.onFlightLaunched = { f, _, _ in launched.append(f) }
        coord.handleLiveBoardTasks(projectId: project.id, taskIds: ["n1"], project: project)

        XCTAssertEqual(launched.count, 1)
        let expectedOrigin = MacProjectThreadSpec.capsuleOrigin(from: capsuleRect, portrait: false)
        XCTAssertEqual(launched[0].curve.p0.x, expectedOrigin.x, accuracy: 0.5, "Outgoing flight must start at capsule right edge")
        XCTAssertEqual(launched[0].curve.p0.y, expectedOrigin.y, accuracy: 0.5, "Outgoing flight must start at capsule midY")
        XCTAssertNotNil(coord.rowGeometries["e1"], "Existing row geometry reported before updateContext must be preserved")
        coord.interrupt()
    }
}
