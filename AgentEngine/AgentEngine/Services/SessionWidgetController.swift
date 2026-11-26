import AppKit
import Combine
import SwiftUI

@MainActor
final class SessionWidgetController {
    static let visibilityKey = "widget.visible"
    static let scaleKey = "widget.scale"
    static let resetPositionNotification = Notification.Name("AgentEngine.resetWidgetPosition")
    private static let frameKey = "widget.frame"
    private static let margin: CGFloat = 12
    private static let scaleRange: ClosedRange<Double> = 0.75...2

    private let store: SessionStore
    private let focusService = SessionFocusService()
    private let panel: NSPanel
    private var cancellables = Set<AnyCancellable>()
    private var dragStart: (mouse: CGPoint, origin: CGPoint)?
    private var resizeStart: (mouseX: CGFloat, width: CGFloat, scale: Double, topLeft: CGPoint)?
    private var isDragging = false

    init(store: SessionStore, usage: UsageStore) {
        self.store = store
        UserDefaults.standard.register(defaults: [Self.visibilityKey: true])

        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let root = SessionWidgetView(
            onSelect: { [weak self] session in self?.select(session) },
            onDragChanged: { [weak self] in self?.dragChanged() },
            onDragEnded: { [weak self] in self?.dragEnded() },
            onResizeChanged: { [weak self] in self?.resizeChanged() },
            onResizeEnded: { [weak self] in self?.resizeEnded() }
        )
        .environmentObject(store)
        .environmentObject(usage)
        let hosting = NSHostingController(rootView: AnyView(root))
        hosting.sizingOptions = [.preferredContentSize]
        panel.contentViewController = hosting

        NotificationCenter.default.publisher(for: NSWindow.didResizeNotification, object: panel)
            .merge(with: NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification))
            .sink { [weak self] _ in self?.place() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: Self.resetPositionNotification)
            .sink { [weak self] _ in
                UserDefaults.standard.removeObject(forKey: Self.frameKey)
                UserDefaults.standard.removeObject(forKey: Self.scaleKey)
                self?.place()
            }
            .store(in: &cancellables)

        store.$sessions
            .map { !$0.isEmpty }
            .removeDuplicates()
            .combineLatest(
                NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
                    .map { _ in UserDefaults.standard.bool(forKey: Self.visibilityKey) }
                    .prepend(UserDefaults.standard.bool(forKey: Self.visibilityKey))
                    .removeDuplicates()
            )
            .receive(on: RunLoop.main)
            .sink { [weak self] hasSessions, isEnabled in self?.setVisible(hasSessions && isEnabled) }
            .store(in: &cancellables)
    }

    private func select(_ session: AgentSession) {
        guard !isDragging else { return }
        focusService.focus(session)
        store.acknowledge(session.id)
    }

    private func dragChanged() {
        guard resizeStart == nil else { return }
        let mouse = NSEvent.mouseLocation
        guard let start = dragStart else {
            dragStart = (mouse, panel.frame.origin)
            isDragging = true
            return
        }
        panel.setFrameOrigin(CGPoint(x: start.origin.x + mouse.x - start.mouse.x,
                                     y: start.origin.y + mouse.y - start.mouse.y))
    }

    private func dragEnded() {
        guard dragStart != nil else { return }
        dragStart = nil
        UserDefaults.standard.set(NSStringFromRect(panel.frame), forKey: Self.frameKey)
        place()
        // The row button fires on mouse-up after the gesture ends; swallow that click.
        DispatchQueue.main.async { [weak self] in self?.isDragging = false }
    }

    /// Scales the widget from the bottom-right grip; content (and therefore the panel) follows the scale.
    private func resizeChanged() {
        let mouse = NSEvent.mouseLocation
        guard let start = resizeStart else {
            // The move gesture may have seen this mouse-down first; undo it.
            if let move = dragStart {
                panel.setFrameOrigin(move.origin)
                dragStart = nil
            }
            let frame = panel.frame
            resizeStart = (mouse.x, frame.width, UserDefaults.standard.object(forKey: Self.scaleKey) as? Double ?? 1,
                           CGPoint(x: frame.minX, y: frame.maxY))
            isDragging = true
            return
        }
        let scale = start.scale * Double((start.width + mouse.x - start.mouseX) / start.width)
        UserDefaults.standard.set(min(max(scale, Self.scaleRange.lowerBound), Self.scaleRange.upperBound),
                                  forKey: Self.scaleKey)
    }

    private func resizeEnded() {
        guard resizeStart != nil else { return }
        resizeStart = nil
        UserDefaults.standard.set(NSStringFromRect(panel.frame), forKey: Self.frameKey)
        place()
        DispatchQueue.main.async { [weak self] in self?.isDragging = false }
    }

    private func setVisible(_ visible: Bool) {
        if visible {
            place()
            panel.orderFrontRegardless()
        } else {
            panel.orderOut(nil)
        }
    }

    /// Restores the saved position, keeping the edge nearest the screen border fixed as rows come and go.
    private func place() {
        guard dragStart == nil else { return }
        let size = panel.frame.size
        if let resizeStart {
            panel.setFrameOrigin(CGPoint(x: resizeStart.topLeft.x, y: resizeStart.topLeft.y - size.height))
            return
        }
        let saved = UserDefaults.standard.string(forKey: Self.frameKey).map(NSRectFromString)
        let screen = saved.flatMap { rect in NSScreen.screens.first { $0.visibleFrame.intersects(rect) } }
            ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }

        var origin: CGPoint
        if let saved {
            let anchorsTop = saved.midY > visible.midY
            let anchorsRight = saved.midX > visible.midX
            origin = CGPoint(x: anchorsRight ? saved.maxX - size.width : saved.minX,
                             y: anchorsTop ? saved.maxY - size.height : saved.minY)
        } else {
            origin = CGPoint(x: visible.maxX - size.width - Self.margin, y: visible.maxY - size.height - Self.margin)
        }
        origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
        origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)
        panel.setFrameOrigin(origin)
    }
}
