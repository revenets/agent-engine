//
//  AgentSession.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 04.09.2026.
//

import Foundation

struct SessionKey: Hashable, Codable, Sendable {
    let providerID: ProviderID
    let externalSessionID: String
}

struct AgentSession: Identifiable, Codable, Equatable, Sendable {
    let id: SessionKey
    var projectName: String
    var workingDirectory: String?
    var state: AgentSessionState
    var attentionReason: AttentionReason?
    var terminalContext: TerminalContext?
    var createdAt: Date
    var updatedAt: Date
    var waitingSince: Date?
    var lastEventID: UUID?
    var isAcknowledged = false
    /// The most recent tool that started and hasn't finished; a permission request is for that tool.
    var lastStartedToolID: String?
    /// While approval is pending, only this tool finishing means the request was answered;
    /// other tools running in parallel can finish meanwhile.
    var approvalToolID: String?

    var needsAction: Bool { state.needsAction }
}
