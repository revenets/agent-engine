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

    func focus(_ session: AgentSession) {
        if let editor = EditorBridge.Editor.forBundleID(session.terminalContext?.applicationBundleID),
           EditorBridge.focus(session, in: editor) {
            return
        }
        if let bundleID = session.terminalContext?.applicationBundleID,
           Self.supportedApplications.contains(bundleID) {
            if let tty = session.terminalContext?.tty,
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
