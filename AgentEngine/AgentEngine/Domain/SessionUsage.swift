import Foundation

/// Usage numbers and model metadata reported by an agent for one session.
nonisolated struct SessionUsage: Codable, Equatable, Sendable {
    struct Window: Codable, Equatable, Sendable {
        var usedPercent: Double
        var resetsAt: Date
    }

    var providerID: ProviderID
    var sessionID: String
    /// Share of the context window in use, when the agent reports the window size.
    var contextPercent: Double?
    /// Tokens in context, for agents that report counts but not the window size.
    var contextTokens: Int?
    /// Model identifier reported by this session. Codex also uses it to resolve the context window.
    var model: String? = nil
    /// Account-wide plan limits; the same for every session of a provider.
    var fiveHour: Window?
    var sevenDay: Window?
    /// Claude's separate weekly Fable window. Absent for Codex and for plans that have no Fable bucket.
    var fable: Window? = nil
    /// Which Claude account (config directory) reported this. Nil for the default account and for Codex.
    var accountID: String? = nil

    var key: SessionKey { SessionKey(providerID: providerID, externalSessionID: sessionID) }

    var contextText: String? {
        if let contextPercent, let percent = Self.roundedPercentage(contextPercent) { return "\(percent)% context" }
        if let contextTokens { return "\(Self.compact(contextTokens)) context" }
        return nil
    }

    func planLimitText(now: Date = .now) -> String? {
        let parts = [fiveHourText(now: now), sevenDayText(now: now), fableText(now: now)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    func fiveHourText(now: Date = .now) -> String? { Self.text("5h", fiveHour, now: now) }
    func sevenDayText(now: Date = .now) -> String? { Self.text("7d", sevenDay, now: now) }
    func fableText(now: Date = .now) -> String? { Self.text("Fable", fable, now: now) }

    /// Claude wraps the turn up at this share of the 5-hour window on the standard plan
    /// (later on Max). The status line reaches 100% only once a request is refused.
    static let fiveHourWrapUpPercent: Double = 95

    /// Time left until the 5-hour window resets, e.g. "1:05:09", once Claude is wrapping the turn up.
    func fiveHourCountdown(now: Date = .now) -> String? {
        guard let fiveHour, fiveHour.resetsAt > now, fiveHour.usedPercent >= Self.fiveHourWrapUpPercent else { return nil }
        return Self.countdown(until: fiveHour.resetsAt, now: now)
    }

    var showsFiveHourCountdown: Bool { fiveHourCountdown() != nil }

    private static func countdown(until date: Date, now: Date) -> String? {
        guard let remaining = Int(exactly: date.timeIntervalSince(now).rounded(.down)) else { return nil }
        let hours = remaining / 3600
        let minutes = remaining % 3600 / 60
        let seconds = remaining % 60
        return hours > 0
            ? String(format: "%lld:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }

    private static func text(_ label: String, _ window: Window?, now: Date) -> String? {
        guard let window, window.resetsAt > now, let percent = roundedPercentage(window.usedPercent) else { return nil }
        return "\(label) \(percent)%"
    }

    static func roundedPercentage(_ value: Double) -> Int? {
        guard value >= 0 else { return nil }
        return Int(exactly: value.rounded())
    }

    private static func compact(_ tokens: Int) -> String {
        tokens >= 1000 ? "\(tokens / 1000)K" : "\(tokens)"
    }
}
