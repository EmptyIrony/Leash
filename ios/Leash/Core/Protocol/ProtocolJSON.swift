import Foundation

/// A bridge-owned message that did not match its generated type (BridgeProtocol.swift, from bridge-rs/src/protocol): shown
/// as an error, never read with defaults. The bridge and the apps ship together, so this means one of them is stale.
struct ProtocolError: LocalizedError, CustomDebugStringConvertible {
    let what: String
    let underlying: Error

    var errorDescription: String? {
        String(localized: "The bridge sent something this version of Leash cannot read. Update the bridge and the app together.")
    }

    var debugDescription: String { "malformed \(what) from the bridge: \(underlying)" }
}

extension JSON {
    /// This value as a generated protocol type. Strict: a missing required field or a wrong type throws `ProtocolError`;
    /// keys the type does not know are skipped.
    func decoded<T: Decodable>(as type: T.Type, what: String) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: encoded())
        } catch {
            throw ProtocolError(what: what, underlying: error)
        }
    }

    /// A protocol value (params) as JSON to send; absent optionals are left out, as the bridge does.
    init<T: Encodable>(encoding value: T) throws {
        self = try JSON.decode(JSONEncoder().encode(value))
    }
}

extension Optional where Wrapped == JSON {
    /// As `JSON.decoded(as:what:)`, with an absent value or JSON null read as "none".
    func decodedIfPresent<T: Decodable>(as type: T.Type, what: String) throws -> T? {
        guard let j = self, !j.isNull else { return nil }
        return try j.decoded(as: type, what: what)
    }
}
