//
//  AgentEngineApp.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 03.09.2026.
//

import SwiftUI

@main
struct AgentEngineApp: App {
    @StateObject private var store = SessionStore()
    
    var body: some Scene {
        MenuBarExtra {
            MenuContentView().environmentObject(store)
        } label: {
            IndicatorLabel(state: store.globalState)
        }
        .menuBarExtraStyle(.window)
        
        Settings {
            SettingsView()
        }
    }
}
