//
//  AgentEngineApp.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 03.09.2026.
//

import SwiftUI

struct AgentEngineApp: App {
    @StateObject private var store: SessionStore
    private let services: AppServices

    init() {
        let services = AppServices()
        self.services = services
        _store = StateObject(wrappedValue: services.store)
    }
    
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
