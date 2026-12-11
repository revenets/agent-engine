import Combine
import Foundation

/// One file per session, overwritten in place, so frequent reports never pile up.
nonisolated struct UsageDirectory {
    private static let maxFileSize = 16 * 1024

    let directory: URL

    init(directory: URL = AppPaths.supportDirectory.appendingPathComponent("usage", isDirectory: true)) {
        self.directory = directory
    }

    func write(_ usage: SessionUsage) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(usage)
        let url = fileURL(for: usage.key)
        // Status lines re-run constantly; skipping unchanged data avoids waking the app.
        if let attributes = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
           attributes.isRegularFile == true, attributes.fileSize == data.count,
           (try? Data(contentsOf: url)) == data { return }
        try data.write(to: url, options: .atomic)
    }

    /// Reads every report, deleting ones older than `maxAge`. Returns each report with its modification date.
    func readAll(maxAge: TimeInterval, now: Date = .now) -> [(usage: SessionUsage, updatedAt: Date)] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { url in
            guard let attributes = try? url.resourceValues(forKeys: keys),
                  attributes.isRegularFile == true, let modified = attributes.contentModificationDate
            else { return nil }
            guard now.timeIntervalSince(modified) < maxAge else {
                try? FileManager.default.removeItem(at: url)
                return nil
            }
            guard let size = attributes.fileSize, size <= Self.maxFileSize,
                  let data = try? Data(contentsOf: url), data.count <= Self.maxFileSize,
                  let usage = try? JSONDecoder().decode(SessionUsage.self, from: data)
            else { return nil }
            return (usage, modified)
        }
    }

    private func fileURL(for key: SessionKey) -> URL {
        let safeID = String(key.externalSessionID.unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) || $0 == "-" ? Character($0) : "_" }
            .prefix(128))
        return directory.appendingPathComponent("\(key.providerID.rawValue)-\(safeID).json")
    }
}

@MainActor
final class UsageStore: ObservableObject {
    @Published private(set) var sessions: [SessionKey: SessionUsage] = [:]
    @Published private var claudeSessionModels: [SessionKey: String] = [:]

    func updateClaudeSessionModels(_ models: [SessionKey: String]) {
        if models != claudeSessionModels { claudeSessionModels = models }
    }

    func model(for key: SessionKey) -> String? {
        sessions[key]?.model ?? claudeSessionModels[key]
    }

    /// Account-wide plan limits per provider. Sessions report snapshots of the same windows,
    /// and a quiet session can keep writing an older percentage after another has seen more use.
    @Published private(set) var planLimits: [LimitScope: SessionUsage] = [:]

    /// Plan limits belong to one account of one provider.
    struct LimitScope: Hashable {
        let providerID: ProviderID
        let accountID: String?
    }

    func scope(for key: SessionKey) -> LimitScope {
        LimitScope(providerID: key.providerID, accountID: sessions[key]?.accountID)
    }

    func accountID(for key: SessionKey) -> String? { sessions[key]?.accountID }

    private let directory: UsageDirectory
    /// Codex model slug to context-window size. Nil when that model's window is unknown.
    private let codexContextWindow: (String?) -> CodexContextWindow.Size?
    private var source: DispatchSourceFileSystemObject?

    init(directory: UsageDirectory = UsageDirectory(),
         codexContextWindow: @escaping (String?) -> CodexContextWindow.Size? = CodexContextWindow.size(forModel:)) {
        self.directory = directory
        self.codexContextWindow = codexContextWindow
    }

