// Adapted from Atoll (GPL-3.0-or-later): managers/LLMUsage/UsageProvider.swift,
// Quota/CodexQuotaClient.swift and Quota/ClaudeQuotaClient.swift.

import Foundation

/// Quota, identity and local token totals.
struct AIUsageSnapshot: Equatable, Sendable {
    /// One labeled quota bar displayed in the usage card and tracked independently by 80% HUD alerts.
    struct QuotaRow: Equatable, Sendable, Identifiable {
        let id: String
        let group: String?
        let label: String
        let alertTitle: String
        let limit: AIUsageLimit
    }

    var sessionLimit: AIUsageLimit?
    var weekLimit: AIUsageLimit?
    /// Multi-pool quota rows (e.g. Antigravity's Gemini and Claude/GPT pools). When empty, `quotaRows` derives from
    /// `sessionLimit` and `weekLimit`.
    var customQuotaRows: [QuotaRow] = []
    var today = AIUsageTotals()
    var week = AIUsageTotals()
    var hasLocalLogs = false
    var identity: AIUsageCredentials.Identity?
    var requiresConnection = false
    var quotaMessage: String?
    var logsMessage: String?
    var updatedAt = Date.distantPast

    var quotaRows: [QuotaRow] {
        if !customQuotaRows.isEmpty { return customQuotaRows }
        var rows: [QuotaRow] = []
        if let sessionLimit {
            rows.append(
                QuotaRow(id: "session", group: nil, label: "Session", alertTitle: "Session", limit: sessionLimit))
        }
        if let weekLimit {
            rows.append(QuotaRow(id: "week", group: nil, label: "Week", alertTitle: "Week", limit: weekLimit))
        }
        return rows
    }
}
