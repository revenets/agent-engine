import Foundation

enum AgentEventType: String, Codable, Sendable {
    case sessionStarted = "session_started"
    case workStarted = "work_started"
    case progress
    case modelRequestCompleted = "model_request_completed"
    /// Tool activity inside a subagent; the main agent may already have finished its turn.
    case subagentProgress = "subagent_progress"
    /// The agent sat idle at its prompt; used to recover from interrupts that send no event.
    case agentIdle = "agent_idle"
    /// A tool is about to run; remembered so a permission request can be tied to that tool.
    case toolStarted = "tool_started"
    case attentionRequired = "attention_required"
    case approvalRequired = "approval_required"
    case turnCompleted = "turn_completed"
    case failed
    case sessionEnded = "session_ended"
    case handled
    /// A background skill started. Only its opaque id is kept.
    case backgroundStarted = "background_started"
    /// A background skill finished.
    case backgroundStopped = "background_stopped"
    /// A forked process reported activity independently of the interactive turn.
    case backgroundActivity = "background_activity"
}

struct TerminalContext: Codable, Equatable, Sendable {
    var applicationBundleID: String?
    var tty: String?
    /// The agent's ancestor processes, nearest first; one of them is the terminal's shell.
    var processIDs: [Int32]?
    /// The interactive `claude` / `codex` process; when it exits, the session is over even if no `SessionEnd` arrives.
    var agentProcessID: Int32?
}

enum TaskChange: Codable, Equatable, Sendable {
    case started(String)
    case stopped(String)
}

struct CodexHookContext: Codable, Equatable, Sendable {
    let turnID: String
    let toolName: String?
    let agentID: String?
}

struct ClaudeForkActivity: Codable, Sendable {
    let processID: Int32
    /// The fork's own session ID locates its shell output files.
    let sessionID: String?
    let isWorking: Bool?
}

struct AgentEvent: Codable, Identifiable, Sendable {
    let schemaVersion: Int
    let id: UUID
    let providerID: ProviderID
    let type: AgentEventType
    let reason: AttentionReason?
    let externalSessionID: String
    let projectName: String
    let workingDirectory: String?
    let terminalContext: TerminalContext?
    let timestamp: Date
    /// The agent's opaque ID for the tool call behind `toolStarted` / `progress` events.
    var toolUseID: String? = nil
    /// Opaque id of a background skill. Descriptions and prompts are never stored.
    var agentID: String? = nil
    /// Claude's active background subagents, when a hook includes its task list.
    var backgroundSubagentIDs: [String]? = nil
    var backgroundSubagentStartedID: String? = nil
    /// Running background shells, when this event reported the list. Nil leaves the session's shells unchanged.
    var shellTaskIDs: [String]? = nil
    /// A background Bash launch or a successful TaskStop reported by a tool hook.
    var shellTaskChange: TaskChange? = nil
    var codexContext: CodexHookContext? = nil
    var claudeForkActivity: ClaudeForkActivity? = nil

    /// A forked background copy reports its own session id. Its activity belongs to the conversation it was split from.
    /// `terminal` is the interactive agent's terminal. The fork's own pty is not kept: it is not a tab the user can open.
    func backgroundActivity(for sessionID: String, terminal: TerminalContext?) -> AgentEvent {
        let isWorking: Bool? = switch type {
        case .workStarted, .toolStarted, .progress, .subagentProgress, .backgroundStarted: true
        case .agentIdle, .turnCompleted, .attentionRequired, .approvalRequired, .failed, .handled, .sessionEnded: false
        default: nil
        }
        let activity: ClaudeForkActivity?
        if let pid = terminalContext?.agentProcessID, pid > 1 {
            activity = ClaudeForkActivity(processID: pid, sessionID: externalSessionID, isWorking: isWorking)
        } else {
            activity = nil
        }
        return AgentEvent(
            schemaVersion: schemaVersion, id: id, providerID: providerID, type: .backgroundActivity, reason: nil,
            externalSessionID: sessionID, projectName: projectName, workingDirectory: workingDirectory,
            terminalContext: terminal, timestamp: timestamp,
            shellTaskIDs: type == .sessionEnded ? [] : shellTaskIDs,
            shellTaskChange: shellTaskChange, claudeForkActivity: activity
        )
    }
}
