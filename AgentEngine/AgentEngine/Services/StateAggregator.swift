//
//  StateAggregator.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 04.09.2026.
//

struct StateAggregator {
    func globalState<S: Sequence>(for sessions: S) -> AgentSessionState
    where S.Element == AgentSession {
        sessions.map(\.state).max(by: { priority($0) < priority($1) }) ?? .idle
    }
    
    private func priority(_ state: AgentSessionState) -> Int {
        switch state {
        case .idle: 0
        case .disconnected: 1
        case .running: 2
        case .failed: 3
        case .waiting: 4
        case .approvalRequired: 5
        }
    }
}
