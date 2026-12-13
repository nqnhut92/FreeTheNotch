// Adapted from Atoll (GPL-3.0-or-later): managers/LLMUsage/AntigravityUsageProvider.swift.
// Antigravity 2.0 nested quota summary decoding, Gemini.app matching and KERN_PROCARGS2 parsing
// also mirror CodexBar (MIT): AntigravityQuotaSummaryParser.swift, AntigravityStatusProbe.swift
// and DarwinProcessEnumerator.swift.

import Foundation

/// Pure-Foundation parsers for Antigravity's local language server discovery, quota summaries, identity and history.
enum AntigravityParser {
    struct ProcessCandidate: Equatable, Sendable {
        let pid: Int32
        let command: String
        let isDesktopApp: Bool
    }

    struct ServerDiscovery: Equatable, Sendable {
        let pid: Int32
        let ports: [Int]
        let csrfToken: String
        let extensionPort: Int?
        let extensionCSRFToken: String?
        let isDesktopApp: Bool
    }

    struct UserStatusInfo: Equatable, Sendable {
        let identity: AIUsageCredentials.Identity?
        let modelIDs: [String: String]
        let fallbackRows: [AIUsageSnapshot.QuotaRow]
    }

    struct TrajectorySummary: Equatable, Sendable {
        let cascadeID: String
        let lastModified: Date?
        let stepCount: Int
    }

    private enum Pool: CaseIterable {
        case gemini, thirdParty

        var title: String { self == .gemini ? "Gemini" : "Claude/GPT" }
    }

    private enum Cadence: CaseIterable {
        case fiveHour, weekly

        var label: String { self == .fiveHour ? "Session" : "Week" }
    }

    private struct SlotKey: Hashable {
        let pool: Pool
        let cadence: Cadence

        var id: String {
            switch (pool, cadence) {
            case (.gemini, .fiveHour): return "gemini-5h"
            case (.gemini, .weekly): return "gemini-weekly"
            case (.thirdParty, .fiveHour): return "3p-5h"
            case (.thirdParty, .weekly): return "3p-weekly"
            }
        }

        var alertTitle: String { "\(pool.title) \(cadence.label)" }
    }

    private static let canonicalSlots: [SlotKey] = [
        SlotKey(pool: .gemini, cadence: .fiveHour),
        SlotKey(pool: .gemini, cadence: .weekly),
        SlotKey(pool: .thirdParty, cadence: .fiveHour),
        SlotKey(pool: .thirdParty, cadence: .weekly),
    ]

    private static let exactBucketSlots: [String: SlotKey] = [
        "gemini-5h": SlotKey(pool: .gemini, cadence: .fiveHour),
        "gemini-weekly": SlotKey(pool: .gemini, cadence: .weekly),
        "3p-5h": SlotKey(pool: .thirdParty, cadence: .fiveHour),
        "3p-weekly": SlotKey(pool: .thirdParty, cadence: .weekly),
    ]

    // MARK: - Process & port discovery

    /// Fast pre-filter on executable path before reading process `argv` via `KERN_PROCARGS2`.
    static func isCandidateExecutablePath(_ executablePath: String) -> Bool {
        let lowered = executablePath.lowercased()
        if lowered.contains("antigravity") || lowered.contains("/gemini.app/") { return true }
        var basename = URL(fileURLWithPath: lowered).lastPathComponent
        if basename.hasSuffix(".exe") { basename.removeLast(4) }
        return basename.hasPrefix("language_server") || basename.hasPrefix("language-server")
    }

    /// Decodes the `argv` array from a macOS `KERN_PROCARGS2` buffer, preserving arguments with spaces.
    static func parseProcArgs2Arguments(_ data: Data) -> [String]? {
        let countSize = MemoryLayout<Int32>.size
        guard data.count >= countSize else { return nil }
        let argc = data.withUnsafeBytes { Int(Int32(littleEndian: $0.loadUnaligned(as: Int32.self))) }
        guard argc >= 0, argc <= data.count else { return nil }

        let bytes = [UInt8](data)
        var offset = countSize
        guard let execEnd = bytes[offset...].firstIndex(of: 0) else { return nil }
        offset = execEnd + 1
        while offset < bytes.count, bytes[offset] == 0 { offset += 1 }

        var arguments: [String] = []
        arguments.reserveCapacity(argc)
        for _ in 0..<argc {
            guard offset < bytes.count,
                let terminator = bytes[offset...].firstIndex(of: 0),
                let argument = String(bytes: bytes[offset..<terminator], encoding: .utf8)
            else { return nil }
            arguments.append(argument)
            offset = terminator + 1
        }
        return arguments
    }

