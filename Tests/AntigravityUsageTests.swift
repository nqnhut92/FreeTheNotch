import Foundation
import Testing

struct AntigravityUsageTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func processDiscoveryPrioritizesDesktopAppOverIDEAndIgnoresOtherProcesses() {
        let psOutput = """
              101 /usr/sbin/syslogd
              205 /Applications/Antigravity IDE.app/Contents/Resources/extensions/antigravity/bin/language_server_macos_arm --app_data_dir antigravity-ide --csrf_token=ide-tok
              310 /Applications/Antigravity.app/Contents/Resources/language_server_macos_arm --app_data_dir antigravity --csrf_token app-tok --https_server_port 0
            """
        let processes = AntigravityParser.discoverProcesses(from: psOutput)
        #expect(processes.map(\.pid) == [310, 205])
        #expect(processes[0].isDesktopApp)
        #expect(!processes[1].isDesktopApp)

        let geminiApp = AntigravityParser.classifyProcess(
            executablePath: "/Applications/Gemini.app/Contents/Resources/language_server_macos_arm",
            arguments: [
                "/Applications/Gemini.app/Contents/Resources/language_server_macos_arm",
                "--csrf_token", "tok", "--https_server_port", "0",
            ])
        #expect(geminiApp.isMatch && geminiApp.isDesktopApp)

