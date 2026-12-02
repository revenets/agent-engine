import Foundation

/// Entry point for `AgentEngine statusline claude`, Claude Code's status line command. It forwards the
/// session's model and usage to the app and prints a one-line summary under the prompt.
enum StatusLineCommand {
    private static let maxPayloadSize = 1024 * 1024

    static func run(arguments: [String]) -> Int32 {
        guard arguments.first == ProviderID.claude.rawValue else { return 0 }
        guard let payload = HookCommand.readPayload(maxBytes: maxPayloadSize),
              let usage = UsageReport.fromClaudeStatusLine(payload)
        else {
            print("")
            return 0
        }
        // A fork can run a different model. Keep its report keyed to the session that produced it.
        try? UsageDirectory().write(usage)
        print(summary(of: usage))
        return 0
    }

    static func summary(of usage: SessionUsage, now: Date = .now) -> String {
        [usage.contextText, usage.planLimitText(now: now)].compactMap { $0 }.joined(separator: " · ")
    }
}
