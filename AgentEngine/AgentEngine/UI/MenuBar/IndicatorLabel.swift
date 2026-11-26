//
//  IndicatorLabel.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 07.09.2026.
//

import AppKit
import SwiftUI

struct IndicatorLabel: View {
    let state: AgentSessionState

    var body: some View {
        Image(nsImage: MenuBarGlyph.image(needsAttention: state.needsAction))
            .accessibilityLabel("Agent Engine: \(state.displayName)")
    }
}

/// A template version of the app icon: a panel with three terminal rows. When an agent needs the
/// user, the middle row shortens and gains a dot, so the cue is a shape change rather than color.
enum MenuBarGlyph {
    private static let normal = draw(needsAttention: false)
    private static let attention = draw(needsAttention: true)

    static func image(needsAttention: Bool) -> NSImage {
        needsAttention ? attention : normal
    }

    private static func draw(needsAttention: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()

            let panel = NSBezierPath(roundedRect: NSRect(x: 1.5, y: 2, width: 15, height: 14), xRadius: 3.5, yRadius: 3.5)
            panel.lineWidth = 1.4
            panel.stroke()

            func row(y: CGFloat, width: CGFloat) {
                NSBezierPath(roundedRect: NSRect(x: 4.5, y: y, width: width, height: 1.9), xRadius: 0.95, yRadius: 0.95).fill()
            }
            row(y: 11.3, width: 9)
            row(y: 8.05, width: needsAttention ? 5 : 9)
            row(y: 4.8, width: 9)

            if needsAttention {
                NSBezierPath(ovalIn: NSRect(x: 10.9, y: 7.3, width: 3.4, height: 3.4)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
