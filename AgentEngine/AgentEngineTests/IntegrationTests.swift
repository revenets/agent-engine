import Foundation
import XCTest
@testable import AgentEngine

@MainActor
final class HookEventMapperTests: XCTestCase {
    private let claude = HookEventMapper(providerID: .claude)

    func testMapsLifecycleHooks() {
        let cases: [(String, AgentEventType)] = [
            ("SessionStart", .sessionStarted), ("UserPromptSubmit", .workStarted), ("PostToolUse", .progress),
            ("PermissionRequest", .approvalRequired), ("Stop", .turnCompleted), ("StopFailure", .failed),
            ("Interrupt", .handled), ("SessionEnd", .sessionEnded),
        ]
        for (hook, expected) in cases {
            XCTAssertEqual(claude.event(from: payload(hook), terminal: nil)?.type, expected, hook)
        }
    }

    func testCopiesOnlySafeFields() throws {
        var input = payload("Stop")
        input["last_assistant_message"] = "secret"
        input["transcript_path"] = "/tmp/transcript.jsonl"
        let terminal = TerminalContext(applicationBundleID: "com.apple.Terminal", tty: "/dev/ttys001")

        let event = try XCTUnwrap(claude.event(from: input, terminal: terminal))

        XCTAssertEqual(event.externalSessionID, "abc")
        XCTAssertEqual(event.projectName, "my project")
        XCTAssertEqual(event.workingDirectory, "/Users/me/my project")
        XCTAssertEqual(event.terminalContext, terminal)
        XCTAssertEqual(event.reason, .turnCompleted)
        let encoded = String(decoding: try JSONEncoder().encode(event), as: UTF8.self)
        XCTAssertFalse(encoded.contains("secret"))
        XCTAssertFalse(encoded.contains("transcript"))
    }

    func testFiltersToolAndNotificationHooks() {
        var question = payload("PreToolUse")
        question["tool_name"] = "AskUserQuestion"
        var otherTool = payload("PreToolUse")
        otherTool["tool_name"] = "Bash"
        var elicitation = payload("Notification")
        elicitation["notification_type"] = "elicitation_dialog"
        var idle = payload("Notification")
        idle["notification_type"] = "idle_prompt"

        XCTAssertEqual(claude.event(from: question, terminal: nil)?.reason, .question)
        XCTAssertNil(claude.event(from: otherTool, terminal: nil))
        XCTAssertEqual(claude.event(from: elicitation, terminal: nil)?.type, .attentionRequired)
        XCTAssertEqual(claude.event(from: idle, terminal: nil)?.type, .agentIdle)
    }

    func testFailedModelRequestOnMainAgentFailsTheSession() {
        let codex = HookEventMapper(providerID: .codex)
        var failed = payload("PostModelRequest")
        failed["status"] = "failed"
        failed["error"] = "You've hit your usage limit."
        var completed = payload("PostModelRequest")
        completed["status"] = "completed"
        var subagentFailed = failed
        subagentFailed["agent_id"] = "agent-1"

        let event = codex.event(from: failed, terminal: nil)
        XCTAssertEqual(event?.type, .failed)
        XCTAssertEqual(event?.reason, .error)
        XCTAssertNil(codex.event(from: completed, terminal: nil))
        XCTAssertNil(codex.event(from: subagentFailed, terminal: nil))
    }

    func testTabFocusScriptOnlyAcceptsPlainTTYPaths() {
        XCTAssertNotNil(TerminalTabFocus.script(bundleID: "com.apple.Terminal", tty: "/dev/ttys004"))
        XCTAssertNotNil(TerminalTabFocus.script(bundleID: "com.googlecode.iterm2", tty: "/dev/ttys12"))
        XCTAssertNil(TerminalTabFocus.script(bundleID: "com.apple.Terminal", tty: "/dev/ttys"))
        XCTAssertNil(TerminalTabFocus.script(bundleID: "com.apple.Terminal", tty: "/dev/ttys1\" then do shell script \"x"))
        XCTAssertNil(TerminalTabFocus.script(bundleID: "dev.warp.Warp-Stable", tty: "/dev/ttys004"))
    }

