import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import Leash

/// Automated macOS visual snapshot, layout bounds, and appearance-parity regression tests for Leash's
/// kinetic & multi-agent craft views. Set `LEASH_SNAPSHOT_DIR=/path/to/dir` to export 2x Retina PNGs
/// for visual inspection; normal test runs validate offscreen rendering, non-blank pixels, and layout invariants.
@MainActor
final class LeashVisualSnapshotTests: XCTestCase {
    private var snapshotDir: URL? {
        let raw = ProcessInfo.processInfo.environment["LEASH_SNAPSHOT_DIR"]
            ?? (try? String(contentsOfFile: "/tmp/leash_snapshot_target.txt", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
        guard let raw, !raw.isEmpty else { return nil }
        let url = URL(fileURLWithPath: raw, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeRichModel() -> AppModel {
        let model = AppModel()
        model.connection = .connected
        model.agents = [
            AgentInfo(id: "agy", label: "Antigravity", state: "ready", home: "/Users/tester", imageInput: true),
            AgentInfo(id: "claude", label: "Claude Code", state: "ready", home: "/config", imageInput: true),
            AgentInfo(id: "codex", label: "Codex", state: "ready", home: "/Users/tester", imageInput: true),
        ]
        model.bridgeHome = "/Users/tester"
        model.bridgeHostname = "dev-mac.local"
        model.bridgePlatform = "darwin"

        let s1 = model.store(for: "ses-claude")
        s1.agent = "claude"
        s1.title = "Refactor cache invalidation pipeline"
        s1.cwd = "/config/workspace/Leash"
        s1.running = true
        s1.turnStartedAt = Date().addingTimeInterval(-18)
        s1.entries = [
            .message(MessageItem(role: .user, text: "Audit our cache layer for concurrency races and propose a cleaner actor design.", messageId: nil)),
            .message(MessageItem(role: .agent, text: "I isolated the cache ledger onto a dedicated `@MainActor` ring buffer and eliminated the stale read window between reconnect and delta flush.", messageId: nil)),
            .stats(TurnStats([
                "durationMs": .number(12400),
                "inputTokens": .number(18400),
                "outputTokens": .number(1420),
                "cachedTokens": .number(14200),
                "tokensPerSecond": .number(114.5),
                "costUsd": .number(0.42),
            ])),
        ]

        let s2 = model.store(for: "ses-codex")
        s2.agent = "codex"
        s2.title = "Add Swift 6 concurrency regression tests"
        s2.cwd = "/Users/tester/workspace/Leash"
        s2.running = false
        s2.entries = [
            .message(MessageItem(role: .user, text: "Verify our lock-free queue under burst writes.", messageId: nil)),
            .message(MessageItem(role: .agent, text: "Added 14 stress tests covering out-of-order sequence numbers, duplicate echoes, and reconnect storms. All tests pass in 0.42s.", messageId: nil)),
            .stats(TurnStats([
                "durationMs": .number(9200),
                "inputTokens": .number(9200),
                "outputTokens": .number(890),
                "cachedTokens": .number(7100),
                "tokensPerSecond": .number(96.7),
                "costUsd": .number(0.19),
            ])),
        ]

        let s3 = model.store(for: "ses-agy")
        s3.agent = "agy"
        s3.title = "Polish Orbit ignition choreography"
        s3.cwd = "/Users/tester/workspace/Leash"
        s3.running = true
        s3.turnStartedAt = Date().addingTimeInterval(-7)
        s3.entries = [
            .message(MessageItem(role: .user, text: "Tune spring damping for the orbital dial.", messageId: nil)),
            .message(MessageItem(role: .thought, text: "Evaluating spring response 0.46 with 0.14 bounce against the 3-node avionics stagger…", messageId: nil)),
        ]

        model.sessions = [
            SessionSummary(id: "ses-claude", agent: "claude", cwd: s1.cwd ?? "", title: s1.title, updatedAt: Date(), running: true, pendingCount: 0),
            SessionSummary(id: "ses-codex", agent: "codex", cwd: s2.cwd ?? "", title: s2.title, updatedAt: Date().addingTimeInterval(-120), running: false, pendingCount: 0),
            SessionSummary(id: "ses-agy", agent: "agy", cwd: s3.cwd ?? "", title: s3.title, updatedAt: Date().addingTimeInterval(-40), running: true, pendingCount: 0),
        ]
        model.running = ["ses-claude", "ses-agy"]
        model.usageReports[.today] = makeSampleUsageReport(period: .today)
        model.usageReports[.days7] = makeSampleUsageReport(period: .days7)
        return model
    }

    private func makeSampleUsageReport(period: UsagePeriod) -> UsageReport {
        let mult: Double = period == .today ? 1.0 : 5.4
        let today = period == .today
        // Token counts are whole numbers on the wire.
        func tokens(input: Double, output: Double, read: Double, write: Double) -> [String: JSON] {
            [
                "inputTokens": .number((input * mult).rounded()),
                "outputTokens": .number((output * mult).rounded()),
                "cachedReadTokens": .number((read * mult).rounded()),
                "cachedWriteTokens": .number((write * mult).rounded()),
                "thoughtTokens": 0,
                "totalTokens": .number(((input + output + read + write) * mult).rounded()),
            ]
        }
        func row(_ t: [String: JSON], _ fields: [String: JSON]) -> JSON {
            .object(t.merging(fields) { _, new in new })
        }
        func agentRow(_ agent: String, cost: Double, turns: Double, _ t: [String: JSON]) -> JSON {
            row(t, [
                "agent": .string(agent), "label": .string(agent),
                "costUsd": .number(cost * mult), "reportedCostUsd": .number(cost * mult), "estimatedCostUsd": 0,
                "externalCostUsd": 0, "externalTokens": 0, "externalTurns": 0, "turns": .number(turns),
            ])
        }
        let claude = tokens(input: 22_000, output: 8_600, read: 240_000, write: 11_000)
        let json: JSON = [
            "period": .string(period.rawValue),
            "fromMs": 1_797_177_600_000,
            "toMs": 1_797_264_000_000,
            "timezone": "Asia/Shanghai",
            "granularity": .string(today ? "hour" : "day"),
            "generatedAt": .number(Date().timeIntervalSince1970 * 1000),
            "totals": row(tokens(input: 48_200, output: 16_800, read: 412_000, write: 18_400), [
                "costUsd": .number(14.82 * mult), "reportedCostUsd": .number(14.82 * mult), "estimatedCostUsd": 0,
                "externalCostUsd": 0, "externalTokens": 0, "externalTurns": 0,
                "turns": .number(today ? 24 : 118), "unpricedModels": [],
            ]),
            "buckets": [],
            "byAgent": [
                agentRow("claude", cost: 8.46, turns: today ? 11 : 54, claude),
                agentRow("agy", cost: 4.12, turns: today ? 8 : 40, tokens(input: 16_200, output: 5_100, read: 118_000, write: 4_900)),
                agentRow("codex", cost: 2.24, turns: today ? 5 : 24, tokens(input: 10_000, output: 3_100, read: 54_000, write: 2_500)),
            ],
            "byModel": [
                row(claude, [
                    "agent": "claude", "model": "claude-sonnet-4-6", "costUsd": .number(8.46 * mult), "costSource": "reported",
                    "turns": .number(today ? 11 : 54), "externalTurns": 0,
                ]),
            ],
            "quotaWindows": [],
            "pricing": ["cachedModels": 0],
        ]
        return try! json.decoded(as: UsageReport.self, what: "sample usage report")
    }

    /// Renders a SwiftUI view inside an offscreen AppKit `NSHostingView` with exact `NSAppearance`
    /// and validates pixel output (non-blank, non-uniform) while optionally exporting a 2x Retina PNG.
    @discardableResult
    private func renderSnapshot<V: View>(
        _ name: String,
        size: CGSize,
        dark: Bool,
        view: V
    ) -> NSBitmapImageRep {
        let appearanceName: NSAppearance.Name = dark ? .darkAqua : .aqua
        let appearance = NSAppearance(named: appearanceName)!
        let wrapped = view
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, dark ? .dark : .light)

        var rep: NSBitmapImageRep!
        appearance.performAsCurrentDrawingAppearance {
            let hosting = NSHostingView(rootView: wrapped)
            hosting.appearance = appearance
            hosting.frame = CGRect(origin: .zero, size: size)
            hosting.layoutSubtreeIfNeeded()

            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.appearance = appearance
            window.backgroundColor = dark ? NSColor(srgbRed: 0.03, green: 0.035, blue: 0.055, alpha: 1) : NSColor.windowBackgroundColor
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))
            hosting.layoutSubtreeIfNeeded()

            let pixelW = Int(size.width * 2)
            let pixelH = Int(size.height * 2)
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixelW,
                pixelsHigh: pixelH,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )!
            bitmap.size = size
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            rep = bitmap
            window.orderOut(nil)
        }

        XCTAssertEqual(rep.pixelsWide, Int(size.width * 2), "\(name): expected 2x width")
        XCTAssertEqual(rep.pixelsHigh, Int(size.height * 2), "\(name): expected 2x height")
        assertNotBlank(rep, name: name)

        if let dir = snapshotDir, let png = rep.representation(using: .png, properties: [:]) {
            let out = dir.appendingPathComponent("\(name).png")
            try? png.write(to: out)
        }
        return rep
    }

