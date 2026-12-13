// Adapted from Atoll (GPL-3.0-or-later): Quota/CodexQuotaClient.swift
// and Quota/ClaudeQuotaClient.swift (credential payloads and source locations).
// Identity labels mirror CodeNotch (MIT): Sources/Providers/CodexCredentials.swift.

import Foundation

/// User-facing failures from provider login and quota requests.
enum AIUsageError: LocalizedError, Equatable {
    case signIn, keychainAccess, expired, network, invalidResponse, unavailable
    /// Claude quota comes only from the Claude Code login, so the fix is always the same.
    static let claudeSignInInstruction = "Sign in with “claude auth login” in Terminal, then refresh."
    /// Antigravity quota requires the official `agy` CLI when the desktop app does not expose a local token.
    static let antigravityInstallCLIInstruction =
        "Install “agy” (brew install --cask antigravity-cli) and sign in, then refresh."
    static let antigravityUpdateCLIInstruction =
        "Update “agy” (brew upgrade --cask antigravity-cli), then refresh."
    static let antigravitySignInCLIInstruction = "Run “agy” in Terminal to sign in, then refresh."
    static let antigravityIneligibleInstruction = "This account is not eligible for Antigravity."

    var errorDescription: String? {
        switch self {
        case .signIn: return "Sign in to the provider's app or CLI, then refresh."
        case .keychainAccess: return "Connect to allow access to the saved login in Keychain."
        case .expired: return "Open the provider's app or CLI to renew its login, then refresh."
        case .network: return "Could not refresh quota. Try again."
        case .invalidResponse: return "The provider returned an unsupported usage response."
        case .unavailable: return "Quota is unavailable for this account."
        }
    }
}