    func testDetectsTerminalOnlyForMappedHooks() {
        var detections = 0
        func detect() -> TerminalContext? {
            detections += 1
            return nil
        }
        var completed = payload("PostModelRequest")
        completed["status"] = "completed"

        XCTAssertNil(HookEventMapper(providerID: .codex).event(from: completed, terminal: detect()))
        XCTAssertEqual(detections, 0)
        XCTAssertNotNil(claude.event(from: payload("Stop"), terminal: detect()))
        XCTAssertEqual(detections, 1)
    }

    func testSubagentToolUseIsNotMainAgentProgress() {
        var subagent = payload("PostToolUse")
        subagent["agent_id"] = "agent-1"
        var main = payload("PostToolUse")
        main["agent_id"] = ""

        XCTAssertEqual(claude.event(from: subagent, terminal: nil)?.type, .subagentProgress)
        XCTAssertEqual(claude.event(from: main, terminal: nil)?.type, .progress)
    }

    func testRejectsUnknownProvidersAndIncompletePayloads() {
        XCTAssertNil(HookEventMapper(providerID: ProviderID(rawValue: "other")).event(from: payload("Stop"), terminal: nil))
        XCTAssertNil(claude.event(from: ["hook_event_name": "Stop"], terminal: nil))
        XCTAssertNil(claude.event(from: payload("SomethingNew"), terminal: nil))
    }

    func testTerminalBundleIDPrefersLaunchingApp() {
        XCTAssertEqual(TerminalDetector.bundleID(from: ["__CFBundleIdentifier": "com.todesktop.230313mzl4w4u92",
                                                        "TERM_PROGRAM": "Apple_Terminal"]),
                       "com.todesktop.230313mzl4w4u92")
        XCTAssertEqual(TerminalDetector.bundleID(from: ["TERM_PROGRAM": "iTerm.app"]), "com.googlecode.iterm2")
        XCTAssertNil(TerminalDetector.bundleID(from: [:]))
    }

    private func payload(_ hook: String) -> [String: Any] {
        ["session_id": "abc", "cwd": "/Users/me/my project", "hook_event_name": hook]
    }
}

@MainActor
final class HookConfiguratorTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    func testConnectPreservesExistingSettingsAndHooks() throws {
        let existing: [String: Any] = [
            "model": "opus",
            "hooks": ["Stop": [["hooks": [["type": "command", "command": "say done"]]]]],
        ]
        let configurator = makeClaude()
        try write(existing, to: configurator.configURL)

        try configurator.connect()

