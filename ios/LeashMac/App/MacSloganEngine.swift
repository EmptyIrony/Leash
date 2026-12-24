import CoreLocation
import EventKit
import Foundation
import IOKit.ps
import Observation

/// Generates witty, playful, context-aware 1-line welcome slogans for Leash Mac.
/// Combines time of day, weekday, real macOS user name, battery/power state, live agent/project activity,
/// and (when granted) Calendar upcoming events & approximate City via CoreLocation.
@Observable
@MainActor
final class MacSloganEngine: NSObject, CLLocationManagerDelegate {
    static let shared = MacSloganEngine()

    private(set) var currentSlogan: String = ""
    private(set) var contextBadge: String?
    private(set) var calendarAuthorized = false
    private(set) var locationAuthorized = false
    private(set) var cityName: String?
    private(set) var nextEvent: (title: String, minutesAway: Int)?

    @ObservationIgnored private let eventStore = EKEventStore()
    @ObservationIgnored private let locationManager = CLLocationManager()
    @ObservationIgnored private var lastSlogan = ""
    @ObservationIgnored private var didRequestInitial = false

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        syncPermissionStates()
    }

    var canRequestPrivacy: Bool {
        !calendarAuthorized || !locationAuthorized
    }

    func syncPermissionStates() {
        let calStatus = EKEventStore.authorizationStatus(for: .event)
        calendarAuthorized = (calStatus == .fullAccess || calStatus == .authorized)
        let locStatus = locationManager.authorizationStatus
        locationAuthorized = (locStatus == .authorized || locStatus == .authorizedAlways)
        if calendarAuthorized { refreshCalendar() }
        if locationAuthorized && cityName == nil { locationManager.requestLocation() }
    }

    /// Requests Calendar + Location access gracefully so slogans can weave in city & upcoming meetings.
    func requestPersonalizationAccess(model: AppModel) {
        Task {
            let calStatus = EKEventStore.authorizationStatus(for: .event)
            if calStatus == .notDetermined {
                _ = try? await eventStore.requestFullAccessToEvents()
            }
            let locStatus = locationManager.authorizationStatus
            if locStatus == .notDetermined {
                locationManager.requestWhenInUseAuthorization()
            }
            syncPermissionStates()
            roll(model: model, forceNew: true)
        }
    }

    /// Refreshes context (and optionally requests privacy once if never asked) and picks a fresh slogan.
    func refresh(model: AppModel) {
        syncPermissionStates()
        if currentSlogan.isEmpty {
            roll(model: model, forceNew: false)
        }
    }

    func roll(model: AppModel, forceNew: Bool = true) {
        let candidates = buildCandidates(model: model)
        guard !candidates.isEmpty else {
            currentSlogan = "今天想让 AI 帮你干哪一票？"
            return
        }
        let filtered = forceNew && candidates.count > 1 ? candidates.filter { $0.text != lastSlogan } : candidates
        let pick = (filtered.isEmpty ? candidates : filtered).randomElement()!
        lastSlogan = pick.text
        currentSlogan = pick.text
        contextBadge = pick.badge
    }

    // MARK: - Candidate Pool Builder

    private struct SloganItem {
        let text: String
        let badge: String?
    }

    private func buildCandidates(model: AppModel) -> [SloganItem] {
        let now = Date()
        let cal = Calendar.current
        let hour = cal.component(.hour, from: now)
        let minute = cal.component(.minute, from: now)
        let weekday = cal.component(.weekday, from: now) // 1 = Sun, 7 = Sat
        let isWeekend = weekday == 1 || weekday == 7
        let isMonday = weekday == 2
        let isFriday = weekday == 6

        let name = Self.firstName
        let onlineCount = max(model.agents.filter(\.isReady).count, model.agentReady ? 1 : 0)
        let workingCount = model.running.count
        let pendingCount = model.pending.count
        let recentProject = model.sessions.first { !$0.isTaskWorktree }.flatMap { s -> String? in
            let info = model.folderTitle(s.cwd, agent: s.agent)
            return info.isGeneral ? nil : info.title
        }
        let battery = Self.batteryInfo()

        var pool: [SloganItem] = []

        // 1. Live Calendar awareness (highest delight!)
        if let ev = nextEvent {
            if ev.minutesAway <= 15 {
                pool.append(SloganItem(text: "还有 \(max(1, ev.minutesAway)) 分钟就是「\(ev.title)」，刚好派个 Agent 替你后台干活", badge: "日程"))
            } else if ev.minutesAway <= 60 {
                pool.append(SloganItem(text: "离「\(ev.title)」还有 \(ev.minutesAway) 分钟，\(name)，够修完一个 Bug 了", badge: "日程"))
            } else {
                pool.append(SloganItem(text: "距离下一场「\(ev.title)」还早，放心大胆开个重构局！", badge: "日程"))
            }
        } else if calendarAuthorized {
            pool.append(SloganItem(text: "今天日历一片清净，一整天都是你的沉浸式写代码时间", badge: "日程"))
        }

        // 2. Live City awareness (CoreLocation)
        if let city = cityName, !city.isEmpty {
            let period = Self.periodName(hour: hour)
            pool.append(SloganItem(text: "\(city)的\(period)刚好，\(name)，今天想折腾点什么酷东西？", badge: city))
            pool.append(SloganItem(text: "坐标\(city)，\(onlineCount) 个 AI 工程师全员就位，随时听候调遣", badge: city))
        }

        // 3. Battery / Power personality
        if let b = battery {
            if !b.charging && b.percent <= 22 {
                pool.append(SloganItem(text: "Mac 只剩 \(b.percent)% 电量，抓紧在关机前把需求丢给云端 Agent 跑！", badge: "电量 \(b.percent)%"))
            } else if b.charging && b.percent >= 95 {
                pool.append(SloganItem(text: "满电插电、算力全开，\(name)，今天打算重构宇宙的哪一块？", badge: "满电"))
            }
        }

        // 4. Live Workspace / Agent Activity
        if pendingCount > 0 {
            pool.append(SloganItem(text: "有 \(pendingCount) 个 Agent 正举手等你拍板，顺便再开个新战场？", badge: "\(pendingCount) 待审批"))
        }
        if workingCount > 0 {
            pool.append(SloganItem(text: "已有 \(workingCount) 个 Agent 正在狂飙代码，随时可以再派一个出去并发", badge: "\(workingCount) 运行中"))
        }
        if let proj = recentProject {
            pool.append(SloganItem(text: "刚还在打磨 \(proj)，继续推进还是换个新坑？", badge: proj))
        }
        if onlineCount >= 3 {
            pool.append(SloganItem(text: "三家大模型同台待命，\(name)，选个最趁手的直接开干", badge: "\(onlineCount) Agent 在线"))
        }

        // 5. Time-of-day witty pool
        switch hour {
        case 0..<5:
            pool.append(SloganItem(text: "凌晨 \(hour) 点还在写代码，Bug 怕是都已经睡着了", badge: "深夜修仙"))
            pool.append(SloganItem(text: "全世界都在睡觉，只剩 \(name) 和永不困倦的 AI 军团", badge: "深夜修仙"))
            pool.append(SloganItem(text: "深夜的灵感最贵，趁它溜走前直接发给 Agent 落地吧", badge: "深夜修仙"))
        case 5..<8:
            pool.append(SloganItem(text: "早啊 \(name)，趁编译器还没完全醒来先写两行？", badge: "早起鸟"))
            pool.append(SloganItem(text: "清晨 \(hour):\(String(format: "%02d", minute))，这波早鸟效率直接拉满", badge: "早起鸟"))
        case 8..<11:
            pool.append(SloganItem(text: "咖啡到位了吗 \(name)？今天先把哪块硬骨头啃下来？", badge: "上午心流"))
            pool.append(SloganItem(text: "上午脑子最清醒，适合给 Agent 派个大活儿", badge: "上午心流"))
            pool.append(SloganItem(text: "早安 \(name)，今天是优雅写代码，还是优雅看 AI 写代码？", badge: "上午心流"))
        case 11..<14:
            pool.append(SloganItem(text: "午饭想好吃啥了吗？把重构任务丢给 Agent，你安心干饭去", badge: "午间"))
            pool.append(SloganItem(text: "趁午休派 AI 跑完测试，睡醒直接验收成果", badge: "午间"))
        case 14..<18:
            pool.append(SloganItem(text: "下午有点犯困？把脏活累活交给 AI，你只管把关方向", badge: "下午"))
            pool.append(SloganItem(text: "代码写不完没关系，反正 \(max(1, onlineCount)) 家 Agent 抢着替你写", badge: "下午"))
            pool.append(SloganItem(text: "\(name)，来一杯冰美式，再顺手消灭两个棘手 Issue？", badge: "下午"))
        case 18..<22:
            pool.append(SloganItem(text: "晚风刚好，\(name)，今晚准备上线点什么好玩意儿？", badge: "傍晚"))
            pool.append(SloganItem(text: "下班后的黄金时间，最适合折腾自己真正想做的项目", badge: "傍晚"))
        default:
            pool.append(SloganItem(text: "睡前最后一个 Feature？立个 Flag：十分钟内搞定", badge: "夜间"))
            pool.append(SloganItem(text: "夜深了 \(name)，让 Claude 和 Antigravity 替你加班吧", badge: "夜间"))
        }

        // 6. Weekday flavor
        if isFriday && hour >= 13 {
            pool.append(SloganItem(text: "周五下午了！挑战一下周五发版禁忌，还是优雅收尾？", badge: "TGIF"))
        } else if isWeekend {
            pool.append(SloganItem(text: "周末也在造轮子？真正的极客从不看日历", badge: "周末"))
        } else if isMonday && hour < 12 {
            pool.append(SloganItem(text: "周一综合症解药：把最不想写的需求直接甩给 AI 起步", badge: "周一"))
        }

        return pool
    }

    // MARK: - Helpers (User Name, Battery, Calendar, Location)

    private static var firstName: String {
        let full = NSFullUserName().trimmingCharacters(in: .whitespacesAndNewlines)
        if !full.isEmpty {
            let token = full.split(separator: " ").first.map(String.init) ?? full
            if !token.isEmpty { return token }
        }
        return "老大"
    }

    private static func periodName(hour: Int) -> String {
        switch hour {
        case 0..<5: return "凌晨"
        case 5..<9: return "清晨"
        case 9..<12: return "上午"
        case 12..<14: return "中午"
        case 14..<18: return "下午"
        case 18..<22: return "傍晚"
        default: return "夜晚"
        }
    }

    private static func batteryInfo() -> (percent: Int, charging: Bool)? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  let cur = desc[kIOPSCurrentCapacityKey as String] as? Int,
                  let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int,
                  maxCap > 0 else { continue }
            let pct = Int((Double(cur) / Double(maxCap) * 100).rounded())
            let powerSource = desc[kIOPSPowerSourceStateKey as String] as? String
            let charging = powerSource == (kIOPSACPowerValue as String)
            return (pct, charging)
        }
        return nil
    }

    private func refreshCalendar() {
        let now = Date()
        guard let endOfDay = Calendar.current.date(byAdding: .hour, value: 8, to: now) else { return }
        let pred = eventStore.predicateForEvents(withStart: now, end: endOfDay, calendars: nil)
        let upcoming = eventStore.events(matching: pred)
            .filter { !$0.isAllDay && $0.startDate > now }
            .sorted { $0.startDate < $1.startDate }
        if let first = upcoming.first, let title = first.title, !title.isEmpty {
            let mins = max(1, Int(first.startDate.timeIntervalSince(now) / 60))
            nextEvent = (title, mins)
        } else {
            nextEvent = nil
        }
    }

    // MARK: - CLLocationManagerDelegate

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            syncPermissionStates()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        Task { @MainActor in
            let geocoder = CLGeocoder()
            if let placemark = try? await geocoder.reverseGeocodeLocation(loc).first {
                let city = placemark.locality ?? placemark.administrativeArea
                if let city, !city.isEmpty {
                    self.cityName = city
                }
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Silently ignore location failures — slogans degrade gracefully to time/battery/workspace context.
    }
}
