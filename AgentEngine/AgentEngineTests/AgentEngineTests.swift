//
//  AgentEngineTests.swift
//  AgentEngineTests
//
//  Created by Dmitrij Revenets on 03.09.2026.
//

import Foundation
import XCTest
@testable import AgentEngine

@MainActor
final class AgentEngineTests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    func testTurnCompletedChangesRunningSessionToCompleted() {
        let running = makeSession(state: .running)
        let event = makeEvent(type: .turnCompleted)

        let result = StateReducer().reduce(running, event: event)

        XCTAssertEqual(result.state, .completed)
        XCTAssertFalse(result.needsAction)
        XCTAssertEqual(result.waitingSince, event.timestamp)
    }

    func testOpeningCompletedSessionClearsItAndWorkResumes() {
        let store = SessionStore()
        let done = makeEvent(type: .turnCompleted, timestamp: Date(timeIntervalSince1970: 1_700_000_100))
        store.receive(done)
        store.acknowledge(done.sessionKey)
        XCTAssertEqual(store.sessions[done.sessionKey]?.state, .idle)
        XCTAssertNil(store.sessions[done.sessionKey]?.attentionReason)

        store.receive(makeEvent(type: .workStarted, timestamp: .now.addingTimeInterval(1)))
        XCTAssertEqual(store.sessions[done.sessionKey]?.state, .running)
    }

    func testForkLifecyclePreservesParentStatusAndForegroundEventOrdering() {
        let store = SessionStore()
        let start = Date.now
        let request = makeEvent(type: .attentionRequired, providerID: .claude, timestamp: start)
        store.receive(request, now: start)
        store.acknowledge(request.sessionKey)
        var alerts: [AgentSessionState] = []
        store.onStateChange = { alerts.append($0) }

        for (offset, type) in [AgentEventType.turnCompleted, .failed, .sessionEnded].enumerated() {
            let fork = makeEvent(type: type, providerID: .claude, timestamp: start.addingTimeInterval(Double(offset + 2)),
                                 terminal: TerminalContext(agentProcessID: 4))
            store.receive(fork.backgroundActivity(for: request.externalSessionID, terminal: nil), now: fork.timestamp)
        }
        XCTAssertEqual(store.sessions[request.sessionKey]?.state, .waiting)
        XCTAssertEqual(store.sessions[request.sessionKey]?.isAcknowledged, true)
        XCTAssertEqual(store.sessions[request.sessionKey]?.updatedAt, start)
        XCTAssertEqual(store.sessions[request.sessionKey]?.backgroundActivityAt, start.addingTimeInterval(4))
        XCTAssertTrue(alerts.isEmpty)

        let end = makeEvent(type: .sessionEnded, providerID: .claude, timestamp: start.addingTimeInterval(1))
        store.receive(end, now: end.timestamp)
        store.receive(makeEvent(type: .backgroundActivity, providerID: .claude, timestamp: start.addingTimeInterval(5)))
        XCTAssertNil(store.sessions[request.sessionKey])
    }

    func testIdleClaudeRowCountsBusyForksWithoutChangingTheForegroundState() {
        let store = SessionStore()
        let start = Date.now
        let parent = makeEvent(type: .sessionStarted, providerID: .claude, timestamp: start)
        store.receive(parent)
        func report(_ type: AgentEventType, from pid: Int32, at seconds: TimeInterval) {
            let fork = makeEvent(type: type, providerID: .claude, externalSessionID: "fork-\(pid)",
                                 timestamp: start + seconds, terminal: TerminalContext(agentProcessID: pid))
            store.receive(fork.backgroundActivity(for: parent.externalSessionID, terminal: nil))
        }

        report(.toolStarted, from: 3, at: 3)
        report(.progress, from: 2, at: 2)
        XCTAssertEqual(store.sessions[parent.sessionKey]?.backgroundTaskCount, 2)
        XCTAssertEqual(store.sessions[parent.sessionKey]?.state, .idle)

        report(.turnCompleted, from: 2, at: 4)
        report(.progress, from: 2, at: 3)
        XCTAssertEqual(store.sessions[parent.sessionKey]?.backgroundTaskCount, 1)
        XCTAssertEqual(store.sessions[parent.sessionKey]?.backgroundActivityAt, start + 4)

        store.removeExitedSessions(isRunning: { _, _ in false })
        XCTAssertEqual(store.sessions[parent.sessionKey]?.backgroundTaskCount, 0)
        XCTAssertEqual(store.sessions[parent.sessionKey]?.state, .idle)
        XCTAssertEqual(store.sessions[parent.sessionKey]?.updatedAt, start)
    }

    func testApprovalHasPriorityOverRunning() {
        let sessions = [
            makeSession(state: .running),
            makeSession(state: .approvalRequired)
        ]

        XCTAssertEqual(
            StateAggregator().globalState(for: sessions),
            .approvalRequired
        )
    }

    func testDaemonJobJoinsTheMostRecentlyUsedTabWhenTheProjectHasMultipleTabs() throws {
        let store = SessionStore()
        let start = Date.now
        let first = makeEvent(type: .sessionStarted, providerID: .claude, externalSessionID: "foreground",
                              timestamp: start, terminal: TerminalContext(agentProcessID: 10))
        store.receive(first)
        let second = makeEvent(type: .sessionStarted, providerID: .claude, externalSessionID: "other-tab",
                               timestamp: start + 1, terminal: TerminalContext(agentProcessID: 11))
        store.receive(second)
        let job = ClaudeBackgroundSessions.Report(processID: 42, sessionID: "background", parentSessionID: "old-session",
                                                 workingDirectory: "/tmp/test-project", createdAt: start - 60,
                                                 statusUpdatedAt: start + 1, isWorking: true)
        store.updateClaudeBackgroundSessions([job])

        let rows = store.sortedSessions
        XCTAssertEqual(rows.map(\.id), [first.sessionKey, second.sessionKey])
        XCTAssertEqual(rows.first { $0.id == second.sessionKey }?.backgroundTaskCount, 1)
        XCTAssertEqual(rows.first { $0.id == first.sessionKey }?.backgroundTaskCount, 0)
        XCTAssertEqual(store.globalState, .running)

        store.updateClaudeBackgroundSessions([])
        XCTAssertEqual(store.sortedSessions.map(\.id), [first.sessionKey, second.sessionKey])
        XCTAssertEqual(store.globalState, .idle)
    }

    func testClaudeForkFromAnOldConversationUsesTheOnlyTabForItsProject() throws {
        let store = SessionStore()
        let start = Date.now
        let terminal = TerminalContext(applicationBundleID: "com.apple.Terminal", tty: "/dev/ttys001", agentProcessID: 10)
        let foreground = makeEvent(type: .sessionStarted, providerID: .claude, externalSessionID: "new-conversation",
                                   timestamp: start, terminal: terminal)
        store.receive(foreground)
        store.updateClaudeBackgroundSessions([
            .init(processID: 42, sessionID: "background", parentSessionID: "old-conversation",
                  workingDirectory: "/tmp/test-project", createdAt: start - 60, statusUpdatedAt: start + 1, isWorking: true)
        ])

        XCTAssertEqual(store.sortedSessions.count, 1)
        let row = try XCTUnwrap(store.sortedSessions.first)
        XCTAssertEqual(row.displayState, .running)
        XCTAssertEqual(row.backgroundTaskCount, 1)
        XCTAssertEqual(row.terminalContext, terminal)
        XCTAssertEqual(row.id, foreground.sessionKey)
    }

    func testDaemonJobWithoutParentUsesTheOnlyTabForItsProject() throws {
        let store = SessionStore()
        let start = Date.now
        let terminal = TerminalContext(applicationBundleID: "com.apple.Terminal", tty: "/dev/ttys001", agentProcessID: 10)
        let tab = makeEvent(type: .sessionStarted, providerID: .claude, externalSessionID: "attached-tab",
                            timestamp: start, terminal: terminal)
        store.receive(tab)
        store.updateClaudeBackgroundSessions([
            .init(processID: 42, sessionID: "job", parentSessionID: nil,
                  workingDirectory: "/tmp/test-project", createdAt: start - 60, statusUpdatedAt: start + 1, isWorking: true)
        ])

        let rows = store.sortedSessions
        XCTAssertEqual(rows.map(\.id), [tab.sessionKey])
        XCTAssertEqual(rows.first?.displayState, .running)
        XCTAssertEqual(rows.first?.terminalContext, terminal)
    }

    func testClaudeBackgroundWorkUsesItsParentRowWhenTheConversationMatches() throws {
        let store = SessionStore()
        let start = Date.now
        let foreground = makeEvent(type: .sessionStarted, providerID: .claude, timestamp: start)
        store.receive(foreground)
        let job = ClaudeBackgroundSessions.Report(processID: 42, sessionID: "background",
                                                 parentSessionID: foreground.externalSessionID,
                                                 workingDirectory: "/tmp/test-project", createdAt: start,
                                                 statusUpdatedAt: start + 1, isWorking: true)
        store.updateClaudeBackgroundSessions([job])

        let row = try XCTUnwrap(store.sortedSessions.first)
        XCTAssertEqual(store.sortedSessions.count, 1)
        XCTAssertEqual(row.displayState, .running)
        XCTAssertEqual(row.backgroundTaskCount, 1)
        XCTAssertEqual(store.sessions[foreground.sessionKey]?.state, .idle)

        store.receive(makeEvent(type: .attentionRequired, providerID: .claude, timestamp: start + 2))
        XCTAssertEqual(store.sortedSessions.first?.displayState, .waiting)
        XCTAssertEqual(store.globalState, .waiting)
    }

    func testReducerCreatesNewSessionFromEvent() {
        let event = makeEvent(type: .sessionStarted)
        let result = StateReducer().reduce(nil, event: event)

        XCTAssertEqual(result.id, SessionKey(providerID: .codex, externalSessionID: "test-session"))
        XCTAssertEqual(result.state, .idle)
        XCTAssertEqual(result.projectName, event.projectName)
        XCTAssertEqual(result.createdAt, event.timestamp)
    }

    func testReducerKeepsProjectFromLaunchDirectory() {
        let session = makeSession(state: .running)
        let event = AgentEvent(schemaVersion: 1, id: UUID(), providerID: .codex, type: .progress, reason: nil,
                               externalSessionID: "test-session", projectName: "mobile",
                               workingDirectory: "/tmp/test-project/mobile", terminalContext: nil,
                               timestamp: Date(timeIntervalSince1970: 1_700_000_100))

        let result = StateReducer().reduce(session, event: event)

        XCTAssertEqual(result.projectName, "Test Project")
        XCTAssertEqual(result.workingDirectory, "/tmp/test-project")
    }

    func testReducerKeepsTheTerminalWhenAnEventHasNone() {
        var session = makeSession(state: .idle)
        let terminal = TerminalContext(applicationBundleID: "com.apple.Terminal", tty: "/dev/ttys000", agentProcessID: 9)
        session.terminalContext = terminal

        let result = StateReducer().reduce(session, event: makeEvent(type: .progress))

        XCTAssertEqual(result.terminalContext, terminal)
    }

    func testWorkStartedAndProgressClearWaitingMetadata() {
        let waiting = makeSession(state: .waiting)

        for type in [AgentEventType.workStarted, .progress] {
            let result = StateReducer().reduce(waiting, event: makeEvent(type: type))
            XCTAssertEqual(result.state, .running)
            XCTAssertNil(result.attentionReason)
            XCTAssertNil(result.waitingSince)
        }
    }

    func testAttentionRequiredUsesReasonAndTimestamp() {
        let event = makeEvent(type: .attentionRequired, reason: .question)
        let result = StateReducer().reduce(nil, event: event)

        XCTAssertEqual(result.state, .waiting)
        XCTAssertEqual(result.attentionReason, .question)
        XCTAssertEqual(result.waitingSince, event.timestamp)
    }

    func testApprovalSetsApprovalReason() {
        let result = StateReducer().reduce(nil, event: makeEvent(type: .approvalRequired))

        XCTAssertEqual(result.state, .approvalRequired)
        XCTAssertEqual(result.attentionReason, .approval)
        XCTAssertNotNil(result.waitingSince)
    }

    func testFailureClearsWaitingTimestamp() {
        let result = StateReducer().reduce(makeSession(state: .waiting), event: makeEvent(type: .failed))

        XCTAssertEqual(result.state, .failed)
        XCTAssertEqual(result.attentionReason, .error)
        XCTAssertNil(result.waitingSince)
    }

    func testHandledAndSessionEndedReturnToIdle() {
        for type in [AgentEventType.handled, .sessionEnded] {
            let result = StateReducer().reduce(makeSession(state: .running), event: makeEvent(type: type))
            XCTAssertEqual(result.state, .idle)
            XCTAssertNil(result.attentionReason)
            XCTAssertNil(result.waitingSince)
        }
    }

    func testAgentIdleOnlyStopsRunningSessions() {
        let reducer = StateReducer()
        XCTAssertEqual(reducer.reduce(makeSession(state: .running), event: makeEvent(type: .agentIdle)).state, .idle)
        for state in [AgentSessionState.completed, .waiting, .approvalRequired, .failed] {
            XCTAssertEqual(reducer.reduce(makeSession(state: state), event: makeEvent(type: .agentIdle)).state, state)
        }
    }

    func testBackgroundTasksHoldDoneUntilTheParentConfirmsCompletion() {
        let reducer = StateReducer()
        let started = reducer.reduce(makeSession(state: .running), event: makeEvent(type: .backgroundStarted, agentID: "skill-a"))
        XCTAssertEqual(started.backgroundTaskCount, 1)
        XCTAssertEqual(started.state, .running)

        let stoppedEarly = reducer.reduce(started, event: makeEvent(type: .turnCompleted))
        XCTAssertEqual(stoppedEarly.state, .running)
        XCTAssertTrue(stoppedEarly.mainTurnFinished)

        let another = reducer.reduce(stoppedEarly, event: makeEvent(type: .backgroundStarted, agentID: "skill-b"))
        XCTAssertEqual(another.backgroundTaskCount, 2)

        let oneLeft = reducer.reduce(another, event: makeEvent(type: .backgroundStopped, agentID: "skill-a"))
        XCTAssertEqual(oneLeft.state, .running)
        XCTAssertEqual(oneLeft.backgroundTaskCount, 1)

        let allReturned = reducer.reduce(oneLeft, event: makeEvent(type: .backgroundStopped, agentID: "skill-b"))
        XCTAssertEqual(allReturned.state, .running)
        XCTAssertEqual(allReturned.backgroundTaskCount, 0)
        XCTAssertEqual(reducer.reduce(allReturned, event: makeEvent(type: .agentIdle)).state, .completed)

        let resumed = reducer.reduce(allReturned, event: makeEvent(type: .progress))
        XCTAssertEqual(resumed.state, .running)
        XCTAssertFalse(resumed.mainTurnFinished)
        let done = reducer.reduce(resumed, event: makeEvent(type: .turnCompleted))
        XCTAssertEqual(done.state, .completed)
        XCTAssertEqual(done.backgroundTaskCount, 0)
    }

    func testBackgroundTaskDoesNotHideARequestForTheUser() {
        let reducer = StateReducer()
        let waiting = reducer.reduce(
            makeSession(state: .running),
            event: makeEvent(type: .backgroundStarted, agentID: "skill-a")
        )
        let stillWaiting = reducer.reduce(waiting, event: makeEvent(type: .attentionRequired))
        XCTAssertEqual(stillWaiting.state, .waiting)
        XCTAssertEqual(stillWaiting.backgroundTaskCount, 1)

        let finished = reducer.reduce(stillWaiting, event: makeEvent(type: .backgroundStopped, agentID: "skill-a"))
        XCTAssertEqual(finished.state, .waiting)
        XCTAssertEqual(finished.backgroundTaskCount, 0)
    }

    func testNewWorkClearsAFinishedTurnWhileABackgroundTaskRemains() {
        let reducer = StateReducer()
        var session = reducer.reduce(makeSession(state: .running), event: makeEvent(type: .backgroundStarted, agentID: "skill-a"))
        session = reducer.reduce(session, event: makeEvent(type: .turnCompleted))
        session = reducer.reduce(session, event: makeEvent(type: .workStarted))
        session = reducer.reduce(session, event: makeEvent(type: .backgroundStopped, agentID: "skill-a"))
        XCTAssertEqual(session.state, .running)
        XCTAssertFalse(session.mainTurnFinished)
    }

    func testShellsStayListedAfterTheTurnAndClearOnTheNextStop() {
        let reducer = StateReducer()
        let finished = reducer.reduce(makeSession(state: .running, providerID: .claude),
                                      event: makeEvent(type: .turnCompleted, providerID: .claude, shellTaskIDs: ["bdykqkf43"]))
        XCTAssertEqual(finished.state, .completed)
        XCTAssertEqual(finished.shellTaskIDs, ["bdykqkf43"])

        let stillThere = reducer.reduce(finished, event: makeEvent(type: .workStarted, providerID: .claude))
        XCTAssertEqual(stillThere.shellTaskIDs, ["bdykqkf43"])

        let cleared = reducer.reduce(stillThere, event: makeEvent(type: .turnCompleted, providerID: .claude, shellTaskIDs: []))
        XCTAssertEqual(cleared.shellTaskIDs, [])
    }

    func testLateShellHooksReconcileWithoutRewindingTheForegroundState() throws {
        let store = SessionStore()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        func event(_ type: AgentEventType, at seconds: TimeInterval, ids: [String]? = nil,
                   change: TaskChange? = nil) -> AgentEvent {
            makeEvent(type: type, providerID: .claude, timestamp: start.addingTimeInterval(seconds),
                      shellTaskIDs: ids, shellTaskChange: change)
        }

        let started = event(.sessionStarted, at: 0)
        let key = started.sessionKey
        store.receive(started)
        store.receive(event(.progress, at: 30))
        store.receive(event(.progress, at: 10, change: .started("baaaaaaaa")))
        store.receive(event(.progress, at: 20, change: .started("bbbbbbbbb")))
        XCTAssertEqual(store.sessions[key]?.shellTaskIDs, ["baaaaaaaa", "bbbbbbbbb"])

        store.receive(event(.turnCompleted, at: 15, ids: []))
        store.receive(event(.turnCompleted, at: 14, ids: ["baaaaaaaa"]))
        XCTAssertEqual(store.sessions[key]?.shellTaskIDs, ["bbbbbbbbb"])
        XCTAssertEqual(store.sessions[key]?.state, .running)
        XCTAssertEqual(store.sessions[key]?.updatedAt, start.addingTimeInterval(30))

        store.receive(event(.progress, at: 25, change: .stopped("bbbbbbbbb")))
        store.receive(event(.progress, at: 20, change: .started("bbbbbbbbb")))
        store.receive(event(.turnCompleted, at: 24, ids: ["bbbbbbbbb"]))
        let session = try XCTUnwrap(store.sessions[key])
        XCTAssertTrue(session.shellTaskIDs.isEmpty)
        XCTAssertEqual(session.state, .running)
    }

    func testSubagentProgressOnlyClearsApproval() {
        let reducer = StateReducer()
        XCTAssertEqual(reducer.reduce(makeSession(state: .approvalRequired), event: makeEvent(type: .subagentProgress)).state, .running)
        for state in [AgentSessionState.completed, .waiting, .idle] {
            XCTAssertEqual(reducer.reduce(makeSession(state: state), event: makeEvent(type: .subagentProgress)).state, state)
        }
    }

    func testAcknowledgementSurvivesEventsThatDoNotChangeState() {
        let store = SessionStore()
        let event = makeEvent(type: .attentionRequired, timestamp: Date(timeIntervalSince1970: 1_700_000_100))
        store.receive(event)
        store.acknowledge(event.sessionKey)

        store.receive(makeEvent(type: .subagentProgress, timestamp: Date(timeIntervalSince1970: 1_700_000_200)))
        XCTAssertEqual(store.sessions[event.sessionKey]?.isAcknowledged, true)
    }

    func testOldSessionFileDecodesWithoutBackgroundFields() throws {
        let session = makeSession(state: .running)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(session)) as? [String: Any])
        object.removeValue(forKey: "backgroundAgentIDs")
        object.removeValue(forKey: "mainTurnFinished")
        object.removeValue(forKey: "shellTaskIDs")
        object.removeValue(forKey: "shellTaskTracking")
        let decoded = try JSONDecoder().decode(AgentSession.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(decoded.backgroundAgentIDs, [])
        XCTAssertEqual(decoded.shellTaskIDs, [])
        XCTAssertNil(decoded.shellTaskTracking)
        XCTAssertFalse(decoded.mainTurnFinished)
        XCTAssertEqual(decoded.state, .running)
    }

    func testMenuBarIconShowsPlayWhileWorkingAndDotWhenSomeoneIsWaiting() {
        XCTAssertEqual(MenuBarGlyph.mark(for: .running), .working)
        XCTAssertEqual(MenuBarGlyph.mark(for: .idle), .plain)
        XCTAssertEqual(MenuBarGlyph.mark(for: .completed), .plain)

        let mixed = StateAggregator().globalState(for: [
            makeSession(state: .running, externalSessionID: "working"),
            makeSession(state: .waiting, externalSessionID: "waiting")
        ])
        XCTAssertEqual(MenuBarGlyph.mark(for: mixed), .attention)
        XCTAssertEqual(MenuBarGlyph.mark(for: .approvalRequired), .attention)
        XCTAssertEqual(MenuBarGlyph.mark(for: .failed), .attention)
    }

    func testAggregatorPriorityCoversAllStates() {
        let states: [(AgentSessionState, AgentSessionState)] = [
            (.approvalRequired, .waiting), (.waiting, .failed), (.failed, .running),
            (.running, .completed), (.completed, .disconnected), (.disconnected, .idle)
        ]
        for (higher, lower) in states {
            XCTAssertEqual(StateAggregator().globalState(for: [makeSession(state: lower), makeSession(state: higher)]), higher)
        }
    }

    func testStoreAppliesEachEventIDOnlyOnce() {
        let store = SessionStore()
        let event = makeEvent(type: .workStarted)
        store.receive(event)
        store.receive(event)

        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(store.sessions.values.first?.lastEventID, event.id)
    }

    func testApprovalSurvivesParallelToolFinishing() {
        func event(_ type: AgentEventType, tool: String?) -> AgentEvent {
            var event = makeEvent(type: type)
            event.toolUseID = tool
            return event
        }
        let reducer = StateReducer()
        var session = reducer.reduce(nil, event: event(.workStarted, tool: nil))
        session = reducer.reduce(session, event: event(.toolStarted, tool: "cat"))
        session = reducer.reduce(session, event: event(.toolStarted, tool: "curl"))
        session = reducer.reduce(session, event: event(.approvalRequired, tool: nil))

        session = reducer.reduce(session, event: event(.progress, tool: "cat"))
        XCTAssertEqual(session.state, .approvalRequired)

        session = reducer.reduce(session, event: event(.progress, tool: "curl"))
        XCTAssertEqual(session.state, .running)
        XCTAssertNil(session.approvalToolID)
    }

    func testApprovalWithoutKnownToolClearsOnAnyProgress() {
        let reducer = StateReducer()
        var session = reducer.reduce(nil, event: makeEvent(type: .approvalRequired))
        var progress = makeEvent(type: .progress)
        progress.toolUseID = "other"
        session = reducer.reduce(session, event: progress)
        XCTAssertEqual(session.state, .running)
    }

    func testStoreReportsFreshStateChangesOnly() {
        let store = SessionStore()
        var reported: [AgentSessionState] = []
        store.onStateChange = { reported.append($0) }
        let start = Date(timeIntervalSince1970: 1_700_000_100)

        store.receive(makeEvent(type: .workStarted, timestamp: start), now: start)
        store.receive(makeEvent(type: .progress, timestamp: start + 1), now: start + 1)
        store.receive(makeEvent(type: .turnCompleted, timestamp: start + 2), now: start + 2)
        store.receive(makeEvent(type: .failed, timestamp: start + 3), now: start + 600)

        XCTAssertEqual(reported, [.running, .completed])
    }

    func testStoreRejectsOlderEvents() {
        let store = SessionStore()
        let newer = makeEvent(type: .workStarted, timestamp: Date(timeIntervalSince1970: 1_700_000_200))
        let older = makeEvent(type: .failed, timestamp: Date(timeIntervalSince1970: 1_700_000_100))
        store.receive(newer)
        store.receive(older)

        XCTAssertEqual(store.sessions.values.first?.state, .running)
    }

    func testStoreKeepsProvidersSeparate() {
        let store = SessionStore()
        store.receive(makeEvent(type: .workStarted, providerID: .codex))
        store.receive(makeEvent(type: .workStarted, providerID: .claude))

        XCTAssertEqual(store.sessions.count, 2)
        XCTAssertEqual(Set(store.sessions.keys.map(\.providerID)), [.claude, .codex])
    }

    func testStoreMarkHandledClearsAttention() {
        let store = SessionStore()
        let event = makeEvent(type: .approvalRequired)
        store.receive(event)
        store.markHandled(event.sessionKey)

        XCTAssertEqual(store.sessions[event.sessionKey]?.state, .idle)
        XCTAssertEqual(store.sessions[event.sessionKey]?.needsAction, false)
    }

    func testSessionEndedRemovesSessionAndRejectsLateEvents() {
        let store = SessionStore()
        store.receive(makeEvent(type: .workStarted, timestamp: Date(timeIntervalSince1970: 1_700_000_100)))
        store.receive(makeEvent(type: .sessionEnded, timestamp: Date(timeIntervalSince1970: 1_700_000_200)))
        XCTAssertTrue(store.sessions.isEmpty)

        store.receive(makeEvent(type: .attentionRequired, timestamp: Date(timeIntervalSince1970: 1_700_000_150)))
        XCTAssertTrue(store.sessions.isEmpty)

        store.receive(makeEvent(type: .workStarted, timestamp: Date(timeIntervalSince1970: 1_700_000_300)))
        XCTAssertEqual(store.sessions.count, 1)
    }

    func testAcknowledgeSilencesUntilNextEvent() {
        let store = SessionStore()
        let event = makeEvent(type: .attentionRequired, timestamp: Date(timeIntervalSince1970: 1_700_000_100))
        store.receive(event)
        store.acknowledge(event.sessionKey)

        XCTAssertEqual(store.sessions[event.sessionKey]?.isAcknowledged, true)
        XCTAssertEqual(store.sessions[event.sessionKey]?.state, .waiting)

        store.receive(makeEvent(type: .approvalRequired, timestamp: Date(timeIntervalSince1970: 1_700_000_200)))
        XCTAssertEqual(store.sessions[event.sessionKey]?.isAcknowledged, false)
    }

    func testAcknowledgeIgnoresSessionsThatDoNotNeedAction() {
        let store = SessionStore()
        let event = makeEvent(type: .workStarted)
        store.receive(event)
        store.acknowledge(event.sessionKey)

        XCTAssertEqual(store.sessions[event.sessionKey]?.isAcknowledged, false)
    }

    func testSortedSessionsKeepCreationOrder() {
        let store = SessionStore()
        store.receive(makeEvent(type: .workStarted, providerID: .codex, timestamp: Date(timeIntervalSince1970: 1_700_000_100)))
        store.receive(makeEvent(type: .workStarted, providerID: .claude, timestamp: Date(timeIntervalSince1970: 1_700_000_200)))
        store.receive(makeEvent(type: .attentionRequired, providerID: .codex, timestamp: Date(timeIntervalSince1970: 1_700_000_300)))

        XCTAssertEqual(store.sortedSessions.map(\.id.providerID), [.codex, .claude])
    }

    func testSettingsLanguageSwitchesBetweenEnglishGermanAndUkrainian() {
        let defaults = UserDefaults.standard
        let stored = defaults.string(forKey: AppLanguage.storageKey)
        let appleLanguages = defaults.object(forKey: "AppleLanguages")
        defer {
            if let stored {
                defaults.set(stored, forKey: AppLanguage.storageKey)
            } else {
                defaults.removeObject(forKey: AppLanguage.storageKey)
            }
            if let appleLanguages {
                defaults.set(appleLanguages, forKey: "AppleLanguages")
            } else {
                defaults.removeObject(forKey: "AppleLanguages")
            }
            AppLanguage.applyStored()
            if let appleLanguages {
                defaults.set(appleLanguages, forKey: "AppleLanguages")
            } else {
                defaults.removeObject(forKey: "AppleLanguages")
            }
        }

        AppLanguage.uk.apply()
        XCTAssertEqual(localized("General"), "Загальні")
        XCTAssertEqual(AppLanguage.uk.string("General"), "Загальні")
        XCTAssertEqual(AppLanguage.uk.string("Language"), "Мова")
        XCTAssertEqual(AppLanguage.uk.string("Connected · %@", "/tmp/hooks.json"), "Підключено · /tmp/hooks.json")
        AppLanguage.de.apply()
        XCTAssertEqual(localized("General"), "Allgemein")
        XCTAssertEqual(AppLanguage.de.string("Language"), "Sprache")
        AppLanguage.en.apply()
        XCTAssertEqual(localized("General"), "General")
        XCTAssertEqual(AppLanguage.en.string("Language"), "Language")
    }

    func testSessionsAreSectionedByProvider() {
        var first = makeSession(state: .running, providerID: .claude, externalSessionID: "a",
                                timestamp: Date(timeIntervalSince1970: 1))
        first.projectName = "smartcoach"
        var second = makeSession(state: .running, providerID: .codex, externalSessionID: "b",
                                 timestamp: Date(timeIntervalSince1970: 2))
        second.projectName = "codex-app"
        var third = makeSession(state: .waiting, providerID: .claude, externalSessionID: "c",
                                timestamp: Date(timeIntervalSince1970: 3))
        third.projectName = "piparo"

        let groups = SessionGroups.make(from: [first, second, third])

        XCTAssertEqual(groups.map(\.providerID), [.claude, .codex])
        XCTAssertEqual(groups[0].sessions.map(\.projectName), ["smartcoach", "piparo"])
        XCTAssertEqual(groups[1].sessions.map(\.projectName), ["codex-app"])
    }

    private func localized(_ key: String) -> String {
        Bundle.main.localizedString(forKey: key, value: key, table: nil)
    }

}