        let root = try read(configurator.configURL)
        XCTAssertEqual(root["model"] as? String, "opus")
        let stopCommands = commands(root, event: "Stop")
        XCTAssertEqual(stopCommands, ["say done", configurator.command])
        XCTAssertEqual(configurator.status(), .connected)
        XCTAssertTrue(FileManager.default.fileExists(atPath: configurator.backupURL.path))
    }

    func testConnectIsIdempotentAndDisconnectRemovesOnlyOwnedEntries() throws {
        let configurator = makeClaude()
        try write(["hooks": ["Stop": [["hooks": [["type": "command", "command": "say done"]]]]]], to: configurator.configURL)

        try configurator.connect()
        try configurator.connect()
        XCTAssertEqual(commands(try read(configurator.configURL), event: "Stop").count, 2)

        try configurator.disconnect()
        let root = try read(configurator.configURL)
        XCTAssertEqual(commands(root, event: "Stop"), ["say done"])
        XCTAssertNil((root["hooks"] as? [String: Any])?["SessionStart"])
        XCTAssertEqual(configurator.status(), .notConnected)
    }

    func testCreatesMissingFileAndDetectsMovedApp() throws {
        let old = HookConfigurator.codex(home: home, executablePath: "/Old/AgentEngine.app/Contents/MacOS/AgentEngine")
        try old.connect()
        XCTAssertEqual(old.status(), .connected)

        let moved = HookConfigurator.codex(home: home, executablePath: "/Applications/AgentEngine.app/Contents/MacOS/AgentEngine")
        XCTAssertEqual(moved.status(), .needsRepair)

        try moved.connect()
        XCTAssertEqual(moved.status(), .connected)
        XCTAssertEqual(commands(try read(moved.configURL), event: "Stop"), [moved.command])
    }

    func testDetectsOutdatedDefinitions() throws {
        let configurator = makeClaude()
        try configurator.connect()
        var root = try read(configurator.configURL)
        var hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        var notification = try XCTUnwrap(hooks["Notification"] as? [[String: Any]])
        notification[0]["matcher"] = "elicitation_dialog"
        hooks["Notification"] = notification
        root["hooks"] = hooks
        try write(root, to: configurator.configURL)

        XCTAssertEqual(configurator.status(), .outdated)

        try configurator.connect()
        XCTAssertEqual(configurator.status(), .connected)
    }

    func testInvalidJSONIsLeftUntouched() throws {
        let configurator = makeClaude()
        try Data("{ not json".utf8).write(to: configurator.configURL)

        XCTAssertThrowsError(try configurator.connect())
        XCTAssertEqual(try String(contentsOf: configurator.configURL, encoding: .utf8), "{ not json")
    }

    private func makeClaude() -> HookConfigurator {
        .claude(home: home, executablePath: "/Applications/AgentEngine.app/Contents/MacOS/AgentEngine")
    }

    private func write(_ object: [String: Any], to url: URL) throws {
        try JSONSerialization.data(withJSONObject: object).write(to: url)
    }

    private func read(_ url: URL) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func commands(_ root: [String: Any], event: String) -> [String] {
        let groups = (root["hooks"] as? [String: Any])?[event] as? [[String: Any]] ?? []
        return groups.flatMap { ($0["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String } }
    }
}

@MainActor
final class EventInboxTests: XCTestCase {
    func testDrainReturnsEventsInOrderAndEmptiesInbox() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let inbox = EventInbox(directory: directory)
        let mapper = HookEventMapper(providerID: .codex)
        let payload: [String: Any] = ["session_id": "s", "cwd": "/tmp/p", "hook_event_name": "Stop"]
        let later = try XCTUnwrap(mapper.event(from: payload, terminal: nil, now: Date(timeIntervalSince1970: 1_700_000_200)))
        let earlier = try XCTUnwrap(mapper.event(from: payload, terminal: nil, now: Date(timeIntervalSince1970: 1_700_000_100)))

        try inbox.write(later)
        try inbox.write(earlier)
        try Data("garbage".utf8).write(to: directory.appendingPathComponent("broken.json"))

        XCTAssertEqual(inbox.drain().map(\.id), [earlier.id, later.id])
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }
}

@MainActor
final class SessionExpiryTests: XCTestCase {
    func testRunningSessionsDisconnectAndOldSessionsDisappear() {
        let store = SessionStore()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        store.receive(.mock(type: .workStarted, sessionID: "running", at: start))
        store.receive(.mock(type: .attentionRequired, sessionID: "waiting", at: start))

        store.expireStaleSessions(now: start.addingTimeInterval(SessionStore.runningTimeout + 1))
        XCTAssertEqual(store.sessions.values.first { $0.id.externalSessionID == "running" }?.state, .disconnected)
        XCTAssertEqual(store.sessions.values.first { $0.id.externalSessionID == "waiting" }?.state, .waiting)

        store.expireStaleSessions(now: start.addingTimeInterval(SessionStore.sessionLifetime + 1))
        XCTAssertTrue(store.sessions.isEmpty)
    }

    func testPersistenceSkipsUnreadableEntries() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = SessionStore(persistence: SessionPersistence(fileURL: url))
        store.receive(.mock(type: .approvalRequired, sessionID: "kept", at: .now))
        store.saveNow()

        var entries = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [Any])
        entries.append(["state": "from_the_future"])
        try JSONSerialization.data(withJSONObject: entries).write(to: url)

        XCTAssertEqual(SessionPersistence(fileURL: url).load().map(\.id.externalSessionID), ["kept"])
    }

    func testPersistenceRestoresSessions() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = SessionStore(persistence: SessionPersistence(fileURL: url))
        first.receive(.mock(type: .approvalRequired, sessionID: "kept", at: .now))
        first.saveNow()

        let restored = SessionStore(persistence: SessionPersistence(fileURL: url))
        XCTAssertEqual(restored.sessions.values.first?.state, .approvalRequired)
    }
}

private extension AgentEvent {
    static func mock(type: AgentEventType, sessionID: String, at timestamp: Date) -> AgentEvent {
        AgentEvent(schemaVersion: 1, id: UUID(), providerID: .claude, type: type, reason: nil,
                   externalSessionID: sessionID, projectName: "P", workingDirectory: nil,
                   terminalContext: nil, timestamp: timestamp)
    }
}
