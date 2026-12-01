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
        
        // Later events report wherever the agent has `cd`-ed to; the project is where it was launched.
        session.terminalContext = event.terminalContext
        session.updatedAt = event.timestamp
        session.lastEventID = event.id
        let previousState = session.state

        if [.progress, .subagentProgress].contains(event.type), let tool = event.toolUseID {
            if session.lastStartedToolID == tool { session.lastStartedToolID = nil }
            // A parallel tool finished while the user is still being asked about another one.
            if session.state == .approvalRequired, let pending = session.approvalToolID, pending != tool {
                return session
            }
        }
        if event.type != .toolStarted { session.approvalToolID = nil }
        if [.sessionStarted, .workStarted, .turnCompleted, .failed, .handled].contains(event.type) {
            session.lastStartedToolID = nil
        }

        switch event.type {
        case .toolStarted:
            session.lastStartedToolID = event.toolUseID
        case .sessionStarted:
            session.backgroundAgentIDs = []
            session.shellTaskIDs = []
            session.mainTurnFinished = false
            session.state = .idle
        case .workStarted, .progress:
            session.mainTurnFinished = false
            session.state = .running
            session.attentionReason = nil
            session.waitingSince = nil
        case .subagentProgress:
            if session.state == .approvalRequired {
                session.state = .running
                session.attentionReason = nil
                session.waitingSince = nil
            }
        case .backgroundStarted:
            if let id = event.agentID { session.backgroundAgentIDs.insert(id) }
            guard !session.state.needsAction else { break }
            session.state = .running
            session.attentionReason = nil
            session.waitingSince = nil
        case .backgroundStopped:
            if let id = event.agentID { session.backgroundAgentIDs.remove(id) }
            replaceShells(&session, with: event.shellTaskIDs)
            settleFinishedTurn(&session, at: event.timestamp)
        case .agentIdle:
            guard session.backgroundAgentIDs.isEmpty else { break }
            if session.state == .running || session.state == .disconnected {
                session.state = .idle
            }
        case .attentionRequired:
            session.state = .waiting
            session.attentionReason = event.reason ?? .unknown
            session.waitingSince = event.timestamp
        case .turnCompleted:
            session.mainTurnFinished = true
            replaceShells(&session, with: event.shellTaskIDs)
            settleFinishedTurn(&session, at: event.timestamp)
        case .approvalRequired:
            session.approvalToolID = session.lastStartedToolID
            session.state = .approvalRequired
            session.attentionReason = .approval
            session.waitingSince = event.timestamp
        case .failed:
            session.state = .failed
            session.attentionReason = .error
            session.waitingSince = nil
        case .sessionEnded, .handled:
            session.backgroundAgentIDs = []
            session.mainTurnFinished = false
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

    /// A Stop hook's shell list replaces the previous one. Other events leave the shells alone.
    private func replaceShells(_ session: inout AgentSession, with ids: [String]?) {
        if let ids { session.shellTaskIDs = Set(ids) }
    }

    /// Done is withheld while a background skill is still running. A request that needs the user stays as it is.
    private func settleFinishedTurn(_ session: inout AgentSession, at timestamp: Date) {
        guard session.mainTurnFinished, !session.state.needsAction else { return }
        if session.backgroundAgentIDs.isEmpty {
            session.state = .completed
            session.attentionReason = .turnCompleted
            session.waitingSince = timestamp
        } else {
            session.state = .running
            session.attentionReason = nil
            session.waitingSince = nil
        }
    }
}
