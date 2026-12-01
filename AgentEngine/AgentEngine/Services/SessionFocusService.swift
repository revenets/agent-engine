import AppKit

@MainActor
struct SessionFocusService {
    /// Event payloads are untrusted, so only these bundle IDs are ever activated.
    static let supportedApplications: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.microsoft.VSCode",
        "com.todesktop.230313mzl4w4u92", // Cursor
        "dev.warp.Warp-Stable",
        "com.mitchellh.ghostty",
    ]

    /// A stored context with no supported application is a background pty. Prefer the interactive terminal when one can be found.
    static func focusContext(stored: TerminalContext?, resolved: TerminalContext?) -> TerminalContext? {
        if let bundle = stored?.applicationBundleID, supportedApplications.contains(bundle) {
            return stored
        }
        if let bundle = resolved?.applicationBundleID, supportedApplications.contains(bundle) {
            return resolved
        }
        return stored
    }

    func focus(_ session: AgentSession) {
        if session.isClaudeBackground == true {
            if let directory = session.workingDirectory {
                NSWorkspace.shared.open(URL(fileURLWithPath: directory, isDirectory: true))
            }
            return
        }
        var located = session
        located.terminalContext = Self.focusContext(stored: session.terminalContext, resolved: interactiveTerminal(of: session))
        if let editor = EditorBridge.Editor.forBundleID(located.terminalContext?.applicationBundleID),
           EditorBridge.focus(located, in: editor) {
            return
        }
        if let bundleID = located.terminalContext?.applicationBundleID,
           Self.supportedApplications.contains(bundleID) {
            if let tty = located.terminalContext?.tty,
               TerminalTabFocus.supportedApplications.contains(bundleID),
               !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
                // Terminal ignores window reordering while it's in the background, so bring it forward first.
                Task {
                    activate(bundleID: bundleID)
                    await waitUntilFrontmost(bundleID: bundleID)
                    _ = await TerminalTabFocus.focus(bundleID: bundleID, tty: tty)
                }
                return
            }
            if activate(bundleID: bundleID) { return }
        }
        if let directory = session.workingDirectory {
            NSWorkspace.shared.open(URL(fileURLWithPath: directory, isDirectory: true))
        }
    }

    /// The stored context belongs to a background copy. The interactive agent is in its process list, or still in this project.
    private func interactiveTerminal(of session: AgentSession) -> TerminalContext? {
        if let bundle = session.terminalContext?.applicationBundleID, Self.supportedApplications.contains(bundle) {
            return nil
        }
        return TerminalDetector.foregroundContext(in: session.terminalContext?.processIDs ?? [],
                                                  providerID: session.id.providerID,
                                                  workingDirectory: session.workingDirectory)
    }

    private func waitUntilFrontmost(bundleID: String, timeout: Duration = .seconds(1)) async {
        let deadline = ContinuousClock.now + timeout
        while NSWorkspace.shared.frontmostApplication?.bundleIdentifier != bundleID, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Reopens the app like a Dock click: unlike `NSRunningApplication.activate()`, this unhides it,
    /// restores minimized windows and isn't refused while Agent Engine itself is inactive.
    @discardableResult
    private func activate(bundleID: String) -> Bool {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        running?.unhide()
        guard let url = running?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        else { return running?.activate() ?? false }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        return true
    }
}
