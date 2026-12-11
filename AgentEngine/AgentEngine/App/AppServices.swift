import AppKit
import SwiftUI

@MainActor
final class AppServices {
    static let uiTestingArgument = "-AgentEngineUITesting"

    let store: SessionStore
    let usage = UsageStore()
    private var widget: SessionWidgetController?
    private var sounds: AlertSoundPlayer?
    private var codexLimits: CodexLimitsPoller?
    private var watcher: EventInboxWatcher?
    private var expiryTimer: Timer?
    private var exitCheckTimer: Timer?
    private var claudeBackgroundRefresh: Task<Void, Never>?
    private var terminationObserver: NSObjectProtocol?
    #if DEBUG
    private var fixtureWindow: NSWindow?
    #endif

    init() {
        // Unit tests host the app; UI tests launch it with this argument. Neither may touch real files.
        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || CommandLine.arguments.contains(Self.uiTestingArgument)
        store = SessionStore(persistence: isRunningTests ? nil : SessionPersistence())
        #if DEBUG
        if isRunningTests && CommandLine.arguments.contains("-AgentEngineMenuFixture") {
            store.receive(.mock(type: .workStarted, providerID: .claude, sessionID: "fixture-claude", projectName: "First project"))
            store.receive(.mock(type: .workStarted, providerID: .codex, sessionID: "fixture-codex", projectName: "Second project"))
            if CommandLine.arguments.contains("-AgentEngineFixtureWindow") {
                DispatchQueue.main.async { [weak self] in self?.showFixtureWindow() }
            }
        }
        #endif
        guard !isRunningTests else { return }

        let claudeConfigurators = ClaudeAccounts.all().map { HookConfigurator.claude(configDirectory: $0.url) }
        for configurator in claudeConfigurators + [.codex()] where configurator.status() == .outdated {
            do {
                try configurator.connect()
            } catch {
                NSLog("Agent Engine: failed to update \(configurator.providerID.rawValue) hooks: \(error)")
            }
        }

        widget = SessionWidgetController(store: store, usage: usage)
        let sounds = AlertSoundPlayer()
        self.sounds = sounds
        store.onStateChange = { sounds.play(for: $0) }
        watcher = EventInboxWatcher(inbox: EventInbox()) { [store] event in store.receive(event) }
        watcher?.start()
        usage.start()
        if UserDefaults.standard.bool(forKey: HandoffSkill.enabledKey) {
            do { try HandoffSkill().install() }
            catch { NSLog("Agent Engine: failed to install handoff skill: \(error)") }
        }
        codexLimits = CodexLimitsPoller(store: store)
        codexLimits?.start()

        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [store] _ in
            MainActor.assumeIsolated { store.saveNow() }
        }

        store.removeExitedSessions(isRunning: TerminalDetector.isAgentRunning, isUserSession: { !TerminalDetector.isForkedAgent(processID: $0) })
        refreshClaudeBackgroundSessions()
        exitCheckTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [store, weak self] _ in
            MainActor.assumeIsolated {
                store.removeExitedSessions(isRunning: TerminalDetector.isAgentRunning,
                                           isUserSession: { !TerminalDetector.isForkedAgent(processID: $0) })
                self?.refreshClaudeBackgroundSessions()
            }
        }

        store.expireStaleSessions()
        expiryTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [store, usage] _ in
            MainActor.assumeIsolated {
                store.expireStaleSessions()
                usage.reload()
            }
        }
    }

    #if DEBUG
    private func showFixtureWindow() {
        let root = MenuContentView().environmentObject(store).environmentObject(usage)
        let host = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 400, width: 340, height: 380),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Agent Engine menu fixture"
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        fixtureWindow = window
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            self?.store.remove(SessionKey(providerID: .codex, externalSessionID: "fixture-codex"))
        }
    }
    #endif

    private func refreshClaudeBackgroundSessions() {
        guard claudeBackgroundRefresh == nil else { return }
        claudeBackgroundRefresh = Task { [weak self] in
            let reports = await Task.detached(priority: .utility) {
                HookConfigurator.claude().status() == .connected ? ClaudeBackgroundSessions.read() : []
            }.value
            guard let self else { return }
            store.updateClaudeBackgroundSessions(reports)
            let candidates = store.sortedSessions.filter { session in
                session.id.providerID == .claude
                    && (session.state == .running || self.usage.sessions[session.id]?.model == nil)
            }
            let snapshots = await Task.detached(priority: .utility) {
                candidates.compactMap { session -> (AgentSession, ClaudeSessionMetadata.Snapshot)? in
                    guard let directory = session.workingDirectory,
                          let snapshot = ClaudeSessionMetadata.read(sessionID: session.id.externalSessionID,
                                                                   workingDirectory: directory) else { return nil }
                    return (session, snapshot)
                }
            }.value
            var models: [SessionKey: String] = [:]
            for (session, snapshot) in snapshots {
                models[session.id] = snapshot.model
                if snapshot.isInterrupted { store.reconcileClaudeInterruption(session) }
            }
            usage.updateClaudeSessionModels(models)
            claudeBackgroundRefresh = nil
        }
    }
}
