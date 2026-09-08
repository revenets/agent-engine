//
//  IndicatorLabel.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 07.09.2026.
//

import Foundation
import SwiftUI

struct IndicatorLabel: View {
    let state: AgentSessionState
    
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("indicator.blinkingEnabled") private var blinkingEnabled = true
    
    var body: some View {
        if let interval = activeBlinkInterval {
            TimelineView(.periodic(from: .now, by: interval)) {
                context in let phase = Int(context.date.timeIntervalSinceReferenceDate / interval)
                indicatorImage(isOn: phase.isMultiple(of: 2))
            }
        } else {
            indicatorImage(isOn: true)
        }
    }
    
    private var activeBlinkInterval: TimeInterval? {
        guard blinkingEnabled, !reduceMotion else {
            return nil
        }
        
        switch state {
        case .waiting: return 0.65
        case .approvalRequired: return 0.3
        default: return nil
        }
    }
    
    private func indicatorImage(isOn: Bool) -> some View {
        Image(systemName: symbolName).opacity(isOn ? 1.0 : 0.2).accessibilityLabel(accessibilityText)
    }
    
    private var symbolName: String {
        switch state {
        case .idle: "circle.dotted"
        case .running: "gearshape"
        case .waiting: "exclamationmark.triangle"
        case .approvalRequired: "exclamationmark.octagon"
        case .failed: "xmark.octagon"
        case .disconnected: "bolt.slash"
        }
    }
    
    private var accessibilityText: String {
        "Agent Engine: \(state.rawValue)"
    }
}
