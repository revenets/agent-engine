import AppKit
import Combine
import SwiftUI

@MainActor
final class SessionWidgetController {
    static let alwaysOnTopKey = "widget.alwaysOnTop"
    static let collapsesAutomaticallyKey = "widget.collapsesAutomatically"
    static let followsActiveDisplayKey = "widget.followsActiveDisplay"
    static let hoverAnimationDuration: TimeInterval = 0.25
    private static let hoverCollapseDelay: Duration = .seconds(10)
    private static let statusRevealDuration: Duration = .seconds(5)
    private static let raisedLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
    /// Keeps the list open briefly after the pointer leaves, so aiming for an edge doesn't collapse it.
    private static let hoverExitDelay: Duration = .milliseconds(400)
    static let scaleKey = "widget.scale"
    static let resetPositionNotification = Notification.Name("AgentEngine.resetWidgetPosition")
    private static let frameKey = "widget.frame"
    private static let placementKey = "widget.placement"
    /// Catches window switches inside one app and windows moved between displays, which send no notification.
    private static let activeDisplayCheckInterval: TimeInterval = 1
    private static let margin: CGFloat = 12
    private static let scaleRange: ClosedRange<Double> = 0.75...2

    private let store: SessionStore
    private let focusService = SessionFocusService()
    private let hover = WidgetHoverState()
    private let panel: NSPanel
    private let hosting: NSHostingController<AnyView>
    private var cancellables = Set<AnyCancellable>()
    private var dragStart: (mouse: CGPoint, origin: CGPoint)?
    private var isDragging = false
    /// `anchor` is the corner opposite the dragged edges, kept fixed while the widget scales.
    private var resizeStart: (size: CGSize, scale: Double, anchor: CGPoint, edges: EdgeResizeView.Edges)?
    private var collapseTask: Task<Void, Never>?
    private var lowerPanelTask: Task<Void, Never>?
    private var displayedStates: [SessionKey: AgentSessionState]
    /// After the 10-second timeout the list stays collapsed until the pointer leaves and comes back.
    private var collapsedWhileHovered = false
    /// The display the widget follows. It changes only when the active display does,
    /// so a widget dragged onto another display stays there until the user switches.
    private var followedDisplay: CGDirectDisplayID?
    private var lastActiveDisplay: CGDirectDisplayID?
    private var activeDisplayTimer: Timer?

    private var followsActiveDisplay: Bool {
        UserDefaults.standard.bool(forKey: Self.followsActiveDisplayKey)
    }

    private var scale: Double {
        get { UserDefaults.standard.object(forKey: Self.scaleKey) as? Double ?? 1 }
        set { UserDefaults.standard.set(min(max(newValue, Self.scaleRange.lowerBound), Self.scaleRange.upperBound), forKey: Self.scaleKey) }
    }

    init(store: SessionStore, usage: UsageStore) {
        self.store = store
        displayedStates = Self.displayedStates(for: store.sortedSessions)
        UserDefaults.standard.register(defaults: [Self.alwaysOnTopKey: false, Self.collapsesAutomaticallyKey: false,
                                                  Self.followsActiveDisplayKey: false])

        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.level = .normal
        panel.acceptsMouseMovedEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        // The real view captures `self`, so it's installed once all properties are set.
        hosting = NSHostingController(rootView: AnyView(EmptyView()))
        hosting.rootView = AnyView(
            SessionWidgetView(
                onSelect: { [weak self] session in self?.select(session) },
                onDragChanged: { [weak self] in self?.dragChanged() },
                onDragEnded: { [weak self] in self?.dragEnded() }
            )
            .environmentObject(store)
            .environmentObject(usage)
            .environmentObject(hover)
        )
        hosting.sizingOptions = [.preferredContentSize]
        panel.contentViewController = hosting

        BackgroundCursor.enable()
        let edges = EdgeResizeView(frame: hosting.view.bounds)
        edges.autoresizingMask = [.width, .height]
        edges.onBegan = { [weak self] in self?.resizeBegan($0) }
        edges.onChanged = { [weak self] in self?.resizeChanged($0, by: $1) }
        edges.onEnded = { [weak self] in self?.resizeEnded() }
        edges.onHoverChanged = { [weak self] hovering in self?.hoverChanged(hovering) }
        hosting.view.addSubview(edges)

        let center = NotificationCenter.default
        center.publisher(for: NSWindow.didResizeNotification, object: panel)
            .sink { [weak self] _ in self?.place() }
            .store(in: &cancellables)
        center.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.place() }
            .store(in: &cancellables)

