//
//  SystemWindows.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 27.11.2026.
//

import AppKit
import SwiftUI

// MARK: - Settings on the current Desktop

/// SwiftUI remembers the Desktop a Settings window was last shown on and reopens it there.
/// `moveToActiveSpace` makes the next order-front follow the Desktop the user is on.
enum SettingsWindow {
    private static weak var window: NSWindow?
    private static let behavior: NSWindow.CollectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

    static func note(_ window: NSWindow) {
        self.window = window
        window.collectionBehavior.formUnion(behavior)
    }

    /// Shows Settings on the active Desktop instead of the one that last hosted the window.
    static func openOnActiveSpace(_ open: @escaping () -> Void) {
        if let window = resolve() {
            note(window)
            // Drop the old Desktop before SwiftUI orders the window in, or activating the app
            // switches to that Desktop.
            if !window.isOnActiveSpace {
                window.orderOut(nil)
            }
        }
        open()
        DispatchQueue.main.async {
            guard let window = resolve() else { return }
            note(window)
            if !window.isOnActiveSpace {
                window.orderOut(nil)
                window.makeKeyAndOrderFront(nil)
            }
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private static func resolve() -> NSWindow? {
        if let window { return window }
        let found = NSApp.windows.first { candidate in
            candidate.styleMask.contains(.titled) && candidate.level == .normal && !(candidate is NSPanel)
        }
        window = found
        return found
    }
}

/// The handoff history window. SwiftUI would otherwise reopen it on the desktop that last hosted it.
enum HandoffWindow {
    private static weak var window: NSWindow?
    private static let behavior: NSWindow.CollectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

    static func note(_ window: NSWindow) {
        self.window = window
        window.collectionBehavior.formUnion(behavior)
    }

    static func openOnActiveSpace(_ open: @escaping () -> Void) {
        if let window, !window.isOnActiveSpace {
            window.orderOut(nil)
        }
        open()
        DispatchQueue.main.async {
            guard let window else { return }
            note(window)
            if !window.isOnActiveSpace {
                window.orderOut(nil)
                window.makeKeyAndOrderFront(nil)
            }
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

struct SettingsSpaceAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { SettingsSpaceView() }
    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window { SettingsWindow.note(window) }
    }
}

private final class SettingsSpaceView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        SettingsWindow.note(window)
    }
}

// MARK: - Menu bar panel

/// The menu bar panel is sized by its content and, when that changes, SwiftUI can leave it offset from
/// the menu bar with its old shadow behind. This pins the panel's top edge just under the menu bar after
/// every resize, and closes the agent flyout when the panel loses focus.
struct MenuPanelAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { MenuPanelAnchorView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class MenuPanelAnchorView: NSView {
    private static let gap: CGFloat = 4
    private var isAdjusting = false
    private var observers: [NSObjectProtocol] = []

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let window else { return }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.pin(window) }
            },
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { _ in
                MainActor.assumeIsolated { MenuFlyout.shared.hide() }
            },
            center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.pin(window) }
            },
        ]
        if window.isKeyWindow { pin(window) }
    }

    private func pin(_ window: NSWindow) {
        guard !isAdjusting, let screen = window.screen ?? NSScreen.main else { return }
        isAdjusting = true
        defer { isAdjusting = false }
        let top = screen.visibleFrame.maxY - Self.gap
        if abs(window.frame.maxY - top) > 0.5 {
            var frame = window.frame
            frame.origin.y = top - frame.height
            window.setFrame(frame, display: true)
        }
        window.invalidateShadow()
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }
}
