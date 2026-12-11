import Darwin
import Foundation
import XCTest
@testable import AgentEngine

@MainActor
final class HookEventMapperTests: XCTestCase {
    private let claude = HookEventMapper(providerID: .claude)

    func testForkedSessionStartIsNotASeparateAgent() {
        let forked: [String: Any] = ["session_id": "forked", "cwd": "/tmp/p", "hook_event_name": "SessionStart", "source": "fork"]
        XCTAssertNil(claude.event(from: forked, terminal: nil))

        let resumed: [String: Any] = ["session_id": "resumed", "cwd": "/tmp/p", "hook_event_name": "SessionStart", "source": "resume"]
        XCTAssertEqual(claude.event(from: resumed, terminal: nil)?.type, .sessionStarted)
    }

    func testForkedWorkBelongsToTheConversationItWasSplitFrom() {
        let parent = "37a5eade-6fa6-4fd6-9389-b1fb3d1ca726"
        XCTAssertEqual(
            TerminalDetector.sessionID(inResumeArgument: "/tmp/claude/projects/smartcoach/\(parent).jsonl"),
            parent
        )
        XCTAssertNil(TerminalDetector.sessionID(inResumeArgument: "/tmp/claude/projects/smartcoach/notes.txt"))

        let fork = AgentEvent(schemaVersion: 1, id: UUID(), providerID: .claude, type: .progress, reason: nil,
                              externalSessionID: "73193436-726a-40e6-9822-670b59ef8444", projectName: "smartcoach",
                              workingDirectory: nil,
                              terminalContext: TerminalContext(tty: "/dev/ttys013", processIDs: [5, 9], agentProcessID: 5),
                              timestamp: .now)
        let terminal = TerminalContext(applicationBundleID: "com.apple.Terminal", tty: "/dev/ttys000",
                                       processIDs: [9, 4], agentProcessID: 9)
        let attributed = fork.backgroundActivity(for: parent, terminal: terminal)
        XCTAssertEqual(attributed.externalSessionID, parent)
        XCTAssertEqual(attributed.type, .backgroundActivity)
        XCTAssertEqual(attributed.terminalContext, terminal)
        XCTAssertEqual(attributed.claudeForkActivity?.processID, 5)
        XCTAssertEqual(attributed.claudeForkActivity?.sessionID, fork.externalSessionID)
        XCTAssertEqual(attributed.claudeForkActivity?.isWorking, true)

        let detached = fork.backgroundActivity(for: parent, terminal: nil)
        XCTAssertEqual(detached.externalSessionID, parent)
        XCTAssertNil(detached.terminalContext)
        XCTAssertNil(TerminalDetector.resumedSessionID(processID: getpid()))
    }

    func testHookPayloadReadStopsAtTheByteLimit() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let data = Data(#"{"key":"value"}"#.utf8)
        try data.write(to: url)
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }

