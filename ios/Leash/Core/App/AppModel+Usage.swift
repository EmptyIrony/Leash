import Foundation

extension AppModel {
    /// Fetch aggregated periodic token & USD usage from the bridge (`bridge/usage`).
    @discardableResult
    func refreshUsage(period: UsagePeriod, agent: String? = nil) async -> UsageReport? {
        guard isConnected else { return nil }
        usageLoading = true
        defer { usageLoading = false }
        var params: [String: JSON] = ["period": .string(period.rawValue)]
        if let agent, !agent.isEmpty {
            params["agent"] = .string(agent)
        }
        do {
            let r = try await link.call("bridge/usage", .object(params), timeout: 20)
            if let report = UsageReport(r) {
                usageSupported = true
                usageError = nil
                if agent == nil {
                    usageReports[period] = report
                }
                return report
            }
            usageError = String(localized: "Unexpected usage response from bridge")
            return nil
        } catch {
            usageError = error.localizedDescription
            return nil
        }
    }
}
