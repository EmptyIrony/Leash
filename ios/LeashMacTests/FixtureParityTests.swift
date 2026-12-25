import Foundation
import XCTest
@testable import Leash

/// Golden parity for the chat reducer. Every recorded ACP stream in the repo-root `fixtures/chat` is replayed through
/// `ChatStore` by the cases of its `<name>.expected.json`, and a platform-neutral projection of `displayItems()` must
/// equal the case's `expect`. Android's FixtureParityTest replays the same cases through its ChatStore against the
/// same files (and is where the expectations are regenerated), so the two clients cannot drift apart silently.
/// See fixtures/README.md.
@MainActor
final class FixtureParityTests: XCTestCase {
    private static let expectedSuffix = ".expected.json"

    func testEveryRecordedStreamProjectsToItsExpectation() throws {
        let dir = TestFixtures.directory
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        let streams = files.filter { $0.hasSuffix(".json") && !$0.hasSuffix(Self.expectedSuffix) }.sorted()
        XCTAssertFalse(streams.isEmpty, "no recorded streams in \(dir.path)")
        for stream in streams {
            let name = String(stream.dropLast(".json".count))
            let specURL = dir.appendingPathComponent(name + Self.expectedSuffix)
            guard FileManager.default.fileExists(atPath: specURL.path) else {
                XCTFail("\(name): no \(name)\(Self.expectedSuffix)")
                continue
            }
            let fixture = try TestFixtures.loadJSON(name)
            let spec = try JSON.decode(Data(contentsOf: specURL))
            let cases = spec["cases"]?.array ?? []
            XCTAssertFalse(cases.isEmpty, "\(name)\(Self.expectedSuffix) has no cases")
            for c in cases {
                let label = "\(name) / \(c["name"]?.string ?? "?")"
                let store = try replay(fixture, steps: c["steps"]?.array ?? [], label: label)
                let actual = JSON.array(store.displayItems().map(project))
                let expected = c["expect"] ?? .null
                XCTAssertEqual(actual, expected, "\(label): Swift ChatStore diverges from the shared expectation\nexpected:\n\(expected.pretty)\nactual:\n\(actual.pretty)")
            }
        }
    }

    /// The bridge counts a tool's diff lines (bridge-rs hub/toolnotes.rs line_stats) and the clients only show its counts,
    /// but they still draw the hunks with `LineDiff`: on every tool event of the streams that carries its content, the
    /// bridge's counts must be what `LineDiff` counts.
    func testBridgeLineCountsAreTheClientLineDiffs() throws {
        let dir = TestFixtures.directory
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        var checked = 0
        func walk(_ v: JSON, _ at: String) {
            if let a = v.array {
                for (i, x) in a.enumerated() { walk(x, "\(at)[\(i)]") }
                return
            }
            guard let o = v.object else { return }
            if let note = v["_meta"]?["leash"]?["tool"], let content = v["content"]?.array {
                var adds = 0, dels = 0
                for b in content where b["type"]?.string == "diff" {
                    let s = LineDiff.cached(old: b["oldText"]?.string, new: b["newText"]?.string ?? "").stats
                    adds += s.add
                    dels += s.del
                }
                checked += 1
                XCTAssertEqual(note["adds"]?.int, adds, "\(at): bridge adds")
                XCTAssertEqual(note["dels"]?.int, dels, "\(at): bridge dels")
            }
            for (k, x) in o { walk(x, "\(at).\(k)") }
        }
        for name in files.filter({ $0.hasSuffix(".json") && !$0.hasSuffix(Self.expectedSuffix) }).sorted() {
            walk(try JSON.decode(Data(contentsOf: dir.appendingPathComponent(name))), name)
        }
        XCTAssertGreaterThan(checked, 0, "no annotated tool content in \(dir.path)")
    }

    // MARK: - Replay (mirrors AppModel: attach, then live frames one by one)

    private func replay(_ fixture: JSON, steps: [JSON], label: String) throws -> ChatStore {
        let session = fixture["session"]
        let store = ChatStore(sessionId: session?["sessionId"]?.string ?? "fixture")
        if let agent = session?["_leash"]?["agent"]?.string { store.agent = agent }
        store.cwd = session?["cwd"]?.string
        for step in steps {
            var from: JSON = .null
            if let key = step["from"]?.string {
                from = try XCTUnwrap(fixture[key], "\(label): fixture has no \"\(key)\"")
            }
            switch step["op"]?.string {
            case "attach":
                // a bridge/attach result: a reset replaces the transcript, a catch-up adds the missed events (not live)
                let events = from["events"]?.array ?? []
                let isReset = from["reset"]?.bool == true
                if isReset {
                    store.reset(events: events)
                } else {
                    for e in events { store.ingest(seq: e["seq"]?.int ?? 0, update: e["update"] ?? .null) }
                }
                if let seq = from["lastSeq"]?.int { store.lastSeq = isReset ? seq : max(store.lastSeq, seq) }
                store.running = from["running"]?.bool ?? false
            case "frames":
                // live socket frames: `update` ingests live, `turn` flips running; requests and the rest don't touch the transcript
                let frames = from.array ?? []
                for f in frames.prefix(step["count"]?.int ?? frames.count) {
                    switch f["op"]?.string {
                    case "turn": store.running = f["running"]?.bool == true
                    case "update": store.ingest(seq: f["seq"]?.int ?? 0, update: f["update"] ?? .null, live: true)
                    default: break
                    }
                }
            case "reset":
                store.reset(events: from.array ?? [])
            case "ingest":
                for e in from.array ?? [] { store.ingest(seq: e["seq"]?.int ?? 0, update: e["update"] ?? .null) }
            case "running":
                store.running = step["value"]?.bool == true
            default:
                XCTFail("\(label): unknown step op \(step["op"]?.string ?? "nil")")
            }
        }
        return store
    }