        XCTAssertNil(HookCommand.readPayload(from: input, maxBytes: 5))
        XCTAssertEqual(try input.offset(), 6)
        try input.seek(toOffset: 0)
        XCTAssertEqual(HookCommand.readPayload(from: input, maxBytes: data.count)?["key"] as? String, "value")
    }

    func testClickFollowsTheInteractiveTerminalNotTheBackgroundCopy() {
        let background = TerminalContext(tty: "/dev/ttys013", processIDs: [5], agentProcessID: nil)
        let terminal = TerminalContext(applicationBundleID: "com.apple.Terminal", tty: "/dev/ttys000", agentProcessID: 9)
        XCTAssertEqual(SessionFocusService.focusContext(stored: background, resolved: terminal), terminal)
        XCTAssertEqual(SessionFocusService.focusContext(stored: terminal, resolved: background), terminal)
        XCTAssertEqual(SessionFocusService.focusContext(stored: background, resolved: nil), background)
    }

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
        otherTool["tool_use_id"] = "call_1"
        var elicitation = payload("Notification")
        elicitation["notification_type"] = "elicitation_dialog"
        var idle = payload("Notification")
        idle["notification_type"] = "idle_prompt"

        XCTAssertEqual(claude.event(from: question, terminal: nil)?.reason, .question)
        XCTAssertEqual(claude.event(from: otherTool, terminal: nil)?.type, .toolStarted)
        XCTAssertEqual(claude.event(from: otherTool, terminal: nil)?.toolUseID, "call_1")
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
        var compactionFailed = failed
        compactionFailed["kind"] = "background_compaction"

        let event = codex.event(from: failed, terminal: nil)
        XCTAssertEqual(event?.type, .failed)
        XCTAssertEqual(event?.reason, .error)
        XCTAssertNil(codex.event(from: completed, terminal: nil))
        XCTAssertNil(codex.event(from: subagentFailed, terminal: nil))
        XCTAssertNil(codex.event(from: compactionFailed, terminal: nil))
    }

    func testSuccessfulCodexRetryClearsTheSameTurnsModelFailure() throws {
        let store = SessionStore()
        store.receive(try codexEvent("PostModelRequest", at: 2, fields: ["status": "failed"]))
        store.receive(try codexEvent("PostModelRequest", at: 4, turn: "other-turn", fields: ["status": "completed"]))
        let worker = try codexEvent("PreToolUse", at: 5, tool: "Bash", call: "worker", fields: ["agent_id": "other"])
        store.receive(worker)
        XCTAssertEqual(store.sortedSessions.first?.state, .failed)

        store.receive(try codexEvent("PostModelRequest", at: 3, fields: ["status": "completed"]))
        XCTAssertEqual(store.sortedSessions.first?.state, .running)
        XCTAssertEqual(store.sortedSessions.first?.updatedAt, worker.timestamp)
        XCTAssertNil(store.sortedSessions.first?.attentionReason)
        XCTAssertNil(store.sortedSessions.first?.codexModelFailure)
    }

    func testCodexResumesFromErrorWhenTheMainToolStarts() throws {
        let store = SessionStore()
        store.receive(try codexEvent("PostModelRequest", at: 2, fields: ["status": "failed"]))
        store.receive(try codexEvent("PreToolUse", at: 3, tool: "Bash", call: "main"))
        XCTAssertEqual(store.sortedSessions.first?.state, .running)
        XCTAssertNil(store.sortedSessions.first?.attentionReason)
    }

    func testCodexApprovalFollowsTheRequestedToolRatherThanTheLastToolStarted() throws {
        let store = SessionStore()
        store.receive(try codexEvent("PreToolUse", at: 1, tool: "Bash", call: "shell"))
        store.receive(try codexEvent("PreToolUse", at: 2, tool: "apply_patch", call: "edit"))
        let request = try codexEvent("PermissionRequest", at: 3, tool: "Bash")
        XCTAssertNil(request.toolUseID)
        store.receive(request)

        store.receive(try codexEvent("PostToolUse", at: 4, tool: "apply_patch", call: "edit"))
        XCTAssertEqual(store.sortedSessions.first?.state, .approvalRequired)

        store.receive(try codexEvent("PostToolUse", at: 5, tool: "Bash", call: "shell", turn: "another-turn"))
        XCTAssertEqual(store.sortedSessions.first?.state, .approvalRequired)

        store.receive(try codexEvent("PostToolUse", at: 6, tool: "Bash", call: "shell"))
        XCTAssertEqual(store.sortedSessions.first?.state, .running)
        XCTAssertNil(store.sortedSessions.first?.attentionReason)
    }

    func testCodexApprovalCanResolveWithLateToolCompletionAmongParallelBashCalls() throws {
        let store = SessionStore()
        store.receive(try codexEvent("PreToolUse", at: 1, tool: "Bash", call: "first"))
        store.receive(try codexEvent("PreToolUse", at: 2, tool: "Bash", call: "second"))
        store.receive(try codexEvent("PermissionRequest", at: 3, tool: "Bash"))

        let second = try codexEvent("PostToolUse", at: 8, tool: "Bash", call: "second")
        store.receive(second)
        XCTAssertEqual(store.sortedSessions.first?.state, .approvalRequired)

        store.receive(try codexEvent("PostToolUse", at: 7, tool: "Bash", call: "first"))
        XCTAssertEqual(store.sortedSessions.first?.state, .running)
        XCTAssertEqual(store.sortedSessions.first?.updatedAt, second.timestamp)
        XCTAssertEqual(store.sortedSessions.first?.lastEventID, second.id)
    }

    func testCodexApprovalClearsWhenTheSameTurnResumesModelWorkWithoutAToolResult() throws {
        let store = SessionStore()
        let response = try codexEvent("PostModelRequest", at: 9, fields: ["status": "completed"])
        XCTAssertEqual(response.type, .modelRequestCompleted)
        XCTAssertNil(response.terminalContext)
        store.receive(response)
        XCTAssertTrue(store.sessions.isEmpty)

        store.receive(try codexEvent("PermissionRequest", at: 3, tool: "Bash"))
        store.receive(try codexEvent("PostModelRequest", at: 4, turn: "other", fields: ["status": "completed"]))
        store.receive(try codexEvent("PostModelRequest", at: 5, fields: ["status": "completed", "agent_id": "worker"]))
        XCTAssertEqual(store.sortedSessions.first?.state, .approvalRequired)

        var compaction = payload("PostModelRequest")
        compaction["status"] = "completed"
        compaction["turn_id"] = "active-turn"
        compaction["kind"] = "background_compaction"
        XCTAssertNil(HookEventMapper(providerID: .codex).event(from: compaction, terminal: nil))

        store.receive(response)
        XCTAssertEqual(store.sortedSessions.first?.state, .running)
        XCTAssertNil(store.sortedSessions.first?.codexApproval)
    }

    func testCodexDeniedCallsDoNotKeepALaterApprovalPending() throws {
        let store = SessionStore()
        store.receive(try codexEvent("PreToolUse", at: 1, tool: "Bash", call: "denied"))
        // Denied tools can have no PostToolUse, while the agent continues sampling.
        store.receive(try codexEvent("PostModelRequest", at: 2, fields: ["status": "completed"]))
        XCTAssertTrue(store.sortedSessions.first?.codexToolsInFlight?.isEmpty == true)
        store.receive(try codexEvent("PreToolUse", at: 3, tool: "Bash", call: "current"))
        store.receive(try codexEvent("PermissionRequest", at: 4, tool: "Bash"))
        XCTAssertEqual(store.sortedSessions.first?.codexApproval?.toolIDs, ["current"])
        store.receive(try codexEvent("PostToolUse", at: 5, tool: "Bash", call: "current"))
        XCTAssertEqual(store.sortedSessions.first?.state, .running)
    }

    func testCodexWorkerSamplingDoesNotDiscardMainApprovalCandidates() throws {
        let store = SessionStore()
        store.receive(try codexEvent("PreToolUse", at: 1, tool: "Bash", call: "main"))
        store.receive(try codexEvent("PostModelRequest", at: 2, fields: ["status": "completed", "agent_id": "worker"]))
        store.receive(try codexEvent("PermissionRequest", at: 3, tool: "Bash"))
        XCTAssertEqual(store.sortedSessions.first?.codexApproval?.toolIDs, ["main"])
    }

    func testCodexStopClearsApprovalOnlyForTheFinishedTurn() throws {
        let defaults = UserDefaults.standard
        let key = AlertSoundPlayer.codexApprovalsEnabledKey
        let previous = defaults.object(forKey: key)
        defer {
            if let previous { defaults.set(previous, forKey: key) }
            else { defaults.removeObject(forKey: key) }
        }
        defaults.set(true, forKey: key)
        let store = SessionStore()
        var alerts: [AgentSessionState] = []
        store.onStateChange = { alerts.append($0) }
        let request = try codexEvent("PermissionRequest", at: 1, tool: "Bash")
        let unrelatedStop = try codexEvent("Stop", at: 3, turn: "old-turn")
        store.receive(request, now: request.timestamp)
        store.receive(unrelatedStop, now: unrelatedStop.timestamp)
        XCTAssertEqual(store.sortedSessions.first?.state, .approvalRequired)
        XCTAssertEqual(alerts, [.approvalRequired])

        store.receive(try codexEvent("Stop", at: 2), now: unrelatedStop.timestamp)
        XCTAssertEqual(store.sortedSessions.first?.state, .completed)
        XCTAssertEqual(store.sortedSessions.first?.attentionReason, .turnCompleted)
        XCTAssertNil(store.sortedSessions.first?.approvalToolID)
        XCTAssertEqual(alerts, [.approvalRequired, .completed])
    }

    func testTabFocusScriptOnlyAcceptsPlainTTYPaths() {
        XCTAssertNotNil(TerminalTabFocus.script(bundleID: "com.apple.Terminal", tty: "/dev/ttys004", windowID: 123))
        XCTAssertNotNil(TerminalTabFocus.script(bundleID: "com.googlecode.iterm2", tty: "/dev/ttys12"))
        XCTAssertNil(TerminalTabFocus.script(bundleID: "com.apple.Terminal", tty: "/dev/ttys", windowID: 123))
        XCTAssertNil(TerminalTabFocus.script(bundleID: "com.apple.Terminal", tty: "/dev/ttys1\" then do shell script \"x", windowID: 123))
        XCTAssertNil(TerminalTabFocus.script(bundleID: "dev.warp.Warp-Stable", tty: "/dev/ttys004"))
    }

    func testHiddenTerminalTabIsReachedThroughItsVisibleTab() {
        let frame = CGRect(x: 0, y: 33, width: 867, height: 953)
        let windows: [TerminalTabFocus.WindowFrame] = [
            .init(id: 1, frame: frame, hasSpace: true),
            .init(id: 2, frame: frame, hasSpace: false),
            .init(id: 3, frame: CGRect(x: 650, y: 430, width: 260, height: 282), hasSpace: true),
        ]
        XCTAssertEqual(TerminalTabFocus.visibleWindow(ofTab: 2, among: windows), 1)
        XCTAssertEqual(TerminalTabFocus.visibleWindow(ofTab: 1, among: windows), 1)
        XCTAssertNil(TerminalTabFocus.visibleWindow(ofTab: 9, among: windows))

        let twoGroupsAlike = windows + [.init(id: 4, frame: frame, hasSpace: true)]
        XCTAssertNil(TerminalTabFocus.visibleWindow(ofTab: 2, among: twoGroupsAlike))
    }

    func testTerminalTabFocusRequiresTheObservedWindow() throws {
        XCTAssertNil(TerminalTabFocus.script(bundleID: "com.apple.Terminal", tty: "/dev/ttys004"))
        let script = try XCTUnwrap(TerminalTabFocus.script(bundleID: "com.apple.Terminal", tty: "/dev/ttys004", windowID: 123))
        XCTAssertTrue(script.contains("{window id 123}"))
        XCTAssertTrue(script.contains("if not frontmost of w then set frontmost of w to true"))
        XCTAssertTrue(script.contains("if not selected of t then set selected of t to true"))
        XCTAssertFalse(script.contains("set index"))
        XCTAssertFalse(script.contains("activate"))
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

    func testOnlyAnAsyncAgentToolResultConfirmsABackgroundLaunch() {
        var start = payload("SubagentStart")
        start["agent_id"] = "agent-1"
        start["agent_type"] = "pr-hunter"
        var stop = payload("SubagentStop")
        stop["agent_id"] = "  agent-1  "

        XCTAssertNil(claude.event(from: start, terminal: nil))
        var launched = payload("PostToolUse")
        launched["tool_name"] = "Agent"
        launched["tool_response"] = ["status": "async_launched", "agentId": "agent-1"]
        let started = claude.event(from: launched, terminal: nil)
        XCTAssertEqual(started?.type, .progress)
        XCTAssertEqual(started?.backgroundSubagentStartedID, "agent-1")
        launched["tool_response"] = ["status": "completed", "agentId": "agent-1"]
        XCTAssertNil(claude.event(from: launched, terminal: nil)?.backgroundSubagentStartedID)
        XCTAssertEqual(claude.event(from: stop, terminal: nil)?.type, .backgroundStopped)
        XCTAssertNil(claude.event(from: payload("SubagentStart"), terminal: nil))
    }

    func testStopKeepsShellIdsAndDropsTheCommand() throws {
        var stop = payload("Stop")
        stop["background_tasks"] = [
            ["id": "bdykqkf43", "type": "shell", "status": "running", "command": "echo secret"],
            ["id": "agent-1", "type": "subagent", "description": "hidden"],
            ["id": "../etc", "type": "shell"],
        ]
        let event = try XCTUnwrap(claude.event(from: stop, terminal: nil))
        XCTAssertEqual(event.shellTaskIDs, ["bdykqkf43"])
        XCTAssertEqual(event.backgroundSubagentIDs, ["agent-1"])
        let encoded = String(decoding: try JSONEncoder().encode(event), as: UTF8.self)
        XCTAssertFalse(encoded.contains("secret"))
        XCTAssertFalse(encoded.contains("hidden"))
        XCTAssertNil(claude.event(from: payload("Stop"), terminal: nil)?.shellTaskIDs)

        var cleared = payload("Stop")
        cleared["background_tasks"] = []
        XCTAssertEqual(claude.event(from: cleared, terminal: nil)?.shellTaskIDs, [])
    }

    func testClaudeWaitsForParentAfterTheLastBackgroundSubagentReturns() throws {
        let store = SessionStore()
        let now = Date.now
        func send(_ hook: String, at offset: TimeInterval, fields: [String: Any] = [:]) throws {
            let input = payload(hook).merging(fields) { _, value in value }
            store.receive(try XCTUnwrap(claude.event(from: input, terminal: nil, now: now + offset)))
        }
        try send("SessionStart", at: 0)
        try send("Stop", at: 3, fields: [
            "background_tasks": [["id": "agent-1", "type": "subagent"], ["id": "baaaaaaaa", "type": "shell"]]
        ])
        XCTAssertEqual(store.sortedSessions.first?.backgroundAgentIDs, ["agent-1"])
        XCTAssertEqual(store.sortedSessions.first?.state, .running)
        try send("SubagentStop", at: 4, fields: ["agent_id": "agent-1", "background_tasks": []])
        XCTAssertEqual(store.sortedSessions.first?.backgroundTaskCount, 0)
        XCTAssertEqual(store.sortedSessions.first?.state, .running)

        try send("PostToolUse", at: 2, fields: [
            "tool_name": "Agent", "tool_response": ["status": "async_launched", "agentId": "agent-1"]
        ])
        XCTAssertEqual(store.sortedSessions.first?.backgroundTaskCount, 0)
        try send("Stop", at: 5)
        XCTAssertEqual(store.sortedSessions.first?.state, .completed)
    }

    func testFourBackgroundBashLaunchesStayVisibleWithoutRecentOutputOrAStopHook() throws {
        let store = SessionStore()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let ids = ["baaaaaaaa", "bbbbbbbbb", "bcccccccc", "bdddddddd"]
        for (index, id) in ids.enumerated() {
            var hook = payload("PostToolUse")
            hook["tool_name"] = "Bash"
            hook["tool_response"] = ["backgroundTaskId": id, "stdout": "private shell output"]
            let event = try XCTUnwrap(claude.event(from: hook, terminal: nil, now: start.addingTimeInterval(Double(index))))
            XCTAssertEqual(event.shellTaskChange, .started(id))
            let normalized = try JSONEncoder().encode(event)
            XCTAssertFalse(String(decoding: normalized, as: UTF8.self).contains("private shell output"))
            store.receive(try JSONDecoder().decode(AgentEvent.self, from: normalized))
        }

        let session = try XCTUnwrap(store.sortedSessions.first)
        XCTAssertEqual(session.state, .running)
        let outputs = ShellOutputFile.visibleOutputs(for: session, now: start.addingTimeInterval(3_600))
        XCTAssertEqual(outputs.map { $0.deletingPathExtension().lastPathComponent }, ids)
    }

    func testClaudeRowShowsLiveShellFilesFromItsForkAndKeepsHookReportedShells() throws {
        let store = SessionStore()
        let now = Date.now
        let parent = try XCTUnwrap(claude.event(from: payload("SessionStart"), terminal: nil, now: now - 10))
        store.receive(parent)

        let forkSessionID = "fork-session"
        let terminal = TerminalContext(agentProcessID: 123)
        var hook = payload("PostToolUse")
        hook["session_id"] = forkSessionID
        hook["tool_name"] = "Bash"
        let progress = try XCTUnwrap(claude.event(from: hook, terminal: terminal, now: now - 4))
        store.receive(progress.backgroundActivity(for: parent.externalSessionID, terminal: nil))

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func createOutput(_ taskID: String, in sessionID: String, modifiedAt: Date) throws -> URL {
            let url = try XCTUnwrap(ShellOutputFile.url(sessionID: sessionID, taskID: taskID, workingDirectory: parent.workingDirectory, root: root))
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
            try FileManager.default.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: url.path)
            return url
        }
        let first = try createOutput("baaaaaaaa", in: forkSessionID, modifiedAt: now - 2)
        let second = try createOutput("bbbbbbbbb", in: forkSessionID, modifiedAt: now - 1)
        _ = try createOutput("bcccccccc", in: forkSessionID, modifiedAt: now - 60)
        _ = try createOutput("bdddddddd", in: "unrelated-session", modifiedAt: now - 1)

        let row = try XCTUnwrap(store.sortedSessions.first)
        XCTAssertEqual(ShellOutputFile.visibleOutputs(for: row, now: now, root: root), [first, second])
        XCTAssertEqual(row.state, .idle)

        hook["tool_response"] = ["backgroundTaskId": "baaaaaaaa"]
        let delayedLaunch = try XCTUnwrap(claude.event(from: hook, terminal: terminal, now: now - 5))
        store.receive(delayedLaunch.backgroundActivity(for: parent.externalSessionID, terminal: nil))
        let quietAt = now + SessionStore.runningTimeout + 20
        store.expireStaleSessions(now: quietAt)
        let quiet = try XCTUnwrap(store.sortedSessions.first)
        XCTAssertEqual(ShellOutputFile.visibleOutputs(for: quiet, now: quietAt, root: root), [first])

        hook["hook_event_name"] = "Stop"
        hook["background_tasks"] = []
        let stop = try XCTUnwrap(claude.event(from: hook, terminal: terminal, now: now))
        store.receive(stop.backgroundActivity(for: parent.externalSessionID, terminal: nil))
        let finished = try XCTUnwrap(store.sortedSessions.first)
        XCTAssertTrue(ShellOutputFile.visibleOutputs(for: finished, now: now, root: root).isEmpty)
        XCTAssertEqual(finished.state, .idle)
    }

    func testOnlySuccessfulClaudeShellToolResultsReportShellChanges() throws {
        var hook = payload("PostToolUse")
        hook["tool_name"] = "Bash"
        hook["tool_response"] = ["backgroundTaskId": "../output"]
        XCTAssertNil(claude.event(from: hook, terminal: nil)?.shellTaskChange)

        hook["tool_response"] = ["backgroundTaskId": "baaaaaaaa"]
        XCTAssertNil(HookEventMapper(providerID: .codex).event(from: hook, terminal: nil)?.shellTaskChange)
        hook["tool_name"] = "Monitor"
        XCTAssertNil(claude.event(from: hook, terminal: nil)?.shellTaskChange)

        hook["tool_name"] = "TaskStop"
        hook["tool_input"] = ["task_id": "baaaaaaaa"]
        hook["tool_response"] = "Failed to stop task"
        XCTAssertNil(claude.event(from: hook, terminal: nil)?.shellTaskChange)
        hook["tool_response"] = ["task_id": "baaaaaaaa", "command": "private command"]
        let stopped = try XCTUnwrap(claude.event(from: hook, terminal: nil))
        XCTAssertEqual(stopped.shellTaskChange, .stopped("baaaaaaaa"))
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(stopped), as: UTF8.self).contains("private command"))
    }

    func testShellOutputPathMatchesClaudeTaskDirectory() {
        let url = ShellOutputFile.url(
            sessionID: "03afea34-f4ff-4daa-8a4e-6cd72ddf49c3",
            taskID: "bdykqkf43",
            workingDirectory: "/Users/Revenets_1/Desktop/piparo/smartcoach"
        )
        XCTAssertEqual(
            url?.path,
            "/private/tmp/claude-\(getuid())/-Users-Revenets-1-Desktop-piparo-smartcoach/03afea34-f4ff-4daa-8a4e-6cd72ddf49c3/tasks/bdykqkf43.output"
        )
        XCTAssertTrue(ShellOutputFile.isShellFileID("bdykqkf43"))
        XCTAssertFalse(ShellOutputFile.isShellFileID("a074d83eb61d17595"))
        XCTAssertNil(ShellOutputFile.url(sessionID: "../etc", taskID: "bdykqkf43", workingDirectory: "/tmp/project"))
        XCTAssertNil(ShellOutputFile.url(sessionID: "abc", taskID: "bad id", workingDirectory: "/tmp/project"))

        let script = ShellOutputOpener.script(following: [url].compactMap { $0 })
        XCTAssertTrue(script?.contains("do script \"tail -f '/private/tmp/claude-") == true)
        XCTAssertNil(ShellOutputOpener.script(following: [URL(fileURLWithPath: "/tmp/notes.txt")]))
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

    private func codexEvent(_ hook: String, at seconds: TimeInterval, tool: String? = nil,
                            call: String? = nil, turn: String = "active-turn", fields: [String: Any] = [:]) throws -> AgentEvent {
        var input = payload(hook).merging(fields) { _, value in value }
        input["turn_id"] = turn
        input["tool_name"] = tool
        input["tool_use_id"] = call
        let terminal = TerminalContext(applicationBundleID: "com.apple.Terminal")
        return try XCTUnwrap(HookEventMapper(providerID: .codex).event(
            from: input, terminal: terminal, now: Date(timeIntervalSince1970: 1_700_000_000 + seconds)
        ))
    }
}