    private func assertNotBlank(_ rep: NSBitmapImageRep, name: String) {
        guard let data = rep.bitmapData else {
            XCTFail("\(name): missing bitmap data")
            return
        }
        let step = max(1, (rep.pixelsWide * rep.pixelsHigh) / 4000)
        var minLum = 255
        var maxLum = 0
        for px in stride(from: 0, to: rep.pixelsWide * rep.pixelsHigh, by: step) {
            let off = px * 4
            let lum = (Int(data[off]) * 299 + Int(data[off + 1]) * 587 + Int(data[off + 2]) * 114) / 1000
            if lum < minLum { minLum = lum }
            if lum > maxLum { maxLum = lum }
        }
        XCTAssertGreaterThan(maxLum - minLum, 12, "\(name): rendered image appears blank or flat (lum range \(minLum)...\(maxLum))")
    }

    // MARK: - Snapshot Suites

    func testIgnitionOverlayDarkAndLight() {
        let model = makeRichModel()
        renderSnapshot(
            "01_ignition_dark",
            size: CGSize(width: 960, height: 640),
            dark: true,
            view: MacIgnitionOverlay(agents: model.agents, freezeAtPeak: true) {}
        )
        renderSnapshot(
            "02_ignition_light",
            size: CGSize(width: 960, height: 640),
            dark: false,
            view: MacIgnitionOverlay(agents: model.agents, freezeAtPeak: true) {}
        )
    }

