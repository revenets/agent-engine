import AppKit

/// A transparent layer over the widget whose outer few points act as resize handles.
/// Clicks elsewhere fall through to the SwiftUI content underneath.
final class EdgeResizeView: NSView {
    struct Edges: OptionSet {
        let rawValue: Int
        static let left = Edges(rawValue: 1 << 0)
        static let right = Edges(rawValue: 1 << 1)
        static let top = Edges(rawValue: 1 << 2)
        static let bottom = Edges(rawValue: 1 << 3)
    }

    var onBegan: (Edges) -> Void = { _ in }
    /// Reports the pointer's movement since the drag began, in screen points (y grows upward).
    var onChanged: (Edges, CGVector) -> Void = { _, _ in }
    var onEnded: () -> Void = {}
    /// The panel never becomes the active app, so SwiftUI hover tracking doesn't fire; this does.
    var onHoverChanged: (Bool) -> Void = { _ in }

    private static let thickness: CGFloat = 5
    private var dragEdges: Edges = []
    private var dragStart: CGPoint = .zero
    private var showsResizeCursor = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview else { return nil }
        return edges(at: convert(point, from: superview)).isEmpty ? nil : self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseMoved(with event: NSEvent) {
        guard dragEdges.isEmpty else { return }
        updateCursor(for: edges(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged(true)
    }

    override func mouseExited(with event: NSEvent) {
        // Stay expanded while a resize drag leaves the window; mouse-up settles it.
        onHoverChanged(!dragEdges.isEmpty)
        guard dragEdges.isEmpty else { return }
        updateCursor(for: [])
    }

    override func mouseDown(with event: NSEvent) {
        dragEdges = edges(at: convert(event.locationInWindow, from: nil))
        guard !dragEdges.isEmpty else { return }
        dragStart = NSEvent.mouseLocation
        onBegan(dragEdges)
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragEdges.isEmpty else { return }
        let mouse = NSEvent.mouseLocation
        onChanged(dragEdges, CGVector(dx: mouse.x - dragStart.x, dy: mouse.y - dragStart.y))
    }

    override func mouseUp(with event: NSEvent) {
        guard !dragEdges.isEmpty else { return }
        dragEdges = []
        onEnded()
        let point = convert(event.locationInWindow, from: nil)
        onHoverChanged(bounds.contains(point))
        updateCursor(for: edges(at: point))
    }

    private func edges(at point: CGPoint) -> Edges {
        guard bounds.contains(point) else { return [] }
        var edges: Edges = []
        if point.x < Self.thickness { edges.insert(.left) }
        if point.x > bounds.width - Self.thickness { edges.insert(.right) }
        // Views are not flipped: y = 0 is the bottom edge.
        if point.y < Self.thickness { edges.insert(.bottom) }
        if point.y > bounds.height - Self.thickness { edges.insert(.top) }
        return edges
    }

    private func updateCursor(for edges: Edges) {
        if let cursor = Self.cursor(for: edges) {
            cursor.set()
            showsResizeCursor = true
        } else if showsResizeCursor {
            NSCursor.arrow.set()
            showsResizeCursor = false
        }
    }

    private static func cursor(for edges: Edges) -> NSCursor? {
        guard !edges.isEmpty else { return nil }
        if #available(macOS 15.0, *) {
            let position: NSCursor.FrameResizePosition
            switch edges {
            case [.top, .left]: position = .topLeft
            case [.top, .right]: position = .topRight
            case [.bottom, .left]: position = .bottomLeft
            case [.bottom, .right]: position = .bottomRight
            case .top: position = .top
            case .bottom: position = .bottom
            case .left: position = .left
            default: position = .right
            }
            return .frameResize(position: position, directions: .all)
        }
        return edges.isDisjoint(with: [.left, .right]) ? .resizeUpDown : .resizeLeftRight
    }
}

/// macOS ignores cursor changes from apps that aren't frontmost unless the connection opts in.
/// Agent Engine never comes to the front, so the widget's resize cursors depend on this.
enum BackgroundCursor {
    static func enable() {
        let connection = CGSDefaultConnection()
        _ = CGSSetConnectionProperty(connection, connection, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }
}

@_silgen_name("_CGSDefaultConnection")
private func CGSDefaultConnection() -> Int32

@_silgen_name("CGSSetConnectionProperty")
private func CGSSetConnectionProperty(_ connection: Int32, _ target: Int32, _ key: CFString, _ value: CFTypeRef) -> Int32
