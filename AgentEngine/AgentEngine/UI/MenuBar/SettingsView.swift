//
//  SettingsView.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 07.09.2026.
//

import Foundation
import SwiftUI

struct SettingsView: View {
    @AppStorage("indicator.blinkingEnabled") private var blinkingEnabled = true
    
    var body: some View {
        Form {
            Toggle("Blink when attention is required", isOn: $blinkingEnabled)
        }.padding().frame(width: 420)
    }
}