        let ideWithSpace = AntigravityParser.classifyProcess(
            executablePath: "/Applications/Antigravity IDE.app/Contents/Resources/language_server_macos_arm",
            arguments: [
                "/Applications/Antigravity IDE.app/Contents/Resources/language_server_macos_arm",
                "--app_data_dir", "antigravity-ide", "--csrf_token", "tok",
            ])
        #expect(ideWithSpace.isMatch && !ideWithSpace.isDesktopApp)
    }

    @Test func procArgs2BufferDecodesArgumentsWithSpacesWithoutTruncation() throws {
        var data = Data()
        var argc = Int32(3).littleEndian
        withUnsafeBytes(of: &argc) { data.append(contentsOf: $0) }
        data.append(contentsOf: "/Applications/Antigravity.app/language_server_macos_arm".utf8)
        data.append(contentsOf: [0, 0, 0])
        for arg in ["/Applications/Antigravity IDE.app/language_server", "--csrf_token", "long-token-value"] {
            data.append(contentsOf: arg.utf8)
            data.append(0)
        }
        let parsed = try #require(AntigravityParser.parseProcArgs2Arguments(data))
        #expect(parsed == ["/Applications/Antigravity IDE.app/language_server", "--csrf_token", "long-token-value"])
    }

    @Test func commandAndLsofParsingSupportsBothFlagFormsAndZeroPortFallback() throws {
        let lsofOutput = """
            p310
            f12
            n127.0.0.1:51234
            f14
            n[::1]:51234
            f15
            n127.0.0.1:51235
            """
        let ports = AntigravityParser.parseListeningPorts(from: lsofOutput)
        #expect(ports == [51234, 51235])

        let desktop = try #require(
            AntigravityParser.parseCommand(
                "language_server_macos_arm --https_server_port 0 --csrf_token secret-1 --extension_server_port=51299",
                pid: 310, fallbackPorts: ports))
        #expect(desktop.csrfToken == "secret-1")
        #expect(desktop.ports == [51234, 51235, 51299])
        #expect(desktop.extensionPort == 51299)

        #expect(AntigravityParser.parseCommand("language_server_macos_arm --port 51234", pid: 1) == nil)
    }

    @Test func quotaSummaryParsesBothPoolsAndHandlesNestedAntigravity2RemainingShapes() throws {
        let json = """
            {
              "response": {
                "groups": [
                  {
                    "displayName": "Gemini Models",
                    "buckets": [
                      {
                        "bucketId": "gemini-weekly",
                        "remaining": { "remainingFraction": 0.61 },
                        "resetTime": "2027-01-21T00:00:00Z"
                      },
                      {
                        "bucketId": "gemini-5h",
                        "remaining": { "case": "remainingFraction", "value": 0.56 },
                        "resetTime": "2027-01-15T01:00:00.500Z"
                      },
                      {
                        "bucketId": "gemini-4-argon-weekly",
                        "displayName": "Gemini 4 Argon weekly",
                        "remainingFraction": 0.10
                      }
                    ]
                  },
                  {
                    "displayName": "Claude and GPT models",
                    "buckets": [
                      {
                        "bucketId": "3p-weekly",
                        "remainingFraction": 1.0
                      },
                      {
                        "bucketId": "3p-5h",
                        "remainingFraction": 0.75,
                        "resetTime": 1800003600
                      }
                    ]
                  }
                ]
              }
            }
            """
        let rows = try #require(AntigravityParser.parseQuotaSummary(Data(json.utf8)))
        #expect(rows.map(\.id) == ["gemini-5h", "gemini-weekly", "3p-5h", "3p-weekly"])
        #expect(rows.map(\.group) == ["Gemini", nil, "Claude/GPT", nil])
        #expect(rows.map(\.label) == ["Session", "Week", "Session", "Week"])
        #expect(abs(rows[0].limit.usedPercent - 44.0) < 0.001)
        // Exact gemini-weekly bucket must win over model-specific gemini-4-argon-weekly.
        #expect(abs(rows[1].limit.usedPercent - 39.0) < 0.001)
        #expect(abs(rows[2].limit.usedPercent - 25.0) < 0.001)
        #expect(rows[2].limit.resetsAt == Date(timeIntervalSince1970: 1_800_003_600))
        #expect(abs(rows[3].limit.usedPercent - 0.0) < 0.001)
    }

    @Test func weeklyOnlyStarterSummaryStillLabelsEachPoolAndSkipsDisabledBuckets() throws {
        let json = """
            {
              "groups": [
                {
                  "displayName": "Gemini Models",
                  "buckets": [
                    { "bucketId": "gemini-5h", "disabled": true, "remainingFraction": 0.0 },
                    { "bucketId": "gemini-weekly", "remainingFraction": 0.8 }
                  ]
                },
                {
                  "displayName": "Claude and GPT models",
                  "buckets": [
                    { "bucketId": "3p-weekly", "remainingFraction": 1.0 }
                  ]
                }
              ]
            }
            """
        let rows = try #require(AntigravityParser.parseQuotaSummary(Data(json.utf8)))
        #expect(rows.map(\.id) == ["gemini-weekly", "3p-weekly"])
        #expect(rows.map(\.group) == ["Gemini", "Claude/GPT"])
        #expect(rows.map(\.label) == ["Week", "Week"])
    }

    @Test func userStatusExtractsIdentityPricingMapAndTwoPoolFallback() throws {
        let json = """
            {
              "userStatus": {
                "name": "Nicholas",
                "email": "nick@example.com",
                "cascadeModelConfigData": {
                  "clientModelConfigs": [
                    {
                      "label": "Gemini 3 Pro",
                      "modelId": "gemini-3-pro",
                      "modelOrAlias": { "model": "MODEL_PLACEHOLDER_M1" },
                      "quotaInfo": { "remainingFraction": 0.7 }
                    },
                    {
                      "label": "Gemini Image",
                      "modelOrAlias": { "model": "MODEL_PLACEHOLDER_IMG" },
                      "quotaInfo": { "remainingFraction": 0.0 }
                    },
                    {
                      "label": "Claude Sonnet",
                      "modelId": "claude-sonnet-4-5",
                      "modelOrAlias": { "model": "MODEL_PLACEHOLDER_M2" },
                      "quotaInfo": { "remainingFraction": 0.4 }
                    }
                  ]
                }
              }
            }
            """
        let info = try #require(AntigravityParser.parseUserStatus(Data(json.utf8)))
        #expect(info.identity?.label == "Nicholas · nick@example.com")
        #expect(info.modelIDs["MODEL_PLACEHOLDER_M1"] == "gemini-3-pro")
        #expect(info.modelIDs["MODEL_PLACEHOLDER_M2"] == "claude-sonnet-4-5")
        #expect(info.fallbackRows.map(\.group) == ["Gemini", "Claude/GPT"])
        #expect(abs(info.fallbackRows[0].limit.usedPercent - 30.0) < 0.001)
        #expect(abs(info.fallbackRows[1].limit.usedPercent - 60.0) < 0.001)
    }

    @Test func trajectoryStepsDeduplicatePriceGoogleModelsAndRespectInjectedCalendar() throws {
        let stepsJSON = """
            {
              "steps": [
                {
                  "metadata": {
                    "createdAt": "2027-01-14T22:00:00Z",
                    "modelUsage": {
                      "messageId": "m-1",
                      "model": "MODEL_PLACEHOLDER_M1",
                      "inputTokens": 1000,
                      "cacheReadTokens": 400,
                      "outputTokens": 200
                    }
                  }
                },
                {
                  "metadata": {
                    "createdAt": "2027-01-14T22:00:00Z",
                    "modelUsage": {
                      "messageId": "m-1",
                      "model": "MODEL_PLACEHOLDER_M1",
                      "inputTokens": 1000,
                      "cacheReadTokens": 400,
                      "outputTokens": 200
                    }
                  }
                }
              ]
            }
            """
        let records = AntigravityParser.parseTrajectorySteps(
            Data(stepsJSON.utf8), modelIDs: ["MODEL_PLACEHOLDER_M1": "gemini-2.5-pro-high"])
        let priceJSON = """
            {
              "data": [
                {
                  "id": "google/gemini-2.5-pro",
                  "pricing": {
                    "prompt": "0.00000125",
                    "completion": "0.00001",
                    "input_cache_read": "0.00000031"
                  }
                }
              ]
            }
            """
        let pricing = try AIUsagePricing(data: Data(priceJSON.utf8))
        var vietnam = Calendar(identifier: .gregorian)
        vietnam.timeZone = TimeZone(secondsFromGMT: 7 * 3600) ?? .gmt
        // 2027-01-14T22:00:00Z is 2027-01-15 05:00 in GMT+7 (same local day as 2027-01-15T00:00:00Z = 07:00 GMT+7).
        let now = try #require(AIUsageQuotaParser.date("2027-01-15T00:00:00Z"))
        let totals = AntigravityParser.aggregateRecords(records, now: now, calendar: vietnam, pricing: pricing)
        #expect(totals.hasLogs)
        #expect(totals.today.inputTokens == 1000)
        #expect(totals.today.outputTokens == 200)
        #expect(!totals.today.hasUnpricedModel)
        // 600 * 1.25e-6 + 400 * 0.31e-6 + 200 * 10e-6 = 0.002874.
        #expect(abs(totals.today.estimatedCostUSD - 0.002874) < 1e-12)
        #expect(totals.week == totals.today)
    }

    @Test func clientReportsInstallInstructionWhenNoLocalServerOrCLIIsFound() async {
        let client = AntigravityClient(discoverServers: { [] }, runCLI: { .notInstalled })
        let snapshot = await client.snapshot(now: Self.now, calendar: .current, pricing: AIUsagePricing())
        #expect(snapshot.quotaRows.isEmpty)
        #expect(snapshot.quotaMessage == AIUsageError.antigravityInstallCLIInstruction)
        #expect(!snapshot.requiresConnection)
    }

    @Test func cliUsageReportParsesSnakeCaseTwoPoolQuotasAndRejectsFailedStatus() throws {
        let report = """
            {
              "status": "SUCCESS",
              "command": {
                "name": "usage",
                "data": {
                  "groups": [
                    {
                      "name": "Gemini Models",
                      "buckets": [
                        { "id": "gemini-weekly", "window": "weekly", "remaining_fraction": 0.61, "reset_time": "2027-01-21T00:00:00Z" },
                        { "id": "gemini-5h", "window": "5h", "remaining_fraction": 0.56, "reset_time": "2027-01-15T01:00:00Z" }
                      ]
                    },
                    {
                      "name": "Claude and GPT models",
                      "buckets": [
                        { "id": "3p-weekly", "window": "weekly", "remaining_fraction": 1.0 },
                        { "id": "3p-5h", "window": "5h", "remaining_fraction": 0.8 }
                      ]
                    }
                  ]
                }
              }
            }
            """
        let rows = try #require(AntigravityParser.parseCLIUsageReport(Data(report.utf8)))
        #expect(rows.map(\.id) == ["gemini-5h", "gemini-weekly", "3p-5h", "3p-weekly"])
        #expect(rows.map(\.group) == ["Gemini", nil, "Claude/GPT", nil])
        #expect(abs(rows[0].limit.usedPercent - 44.0) < 0.001)
        #expect(abs(rows[1].limit.usedPercent - 39.0) < 0.001)
        #expect(abs(rows[2].limit.usedPercent - 20.0) < 0.001)
        #expect(abs(rows[3].limit.usedPercent - 0.0) < 0.001)

        #expect(
            AntigravityParser.parseCLIUsageReport(
                Data(#"{"status":"ERROR","command":{"name":"usage","data":{"groups":[]}}}"#.utf8)) == nil)
        #expect(
            AntigravityParser.classifyCLIFailure(stderr: "You are not logged into Antigravity") == .signInRequired)
        #expect(
            AntigravityParser.classifyCLIFailure(
                stderr: "Eligibility check failed: account does not support Google ToS")
                == .ineligible)
        #expect(
            AntigravityParser.classifyCLIFailure(stderr: "Post https://usage.invalid: dial tcp: no such host")
                == .network)

        // Unset protobuf/Go timestamps (epoch 0 / year 0001) must decode as nil rather than 1 Jan 1970.
        #expect(AntigravityParser.parseDate("1970-01-01T00:00:00Z") == nil)
        #expect(AntigravityParser.parseDate("0001-01-01T00:00:00Z") == nil)
        #expect(AntigravityParser.parseDate(0) == nil)
        #expect(AntigravityParser.parseDate("0") == nil)
    }

    @Test func clientFallsBackToAgyCLIReportAndMapsSignInErrorsWithoutLeakingStderr() async {
        let json = """
            {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
              {"name":"Gemini Models","buckets":[{"id":"gemini-5h","remaining_fraction":0.7}]},
              {"name":"Claude and GPT models","buckets":[{"id":"3p-weekly","remaining_fraction":0.9}]}
            ]}}}
            """
        let okClient = AntigravityClient(
            discoverServers: { [] },
            runCLI: { .output(stdout: Data(json.utf8), stderr: "", exitCode: 0, timedOut: false) },
            loadIdentity: { AIUsageCredentials.Identity(name: nil, email: "user@example.com") })
        let ok = await okClient.snapshot(now: Self.now, calendar: .current, pricing: AIUsagePricing())
        #expect(ok.quotaMessage == nil)
        #expect(ok.identity?.email == "user@example.com")
        #expect(ok.quotaRows.map(\.id) == ["gemini-5h", "3p-weekly"])
        #expect(ok.logsMessage == "Quota via agy CLI")

        let signedOutClient = AntigravityClient(
            discoverServers: { [] },
            runCLI: {
                .output(
                    stdout: Data(), stderr: "private-url https://secret.invalid: You are not logged into Antigravity",
                    exitCode: 1, timedOut: false)
            },
            loadIdentity: { nil })
        let signedOut = await signedOutClient.snapshot(now: Self.now, calendar: .current, pricing: AIUsagePricing())
        #expect(signedOut.quotaMessage == AIUsageError.antigravitySignInCLIInstruction)
        #expect(signedOut.quotaMessage?.contains("secret.invalid") == false)

        #expect(
            AntigravityParser.parseAppStorageIdentity(
                Data(#"{"agy.onboarding.lastLoginUsername":"dev@example.com"}"#.utf8))?.email == "dev@example.com")
        #expect(
            AntigravityParser.parseAppStorageIdentity(Data(#"{"agy.onboarding.lastLoginUsername":""}"#.utf8)) == nil)
    }

    @Test func quotaReadGivesAgyAnEmptyConfigFolderThatIsRemovedAfterwards() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Stands in for `agy` and reports the arguments it was started with.
        let fake = root.appendingPathComponent("agy")
        try "#!/bin/sh\nprintf '%s\\n' \"$@\"\n".write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)

        guard
            case .output(let stdout, _, let exitCode, _) = await AntigravityClient.runCLIUsageReport(binary: fake.path)
        else {
            Issue.record("The fake agy did not run")
            return
        }
        #expect(exitCode == 0)
        let arguments = String(decoding: stdout, as: UTF8.self).split(separator: "\n").map(String.init)
        #expect(arguments.starts(with: ["-p", "/usage", "--output-format", "json"]))

        let flag = "--gemini_dir="
        let path = try #require(arguments.first { $0.hasPrefix(flag) }).dropFirst(flag.count)
        let configDirectory = URL(fileURLWithPath: String(path))
        let workDirectory = configDirectory.deletingLastPathComponent()
        #expect(configDirectory.lastPathComponent == "gemini")
        #expect(workDirectory.lastPathComponent.hasPrefix("ftn-agy-"))
        #expect(!FileManager.default.fileExists(atPath: workDirectory.path))
    }

    @Test func agyWithoutTheConfigFolderFlagAsksForAnUpdateInsteadOfReportingANetworkError() async {
        // The usage text printed after the first line mentions a timeout and a connection.
        let stderr = """
            flags provided but not defined: -gemini_dir
            Usage of antigravity:
              --print-timeout     Optional time limit for print mode
              --remote-control    Create a remote connection for the CLI session
            """
        #expect(AntigravityParser.classifyCLIFailure(stderr: stderr) == .unsupportedCLI)

        let client = AntigravityClient(
            discoverServers: { [] },
            runCLI: { .output(stdout: Data(), stderr: stderr, exitCode: 2, timedOut: false) },
            loadIdentity: { nil })
        let snapshot = await client.snapshot(now: Self.now, calendar: .current, pricing: AIUsagePricing())
        #expect(snapshot.quotaRows.isEmpty)
        #expect(snapshot.quotaMessage == AIUsageError.antigravityUpdateCLIInstruction)
    }

    @Test func cliBinaryResolutionRespectsExplicitOverrideAndKnownLocations() {
        #expect(
            AntigravityClient.resolveCLIBinary(
                environment: ["ANTIGRAVITY_CLI_PATH": "/custom/agy"],
                isExecutable: { $0 == "/custom/agy" }) == "/custom/agy")
        #expect(
            AntigravityClient.resolveCLIBinary(
                environment: ["ANTIGRAVITY_CLI_PATH": "/missing/agy"],
                isExecutable: { $0 == "/opt/homebrew/bin/agy" }) == nil)
        #expect(
            AntigravityClient.resolveCLIBinary(
                environment: [:],
                isExecutable: { $0 == "/opt/homebrew/bin/agy" }) == "/opt/homebrew/bin/agy")
    }

    @Test func localTranscriptAggregatesDisjointInputAndCacheTokensWithOpenRouterPricing() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let logDir = root.appendingPathComponent("conv-1/.system_generated/logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let transcript = logDir.appendingPathComponent("transcript.jsonl")
        let line =
            #"{"step_index":12,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2027-01-14T22:00:00Z","model":"gemini-4-hydrogen-tiered-high","input_tokens":1000,"cache_read_tokens":4000,"output_tokens":200}"#
        // Follow-up response omitting `model` inherits the previous step's model in the same transcript.
        let followUp =
            #"{"step_index":13,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2027-01-14T22:01:00Z","input_tokens":1000,"cache_read_tokens":4000,"output_tokens":200}"#
        // Duplicate step_index in the same file must count once.
        try Data((line + "\n" + line + "\n" + followUp).utf8).write(to: transcript)

        let priceJSON =
            #"{"data":[{"id":"google/gemini-4-hydrogen","pricing":{"prompt":"0.00000125","completion":"0.00001","input_cache_read":"0.00000031"}}]}"#
        let pricing = try AIUsagePricing(data: Data(priceJSON.utf8))
        var vietnam = Calendar(identifier: .gregorian)
        vietnam.timeZone = TimeZone(secondsFromGMT: 7 * 3600) ?? .gmt
        let now = try #require(AIUsageQuotaParser.date("2027-01-15T00:00:00Z"))
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: transcript.path)

        let files = AIUsageDirectories.antigravityTranscripts(under: root)
        #expect(files.count == 1)
        let snapshot = try AIUsageLogParser.aggregate(files: files, now: now, calendar: vietnam, pricing: pricing)
        #expect(snapshot.hasLocalLogs)
        #expect(snapshot.today.inputTokens == 10_000)
        #expect(snapshot.today.outputTokens == 400)
        #expect(!snapshot.today.hasUnpricedModel)
        // 2 × (1000 * 1.25e-6 + 4000 * 0.31e-6 + 200 * 10e-6) = 0.00898.
        #expect(abs(snapshot.today.estimatedCostUSD - 0.00898) < 1e-12)
        #expect(snapshot.week == snapshot.today)
    }

    @Test func clientFetchesQuotaIdentityHistoryAndCachesUnchangedConversations() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AntigravityFixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        AntigravityFixtureProtocol.resetStepFetchCount()

        let discovery = AntigravityParser.ServerDiscovery(
            pid: 42, ports: [54321], csrfToken: "fixture-csrf", extensionPort: nil, extensionCSRFToken: nil,
            isDesktopApp: true)
        let client = AntigravityClient(session: session, discoverServers: { [discovery] })

        let now = try #require(AIUsageQuotaParser.date("2027-01-15T12:00:00Z"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt

        let first = await client.snapshot(now: now, calendar: calendar, pricing: AIUsagePricing())
        #expect(first.quotaMessage == nil)
        #expect(first.identity?.email == "dev@example.com")
        #expect(first.quotaRows.map(\.id) == ["gemini-5h", "gemini-weekly", "3p-5h", "3p-weekly"])
        #expect(first.hasLocalLogs)
        #expect(first.today.totalTokens == 300)
        #expect(AntigravityFixtureProtocol.stepFetchCount() == 1)

        // Second refresh with the same trajectory lastModifiedTime and stepCount reuses cached steps.
        let second = await client.snapshot(
            now: now.addingTimeInterval(60), calendar: calendar, pricing: AIUsagePricing())
        #expect(second.today.totalTokens == 300)
        #expect(AntigravityFixtureProtocol.stepFetchCount() == 1)
    }
}

