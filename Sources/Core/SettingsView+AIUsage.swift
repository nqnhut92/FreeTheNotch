import SwiftUI

extension SettingsView {
    var aiUsageSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            pageTitle("AI Usage")
            SettingsGroupHeader("Notch Tab")
            SettingsCard {
                SettingsToggleRow(
                    "Show AI Usage", description: "Quota, reset times, local tokens and estimated API cost",
                    isOn: Binding(
                        get: { settings.isNotchTabVisible(.aiUsage) },
                        set: { settings.setNotchTabVisible(.aiUsage, isVisible: $0) }), showDivider: false
                )
                .disabled(settings.enabledAIUsageProviders.isEmpty)
            }
            SettingsGroupHeader("Accounts")
            SettingsCard {
                ForEach(AIUsageProvider.allCases) { provider in
                    SettingsToggleRow("Show " + provider.title, isOn: usageEnabledBinding(for: provider))
                    let rows = aiUsageRows(provider)
                    ForEach(rows) { account in
                        SettingsRow(
                            account.title, description: aiUsageStatus(account),
                            showDivider: provider != AIUsageProvider.allCases.last || account != rows.last
                        ) {
                            if aiUsage.refreshing.contains(account) {
                                ProgressView().controlSize(.small)
                                Text("Checking…").font(.system(size: 11)).foregroundStyle(.secondary)
                            } else {
                                Button("Refresh") { aiUsage.refresh(account, force: true) }
                                if provider.supportsConnectPrompt {
                                    Button("Connect") { aiUsage.refresh(account, force: true, allowPrompt: true) }
                                }
                            }
                        }
                        .disabled(!settings.enabledAIUsageProviders.contains(provider))
                    }
                }
            }
            SettingsFootnote(
                "Claude quota needs the Claude Code login: run “claude auth login” in Terminal once, and FreeTheNotch renews the token itself afterwards. Claude Desktop alone is not enough. Codex uses its saved login. Antigravity reads quota through the “agy” CLI (“brew install --cask antigravity-cli”, then run “agy” once to sign in)."
            )
            SettingsGroupHeader("Notch Notifications")
            SettingsCard {
                SettingsToggleRow("AI session Live Activities", isOn: $settings.aiLiveActivitiesEnabled)
                SettingsToggleRow("Quota HUD at 80%", isOn: $settings.aiQuotaHUDEnabled, showDivider: false)
            }
            SettingsFootnote(
                "Enabled accounts refresh every minute. Old Claude cache readings remain visible but never raise a new quota warning."
            )
            SettingsGroupHeader("Local Usage")
            SettingsCard {
                SettingsRow(
                    "Token history",
                    description: "Read from local Codex, Claude Code and Antigravity sessions; nothing is uploaded",
                    showDivider: false
                ) {
                    EmptyView()
                }
                SettingsRow(
                    "Estimated cost",
                    description: "USD API-equivalent prices from OpenRouter. This is not your subscription bill.",
                    showDivider: false
                ) {
                    EmptyView()
                }
            }
        }
        .onAppear { for account in aiUsage.accounts { aiUsage.refresh(account) } }
    }

    private func usageEnabledBinding(for provider: AIUsageProvider) -> Binding<Bool> {
        switch provider {
        case .codex: return $settings.codexUsageEnabled
        case .claude: return $settings.claudeUsageEnabled
        case .antigravity: return $settings.antigravityUsageEnabled
        }
    }

    /// A disabled provider still shows its default row, so the page keeps its shape.
    private func aiUsageRows(_ provider: AIUsageProvider) -> [AIUsageAccount] {
        let accounts = aiUsage.accounts(for: provider)
        return accounts.isEmpty ? [AIUsageAccount(provider: provider)] : accounts
    }

    private func aiUsageStatus(_ account: AIUsageAccount) -> String {
        guard settings.enabledAIUsageProviders.contains(account.provider) else { return "Disabled" }
        guard let snapshot = aiUsage.snapshots[account] else { return "Not checked yet" }
        let account = snapshot.identity.map { $0.label + "\n" } ?? ""
        if let message = snapshot.quotaMessage { return account + message }
        return account + "Connected · Updated " + snapshot.updatedAt.formatted(.dateTime.hour().minute())
    }
}