    /// Classifies a process from its executable path and `argv` (desktop Antigravity / Gemini app vs IDE).
    static func classifyProcess(executablePath: String?, arguments: [String]) -> (isMatch: Bool, isDesktopApp: Bool) {
        let binaryPath = executablePath ?? arguments.first ?? ""
        let basename = URL(fileURLWithPath: binaryPath.lowercased()).lastPathComponent
        let isLanguageServer =
            basename.hasPrefix("language_server") || basename.hasPrefix("language-server")
            || arguments.first.map {
                let first = URL(fileURLWithPath: $0.lowercased()).lastPathComponent
                return first.hasPrefix("language_server") || first.hasPrefix("language-server")
            } ?? false
        guard isLanguageServer else { return (false, false) }

        let combined = ([binaryPath] + arguments).joined(separator: " ").lowercased()
        let isAntigravity =
            (combined.contains("--app_data_dir") && combined.contains("antigravity"))
            || combined.contains("antigravity.app/")
            || combined.contains("/gemini.app/")
            || combined.contains("antigravity ide.app/")
            || combined.contains("/antigravity/")
        guard isAntigravity else { return (false, false) }

        let isIDE =
            combined.contains("antigravity ide.app/")
            || combined.contains("--app_data_dir antigravity-ide")
            || combined.contains("--app_data_dir=antigravity-ide")
            || combined.contains("/extensions/antigravity/bin/language_server")
        return (true, !isIDE)
    }

    /// Extracts Antigravity language-server processes from `ps -awwxo pid=,args=`, desktop app processes first.
    static func discoverProcesses(from psOutput: String) -> [ProcessCandidate] {
        var candidates: [ProcessCandidate] = []
        for rawLine in psOutput.split(separator: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, let firstSpace = trimmed.firstIndex(where: \.isWhitespace),
                let pid = Int32(trimmed[..<firstSpace]), pid > 0
            else { continue }
            let command = trimmed[firstSpace...].trimmingCharacters(in: .whitespaces)
            let lowered = command.lowercased()
            guard lowered.contains("language_server") || lowered.contains("language-server") else { continue }
            let isAntigravity =
                (lowered.contains("--app_data_dir") && lowered.contains("antigravity"))
                || lowered.contains("antigravity.app/")
                || lowered.contains("/gemini.app/")
                || lowered.contains("antigravity ide.app/")
                || lowered.contains("/antigravity/")
            guard isAntigravity else { continue }
            let isIDE =
                lowered.contains("antigravity ide.app/")
                || lowered.contains("antigravity-ide")
                || lowered.contains("/extensions/antigravity/bin/language_server")
            candidates.append(ProcessCandidate(pid: pid, command: command, isDesktopApp: !isIDE))
        }
        return candidates.sorted { lhs, rhs in
            if lhs.isDesktopApp != rhs.isDesktopApp { return lhs.isDesktopApp }
            return lhs.pid < rhs.pid
        }
    }

    /// Parses TCP listening ports from `lsof -nP -a -p <pid> -iTCP -sTCP:LISTEN -Fn`.
    static func parseListeningPorts(from lsofOutput: String) -> [Int] {
        var ports: [Int] = []
        for line in lsofOutput.split(separator: "\n") where line.hasPrefix("n") {
            guard let colon = line.lastIndex(of: ":"),
                let port = Int(line[line.index(after: colon)...]),
                port > 0, !ports.contains(port)
            else { continue }
            ports.append(port)
        }
        return ports
    }

