//
//  DebugEventFactory.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 08.09.2026.
//
#if DEBUG
import Foundation

extension AgentEvent {
    static func mock(type: AgentEventType, providerID: ProviderID = .codex, sessionID: String = "demo-session") -> AgentEvent {
        AgentEvent(
            schemaVersion: 1, id: UUID(), providerID: providerID, type: type, reason: type == .approvalRequired ? .approval : .turnCompleted, externalSessionID: sessionID, projectName: "Demo project", workingDirectory: nil, terminalContext: nil, timestamp: .now
        )
    }
}
#endif
