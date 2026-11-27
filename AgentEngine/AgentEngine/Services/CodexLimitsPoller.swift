import Combine
import Foundation

/// Refreshes Codex plan limits while Codex sessions are active, at most once per `interval`.
/// The report goes to the usage directory like hook reports, so `UsageStore` picks it up.
@MainActor
final class CodexLimitsPoller {
    private static let interval: TimeInterval = 60

    private let store: SessionStore
    private let directory: UsageDirectory
    private var lastRead: Date?
    private var isReading = false
    private var cancellable: AnyCancellable?
    private var timer: Timer?

    init(store: SessionStore, directory: UsageDirectory = UsageDirectory()) {
        self.store = store
        self.directory = directory
    }

    func start() {
        // Every Codex event can trigger a read; the interval keeps it to one app-server run a minute.
        cancellable = store.$sessions
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    private func refresh(now: Date = .now) {
        let codexSessions = store.sessions.values.filter { $0.id.providerID == .codex }
        guard !codexSessions.isEmpty, !isReading,
              lastRead.map({ now.timeIntervalSince($0) >= Self.interval }) ?? true
        else { return }
        let processIDs = codexSessions.compactMap { $0.terminalContext?.agentProcessID }
            .filter { TerminalDetector.isAgentRunning(processID: $0, providerID: .codex) }
        guard let executable = CodexRateLimits.executable(runningAgentProcessIDs: processIDs) else { return }

        isReading = true
        lastRead = now
        let directory = directory
        Task.detached(priority: .utility) {
            if let report = CodexRateLimits.read(executable: executable) {
                try? directory.write(report)
            }
            await MainActor.run { [weak self] in self?.isReading = false }
        }
    }
}
