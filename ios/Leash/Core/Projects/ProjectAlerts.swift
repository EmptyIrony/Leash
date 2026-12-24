import Foundation
import UserNotifications

/// What a project tells the user about while Leash is not in front. A project's tasks end turns all day, so those say
/// nothing (AppModel.turnEndedOffScreen asks here); what does is a task that cannot go on without the user, a round of
/// tasks that is through, and a new report. A tap opens the project, at the task.
///
/// A permission or a question already alerts as a request (LocalNotifier, with Allow and Deny), and a stop is the user's
/// own doing, so neither alerts twice. The board comes whole on every change and reconnect: each item alerts once, when
/// it first appears, and its notification goes when it clears. What is there at launch is not news.
@MainActor
final class ProjectAlerts {
    static let shared = ProjectAlerts()

    private struct Item {
        let title: String
        let subtitle: String
        let body: String
        let project: String
        var task: String?
    }

    /// What was there on the last board; nil until the first one.
    private var known: Set<String>?

    /// The bridge speaks for this conversation's project: its turns ending is not news of its own.
    func coversTurnEnd(of sid: String) -> Bool {
        guard let board = AppModel.shared.projectsBoard else { return false }
        return board.projects.contains { p in p.tasks.contains { $0.sessionId == sid || $0.earlier.contains { $0.sessionId == sid } } }
    }

    /// The board changed (AppModel calls this when one arrives: ready, {op: "projects"}, projects/list).
    func update() {
        let app = AppModel.shared
        guard let board = app.projectsBoard else { return }
        let items = Self.items(board)
        let now = Set(items.keys)
        defer { known = now }
        guard let known else { return }

        let gone = known.subtracting(now)
        if !gone.isEmpty {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: gone.map { "project." + $0 })
        }
        // in front, the screen shows it; one device alerts, never two (AppModel.alertsHere)
        guard !app.sceneActive, app.alertsHere, LocalNotifier.shared.canAlert else { return }
        for key in now.subtracting(known) {
            if let item = items[key] { post(id: "project." + key, item) }
        }
    }

    private static func items(_ board: ProjectsBoard) -> [String: Item] {
        var out: [String: Item] = [:]
        for p in board.projects {
            for t in p.tasks {
                guard t.status == .waitingOnYou, let w = t.wait, w.requestKey == nil, w.reason != .stopped else { continue }
                out["waiting.\(p.id).\(t.id).\(Int(w.at))"] = Item(title: w.reason.title, subtitle: p.name + " · " + t.title, body: w.detail ?? "",
                                                                 project: p.id, task: t.id)
            }
            // the round is through: nothing works any more, and something is there to check
            if p.counts.working == 0, p.counts.waiting == 0, p.counts.review > 0, !p.coordinator.running,
               let last = p.tasks(.readyForReview).first {
                out["through.\(p.id).\(Int(last.statusAt))"] = Item(title: String(localized: "\(p.counts.review) tasks ready for review"), subtitle: p.name,
                                                                  body: p.tasks(.readyForReview).prefix(3).map(\.title).joined(separator: "\n"), project: p.id)
            }
            if let r = p.reports.first {
                out["report.\(r.id)"] = Item(title: r.title, subtitle: p.name, body: r.headline, project: p.id)
            }
        }
        return out
    }

    /// leash://project?id=…&task=…
    static func link(project: String, task: String?) -> String {
        var u = URLComponents()
        u.scheme = "leash"; u.host = "project"
        u.queryItems = [URLQueryItem(name: "id", value: project)] + (task.map { [URLQueryItem(name: "task", value: $0)] } ?? [])
        return u.url?.absoluteString ?? "leash://open"
    }

    private func post(id: String, _ item: Item) {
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
