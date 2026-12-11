//
//  AgentEngineApp.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 03.09.2026.
//

import SwiftUI

struct AgentEngineApp: App {
    @StateObject private var store: SessionStore
    @StateObject private var usage: UsageStore
    private let services: AppServices

    init() {
        AppLanguage.applyStored()
        let services = AppServices()
        self.services = services
        _store = StateObject(wrappedValue: services.store)
        _usage = StateObject(wrappedValue: services.usage)
    }
    
    var body: some Scene {
        MenuBarExtra {
            MenuContentView()
                .environmentObject(store)
                .environmentObject(usage)
        } label: {
            IndicatorLabel(state: store.globalState)
        }
        .menuBarExtraStyle(.window)

        Window("Handoffs", id: "handoffs") {
            HandoffHistoryView()
        }
        .defaultSize(width: 720, height: 480)

        Settings {
            SettingsView()
        }
    }
}
