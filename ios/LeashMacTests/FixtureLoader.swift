import Foundation
import XCTest
@testable import Leash

enum TestFixtures {
    /// Directory containing recorded ACP event stream JSON fixtures (`fixtures/chat`, shared with the Android tests).
    static let directory: URL = {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // LeashMacTests
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("fixtures/chat", isDirectory: true)
    }()

    /// The bridge protocol samples (`fixtures/protocol`, written by bridge-rs from its types, shared with the Android tests).
    static let protocolDirectory: URL = directory.deletingLastPathComponent().appendingPathComponent("protocol", isDirectory: true)

    /// The shared sample of a generated protocol type (`fixtures/protocol/<Type>.json`).
    static func protocolSample<T: Decodable>(_ type: T.Type) throws -> T {
        let data = try Data(contentsOf: protocolDirectory.appendingPathComponent("\(T.self).json"))
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func loadJSON(_ name: String) throws -> JSON {
        let url = directory.appendingPathComponent("\(name).json")
        let data = try Data(contentsOf: url)
        return try JSON.decode(data)
    }
}

/// Bridge messages built from the generated protocol types, as the bridge sends them.
enum BridgeFrames {
    static func agent(_ id: String, label: String? = nil, state: AgentState = .ready, error: AgentProblem? = nil,
                      turbo: Bool = false, canUpdate: Bool = false, update: AgentUpdate? = nil) -> AgentSummary {
        AgentSummary(id: id, label: label ?? id, state: state, error: error, name: nil, imageInput: false, home: "/tmp",
                     steering: false, turbo: turbo, btw: false, phoneUse: false, undo: nil, fork: false, canUpdate: canUpdate,
                     update: update, quota: nil, orchestrator: nil)
    }

    /// The hello (protocol::BridgeInfo, plus the requests still waiting).
    static func ready(agents: [AgentSummary] = [], running: [String] = [], usage: Bool = false) throws -> JSON {
        let host = BridgeHost(version: "1", protocolVersion: 1, hostname: "mac", home: "/tmp", platform: "darwin",
                              multiAgent: true, team: false, usage: usage, boot: "boot-1")
        var frame = try push("ready", BridgeInfo(bridge: host, agents: agents, running: running, team: nil, projects: nil, workspaces: nil, desk: false))
        if case .object(var o) = frame { o["pending"] = .array([]); frame = .object(o) }
        return frame
    }

    /// `{op, ...fields}`, as protocol::push builds it.
    static func push<T: Encodable>(_ op: String, _ value: T) throws -> JSON {
        guard case .object(var o) = try JSON(encoding: value) else { throw CocoaError(.coderInvalidValue) }
        o["op"] = .string(op)
        return .object(o)
    }
}

extension XCTestCase {
    /// Marks a known-bug counterexample test as an expected failure (strict: true, so it fails if the bug
    /// stops reproducing unexpectedly), unless `LEASH_FAIL_ON_KNOWN_BUGS=1` is set to make known bugs fail red.
    func expectKnownBug(_ reason: String, file: StaticString = #filePath, line: UInt = #line) {
        if ProcessInfo.processInfo.environment["LEASH_FAIL_ON_KNOWN_BUGS"] == "1" {
            return
        }
        let opts = XCTExpectedFailure.Options()
        opts.isStrict = true
        XCTExpectFailure(reason, options: opts)
    }

    /// Waits asynchronously on MainActor until `condition()` returns true or timeout elapses.
    @MainActor
    func waitUntil(
        timeout: TimeInterval = 5.0,
        pollIntervalMs: UInt64 = 15,
        _ description: String = "condition",
        _ condition: @escaping @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: pollIntervalMs * 1_000_000)
        }
        return condition()
    }
}