    func start() {
        try? FileManager.default.createDirectory(at: directory.directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let descriptor = open(directory.directory.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.reload() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
        reload()
    }

    func reload(now: Date = .now) {
        let reports = directory.readAll(maxAge: SessionStore.sessionLifetime, now: now)
        let updatedSessions = Dictionary(reports.map { ($0.usage.key, $0.usage) }, uniquingKeysWith: { $1 })
        var updatedLimits: [LimitScope: SessionUsage] = [:]
        for report in reports where report.usage.planLimitText(now: now) != nil {
            let scope = LimitScope(providerID: report.usage.providerID, accountID: report.usage.accountID)
            updatedLimits[scope] = Self.mergedPlanLimits(updatedLimits[scope], report.usage)
        }
        if updatedSessions != sessions { sessions = updatedSessions }
        if updatedLimits != planLimits { planLimits = updatedLimits }
    }

    /// True while a provider's 5-hour window has reached Claude's wrap-up point, so the countdown can tick.
    var showsFiveHourCountdown: Bool {
        planLimits.values.contains { $0.showsFiveHourCountdown }
    }

    /// The provider's 5-hour window, shown next to the session's status.
    func limitText(for key: SessionKey, now: Date = .now) -> String? {
        planLimits[scope(for: key)]?.fiveHourText(now: now)
    }

    /// Time until the provider's 5-hour window resets, once Claude is wrapping the turn up.
    func countdownText(for key: SessionKey, now: Date = .now) -> String? {
        planLimits[scope(for: key)]?.fiveHourCountdown(now: now)
    }

    /// The session's own context plus the provider's 7-day window, e.g. "61% context · 7d 69%".
    func detailText(for key: SessionKey, now: Date = .now) -> String? {
        let items = [contextText(for: key), sevenDayText(for: key, now: now)].compactMap { $0 }
        return items.isEmpty ? nil : items.joined(separator: " · ")
    }

    /// Share of this session's context window. Codex reports tokens, so its share is tokens divided by
    /// that session's model window. A stored percentage is the fallback when the window is unknown.
    func contextPercent(for key: SessionKey) -> Double? {
        guard let usage = sessions[key] else { return nil }
        if usage.providerID == .codex, let tokens = usage.contextTokens,
           let window = codexContextWindow(usage.model) {
            return CodexContextWindow.percent(tokens: tokens, window: window)
        }
        guard let value = usage.contextPercent, SessionUsage.roundedPercentage(value) != nil else { return nil }
        return value
    }

    /// This session's context, e.g. "61% context" or "5K context".
    func contextText(for key: SessionKey) -> String? {
        sessions[key]?.contextText
    }

    /// The provider's 7-day window. The same for every session of that provider.
    func sevenDayText(for key: SessionKey, now: Date = .now) -> String? {
        planLimits[scope(for: key)]?.sevenDayText(now: now)
    }

    /// Claude's weekly Fable window. The same for every Claude session.
    func fableText(for key: SessionKey, now: Date = .now) -> String? {
        planLimits[scope(for: key)]?.fableText(now: now)
    }

    /// One window per provider. The same reset time keeps the higher percentage, because usage
    /// climbs until the window rolls. A later reset time is the next window, so its percentage replaces the old one.
    static func mergedPlanLimits(_ current: SessionUsage?, _ incoming: SessionUsage) -> SessionUsage {
        guard var merged = current else { return incoming }
        merged.fiveHour = fresherWindow(merged.fiveHour, incoming.fiveHour)
        merged.sevenDay = fresherWindow(merged.sevenDay, incoming.sevenDay)
        merged.fable = fresherWindow(merged.fable, incoming.fable)
        return merged
    }

    private static let sameWindowTolerance: TimeInterval = 60

    private static func fresherWindow(_ current: SessionUsage.Window?, _ incoming: SessionUsage.Window?) -> SessionUsage.Window? {
        switch (current, incoming) {
        case (nil, let incoming):
            return incoming
        case (let current?, nil):
            return current
        case let (current?, incoming?):
            if incoming.resetsAt > current.resetsAt + sameWindowTolerance { return incoming }
            if current.resetsAt > incoming.resetsAt + sameWindowTolerance { return current }
            return incoming.usedPercent >= current.usedPercent ? incoming : current
        }
    }
}
