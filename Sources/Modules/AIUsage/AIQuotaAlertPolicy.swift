import Foundation

/// One warning per account and quota window; historical cache readings cannot raise new warnings.
struct AIQuotaAlertPolicy {
    struct Alert: Equatable, Sendable {
        enum Window: Hashable, Sendable {
            case session, week
            case custom(id: String, title: String)

            var title: String {
                switch self {
                case .session: return "Session"
                case .week: return "Week"
                case .custom(_, let title): return title
                }
            }

            static func from(_ row: AIUsageSnapshot.QuotaRow) -> Window {
                switch row.id {
                case "session": return .session
                case "week": return .week
                default: return .custom(id: row.id, title: row.alertTitle)
                }
            }
        }
        let account: AIUsageAccount
        let window: Window
        let usedPercent: Double
        var provider: AIUsageProvider { account.provider }
    }

    static let threshold = 80.0
    private struct Key: Hashable {
        let account: AIUsageAccount
        let identity: String
        let window: Alert.Window
    }

    private struct Announcement {
        let reset: Date?
        let at: Date
    }
    private static let resetTolerance: TimeInterval = 120
    private static let maximumSnapshotAge: TimeInterval = 120
    private static let historyRetention: TimeInterval = 14 * 24 * 3600
    static let presentationDuration: TimeInterval = 4
    private var announced: [Key: Announcement] = [:]

    mutating func alerts(account: AIUsageAccount, snapshot: AIUsageSnapshot, now: Date) -> [Alert] {
        guard snapshot.quotaMessage == nil, !snapshot.requiresConnection,
            (0..<Self.maximumSnapshotAge).contains(now.timeIntervalSince(snapshot.updatedAt))
        else { return [] }
        // Keep a small bounded history even when accounts or reset windows change.
        announced = announced.filter { now.timeIntervalSince($0.value.at) < Self.historyRetention }
        return snapshot.quotaRows.compactMap { row in
            let limit = row.limit
            guard limit.usedPercent.isFinite, limit.usedPercent >= Self.threshold,
                limit.resetsAt.map({ $0 > now }) ?? true
            else { return nil }
            let window = Alert.Window.from(row)
            let identity = snapshot.identity?.label ?? ""
            let key = Key(account: account, identity: identity, window: window)
            if let previous = announced[key] {
                guard let reset = limit.resetsAt, let oldReset = previous.reset,
                    abs(reset.timeIntervalSince(oldReset)) > Self.resetTolerance
                else { return nil }
            }
            // Relative reset timestamps include request/clock jitter; that is not a new quota window.
            announced[key] = Announcement(reset: limit.resetsAt, at: now)
            return Alert(account: account, window: window, usedPercent: min(100, limit.usedPercent))
        }
    }
}
