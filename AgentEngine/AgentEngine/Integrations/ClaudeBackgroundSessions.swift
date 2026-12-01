import Foundation

/// Claude's local session registry reports activity before the first tool hook of a turn.
nonisolated enum ClaudeBackgroundSessions {
    struct Report: Equatable, Sendable {
        let processID: Int32
        let sessionID: String
        let parentSessionID: String?
        let workingDirectory: String
        let createdAt: Date
        let statusUpdatedAt: Date
        let isWorking: Bool
    }

    private struct Record: Decodable {
        let pid: Int32
        let sessionId: UUID
        let cwd: String
        let kind: String
        let status: String
        let startedAt: Double
        let statusUpdatedAt: Double?
    }

    static func read(directory: URL = defaultDirectory,
                     isRunning: (Int32) -> Bool = { TerminalDetector.isAgentRunning(processID: $0, providerID: .claude) },
                     parentSessionID: (Int32) -> String? = TerminalDetector.resumedSessionID) -> [Report] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys),
                                                                 options: [.skipsHiddenFiles])) ?? []
        let decoder = JSONDecoder()
        return files.compactMap { file in
            guard file.pathExtension == "json",
                  let pid = Int32(file.deletingPathExtension().lastPathComponent), pid > 1,
                  let attributes = try? file.resourceValues(forKeys: keys), attributes.isRegularFile == true,
                  let size = attributes.fileSize, size <= 16_384,
                  let data = try? Data(contentsOf: file), data.count <= 16_384,
                  let record = try? decoder.decode(Record.self, from: data),
                  record.kind == "bg", record.pid == pid, record.cwd.hasPrefix("/"),
                  isRunning(pid)
            else { return nil }
            return Report(processID: pid, sessionID: record.sessionId.uuidString.lowercased(),
                          parentSessionID: parentSessionID(pid), workingDirectory: record.cwd,
                          createdAt: Date(timeIntervalSince1970: record.startedAt / 1_000),
                          statusUpdatedAt: Date(timeIntervalSince1970: (record.statusUpdatedAt ?? record.startedAt) / 1_000),
                          isWorking: record.status == "busy")
        }
        .sorted { $0.createdAt < $1.createdAt }
    }

    static var defaultDirectory: URL {
        let override = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
        let config = override.flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
        return config.appendingPathComponent("sessions", isDirectory: true)
    }
}