@MainActor
final class ClaudeBackgroundSessionTests: XCTestCase {
    func testRecognizesDirectVersionedClaudeWorkers() {
        XCTAssertTrue(TerminalDetector.isClaudeExecutable("/Users/me/.local/share/claude/versions/2.1.333"))
        XCTAssertTrue(TerminalDetector.isClaudeExecutable("/Users/me/.local/share/claude/versions/2.1.333-beta.1"))
        XCTAssertTrue(TerminalDetector.isClaudeExecutable("/opt/homebrew/bin/claude"))
        XCTAssertFalse(TerminalDetector.isClaudeExecutable("/Users/me/.local/share/another-app/versions/2.1.333"))
        XCTAssertFalse(TerminalDetector.isClaudeExecutable("/Users/me/.local/share/claude/versions/2.1.333-helper/other"))
    }

    func testReadsOnlyLiveBackgroundRecordsBeforeAnyToolHooks() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sessionID = UUID()
        func writeRecord(pid: Int32, kind: String) throws {
            let record: [String: Any] = [
                "pid": pid, "sessionId": sessionID.uuidString, "cwd": "/tmp/project",
                "kind": kind, "status": "busy", "startedAt": 1_700_000_000_000,
                "statusUpdatedAt": 1_700_000_001_000
            ]
            try JSONSerialization.data(withJSONObject: record).write(to: directory.appendingPathComponent("\(pid).json"))
        }
        try writeRecord(pid: 42, kind: "bg")
        try writeRecord(pid: 43, kind: "bg")
        try writeRecord(pid: 44, kind: "interactive")

