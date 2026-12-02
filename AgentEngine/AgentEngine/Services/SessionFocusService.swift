import AppKit

@MainActor
struct SessionFocusService {
    private static var focusTask: Task<Void, Never>?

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
        let previousFocus = Self.focusTask
        previousFocus?.cancel()
        Self.focusTask = Task {
            // An Apple event already executing can't be cancelled. Let it finish before the next request.
            await previousFocus?.value
            guard !Task.isCancelled else { return }
            await performFocus(session)
        }
    }

    private func performFocus(_ session: AgentSession) async {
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
               let terminal = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
                if bundleID == "com.apple.Terminal" {
                    await focusAppleTerminal(terminal, tty: tty)
                } else {
                    activate(terminal)
                    await waitForTerminal(terminal) {
                        NSWorkspace.shared.frontmostApplication?.processIdentifier == terminal.processIdentifier
                    }
                    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == terminal.processIdentifier else { return }
                    _ = await TerminalTabFocus.focus(bundleID: bundleID, tty: tty, windowID: nil)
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

    private func focusAppleTerminal(_ terminal: NSRunningApplication, tty: String) async {
        let windowID = await TerminalTabFocus.terminalWindowID(tty: tty)
        guard !Task.isCancelled, !terminal.isTerminated else { return }
        guard let windowID else {
            activate(terminal)
            return
        }
        let processID = terminal.processIdentifier
        let anchor = TerminalTabFocus.visibleWindow(ofTab: windowID, processID: processID) ?? windowID
        let anchorIsOnScreen = { TerminalTabFocus.isOnScreen(windowID: anchor, processID: processID) }

        // Go to the desktop that holds the tab group before touching the tab. A hidden tab has no desktop
        // of its own, so selecting it from another desktop would pull the whole group over.
        if !anchorIsOnScreen() {
            guard await TerminalTabFocus.front(windowID: anchor), !Task.isCancelled else { return }
            // The anchor is now Terminal's front window, so activating the app switches to its desktop.
            // Bringing an already-front window forward does not switch on its own.
            activate(terminal)
            await waitForTerminal(terminal, until: anchorIsOnScreen)
            guard !Task.isCancelled, !terminal.isTerminated, anchorIsOnScreen() else { return }
        }

        guard await TerminalTabFocus.focus(bundleID: "com.apple.Terminal", tty: tty, windowID: windowID),
              !Task.isCancelled else { return }
        let windowIsOnScreen = { TerminalTabFocus.isOnScreen(windowID: windowID, processID: processID) }
        await waitForTerminal(terminal, until: windowIsOnScreen)
        guard !Task.isCancelled, !terminal.isTerminated, windowIsOnScreen() else { return }
        activate(terminal)
    }

    private func waitForTerminal(_ terminal: NSRunningApplication, until isReady: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !Task.isCancelled, !terminal.isTerminated, ContinuousClock.now < deadline, !isReady() {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func activate(_ running: NSRunningApplication) {
        if running.isHidden { running.unhide() }
        if !running.isActive {
            NSApp.yieldActivation(to: running)
            running.activate()
        }
    }

    /// Activate a running app in place. Reopening an app can bring its windows to the caller's Space.
    @discardableResult
    private func activate(bundleID: String) -> Bool {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            activate(running)
            return true
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return false }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        return true
    }
}
