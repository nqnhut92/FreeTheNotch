// Adapted from Atoll (GPL-3.0-or-later): managers/LLMUsage/LLMUsageManager.swift.

import Combine
import Foundation

/// Shared between displays; refreshes enabled accounts once a minute, including while the notch is closed.
@MainActor
final class AIUsageMonitor: ObservableObject {
    @Published private(set) var accounts: [AIUsageAccount] = []
    @Published private(set) var snapshots: [AIUsageAccount: AIUsageSnapshot] = [:]
    @Published private(set) var refreshing = Set<AIUsageAccount>()
    @Published private(set) var quotaAlert: AIQuotaAlertPolicy.Alert?
    private var alertPolicy = AIQuotaAlertPolicy()
    private var alertQueue: [AIQuotaAlertPolicy.Alert] = []
    private var alertTask: Task<Void, Never>?
    private var backgroundTask: Task<Void, Never>?
    private var hudSubscription: AnyCancellable?
    private var showsQuotaHUD = true
    private let service: AIUsageService
    private var tasks: [AIUsageAccount: Task<Void, Never>] = [:]
    private static let refreshInterval: TimeInterval = 60

    private var enabledProviders = Set(AIUsageProvider.allCases)
    private var settingsSubscription: AnyCancellable?

    init(settings: SettingsStore) {
        let directories = AIUsageDirectories(
            home: FileManager.default.homeDirectoryForCurrentUser, environment: ProcessInfo.processInfo.environment)
        let store = AIUsageCredentialStore()
        service = AIUsageService(logRoots: directories.logRoots, credentialSink: .live) {
            account, allowPrompt in try await store.load(account, allowPrompt: allowPrompt)
        }
        settingsSubscription = Publishers.CombineLatest3(
            settings.$codexUsageEnabled, settings.$claudeUsageEnabled, settings.$antigravityUsageEnabled
        )
        .sink { [weak self] codex, claude, antigravity in
            guard let self else { return }
            var enabled = Set<AIUsageProvider>()
            if codex { enabled.insert(.codex) }
            if claude { enabled.insert(.claude) }
            if antigravity { enabled.insert(.antigravity) }
            enabledProviders = enabled
            updateAccounts()
        }
        hudSubscription = settings.$aiQuotaHUDEnabled.sink { [weak self] enabled in
            guard let self else { return }
            showsQuotaHUD = enabled
            if !enabled {
                alertTask?.cancel()
                alertQueue = []
                quotaAlert = nil
            }
        }
        backgroundTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                for account in accounts { refresh(account) }
                do { try await Task.sleep(for: .seconds(Self.refreshInterval)) } catch { return }
            }
        }
    }

    func accounts(for provider: AIUsageProvider) -> [AIUsageAccount] {
        accounts.filter { $0.provider == provider }
    }

    func refresh(_ provider: AIUsageProvider, force: Bool = false, allowPrompt: Bool = false) {
        for account in accounts(for: provider) { refresh(account, force: force, allowPrompt: allowPrompt) }
    }

    /// Keeps cards, readings and alerts only for enabled providers.
    private func updateAccounts() {
        let previous = Set(accounts)
        accounts = AIUsageAccount.all.filter { enabledProviders.contains($0.provider) }
        let current = Set(accounts)
        for account in previous.subtracting(current) {
            tasks[account]?.cancel()
            tasks[account] = nil
            refreshing.remove(account)
            snapshots[account] = nil
            alertQueue.removeAll { $0.account == account }
            if quotaAlert?.account == account {
                alertTask?.cancel()
                quotaAlert = nil
                presentNextAlert()
            }
        }
        for account in current.subtracting(previous) { refresh(account, force: true) }
    }

    /// Preview uses the normal presentation queue without changing quota or warning history.
    func triggerQuotaHUDTest(_ provider: AIUsageProvider) {
        guard showsQuotaHUD, enabledProviders.contains(provider) else { return }
        let window: AIQuotaAlertPolicy.Alert.Window =
            provider == .antigravity ? .custom(id: "gemini-5h", title: "Gemini Session") : .session
        alertQueue.append(
            .init(
                account: AIUsageAccount(provider: provider), window: window,
                usedPercent: AIQuotaAlertPolicy.threshold))
        presentNextAlert()
    }

    private func presentNextAlert() {
        guard quotaAlert == nil, !alertQueue.isEmpty else { return }
        quotaAlert = alertQueue.removeFirst()
        alertTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(AIQuotaAlertPolicy.presentationDuration)) } catch { return }
            guard let self else { return }
            quotaAlert = nil
            presentNextAlert()
        }
    }

    deinit {
        backgroundTask?.cancel()
        alertTask?.cancel()
        for task in tasks.values { task.cancel() }
    }

    func refresh(_ account: AIUsageAccount, force: Bool = false, allowPrompt: Bool = false) {
        guard accounts.contains(account), !refreshing.contains(account) else { return }
        if !force, let last = snapshots[account]?.updatedAt,
            Date().timeIntervalSince(last) < Self.refreshInterval
        {
            return
        }
        refreshing.insert(account)
        tasks[account] = Task { [weak self, service] in
            let snapshot = await service.snapshot(
                account, allowPrompt: allowPrompt, now: Date(), calendar: .current)
            guard let self, !Task.isCancelled else { return }
            snapshots[account] = snapshot
            if showsQuotaHUD {
                alertQueue.append(contentsOf: alertPolicy.alerts(account: account, snapshot: snapshot, now: Date()))
                presentNextAlert()
            }
            refreshing.remove(account)
            tasks[account] = nil
        }
    }
}
