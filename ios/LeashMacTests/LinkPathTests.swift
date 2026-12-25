import AppKit
import Foundation
import SwiftUI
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

    /// Renders the 375 pt iPhone header (zh-Hans, light & dark) for direct, relayed, unknown, and a long bridge name.
    /// Set `LEASH_TAILSCALE_SNAPSHOT_DIR` (or `/tmp/leash_tailscale_snapshot_dir.txt`) to export 2x PNGs for review.
    func testIOSHeaderLinkPathSnapshotsZhHansLightAndDark() throws {
        let outDir = (ProcessInfo.processInfo.environment["LEASH_TAILSCALE_SNAPSHOT_DIR"]
            ?? (try? String(contentsOfFile: "/tmp/leash_tailscale_snapshot_dir.txt", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        if let outDir { try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true) }

        struct CaseSpec {
            let id: String
            let bridge: String
            let path: LinkPathPush?
            let latencyMs: Int?
        }

        let cases: [CaseSpec] = [
            CaseSpec(id: "direct", bridge: "Mac mini", path: LinkPathPush(kind: .direct, relay: nil), latencyMs: 24),
            CaseSpec(id: "relayed", bridge: "Mac mini", path: LinkPathPush(kind: .relayed, relay: "tok"), latencyMs: 180),
            CaseSpec(id: "unknown", bridge: "Mac mini", path: LinkPathPush(kind: .unknown, relay: nil), latencyMs: 24),
            CaseSpec(id: "long-bridge", bridge: "Jerry的Mac-Studio-Workstation-2026", path: LinkPathPush(kind: .relayed, relay: "tok"), latencyMs: 180),
        ]

        for dark in [false, true] {
            for item in cases {
                let filename = "iphone-header-\(item.id)-\(dark ? "dark" : "light").png"
                let rep = renderHeaderCard(
                    bridge: item.bridge,
                    path: item.path,
                    latencyMs: item.latencyMs,
                    dark: dark
                )
                XCTAssertGreaterThan(rep.pixelsWide, 0)
                XCTAssertGreaterThan(rep.pixelsHigh, 0)
                if let outDir, let png = rep.representation(using: .png, properties: [:]) {
                    try png.write(to: outDir.appendingPathComponent(filename))
                }
            }
        }
    }

    private func renderHeaderCard(bridge: String, path: LinkPathPush?, latencyMs: Int?, dark: Bool) -> NSBitmapImageRep {
        let size = CGSize(width: 375, height: 118)
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        let header = ZStack(alignment: .topLeading) {
            SpaceBackground(stars: true)
            VStack(alignment: .leading, spacing: 6) {
                // Top toolbar bar mimicking iOS 26 navigation bar actions
                HStack {
                    Image(systemName: "server.rack")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .overlay(alignment: .bottomTrailing) {
                            Circle().fill(Theme.success).frame(width: 7, height: 7)
                                .overlay(Circle().stroke(Theme.bgBase, lineWidth: 1.5))
                                .offset(x: 3, y: 2)
                        }
                        .frame(width: 36, height: 36)
                        .background(.ultraThinMaterial, in: Circle())
                    Spacer()
                    HStack(spacing: 10) {
                        Circle()
                            .stroke(Theme.success.opacity(0.85), lineWidth: 2.5)
                            .frame(width: 18, height: 18)
                            .frame(width: 36, height: 36)
                            .background(.ultraThinMaterial, in: Circle())
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Theme.accent)
                            .frame(width: 36, height: 36)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                }
                // Large title + largeSubtitle at 375 pt width (16 pt horizontal padding)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "Leash")
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(Theme.textPrimary)
                    LinkStatusSubtitle(
                        bridge: bridge,
                        path: path,
                        latencyMs: latencyMs,
                        readyCount: 3,
                        totalCount: 3
                    )
                    .font(.footnote)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 12)
        }
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, dark ? .dark : .light)
        .environment(\.locale, Locale(identifier: "zh-Hans"))

        var rep: NSBitmapImageRep!
        appearance.performAsCurrentDrawingAppearance {
            let hosting = NSHostingView(rootView: header)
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

            let scale: CGFloat = 2
            let w = Int(size.width * scale)
            let h = Int(size.height * scale)
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            )!
            bitmap.size = size
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            rep = bitmap
            window.orderOut(nil)
        }
        return rep
    }
}
