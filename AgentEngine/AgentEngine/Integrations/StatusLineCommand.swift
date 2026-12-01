import Foundation

/// Entry point for `AgentEngine statusline claude`, Claude Code's status line command. It forwards the
/// session's usage numbers to the app and prints a one-line summary, which Claude Code shows under the prompt.
enum StatusLineCommand {
    private static let maxPayloadSize = 1024 * 1024

    static func run(arguments: [String]) -> Int32 {
        guard arguments.first == ProviderID.claude.rawValue else { return 0 }
        guard let payload = HookCommand.readPayload(maxBytes: maxPayloadSize),
              var usage = UsageReport.fromClaudeStatusLine(payload)
        else {
            print("")
            return 0
        }
        let terminal = TerminalDetector.current(providerID: .claude, workingDirectory: payload["cwd"] as? String)
        if let pid = terminal.agentProcessID, let parent = TerminalDetector.resumedSessionID(processID: pid) {
            usage.sessionID = parent
        }
        try? UsageDirectory().write(usage)
        print(summary(of: usage))
        return 0
    }

    static func summary(of usage: SessionUsage, now: Date = .now) -> String {
        [usage.contextText, usage.planLimitText(now: now)].compactMap { $0 }.joined(separator: " · ")
    }
}
