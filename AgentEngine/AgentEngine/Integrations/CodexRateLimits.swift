import Darwin
import Foundation

/// Codex doesn't pass plan limits to hooks, but its app server answers `account/rateLimits/read`.
/// Only the windows' numbers are read from the reply.
nonisolated enum CodexRateLimits {
    static let reportSessionID = "account-limits"
    private static let timeout: TimeInterval = 10

    /// Prefers the binary the user's agent is actually running, then the usual install locations.
    static func executable(runningAgentProcessIDs: [Int32]) -> URL? {
        for pid in runningAgentProcessIDs {
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
            if proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 {
                return URL(fileURLWithPath: String(cString: buffer))
            }
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map(URL.init(fileURLWithPath:))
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
        guard (try? process.run()) != nil else { return nil }
        defer {
            if process.isRunning { process.terminate() }
        }

        let requests: [[String: Any]] = [
            ["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "agent-engine", "version": "1"]]],
            ["method": "initialized"],
            ["id": 2, "method": "account/rateLimits/read"],
        ]
        for request in requests {
            guard var line = try? JSONSerialization.data(withJSONObject: request) else { return nil }
            line.append(0x0A)
            input.fileHandleForWriting.write(line)
        }

        let reply = DispatchSemaphore(value: 0)
        let buffer = LineBuffer()
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty || buffer.append(data) { reply.signal() }
        }
        _ = reply.wait(timeout: .now() + timeout)
        output.fileHandleForReading.readabilityHandler = nil
        return buffer.result.flatMap(report(fromResponse:))
    }

    static func report(fromResponse response: [String: Any]) -> SessionUsage? {
        guard let limits = (response["result"] as? [String: Any])?["rateLimits"] as? [String: Any] else { return nil }
        var fiveHour: SessionUsage.Window?
        var sevenDay: SessionUsage.Window?
        for (key, fallbackMinutes) in [("primary", 300.0), ("secondary", 10_080.0)] {
            guard let window = limits[key] as? [String: Any],
                  let used = number(window["usedPercent"]),
                  let resetsAt = number(window["resetsAt"])
            else { continue }
            let parsed = SessionUsage.Window(usedPercent: used, resetsAt: Date(timeIntervalSince1970: resetsAt))
            switch number(window["windowDurationMins"]) ?? fallbackMinutes {
            case 300: fiveHour = parsed
            case 10_080: sevenDay = parsed
            default: continue
            }
        }
        guard fiveHour != nil || sevenDay != nil else { return nil }
        return SessionUsage(providerID: .codex, sessionID: reportSessionID, fiveHour: fiveHour, sevenDay: sevenDay)
    }

    private static func number(_ value: Any?) -> Double? {
        (value as? NSNumber).map(\.doubleValue)
    }

    /// Collects newline-delimited JSON until the reply to request 2 arrives.
    private final class LineBuffer: @unchecked Sendable {
        private static let maxSize = 1 << 20
        private let lock = NSLock()
        private var pending = Data()
        private(set) var result: [String: Any]?

        /// Returns true once reading can stop.
        func append(_ data: Data) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            pending.append(data)
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = pending[pending.startIndex..<newline]
                pending.removeSubrange(pending.startIndex...newline)
                if let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                   (message["id"] as? NSNumber)?.intValue == 2 {
                    result = message
                    return true
                }
            }
            return pending.count > Self.maxSize
        }
    }
}
