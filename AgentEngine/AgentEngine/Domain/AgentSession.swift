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
    struct TaskTracking: Codable, Equatable, Sendable {
        var snapshotAt: Date?
        /// Per-task updates since the last full list, including removals.
        var changedAt: [String: Date] = [:]
    }

    struct CodexApproval: Codable, Equatable, Sendable {
        let context: CodexHookContext
        /// PermissionRequest does not identify its tool call. All matching in-flight calls are candidates.
        var toolIDs: Set<String>
    }

    struct CodexModelFailure: Codable, Equatable, Sendable {
        let turnID: String
        let occurredAt: Date
    }

    struct ClaudeForkStatus: Codable, Equatable, Sendable {
        var isWorking: Bool
        var updatedAt: Date
        var sessionID: String?
        var workingDirectory: String?
        var shellTaskIDs: Set<String>?
        var shellTaskTracking: TaskTracking?
    }

    let id: SessionKey
    var projectName: String
    var workingDirectory: String?
    var state: AgentSessionState
    var attentionReason: AttentionReason?
    var terminalContext: TerminalContext?
    var createdAt: Date
    var updatedAt: Date
    /// Fork activity can keep a running session fresh without advancing its foreground event watermark.
    var backgroundActivityAt: Date?
    var claudeForks: [Int32: ClaudeForkStatus]?
    var waitingSince: Date?
    var lastEventID: UUID?
    var isAcknowledged = false
    /// The most recent tool call, used as a fallback for providers without turn and tool metadata.
    var lastStartedToolID: String?
    /// The tool call named by an approval request, when known.
    var approvalToolID: String?
    var codexToolsInFlight: [String: CodexHookContext]?
    var codexApproval: CodexApproval?
    var codexModelFailure: CodexModelFailure?
    /// Opaque ids of background skills still running. Empty for a session with none.
    @DecodedDefault var backgroundAgentIDs: Set<String> = []
    var backgroundAgentTracking: TaskTracking?
    /// The main turn already stopped. Done waits until `backgroundAgentIDs` is empty.
    @DecodedDefault var mainTurnFinished = false
    /// Opaque ids of background shell commands still running. Their command lines are never stored.
    @DecodedDefault var shellTaskIDs: Set<String> = []
    var shellTaskTracking: TaskTracking?
    /// Set on rows created from Claude's live background session list.
    var isClaudeBackground: Bool?

    var needsAction: Bool { state.needsAction }
    var displayState: AgentSessionState {
        if (state == .idle || state == .disconnected), claudeForks?.values.contains(where: \.isWorking) == true {
            return .running
        }
        return state
    }
    var busyBackgroundSessionCount: Int { claudeForks?.values.filter(\.isWorking).count ?? 0 }
    var backgroundTaskCount: Int { backgroundAgentIDs.count + busyBackgroundSessionCount }
    var shellTaskCount: Int { shellTaskIDs.count }
}

/// A Codable value that stays at its default when an older session file has no key for it.
@propertyWrapper
struct DecodedDefault<Value: Codable>: Codable {
    var wrappedValue: Value

    init(wrappedValue: Value) {
        self.wrappedValue = wrappedValue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        wrappedValue = try container.decode(Value.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

extension DecodedDefault: Equatable where Value: Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.wrappedValue == rhs.wrappedValue }
}

extension KeyedDecodingContainer {
    func decode(_ type: DecodedDefault<Set<String>>.Type, forKey key: Key) throws -> DecodedDefault<Set<String>> {
        DecodedDefault(wrappedValue: try decodeIfPresent(Set<String>.self, forKey: key) ?? [])
    }

    func decode(_ type: DecodedDefault<Bool>.Type, forKey key: Key) throws -> DecodedDefault<Bool> {
        DecodedDefault(wrappedValue: try decodeIfPresent(Bool.self, forKey: key) ?? false)
    }
}