        center.publisher(for: Self.resetPositionNotification)
            .sink { [weak self] _ in
                UserDefaults.standard.removeObject(forKey: Self.frameKey)
                UserDefaults.standard.removeObject(forKey: Self.placementKey)
                UserDefaults.standard.removeObject(forKey: Self.scaleKey)
                self?.place()
            }
            .store(in: &cancellables)

        store.$sessions
            .combineLatest(store.$claudeBackgroundSessions)
            .combineLatest(
                center.publisher(for: UserDefaults.didChangeNotification)
                    .map { _ in UserDefaults.standard.bool(forKey: Self.alwaysOnTopKey) }
                    .prepend(UserDefaults.standard.bool(forKey: Self.alwaysOnTopKey))
                    .removeDuplicates()
            )
            .receive(on: RunLoop.main)
            .sink { [weak self] _, alwaysOnTop in self?.updatePanel(alwaysOnTop: alwaysOnTop) }
            .store(in: &cancellables)

        let workspace = NSWorkspace.shared.notificationCenter
        Publishers.Merge(workspace.publisher(for: NSWorkspace.didActivateApplicationNotification),
                         workspace.publisher(for: NSWorkspace.activeSpaceDidChangeNotification))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.followActiveDisplay() }
            .store(in: &cancellables)
        center.publisher(for: UserDefaults.didChangeNotification)
            .map { _ in UserDefaults.standard.bool(forKey: Self.followsActiveDisplayKey) }
            .prepend(UserDefaults.standard.bool(forKey: Self.followsActiveDisplayKey))
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] follows in
                guard let self else { return }
                // Turning it off keeps the widget on the display it was last dragged to.
                followedDisplay = nil
                lastActiveDisplay = nil
                if follows { followActiveDisplay() } else { place() }
            }
            .store(in: &cancellables)
        let timer = Timer(timeInterval: Self.activeDisplayCheckInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.followActiveDisplay() }
        }
        timer.tolerance = Self.activeDisplayCheckInterval / 2
        RunLoop.main.add(timer, forMode: .common)
        activeDisplayTimer = timer
    }

    private func select(_ session: AgentSession) {
        guard !isDragging else { return }
        focusService.focus(session)
        store.acknowledge(session.id)
    }

    // MARK: - Moving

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
        saveFrame()
        place()
        // The row button fires on mouse-up after the gesture ends; swallow that click.
        DispatchQueue.main.async { [weak self] in self?.isDragging = false }
    }

    // MARK: - Resizing

    /// Dragging an edge changes the scale; the content (and so the panel) grows to match while the
    /// opposite edges stay put.
    private func resizeBegan(_ edges: EdgeResizeView.Edges) {
        let frame = panel.frame
        let anchor = CGPoint(x: edges.contains(.left) ? frame.maxX : frame.minX,
                             y: edges.contains(.top) ? frame.minY : frame.maxY)
        resizeStart = (frame.size, scale, anchor, edges)
    }

    private func resizeChanged(_ edges: EdgeResizeView.Edges, by delta: CGVector) {
        guard let start = resizeStart, start.size.width > 0, start.size.height > 0 else { return }
        let factor: CGFloat
        if edges.contains(.right) {
            factor = (start.size.width + delta.dx) / start.size.width
        } else if edges.contains(.left) {
            factor = (start.size.width - delta.dx) / start.size.width
        } else if edges.contains(.top) {
            factor = (start.size.height + delta.dy) / start.size.height
        } else {
            factor = (start.size.height - delta.dy) / start.size.height
        }
        scale = start.scale * Double(factor)
    }

    private func resizeEnded() {
        guard resizeStart != nil else { return }
        // Apply the last scale step now so the saved frame has the final size.
        panel.layoutIfNeeded()
        place()
        resizeStart = nil
        saveFrame()
        place()
    }

    // MARK: - Placement

    private static func displayedStates(for sessions: [AgentSession]) -> [SessionKey: AgentSessionState] {
        Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0.displayState) })
    }

    private func updatePanel(alwaysOnTop: Bool) {
        let states = Self.displayedStates(for: store.sortedSessions)
        let statusChanged = states.contains { displayedStates[$0.key] != $0.value }
        displayedStates = states

        if !panel.isVisible { updateFollowedDisplay() }
        guard !states.isEmpty else {
            lowerPanelTask?.cancel()
            lowerPanelTask = nil
            panel.orderOut(nil)
            panel.level = .normal
            return
        }
        if alwaysOnTop {
            lowerPanelTask?.cancel()
            lowerPanelTask = nil
            if !panel.isVisible || panel.level != Self.raisedLevel {
                place()
                panel.level = Self.raisedLevel
                panel.orderFrontRegardless()
            }
        } else if statusChanged {
            place()
            panel.level = Self.raisedLevel
            panel.orderFrontRegardless()
            lowerPanelTask?.cancel()
            lowerPanelTask = Task { [weak self] in
                try? await Task.sleep(for: Self.statusRevealDuration)
                guard !Task.isCancelled, let self else { return }
                self.panel.level = .normal
                self.panel.orderBack(nil)
                self.lowerPanelTask = nil
            }
        } else if lowerPanelTask == nil, !panel.isVisible || panel.level != .normal {
            if !panel.isVisible { place() }
            panel.level = .normal
            panel.orderBack(nil)
        }
    }

    private func saveFrame() {
        let frame = panel.frame
        UserDefaults.standard.set(NSStringFromRect(frame), forKey: Self.frameKey)
        guard let screen = NSScreen.screen(mostlyShowing: frame) ?? panel.screen else { return }
        UserDefaults.standard.set(WidgetPlacement(frame: frame, in: screen.widgetArea).dictionary, forKey: Self.placementKey)
        // The display the widget was dropped on is followed until the active display changes.
        if followsActiveDisplay { followedDisplay = screen.displayID }
    }

    // MARK: - Following the active display

    /// Moves the widget when the user starts working on another display.
    private func followActiveDisplay() {
        guard panel.isVisible, updateFollowedDisplay() else { return }
        place()
    }

    /// Returns whether the display to follow changed.
    @discardableResult
    private func updateFollowedDisplay() -> Bool {
        guard followsActiveDisplay, NSScreen.screens.count > 1, dragStart == nil, resizeStart == nil,
              let active = ActiveDisplay.current(excluding: panel.windowNumber)?.displayID,
              active != lastActiveDisplay else { return false }
        lastActiveDisplay = active
        guard active != followedDisplay else { return false }
        followedDisplay = active
        return true
    }

    // MARK: - Hover expansion

    private func hoverChanged(_ hovering: Bool) {
        guard UserDefaults.standard.bool(forKey: Self.collapsesAutomaticallyKey) else { return }
        collapseTask?.cancel()
        guard hovering else {
            collapseTask = Task { [weak self] in
                try? await Task.sleep(for: Self.hoverExitDelay)
                guard !Task.isCancelled, let self else { return }
                // Cleared only once the pointer has stayed away, so a brief slip off the edge
                // doesn't reopen a list that the 10-second timeout already folded up.
                self.collapsedWhileHovered = false
                self.hover.isExpanded = false
            }
            return
        }
        guard !collapsedWhileHovered else { return }
        hover.isExpanded = true
        collapseTask = Task { [weak self] in
            try? await Task.sleep(for: Self.hoverCollapseDelay)
            guard !Task.isCancelled, let self else { return }
            self.collapsedWhileHovered = true
            self.hover.isExpanded = false
        }
    }

    /// Restores the saved position, keeping the edge nearest the screen border fixed as rows come and go.
    private func place() {
        guard dragStart == nil else { return }
        let size = panel.frame.size
        if let resizeStart {
            panel.setFrameOrigin(CGPoint(x: resizeStart.edges.contains(.left) ? resizeStart.anchor.x - size.width
                                                                                : resizeStart.anchor.x,
                                         y: resizeStart.edges.contains(.top) ? resizeStart.anchor.y
                                                                             : resizeStart.anchor.y - size.height))
            return
        }
        guard let origin = restingOrigin(for: size) else { return }
        panel.setFrameOrigin(origin)
    }

    /// Keeps the corner nearest the screen edge fixed as the widget grows and shrinks.
    private func restingOrigin(for size: CGSize) -> CGPoint? {
        let saved = UserDefaults.standard.string(forKey: Self.frameKey).map(NSRectFromString)
        let savedScreen = saved.flatMap(NSScreen.screen(mostlyShowing:))
        let followed = followsActiveDisplay ? followedDisplay.flatMap(NSScreen.screen(withDisplayID:)) : nil
        guard let screen = followed ?? savedScreen ?? NSScreen.main else { return nil }
        let area = screen.widgetArea

        // Frames saved before placements existed are converted on their own display.
        let placement = (UserDefaults.standard.dictionary(forKey: Self.placementKey).flatMap(WidgetPlacement.init(dictionary:)))
            ?? saved.map { WidgetPlacement(frame: $0, in: (savedScreen ?? screen).widgetArea) }
        if let placement {
            return placement.origin(for: size, in: area)
        }
        let visible = screen.visibleFrame
        return WidgetPlacement(anchorsRight: true, anchorsTop: true,
                               horizontalInset: area.maxX - visible.maxX + Self.margin,
                               verticalInset: area.maxY - visible.maxY + Self.margin)
            .origin(for: size, in: area)
    }
}
