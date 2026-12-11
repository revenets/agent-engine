import AppKit

/// Where the widget rests on a display: the nearest corner and the distance from it.
/// Being relative to a display, the same placement fits any screen the widget moves to.
nonisolated struct WidgetPlacement: Equatable {
    var anchorsRight: Bool
    var anchorsTop: Bool
    /// Distance from the anchored side of the area to the same side of the widget.
    var horizontalInset: CGFloat
    var verticalInset: CGFloat

    init(anchorsRight: Bool, anchorsTop: Bool, horizontalInset: CGFloat, verticalInset: CGFloat) {
        self.anchorsRight = anchorsRight
        self.anchorsTop = anchorsTop
        self.horizontalInset = horizontalInset
        self.verticalInset = verticalInset
    }

    /// The placement of `frame` within `area`, anchored to the corner nearest its center.
    init(frame: CGRect, in area: CGRect) {
        anchorsRight = frame.midX > area.midX
        anchorsTop = frame.midY > area.midY
        horizontalInset = max(0, anchorsRight ? area.maxX - frame.maxX : frame.minX - area.minX)
        verticalInset = max(0, anchorsTop ? area.maxY - frame.maxY : frame.minY - area.minY)
    }

    /// The origin of a widget of `size` placed in `area`, kept fully inside it where it fits.
    func origin(for size: CGSize, in area: CGRect) -> CGPoint {
        let x = anchorsRight ? area.maxX - horizontalInset - size.width : area.minX + horizontalInset
        let y = anchorsTop ? area.maxY - verticalInset - size.height : area.minY + verticalInset
        return CGPoint(x: min(max(x, area.minX), area.maxX - size.width),
                       y: min(max(y, area.minY), area.maxY - size.height))
    }

    // MARK: - Storage

    private enum Key {
        static let right = "right", top = "top", x = "x", y = "y"
    }

    init?(dictionary: [String: Any]) {
        guard let right = dictionary[Key.right] as? Bool, let top = dictionary[Key.top] as? Bool,
              let x = dictionary[Key.x] as? Double, let y = dictionary[Key.y] as? Double else { return nil }
        self.init(anchorsRight: right, anchorsTop: top, horizontalInset: x, verticalInset: y)
    }

    var dictionary: [String: Any] {
        [Key.right: anchorsRight, Key.top: anchorsTop, Key.x: Double(horizontalInset), Key.y: Double(verticalInset)]
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// The part of the screen the widget may cover: everything except the menu bar, Dock included.
    var widgetArea: CGRect {
        var area = frame
        area.size.height = visibleFrame.maxY - area.minY
        return area
    }

    static func screen(withDisplayID id: CGDirectDisplayID) -> NSScreen? {
        screens.first { $0.displayID == id }
    }

    /// The screen that shows most of `rect`.
    static func screen(mostlyShowing rect: CGRect) -> NSScreen? {
        var best: (screen: NSScreen, area: CGFloat)?
        for screen in screens {
            let overlap = screen.frame.intersection(rect)
            guard !overlap.isNull else { continue }
            let area = overlap.width * overlap.height
            if area > 0, area > best?.area ?? 0 { best = (screen, area) }
        }
        return best?.screen
    }
}

/// The display the user is working on: the one showing the frontmost window of the active app.
enum ActiveDisplay {
    /// Smaller windows are palettes or helpers that don't say where the user is working.
    private static let minimumWindowSide: CGFloat = 60

    /// Window positions come without the Screen Recording permission; titles and contents are not read.
    /// `excluding` skips the widget itself, which can be the frontmost window of Agent Engine.
    static func current(excluding excludedWindow: Int) -> NSScreen? {
        guard let processID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let primary = NSScreen.screens.first,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        // The list runs front to back.
        for window in windows {
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == processID,
                  (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  (window[kCGWindowNumber as String] as? NSNumber)?.intValue != excludedWindow,
                  (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                  let boundsInfo = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsInfo as CFDictionary),
                  bounds.width >= minimumWindowSide, bounds.height >= minimumWindowSide else { continue }
            // Window bounds have their origin at the top-left of the primary display, y growing down.
            let frame = CGRect(x: bounds.minX, y: primary.frame.maxY - bounds.maxY,
                               width: bounds.width, height: bounds.height)
            if let screen = NSScreen.screen(mostlyShowing: frame) { return screen }
        }
        return nil
    }
}
