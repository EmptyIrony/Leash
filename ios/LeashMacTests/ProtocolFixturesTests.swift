import Foundation
import XCTest
@testable import Leash

/// Every sample in the repo-root `fixtures/protocol` (written by bridge-rs from its types) decodes into the generated
/// type in BridgeProtocol.swift and encodes back to the same JSON, so the Rust, Swift and Kotlin copies agree on the
/// wire. See fixtures/README.md.
final class ProtocolFixturesTests: XCTestCase {
    private static let roundTrips: [String: (Data) throws -> Data] = [
        "UsageReport": roundTrip(UsageReport.self),
        "UsageQueryParams": roundTrip(UsageQueryParams.self),
        "UsageBudgetParams": roundTrip(UsageBudgetParams.self),
        "UsageBudgetResult": roundTrip(UsageBudgetResult.self),
        "QuotaInfo": roundTrip(QuotaInfo.self),
        "QuotaPush": roundTrip(QuotaPush.self),
        "QuotaResult": roundTrip(QuotaResult.self),
    ]

    private static func roundTrip<T: Codable>(_ type: T.Type) -> (Data) throws -> Data {
        { data in try JSONEncoder().encode(JSONDecoder().decode(T.self, from: data)) }
    }

    func testEverySampleRoundTripsThroughItsType() throws {
        let dir = TestFixtures.protocolDirectory
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasSuffix(".json") }
            .map { String($0.dropLast(".json".count)) }
        XCTAssertEqual(Set(names), Set(Self.roundTrips.keys), "each sample needs a type here, and each type a sample")
        for (name, roundTrip) in Self.roundTrips {
            let data = try Data(contentsOf: dir.appendingPathComponent("\(name).json"))
            XCTAssertEqual(try JSON.decode(roundTrip(data)), try JSON.decode(data), name)
        }
    }

    func testDecodingIsStrict() throws {
        let missing: JSON = ["key": "claude:claude:5h"]
        XCTAssertThrowsError(try missing.decoded(as: UsageBudgetParams.self, what: "params")) { XCTAssertTrue($0 is ProtocolError) }
        let unknownKind: JSON = ["key": "claude:claude:5h", "mode": "sometimes"]
        XCTAssertThrowsError(try unknownKind.decoded(as: UsageBudgetParams.self, what: "params"))
        let wrongType: JSON = ["key": "claude:claude:5h", "mode": "custom", "usd": "12"]
        XCTAssertThrowsError(try wrongType.decoded(as: UsageBudgetParams.self, what: "params"))

        let extra: JSON = ["key": "k", "mode": "custom", "usd": nil, "later": 1]
        let read = try extra.decoded(as: UsageBudgetParams.self, what: "params")
        XCTAssertEqual(read.mode, .custom)
        XCTAssertNil(read.usd, "null reads as absent; unknown keys are skipped")
    }

    func testAbsentOptionalsAreLeftOut() throws {
        let sent = try JSON(encoding: UsageBudgetParams(key: "k", mode: .auto, usd: nil))
        XCTAssertEqual(sent, ["key": "k", "mode": "auto"])
        XCTAssertNil(try JSON(encoding: QuotaResult(quota: nil, error: "quota disabled"))["quota"])
    }
}
