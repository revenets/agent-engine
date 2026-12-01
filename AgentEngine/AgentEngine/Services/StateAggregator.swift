//
//  StateAggregator.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 04.09.2026.
//

struct StateAggregator {
    func globalState<S: Sequence>(for sessions: S) -> AgentSessionState
    where S.Element == AgentSession {
        sessions.map(\.displayState).max(by: { priority($0) < priority($1) }) ?? .idle
    }
    
    private func priority(_ state: AgentSessionState) -> Int {
        switch state {
        case .idle: 0
        case .disconnected: 1
        case .completed: 2
        case .running: 3
        case .failed: 4
        case .waiting: 5
        case .approvalRequired: 6
        }
    }
}
