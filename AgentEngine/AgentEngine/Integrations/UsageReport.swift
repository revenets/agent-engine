import CoreFoundation
import Foundation

/// Extracts usage numbers and model identifiers from provider payloads.
nonisolated enum UsageReport {
    private static let modelSlugCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")
    /// Claude Code status line input: `model`, `context_window` and, for subscribers, `rate_limits`.
    static func fromClaudeStatusLine(_ payload: [String: Any],
                                     configDir: String? = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"],
                                     home: URL = FileManager.default.homeDirectoryForCurrentUser) -> SessionUsage? {
        guard let sessionID = payload["session_id"] as? String, !sessionID.isEmpty else { return nil }
        let context = payload["context_window"] as? [String: Any]
        let limits = payload["rate_limits"] as? [String: Any]
        let model = (payload["model"] as? [String: Any])?["id"] as? String
        let usage = SessionUsage(
            providerID: .claude,
            sessionID: sessionID,
            contextPercent: percentage(context?["used_percentage"]),
            contextTokens: nil,
            model: model.flatMap(modelSlug),
            fiveHour: window(limits?["five_hour"]),
            sevenDay: window(limits?["seven_day"]),
            fable: fableWindow(limits),
            accountID: accountID(configDir: configDir, home: home)
        )
        return usage.model == nil && usage.contextPercent == nil && usage.fiveHour == nil
            && usage.sevenDay == nil && usage.fable == nil
            ? nil : usage
    }

    /// Claude accounts are told apart by `CLAUDE_CONFIG_DIR`, which hooks inherit from `claude`.
    /// Nil is the default account (`~/.claude`); `~/.claude-work` becomes "claude-work".
    static func accountID(configDir: String?, home: URL) -> String? {
        guard let configDir, !configDir.isEmpty else { return nil }
        let url = URL(fileURLWithPath: (configDir as NSString).expandingTildeInPath).standardizedFileURL
        if url.path == home.appendingPathComponent(".claude").standardizedFileURL.path { return nil }
        let name = url.lastPathComponent.drop { $0 == "." }
        return name.isEmpty ? nil : String(name.prefix(64))
    }

    /// Codex `PostModelRequest`: the request's input tokens are what the context held at that point.
    /// The hook has no window size. `contextWindow` turns the token count into the same percentage Claude reports.
    static func fromCodexHook(_ payload: [String: Any],
                              contextWindow: ((String?) -> CodexContextWindow.Size?)? = nil) -> SessionUsage? {
        guard payload["hook_event_name"] as? String == "PostModelRequest",
              payload["status"] as? String == "completed",
              (payload["agent_id"] as? String ?? "").isEmpty,
              (payload["kind"] as? String).map({ $0 == "sampling" }) ?? true,
              let sessionID = payload["session_id"] as? String, !sessionID.isEmpty,
              let count = (payload["token_usage"] as? [String: Any]).flatMap({ number($0["input_tokens"]) }),
              let tokens = Int(exactly: count), tokens >= 0
        else { return nil }
        let model = (payload["model"] as? String).flatMap(modelSlug)
        let window = contextWindow?(model)
        let percent = window.flatMap { CodexContextWindow.percent(tokens: tokens, window: $0) }
        return SessionUsage(providerID: .codex, sessionID: sessionID,
                            contextPercent: percent, contextTokens: tokens, model: model)
    }

    /// A model identifier from a provider payload. Free text is ignored.
    static func modelSlug(_ value: String) -> String? {
        let slug = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...64).contains(slug.count),
              slug.unicodeScalars.allSatisfy({ modelSlugCharacters.contains($0) })
        else { return nil }
        return slug
    }

    /// The Fable weekly bucket. Claude names it inside `model_scoped`, or as `seven_day_fable`.
    private static func fableWindow(_ limits: [String: Any]?) -> SessionUsage.Window? {
        if let rows = limits?["model_scoped"] as? [Any] {
            for case let row as [String: Any] in rows {
                guard let name = row["display_name"] as? String,
                      name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("Fable") == .orderedSame,
                      let used = percentage(row["utilization"] ?? row["used_percentage"]),
                      let resetsAt = resetDate(row["resets_at"])
                else { continue }
                return SessionUsage.Window(usedPercent: used, resetsAt: resetsAt)
            }
        }
        return window(limits?["seven_day_fable"])
    }

    private static func window(_ value: Any?) -> SessionUsage.Window? {
        guard let window = value as? [String: Any],
              let used = percentage(window["used_percentage"]),
              let resetsAt = number(window["resets_at"])
        else { return nil }
        return SessionUsage.Window(usedPercent: used, resetsAt: Date(timeIntervalSince1970: resetsAt))
    }

    static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite
        else { return nil }
        return number.doubleValue
    }

    static func percentage(_ value: Any?) -> Double? {
        guard let value = number(value), SessionUsage.roundedPercentage(value) != nil else { return nil }
        return value
    }

    /// `five_hour` uses unix seconds. A scoped row may use that or an ISO 8601 timestamp.
    private static func resetDate(_ value: Any?) -> Date? {
        if let seconds = number(value) { return Date(timeIntervalSince1970: seconds) }
        guard let text = value as? String else { return nil }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = parser.date(from: text) { return date }
        parser.formatOptions = [.withInternetDateTime]
        return parser.date(from: text)
    }
}
