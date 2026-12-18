import Foundation

extension AppModel {
    /// Fetch aggregated periodic token & USD usage from the bridge (`bridge/usage`).
    @discardableResult
    func refreshUsage(period: UsagePeriod, agent: String? = nil) async -> UsageReport? {
        guard isConnected else { return nil }
        usageLoading = true
        defer { usageLoading = false }
        let params = UsageQueryParams(period: period, agent: agent.flatMap { $0.isEmpty ? nil : $0 })
        do {
            let r = try await link.call("bridge/usage", JSON(encoding: params), timeout: 20)
            let report = try r.decoded(as: UsageReport.self, what: "usage report")
            usageSupported = true
            usageError = nil
            if agent == nil {
                usageReports[period] = report
            }
            return report
        } catch {
            usageError = error.localizedDescription
            return nil
        }
    }

    /// An agent's quota in `ready` (absent or null without a reading); a malformed one shows as that agent's quota error.
    func applyQuota(_ j: JSON?, agent id: String) {
        do {
            if let q = try j.decodedIfPresent(as: QuotaInfo.self, what: "quota") { quotas[id] = q }
        } catch {
            quotaErrors[id] = error.localizedDescription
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
        let params: UsageBudgetParams
        switch adjustment {
        case .auto:
            params = UsageBudgetParams(key: key, mode: .auto, usd: nil)
        case .custom(let usd):
            params = UsageBudgetParams(key: key, mode: .custom, usd: usd)
        }
        do {
            _ = try await link.call("bridge/usageBudget", JSON(encoding: params), timeout: 15)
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
