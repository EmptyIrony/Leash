import Foundation
import XCTest
@testable import Leash

@MainActor
final class LinkPathTests: XCTestCase {
    func testLatencySmoothingAndReset() {
        var lat = LinkLatency()
        XCTAssertNil(lat.roundedMs)
        XCTAssertNil(lat.record(-5))
        XCTAssertNil(lat.record(.nan))
        XCTAssertEqual(lat.record(20), 20)
        // A single spike should be smoothed instead of jumping straight to 120 ms.
        XCTAssertEqual(lat.record(120), 55)
        // Returning to 20 ms settles smoothly back down.
        XCTAssertEqual(lat.record(20), 43)
        XCTAssertEqual(lat.record(20), 35)
        lat.reset()
        XCTAssertNil(lat.roundedMs)
        XCTAssertEqual(lat.record(180), 180)
    }

    func testWordingEnAndZhHans() {
        let en = Locale(identifier: "en")
        let zh = Locale(identifier: "zh-Hans")

        let direct = LinkPathPush(kind: .direct, relay: nil)
        let relayedTok = LinkPathPush(kind: .relayed, relay: "tok")
        let relayedUnknown = LinkPathPush(kind: .relayed, relay: "xyz")
        let local = LinkPathPush(kind: .local, relay: nil)
        let unknown = LinkPathPush(kind: .unknown, relay: nil)

        XCTAssertEqual(LinkPathDisplay.badgeText(path: direct, latencyMs: 24, locale: en), "Direct · 24 ms")
        XCTAssertEqual(LinkPathDisplay.badgeText(path: direct, latencyMs: 24, locale: zh), "直连 · 24 ms")
        XCTAssertEqual(LinkPathDisplay.badgeText(path: direct, latencyMs: nil, locale: zh), "直连")

        XCTAssertEqual(LinkPathDisplay.badgeText(path: relayedTok, latencyMs: 180, locale: en), "Relayed · Tokyo · 180 ms")
        XCTAssertEqual(LinkPathDisplay.badgeText(path: relayedTok, latencyMs: 180, locale: zh), "中转 · 东京 · 180 ms")
        XCTAssertEqual(LinkPathDisplay.badgeText(path: relayedUnknown, latencyMs: 210, locale: zh), "中转 · xyz · 210 ms")

        // Local and unknown show latency only (or nil when no latency yet).
        XCTAssertEqual(LinkPathDisplay.badgeText(path: local, latencyMs: 4, locale: zh), "4 ms")
        XCTAssertNil(LinkPathDisplay.badgeText(path: local, latencyMs: nil, locale: zh))
        XCTAssertEqual(LinkPathDisplay.badgeText(path: unknown, latencyMs: 32, locale: en), "32 ms")
        XCTAssertNil(LinkPathDisplay.badgeText(path: unknown, latencyMs: nil, locale: en))

        XCTAssertTrue(LinkPathDisplay.isRelayed(relayedTok))
        XCTAssertFalse(LinkPathDisplay.isRelayed(direct))
        XCTAssertFalse(LinkPathDisplay.isRelayed(local))
    }

    func testShorteningDropsAgentsBeforePath() {
        let badge = "中转 · 东京 · 180 ms"
        let agents = "3 个 Agent 就绪"

        // Plenty of room: keeps bridge, path, and agents.
        let full = LinkPathDisplay.statusLine(bridge: "Mac mini", pathBadge: badge, agents: agents, maxUnits: 60)
        XCTAssertEqual(full, "Mac mini · 中转 · 东京 · 180 ms · 3 个 Agent 就绪")

        // Tight width: drops agents count first, keeps bridge and path intact.
        let compact = LinkPathDisplay.statusLine(bridge: "Mac mini", pathBadge: badge, agents: agents, maxUnits: 34)
        XCTAssertEqual(compact, "Mac mini · 中转 · 东京 · 180 ms")

        // Long bridge name: drops agents count and truncates bridge name, never truncating the path badge.
        let longBridge = LinkPathDisplay.statusLine(
            bridge: "Jerry-Studio-Workstation-2026.local",
            pathBadge: badge,
            agents: agents,
            maxUnits: 34
        )
        XCTAssertTrue(longBridge.hasSuffix(" · \(badge)"), "path badge must remain intact: \(longBridge)")
        XCTAssertTrue(longBridge.contains("…"), "long bridge name should truncate: \(longBridge)")
        XCTAssertFalse(longBridge.contains(agents), "agents count gives way first: \(longBridge)")
    }

    func testAppModelHandlesLinkPathPushAndResetsOnDisconnect() throws {
        let model = AppModel(persisting: false)
        model.connection = .connected
        model.macName = "Mac mini"
        model.agents = [
            AgentInfo(id: "agy", label: "Antigravity", state: "ready", home: "/Users/me", imageInput: true),
            AgentInfo(id: "claude", label: "Claude Code", state: "ready", home: "/Users/me", imageInput: true),
        ]

        model.handle(["op": "link_path", "kind": "relayed", "relay": "hkg"])
        XCTAssertEqual(model.linkPath, LinkPathPush(kind: .relayed, relay: "hkg"))
        model.linkLatencyMs = 185
        XCTAssertTrue(model.statusText.contains("185 ms"))

        model.handle(["op": "link_path", "kind": "direct"])
        XCTAssertEqual(model.linkPath, LinkPathPush(kind: .direct, relay: nil))
    }
}
