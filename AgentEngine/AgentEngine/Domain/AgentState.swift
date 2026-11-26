import Foundation

enum AgentSessionState: String, Codable, Sendable {
    case idle
    case running
    case completed
    case waiting
    case approvalRequired = "approval_required"
    case failed
    case disconnected

    /// The agent is blocked on the user (a question, an approval or a failure to look at).
    var needsAction: Bool {
        self == .waiting || self == .approvalRequired || self == .failed
    }
}

enum AttentionReason: String, Codable, Sendable {
    case question
    case approval
    case turnCompleted = "turn_completed"
    case error
    case unknown
}