    // MARK: - Projection (keep in step with android FixtureParityTest.kt)

    private func project(_ item: DisplayItem) -> JSON {
        switch item {
        case .user(let m):
            return obj([
                ("kind", str("user")), ("text", str(m.text)), ("images", int(m.images.count)),
                ("files", arr(m.files.map { JSON.string($0.path) })),
            ])
        case .answer(let m):
            return obj([("kind", str("answer")), ("text", str(m.text))])
        case .thought(let m):
            return obj([("kind", str("thought")), ("text", str(m.text))])
        case .activity(let g):
            return obj([
                ("kind", str("activity")), ("live", bool(g.live)), ("answerFollows", bool(g.answerFollows)),
                ("failed", int(g.failedCount)), ("hasStats", bool(g.stats != nil)), ("turnModel", str(g.turnModel)),
                ("planEntries", arr(g.planEntries.map { obj([("title", str($0.content)), ("status", str($0.status))]) })),
                ("checklist", checklist(g.visibleChecklist)), ("steps", arr(g.steps.map(entry))),
                ("working", g.working ? bool(true) : nil),
                ("carried", g.carried.map {
                    obj([("step", entry($0.step)), ("messageNext", bool($0.messageNext)), ("listed", bool(g.carriedGroup != nil))])
                }),
            ])
        case .segment(let s):
            return obj([("kind", str("segment")), ("live", bool(s.liveLine != nil)), ("steps", arr(s.steps.map(entry)))])
        case .checklist(let c):
            return obj([("kind", str("checklist")), ("isLatest", bool(c.isLatest)), ("steps", checklist(c.steps))])
        case .stats(let s):
            return stats(s)
        case .notice(let n):
            return obj([("kind", str("notice")), ("severity", str(n.severity))])
        case .planDoc(let p):
            return obj([("kind", str("planDoc")), ("markdown", str(p.markdown)), ("path", str(p.path))])
        case .changes(let c):
            return obj([
                ("kind", str("changes")), ("canCommit", bool(c.canCommit)), ("adds", int(c.adds)), ("dels", int(c.dels)),
                ("files", arr(c.files.map { f in
                    obj([
                        ("path", str(f.path)), ("adds", int(f.adds)), ("dels", int(f.dels)),
                        ("created", bool(f.created)), ("deleted", bool(f.deleted)),
                    ])
                })),
            ])
        }
    }

    private func entry(_ e: ChatEntry) -> JSON {
        switch e {
        case .message(let m):
            let role: String
            switch m.role {
            case .user: role = "user"
            case .agent: role = "agent"
            case .thought: role = "thought"
            }
            return obj([("type", str("message")), ("role", str(role)), ("text", str(m.text))])
        case .tool(let t):
            return obj([
                ("type", str("tool")), ("id", str(t.toolCallId)), ("name", str(t.name)), ("kind", str(t.kind)),
                ("status", str(t.status)), ("adds", int(t.diffAdds)), ("dels", int(t.diffDels)),
            ])
        case .subagent(let s):
            return obj([
                ("type", str("subagent")), ("sessionId", str(s.sessionId)), ("title", str(s.title)), ("agentType", str(s.agentType)),
                ("state", str(s.state)), ("stopReason", str(s.stopReason)), ("model", str(s.model)),
                ("entries", arr(s.entries.map(entry))),
            ])
        case .plan(let p):
            return obj([
                ("type", str("plan")),
                ("entries", arr(p.entries.map { obj([("title", str($0.content)), ("status", str($0.status))]) })),
                ("markdown", str(p.markdown)), ("path", str(p.path)),
            ])
        case .notice(let n):
            return obj([("type", str("notice")), ("severity", str(n.severity))])
        case .stats:
            return obj([("type", str("stats"))])
        }
    }

    private func checklist(_ steps: [ChecklistStep]) -> JSON? {
        arr(steps.map { obj([("title", str($0.title)), ("status", str($0.status))]) })
    }

    private func stats(_ s: TurnStats) -> JSON {
        obj([
            ("kind", str("stats")), ("inputTokens", int(s.inputTokens)), ("outputTokens", int(s.outputTokens)),
            ("thoughtTokens", int(s.thoughtTokens)), ("cachedTokens", int(s.cachedTokens)),
            ("cachedWriteTokens", int(s.cachedWriteTokens)), ("durationMs", int(s.durationMs)),
            ("generationMs", int(s.generationMs)), ("ttftMs", int(s.ttftMs)), ("tokensPerSecond", num(s.tokensPerSecond)),
            ("costUsd", num(s.costUsd)), ("model", str(s.model)), ("effort", str(s.effort)), ("stopReason", str(s.stopReason)),
        ])
    }

    // Absent values are left out (never JSON null), as on Android.
    private func obj(_ pairs: [(String, JSON?)]) -> JSON {
        var o: [String: JSON] = [:]
        for (k, v) in pairs {
            if let v { o[k] = v }
        }
        return JSON.object(o)
    }

    private func str(_ s: String?) -> JSON? { s.map { JSON.string($0) } }
    private func int(_ i: Int?) -> JSON? { i.map { JSON.number(Double($0)) } }
    private func num(_ d: Double?) -> JSON? { d.map { JSON.number($0) } }
    private func bool(_ b: Bool) -> JSON? { JSON.bool(b) }
    private func arr(_ items: [JSON]) -> JSON? { JSON.array(items) }
}
