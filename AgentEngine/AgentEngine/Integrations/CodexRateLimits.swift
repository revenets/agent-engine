import Darwin
import Foundation

/// Codex doesn't pass plan limits to hooks, but its app server answers `account/rateLimits/read`.
/// Only the windows' numbers are read from the reply.
nonisolated enum CodexRateLimits {
    static let reportSessionID = "account-limits"
    static let executablePathKey = "codex.limits.executablePath"
    private static let timeout: TimeInterval = 10

    /// Resolves the executable selected in Settings or installed at a standard location.
    static func executable(configuredPath: String?,
                           home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        if let configuredPath, !configuredPath.isEmpty {
            return executableFile(at: configuredPath)
        }
        for path in [home.appendingPathComponent(".local/bin/codex").path, "/opt/homebrew/bin/codex", "/usr/local/bin/codex"] {
            if let executable = executableFile(at: path) { return executable }
        }
        return nil
    }

    static func executableFile(at path: String) -> URL? {
        guard path.hasPrefix("/") else { return nil }
        let url = URL(fileURLWithPath: path)
        let target = url.resolvingSymlinksInPath()
        guard (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isExecutableFile(atPath: path)
        else { return nil }
        return url
    }

    /// Starts a private `codex app-server`, asks for the limits and stops it. Blocks for up to `timeout`.
    static func read(executable: URL) -> SessionUsage? {
        let process = Process()
        process.executableURL = executable
        process.arguments = ["app-server"]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let writer = input.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1,
              (try? process.run()) != nil
        else { return nil }
        defer {
            try? writer.close()
            if process.isRunning { process.terminate() }
        }

        let reply = DispatchSemaphore(value: 0)
        let buffer = LineBuffer()
        let reader = output.fileHandleForReading
        reader.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty || buffer.append(data) { reply.signal() }
        }
        defer { reader.readabilityHandler = nil }

        let requests: [[String: Any]] = [
            ["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "agent-engine", "version": "1"]]],
            ["method": "initialized"],
            ["id": 2, "method": "account/rateLimits/read"],
        ]
        for request in requests {
            guard var line = try? JSONSerialization.data(withJSONObject: request) else { return nil }
            line.append(0x0A)
            do {
                try writer.write(contentsOf: line)
            } catch {
                return nil
            }
        }

        _ = reply.wait(timeout: .now() + timeout)
        return buffer.result.flatMap(report(fromResponse:))
    }

    static func report(fromResponse response: [String: Any]) -> SessionUsage? {
        guard let limits = (response["result"] as? [String: Any])?["rateLimits"] as? [String: Any] else { return nil }
        var fiveHour: SessionUsage.Window?
        var sevenDay: SessionUsage.Window?
        for (key, fallbackMinutes) in [("primary", 300.0), ("secondary", 10_080.0)] {
            guard let window = limits[key] as? [String: Any],
                  let used = UsageReport.percentage(window["usedPercent"]),
                  let resetsAt = UsageReport.number(window["resetsAt"])
            else { continue }
            let parsed = SessionUsage.Window(usedPercent: used, resetsAt: Date(timeIntervalSince1970: resetsAt))
            switch UsageReport.number(window["windowDurationMins"]) ?? fallbackMinutes {
            case 300: fiveHour = parsed
            case 10_080: sevenDay = parsed
            default: continue
            }
        }
        guard fiveHour != nil || sevenDay != nil else { return nil }
        return SessionUsage(providerID: .codex, sessionID: reportSessionID, fiveHour: fiveHour, sevenDay: sevenDay)
    }

    /// Collects newline-delimited JSON until the reply to request 2 arrives.
    private final class LineBuffer: @unchecked Sendable {
        private static let maxSize = 1 << 20
        private let lock = NSLock()
        private var pending = Data()
        private var response: [String: Any]?
        private var exceededLimit = false

        var result: [String: Any]? {
            lock.withLock { response }
        }

        /// Returns true once reading can stop.
        func append(_ data: Data) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard response == nil, !exceededLimit else { return true }
            pending.append(data)
            while let newline = pending.firstIndex(of: 0x0A) {
                if pending.distance(from: pending.startIndex, to: newline) > Self.maxSize {
                    exceededLimit = true
                    return true
                }
                let line = pending[pending.startIndex..<newline]
                pending.removeSubrange(pending.startIndex...newline)
                if let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                   (message["id"] as? NSNumber)?.intValue == 2 {
                    response = message
                    return true
                }
            }
            exceededLimit = pending.count > Self.maxSize
            return exceededLimit
        }
    }
}
