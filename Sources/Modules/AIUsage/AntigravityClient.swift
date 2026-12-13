// Adapted from Atoll (GPL-3.0-or-later): managers/LLMUsage/AntigravityUsageProvider.swift.
// Local language-server discovery, Darwin process/socket enumeration and Connect-RPC endpoint fallback
// also follow CodexBar (MIT): AntigravityStatusProbe.swift and DarwinProcessEnumerator.swift.

import Darwin
import Foundation
import os

/// Reads Antigravity quota from a local language server when a CSRF token is available,
/// otherwise via the official `agy -p /usage --output-format json` CLI command.
actor AntigravityClient {
    typealias ServerDiscoverer = @Sendable () async -> [AntigravityParser.ServerDiscovery]
    typealias CLIRunner = @Sendable () async -> CLIReportOutcome
    typealias IdentityLoader = @Sendable () -> AIUsageCredentials.Identity?

    enum CLIReportOutcome: Sendable {
        case notInstalled
        case output(stdout: Data, stderr: String, exitCode: Int32, timedOut: Bool)
    }

    private struct Endpoint: Sendable {
        let scheme: String
        let port: Int
        let csrfToken: String
    }

    private struct CachedTrajectory {
        let lastModified: Date?
        let stepCount: Int
        let records: [AIUsageLogParser.Record]
    }

    private let session: URLSession
    private let discoverServers: ServerDiscoverer
    private let runCLI: CLIRunner
    private let loadIdentity: IdentityLoader
    private var trajectoryCache: [String: CachedTrajectory] = [:]
    private var cachedModelIDs: [String: String] = [:]

    private static let rpcTimeout: TimeInterval = 3
    private static let cliPrintTimeout: TimeInterval = 35
    private static let cliMaxOutputBytes = 1024 * 1024
    private static let cliTerminationGrace: TimeInterval = 2
    private static let historyBudgetSeconds: TimeInterval = 8
    private static let stepPageSize = 50
    private static let historyWindow: TimeInterval = 7 * 86400
    private static let processListPadding = 32
    private static let descriptorListPadding = 8
    /// macOS `kern.argmax` is 1 MiB (1,048,576 bytes); keep headroom above it for `KERN_PROCARGS2`.
    private static let maxProcArgsBytes = 4 * 1024 * 1024

    init(
        session: URLSession? = nil,
        discoverServers: @escaping ServerDiscoverer = { await AntigravityClient.liveDiscoverServers() },
        runCLI: @escaping CLIRunner = { await AntigravityClient.liveRunCLIUsageReport() },
        loadIdentity: @escaping IdentityLoader = { AntigravityClient.liveLoadAppStorageIdentity() }
    ) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = Self.rpcTimeout
            self.session = URLSession(
                configuration: configuration, delegate: LocalhostTrustDelegate(), delegateQueue: nil)
        }
        self.discoverServers = discoverServers
        self.runCLI = runCLI
        self.loadIdentity = loadIdentity
    }

    func snapshot(now: Date, calendar: Calendar, pricing: AIUsagePricing) async -> AIUsageSnapshot {
        var result = AIUsageSnapshot()
        result.updatedAt = now

        let discoveries = await discoverServers()
        if !discoveries.isEmpty, let matched = await fetchQuota(from: discoveries) {
            Logger.modules.info(
                "[FreeTheNotch] Antigravity: loaded \(matched.rows.count, privacy: .public) quota row(s) via local RPC"
            )
            result.customQuotaRows = matched.rows
            var statusInfo = matched.statusInfo
            if statusInfo == nil, let statusData = await callRPC(matched.endpoint, method: "GetUserStatus") {
                statusInfo = AntigravityParser.parseUserStatus(statusData)
            }
            result.identity = statusInfo?.identity

            let modelIDs = statusInfo?.modelIDs ?? [:]
            if let totals = await fetchTokenTotals(
                endpoint: matched.endpoint, modelIDs: modelIDs, now: now, calendar: calendar, pricing: pricing)
            {
                result.today = totals.today
                result.week = totals.week
                result.hasLocalLogs = totals.hasLogs
                if !totals.hasLogs { result.logsMessage = "No local usage logs" }
            } else {
                result.logsMessage = "No local usage logs"
            }
            return result
        }

        return await snapshotFromCLI(now: now)
    }

    // MARK: - Official agy CLI print mode

    private func snapshotFromCLI(now: Date) async -> AIUsageSnapshot {
        var result = AIUsageSnapshot()
        result.updatedAt = now

        switch await runCLI() {
        case .notInstalled:
            result.quotaMessage = AIUsageError.antigravityInstallCLIInstruction
            result.logsMessage = "No local usage logs"
        case .output(let stdout, let stderr, let exitCode, let timedOut):
            if timedOut {
                Logger.modules.error("[FreeTheNotch] Antigravity: agy usage report timed out")
                result.quotaMessage = AIUsageError.network.localizedDescription
                result.logsMessage = "No local usage logs"
            } else if exitCode != 0 {
                let failure = AntigravityParser.classifyCLIFailure(stderr: stderr)
                Logger.modules.error(
                    "[FreeTheNotch] Antigravity: agy exited with code \(exitCode, privacy: .public)"
                )
                switch failure {
                case .signInRequired: result.quotaMessage = AIUsageError.antigravitySignInCLIInstruction
                case .ineligible: result.quotaMessage = AIUsageError.antigravityIneligibleInstruction
                case .network: result.quotaMessage = AIUsageError.network.localizedDescription
                case .unsupportedCLI: result.quotaMessage = AIUsageError.antigravityUpdateCLIInstruction
                case .failed: result.quotaMessage = AIUsageError.unavailable.localizedDescription
                }
                result.logsMessage = "No local usage logs"
            } else if let rows = AntigravityParser.parseCLIUsageReport(stdout) {
                Logger.modules.info(
                    "[FreeTheNotch] Antigravity: loaded \(rows.count, privacy: .public) quota row(s) via agy CLI"
                )
                result.customQuotaRows = rows
                result.identity = loadIdentity()
                result.logsMessage = "Quota via agy CLI"
            } else {
                Logger.modules.error("[FreeTheNotch] Antigravity: agy usage report JSON could not be parsed")
                result.quotaMessage = AIUsageError.invalidResponse.localizedDescription
                result.logsMessage = "No local usage logs"
            }
        }
        return result
    }

    static func resolveCLIBinary(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> String? {
        if let explicit = environment["ANTIGRAVITY_CLI_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
            !explicit.isEmpty
        {
            return isExecutable(explicit) ? explicit : nil
        }

        var candidates: [String] = []
        if let path = environment["PATH"] {
            for directory in path.split(separator: ":") where !directory.isEmpty {
                candidates.append(URL(fileURLWithPath: String(directory)).appendingPathComponent("agy").path)
            }
        }
        candidates.append(contentsOf: [
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            home.appendingPathComponent(".local/bin/agy").path,
            "/Applications/Antigravity.app/Contents/Resources/bin/agy",
            "/Applications/Gemini.app/Contents/Resources/bin/agy",
            home.appendingPathComponent("Applications/Antigravity.app/Contents/Resources/bin/agy").path,
            home.appendingPathComponent("Applications/Gemini.app/Contents/Resources/bin/agy").path,
        ])
        for candidate in candidates where isExecutable(candidate) { return candidate }
        return nil
    }

    private static func liveLoadAppStorageIdentity() -> AIUsageCredentials.Identity? {
        let storage = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Antigravity/app_storage.json")
        guard let data = try? Data(contentsOf: storage) else { return nil }
        return AntigravityParser.parseAppStorageIdentity(data)
    }

    /// Arguments for a quota read. `agy` connects every MCP server configured under `~/.gemini` as it starts and
    /// has no option to skip that, so the read gets an empty config folder of its own. `--gemini_dir` is missing
    /// from `agy --help`; a build without it exits on the unknown flag before connecting anywhere. Never retry
    /// without it.
    private static func usageReportArguments(workDirectory: URL) -> [String] {
        let configDirectory = workDirectory.appendingPathComponent("gemini", isDirectory: true)
        return [
            "-p", "/usage", "--output-format", "json", "--print-timeout", "30s",
            "--gemini_dir=\(configDirectory.path)",
        ]
    }

    private static func liveRunCLIUsageReport() async -> CLIReportOutcome {
        await runCLIUsageReport(binary: resolveCLIBinary())
    }

    static func runCLIUsageReport(binary: String?) async -> CLIReportOutcome {
        await Task.detached(priority: .utility) { runCLIUsageReportSync(binary: binary) }.value
    }

    private static func runCLIUsageReportSync(binary: String?) -> CLIReportOutcome {
        guard let binary else { return .notInstalled }

        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ftn-agy-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: tempDirectory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        } catch {
            return .output(stdout: Data(), stderr: "", exitCode: -1, timedOut: false)
        }
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        // Block browser launches (`open` / `xdg-open` / `BROWSER`) so a signed-out background refresh never pops
        // open an OAuth window on its own.
        let stubScript = "#!/bin/sh\nexit 1\n"
        for name in ["open", "xdg-open"] {
            let stub = tempDirectory.appendingPathComponent(name)
            try? stubScript.write(to: stub, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        }

        var environment = ProcessInfo.processInfo.environment
        environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        let basePath = environment["PATH"] ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        environment["PATH"] = tempDirectory.path + ":" + basePath
        environment["BROWSER"] = tempDirectory.appendingPathComponent("open").path

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = usageReportArguments(workDirectory: tempDirectory)
        process.environment = environment
        process.currentDirectoryURL = tempDirectory

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do { try process.run() } catch {
            return .output(stdout: Data(), stderr: "", exitCode: -1, timedOut: false)
        }

        let timedOut = TimedOutBox()
        let watchdog = DispatchWorkItem {
            guard process.isRunning else { return }
            timedOut.set()
            process.terminate()
            let pid = process.processIdentifier
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + cliTerminationGrace) {
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + cliPrintTimeout, execute: watchdog)

        let stderrBox = DataBox()
        let stderrReader = DispatchGroup()
        stderrReader.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrBox.set(readBounded(stderrPipe.fileHandleForReading, limit: 64 * 1024))
            stderrReader.leave()
        }

        let stdoutData = readBounded(stdoutPipe.fileHandleForReading, limit: cliMaxOutputBytes)
        stderrReader.wait()
        process.waitUntilExit()
        watchdog.cancel()

        let stderrText = String(decoding: stderrBox.get(), as: UTF8.self)
        return .output(
            stdout: stdoutData, stderr: stderrText, exitCode: process.terminationStatus, timedOut: timedOut.isSet)
    }

    private static func readBounded(_ handle: FileHandle, limit: Int) -> Data {
        var collected = Data()
        while collected.count < limit {
            guard let chunk = try? handle.read(upToCount: min(64 * 1024, limit - collected.count)), !chunk.isEmpty
            else { break }
            collected.append(chunk)
        }
        return collected
    }

    // MARK: - Quota probing

    private struct MatchedQuota {
        let endpoint: Endpoint
        let rows: [AIUsageSnapshot.QuotaRow]
        let statusInfo: AntigravityParser.UserStatusInfo?
    }

    private func fetchQuota(from discoveries: [AntigravityParser.ServerDiscovery]) async -> MatchedQuota? {
        var fallback: MatchedQuota?

        for discovery in discoveries {
            for endpoint in candidateEndpoints(for: discovery) {
                if let data = await callRPC(endpoint, method: "RetrieveUserQuotaSummary"),
                    let rows = AntigravityParser.parseQuotaSummary(data)
                {
                    return MatchedQuota(endpoint: endpoint, rows: rows, statusInfo: nil)
                }
                if fallback == nil, let data = await callRPC(endpoint, method: "GetUserStatus"),
                    let statusInfo = AntigravityParser.parseUserStatus(data), !statusInfo.fallbackRows.isEmpty
                {
                    fallback = MatchedQuota(
                        endpoint: endpoint, rows: statusInfo.fallbackRows, statusInfo: statusInfo)
                } else if fallback == nil, let data = await callRPC(endpoint, method: "GetCommandModelConfigs"),
                    let rows = AntigravityParser.parseCommandModelConfigs(data)
                {
                    fallback = MatchedQuota(endpoint: endpoint, rows: rows, statusInfo: nil)
                }
            }
        }
        return fallback
    }

    private func candidateEndpoints(for discovery: AntigravityParser.ServerDiscovery) -> [Endpoint] {
        var endpoints: [Endpoint] = []
        for port in discovery.ports {
            endpoints.append(Endpoint(scheme: "https", port: port, csrfToken: discovery.csrfToken))
        }
        for port in discovery.ports {
            endpoints.append(Endpoint(scheme: "http", port: port, csrfToken: discovery.csrfToken))
        }
        if let extensionPort = discovery.extensionPort {
            let token = discovery.extensionCSRFToken ?? discovery.csrfToken
            let httpExtension = Endpoint(scheme: "http", port: extensionPort, csrfToken: token)
            if !endpoints.contains(where: {
                $0.scheme == httpExtension.scheme && $0.port == httpExtension.port
                    && $0.csrfToken == httpExtension.csrfToken
            }) {
                endpoints.append(httpExtension)
            }
        }
        return endpoints
    }

    // MARK: - Cached 7-day token totals

    private func fetchTokenTotals(
        endpoint: Endpoint, modelIDs: [String: String], now: Date, calendar: Calendar, pricing: AIUsagePricing
    ) async -> (today: AIUsageTotals, week: AIUsageTotals, hasLogs: Bool)? {
        guard let listData = await callRPC(endpoint, method: "GetAllCascadeTrajectories"),
            let summaries = AntigravityParser.parseTrajectorySummaries(listData)
        else { return nil }

        if modelIDs != cachedModelIDs {
            // Re-parse steps only if new placeholder-to-modelId entries appeared so prices stay accurate.
            if !modelIDs.isEmpty { trajectoryCache.removeAll() }
            cachedModelIDs = modelIDs
        }

        let weekStart = now.addingTimeInterval(-Self.historyWindow)
        let deadline = Date().addingTimeInterval(Self.historyBudgetSeconds)
        var retainedIDs = Set<String>()
        var allRecords: [AIUsageLogParser.Record] = []

        for summary in summaries {
            if let modified = summary.lastModified, modified < weekStart { continue }
            guard summary.stepCount > 0 else { continue }
            retainedIDs.insert(summary.cascadeID)

            if let cached = trajectoryCache[summary.cascadeID],
                cached.lastModified == summary.lastModified,
                cached.stepCount == summary.stepCount
            {
                allRecords.append(contentsOf: cached.records)
                continue
            }

            if Date() >= deadline {
                if let cached = trajectoryCache[summary.cascadeID] { allRecords.append(contentsOf: cached.records) }
                continue
            }

            var records: [AIUsageLogParser.Record]
            var start: Int
            if let cached = trajectoryCache[summary.cascadeID], summary.stepCount > cached.stepCount {
                records = cached.records
                start = cached.stepCount
            } else {
                records = []
                start = 0
            }

            var completed = true
            while start < summary.stepCount {
                if Date() >= deadline {
                    completed = false
                    break
                }
                let end = min(start + Self.stepPageSize, summary.stepCount)
                let params: [String: Any] = [
                    "cascadeId": summary.cascadeID, "startIndex": start, "endIndex": end,
                ]
                guard let stepData = await callRPC(endpoint, method: "GetCascadeTrajectorySteps", params: params) else {
                    completed = false
                    break
                }
                let page = AntigravityParser.parseTrajectorySteps(stepData, modelIDs: modelIDs)
                records.append(contentsOf: page)
                start = end
            }

            if completed {
                trajectoryCache[summary.cascadeID] = CachedTrajectory(
                    lastModified: summary.lastModified, stepCount: summary.stepCount, records: records)
            }
            allRecords.append(contentsOf: records)
        }

        trajectoryCache = trajectoryCache.filter { retainedIDs.contains($0.key) }
        return AntigravityParser.aggregateRecords(allRecords, now: now, calendar: calendar, pricing: pricing)
    }

    // MARK: - Connect-RPC transport

    private func callRPC(_ endpoint: Endpoint, method: String, params: [String: Any] = [:]) async -> Data? {
        guard
            let url = URL(
                string:
                    "\(endpoint.scheme)://127.0.0.1:\(endpoint.port)/exa.language_server_pb.LanguageServerService/\(method)"
            )
        else { return nil }

        var payload: [String: Any] = [
            "metadata": [
                "ideName": "antigravity",
                "extensionName": "antigravity",
                "ideVersion": "unknown",
                "locale": "en",
            ]
        ]
        for (key, value) in params { payload[key] = value }
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = Self.rpcTimeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue(endpoint.csrfToken, forHTTPHeaderField: "x-codeium-csrf-token")
        request.httpBody = body

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            return data
        } catch {
            Logger.modules.debug(
                "[FreeTheNotch] Antigravity RPC \(method, privacy: .public) failed on \(endpoint.scheme, privacy: .public):\(endpoint.port, privacy: .public)"
            )
            return nil
        }
    }

    // MARK: - Live process & socket discovery (Darwin kernel APIs, no ps/lsof subprocesses)

    private static func liveDiscoverServers() async -> [AntigravityParser.ServerDiscovery] {
        await Task.detached(priority: .utility) {
            var discoveries: [AntigravityParser.ServerDiscovery] = []
            for pid in allPIDs() {
                guard let path = executablePath(pid: pid),
                    AntigravityParser.isCandidateExecutablePath(path),
                    let arguments = processArguments(pid: pid)
                else { continue }
                let classification = AntigravityParser.classifyProcess(executablePath: path, arguments: arguments)
                guard classification.isMatch else { continue }
                let ports = listeningTCPPorts(pid: pid)
                if let discovery = AntigravityParser.parseArguments(
                    arguments, pid: pid, isDesktopApp: classification.isDesktopApp, fallbackPorts: ports)
                {
                    discoveries.append(discovery)
                }
            }
            return discoveries.sorted { lhs, rhs in
                if lhs.isDesktopApp != rhs.isDesktopApp { return lhs.isDesktopApp }
                return lhs.pid < rhs.pid
            }
        }.value
    }

    private static func allPIDs() -> [Int32] {
        let capacity = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard capacity > 0 else { return [] }
        let stride = MemoryLayout<Int32>.stride
        var pids = [Int32](repeating: 0, count: Int(capacity) / stride + processListPadding)
        let bytes = pids.withUnsafeMutableBytes {
            proc_listpids(UInt32(PROC_ALL_PIDS), 0, $0.baseAddress, Int32($0.count))
        }
        guard bytes > 0 else { return [] }
        return Array(pids.prefix(Int(bytes) / stride)).filter { $0 > 0 }
    }

    private static func executablePath(pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let count = buffer.withUnsafeMutableBytes {
            proc_pidpath(pid, $0.baseAddress, UInt32($0.count))
        }
        guard count > 0 else { return nil }
        return buffer.withUnsafeBytes { raw in
            let bytes = raw.prefix(Int(count)).prefix { $0 != 0 }
            guard !bytes.isEmpty else { return nil }
            return String(bytes: bytes, encoding: .utf8)
        }
    }

    private static func processArguments(pid: Int32) -> [String]? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var byteCount = 0
        guard sysctl(&mib, u_int(mib.count), nil, &byteCount, nil, 0) == 0,
            byteCount >= MemoryLayout<Int32>.size,
            byteCount <= maxProcArgsBytes
        else { return nil }

        var data = Data(count: byteCount)
        let status = data.withUnsafeMutableBytes {
            sysctl(&mib, u_int(mib.count), $0.baseAddress, &byteCount, nil, 0)
        }
        guard status == 0 else { return nil }
        if byteCount < data.count { data.removeSubrange(byteCount..<data.count) }
        return AntigravityParser.parseProcArgs2Arguments(data)
    }

    private static func listeningTCPPorts(pid: Int32) -> [Int] {
        let required = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard required > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var descriptors = [proc_fdinfo](
            repeating: proc_fdinfo(), count: Int(required) / stride + descriptorListPadding)
        let actual = descriptors.withUnsafeMutableBytes {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
        }
        guard actual > 0 else { return [] }

        var ports: Set<Int> = []
        for descriptor in descriptors.prefix(Int(actual) / stride)
        where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                info.psi.soi_kind == SOCKINFO_TCP,
                info.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN
            else { continue }
            let networkPort = UInt16(truncatingIfNeeded: info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport)
            let hostPort = Int(UInt16(bigEndian: networkPort))
            if hostPort > 0 { ports.insert(hostPort) }
        }
        return ports.sorted()
    }
}

/// Trusts Antigravity's self-signed TLS certificate strictly on loopback (`127.0.0.1` / `localhost`).
private final class LocalhostTrustDelegate: NSObject, URLSessionDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
            space.host == "127.0.0.1" || space.host == "localhost",
            let trust = space.serverTrust
        else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

private final class TimedOutBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Data()
    func get() -> Data { lock.withLock { value } }
    func set(_ data: Data) { lock.withLock { value = data } }
}