        let reports = ClaudeBackgroundSessions.read(directory: directory, isRunning: { $0 != 43 },
                                                    parentSessionID: { _ in "parent" })
        XCTAssertEqual(reports.map(\.processID), [42])
        XCTAssertEqual(reports.first?.sessionID, sessionID.uuidString.lowercased())
        XCTAssertEqual(reports.first?.parentSessionID, "parent")
        XCTAssertEqual(reports.first?.isWorking, true)
        XCTAssertEqual(reports.first?.statusUpdatedAt, Date(timeIntervalSince1970: 1_700_000_001))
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
        let firstBackup = try Data(contentsOf: configurator.backupURL)
        try configurator.connect()
        XCTAssertEqual(commands(try read(configurator.configURL), event: "Stop").count, 2)
        XCTAssertEqual(try Data(contentsOf: configurator.backupURL), firstBackup)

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

    func testStatusLineIsAddedOnlyWhenTheUserHasNone() throws {
        let configurator = makeClaude()
        try configurator.connect()
        var root = try read(configurator.configURL)
        XCTAssertEqual((root["statusLine"] as? [String: Any])?["command"] as? String, configurator.statusLineCommand)
        XCTAssertEqual(configurator.status(), .connected)

        try configurator.disconnect()
        XCTAssertNil(try read(configurator.configURL)["statusLine"])

        let custom: [String: Any] = ["type": "command", "command": "~/my-statusline.sh"]
        try write(["statusLine": custom], to: configurator.configURL)
        try configurator.connect()
        root = try read(configurator.configURL)
        XCTAssertEqual((root["statusLine"] as? [String: Any])?["command"] as? String, "~/my-statusline.sh")
        XCTAssertEqual(configurator.status(), .connected)

        try configurator.disconnect()
        XCTAssertNotNil(try read(configurator.configURL)["statusLine"])
    }

