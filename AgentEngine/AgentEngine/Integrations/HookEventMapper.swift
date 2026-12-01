import Foundation

/// Claude Code and Codex share the same hook payload shape. Only allowlisted fields are read;
/// prompts, tool input/output, messages and transcript paths are never touched.
struct HookEventMapper {
    static let supportedProviders: Set<ProviderID> = [.claude, .codex]

    let providerID: ProviderID

    /// `terminal` is only evaluated for hooks that produce an event; detecting it can mean scanning all processes.
    func event(from payload: [String: Any], terminal: @autoclosure () -> TerminalContext?, now: Date = .now) -> AgentEvent? {
        guard Self.supportedProviders.contains(providerID),
              let sessionID = payload["session_id"] as? String, !sessionID.isEmpty,
              let hookName = payload["hook_event_name"] as? String,
              let (type, reason) = mapping(hookName: hookName, payload: payload)
        else { return nil }

        let cwd = payload["cwd"] as? String
        let toolUseID = (payload["tool_use_id"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(128)) }
        let agentID = Self.agentID(payload)
        if [.backgroundStarted, .backgroundStopped].contains(type), agentID == nil { return nil }
        return AgentEvent(
            schemaVersion: 1,
            id: UUID(),
            providerID: providerID,
            type: type,
            reason: reason,
            externalSessionID: sessionID,
            projectName: Self.projectName(for: cwd),
            workingDirectory: cwd,
            terminalContext: terminal(),
            timestamp: now,
            toolUseID: toolUseID,
            agentID: agentID,
            shellTaskIDs: Self.shellTaskIDs(hookName: hookName, payload: payload)
        )
    }

    private func mapping(hookName: String, payload: [String: Any]) -> (AgentEventType, AttentionReason?)? {
        switch hookName {
        case "SessionStart":
            payload["source"] as? String == "fork" ? nil : (.sessionStarted, nil)
        case "UserPromptSubmit": (.workStarted, nil)
        case "PostToolUse": (Self.isSubagent(payload) ? .subagentProgress : .progress, nil)
        case "PreToolUse":
            payload["tool_name"] as? String == "AskUserQuestion" ? (.attentionRequired, .question) : (.toolStarted, nil)
        case "PermissionRequest": (.approvalRequired, .approval)
        case "Notification":
            switch payload["notification_type"] as? String {
            case "elicitation_dialog": (.attentionRequired, .question)
            case "idle_prompt": (.agentIdle, nil)
            default: nil
            }
        case "Stop": (.turnCompleted, .turnCompleted)
        case "SubagentStart": (.backgroundStarted, nil)
        case "SubagentStop": (.backgroundStopped, nil)
        case "StopFailure": (.failed, .error)
        case "PostModelRequest":
            payload["status"] as? String == "failed" && !Self.isSubagent(payload) ? (.failed, .error) : nil
        case "Interrupt": (.handled, nil)
        case "SessionEnd": (.sessionEnded, nil)
        default: nil
        }
    }

    private static func isSubagent(_ payload: [String: Any]) -> Bool {
        agentID(payload) != nil
    }

    private static let taskIDCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")

    /// In-flight shells from a Stop hook. Commands and descriptions in `background_tasks` are never read.
    private static func shellTaskIDs(hookName: String, payload: [String: Any]) -> [String]? {
        guard hookName == "Stop" || hookName == "SubagentStop",
              let tasks = payload["background_tasks"] as? [Any]
        else { return nil }
        var ids: [String] = []
        var seen = Set<String>()
        for case let task as [String: Any] in tasks {
            guard task["type"] as? String == "shell",
                  let id = taskID(task["id"]),
                  seen.insert(id).inserted
            else { continue }
            ids.append(id)
        }
        return ids
    }

    private static func taskID(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...32).contains(id.count),
              id.unicodeScalars.allSatisfy({ taskIDCharacters.contains($0) })
        else { return nil }
        return id
    }

    /// Background skills are counted by this opaque id. Their descriptions are never read.
    private static func agentID(_ payload: [String: Any]) -> String? {
        guard let id = payload["agent_id"] as? String else { return nil }
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(64))
    }

    static func projectName(for workingDirectory: String?) -> String {
        guard let workingDirectory, !workingDirectory.isEmpty else { return "Unknown project" }
        return URL(fileURLWithPath: workingDirectory).lastPathComponent
    }
}