    /// Parses language server flags (`--name=value` or `--name value`) from raw `argv` and merges listening ports.
    static func parseArguments(
        _ arguments: [String], pid: Int32, isDesktopApp: Bool = true, fallbackPorts: [Int] = []
    ) -> ServerDiscovery? {
        var flags: [String: String] = [:]
        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            if arg.hasPrefix("-") {
                let trimmed = arg.drop(while: { $0 == "-" })
                if let equals = trimmed.firstIndex(of: "=") {
                    let key = String(trimmed[..<equals])
                    let value = String(trimmed[trimmed.index(after: equals)...])
                    flags[key] = value
                } else if !trimmed.isEmpty, index + 1 < arguments.count, !arguments[index + 1].hasPrefix("-") {
                    flags[String(trimmed)] = arguments[index + 1]
                    index += 1
                }
            }
            index += 1
        }
        guard let csrf = nonempty(flags["csrf_token"]) else { return nil }

        var ports: [Int] = []
        for key in ["https_server_port", "port", "server_port"] {
            if let port = flags[key].flatMap(Int.init), port > 0, !ports.contains(port) { ports.append(port) }
        }
        for port in fallbackPorts where port > 0 && !ports.contains(port) {
            ports.append(port)
        }
        let extensionPort = flags["extension_server_port"].flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
        if let extensionPort, !ports.contains(extensionPort) {
            ports.append(extensionPort)
        }
        guard !ports.isEmpty else { return nil }
        return ServerDiscovery(
            pid: pid, ports: ports, csrfToken: csrf, extensionPort: extensionPort,
            extensionCSRFToken: nonempty(flags["extension_server_csrf_token"]), isDesktopApp: isDesktopApp)
    }

    /// Convenience wrapper splitting a command string on whitespace when `argv` is unavailable.
    static func parseCommand(
        _ command: String, pid: Int32, isDesktopApp: Bool = true, fallbackPorts: [Int] = []
    ) -> ServerDiscovery? {
        parseArguments(
            command.split(whereSeparator: \.isWhitespace).map(String.init),
            pid: pid, isDesktopApp: isDesktopApp, fallbackPorts: fallbackPorts)
    }

    // MARK: - Quota summary (RetrieveUserQuotaSummary & agy CLI JSON)

    enum CLIPrintFailure: Equatable, Sendable {
        case signInRequired
        case ineligible
        case network
        case unsupportedCLI
        case failed
    }

    /// Parses `agy -p /usage --output-format json` output into grouped two-pool quota rows.
    static func parseCLIUsageReport(_ data: Data) -> [AIUsageSnapshot.QuotaRow]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            (root["status"] as? String) == "SUCCESS",
            let command = root["command"] as? [String: Any],
            (command["name"] as? String) == "usage",
            let payload = command["data"] as? [String: Any]
        else { return nil }
        return parseQuotaGroups(payload["groups"] as? [[String: Any]])
    }

    /// Maps raw `agy` stderr to a safe category without leaking emails, URLs or paths.
    static func classifyCLIFailure(stderr: String) -> CLIPrintFailure {
        let lowered = stderr.lowercased()
        // Checked first: the usage text `agy` prints after this line mentions timeouts and connections.
        if lowered.contains("flags provided but not defined") { return .unsupportedCLI }
        let signInMarkers = [
            "not logged in", "not signed in", "unauthenticated", "authentication required",
            "login required", "please log in", "please sign in", "select login method",
            "you are not logged into antigravity",
        ]
        if signInMarkers.contains(where: { lowered.contains($0) }) { return .signInRequired }

        let ineligibleMarkers = [
            "eligibility check failed", "not eligible", "does not support google tos",
            "unsupported country", "unsupported region",
        ]
        let networkMarkers = [
            "timed out", "timeout", "deadline exceeded", "no such host", "connection refused",
            "connection reset", "network is unreachable", "unreachable", "eof", "tls", "ssl", "proxy",
        ]
        if ineligibleMarkers.contains(where: { lowered.contains($0) }) {
            return networkMarkers.contains(where: { lowered.contains($0) }) ? .network : .ineligible
        }
        if networkMarkers.contains(where: { lowered.contains($0) }) { return .network }
        return .failed
    }

    /// Decodes Antigravity's grouped quota summary into ordered rows covering both Gemini and Claude/GPT pools.
    static func parseQuotaSummary(_ data: Data) -> [AIUsageSnapshot.QuotaRow]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if !isStatusOK(root["code"]) { return nil }
        let groups =
            (root["response"] as? [String: Any])?["groups"] as? [[String: Any]]
            ?? (root["summary"] as? [String: Any])?["groups"] as? [[String: Any]]
            ?? root["groups"] as? [[String: Any]]
        return parseQuotaGroups(groups)
    }

    private static func parseQuotaGroups(_ groups: [[String: Any]]?) -> [AIUsageSnapshot.QuotaRow]? {
        guard let groups else { return nil }

        var exactLimits: [SlotKey: AIUsageLimit] = [:]
        var inferredLimits: [SlotKey: AIUsageLimit] = [:]

        for group in groups {
            let groupName = nonempty(group["displayName"] as? String) ?? nonempty(group["name"] as? String) ?? ""
            guard let buckets = group["buckets"] as? [[String: Any]] else { continue }
            for bucket in buckets {
                if bucket["disabled"] as? Bool == true { continue }
                guard let fraction = remainingFraction(from: bucket), fraction.isFinite else { continue }
                let clamped = min(1, max(0, fraction))
                let usedPercent = (1 - clamped) * 100
                let reset = parseDate(bucket["resetTime"] ?? bucket["reset_time"])
                let limit = AIUsageLimit(usedPercent: usedPercent, resetsAt: reset)

                let bucketID =
                    (nonempty(bucket["bucketId"] as? String)
                    ?? nonempty(bucket["bucket_id"] as? String)
                    ?? nonempty(bucket["id"] as? String) ?? "")
                    .lowercased()
                if let exact = exactBucketSlots[bucketID] {
                    exactLimits[exact] = limit
                    continue
                }
                let displayName =
                    nonempty(bucket["displayName"] as? String)
                    ?? nonempty(bucket["display_name"] as? String)
                    ?? nonempty(bucket["name"] as? String) ?? ""
                let window = nonempty(bucket["window"] as? String) ?? ""
                if let inferred = inferredSlot(
                    groupName: groupName, bucketID: bucketID, displayName: displayName, window: window)
                {
                    if let existing = inferredLimits[inferred] {
                        if limit.usedPercent > existing.usedPercent { inferredLimits[inferred] = limit }
                    } else {
                        inferredLimits[inferred] = limit
                    }
                }
            }
        }

        let resolved = canonicalSlots.compactMap { slot -> (SlotKey, AIUsageLimit)? in
            guard let limit = exactLimits[slot] ?? inferredLimits[slot] else { return nil }
            return (slot, limit)
        }
        guard !resolved.isEmpty else { return nil }

        var shownPools = Set<Pool>()
        return resolved.map { slot, limit in
            let groupTitle = shownPools.insert(slot.pool).inserted ? slot.pool.title : nil
            return AIUsageSnapshot.QuotaRow(
                id: slot.id, group: groupTitle, label: slot.cadence.label, alertTitle: slot.alertTitle,
                limit: limit)
        }
    }

    /// Reads the last signed-in email from Antigravity's local `app_storage.json` as display metadata only.
    static func parseAppStorageIdentity(_ data: Data) -> AIUsageCredentials.Identity? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let email = nonempty(root["agy.onboarding.lastLoginUsername"] as? String),
            email.contains("@")
        else { return nil }
        return AIUsageCredentials.Identity(name: nil, email: email)
    }

    // MARK: - User status & fallback configs (GetUserStatus / GetCommandModelConfigs)

    /// Extracts user identity, placeholder-to-modelId pricing map, and two-pool fallback quota rows.
    static func parseUserStatus(_ data: Data) -> UserStatusInfo? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            isStatusOK(root["code"]),
            let userStatus = root["userStatus"] as? [String: Any]
        else { return nil }

        let identity = nonempty(userStatus["email"] as? String).map {
            AIUsageCredentials.Identity(name: nonempty(userStatus["name"] as? String), email: $0)
        }
        let clientConfigs =
            (userStatus["cascadeModelConfigData"] as? [String: Any])?["clientModelConfigs"] as? [[String: Any]] ?? []
        var modelIDs: [String: String] = [:]
        for config in clientConfigs {
            let alias = config["modelOrAlias"] as? [String: Any]
            guard let placeholder = nonempty(alias?["model"] as? String) ?? nonempty(alias?["alias"] as? String),
                let modelID = nonempty(config["modelId"] as? String)
            else { continue }
            modelIDs[placeholder] = modelID
        }
        let fallbackRows = parseModelConfigRows(clientConfigs)
        return UserStatusInfo(identity: identity, modelIDs: modelIDs, fallbackRows: fallbackRows)
    }

    static func parseCommandModelConfigs(_ data: Data) -> [AIUsageSnapshot.QuotaRow]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            isStatusOK(root["code"]),
            let configs = root["clientModelConfigs"] as? [[String: Any]]
        else { return nil }
        let rows = parseModelConfigRows(configs)
        return rows.isEmpty ? nil : rows
    }

    private static func parseModelConfigRows(_ configs: [[String: Any]]) -> [AIUsageSnapshot.QuotaRow] {
        var lowestRemaining: [Pool: (fraction: Double, reset: Date?)] = [:]
        for config in configs {
            guard let label = nonempty(config["label"] as? String) else { continue }
            let lowered = label.lowercased()
            if lowered.contains("autocomplete") || lowered.contains("image") || lowered.contains("embedding") {
                continue
            }
            guard let quota = config["quotaInfo"] as? [String: Any],
                let fraction = numberDouble(quota["remainingFraction"]), fraction.isFinite
            else { continue }
            let clamped = min(1, max(0, fraction))
            let pool: Pool = lowered.contains("gemini") ? .gemini : .thirdParty
            let reset = parseDate(quota["resetTime"])
            if let existing = lowestRemaining[pool] {
                if clamped < existing.fraction { lowestRemaining[pool] = (clamped, reset) }
            } else {
                lowestRemaining[pool] = (clamped, reset)
            }
        }

        return Pool.allCases.compactMap { pool in
            guard let entry = lowestRemaining[pool] else { return nil }
            let usedPercent = (1 - entry.fraction) * 100
            let id = pool == .gemini ? "gemini-session" : "3p-session"
            return AIUsageSnapshot.QuotaRow(
                id: id, group: pool.title, label: "Session", alertTitle: "\(pool.title) Session",
                limit: AIUsageLimit(usedPercent: usedPercent, resetsAt: entry.reset))
        }
    }

    // MARK: - Conversation token usage (GetAllCascadeTrajectories / GetCascadeTrajectorySteps)

    static func parseTrajectorySummaries(_ data: Data) -> [TrajectorySummary]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let summaries = root["trajectorySummaries"] as? [String: [String: Any]]
        else { return nil }
        return summaries.map { cascadeID, summary in
            TrajectorySummary(
                cascadeID: cascadeID,
                lastModified: parseDate(summary["lastModifiedTime"]),
                stepCount: max(0, numberInt(summary["stepCount"])))
        }
    }

    static func parseTrajectorySteps(_ data: Data, modelIDs: [String: String]) -> [AIUsageLogParser.Record] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let steps = root["steps"] as? [[String: Any]]
        else { return [] }
        var records: [AIUsageLogParser.Record] = []
        for step in steps {
            guard let meta = step["metadata"] as? [String: Any],
                let usage = meta["modelUsage"] as? [String: Any],
                let timestamp = parseDate(meta["createdAt"])
            else { continue }
            let input = max(0, numberInt(usage["inputTokens"]))
            let output = max(0, numberInt(usage["outputTokens"]))
            let cacheRead = min(input, max(0, numberInt(usage["cacheReadTokens"])))
            guard input + output > 0 else { continue }
            let placeholder = nonempty(usage["model"] as? String) ?? "unknown"
            let model = modelIDs[placeholder] ?? placeholder
            records.append(
                AIUsageLogParser.Record(
                    timestamp: timestamp, model: model, inputTokens: input, outputTokens: output,
                    cacheReadTokens: cacheRead, cacheWriteTokens: 0,
                    deduplicationKey: nonempty(usage["messageId"] as? String)))
        }
        return records
    }

    static func aggregateRecords(
        _ records: [AIUsageLogParser.Record], now: Date, calendar: Calendar, pricing: AIUsagePricing
    ) -> (today: AIUsageTotals, week: AIUsageTotals, hasLogs: Bool) {
        let weekStart = now.addingTimeInterval(-7 * 86400)
        var seen = Set<String>()
        var today = AIUsageTotals()
        var week = AIUsageTotals()
        var hasLogs = false

        for record in records where record.timestamp >= weekStart && record.timestamp <= now {
            if let key = record.deduplicationKey, !seen.insert(key).inserted { continue }
            hasLogs = true
            let cost = pricing.cost(record)
            add(record, cost: cost, to: &week)
            if calendar.isDate(record.timestamp, inSameDayAs: now) {
                add(record, cost: cost, to: &today)
            }
        }
        return (today, week, hasLogs)
    }

    // MARK: - Helpers

    private static func add(_ record: AIUsageLogParser.Record, cost: Double?, to totals: inout AIUsageTotals) {
        totals.inputTokens += record.inputTokens
        totals.outputTokens += record.outputTokens
        if let cost { totals.estimatedCostUSD += cost } else { totals.hasUnpricedModel = true }
    }

    private static func remainingFraction(from bucket: [String: Any]) -> Double? {
        if let direct = numberDouble(bucket["remainingFraction"] ?? bucket["remaining_fraction"]) { return direct }
        guard let remaining = bucket["remaining"] as? [String: Any] else { return nil }
        if let nested = numberDouble(remaining["remainingFraction"] ?? remaining["remaining_fraction"]) {
            return nested
        }
        if (remaining["case"] as? String) == "remainingFraction" {
            return numberDouble(remaining["value"])
        }
        return nil
    }

    private static func inferredSlot(
        groupName: String, bucketID: String, displayName: String, window: String
    ) -> SlotKey? {
        let poolHint = (groupName + " " + bucketID).lowercased()
        let pool: Pool
        if poolHint.contains("gemini") {
            pool = .gemini
        } else if poolHint.contains("claude") || poolHint.contains("gpt") || poolHint.contains("3p") {
            pool = .thirdParty
        } else {
            return nil
        }

        let cadenceHint = (window + " " + bucketID + " " + displayName).lowercased()
        if cadenceHint.contains("5h") || cadenceHint.contains("five") || cadenceHint.contains("session") {
            return SlotKey(pool: pool, cadence: .fiveHour)
        }
        if cadenceHint.contains("week") || cadenceHint.contains("7d") {
            return SlotKey(pool: pool, cadence: .weekly)
        }
        return nil
    }

    private static func isStatusOK(_ value: Any?) -> Bool {
        guard let value else { return true }
        if let int = value as? Int { return int == 0 }
        if let text = value as? String {
            let lowered = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return lowered.isEmpty || lowered == "0" || lowered == "ok" || lowered == "success"
        }
        return false
    }

    static func parseDate(_ value: Any?) -> Date? {
        let parsed: Date?
        if let text = value as? String {
            if let iso = AIUsageQuotaParser.date(text) {
                parsed = iso
            } else if let epoch = Double(text), epoch.isFinite {
                parsed = Date(timeIntervalSince1970: epoch)
            } else {
                parsed = nil
            }
        } else if let epoch = value as? Double, epoch.isFinite {
            parsed = Date(timeIntervalSince1970: epoch)
        } else if let epoch = value as? Int {
            parsed = Date(timeIntervalSince1970: Double(epoch))
        } else {
            parsed = nil
        }
        // Unset protobuf/Go timestamps come back as epoch 0 (1970-01-01) or year 0001; treat those as no reset date.
        guard let parsed, parsed.timeIntervalSince1970 > 86400 else { return nil }
        return parsed
    }

    private static func numberInt(_ value: Any?) -> Int {
        if let int = value as? Int { return int }
        if let double = value as? Double, double.isFinite { return Int(double) }
        if let text = value as? String { return Int(text) ?? Double(text).map(Int.init) ?? 0 }
        return 0
    }

    private static func numberDouble(_ value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let int = value as? Int { return Double(int) }
        if let text = value as? String { return Double(text) }
        return nil
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
