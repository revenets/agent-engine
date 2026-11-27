//
//  SystemWindows.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 27.11.2026.
//

import AppKit
import SwiftUI

// MARK: - Menu panel

/// On macOS 26 and later the menu-bar window is a few points taller than its SwiftUI content.
/// The system paints a second rounded backing in that gap, and the shadow is clipped into a hard edge.
/// One material fill covers the whole window, and the host window itself stays clear so its shadow
/// follows that single shape.
struct MenuPanelChrome: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .background {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(.regularMaterial)
                        .ignoresSafeArea()
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
                        .ignoresSafeArea()
                }
                .background(MenuPanelWindowAnchor())
        } else {
            content
        }
    }
}

@available(macOS 26.0, *)
private struct MenuPanelWindowAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { MenuPanelChromeView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

@available(macOS 26.0, *)
private final class MenuPanelChromeView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        clearHostChrome()
    }

    override func layout() {
        super.layout()
        clearHostChrome()
    }

    private func clearHostChrome() {
        guard let window else { return }
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        for backing in [window.contentView, window.contentView?.superview].compactMap({ $0 }) {
            backing.wantsLayer = true
            backing.layer?.backgroundColor = NSColor.clear.cgColor
            backing.layer?.borderWidth = 0
            backing.layer?.shadowOpacity = 0
            backing.layer?.masksToBounds = false
        }
        window.invalidateShadow()
    }
}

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
