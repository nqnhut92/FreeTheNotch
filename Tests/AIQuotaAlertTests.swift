import Foundation
import Testing

struct AIQuotaAlertTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let codex = AIUsageAccount(provider: .codex)
    private static let claude = AIUsageAccount(provider: .claude)

    @Test func thresholdIsInclusiveAndEachWindowWarnsOnce() {
        var policy = AIQuotaAlertPolicy()
        var snapshot = AIUsageSnapshot()
        snapshot.updatedAt = Self.now
        snapshot.sessionLimit = AIUsageLimit(usedPercent: 79.99, resetsAt: Self.now.addingTimeInterval(3600))
        #expect(policy.alerts(account: Self.codex, snapshot: snapshot, now: Self.now).isEmpty)
        snapshot.sessionLimit = AIUsageLimit(usedPercent: 80, resetsAt: Self.now.addingTimeInterval(3600))
        snapshot.weekLimit = AIUsageLimit(usedPercent: 90, resetsAt: Self.now.addingTimeInterval(86400))
        let alerts = policy.alerts(account: Self.codex, snapshot: snapshot, now: Self.now)
        #expect(alerts.map(\.window) == [.session, .week])
        #expect(policy.alerts(account: Self.codex, snapshot: snapshot, now: Self.now).isEmpty)
        snapshot.sessionLimit = AIUsageLimit(usedPercent: 82, resetsAt: Self.now.addingTimeInterval(3601))
        #expect(policy.alerts(account: Self.codex, snapshot: snapshot, now: Self.now).isEmpty)
        #expect(policy.alerts(account: Self.claude, snapshot: snapshot, now: Self.now).count == 2)
        snapshot.sessionLimit = AIUsageLimit(usedPercent: 81, resetsAt: Self.now.addingTimeInterval(7200))
        #expect(policy.alerts(account: Self.codex, snapshot: snapshot, now: Self.now).map(\.window) == [.session])
    }

    @Test func futureDatedFetchDoesNotRaiseAWarning() {
        var policy = AIQuotaAlertPolicy()
        var snapshot = AIUsageSnapshot()
        snapshot.updatedAt = Self.now.addingTimeInterval(1)
        snapshot.sessionLimit = AIUsageLimit(usedPercent: 90, resetsAt: Self.now.addingTimeInterval(3600))
        #expect(policy.alerts(account: Self.codex, snapshot: snapshot, now: Self.now).isEmpty)
    }

    @Test func failedFetchExpiredResetAndInvalidUsageNeverWarn() {
        var policy = AIQuotaAlertPolicy()
        var snapshot = AIUsageSnapshot()
        snapshot.updatedAt = Self.now
        snapshot.sessionLimit = AIUsageLimit(usedPercent: 95, resetsAt: Self.now.addingTimeInterval(3600))
        snapshot.quotaMessage = "Unavailable"
        #expect(policy.alerts(account: Self.claude, snapshot: snapshot, now: Self.now).isEmpty)
        snapshot.quotaMessage = nil
        snapshot.sessionLimit = AIUsageLimit(usedPercent: 95, resetsAt: Self.now)
        #expect(policy.alerts(account: Self.claude, snapshot: snapshot, now: Self.now).isEmpty)
        snapshot.sessionLimit = AIUsageLimit(usedPercent: .nan, resetsAt: nil)
        #expect(policy.alerts(account: Self.claude, snapshot: snapshot, now: Self.now).isEmpty)
        snapshot.sessionLimit = AIUsageLimit(usedPercent: 80, resetsAt: nil)
        #expect(policy.alerts(account: Self.claude, snapshot: snapshot, now: Self.now).count == 1)
        #expect(policy.alerts(account: Self.claude, snapshot: snapshot, now: Self.now).isEmpty)
    }

    @Test func antigravityPoolsWarnIndependentlyPerWindowAndPerAccount() {
        var policy = AIQuotaAlertPolicy()
        let account = AIUsageAccount(provider: .antigravity)
        var snapshot = AIUsageSnapshot()
        snapshot.updatedAt = Self.now
        snapshot.identity = AIUsageCredentials.Identity(name: nil, email: "first@example.com")
        snapshot.customQuotaRows = [
            .init(
                id: "gemini-5h", group: "Gemini", label: "Session", alertTitle: "Gemini Session",
                limit: AIUsageLimit(usedPercent: 85, resetsAt: Self.now.addingTimeInterval(1800))),
            .init(
                id: "gemini-weekly", group: nil, label: "Week", alertTitle: "Gemini Week",
                limit: AIUsageLimit(usedPercent: 40, resetsAt: Self.now.addingTimeInterval(86400))),
            .init(
                id: "3p-5h", group: "Claude/GPT", label: "Session", alertTitle: "Claude/GPT Session",
                limit: AIUsageLimit(usedPercent: 92, resetsAt: Self.now.addingTimeInterval(3600))),
        ]
        let firstAlerts = policy.alerts(account: account, snapshot: snapshot, now: Self.now)
        #expect(firstAlerts.map(\.window.title) == ["Gemini Session", "Claude/GPT Session"])
        #expect(policy.alerts(account: account, snapshot: snapshot, now: Self.now).isEmpty)

        // Switching the signed-in account in Antigravity alerts independently on the same windows.
        snapshot.identity = AIUsageCredentials.Identity(name: nil, email: "second@example.com")
        let switchedAlerts = policy.alerts(account: account, snapshot: snapshot, now: Self.now)
        #expect(switchedAlerts.map(\.window.title) == ["Gemini Session", "Claude/GPT Session"])
    }
}
