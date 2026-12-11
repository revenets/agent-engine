import AppKit
import SwiftUI

/// The Claude mark and the Codex mark used in Settings and Handoffs. Sized as an NSImage because
/// sidebars resize SwiftUI images on their own and draw them soft.
enum ProviderGlyph {
    static func image(for provider: ProviderID, size: CGFloat = 20) -> Image {
        let name = provider == .claude ? "ProviderClaudeMark" : "ProviderCodex"
        return image(named: name, size: size)
    }

    static func image(named name: String, size: CGFloat = 20) -> Image {
        let image = (NSImage(named: name)?.copy() as? NSImage) ?? NSImage()
        image.size = NSSize(width: size, height: size)
        image.isTemplate = true
        return Image(nsImage: image).interpolation(.high)
    }
}
