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

/// A protocol object's fields read straight off a parsed message, for the hand-written fast paths below: as strict as
/// the generated decoder (a missing required field or a wrong type throws `ProtocolError`; unknown keys are skipped).
struct ProtocolFields {
    let fields: [String: JSON]
    let what: String

    init(_ j: JSON?, what: String) throws {
        guard case .object(let o)? = j else { throw ProtocolError(what: what, underlying: ProtocolFieldError(field: "(object)")) }
        fields = o
        self.what = what
    }

    func failure(_ field: String) -> ProtocolError { ProtocolError(what: what, underlying: ProtocolFieldError(field: field)) }

    /// A key's value: nil when absent or JSON null, else read by `read` or `ProtocolError`.
    func ifPresent<T>(_ key: String, _ read: (JSON) -> T?) throws -> T? {
        guard let v = fields[key], !v.isNull else { return nil }
        guard let t = read(v) else { throw failure(key) }
        return t
    }

    func need<T>(_ key: String, _ read: (JSON) -> T?) throws -> T {
        guard let t = try ifPresent(key, read) else { throw failure(key) }
        return t
    }

    /// A whole number (JSON has only doubles here); `atLeastZero` for counts.
    static func integer(_ j: JSON, atLeastZero: Bool = false) -> Int? {
        guard let d = j.double, d.rounded() == d, abs(d) < 9.0e15, !atLeastZero || d >= 0 else { return nil }
        return Int(d)
    }
}

extension LeashMeta {
    /// An ACP update's `_meta.leash` (bridge-rs protocol/meta.rs); nil when it has none. Every update comes through here
    /// (the streaming hot path), so an update without `_meta` costs one dictionary lookup, and one with `_meta.leash` has its
    /// few keys read off the parsed tree instead of going through Codable (which would write the value out and parse it
    /// again). As strict as the generated decoder, which ProtocolFixturesTests holds it to: a malformed one throws.
    static func of(_ update: JSON) throws -> LeashMeta? {
        guard case .object(let meta)? = update["_meta"], let l = meta["leash"], !l.isNull else { return nil }
        let o = try ProtocolFields(l, what: "_meta.leash")
        let tool: ToolNote? = try o.ifPresent("tool") { $0.object != nil ? $0 : nil }.map { t in
            let n = try ProtocolFields(t, what: "_meta.leash.tool")
            return ToolNote(editedPath: try n.ifPresent("editedPath") { $0.string },
                            adds: try n.need("adds") { ProtocolFields.integer($0, atLeastZero: true) },
                            dels: try n.need("dels") { ProtocolFields.integer($0, atLeastZero: true) },
                            created: try n.need("created") { $0.bool }, commit: try n.need("commit") { $0.bool })
        }
        return LeashMeta(synthetic: try o.ifPresent("synthetic") { $0.bool }, shell: try o.ifPresent("shell") { $0.bool },
                         historyTruncated: try o.ifPresent("historyTruncated") { $0.bool },
                         subagent: try o.ifPresent("subagent") { $0.string }, clientId: try o.ifPresent("clientId") { $0.string },
                         promptId: try o.ifPresent("promptId") { $0.string },
                         tool: tool,
                         // at most one per prompt a project sent, so the generated decoder reads it
                         project: try o.ifPresent("project") { $0 }.map { try $0.decoded(as: ProjectNote.self, what: "_meta.leash.project") })
    }

    /// `of` for a request's `toolCall` shown on its own: one that does not read has no notes.
    static func orNil(_ update: JSON) -> LeashMeta? { (try? of(update)) ?? nil }
}

private let base64DecodeTable: [UInt8] = {
    var table = [UInt8](repeating: 0xFF, count: 256)
    for (i, byte) in "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8.enumerated() {
        table[Int(byte)] = UInt8(i)
    }
    return table
}()

