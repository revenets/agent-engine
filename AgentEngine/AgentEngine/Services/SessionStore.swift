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
    @Published private(set) var claudeBackgroundSessions: [ClaudeBackgroundSessions.Report] = []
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
        // Older builds counted foreground subagents too. Fresh hooks rebuild this set with confirmed IDs.
        if session.backgroundAgentTracking == nil { session.backgroundAgentIDs = [] }
        return session
    }
    
    var sortedSessions: [AgentSession] {
        var visible = sessions
        for report in claudeBackgroundSessions {
            let key = SessionKey(providerID: .claude, externalSessionID: report.sessionID)
            if visible[key] != nil { continue }

            if let key = displayParent(for: report), var row = visible[key] {
                var forks = row.claudeForks ?? [:]
                // The registry PID can be a wrapper around the worker that sends hooks.
                let pid = forks.first { $0.value.sessionID == report.sessionID }?.key ?? report.processID
                var fork = forks[pid] ?? .init(isWorking: report.isWorking, updatedAt: report.statusUpdatedAt)
                if report.statusUpdatedAt >= fork.updatedAt {
                    fork.isWorking = report.isWorking
                    fork.updatedAt = report.statusUpdatedAt
                }
                fork.sessionID = report.sessionID
                fork.workingDirectory = fork.workingDirectory ?? report.workingDirectory
                forks[pid] = fork
                row.claudeForks = forks
                visible[row.id] = row
            } else if report.isWorking {
                visible[key] = AgentSession(id: key, projectName: HookEventMapper.projectName(for: report.workingDirectory),
                                            workingDirectory: report.workingDirectory, state: .running,
                                            createdAt: report.createdAt, updatedAt: report.statusUpdatedAt,
                                            isClaudeBackground: true)
            }
        }
        return visible.values.sorted { $0.createdAt < $1.createdAt }
    }

    private func displayParent(for report: ClaudeBackgroundSessions.Report) -> SessionKey? {
        guard let parentID = report.parentSessionID else { return nil }
        let parent = SessionKey(providerID: .claude, externalSessionID: parentID)
        if sessions[parent] != nil { return parent }

        // A resumed project can have a new conversation ID. Group the work with its tab only when that tab is unique.
        let project = URL(fileURLWithPath: report.workingDirectory).resolvingSymlinksInPath().path
        let candidates = sessions.values.filter { session in
            guard session.id.providerID == .claude, let directory = session.workingDirectory else { return false }
            return URL(fileURLWithPath: directory).resolvingSymlinksInPath().path == project
        }
        guard candidates.count == 1, let terminal = candidates.first, terminal.terminalContext?.agentProcessID != nil else { return nil }
        return terminal.id
    }
    
    var globalState: AgentSessionState {
        aggregator.globalState(for: sortedSessions)
    }

    func updateClaudeBackgroundSessions(_ reports: [ClaudeBackgroundSessions.Report]) {
        if reports != claudeBackgroundSessions { claudeBackgroundSessions = reports }
    }

    func reconcileClaudeInterruption(_ snapshot: AgentSession) {
        guard var session = sessions[snapshot.id], session.id.providerID == .claude,
              session.state == .running, session.lastEventID == snapshot.lastEventID,
              session.updatedAt == snapshot.updatedAt, !session.mainTurnFinished,
              session.backgroundAgentIDs.isEmpty else { return }
        session.state = .idle
        session.lastStartedToolID = nil
        sessions[session.id] = session
    }
    
    func receive(_ event: AgentEvent, now: Date = .now) {
        guard event.schemaVersion == 1 else { return }
        
        let key = SessionKey(providerID: event.providerID, externalSessionID: event.externalSessionID)
        if event.type == .modelRequestCompleted,
           sessions[key]?.state != .approvalRequired, sessions[key]?.state != .failed { return }

        if event.type == .backgroundActivity {
            guard let session = sessions[key], event.timestamp >= session.createdAt else { return }
            let updated = reducer.reduce(session, event: event)
            if updated != session { sessions[key] = updated }
            return
        }
        
        if let current = sessions[key] {
            if event.id == current.lastEventID { return }
            if event.timestamp < current.updatedAt {
                let updated = reducer.reduceLateEvent(current, event: event)
                if updated != current {
                    sessions[key] = updated
                    if updated.state != current.state { reportStateChange(updated.state, for: key, at: event.timestamp, now: now) }
                }
                return
            }
        }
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

        let isNewAlert = switch (event.type, updated.state) {
        case (.attentionRequired, .waiting), (.approvalRequired, .approvalRequired),
             (.failed, .failed), (.turnCompleted, .completed):
            true
        default:
            false
        }
        if isNewAlert || updated.state != previous?.state {
            reportStateChange(updated.state, for: key, at: event.timestamp, now: now)
        }
    }

    private func reportStateChange(_ state: AgentSessionState, for key: SessionKey, at timestamp: Date, now: Date) {
        // Events replayed from the inbox after a restart are old news.
        guard now.timeIntervalSince(timestamp) < Self.alertFreshness else { return }
        if key.providerID == .codex, state == .approvalRequired {
            // Remote automatic approval can resolve the request before a person needs to act.
            let eventID = sessions[key]?.lastEventID
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard let self, self.sessions[key]?.state == .approvalRequired,
                      self.sessions[key]?.lastEventID == eventID else { return }
                self.onStateChange?(state)
            }
        } else {
            onStateChange?(state)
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
        session.approvalToolID = nil
        session.codexApproval = nil
        session.codexModelFailure = nil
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
                continue
            }
            for (pid, fork) in session.claudeForks ?? [:]
                where fork.isWorking && now.timeIntervalSince(fork.updatedAt) > Self.runningTimeout {
                // A quiet fork can still own running shells. Its output directory stays in scope while it lives.
                updated[key]?.claudeForks?[pid]?.isWorking = false
            }
            if session.state == .running,
               now.timeIntervalSince(max(session.updatedAt, session.backgroundActivityAt ?? session.updatedAt)) > Self.runningTimeout {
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
        var updated = sessions
        for (key, session) in sessions {
            if let pid = session.terminalContext?.agentProcessID,
               !isRunning(pid, key.providerID) || !isUserSession(pid) {
                updated[key] = nil
                endedAt[key] = now
                continue
            }
            if let forks = session.claudeForks {
                let running = forks.filter { isRunning($0.key, .claude) }
                updated[key]?.claudeForks = running.isEmpty ? nil : running
            }
        }
        if updated != sessions { sessions = updated }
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
