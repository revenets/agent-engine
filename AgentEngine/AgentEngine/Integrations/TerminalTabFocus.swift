import CoreGraphics
import Darwin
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

    struct WindowFrame: Equatable {
        let id: CGWindowID
        let frame: CGRect
        let hasSpace: Bool
    }

    /// Terminal's native tabs are separate windows. Only the selected tab of a group belongs to a desktop;
    /// the hidden tabs have none, and focusing one opens the group on the current desktop. The visible tab
    /// shares the hidden tab's frame, so it is the window to focus first.
    static func visibleWindow(ofTab tab: CGWindowID, among windows: [WindowFrame]) -> CGWindowID? {
        guard let target = windows.first(where: { $0.id == tab }) else { return nil }
        if target.hasSpace { return tab }
        let group = windows.filter { $0.hasSpace && $0.frame == target.frame }
        return group.count == 1 ? group[0].id : nil
    }

    static func visibleWindow(ofTab tab: CGWindowID, processID: Int32) -> CGWindowID? {
        guard let info = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return nil }
        let windows = info.compactMap { window -> WindowFrame? in
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == processID,
                  (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let id = (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  let hasSpace = WindowSpaces.hasSpace(id)
            else { return nil }
            return WindowFrame(id: id, frame: frame, hasSpace: hasSpace)
        }
        return visibleWindow(ofTab: tab, among: windows)
    }

    /// Brings a window that already sits on a desktop to the front. macOS switches to that desktop instead of moving it.
    static func front(windowID: CGWindowID) async -> Bool {
        let source = """
        tell application id "com.apple.Terminal"
            set w to window id \(windowID)
            if miniaturized of w then set miniaturized of w to false
            set frontmost of w to true
            return true
        end tell
        """
        let worker = Task.detached(priority: .userInitiated) {
            run(source)?.booleanValue == true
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

    /// Selects the tab and asks its application to focus the owning window.
    static func focus(bundleID: String, tty: String, windowID: CGWindowID?) async -> Bool {
        guard !Task.isCancelled, let source = script(bundleID: bundleID, tty: tty, windowID: windowID) else { return false }
        let worker = Task.detached(priority: .userInitiated) {
            run(source)?.booleanValue == true
        }
        return await withTaskCancellationHandler {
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
            if miniaturized of w then set miniaturized of w to false
            if not selected of t then set selected of t to true
            if not frontmost of w then set frontmost of w to true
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

/// Reads which desktops (Spaces) a window belongs to from the window server. There is no public API for this.
/// Returns nil when the call is unavailable, so callers keep their previous behavior.
nonisolated enum WindowSpaces {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopySpaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private static let allSpaces: Int32 = 0x7

    private static let functions: (connection: MainConnection, copySpaces: CopySpaces)? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let connection = dlsym(handle, "SLSMainConnectionID"),
              let copySpaces = dlsym(handle, "SLSCopySpacesForWindows")
        else { return nil }
        return (unsafeBitCast(connection, to: MainConnection.self), unsafeBitCast(copySpaces, to: CopySpaces.self))
    }()

    static func hasSpace(_ windowID: CGWindowID) -> Bool? {
        guard let functions else { return nil }
        let spaces = functions.copySpaces(functions.connection(), allSpaces, [NSNumber(value: windowID)] as CFArray)?
            .takeRetainedValue() as? [NSNumber]
        return !(spaces ?? []).isEmpty
    }
}