    func testDailyReceiptSheetAndExportDarkAndLight() {
        let model = makeRichModel()
        renderSnapshot(
            "03_receipt_sheet_dark",
            size: CGSize(width: 528, height: 640),
            dark: true,
            view: MacDailyReceiptSheet(initialPeriod: .today).environment(model)
        )
        renderSnapshot(
            "04_receipt_sheet_light",
            size: CGSize(width: 528, height: 640),
            dark: false,
            view: MacDailyReceiptSheet(initialPeriod: .today).environment(model)
        )
        renderSnapshot(
            "05_receipt_card_hover_tilted",
            size: CGSize(width: 528, height: 600),
            dark: true,
            view: ZStack {
                Color(red: 0.05, green: 0.06, blue: 0.09)
                MacDailyReceiptCard(
                    report: model.usageReports[.days7],
                    period: .days7,
                    pointer: CGPoint(x: 0.24, y: 0.18),
                    hovering: true
                )
                .frame(width: 440)
            }
        )
        renderSnapshot(
            "06_receipt_card_empty",
            size: CGSize(width: 500, height: 560),
            dark: true,
            view: ZStack {
                Color(red: 0.05, green: 0.06, blue: 0.09)
                MacDailyReceiptCard(report: nil, period: .today, forExport: true)
                    .frame(width: 440)
            }
        )
    }

