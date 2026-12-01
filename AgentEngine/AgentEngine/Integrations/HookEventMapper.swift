import Foundation

/// Claude Code and Codex share the same hook payload shape. Only allowlisted fields are read;
/// prompts, command text, tool output text, messages and transcript paths are never used.
nonisolated struct HookEventMapper {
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
        let toolUseID = Self.hookIdentifier(payload["tool_use_id"])
        let agentID = Self.agentID(payload)
        let codexContext: CodexHookContext?
        if providerID == .codex, let turnID = Self.hookIdentifier(payload["turn_id"]) {
            codexContext = CodexHookContext(turnID: turnID, toolName: Self.hookIdentifier(payload["tool_name"]), agentID: agentID)
        } else {
            codexContext = nil
        }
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
            terminalContext: type == .modelRequestCompleted ? nil : terminal(),
            timestamp: now,
            toolUseID: toolUseID,
            agentID: agentID,
            backgroundSubagentIDs: providerID == .claude ? Self.taskIDs(ofType: "subagent", hookName: hookName, payload: payload) : nil,
            backgroundSubagentStartedID: providerID == .claude ? Self.backgroundLaunch(hookName: hookName, payload: payload) : nil,
            shellTaskIDs: providerID == .claude ? Self.taskIDs(ofType: "shell", hookName: hookName, payload: payload) : nil,
            shellTaskChange: providerID == .claude ? Self.shellTaskChange(hookName: hookName, payload: payload) : nil,
            codexContext: codexContext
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
        case "SubagentStop": (.backgroundStopped, nil)
        case "StopFailure": (.failed, .error)
        case "PostModelRequest" where providerID == .codex && ((payload["kind"] as? String).map { $0 == "sampling" } ?? true):
            switch payload["status"] as? String {
            case "failed" where !Self.isSubagent(payload):
                (.failed, .error)
            case "completed" where Self.hookIdentifier(payload["turn_id"]) != nil:
                (.modelRequestCompleted, nil)
            default:
                nil
            }
        case "Interrupt": (.handled, nil)
        case "SessionEnd": (.sessionEnded, nil)
        default: nil
        }
    }

    private static func isSubagent(_ payload: [String: Any]) -> Bool {
        agentID(payload) != nil
    }

    private static let taskIDCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")

    /// PostToolUse fires when Bash moves to the background, before the next Stop snapshot.
    private static func shellTaskChange(hookName: String, payload: [String: Any]) -> TaskChange? {
        guard hookName == "PostToolUse", let output = payload["tool_response"] as? [String: Any] else { return nil }
        switch payload["tool_name"] as? String {
        case "Bash":
            return taskID(output["backgroundTaskId"]).map(TaskChange.started)
        case "TaskStop":
            return taskID(output["task_id"]).map(TaskChange.stopped)
        default:
            return nil
        }
    }

    private static func backgroundLaunch(hookName: String, payload: [String: Any]) -> String? {
        guard hookName == "PostToolUse", let tool = payload["tool_name"] as? String,
              tool == "Agent" || tool == "Task",
              let output = payload["tool_response"] as? [String: Any],
              output["status"] as? String == "async_launched"
        else { return nil }
        return agentIdentifier(output["agentId"])
    }

    /// In-flight tasks from a Stop hook. Commands and descriptions are never read.
    private static func taskIDs(ofType type: String, hookName: String, payload: [String: Any]) -> [String]? {
        guard hookName == "Stop" || hookName == "SubagentStop",
              let tasks = payload["background_tasks"] as? [Any]
        else { return nil }
        var ids: [String] = []
        var seen = Set<String>()
        for case let task as [String: Any] in tasks {
            guard task["type"] as? String == type,
                  let id = type == "shell" ? taskID(task["id"]) : agentIdentifier(task["id"]),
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

    private static func hookIdentifier(_ value: Any?) -> String? {
        guard let value = value as? String, !value.isEmpty else { return nil }
        return String(value.prefix(128))
    }

    /// Background skills are counted by this opaque id. Their descriptions are never read.
    private static func agentID(_ payload: [String: Any]) -> String? {
        agentIdentifier(payload["agent_id"])
    }

    private static func agentIdentifier(_ value: Any?) -> String? {
        guard let id = value as? String else { return nil }
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(64))
    }

    static func projectName(for workingDirectory: String?) -> String {
        guard let workingDirectory, !workingDirectory.isEmpty else { return "Unknown project" }
        return URL(fileURLWithPath: workingDirectory).lastPathComponent
    }
}
