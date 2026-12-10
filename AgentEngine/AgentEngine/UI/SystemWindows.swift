//
//  SystemWindows.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 27.11.2026.
//

import AppKit
import SwiftUI

// MARK: - Menu panel

enum MenuPanelGeometry {
    static func overflow(content: CGRect, window: CGRect, flipped: Bool) -> EdgeInsets {
        func clamp(_ value: CGFloat) -> CGFloat { min(max(0, value), 40) }
        return EdgeInsets(
            top: clamp(flipped ? content.minY - window.minY : window.maxY - content.maxY),
            leading: clamp(content.minX - window.minX),
            bottom: clamp(flipped ? window.maxY - content.maxY : content.minY - window.minY),
            trailing: clamp(window.maxX - content.maxX)
        )
    }
}

/// On macOS 26 and later the menu-bar window is a few points larger than its SwiftUI content.
/// The system paints a second rounded backing in that gap, and the shadow is clipped into a hard edge.
/// One material fill covers the whole window, and the host window itself stays clear so its shadow
/// follows that single shape. The extra width hangs off the right edge of the screen, which slices
/// the corners, so the window is shifted back on screen.
struct MenuPanelChrome: ViewModifier {
    @State private var overflow = EdgeInsets()

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .background { plate { $0.fill(.regularMaterial) } }
                .overlay { plate { $0.strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1) } }
                .background(MenuPanelWindowAnchor(overflow: $overflow))
        } else {
            content
        }
    }

    /// The rounded plate, grown from the SwiftUI content out to the window's real bounds.
    @available(macOS 26.0, *)
    private func plate<S: View>(@ViewBuilder paint: @escaping (RoundedRectangle) -> S) -> some View {
        GeometryReader { geo in
            paint(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .frame(
                    width: geo.size.width + overflow.leading + overflow.trailing,
                    height: geo.size.height + overflow.top + overflow.bottom
                )
                .offset(x: -overflow.leading, y: -overflow.top)
        }
        .allowsHitTesting(false)
    }
}

@available(macOS 26.0, *)
private struct MenuPanelWindowAnchor: NSViewRepresentable {
    @Binding var overflow: EdgeInsets

    func makeNSView(context: Context) -> NSView {
        let view = MenuPanelChromeView()
        view.onOverflow = { overflow = $0 }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? MenuPanelChromeView)?.onOverflow = { overflow = $0 }
    }
}

@available(macOS 26.0, *)
private final class MenuPanelChromeView: NSView {
    var onOverflow: ((EdgeInsets) -> Void)?
    private var reported: EdgeInsets?
    private var updateScheduled = false
    private var spaceObserver: NSObjectProtocol?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
            self.spaceObserver = nil
        }
        learnedChrome = false
        reported = nil
        guard window != nil else { return }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.scheduleUpdate()
        }
        scheduleUpdate()
    }

    override func layout() {
        super.layout()
        scheduleUpdate()
    }

    /// Frame changes and SwiftUI state updates inside AppKit's layout pass can trigger a nested
    /// layout with transient geometry. Coalesce them until the current pass has finished.
    private func scheduleUpdate() {
        guard !updateScheduled else { return }
        updateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.updateScheduled = false
            guard self.window != nil else { return }
            self.updateChrome()
        }
    }

    private func updateChrome() {
        clearHostChrome()
        if hugContent() {
            scheduleUpdate()
            return
        }
        reportOverflow()
        keepOnScreen()
    }

    deinit {
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
    }

    /// MenuBarExtra keeps the window size from when the menu opened. Removing a row leaves the old
    /// height, and the system draws a second shape in the gap. Shrink or grow to the content, with
    /// the menu bar edge held still.
    private var chrome = EdgeInsets()
    private var learnedChrome = false

    private func hugContent() -> Bool {
        guard let window, let content = window.contentView else { return false }
        let mine = convert(bounds, to: content)
        guard mine.width > 1, mine.height > 1 else { return false }
        let host = content.bounds
        let top: CGFloat
        let bottom: CGFloat
        if content.isFlipped {
            top = mine.minY - host.minY
            bottom = host.maxY - mine.maxY
        } else {
            top = host.maxY - mine.maxY
            bottom = mine.minY - host.minY
        }
        let measured = EdgeInsets(top: top, leading: mine.minX - host.minX, bottom: bottom, trailing: host.maxX - mine.maxX)
        if !learnedChrome, measured.top >= 0, measured.top < 24, measured.bottom >= 0, measured.bottom < 24,
           measured.top + measured.bottom > 0 {
            chrome = measured
            learnedChrome = true
            return false
        }
        guard learnedChrome else { return false }
        let excess = (measured.top - chrome.top) + (measured.bottom - chrome.bottom)
        guard abs(excess) > 8 else { return false }
        var frame = window.frame
        frame.size.height -= excess
        frame.origin.y += excess
        guard frame.size.height > 40 else { return false }
        window.setFrame(frame, display: true)
        return true
    }

    /// How far the window extends past this view. The plate grows by the same amount.
    private func reportOverflow() {
        guard let window, let content = window.contentView else { return }
        let mine = convert(bounds, to: content)
        guard mine.width > 1, mine.height > 1 else { return }
        let windowRect = content.convert(window.convertFromScreen(window.frame), from: nil)
        let next = MenuPanelGeometry.overflow(content: mine, window: windowRect, flipped: content.isFlipped)
        if let reported, !differs(next, reported) { return }
        reported = next
        onOverflow?(next)
    }

    private func differs(_ a: EdgeInsets, _ b: EdgeInsets) -> Bool {
        abs(a.top - b.top) > 0.5 || abs(a.leading - b.leading) > 0.5
            || abs(a.bottom - b.bottom) > 0.5 || abs(a.trailing - b.trailing) > 0.5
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

    /// The material fills the whole window, including the padding macOS adds past the SwiftUI content.
    /// That padding is placed past the right edge of the display, so the corners are cut off.
    private func keepOnScreen() {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        var frame = window.frame
        if frame.maxX > visible.maxX { frame.origin.x -= frame.maxX - visible.maxX }
        if frame.minX < visible.minX { frame.origin.x += visible.minX - frame.minX }
        guard abs(frame.origin.x - window.frame.origin.x) > 0.5 else { return }
        window.setFrameOrigin(frame.origin)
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