    func testLivingHorizonInsideRoundedComposerDarkAndLight() {
        let model = makeRichModel()
        let idle = model.store(for: "ses-codex")
        let streaming = model.store(for: "ses-claude")
        let thinking = model.store(for: "ses-agy")

        @ViewBuilder func gallery() -> some View {
            VStack(spacing: 16) {
                composerMock(label: "Idle · Codex", store: idle, attention: false)
                composerMock(label: "Thinking · Antigravity", store: thinking, attention: false)
                composerMock(label: "Streaming · Claude", store: streaming, attention: false)
                composerMock(label: "Pending Approval · Attention", store: streaming, attention: true)
            }
            .padding(24)
            .background(Theme.macCanvas)
        }

        renderSnapshot("11_horizon_composer_dark", size: CGSize(width: 680, height: 420), dark: true, view: gallery())
        renderSnapshot("12_horizon_composer_light", size: CGSize(width: 680, height: 420), dark: false, view: gallery())
    }

    private func composerMock(label: String, store: ChatStore, attention: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.composer, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
            Text(verbatim: "Ask anything or type / for commands…")
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bgRaised, in: shape)
        .overlay {
            LivingHorizonBar(store: store, hasPendingAttention: attention, height: 2.25)
                .frame(maxHeight: .infinity, alignment: .top)
                .clipShape(shape)
        }
        .overlay {
            shape.strokeBorder(Theme.macHairline, lineWidth: 1)
        }
    }

    func testSecondOpinionPopoverDarkAndLight() {
        let model = makeRichModel()
        let nav = MacNavigation()
        let store = model.store(for: "ses-claude")

        renderSnapshot(
            "13_second_opinion_dark",
            size: CGSize(width: 388, height: 410),
            dark: true,
            view: ZStack {
                Theme.bgBase
                MacSecondOpinionPopover(store: store)
                    .environment(model)
                    .environment(nav)
            }
        )
        renderSnapshot(
            "14_second_opinion_light",
            size: CGSize(width: 388, height: 410),
            dark: false,
            view: ZStack {
                Theme.bgBase
                MacSecondOpinionPopover(store: store)
                    .environment(model)
                    .environment(nav)
            }
        )
    }

    func testParallelRaceSetupAndLiveLanesDarkAndLight() {
        let model = makeRichModel()
        renderSnapshot(
            "15_parallel_race_setup_dark",
            size: CGSize(width: 620, height: 470),
            dark: true,
            view: MacParallelRaceSheet(
                initialPrompt: "Compare three caching strategies for our multi-agent session ledger.",
                initialWorkspace: "~/workspace/Leash",
                onAdopt: { _ in },
                onDismiss: {}
            ).environment(model)
        )

        let now = Date()
        let lanes: [RaceLane] = [
            RaceLane(id: "codex", agentId: "codex", label: "Codex", sessionId: "ses-codex", status: .finished, startedAt: now.addingTimeInterval(-9.2), finishedAt: now, finishRank: 1),
            RaceLane(id: "claude", agentId: "claude", label: "Claude Code", sessionId: "ses-claude", status: .running, startedAt: now.addingTimeInterval(-12.4), finishedAt: nil, finishRank: nil),
            RaceLane(id: "agy", agentId: "agy", label: "Antigravity", sessionId: "ses-agy", status: .running, startedAt: now.addingTimeInterval(-7.0), finishedAt: nil, finishRank: nil),
        ]
        renderSnapshot(
            "16_parallel_race_live_dark",
            size: CGSize(width: 1060, height: 640),
            dark: true,
            view: MacParallelRaceSheet(
                snapshotPrompt: "Compare three caching strategies for our multi-agent session ledger.",
                snapshotWorkspace: "~/workspace/Leash",
                snapshotLanes: lanes
            ).environment(model)
        )
        renderSnapshot(
            "17_parallel_race_live_light",
            size: CGSize(width: 1060, height: 640),
            dark: false,
            view: MacParallelRaceSheet(
                snapshotPrompt: "Compare three caching strategies for our multi-agent session ledger.",
                snapshotWorkspace: "~/workspace/Leash",
                snapshotLanes: lanes
            ).environment(model)
        )
    }

    /// A message the bridge does not have yet, in each state its caption has.
    func testOutgoingMessagesDarkAndLight() {
        let rows: [(String, OutgoingMessage.Note)] = [
            ("Run the tests again and fix what is red.", .sending),
            ("Then update the changelog.", .waiting),
            ("And ship it tonight.", .notSent),
            ("Tag the release.", .unsure),
        ]
        for dark in [true, false] {
            renderSnapshot(
                dark ? "18_outgoing_dark" : "19_outgoing_light",
                size: CGSize(width: 620, height: 380),
                dark: dark,
                view: ZStack {
                    Theme.bgBase
                    VStack(alignment: .leading, spacing: 24) {
                        ForEach(rows, id: \.0) { text, note in
                            VStack(alignment: .leading, spacing: 4) {
                                UserBubble(item: MessageItem(role: .user, text: text, messageId: nil))
                                OutgoingCaption(note: note, canSend: true, send: {}, discard: {})
                            }
                        }
                    }
                    .padding(24)
                }
            )
        }
    }

    /// iOS 393 pt user bubbles + OutgoingCaption in zh-Hans (light & dark), plus 44 pt tap-target floor check.
    func testIOSOutgoingMessagesZhHansDarkAndLight() throws {
        XCTAssertGreaterThanOrEqual(OutgoingCaption.iosMinTapHeight, 44)
        XCTAssertGreaterThanOrEqual(OutgoingCaption.iosTapPadV * 2 + 14.3, 44)
        let bubbleShape = UnevenRoundedRectangle(
            topLeadingRadius: 20, bottomLeadingRadius: 20,
            bottomTrailingRadius: 6, topTrailingRadius: 20, style: .continuous
        )
        let rows: [(String, OutgoingMessage.Note)] = [
            ("帮我重新跑一下测试，顺便看下有没有漏掉的用例。", .waiting),
            ("把刚才那个连接超时的改动也一并合进去吧。", .notSent),
            ("确认没问题的话就准备发今晚的版本。", .unsure),
        ]
        let outDir = (ProcessInfo.processInfo.environment["LEASH_IOS_OUTBOX_SNAPSHOT_DIR"]
            ?? (try? String(contentsOfFile: "/tmp/leash_ios_outbox_dir.txt", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        if let outDir { try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true) }

        for dark in [false, true] {
            let name = dark ? "ios-states-dark" : "ios-states-light"
            let rep = renderSnapshot(
                name,
                size: CGSize(width: 393, height: 332),
                dark: dark,
                view: ZStack(alignment: .topLeading) {
                    SpaceBackground(stars: true)
                    VStack(alignment: .trailing, spacing: 20) {
                        ForEach(rows, id: \.0) { text, note in
                            VStack(alignment: .trailing, spacing: 4) {
                                HStack {
                                    Spacer(minLength: 48)
                                    Text(verbatim: text)
                                        .font(.system(size: 16))
                                        .lineSpacing(3)
                                        .foregroundStyle(Theme.textPrimary)
                                        .padding(.horizontal, 14).padding(.vertical, 10)
                                        .background(Theme.accent.opacity(0.16), in: bubbleShape)
                                }
                                OutgoingCaption(note: note, canSend: true, send: {}, discard: {})
                            }
                            .frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 24)
                }
                .environment(\.locale, Locale(identifier: "zh-Hans"))
            )
            if let outDir, let png = rep.representation(using: .png, properties: [:]) {
                try png.write(to: outDir.appendingPathComponent("\(name).png"))
            }
        }
    }

    private func makeCarriedStore(agent: String) -> ChatStore {
        let store = ChatStore(sessionId: "steer-\(agent)")
        store.agent = agent
        store.running = true
        let cmd = "git clone --depth 1 --branch 5.8 https://example.com/engine/engine.git"
        func user(_ text: String) -> JSON {
            ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": .string(text)],
             "_meta": ["leash": ["synthetic": true]]]
        }
        let updates: [JSON] = [
            user("把引擎源码拉下来，然后编译"),
            ["sessionUpdate": "tool_call", "toolCallId": "r", "title": "Read BUILD.md", "kind": "read", "status": "completed"],
            ["sessionUpdate": "tool_call", "toolCallId": "c", "title": .string(cmd), "kind": "execute", "status": "in_progress",
             "rawInput": ["command": .string(cmd)]],
            user("顺便把 samples 去掉"),
        ]
        for (i, u) in updates.enumerated() { store.ingest(seq: i + 1, update: u, live: true) }
        for case .tool(let t) in store.entries where t.toolCallId == "c" { t.startedAt = Date().addingTimeInterval(-134) }
        store.turnStartedAt = Date().addingTimeInterval(-171)
        return store
    }

    /// Carried step row in zh-Hans dark: Mac width (with & without the "next" line) and iPhone 393 pt width.
    func testCarriedStepDarkZhHans() throws {
        let outDir = (ProcessInfo.processInfo.environment["LEASH_STEER_SNAPSHOT_DIR"]
            ?? (try? String(contentsOfFile: "/tmp/leash_steer_dir.txt", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        if let outDir { try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true) }

        @ViewBuilder func macTranscript(_ store: ChatStore) -> some View {
            ZStack(alignment: .topLeading) {
                Theme.macCanvas
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(store.displayItems()) { item in
                        switch item {
                        case .user(let m): UserBubble(item: m)
                        case .activity(let g): ActivityRow(group: g, store: store, turnStartedAt: store.turnStartedAt, openFile: { _ in })
                        default: EmptyView()
                        }
                    }
                }
                .padding(20)
            }
            .environment(\.locale, Locale(identifier: "zh-Hans"))
        }

        let withNext = makeCarriedStore(agent: "claude")
        let noNext = makeCarriedStore(agent: "codex")
        XCTAssertEqual(withNext.carriedStep?.messageNext, true)
        XCTAssertEqual(noNext.carriedStep?.messageNext, false)

        let shots: [(String, CGSize, AnyView)] = [
            ("mac-carried-with-next", CGSize(width: 520, height: 270), AnyView(macTranscript(withNext))),
            ("mac-carried-no-next", CGSize(width: 520, height: 250), AnyView(macTranscript(noNext))),
            ("mac-carried-ios-width", CGSize(width: 393, height: 340), AnyView(ZStack(alignment: .topLeading) {
                SpaceBackground(stars: true)
                VStack(alignment: .leading, spacing: 10) {
                    let bubble = UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: 6, topTrailingRadius: 20, style: .continuous)
                    ForEach(withNext.displayItems()) { item in
                        switch item {
                        case .user(let m):
                            HStack {
                                Spacer(minLength: 48)
                                Text(verbatim: m.text).font(.system(size: 16)).lineSpacing(3).foregroundStyle(Theme.textPrimary)
                                    .padding(.horizontal, 14).padding(.vertical, 10).background(Theme.accent.opacity(0.16), in: bubble)
                            }
                        case .activity(let g): ActivityRow(group: g, store: withNext, turnStartedAt: withNext.turnStartedAt, openFile: { _ in })
                        default: EmptyView()
                        }
                    }
                    Divider().overlay(Theme.hairline).padding(.vertical, 4)
                    if let c = noNext.carriedStep {
                        CarriedStepRow(carried: c, listedIn: nil, store: noNext)
                    }
                }
                .padding(16)
            }.environment(\.locale, Locale(identifier: "zh-Hans")))),
        ]
        for (name, size, view) in shots {
            let rep = renderSnapshot(name, size: size, dark: true, view: view)
            if let outDir, let png = rep.representation(using: .png, properties: [:]) {
                try png.write(to: outDir.appendingPathComponent("\(name).png"))
            }
        }
    }
}