private extension AgentEngineTests {
    func makeSession(
        state: AgentSessionState,
        providerID: ProviderID = .codex,
        externalSessionID: String = "test-session",
        timestamp: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> AgentSession {
        let needsAttention = state == .waiting || state == .approvalRequired

        return AgentSession(
            id: SessionKey(
                providerID: providerID,
                externalSessionID: externalSessionID
            ),
            projectName: "Test Project",
            workingDirectory: "/tmp/test-project",
            state: state,
            attentionReason: needsAttention ? .unknown : nil,
            terminalContext: nil,
            createdAt: timestamp,
            updatedAt: timestamp,
            waitingSince: needsAttention ? timestamp : nil,
            lastEventID: nil
        )
    }

    func makeEvent(
        type: AgentEventType,
        providerID: ProviderID = .codex,
        externalSessionID: String = "test-session",
        reason: AttentionReason? = nil,
        timestamp: Date = Date(timeIntervalSince1970: 1_700_000_100),
        id: UUID = UUID(),
        agentID: String? = nil,
        shellTaskIDs: [String]? = nil,
        shellTaskChange: TaskChange? = nil,
        terminal: TerminalContext? = nil
    ) -> AgentEvent {
        AgentEvent(
            schemaVersion: 1,
            id: id,
            providerID: providerID,
            type: type,
            reason: reason,
            externalSessionID: externalSessionID,
            projectName: "Test Project",
            workingDirectory: "/tmp/test-project",
            terminalContext: terminal,
            timestamp: timestamp,
            agentID: agentID,
            shellTaskIDs: shellTaskIDs,
            shellTaskChange: shellTaskChange
        )
    }
}

private extension AgentEvent {
    var sessionKey: SessionKey {
        SessionKey(providerID: providerID, externalSessionID: externalSessionID)
    }
}

nonisolated final class WidgetPlacementTests: XCTestCase {
    private let laptop = CGRect(x: 0, y: 0, width: 1512, height: 950)
    private let monitor = CGRect(x: 1512, y: -200, width: 2560, height: 1415)

    func testPlacementKeepsTheNearestCornerOnAnotherDisplay() {
        let frame = CGRect(x: 1512 - 12 - 300, y: 950 - 12 - 200, width: 300, height: 200)
        let placement = WidgetPlacement(frame: frame, in: laptop)

        XCTAssertTrue(placement.anchorsRight)
        XCTAssertTrue(placement.anchorsTop)
        XCTAssertEqual(placement.origin(for: frame.size, in: monitor),
                       CGPoint(x: monitor.maxX - 12 - 300, y: monitor.maxY - 12 - 200))
    }

    func testBottomLeftPlacementGrowsUpwardAndStaysInsideASmallerDisplay() {
        let placement = WidgetPlacement(frame: CGRect(x: 1600, y: -150, width: 300, height: 200), in: monitor)

        XCTAssertFalse(placement.anchorsRight)
        XCTAssertFalse(placement.anchorsTop)
        XCTAssertEqual(placement.origin(for: CGSize(width: 300, height: 400), in: laptop), CGPoint(x: 88, y: 50))
        XCTAssertEqual(placement.origin(for: CGSize(width: 300, height: 2000), in: laptop).y, laptop.maxY - 2000)
    }

    func testPlacementRoundTripsThroughDefaults() {
        let placement = WidgetPlacement(anchorsRight: true, anchorsTop: false, horizontalInset: 12, verticalInset: 40)
        XCTAssertEqual(WidgetPlacement(dictionary: placement.dictionary), placement)
        XCTAssertNil(WidgetPlacement(dictionary: [:]))
    }
}