private final class AntigravityFixtureProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var stepsFetched = 0

    static func resetStepFetchCount() { lock.withLock { stepsFetched = 0 } }
    static func stepFetchCount() -> Int { lock.withLock { stepsFetched } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        #expect(request.value(forHTTPHeaderField: "x-codeium-csrf-token") == "fixture-csrf")
        #expect(request.value(forHTTPHeaderField: "Connect-Protocol-Version") == "1")

        let method = url.lastPathComponent
        let body: String
        switch method {
        case "RetrieveUserQuotaSummary":
            body = """
                {
                  "response": {
                    "groups": [
                      {
                        "displayName": "Gemini Models",
                        "buckets": [
                          { "bucketId": "gemini-5h", "remaining": { "remainingFraction": 0.5 } },
                          { "bucketId": "gemini-weekly", "remaining": { "remainingFraction": 0.6 } }
                        ]
                      },
                      {
                        "displayName": "Claude and GPT models",
                        "buckets": [
                          { "bucketId": "3p-5h", "remainingFraction": 1.0 },
                          { "bucketId": "3p-weekly", "remainingFraction": 0.9 }
                        ]
                      }
                    ]
                  }
                }
                """
        case "GetUserStatus":
            body = #"{"userStatus":{"email":"dev@example.com","cascadeModelConfigData":{"clientModelConfigs":[]}}}"#
        case "GetAllCascadeTrajectories":
            body = """
                {
                  "trajectorySummaries": {
                    "conv-1": { "lastModifiedTime": "2027-01-15T11:30:00Z", "stepCount": 2 }
                  }
                }
                """
        case "GetCascadeTrajectorySteps":
            Self.lock.withLock { Self.stepsFetched += 1 }
            body = """
                {
                  "steps": [
                    {
                      "metadata": {
                        "createdAt": "2027-01-15T11:20:00Z",
                        "modelUsage": {
                          "messageId": "msg-1",
                          "model": "gemini-2.5-pro",
                          "inputTokens": 200,
                          "outputTokens": 100
                        }
                      }
                    }
                  ]
                }
                """
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
