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

    /// Instant local preview while dragging the quota USD calibration slider (zero-latency UI feedback).
    func previewQuotaBudget(key: String, adjustment: QuotaBudgetAdjustment) {
        quotaBudgetDrafts[key] = adjustment
    }

    /// Persist a dynamic USD quota calibration adjustment to the bridge (`bridge/usageBudget`).
    @discardableResult
    func commitQuotaBudget(key: String, adjustment: QuotaBudgetAdjustment) async -> Bool {
        quotaBudgetDrafts[key] = adjustment
        guard isConnected else { return false }
        var params: [String: JSON] = ["key": .string(key)]
        switch adjustment {
        case .auto:
            params["mode"] = .string("auto")
        case .custom(let usd):
            params["mode"] = .string("custom")
            params["usd"] = .number(usd)
        }
        do {
            _ = try await link.call("bridge/usageBudget", .object(params), timeout: 15)
            // Keep draft briefly until the broadcast `usage_changed` refreshes the report, then clear it
            if quotaBudgetDrafts[key] == adjustment {
                quotaBudgetDrafts.removeValue(forKey: key)
            }
            return true
        } catch {
            return false
        }
    }
}
