// Adapted from Atoll (GPL-3.0-or-later): managers/LLMUsage/UsageProvider.swift,
// Quota/CodexQuotaClient.swift and Quota/ClaudeQuotaClient.swift.

import Foundation

/// Providers supported by the notch's usage page.
enum AIUsageProvider: String, CaseIterable, Identifiable, Sendable {
    case codex, claude, antigravity
    var id: String { rawValue }
    var title: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude"
        case .antigravity: return "Antigravity"
        }
    }

    /// Whether the provider uses saved credentials that may require an explicit Keychain Connect prompt.
    var supportsConnectPrompt: Bool { self != .antigravity }
}
