import Foundation

/// Provider profile directories shared by quota accounting and session activity readers.
struct AIUsageDirectories: Sendable {
    let codex: URL
    let claude: URL
    let antigravity: URL

    init(home: URL, environment: [String: String]) {
        codex = environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".codex")
        claude =
            environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".claude")
        let geminiHome =
            environment["GEMINI_CLI_HOME"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".gemini")
        antigravity = geminiHome.appendingPathComponent("antigravity")
    }

    var logRoots: [AIUsageProvider: URL] {
        [
            .codex: codex.appendingPathComponent("sessions"),
            .claude: claude.appendingPathComponent("projects"),
            .antigravity: antigravity.appendingPathComponent("brain"),
        ]
    }

    var claudeSessions: URL { claude.appendingPathComponent("sessions") }

    /// Returns `<brain>/<conversation-id>/.system_generated/logs/transcript.jsonl` files without recursing into
    /// artifacts or scratch folders.
    static func antigravityTranscripts(under brainRoot: URL) -> [URL] {
        guard
            let folders = try? FileManager.default.contentsOfDirectory(
                at: brainRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        else { return [] }
        return folders.compactMap { folder in
            let transcript =
                folder
                .appendingPathComponent(".system_generated", isDirectory: true)
                .appendingPathComponent("logs", isDirectory: true)
                .appendingPathComponent("transcript.jsonl")
            return FileManager.default.fileExists(atPath: transcript.path) ? transcript : nil
        }
    }

    /// Extracts `<conversation-id>` from `<brain>/<conversation-id>/.system_generated/logs/transcript.jsonl`.
    static func antigravityConversationID(for transcriptURL: URL) -> String {
        let folder =
            transcriptURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .lastPathComponent
        return folder.isEmpty ? transcriptURL.deletingPathExtension().lastPathComponent : folder
    }
}
