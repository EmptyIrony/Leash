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

extension JSON {
    /// This message without `keys`: the loose ACP content a protocol type leaves out (an event list, a request's `params`;
    /// bridge-rs protocol/conversation.rs). Decode the typed rest from it, so that content is never re-encoded. A shallow
    /// copy of the top level.
    func without(_ keys: Set<String>) -> JSON {
        guard case .object(var o) = self else { return self }
        for k in keys { o.removeValue(forKey: k) }
        return .object(o)
    }

    /// A copy with `key` set: loose content beside an encoded params struct (a prompt's blocks).
    func with(_ key: String, _ value: JSON) -> JSON {
        guard case .object(var o) = self else { return self }
        o[key] = value
        return .object(o)
    }
}

/// A field of a protocol message that is missing or of the wrong type, found by a hand-written fast path.
struct ProtocolFieldError: Error, CustomStringConvertible {
    let field: String
    var description: String { "\(field) missing or of the wrong type" }
}

extension UpdatePush {
    /// The `update` push's envelope read straight off the frame. It is the streaming hot path (a push per token), so it
    /// skips Codable and leaves the `update` content where it is; it is as strict as the generated decoder, which
    /// ProtocolFixturesTests holds it to on the shared sample.
    init(frame m: JSON) throws {
        func field<T>(_ name: String, _ read: (JSON) -> T?) throws -> T {
            guard let v = m[name].flatMap(read) else { throw ProtocolError(what: "update push", underlying: ProtocolFieldError(field: name)) }
            return v
        }
        let seq: Double = try field("seq") { $0.double }
        guard seq >= 0, seq.rounded() == seq, seq < 9.0e15 else {
            throw ProtocolError(what: "update push", underlying: ProtocolFieldError(field: "seq"))
        }
        self.init(agentId: try field("agentId") { $0.string }, sessionId: try field("sessionId") { $0.string },
                  epoch: try field("epoch") { $0.string }, seq: Int(seq))
    }
}