    func testMissingStatusLineMarksHooksOutdated() throws {
        let configurator = makeClaude()
        try configurator.connect()
        var root = try read(configurator.configURL)
        root["statusLine"] = nil
        try write(root, to: configurator.configURL)

        XCTAssertEqual(configurator.status(), .outdated)
    }

    func testInvalidJSONIsLeftUntouched() throws {
        let configurator = makeClaude()
        try Data("{ not json".utf8).write(to: configurator.configURL)

        XCTAssertThrowsError(try configurator.connect())
        XCTAssertEqual(try String(contentsOf: configurator.configURL, encoding: .utf8), "{ not json")
    }

    func testMalformedHookTreesAreLeftUntouched() throws {
        let configurator = makeClaude()
        for hooks: Any in ["invalid", ["Stop": "invalid"], ["Stop": [["hooks": "invalid"]]]] {
            try write(["hooks": hooks], to: configurator.configURL)
            let original = try Data(contentsOf: configurator.configURL)
            XCTAssertThrowsError(try configurator.connect())
            XCTAssertThrowsError(try configurator.disconnect())
            XCTAssertEqual(try Data(contentsOf: configurator.configURL), original)
        }
    }

    func testQuotesExecutablePathAndPreservesWrappedCommands() throws {
        let path = #"/Applications/$test"`/AgentEngine.app/Contents/MacOS/AgentEngine"#
        let configurator = HookConfigurator.claude(home: home, executablePath: path)
        let custom = #"env X=1 "/Applications/AgentEngine.app/Contents/MacOS/AgentEngine" hook claude"#
        try write(["hooks": ["Stop": [["hooks": [["type": "command", "command": custom]]]]]], to: configurator.configURL)

        try configurator.connect()
        XCTAssertEqual(configurator.command, #""/Applications/\$test\"\`/AgentEngine.app/Contents/MacOS/AgentEngine" hook claude"#)
        XCTAssertEqual(configurator.status(), .connected)
        try configurator.disconnect()
        XCTAssertEqual(commands(try read(configurator.configURL), event: "Stop"), [custom])
    }

    func testConnectWritesThroughSymlinkedSettingsOfAnotherAccount() throws {
        let work = home.appendingPathComponent(".claude-work", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let shared = home.appendingPathComponent(".claude/settings.json")
        try write(["model": "opus"], to: shared)
        let link = work.appendingPathComponent("settings.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: shared)

        let configurator = HookConfigurator.claude(configDirectory: work,
                                                   executablePath: "/Applications/AgentEngine.app/Contents/MacOS/AgentEngine")
        try configurator.connect()

        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: link.path))
        XCTAssertEqual(try read(shared)["model"] as? String, "opus")
        XCTAssertEqual(configurator.status(), .connected)
    }

    func testAddingAccountSkipsDefaultAndDuplicates() {
        let home = URL(fileURLWithPath: "/Users/me")
        let work = ClaudeAccount(configDir: "/Users/me/.claude-work", name: "Work")
        var accounts = ClaudeAccounts.adding(ClaudeAccount(configDir: "/Users/me/.claude", name: ""), to: [], home: home)
        XCTAssertTrue(accounts.isEmpty)
        accounts = ClaudeAccounts.adding(work, to: accounts, home: home)
        accounts = ClaudeAccounts.adding(work, to: accounts, home: home)
        XCTAssertEqual(accounts, [work])
        XCTAssertEqual(work.launchCommand, "CLAUDE_CONFIG_DIR=/Users/me/.claude-work claude")
    }

    func testDiscoverFindsSiblingAccountFoldersAndHonoursDismissal() throws {
        let work = home.appendingPathComponent(".claude-work", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: work.appendingPathComponent(".claude.json"))
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude-empty"), withIntermediateDirectories: true)
        let defaults = UserDefaults(suiteName: UUID().uuidString)!

        XCTAssertEqual(ClaudeAccounts.discover(home: home, defaults: defaults).map(\.configDir), [work.path])
        ClaudeAccounts.dismiss(ClaudeAccount(configDir: work.path, name: ""), defaults: defaults)
        XCTAssertTrue(ClaudeAccounts.discover(home: home, defaults: defaults).isEmpty)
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
        let nonEvent = directory.appendingPathComponent("folder.json", isDirectory: true)
        try FileManager.default.createDirectory(at: nonEvent, withIntermediateDirectories: false)

        XCTAssertEqual(inbox.drain().map(\.id), [earlier.id, later.id])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["folder.json"])
        let oversized = try XCTUnwrap(mapper.event(from: [
            "session_id": String(repeating: "x", count: EventInbox.maxEventSize),
            "hook_event_name": "Stop",
        ], terminal: nil))
        XCTAssertThrowsError(try inbox.write(oversized))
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

    func testExitedAgentsAreRemovedAndLateEventsIgnored() {
        let store = SessionStore()
        func event(_ id: String, pid: Int32?, at timestamp: Date) -> AgentEvent {
            AgentEvent(schemaVersion: 1, id: UUID(), providerID: .codex, type: .workStarted, reason: nil,
                       externalSessionID: id, projectName: "P", workingDirectory: nil,
                       terminalContext: TerminalContext(agentProcessID: pid), timestamp: timestamp)
        }
        let start = Date.now
        store.receive(event("exited", pid: 111, at: start))
        store.receive(event("alive", pid: 222, at: start))
        store.receive(event("unknown", pid: nil, at: start))

        store.removeExitedSessions(isRunning: { pid, _ in pid == 222 })
        XCTAssertEqual(Set(store.sessions.keys.map(\.externalSessionID)), ["alive", "unknown"])

        store.receive(event("fork", pid: 333, at: start))
        store.removeExitedSessions(isRunning: { _, _ in true }, isUserSession: { $0 != 333 })
        XCTAssertEqual(Set(store.sessions.keys.map(\.externalSessionID)), ["alive", "unknown"])

        store.receive(event("exited", pid: 111, at: start.addingTimeInterval(-1)))
        XCTAssertNil(store.sessions[SessionKey(providerID: .codex, externalSessionID: "exited")])
    }

    func testAgentRunningCheckMatchesProcessName() {
        XCTAssertFalse(TerminalDetector.isAgentRunning(processID: getpid(), providerID: .claude))
        XCTAssertFalse(TerminalDetector.isAgentRunning(processID: 999_999, providerID: .codex))
        XCTAssertFalse(TerminalDetector.isForkedAgent(processID: getpid()))
        XCTAssertFalse(TerminalDetector.isForkedAgent(processID: 999_999))
        XCTAssertNil(TerminalDetector.foregroundAgent(in: [getpid(), 999_999], providerID: .claude))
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

@MainActor
final class UsageTests: XCTestCase {
    func testClaudeTranscriptFallbackUsesLatestMainAssistantModel() {
        let tail = Data("""
        {"type":"assistant","message":{"model":"truncated-prefix"}}
        {"type":"assistant","message":{"model":"older-model"}}
        {"type":"assistant","message":{"model":"claude-opus-5-5","content":"ignored"}}
        {"type":"assistant","isSidechain":true,"message":{"model":"subagent-model"}}
        {"type":"user","message":{"model":"ignored"}}
        {"type":"assistant","message":{"model":
        """.utf8)
        XCTAssertEqual(ClaudeSessionMetadata.snapshot(in: tail, startsAtBeginning: false).model, "claude-opus-5-5")
    }

    func testClaudeInterruptionSurvivesInternalSummaryUntilNextPrompt() {
        let interrupted = """
        {"type":"assistant","message":{"model":"claude-opus-5-5"}}
        {"type":"user","interruptedMessageId":"previous-message"}
        {"type":"system","subtype":"away_summary"}
        """
        XCTAssertTrue(ClaudeSessionMetadata.snapshot(in: Data(interrupted.utf8), startsAtBeginning: true).isInterrupted)
        let resumed = interrupted + "\n" + #"{"type":"user","message":{}}"#
        XCTAssertFalse(ClaudeSessionMetadata.snapshot(in: Data(resumed.utf8), startsAtBeginning: true).isInterrupted)
    }

    func testReadsClaudeStatusLineNumbersOnly() throws {
        let payload: [String: Any] = [
            "session_id": "s1",
            "transcript_path": "/secret/transcript.jsonl",
            "context_window": ["used_percentage": 34.4, "context_window_size": 200000],
            "rate_limits": [
                "five_hour": ["used_percentage": 23.5, "resets_at": 4_000_000_000],
                "seven_day": ["used_percentage": 41.2, "resets_at": 4_000_000_000],
            ],
        ]
        let usage = try XCTUnwrap(UsageReport.fromClaudeStatusLine(payload))

        XCTAssertEqual(usage.contextText, "34% context")
        XCTAssertEqual(usage.planLimitText(), "5h 24% · 7d 41%")
        XCTAssertEqual(StatusLineCommand.summary(of: usage), "34% context · 5h 24% · 7d 41%")
        XCTAssertNil(usage.fableText())
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(usage), as: UTF8.self).contains("secret"))
    }

    func testReadsClaudeFableWindowWithoutOtherModelBuckets() throws {
        let payload: [String: Any] = [
            "session_id": "s1",
            "rate_limits": [
                "five_hour": ["used_percentage": 33, "resets_at": 4_000_000_000],
                "seven_day": ["used_percentage": 22, "resets_at": 4_000_000_000],
                "model_scoped": [
                    ["display_name": "Sonnet", "utilization": 10, "resets_at": "2030-01-01T00:00:00Z"],
                    ["display_name": "Fable", "utilization": 55.4, "resets_at": "2030-01-08T16:00:00.211Z"],
                ],
            ],
        ]
        let usage = try XCTUnwrap(UsageReport.fromClaudeStatusLine(payload))
        XCTAssertEqual(usage.fableText(), "Fable 55%")
        let reset = ISO8601DateFormatter()
        reset.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        XCTAssertEqual(usage.fable?.resetsAt, reset.date(from: "2030-01-08T16:00:00.211Z"))
        XCTAssertEqual(usage.planLimitText(), "5h 33% · 7d 22% · Fable 55%")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(usage), as: UTF8.self).contains("Sonnet"))

