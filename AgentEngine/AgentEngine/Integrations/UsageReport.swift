import Foundation

/// Extracts token usage from provider payloads. Like `HookEventMapper`, it reads numeric fields only.
nonisolated enum UsageReport {
    /// Claude Code status line input: `context_window` and, for subscribers, `rate_limits`.
    static func fromClaudeStatusLine(_ payload: [String: Any]) -> SessionUsage? {
        guard let sessionID = payload["session_id"] as? String, !sessionID.isEmpty else { return nil }
        let context = payload["context_window"] as? [String: Any]
        let limits = payload["rate_limits"] as? [String: Any]
        let usage = SessionUsage(
            providerID: .claude,
            sessionID: sessionID,
            contextPercent: number(context?["used_percentage"]),
            contextTokens: nil,
            fiveHour: window(limits?["five_hour"]),
            sevenDay: window(limits?["seven_day"])
        )
        return usage.contextPercent == nil && usage.fiveHour == nil && usage.sevenDay == nil ? nil : usage
    }

    /// Codex `PostModelRequest`: the request's input tokens are what the context held at that point.
    /// Codex doesn't pass the context window size to hooks, so only the count is known.
    static func fromCodexHook(_ payload: [String: Any]) -> SessionUsage? {
        guard payload["hook_event_name"] as? String == "PostModelRequest",
              payload["status"] as? String == "completed",
              (payload["agent_id"] as? String ?? "").isEmpty,
              (payload["kind"] as? String).map({ $0 == "sampling" }) ?? true,
              let sessionID = payload["session_id"] as? String, !sessionID.isEmpty,
              let tokens = (payload["token_usage"] as? [String: Any]).flatMap({ number($0["input_tokens"]) })
        else { return nil }
        return SessionUsage(providerID: .codex, sessionID: sessionID, contextTokens: Int(tokens))
    }

    private static func window(_ value: Any?) -> SessionUsage.Window? {
        guard let window = value as? [String: Any],
              let used = number(window["used_percentage"]),
              let resetsAt = number(window["resets_at"])
        else { return nil }
        return SessionUsage.Window(usedPercent: used, resetsAt: Date(timeIntervalSince1970: resetsAt))
    }

    private static func number(_ value: Any?) -> Double? {
        (value as? NSNumber).map(\.doubleValue)
    }
}
