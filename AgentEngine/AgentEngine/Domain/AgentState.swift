import Foundation

enum AgentSessionState: String, Codable, Sendable {
    case idle
    case running
    case waiting
    case approvalRequired = "approval_required"
    case failed
    case disconnected
}

enum AttentionReason: String, Codable, Sendable {
    case question
    case approval
    case turnCompleted = "turn_completed"
    case taskCompleted = "task_completed"
    case error
    case unknown
}