        let named = try XCTUnwrap(UsageReport.fromClaudeStatusLine([
            "session_id": "s1",
            "rate_limits": ["seven_day_fable": ["used_percentage": 12, "resets_at": 4_000_000_000]],
        ]))
        XCTAssertEqual(named.fableText(), "Fable 12%")
    }

    func testStatusLineWithoutNumbersReportsNothing() {
        XCTAssertNil(UsageReport.fromClaudeStatusLine(["session_id": "s1", "context_window": ["used_percentage": NSNull()]]))
    }

    func testClaudeStatusLineReportsEachSessionsModelWithoutUsageNumbers() throws {
        let first = try XCTUnwrap(UsageReport.fromClaudeStatusLine([
            "session_id": "s1", "model": ["id": "claude-sonnet-4-6", "display_name": "Sonnet"],
        ]))
        let second = try XCTUnwrap(UsageReport.fromClaudeStatusLine([
            "session_id": "s2", "model": ["id": "claude-opus-4-6", "display_name": "Opus"],
        ]))
        XCTAssertNotEqual(first.key, second.key)
        XCTAssertEqual(first.model, "claude-sonnet-4-6")
        XCTAssertEqual(second.model, "claude-opus-4-6")
        XCTAssertEqual(StatusLineCommand.summary(of: first), "")
    }

    func testExhaustedFiveHourWindowCountsDownToItsReset() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let exhausted = SessionUsage(providerID: .codex, sessionID: "account-limits",
                                     fiveHour: .init(usedPercent: 100, resetsAt: now.addingTimeInterval(3600 + 5 * 60 + 9)),
                                     sevenDay: .init(usedPercent: 41, resetsAt: now.addingTimeInterval(86_400)))
        XCTAssertEqual(exhausted.fiveHourText(now: now), "5h 100%")
        XCTAssertEqual(exhausted.fiveHourCountdown(now: now), "1:05:09")
        XCTAssertEqual(exhausted.fiveHourCountdown(now: now.addingTimeInterval(3600 + 5 * 60 + 4)), "0:05")

        let wrappingUp = SessionUsage(providerID: .claude, sessionID: "s1",
                                      fiveHour: .init(usedPercent: 95, resetsAt: now.addingTimeInterval(3600)))
        XCTAssertEqual(wrappingUp.fiveHourText(now: now), "5h 95%")
        XCTAssertEqual(wrappingUp.fiveHourCountdown(now: now), "1:00:00")

        let almostFull = SessionUsage(providerID: .codex, sessionID: "account-limits",
                                      fiveHour: .init(usedPercent: 99.4, resetsAt: now.addingTimeInterval(3600)))
        XCTAssertEqual(almostFull.fiveHourText(now: now), "5h 99%")
        XCTAssertEqual(almostFull.fiveHourCountdown(now: now), "1:00:00")

        let inUse = SessionUsage(providerID: .codex, sessionID: "account-limits",
                                 fiveHour: .init(usedPercent: 94.9, resetsAt: now.addingTimeInterval(3600)))
        XCTAssertEqual(inUse.fiveHourText(now: now), "5h 95%")
        XCTAssertNil(inUse.fiveHourCountdown(now: now))

        let live = SessionUsage(providerID: .claude, sessionID: "s1",
                                fiveHour: .init(usedPercent: 95, resetsAt: Date.now.addingTimeInterval(90)))
        XCTAssertTrue(live.showsFiveHourCountdown)
        XCTAssertFalse(inUse.showsFiveHourCountdown)
        XCTAssertEqual(SessionWidgetView.width(showsCountdown: true, showsFable: false), SessionWidgetView.countdownWidth)
        XCTAssertGreaterThan(SessionWidgetView.countdownWidth, SessionWidgetView.baseWidth)
        XCTAssertEqual(SessionWidgetView.width(showsCountdown: true, showsFable: true), SessionWidgetView.countdownFableWidth)
    }

    func testExpiredPlanWindowsAreHidden() {
        let past = Date(timeIntervalSinceNow: -60)
        let usage = SessionUsage(providerID: .claude, sessionID: "s1",
                                 fiveHour: .init(usedPercent: 90, resetsAt: past),
                                 sevenDay: .init(usedPercent: 40, resetsAt: .distantFuture))
        XCTAssertEqual(usage.planLimitText(), "7d 40%")
    }

    func testReadsCodexContextFromMainAgentSampling() {
        var payload: [String: Any] = [
            "session_id": "c1", "hook_event_name": "PostModelRequest", "status": "completed", "kind": "sampling",
            "token_usage": ["input_tokens": 182_400, "cached_input_tokens": 150_000, "output_tokens": 900,
                            "reasoning_output_tokens": 300, "total_tokens": 183_300],
        ]
        XCTAssertEqual(UsageReport.fromCodexHook(payload)?.contextText, "182K context")
        XCTAssertNil(UsageReport.fromCodexHook(payload)?.contextPercent)

        payload["model"] = "gpt-6.2-sol"
        let withWindow = UsageReport.fromCodexHook(payload) { model in
            XCTAssertEqual(model, "gpt-6.2-sol")
            return CodexContextWindow.Size(tokens: 500_000, effectivePercent: 95)
        }
        XCTAssertEqual(withWindow?.model, "gpt-6.2-sol")
        XCTAssertEqual(withWindow?.contextTokens, 182_400)
        // 182_400 tokens against the usable 95% of a 500_000 window.
        XCTAssertEqual(withWindow?.contextPercent.map { Int($0.rounded()) }, 38)
        XCTAssertEqual(withWindow?.contextText, "38% context")

        payload["agent_id"] = "sub-1"
        XCTAssertNil(UsageReport.fromCodexHook(payload))
        payload["agent_id"] = nil
        payload["kind"] = "background_compaction"
        XCTAssertNil(UsageReport.fromCodexHook(payload))
        payload["kind"] = "sampling"
        payload["status"] = "failed"
        XCTAssertNil(UsageReport.fromCodexHook(payload))
    }

    func testCodexConfiguredModelIsTheTopLevelSetting() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try """
        # comment
        model = "gpt-6.2-sol"

        [tui]
        model = "other"
        """.write(to: directory.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)

        XCTAssertEqual(CodexContextWindow.configuredModel(directory: directory), "gpt-6.2-sol")
    }

    func testCodexCatalogKeepsWindowNumbersAndSkipsPromptText() {
        let prompt = String(repeating: "do not keep this prompt ", count: 50)
        let json = """
        {"models":[
          {"slug":"small","description":"\(prompt)","nested":{"context_window":1},"context_window":272000,"effective_context_window_percent":95},
          {"slug":"large","context_window":500000,"effective_context_window_percent":95}
        ]}
        """
        let windows = CodexContextWindow.windows(in: Data(json.utf8))

        XCTAssertEqual(windows["small"], CodexContextWindow.Size(tokens: 272_000, effectivePercent: 95))
        XCTAssertEqual(windows["large"], CodexContextWindow.Size(tokens: 500_000, effectivePercent: 95))
        let full = CodexContextWindow.percent(tokens: 475_000, window: windows["large"]!)
        XCTAssertEqual(full.map { Int($0.rounded()) }, 100)
        XCTAssertNil(windows["do not keep this prompt "])
    }

    func testCodexCatalogSkipsInvalidWindowSizesWithoutLosingValidModels() {
        let json = """
        {"models":[
          {"slug":"large","context_window":10000000000000000000000},
          {"slug":"negative","context_window":-200},
          {"slug":"fractional","context_window":2.5},
          {"slug":"valid","context_window":500000}
        ]}
        """
        XCTAssertEqual(CodexContextWindow.windows(in: Data(json.utf8)),
                       ["valid": CodexContextWindow.Size(tokens: 500_000, effectivePercent: 100)])
    }

    func testUsageRejectsInvalidNumericFields() {
        let codex: [String: Any] = [
            "session_id": "c1", "hook_event_name": "PostModelRequest", "status": "completed",
        ]
        for badValue: Any in [true, -5, 2.75, Double.greatestFiniteMagnitude] {
            var payload = codex
            payload["token_usage"] = ["input_tokens": badValue]
            XCTAssertNil(UsageReport.fromCodexHook(payload))
        }

        let claude: [String: Any] = [
            "session_id": "s1", "context_window": ["used_percentage": Double.greatestFiniteMagnitude],
        ]
        XCTAssertNil(UsageReport.fromClaudeStatusLine(claude))
        let saved = SessionUsage(providerID: .claude, sessionID: "s1", contextPercent: Double.greatestFiniteMagnitude,
                                 fiveHour: .init(usedPercent: 100, resetsAt: Date(timeIntervalSince1970: 1e30)))
        XCTAssertNil(saved.contextText)
        XCTAssertNil(saved.fiveHourCountdown())
    }

    func testCodexSessionsUseTheirOwnModelWindow() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = UsageDirectory(directory: directory)
        try files.write(SessionUsage(providerID: .codex, sessionID: "small", contextTokens: 100_000, model: "small"))
        try files.write(SessionUsage(providerID: .codex, sessionID: "large", contextTokens: 100_000, model: "large"))
        try files.write(SessionUsage(providerID: .codex, sessionID: "old", contextTokens: 100_000))

        let store = UsageStore(directory: files) { model in
            switch model {
            case "small": CodexContextWindow.Size(tokens: 200_000, effectivePercent: 100)
            case "large": CodexContextWindow.Size(tokens: 500_000, effectivePercent: 100)
            case nil: CodexContextWindow.Size(tokens: 272_000, effectivePercent: 100)
            default: nil
            }
        }
        store.reload()

        let small = SessionKey(providerID: .codex, externalSessionID: "small")
        let large = SessionKey(providerID: .codex, externalSessionID: "large")
        let old = SessionKey(providerID: .codex, externalSessionID: "old")
        XCTAssertEqual(store.contextPercent(for: small).map { Int($0.rounded()) }, 50)
        XCTAssertEqual(store.contextPercent(for: large).map { Int($0.rounded()) }, 20)
        XCTAssertEqual(store.contextPercent(for: old).map { Int($0.rounded()) }, 37)
    }

    func testCodexRateLimitsReadsWindowsFromAppServerReply() throws {
        let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: Data("""
        {"id": 2, "result": {"accountId": "acct-secret", "rateLimits": {
          "planType": "plus",
          "primary": {"usedPercent": 4, "windowDurationMins": 300, "resetsAt": 1795788449},
          "secondary": {"usedPercent": 41, "windowDurationMins": 10080, "resetsAt": 1795781875}
        }}}
        """.utf8)) as? [String: Any])

        let report = try XCTUnwrap(CodexRateLimits.report(fromResponse: reply))

        XCTAssertEqual(report.providerID, .codex)
        XCTAssertEqual(report.fiveHour?.usedPercent, 4)
        XCTAssertEqual(report.sevenDay?.usedPercent, 41)
        XCTAssertEqual(report.sevenDay?.resetsAt, Date(timeIntervalSince1970: 1795781875))
        XCTAssertNil(report.contextTokens)
        XCTAssertNil(CodexRateLimits.report(fromResponse: ["id": 2, "error": ["message": "not signed in"]]))
    }

    func testCodexRateLimitsCanUseAnExplicitExecutableAndHandleEarlyExit() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("custom-codex")
        try """
        #!/bin/sh
        read -r initialize
        read -r initialized
        read -r request
        echo '{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":15,"resetsAt":1800000000}}}}'
        """.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)

        XCTAssertNil(CodexRateLimits.executable(configuredPath: directory.path))
        let executable = try XCTUnwrap(CodexRateLimits.executable(configuredPath: file.path))
        let report = await Task.detached(priority: .utility) { CodexRateLimits.read(executable: executable) }.value
        XCTAssertEqual(report?.fiveHour?.usedPercent, 15)
        let failed = await Task.detached(priority: .utility) {
            CodexRateLimits.read(executable: URL(fileURLWithPath: "/usr/bin/false"))
        }.value
        XCTAssertNil(failed)
    }

    func testUsageStoreKeepsLatestPlanLimitsPerProvider() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = UsageDirectory(directory: directory)
        let fiveHour = SessionUsage.Window(usedPercent: 12, resetsAt: .distantFuture)
        let sevenDay = SessionUsage.Window(usedPercent: 68, resetsAt: .distantFuture)
        try files.write(SessionUsage(providerID: .claude, sessionID: "a", contextPercent: 60,
                                     fiveHour: fiveHour, sevenDay: sevenDay))
        try files.write(SessionUsage(providerID: .codex, sessionID: "b", contextTokens: 5000))

        let store = UsageStore(directory: files, codexContextWindow: { _ in nil })
        store.reload()

        XCTAssertEqual(store.sessions.count, 2)
        let claude = SessionKey(providerID: .claude, externalSessionID: "a")
        let otherClaude = SessionKey(providerID: .claude, externalSessionID: "other")
        let codex = SessionKey(providerID: .codex, externalSessionID: "b")
        XCTAssertEqual(store.limitText(for: otherClaude), "5h 12%")
        XCTAssertEqual(store.detailText(for: claude), "60% context · 7d 68%")
        XCTAssertEqual(store.contextPercent(for: claude), 60)
        XCTAssertEqual(store.contextText(for: claude), "60% context")
        XCTAssertEqual(store.sevenDayText(for: otherClaude), "7d 68%")
        XCTAssertEqual(store.detailText(for: otherClaude), "7d 68%")
        XCTAssertNil(store.limitText(for: codex))
        XCTAssertNil(store.contextPercent(for: codex))
        XCTAssertEqual(store.contextText(for: codex), "5K context")
        XCTAssertEqual(store.detailText(for: codex), "5K context")

        let withWindow = UsageStore(directory: files) { _ in
            CodexContextWindow.Size(tokens: 500_000, effectivePercent: 95)
        }
        withWindow.reload()
        XCTAssertEqual(withWindow.contextPercent(for: codex).map { Int($0.rounded()) }, 1)
    }

    func testClaudeAccountsKeepSeparatePlanLimits() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = UsageDirectory(directory: directory)
        let soon = SessionUsage.Window(usedPercent: 10, resetsAt: .now.addingTimeInterval(3600))
        let later = SessionUsage.Window(usedPercent: 80, resetsAt: .now.addingTimeInterval(7200))
        try files.write(SessionUsage(providerID: .claude, sessionID: "p", fiveHour: soon, sevenDay: nil))
        try files.write(SessionUsage(providerID: .claude, sessionID: "w", fiveHour: later, sevenDay: nil,
                                     accountID: "claude-work"))
        let store = UsageStore(directory: files, codexContextWindow: { _ in nil })
        store.reload()

        XCTAssertEqual(store.limitText(for: SessionKey(providerID: .claude, externalSessionID: "p")), "5h 10%")
        XCTAssertEqual(store.limitText(for: SessionKey(providerID: .claude, externalSessionID: "w")), "5h 80%")
    }

    func testClaudeAccountIDFollowsConfigDirectory() {
        let home = URL(fileURLWithPath: "/Users/me")
        XCTAssertNil(UsageReport.accountID(configDir: nil, home: home))
        XCTAssertNil(UsageReport.accountID(configDir: "/Users/me/.claude", home: home))
        XCTAssertEqual(UsageReport.accountID(configDir: "/Users/me/.claude-work", home: home), "claude-work")
    }

    func testAStaleSessionCannotLowerPlanLimitsForTheSameWindow() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = UsageDirectory(directory: directory)
        let fiveHourReset = Date(timeIntervalSinceNow: 3600)
        let weeklyReset = Date(timeIntervalSinceNow: 86_400)
        try files.write(SessionUsage(providerID: .claude, sessionID: "live", contextPercent: 45,
                                     fiveHour: .init(usedPercent: 100, resetsAt: fiveHourReset),
                                     sevenDay: .init(usedPercent: 31, resetsAt: weeklyReset)))
        try files.write(SessionUsage(providerID: .claude, sessionID: "stale", contextPercent: 10,
                                     fiveHour: .init(usedPercent: 88, resetsAt: fiveHourReset),
                                     sevenDay: .init(usedPercent: 29, resetsAt: weeklyReset)))

        let store = UsageStore(directory: files, codexContextWindow: { _ in nil })
        store.reload()
        let live = SessionKey(providerID: .claude, externalSessionID: "live")
        let stale = SessionKey(providerID: .claude, externalSessionID: "stale")
        XCTAssertEqual(store.countdownText(for: live), store.countdownText(for: stale))
        XCTAssertNotNil(store.countdownText(for: live))
        XCTAssertEqual(store.sevenDayText(for: live), "7d 31%")
        XCTAssertEqual(store.contextText(for: stale), "10% context")

        let nextWindow = Date(timeIntervalSinceNow: 6 * 3600)
        try files.write(SessionUsage(providerID: .claude, sessionID: "live", contextPercent: 45,
                                     fiveHour: .init(usedPercent: 3, resetsAt: nextWindow),
                                     sevenDay: .init(usedPercent: 31, resetsAt: weeklyReset)))
        store.reload()
        XCTAssertEqual(store.limitText(for: live), "5h 3%")
        XCTAssertNil(store.countdownText(for: live))
        XCTAssertEqual(store.sevenDayText(for: stale), "7d 31%")
    }

    func testOldUsageFilesAreDeleted() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = UsageDirectory(directory: directory)
        try files.write(SessionUsage(providerID: .claude, sessionID: "old", contextPercent: 10))

        XCTAssertTrue(files.readAll(maxAge: 60, now: Date(timeIntervalSinceNow: 120)).isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }
}

