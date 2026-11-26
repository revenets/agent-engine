//
//  StateReducer.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 04.09.2026.
//

import Foundation

struct StateReducer {
    func reduce(_ existing: AgentSession?, event: AgentEvent) -> AgentSession {
        var session = existing ?? AgentSession(
            id: SessionKey(providerID: event.providerID, externalSessionID: event.externalSessionID),
            projectName: event.projectName,
            workingDirectory: event.workingDirectory,
            state: .idle,
            attentionReason: nil,
            terminalContext: event.terminalContext,
            createdAt: event.timestamp,
            updatedAt: event.timestamp,
            waitingSince: nil,
            lastEventID: nil
        )
        
        session.projectName = event.projectName
        session.workingDirectory = event.workingDirectory
        session.terminalContext = event.terminalContext
        session.updatedAt = event.timestamp
        session.lastEventID = event.id
        let previousState = session.state
        
        switch event.type {
        case .sessionStarted:
            session.state = .idle
        case .workStarted, .progress:
            session.state = .running
            session.attentionReason = nil
            session.waitingSince = nil
        case .subagentProgress:
            if session.state == .approvalRequired {
                session.state = .running
                session.attentionReason = nil
                session.waitingSince = nil
            }
        case .agentIdle:
            if session.state == .running || session.state == .disconnected {
                session.state = .idle
            }
        case .attentionRequired:
            session.state = .waiting
            session.attentionReason = event.reason ?? .unknown
            session.waitingSince = event.timestamp
        case .turnCompleted:
            session.state = .completed
            session.attentionReason = .turnCompleted
            session.waitingSince = event.timestamp
        case .approvalRequired:
            session.state = .approvalRequired
            session.attentionReason = .approval
            session.waitingSince = event.timestamp
        case .failed:
            session.state = .failed
            session.attentionReason = .error
            session.waitingSince = nil
        case .sessionEnded, .handled:
            session.state = .idle
            session.attentionReason = nil
            session.waitingSince = nil
        }
        
        let isNewAlert = [.attentionRequired, .approvalRequired, .failed].contains(event.type)
        if session.state != previousState || isNewAlert {
            session.isAcknowledged = false
        }
        
        return session
    }
}
