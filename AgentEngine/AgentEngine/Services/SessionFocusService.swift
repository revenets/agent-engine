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
                let isAppleTerminal = bundleID == "com.apple.Terminal"
                let windowID = isAppleTerminal ? await TerminalTabFocus.terminalWindowID(tty: tty) : nil
                guard !Task.isCancelled, !terminal.isTerminated else { return }
                activate(terminal)
                if isAppleTerminal, windowID == nil { return }
                await waitForTerminal(terminal, windowID: windowID)
                guard !Task.isCancelled, terminalIsReady(terminal, windowID: windowID) else { return }
                await TerminalTabFocus.focus(bundleID: bundleID, tty: tty, processID: terminal.processIdentifier,
                                             windowID: windowID)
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

    private func waitForTerminal(_ terminal: NSRunningApplication, windowID: CGWindowID?) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !Task.isCancelled, !terminal.isTerminated, ContinuousClock.now < deadline,
              !terminalIsReady(terminal, windowID: windowID) {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func terminalIsReady(_ terminal: NSRunningApplication, windowID: CGWindowID?) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == terminal.processIdentifier else { return false }
        guard let windowID else { return true }
        return TerminalTabFocus.isOnScreen(windowID: windowID, processID: terminal.processIdentifier)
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
