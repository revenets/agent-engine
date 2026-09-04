import Foundation

enum AgentEventType: String, Codable, Sendable {
    case sessionStarted = "session_started"
    case workStarted = "work_started"
    case progress
    case attentionRequired = "attention_required"
    case approval_reqired = "approval_required"
    case turnCompleted = "turn_completed"
    case failed
    case sessionEnded = "session_ended"
    case handled
}

struct TerminalContext: Codable, Equatable, Sendable {
    var applicationBundleID: String?
    var tty: String?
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
}
