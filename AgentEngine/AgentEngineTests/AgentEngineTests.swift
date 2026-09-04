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

    func testTurnCompletedChangesRunningSessionToWaiting() {
        let running = makeSession(state: .running)
        let event = makeEvent(type: .turnCompleted)

        let result = StateReducer().reduce(running, event: event)

        XCTAssertEqual(result.state, .waiting)
        XCTAssertEqual(result.waitingSince, event.timestamp)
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
        timestamp: Date = Date(timeIntervalSince1970: 1_700_000_100)
    ) -> AgentEvent {
        AgentEvent(
            schemaVersion: 1,
            id: UUID(),
            providerID: providerID,
            type: type,
            reason: reason,
            externalSessionID: externalSessionID,
            projectName: "Test Project",
            workingDirectory: "/tmp/test-project",
            terminalContext: nil,
            timestamp: timestamp
        )
    }
}
