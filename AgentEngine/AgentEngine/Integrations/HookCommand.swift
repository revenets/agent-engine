import Foundation

/// Entry point for `AgentEngine hook <provider>`, invoked by provider hooks with the payload on stdin.
/// It must never print to stdout or exit non-zero: both providers treat hook output and exit codes as
/// instructions that can block or steer the agent.
enum HookCommand {
    private static let maxPayloadSize = 32 * 1024 * 1024

    static func run(arguments: [String]) -> Int32 {
        guard let provider = arguments.first.map(ProviderID.init(rawValue:)) else { return 0 }
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard data.count <= maxPayloadSize,
              let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return 0 }
        if provider == .codex, let usage = UsageReport.fromCodexHook(payload, contextWindow: CodexContextWindow.size(forModel:)) {
            try? UsageDirectory().write(usage)
        }
        guard let event = HookEventMapper(providerID: provider).event(
                  from: payload,
                  terminal: TerminalDetector.current(providerID: provider, workingDirectory: payload["cwd"] as? String))
        else { return 0 }
        // A forked background copy reports the same project as the session it was split from.
        if let pid = event.terminalContext?.agentProcessID, TerminalDetector.isForkedAgent(processID: pid) {
            return 0
        }
        try? EventInbox().write(event)
        return 0
    }
}
