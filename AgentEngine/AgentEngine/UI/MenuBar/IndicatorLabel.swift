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
        Image(nsImage: MenuBarGlyph.image(for: state))
            .accessibilityLabel("Agent Engine: \(state.displayName)")
    }
}

/// A template version of the app icon: a panel with three terminal rows. A working agent turns the
/// rows into an equalizer, short then long then medium. An agent waiting on the user goes back to
/// even rows with a dot on the middle one, and that dot wins when another agent is still working.
enum MenuBarGlyph {
    enum Mark: Equatable {
        case plain
        case working
        case attention
    }

    private static let plain = draw(.plain)
    private static let working = draw(.working)
    private static let attention = draw(.attention)

    /// Waiting, approval and failure outrank a running agent, matching `StateAggregator`.
    static func mark(for state: AgentSessionState) -> Mark {
        if state.needsAction { return .attention }
        if state == .running { return .working }
        return .plain
    }

    static func image(for state: AgentSessionState) -> NSImage {
        switch mark(for: state) {
        case .plain: plain
        case .working: working
        case .attention: attention
        }
    }

    private static func draw(_ mark: Mark) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()

            let panel = NSBezierPath(roundedRect: NSRect(x: 1.5, y: 2, width: 15, height: 14), xRadius: 3.5, yRadius: 3.5)
            panel.lineWidth = 1.4
            panel.stroke()

            func row(y: CGFloat, width: CGFloat) {
                NSBezierPath(roundedRect: NSRect(x: 4.5, y: y, width: width, height: 1.9), xRadius: 0.95, yRadius: 0.95).fill()
            }
            let widths: (CGFloat, CGFloat, CGFloat) = switch mark {
            case .plain: (9, 9, 9)
            case .working: (4, 9, 6)
            case .attention: (9, 5, 9)
            }
            row(y: 11.3, width: widths.0)
            row(y: 8.05, width: widths.1)
            row(y: 4.8, width: widths.2)

            if mark == .attention {
                NSBezierPath(ovalIn: NSRect(x: 10.9, y: 7.3, width: 3.4, height: 3.4)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
