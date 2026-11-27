import Foundation

/// Terminal and iTerm2 expose each tab's TTY over AppleScript, which is the only way to bring the exact
/// tab running an agent to the front. The first use shows macOS's one-time "control Terminal" prompt;
/// if the user declines, callers fall back to activating the app.
nonisolated enum TerminalTabFocus {
    static let supportedApplications: Set<String> = ["com.apple.Terminal", "com.googlecode.iterm2"]

    /// Selects the tab and raises its window; the app must already be frontmost, or Terminal ignores the reordering.
    /// Returns false when the tab isn't found or automation is denied.
    static func focus(bundleID: String, tty: String) async -> Bool {
        guard let source = script(bundleID: bundleID, tty: tty) else { return false }
        return await Task.detached(priority: .userInitiated) {
            var error: NSDictionary?
            let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
            return error == nil && result?.booleanValue == true
        }.value
    }

    static func script(bundleID: String, tty: String) -> String? {
        // The TTY comes from an untrusted event file and is interpolated into the script.
        let prefix = "/dev/ttys"
        let number = tty.dropFirst(prefix.count)
        guard tty.hasPrefix(prefix), (1...4).contains(number.count), number.allSatisfy({ ("0"..."9").contains($0) })
        else { return nil }

        switch bundleID {
        case "com.apple.Terminal":
            return """
            tell application id "com.apple.Terminal"
                repeat with w in windows
                    repeat with t in tabs of w
                        if tty of t is "\(tty)" then
                            set miniaturized of w to false
                            set selected of t to true
                            set index of w to 1
                            return true
                        end if
                    end repeat
                end repeat
            end tell
            return false
            """
        case "com.googlecode.iterm2":
            return """
            tell application id "com.googlecode.iterm2"
                repeat with w in windows
                    repeat with t in tabs of w
                        repeat with s in sessions of t
                            if tty of s is "\(tty)" then
                                try
                                    set miniaturized of w to false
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
}