/// A large base64 payload (a file from bridge/readFile, a chunk of one) as bytes. Strict: standard alphabet, padded,
/// canonical trailing bits, nothing else; independent of Foundation's SDK behaviour. A bad payload throws
/// `ProtocolError` naming `what`.
func decodeBase64(_ s: String, what: String) throws -> Data {
    func decode(_ buf: UnsafeBufferPointer<UInt8>) -> Data? {
        let n = buf.count
        if n == 0 { return Data() }
        guard n & 3 == 0, let src = buf.baseAddress else { return nil }
        var pad = 0
        if src[n - 1] == 0x3D {
            pad = 1
            if src[n - 2] == 0x3D { pad = 2 }
        }
        let outLen = (n >> 2) * 3 - pad
        var out = Data(count: outLen)
        let ok: Bool = out.withUnsafeMutableBytes { outRaw in
            guard let dst = outRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return true }
            return base64DecodeTable.withUnsafeBufferPointer { tblBuf in
                let tbl = tblBuf.baseAddress!
                let fullEnd = pad > 0 ? n - 4 : n
                var i = 0
                var o = 0
                while i < fullEnd {
                    let a = tbl[Int(src[i])]
                    let b = tbl[Int(src[i + 1])]
                    let c = tbl[Int(src[i + 2])]
                    let d = tbl[Int(src[i + 3])]
                    if ((a | b | c | d) & 0x80) != 0 { return false }
                    dst[o] = (a << 2) | (b >> 4)
                    dst[o + 1] = (b << 4) | (c >> 2)
                    dst[o + 2] = (c << 6) | d
                    i += 4
                    o += 3
                }
                if pad == 1 {
                    let a = tbl[Int(src[i])]
                    let b = tbl[Int(src[i + 1])]
                    let c = tbl[Int(src[i + 2])]
                    if ((a | b | c) & 0x80) != 0 || (c & 0x03) != 0 { return false }
                    dst[o] = (a << 2) | (b >> 4)
                    dst[o + 1] = (b << 4) | (c >> 2)
                } else if pad == 2 {
                    let a = tbl[Int(src[i])]
                    let b = tbl[Int(src[i + 1])]
                    if ((a | b) & 0x80) != 0 || (b & 0x0F) != 0 { return false }
                    dst[o] = (a << 2) | (b >> 4)
                }
                return true
            }
        }
        return ok ? out : nil
    }

    let decoded: Data?
    if let res = s.utf8.withContiguousStorageIfAvailable(decode) {
        decoded = res
    } else {
        var copy = s
        decoded = copy.withUTF8(decode)
    }
    guard let d = decoded else { throw ProtocolError(what: what, underlying: ProtocolFieldError(field: "data")) }
    return d
}

// The bridge/readFile results are read off the parsed frame by hand: `decoded(as:)` writes its value out and parses it
// again, which for a file of up to 32 MB in base64 means two more copies of the payload. ProtocolFixturesTests holds
// these to the generated decoder on the shared samples.

extension FileData {
    init(result j: JSON) throws {
        let f = try ProtocolFields(j, what: "bridge/readFile result")
        self.init(path: try f.need("path") { $0.string }, size: try f.need("size") { ProtocolFields.integer($0) },
                  mimeType: try f.need("mimeType") { $0.string }, binary: try f.need("binary") { $0.bool },
                  data: try f.need("data") { $0.string })
    }
}

extension FileChunk {
    init(result j: JSON) throws {
        let f = try ProtocolFields(j, what: "bridge/readFileChunk result")
        self.init(path: try f.need("path") { $0.string }, size: try f.need("size") { ProtocolFields.integer($0) },
                  offset: try f.need("offset") { ProtocolFields.integer($0) }, bytes: try f.need("bytes") { ProtocolFields.integer($0) },
                  eof: try f.need("eof") { $0.bool }, mimeType: try f.need("mimeType") { $0.string },
                  binary: try f.need("binary") { $0.bool }, data: try f.need("data") { $0.string })
    }
}

extension CallProblem {
    /// A problem of `kind` with only the agent set (the sample team board's own errors).
    init(_ kind: CallFailure, agent: String? = nil) {
        self.init(kind: kind, agent: agent, agentProblem: nil, holder: nil, feature: nil, rewind: nil, size: nil, limit: nil, path: nil, io: nil,
                  command: nil)
    }
}
