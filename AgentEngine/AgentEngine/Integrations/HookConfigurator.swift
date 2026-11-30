import Foundation

/// Installs and removes Agent Engine's entries in a Claude-style `hooks` JSON object without
/// touching unrelated settings or hooks owned by anything else.
nonisolated struct HookConfigurator {
    enum Status: Equatable {
        case notConnected
        case connected
        /// Owned hooks point at this app but differ from the current hook definitions.
        case outdated
        /// Owned hooks point at a different copy of the app.
        case needsRepair
    }

    struct HookEvent {
        let name: String
        var matcher: String?
    }

    enum ConfigurationError: LocalizedError {
        case unreadable(URL)

        var errorDescription: String? {
            switch self {
            case .unreadable(let url): AppLanguage.current.string("%@ is not valid JSON, so it was left unchanged.", url.path)
            }
        }
    }

    /// Identifies commands owned by Agent Engine regardless of where the app is installed.
    static let ownershipMarker = "/Contents/MacOS/AgentEngine\" hook "
    static let statusLineOwnershipMarker = "/Contents/MacOS/AgentEngine\" statusline "
    private static let timeoutSeconds = 3

    let providerID: ProviderID
    let configURL: URL
    let executablePath: String
    let events: [HookEvent]
    /// Claude Code reports token usage only to its status line, which holds a single command; it is
    /// installed only when the user has none of their own.
    var managesStatusLine = false

    var command: String { "\"\(executablePath)\" hook \(providerID.rawValue)" }
    var statusLineCommand: String { "\"\(executablePath)\" statusline \(providerID.rawValue)" }
    var backupURL: URL { configURL.appendingPathExtension("agent-engine-backup") }

    static func claude(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                       executablePath: String = Bundle.main.executablePath ?? "") -> HookConfigurator {
        HookConfigurator(
            providerID: .claude,
            configURL: home.appendingPathComponent(".claude/settings.json"),
            executablePath: executablePath,
            events: [
                HookEvent(name: "SessionStart"),
                HookEvent(name: "UserPromptSubmit"),
                HookEvent(name: "PreToolUse", matcher: "AskUserQuestion"),
                HookEvent(name: "PostToolUse"),
                HookEvent(name: "PermissionRequest"),
                HookEvent(name: "Notification", matcher: "elicitation_dialog|idle_prompt"),
                HookEvent(name: "Stop"),
                HookEvent(name: "StopFailure"),
                HookEvent(name: "SubagentStart"),
                HookEvent(name: "SubagentStop"),
                HookEvent(name: "SessionEnd"),
            ],
            managesStatusLine: true
        )
    }

    static func codex(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                      executablePath: String = Bundle.main.executablePath ?? "") -> HookConfigurator {
        HookConfigurator(
            providerID: .codex,
            configURL: home.appendingPathComponent(".codex/hooks.json"),
            executablePath: executablePath,
            events: [
                HookEvent(name: "SessionStart"),
                HookEvent(name: "UserPromptSubmit"),
                HookEvent(name: "PreToolUse"),
                HookEvent(name: "PostToolUse"),
                HookEvent(name: "PermissionRequest"),
                HookEvent(name: "PostModelRequest"),
                HookEvent(name: "Stop"),
                HookEvent(name: "Interrupt"),
                HookEvent(name: "SessionEnd"),
            ]
        )
    }

    func status() -> Status {
        guard let root = try? readRoot(), let hooks = root["hooks"] as? [String: Any] else { return .notConnected }
        var installed: [String] = []
        for (event, value) in hooks {
            for group in value as? [[String: Any]] ?? [] {
                let matcher = group["matcher"] as? String
                for command in Self.commands(in: group) where Self.isOwned(command) {
                    if command != self.command { return .needsRepair }
                    installed.append("\(event)|\(matcher ?? "")")
                }
            }
        }
        if installed.isEmpty { return .notConnected }
        if managesStatusLine {
            let current = Self.statusLineCommand(in: root)
            if let current, Self.isOwnedStatusLine(current), current != statusLineCommand { return .needsRepair }
            if root["statusLine"] == nil { return .outdated }
        }
        let expected = events.map { "\($0.name)|\($0.matcher ?? "")" }
        return installed.sorted() == expected.sorted() ? .connected : .outdated
    }

    func connect() throws {
        var root = try readRoot() ?? [:]
        var hooks = Self.removingOwned(from: root["hooks"] as? [String: Any] ?? [:])
        for event in events {
            var group: [String: Any] = [
                "hooks": [["type": "command", "command": command, "timeout": Self.timeoutSeconds]],
            ]
            if let matcher = event.matcher { group["matcher"] = matcher }
            hooks[event.name] = Self.groups(in: hooks, event: event.name) + [group]
        }
        root["hooks"] = hooks
        if managesStatusLine, root["statusLine"] == nil || Self.statusLineCommand(in: root).map(Self.isOwnedStatusLine) == true {
            root["statusLine"] = ["type": "command", "command": statusLineCommand, "padding": 0]
        }
        try write(root)
    }

    func disconnect() throws {
        guard var root = try readRoot() else { return }
        if let hooks = root["hooks"] as? [String: Any] {
            let remaining = Self.removingOwned(from: hooks)
            root["hooks"] = remaining.isEmpty ? nil : remaining
        }
        if Self.statusLineCommand(in: root).map(Self.isOwnedStatusLine) == true {
            root["statusLine"] = nil
        }
        try write(root)
    }

    // MARK: - File access

    private func readRoot() throws -> [String: Any]? {
        guard let data = try? Data(contentsOf: configURL) else { return nil }
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ConfigurationError.unreadable(configURL)
        }
        return root
    }

    private func write(_ root: [String: Any]) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: configURL.path) {
            try? fileManager.removeItem(at: backupURL)
            try fileManager.copyItem(at: configURL, to: backupURL)
        }
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: configURL, options: .atomic)
    }

    // MARK: - Hook tree helpers

    private static func groups(in hooks: [String: Any], event: String) -> [[String: Any]] {
        hooks[event] as? [[String: Any]] ?? []
    }

    private static func commands(in group: [String: Any]) -> [String] {
        (group["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String }
    }

    private static func isOwned(_ command: String) -> Bool {
        command.contains(ownershipMarker)
    }

    private static func statusLineCommand(in root: [String: Any]) -> String? {
        (root["statusLine"] as? [String: Any])?["command"] as? String
    }

    private static func isOwnedStatusLine(_ command: String) -> Bool {
        command.contains(statusLineOwnershipMarker)
    }

    private static func removingOwned(from hooks: [String: Any]) -> [String: Any] {
        var result = hooks
        for (event, value) in hooks {
            guard let groups = value as? [[String: Any]] else { continue }
            let kept = groups.compactMap { group -> [String: Any]? in
                guard let handlers = group["hooks"] as? [[String: Any]] else { return group }
                let remaining = handlers.filter { !isOwned($0["command"] as? String ?? "") }
                if remaining.isEmpty { return nil }
                var updated = group
                updated["hooks"] = remaining
                return updated
            }
            result[event] = kept.isEmpty ? nil : kept
        }
        return result
    }
}
