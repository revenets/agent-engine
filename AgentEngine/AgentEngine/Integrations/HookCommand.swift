import Foundation

/// Entry point for `AgentEngine hook <provider>`, invoked by provider hooks with the payload on stdin.
/// It must never print to stdout or exit non-zero: both providers treat hook output and exit codes as
/// instructions that can block or steer the agent.
enum HookCommand {
    private static let maxPayloadSize = 32 * 1024 * 1024

    static func run(arguments: [String]) -> Int32 {
        guard let provider = arguments.first.map(ProviderID.init(rawValue:)),
              HookEventMapper.supportedProviders.contains(provider),
              let payload = readPayload(maxBytes: maxPayloadSize)
        else { return 0 }
        if provider == .codex, let usage = UsageReport.fromCodexHook(payload, contextWindow: CodexContextWindow.size(forModel:)) {
            try? UsageDirectory().write(usage)
        }
        guard var event = HookEventMapper(providerID: provider).event(
                  from: payload,
                  terminal: TerminalDetector.current(providerID: provider, workingDirectory: payload["cwd"] as? String))
        else { return 0 }
        // A forked background copy reports the same project under its own session id. Count its work on the
        // conversation it was split from, and keep the interactive agent's terminal so a click opens that tab.
        if provider == .claude, let pid = event.terminalContext?.agentProcessID,
           TerminalDetector.isForkedAgent(processID: pid) {
            guard let parent = TerminalDetector.resumedSessionID(processID: pid) else { return 0 }
            let foreground = TerminalDetector.foregroundContext(
                in: event.terminalContext?.processIDs ?? [],
                providerID: provider,
                workingDirectory: event.workingDirectory)
            event = event.backgroundActivity(for: parent, terminal: foreground)
        }
        try? EventInbox().write(event)
        return 0
    }

    static func readPayload(from input: FileHandle = .standardInput, maxBytes: Int) -> [String: Any]? {
        var data = Data()
        do {
            while let chunk = try input.read(upToCount: min(64 * 1024, maxBytes - data.count + 1)), !chunk.isEmpty {
                guard chunk.count <= maxBytes - data.count else { return nil }
                data.append(chunk)
            }
            return try JSONSerialization.jsonObject(with: data) as? [String: Any]
        } catch {
            return nil
        }
    }
}
