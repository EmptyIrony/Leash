import Foundation
import UserNotifications

/// What a project tells the user about while Leash is not in front.
///
/// One event, one signal, from the coordinator:
/// - Sub-task turns end quietly here (`AppModel.turnEndedOffScreen` asks `coversTurnEnd`), because the bridge wakes the
///   coordinator and its turn end notifies once.
/// - Task `waitingOnYou` decisions and published reports are made by the coordinator during its own turn, so only that
///   turn's end signals.
/// - Fallback: when the coordinator cannot answer (wakes off, wake limit reached with news held, its agent down, or its
///   conversation gone), waiting (failed / agentDown) and round-through notifications fire once each.
/// - Permission / question requests always alert directly via `LocalNotifier.request`.
@MainActor
final class ProjectAlerts {
    static let shared = ProjectAlerts()

    private var state = ProjectAlertPolicy.AlertState()

    /// Whether `sid`'s ordinary turn-end alert should be suppressed (a project task the user did not write into).
    func coversTurnEnd(of sid: String, userPrompted: Bool = false) -> Bool {
        ProjectAlertPolicy.coversTurnEnd(of: sid, board: AppModel.shared.projectsBoard, userPrompted: userPrompted)
    }

    /// The board changed (`AppModel` calls this when one arrives: `ready`, `{op: "projects"}`, `projects/list`).
    func update() {
        let app = AppModel.shared
        guard let board = app.projectsBoard else { return }
        let diff = ProjectAlertPolicy.diff(board: board, isAgentReady: { app.isReady($0) }, state: &state)
        if !diff.removed.isEmpty {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: diff.removed.map { "project." + $0 })
        }
        // in front, the screen shows it; one device alerts, never two (AppModel.alertsHere)
        guard !app.sceneActive, app.alertsHere, LocalNotifier.shared.canAlert else { return }
        for entry in diff.toPost {
            post(id: "project." + entry.key, entry.item)
            if let sid = entry.item.aboutSessionId, let agent = entry.item.aboutAgent {
                app.noticedTurnEnd(of: sid, agent: agent)
            }
        }
    }

    /// leash://project?id=…&task=…
    static func link(project: String, task: String?) -> String {
        var u = URLComponents()
        u.scheme = "leash"; u.host = "project"
        u.queryItems = [URLQueryItem(name: "id", value: project)] + (task.map { [URLQueryItem(name: "task", value: $0)] } ?? [])
        return u.url?.absoluteString ?? "leash://open"
    }

    private func post(id: String, _ item: ProjectAlertPolicy.AlertItem) {
        let c = UNMutableNotificationContent()
        c.title = item.title
        c.subtitle = item.subtitle
        c.body = item.body
        c.threadIdentifier = "project." + item.project
        c.userInfo = ["url": Self.link(project: item.project, task: item.task)]
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }
}
