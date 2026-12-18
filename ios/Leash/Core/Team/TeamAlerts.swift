import Foundation
import UserNotifications

/// Team events that wait for you post a notification while Leash is not in front, as a permission request does
/// (LocalNotifier): a hand-over held for your approval, and a thread whose holder stopped with nobody next. A click
/// opens the thread.
///
/// The bridge sends the whole board on every change and again on every reconnect, so each one alerts once, when it
/// first appears, and its notification is withdrawn when it clears. What already waits at launch is on the board,
/// not news. Bark has no Team events, so there is nothing to tell the bridge (`bridge/noticed`).
@MainActor
final class TeamAlerts {
    static let shared = TeamAlerts()

    /// What waited for you on the last board; nil until the first one.
    private var known: Set<String>?

    /// The board changed (AppModel calls this when a board arrives: ready, {op: "team"}, team/board).
    func update() {
        let app = AppModel.shared
        guard app.teamSupported, let snapshot = app.teamBoard else { return }
        let board = TeamModel.live(snapshot, app: app)
        var waiting: [String: TeamThread] = [:]
        for t in board.approvals { if let a = t.approval { waiting["approval.\(t.id).\(a.from).\(a.to)"] = t } }
        for t in board.stopped { waiting["stopped.\(t.id).\(t.holder ?? "")"] = t }
        let now = Set(waiting.keys)
        defer { self.known = now }
        guard let known else { return }

        let gone = known.subtracting(now)
        if !gone.isEmpty {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: gone.map { "team." + $0 })
        }
        // in front, the board's Needs You shows it; one device alerts, never two (AppModel.alertsHere)
        guard !app.sceneActive, app.alertsHere, LocalNotifier.shared.canAlert else { return }
        for key in now.subtracting(known) {
            guard let t = waiting[key] else { continue }
            post(id: "team." + key, content(t, board))
        }
    }

    private func content(_ t: TeamThread, _ b: TeamBoard) -> UNMutableNotificationContent {
        let c = UNMutableNotificationContent()
        if let a = t.approval {
            let to = b.name(a.to)
            c.title = String(localized: "Hand-over to \(to) waits for you")
            let why: String
            switch a.reason {
            case .limit: why = String(localized: "\(t.auto) automatic hand-overs in a row")
            case .offline: why = String(localized: "\(to) is offline")
            case .folder: why = String(localized: "First hand-over to \(to)’s computer: Approve asks for the folder there once")
            }
            c.body = [why, a.question].filter { !$0.isEmpty }.joined(separator: "\n")
        } else {
            c.title = String(localized: "\(b.name(t.holder)) stopped and waits for you")
            c.body = t.step
        }
        c.subtitle = t.label
        c.threadIdentifier = "team." + t.id
        var u = URLComponents()
        u.scheme = "leash"; u.host = "thread"
        u.queryItems = [URLQueryItem(name: "id", value: t.id)]
        c.userInfo = ["url": u.url?.absoluteString ?? "leash://open"]
        c.sound = .default
        return c
    }

    private func post(id: String, _ c: UNMutableNotificationContent) {
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }
}
