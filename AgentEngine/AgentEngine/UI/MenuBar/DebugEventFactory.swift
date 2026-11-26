//
//  DebugEventFactory.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 08.09.2026.
//
#if DEBUG
import Foundation

extension AgentEvent {
    static func mock(type: AgentEventType, providerID: ProviderID = .codex, sessionID: String = "demo-session", projectName: String = "Demo project", terminalBundleID: String = "com.apple.Terminal") -> AgentEvent {
        let reason: AttentionReason? = switch type {
        case .attentionRequired: .question
        case .approvalRequired: .approval
        case .turnCompleted: .turnCompleted
        case .failed: .error
        default: nil
        }
        return AgentEvent(
            schemaVersion: 1, id: UUID(), providerID: providerID, type: type, reason: reason, externalSessionID: sessionID, projectName: projectName, workingDirectory: nil, terminalContext: TerminalContext(applicationBundleID: terminalBundleID, tty: nil), timestamp: .now
        )
    }
}
#endif
