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

        if event.type == .backgroundActivity {
            if event.timestamp > (session.backgroundActivityAt ?? .distantPast) {
                session.backgroundActivityAt = event.timestamp
                if session.terminalContext?.applicationBundleID == nil, let terminal = event.terminalContext {
                    session.terminalContext = terminal
                }
            }
            updateClaudeFork(&session, from: event)
            return session
        }

        // A new model response means the preceding tool batch has settled, including
        // denied calls that never emit PostToolUse. Do not reuse those calls as
        // candidates for a later permission request in the same turn.
        if event.type == .modelRequestCompleted, let context = event.codexContext {
            session.codexToolsInFlight = session.codexToolsInFlight?.filter {
                $0.value.turnID != context.turnID || $0.value.agentID != context.agentID
            }
        }

        let previousState = session.state
        let recoversFromModelFailure = canResumeAfterCodexModelFailure(session, from: event)
        if event.type == .modelRequestCompleted,
           !recoversFromModelFailure,
           (previousState != .approvalRequired || keepsApprovalPending(&session, on: event)) {
            return session
        }

        // Later events report wherever the agent has `cd`-ed to; the project is where it was launched.
        // A background copy has no terminal of its own, so an event without one leaves the known tab in place.
        if let terminal = event.terminalContext {
            session.terminalContext = terminal
        }
        session.updatedAt = event.timestamp
        session.lastEventID = event.id
        updateShellTasks(&session, from: event)
        updateBackgroundSubagents(&session, from: event)
        if [.progress, .subagentProgress].contains(event.type), let tool = event.toolUseID {
            if session.lastStartedToolID == tool { session.lastStartedToolID = nil }
            if session.codexToolsInFlight?[tool] == event.codexContext {
                session.codexToolsInFlight?.removeValue(forKey: tool)
            }
        }
        if event.type != .modelRequestCompleted, keepsApprovalPending(&session, on: event) { return session }
        if [.sessionStarted, .workStarted, .turnCompleted, .failed, .handled].contains(event.type) {
            session.lastStartedToolID = nil
            session.codexToolsInFlight = nil
        }

        switch event.type {
        case .backgroundActivity:
            break
        case .toolStarted:
            if recoversFromModelFailure { resumeWorking(&session) }
            session.lastStartedToolID = event.toolUseID
            if let context = event.codexContext, let toolID = event.toolUseID {
                session.codexToolsInFlight = session.codexToolsInFlight ?? [:]
                session.codexToolsInFlight?[toolID] = context
            }
        case .sessionStarted:
            session.backgroundActivityAt = nil
            session.claudeForks = nil
            session.backgroundAgentIDs = []
            session.backgroundAgentTracking = .init(snapshotAt: event.timestamp)
            session.shellTaskIDs = []
            if event.providerID == .claude {
                session.shellTaskTracking = .init(snapshotAt: event.timestamp)
            }
            session.mainTurnFinished = false
            session.state = .idle
        case .workStarted, .progress, .modelRequestCompleted:
            resumeWorking(&session)
        case .subagentProgress:
            if session.state == .approvalRequired {
                session.state = .running
                session.attentionReason = nil
                session.waitingSince = nil
            }
        case .backgroundStarted:
            guard !session.backgroundAgentIDs.isEmpty else { break }
            guard !session.state.needsAction else { break }
            session.state = .running
            session.attentionReason = nil
            session.waitingSince = nil
        case .backgroundStopped:
            break
        case .agentIdle:
            guard session.backgroundAgentIDs.isEmpty else { break }
            if session.state == .running || session.state == .disconnected {
                if session.mainTurnFinished {
                    settleFinishedTurn(&session, at: event.timestamp)
                } else {
                    session.state = .idle
                }
            }
        case .attentionRequired:
            session.state = .waiting
            session.attentionReason = event.reason ?? .unknown
            session.waitingSince = event.timestamp
        case .turnCompleted:
            session.mainTurnFinished = true
            settleFinishedTurn(&session, at: event.timestamp, resolvesApproval: event.providerID == .codex)
        case .approvalRequired:
            if let context = event.codexContext {
                let tools = session.codexToolsInFlight ?? [:]
                let candidates = tools.filter { $0.value == context }.keys
                let toolIDs = event.toolUseID.map { Set([$0]) } ?? Set(candidates)
                session.codexApproval = .init(context: context, toolIDs: toolIDs)
                session.approvalToolID = event.toolUseID
            } else {
                session.codexApproval = nil
                session.approvalToolID = event.toolUseID ?? session.lastStartedToolID
            }
            session.state = .approvalRequired
            session.attentionReason = .approval
            session.waitingSince = event.timestamp
        case .failed:
            session.state = .failed
            session.attentionReason = .error
            session.waitingSince = nil
            session.codexModelFailure = event.codexContext.map { .init(turnID: $0.turnID, occurredAt: event.timestamp) }
        case .sessionEnded, .handled:
            session.backgroundAgentIDs = []
            session.backgroundAgentTracking = .init(snapshotAt: event.timestamp)
            session.mainTurnFinished = false
            session.state = .idle
            session.attentionReason = nil
            session.waitingSince = nil
        }

        if session.state != .approvalRequired {
            session.approvalToolID = nil
            session.codexApproval = nil
        }
        if session.state != .failed { session.codexModelFailure = nil }
        let isNewAlert = [.attentionRequired, .approvalRequired, .failed].contains(event.type)
        if session.state != previousState || isNewAlert {
            session.isAcknowledged = false
        }
        
        return session
    }

    private func resumeWorking(_ session: inout AgentSession) {
        session.mainTurnFinished = false
        session.state = .running
        session.attentionReason = nil
        session.waitingSince = nil
    }

    private func canResumeAfterCodexModelFailure(_ session: AgentSession, from event: AgentEvent) -> Bool {
        guard session.state == .failed, event.providerID == .codex,
              event.type == .modelRequestCompleted || event.type == .toolStarted,
              let context = event.codexContext, context.agentID == nil
        else { return false }
        guard let failure = session.codexModelFailure else { return event.timestamp >= session.updatedAt }
        return context.turnID == failure.turnID && event.timestamp >= failure.occurredAt
    }

    /// Other calls in the same session can finish while one is waiting for approval.
    private func keepsApprovalPending(_ session: inout AgentSession, on event: AgentEvent) -> Bool {
        guard session.state == .approvalRequired else { return false }
        switch event.type {
        case .progress, .subagentProgress:
            guard var approval = session.codexApproval else {
                guard let toolID = event.toolUseID, let pending = session.approvalToolID else { return false }
                return toolID != pending
            }
            guard event.codexContext == approval.context else { return true }
            if approval.toolIDs.isEmpty { return false }
            guard let toolID = event.toolUseID, approval.toolIDs.remove(toolID) != nil else { return true }
            session.codexApproval = approval
            return !approval.toolIDs.isEmpty
        case .modelRequestCompleted:
            guard let context = event.codexContext else { return true }
            guard let approval = session.codexApproval else { return context.agentID != nil }
            return context.turnID != approval.context.turnID || context.agentID != approval.context.agentID
        case .turnCompleted, .handled:
            guard let approval = session.codexApproval else { return false }
            return event.codexContext?.turnID != approval.context.turnID
        default:
            return false
        }
    }

    /// A Codex recovery event may be delivered after an unrelated tool event.
    func reduceLateEvent(_ existing: AgentSession, event: AgentEvent) -> AgentSession {
        var session = existing
        updateShellTasks(&session, from: event)
        updateBackgroundSubagents(&session, from: event)
        let mayResolveApproval = event.providerID == .codex && session.state == .approvalRequired
            && session.waitingSince.map { event.timestamp >= $0 } == true
            && [.progress, .subagentProgress, .modelRequestCompleted, .turnCompleted, .handled].contains(event.type)
        guard mayResolveApproval || canResumeAfterCodexModelFailure(session, from: event) else { return session }
        session = reduce(session, event: event)
        session.updatedAt = existing.updatedAt
        session.lastEventID = existing.lastEventID
        session.terminalContext = existing.terminalContext
        return session
    }

    private func updateClaudeFork(_ session: inout AgentSession, from event: AgentEvent) {
        guard let activity = event.claudeForkActivity else { return }
        var forks = session.claudeForks ?? [:]
        var fork = forks[activity.processID] ?? .init(isWorking: false, updatedAt: .distantPast)
        if let reportedID = activity.sessionID, let knownID = fork.sessionID, reportedID != knownID {
            guard event.timestamp > fork.updatedAt else { return }
            fork = .init(isWorking: false, updatedAt: .distantPast)
        }
        if event.timestamp > fork.updatedAt {
            fork.updatedAt = event.timestamp
            if let isWorking = activity.isWorking { fork.isWorking = isWorking }
        }
        fork.sessionID = fork.sessionID ?? activity.sessionID
        fork.workingDirectory = fork.workingDirectory ?? event.workingDirectory ?? session.workingDirectory
        if event.shellTaskIDs != nil || event.shellTaskChange != nil {
            let (ids, tracking) = mergedShellTasks(fork.shellTaskIDs ?? [], tracking: fork.shellTaskTracking, from: event)
            fork.shellTaskIDs = ids
            fork.shellTaskTracking = tracking
        }
        forks[activity.processID] = fork
        session.claudeForks = forks
    }

    private func updateShellTasks(_ session: inout AgentSession, from event: AgentEvent) {
        guard event.providerID == .claude, event.timestamp >= session.createdAt,
              event.shellTaskIDs != nil || event.shellTaskChange != nil
        else { return }
        let (ids, tracking) = mergedShellTasks(session.shellTaskIDs, tracking: session.shellTaskTracking, from: event)
        session.shellTaskIDs = ids
        session.shellTaskTracking = tracking
    }

    private func updateBackgroundSubagents(_ session: inout AgentSession, from event: AgentEvent) {
        guard event.timestamp >= session.createdAt else { return }
        let change: TaskChange?
        var snapshot = event.backgroundSubagentIDs
        switch event.type {
        case .backgroundStarted:
            change = event.agentID.map(TaskChange.started)
        case .backgroundStopped:
            change = event.agentID.map(TaskChange.stopped)
            if let id = event.agentID { snapshot?.removeAll { $0 == id } }
        default:
            change = event.backgroundSubagentStartedID.map(TaskChange.started)
        }
        guard snapshot != nil || change != nil else { return }
        let (ids, tracking) = mergedTasks(session.backgroundAgentIDs, tracking: session.backgroundAgentTracking,
                                          snapshot: snapshot, change: change, at: event.timestamp)
        session.backgroundAgentIDs = ids
        session.backgroundAgentTracking = tracking
    }

    private func mergedShellTasks(_ existing: Set<String>, tracking previous: AgentSession.TaskTracking?,
                                  from event: AgentEvent) -> (Set<String>, AgentSession.TaskTracking) {
        mergedTasks(existing, tracking: previous, snapshot: event.shellTaskIDs,
                    change: event.shellTaskChange, at: event.timestamp)
    }

    /// Merge task updates independently from foreground event order.
    private func mergedTasks(_ existing: Set<String>, tracking previous: AgentSession.TaskTracking?,
                             snapshot: [String]?, change: TaskChange?, at timestamp: Date) -> (Set<String>, AgentSession.TaskTracking) {
        var active = existing
        var tracking = previous ?? .init()
        let previousSnapshot = tracking.snapshotAt ?? .distantPast
        if let ids = snapshot, timestamp >= previousSnapshot {
            tracking.snapshotAt = timestamp
            tracking.changedAt = tracking.changedAt.filter { $0.value > timestamp }
            active = Set(ids)
            for id in tracking.changedAt.keys {
                if existing.contains(id) {
                    active.insert(id)
                } else {
                    active.remove(id)
                }
            }
        }
        if let change, timestamp > (tracking.snapshotAt ?? .distantPast) {
            let id: String
            let isRunning: Bool
            switch change {
            case .started(let taskID): (id, isRunning) = (taskID, true)
            case .stopped(let taskID): (id, isRunning) = (taskID, false)
            }
            let changedAt = tracking.changedAt[id] ?? .distantPast
            if timestamp > changedAt || (timestamp == changedAt && !isRunning) {
                tracking.changedAt[id] = timestamp
                if isRunning {
                    active.insert(id)
                } else {
                    active.remove(id)
                }
            }
        }
        return (active, tracking)
    }

    /// Done is withheld while a background skill is still running. A request that needs the user stays as it is.
    private func settleFinishedTurn(_ session: inout AgentSession, at timestamp: Date, resolvesApproval: Bool = false) {
        guard session.mainTurnFinished,
              !session.state.needsAction || (resolvesApproval && session.state == .approvalRequired)
        else { return }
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
