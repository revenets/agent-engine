//
//  SessionStore.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 07.09.2026.
//

import Combine
import Foundation

@MainActor
final class SessionStore: ObservableObject {
    static let runningTimeout: TimeInterval = 30 * 60
    static let sessionLifetime: TimeInterval = 12 * 60 * 60
    private static let saveDelay: Duration = .seconds(1)
    private static let alertFreshness: TimeInterval = 60

    /// Called when an event moves a session into a new state or raises a fresh alert.
    var onStateChange: ((AgentSessionState) -> Void)?

    @Published private(set) var sessions: [SessionKey: AgentSession] = [:] {
        didSet { scheduleSave() }
    }
    private var endedAt: [SessionKey: Date] = [:]
    private let reducer = StateReducer()
    private let aggregator = StateAggregator()
    private let persistence: SessionPersistence?
    private var pendingSave: Task<Void, Never>?
    
    init(persistence: SessionPersistence? = nil) {
        self.persistence = persistence
        if let persistence {
            sessions = Dictionary(persistence.load().map { ($0.id, Self.migrated($0)) }, uniquingKeysWith: { $1 })
        }
    }
    
    /// Earlier builds stored finished turns as `waiting`.
    private static func migrated(_ session: AgentSession) -> AgentSession {
        var session = session
        if session.state == .waiting, session.attentionReason == .turnCompleted {
            session.state = .completed
        }
        return session
    }
    
    var sortedSessions: [AgentSession] {
        sessions.values.sorted { $0.createdAt < $1.createdAt }
    }
    
    var globalState: AgentSessionState {
        aggregator.globalState(for: sessions.values)
    }
    
    func receive(_ event: AgentEvent, now: Date = .now) {
        guard event.schemaVersion == 1 else { return }
        
        let key = SessionKey(providerID: event.providerID, externalSessionID: event.externalSessionID)
        
        if let current = sessions[key], event.timestamp < current.updatedAt || event.id == current.lastEventID { return }
        if let ended = endedAt[key], event.timestamp <= ended { return }
        
        if event.type == .sessionEnded {
            endedAt[key] = event.timestamp
            sessions[key] = nil
            return
        }
        endedAt[key] = nil
        let previous = sessions[key]
        let updated = reducer.reduce(previous, event: event)
        sessions[key] = updated

        let isNewAlert = [.attentionRequired, .approvalRequired, .failed, .turnCompleted].contains(event.type)
        // Events replayed from the inbox after a restart are old news.
        if isNewAlert || updated.state != previous?.state, now.timeIntervalSince(event.timestamp) < Self.alertFreshness {
            onStateChange?(updated.state)
        }
    }
    
    /// Called when the user opens a session's terminal: a finished turn is cleared, an open request stops blinking.
    func acknowledge(_ key: SessionKey) {
        guard let session = sessions[key] else { return }
        if session.state == .completed {
            markHandled(key)
        } else if session.needsAction {
            sessions[key]?.isAcknowledged = true
        }
    }
    
    func markHandled(_ key: SessionKey) {
        guard var session = sessions[key] else { return }
        session.state = .idle
        session.attentionReason = nil
        session.waitingSince = nil
        session.isAcknowledged = false
        session.backgroundAgentIDs = []
        session.mainTurnFinished = false
        session.updatedAt = .now
        sessions[key] = session
    }
    
    func remove(_ key: SessionKey) {
        sessions[key] = nil
    }
    
    /// Agents killed without a `SessionEnd` hook would otherwise stay listed forever.
    func expireStaleSessions(now: Date = .now) {
        var updated = sessions
        for (key, session) in sessions {
            let silence = now.timeIntervalSince(session.updatedAt)
            if silence > Self.sessionLifetime {
                updated[key] = nil
            } else if session.state == .running, silence > Self.runningTimeout {
                updated[key]?.state = .disconnected
            }
        }
        if updated != sessions { sessions = updated }
        endedAt = endedAt.filter { now.timeIntervalSince($0.value) < Self.sessionLifetime }
    }
    
    /// Drops sessions whose agent process has exited, e.g. after Ctrl+C, when `SessionEnd` comes late or never.
    /// A forked background copy is not a session of its own, so `isUserSession` drops it while its process lives.
    func removeExitedSessions(now: Date = .now,
                              isRunning: (_ processID: Int32, _ providerID: ProviderID) -> Bool,
                              isUserSession: (_ processID: Int32) -> Bool = { _ in true }) {
        let exited = sessions.values.filter { session in
            guard let pid = session.terminalContext?.agentProcessID else { return false }
            return !isRunning(pid, session.id.providerID) || !isUserSession(pid)
        }
        guard !exited.isEmpty else { return }
        var updated = sessions
        for session in exited {
            updated[session.id] = nil
            endedAt[session.id] = now
        }
        sessions = updated
    }

    /// Writes pending changes immediately; called before the app quits.
    func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        persistence?.save(Array(sessions.values))
    }
    
    /// Hooks can fire several times a second, so writes are coalesced.
    private func scheduleSave() {
        guard persistence != nil, pendingSave == nil else { return }
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }
}
