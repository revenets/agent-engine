//
//  SessonStore.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 07.09.2026.
//

import Combine
import Foundation

@MainActor
final class SessionStore: ObservableObject {
    @Published private(set) var sessions: [SessionKey: AgentSession] = [:]
    
    private var acceptedEventDs = Set<UUID>()
    private let reducer = StateReducer()
    private let aggregator = StateAggregator()
    
    var sortedSessons: [AgentSession] {
        sessions.values.sorted { $0.updatedAt > $1.updatedAt }
    }
    
    var globalState: AgentSessionState {
        aggregator.globalState(for: sessions.values)
    }
    
    func receive(_ event: AgentEvent) {
        guard event.schemaVersion == 1 else { return }
        guard !acceptedEventDs.contains(event.id) else { return }
        
        let key = SessionKey(providerID: event.providerID, externalSessionID: event.externalSessionID)
        
        if let current = sessions[key], event.timestamp < current.updatedAt { return }
        
        acceptedEventDs.insert(event.id)
        sessions[key] = reducer.reduce(sessions[key], event: event)
    }
    
    func markHandled(_ key: SessionKey) {
        guard var session = sessions[key] else { return }
        session.state = .idle
        session.attentionReason = nil
        session.waitingSince = nil
        session.updatedAt = .now
        sessions[key] = session
    }
}
