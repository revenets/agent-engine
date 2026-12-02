import CoreGraphics
import Foundation

/// Terminal and iTerm2 expose each tab's TTY over AppleScript, which is the only way to bring the exact
/// tab running an agent to the front. The first use shows macOS's one-time "control Terminal" prompt;
/// if the user declines, callers fall back to activating the app.
nonisolated enum TerminalTabFocus {
    static let supportedApplications: Set<String> = ["com.apple.Terminal", "com.googlecode.iterm2"]

    static func terminalWindowID(tty: String) async -> CGWindowID? {
        guard let source = terminalScript(tty: tty, action: "return id of w") else { return nil }
        let worker = Task.detached(priority: .userInitiated) {
            run(source).flatMap { CGWindowID(exactly: $0.int32Value) }.flatMap { $0 == 0 ? nil : $0 }
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    static func isOnScreen(windowID: CGWindowID, processID: Int32) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]]
        return windows?.contains {
            ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == windowID
                && ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == processID
        } == true
    }

    /// Selects the tab after the caller has activated its application and confirmed Terminal's window is on screen.
    static func focus(bundleID: String, tty: String, processID: Int32, windowID: CGWindowID?) async {
        guard !Task.isCancelled, let source = script(bundleID: bundleID, tty: tty, windowID: windowID) else { return }
        let worker = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return }
            if let windowID, !isOnScreen(windowID: windowID, processID: processID) { return }
            _ = run(source)
        }
        await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func run(_ source: String) -> NSAppleEventDescriptor? {
        guard !Task.isCancelled else { return nil }
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        return error == nil ? result : nil
    }

    private static func isValidTTY(_ tty: String) -> Bool {
        // The TTY comes from an untrusted event file and is interpolated into the script.
        let prefix = "/dev/ttys"
        let number = tty.dropFirst(prefix.count)
        return tty.hasPrefix(prefix) && (1...4).contains(number.count)
            && number.allSatisfy { ("0"..."9").contains($0) }
    }

    static func script(bundleID: String, tty: String, windowID: CGWindowID? = nil) -> String? {
        guard isValidTTY(tty) else { return nil }
        switch bundleID {
        case "com.apple.Terminal":
            guard let windowID else { return nil }
            return terminalScript(tty: tty, windowID: windowID, action: """
            if not frontmost of w then set frontmost of w to true
            if not selected of t then set selected of t to true
            return true
            """)
        case "com.googlecode.iterm2":
            return """
            tell application id "com.googlecode.iterm2"
                repeat with w in windows
                    repeat with t in tabs of w
                        repeat with s in sessions of t
                            if tty of s is "\(tty)" then
                                try
                                    if miniaturized of w then set miniaturized of w to false
                                end try
                                tell w to select
                                tell t to select
                                tell s to select
                                return true
                            end if
                        end repeat
                    end repeat
                end repeat
            end tell
            return false
            """
        default:
            return nil
        }
    }

    private static func terminalScript(tty: String, windowID: CGWindowID? = nil, action: String) -> String? {
        guard isValidTTY(tty) else { return nil }
        let windows = windowID.map { "{window id \($0)}" } ?? "windows"
        return """
        tell application id "com.apple.Terminal"
            repeat with w in \(windows)
                repeat with t in tabs of w
                    if tty of t is "\(tty)" then
                        \(action)
                    end if
                end repeat
            end repeat
        end tell
        return false
        """
    }
}