private extension AgentEvent {
    static func mock(type: AgentEventType, sessionID: String, at timestamp: Date) -> AgentEvent {
        AgentEvent(schemaVersion: 1, id: UUID(), providerID: .claude, type: type, reason: nil,
                   externalSessionID: sessionID, projectName: "P", workingDirectory: nil,
                   terminalContext: nil, timestamp: timestamp)
    }
}

@MainActor
final class CodexApprovalSoundTests: XCTestCase {
    func testMutedCodexApprovalsRemainVisibleWithoutMutingOtherAlerts() {
        let defaults = UserDefaults.standard
        let key = AlertSoundPlayer.codexApprovalsEnabledKey
        let previous = defaults.object(forKey: key)
        defer {
            if let previous { defaults.set(previous, forKey: key) }
            else { defaults.removeObject(forKey: key) }
        }
        defaults.set(false, forKey: key)
        let store = SessionStore()
        var alerts: [AgentSessionState] = []
        store.onStateChange = { alerts.append($0) }
        store.receive(.mock(type: .approvalRequired))
        XCTAssertEqual(store.sortedSessions.first?.state, .approvalRequired)
        XCTAssertTrue(alerts.isEmpty)
        store.receive(.mock(type: .attentionRequired))
        store.receive(.mock(type: .failed))
        store.receive(.mock(type: .turnCompleted, sessionID: "finished"))
        store.receive(.mock(type: .approvalRequired, providerID: .claude))
        XCTAssertEqual(alerts, [.waiting, .failed, .completed, .approvalRequired])
        defaults.set(true, forKey: key)
        store.receive(.mock(type: .approvalRequired))
        XCTAssertEqual(alerts.last, .approvalRequired)
        XCTAssertEqual(alerts.count, 5)
    }
}
