#if os(iOS)
import Foundation
import SwiftUI

/// Phone Use: an agent operating this iPhone through Swipt (https://swipt.io), which runs on it too.
///
/// The bridge serves the agent an MCP server named "phone" and speaks MCP with Swipt (bridge/src/phone.mjs). What
/// it cannot do is reach Swipt, which listens on this phone. So Leash posts the bodies the bridge hands over to
/// Swipt's MCP endpoint and returns the answers; the token is added here and never leaves the phone.
enum PhoneUse {
    /// Swipt's MCP endpoint as seen from this phone, e.g. http://127.0.0.1:12345/mcp (Swipt: Developer › API).
    /// Empty: Phone Use is off.
    static var url: String {
        get { UserDefaults.standard.string(forKey: "swiptURL") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "swiptURL") }
    }

    static var token: String {
        get { Keychain.get("swiptToken") ?? "" }
        set { Keychain.set("swiptToken", newValue) }
    }

    static var endpoint: URL? {
        guard let u = URL(string: url), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https", u.host != nil else { return nil }
        return u
    }

    static var isSetUp: Bool { endpoint != nil }

    /// MCP's own request headers. Nothing else the bridge names is sent, and Authorization is ours alone.
    private static let forwarded: Set<String> = ["content-type", "accept", "mcp-session-id", "mcp-protocol-version"]
    private static let returned = ["Content-Type", "Mcp-Session-Id"]

    /// A script may run for minutes without a byte coming back.
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.waitsForConnectivity = false
        c.timeoutIntervalForRequest = 20 * 60
        c.timeoutIntervalForResource = 20 * 60
        c.httpCookieStorage = nil
        return URLSession(configuration: c)
    }()

    /// One POST to Swipt: the fields of a phone_response frame, {status, headers, body} or {error}.
    static func post(body: String, headers: [String: String], timeout: TimeInterval) async -> [String: JSON] {
        guard let url = endpoint else { return ["error": "Phone Use is not set up in Leash Settings"] }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = Data(body.utf8)
        req.timeoutInterval = min(max(timeout, 10), 20 * 60)
        for (name, value) in headers where forwarded.contains(name.lowercased()) { req.setValue(value, forHTTPHeaderField: name) }
        let bearer = token
        if !bearer.isEmpty { req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else { return ["error": "Swipt gave no HTTP response"] }
            var kept: [String: JSON] = [:]
            for name in returned { if let v = http.value(forHTTPHeaderField: name) { kept[name] = .string(v) } }
            return ["status": JSON(http.statusCode), "headers": .object(kept), "body": .string(String(decoding: data, as: UTF8.self))]
        } catch {
            return ["error": .string(error.localizedDescription)]
        }
    }

    /// Settings: does Swipt answer at this URL with this token (an MCP initialize)? nil when it does, else why not.
    static func check() async -> String? {
        let hello = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"leash","version":"1"}}}"#
        let r = await post(body: hello, headers: ["Content-Type": "application/json", "Accept": "application/json, text/event-stream"], timeout: 10)
        if let e = r["error"]?.string { return e }
        switch r["status"]?.int {
        case 200: return nil
        case 401: return String(localized: "Swipt refused the token")
        // Swipt answers only to a Host it knows: its own names, 127.0.0.1 and localhost
        case 403: return String(localized: "Swipt refused this address. Use 127.0.0.1 as the host.")
        case let status?: return String(localized: "Swipt answered HTTP \(status)")
        default: return String(localized: "No answer from Swipt")
        }
    }
}

extension AppModel {
    /// Tell the bridge whether this Leash reaches Swipt: on connecting, and when the setting changes.
    func announcePhoneUse() {
        try? link.send(["op": "phone", "available": .bool(PhoneUse.isSetUp)])
    }

    /// The bridge handed over an MCP request for Swipt: an agent's tool call, or the handshake before one. The agent
    /// is likely working in another app right now, with Leash behind it.
    func relayToSwipt(_ m: JSON) {
        guard let id = m["id"]?.string else { return }
        let body = m["body"]?.string ?? ""
        var headers: [String: String] = [:]
        for (name, value) in m["headers"]?.object ?? [:] { if let s = value.string { headers[name] = s } }
        let timeout = (m["timeoutMs"]?.double ?? 30_000) / 1000
        Task {
            await backgroundWork {
                var frame = await PhoneUse.post(body: body, headers: headers, timeout: timeout)
                frame["op"] = .string("phone_response")
                frame["id"] = .string(id)
                try? link.send(.object(frame))
            }
        }
    }
}

/// Settings › Phone Use: where Swipt is on this phone, and its token.
struct PhoneUseSettingsSection: View {
    @Environment(AppModel.self) private var model
    @State private var url = PhoneUse.url
    @State private var token = PhoneUse.token
    @State private var checking = false
    @State private var answered = false
    @State private var problem: String?

    var body: some View {
        Section {
            LabeledContent("Swipt MCP URL") {
                TextField("Swipt MCP URL", text: $url, prompt: Text(verbatim: "http://127.0.0.1:12345/mcp"))
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    .multilineTextAlignment(.trailing)
            }
            LabeledContent("Token") {
                SecureField("Token", text: $token)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .multilineTextAlignment(.trailing)
            }
            Button { save() } label: {
                HStack {
                    Text("Save & check")
                    Spacer()
                    if checking { ProgressView() }
                    else if answered { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success) }
                }
            }
            .disabled(checking)
            if let problem { Text(verbatim: problem).font(.caption).foregroundStyle(Theme.danger) }
        } header: { Text("Phone Use") } footer: {
            Text("Lets an agent see and operate this iPhone through Swipt, in conversations you start with Phone Use on. In Swipt, turn on Developer › API › Local Network, then enter its MCP URL here with 127.0.0.1 as the host, and its token. Swipt and its loopback VPN must be running. An agent that operates the phone could also tap Allow in Leash, so treat such a conversation as one that approves its own actions.")
        }
    }

    /// An empty URL turns Phone Use off.
    private func save() {
        PhoneUse.url = url.trimmingCharacters(in: .whitespacesAndNewlines)
        PhoneUse.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        answered = false
        problem = nil
        model.announcePhoneUse()
        guard !PhoneUse.url.isEmpty else { return }
        guard PhoneUse.isSetUp else { problem = String(localized: "Enter an http:// URL"); Haptics.error(); return }
        checking = true
        Task {
            problem = await PhoneUse.check()
            answered = problem == nil
            checking = false
            if answered { Haptics.success() } else { Haptics.error() }
        }
    }
}
#endif
