import SwiftUI

// A Team schedule's data (the bridge keeps and runs them, team.mjs): shared by the Mac's schedule views
// (LeashMac/TeamSchedules.swift) and the iPhone's (Views/Team/IOSTeamSchedulesView.swift).

/// A schedule as the board shows it.
struct TeamSchedule: Identifiable, Hashable {
    let id: String
    var agent: String
    var title: String
    var text: String
    var folder: String
    var hour: Int
    var minute: Int
    /// nil: every day; otherwise weekday numbers, 0 = Sunday (the bridge's numbering, not Calendar's).
    var days: [Int]?
    var enabled = true
    /// When it runs next (nil: paused).
    var next: Date?
    var lastRun: Date?
    var lastThread: String?
    /// Why its last run could not start (it tries again a few minutes later).
    var error: String?
    /// Its thread is being started right now.
    var starting = false

    /// "8:30 AM"
    var timeText: String {
        let d = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date()
        return d.formatted(date: .omitted, time: .shortened)
    }

    var repeatRule: TeamRepeat { TeamRepeat(days) }

    /// "Every day 8:30 AM"
    var whenText: String { repeatRule.text + " " + timeText }

    /// When a schedule with these settings made now runs first (the sample's stand-in for the bridge's reckoning).
    static func firstRun(hour: Int, minute: Int, days: [Int]?, after now: Date = Date()) -> Date? {
        let cal = Calendar.current
        for i in 0...7 {
            guard let day = cal.date(byAdding: .day, value: i, to: now),
                  let slot = cal.date(bySettingHour: hour, minute: minute, second: 0, of: day), slot > now else { continue }
            if let days, !days.contains(cal.component(.weekday, from: slot) - 1) { continue }
            return slot
        }
        return nil
    }
}

/// How often a schedule runs.
enum TeamRepeat: Hashable {
    case everyDay, weekdays, weekends
    /// Other weekdays (set on the bridge directly): kept as they are.
    case custom([Int])

    init(_ days: [Int]?) {
        switch days {
        case nil: self = .everyDay
        case [1, 2, 3, 4, 5]?: self = .weekdays
        case [0, 6]?: self = .weekends
        case let d?: self = .custom(d)
        }
    }

    var days: [Int]? {
        switch self {
        case .everyDay: nil
        case .weekdays: [1, 2, 3, 4, 5]
        case .weekends: [0, 6]
        case .custom(let d): d
        }
    }

    var text: String {
        switch self {
        case .everyDay: return String(localized: "Every day")
        case .weekdays: return String(localized: "Weekdays")
        case .weekends: return String(localized: "Weekends")
        case .custom(let d):
            let names = Calendar.current.shortWeekdaySymbols
            return d.compactMap { names.indices.contains($0) ? names[$0] : nil }.formatted(.list(type: .and, width: .narrow))
        }
    }
}

/// What the schedule sheet opens for.
enum TeamScheduleEditor: Identifiable, Hashable {
    /// A new schedule, for that agent if one is named.
    case new(agent: String?)
    case edit(TeamSchedule)

    var id: String {
        switch self {
        case .new(let a): "new " + (a ?? "")
        case .edit(let s): s.id
        }
    }
}
