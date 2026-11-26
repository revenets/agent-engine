import Foundation

/// Entry point for `AgentEngine statusline claude`, Claude Code's status line command. It forwards the
/// session's usage numbers to the app and prints a one-line summary, which Claude Code shows under the prompt.
enum StatusLineCommand {
    private static let maxPayloadSize = 1024 * 1024

    static func run(arguments: [String]) -> Int32 {
        guard arguments.first == ProviderID.claude.rawValue else { return 0 }
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard data.count <= maxPayloadSize,
              let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let usage = UsageReport.fromClaudeStatusLine(payload)
        else {
            print("")
            return 0
        }
        try? UsageDirectory().write(usage)
        print(summary(of: usage))
        return 0
    }

    static func summary(of usage: SessionUsage, now: Date = .now) -> String {
        [usage.contextText, usage.planLimitText(now: now)].compactMap { $0 }.joined(separator: " · ")
    }
}
