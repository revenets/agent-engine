//
//  MenuContentView.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 07.09.2026.
//

import Foundation
import AppKit
import SwiftUI

struct MenuContentView: View {
    @EnvironmentObject private var store: SessionStore
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Agent Engine").font(.headline)
            
            if store.sortedSessons.isEmpty {
                Text("No agent sessions").foregroundStyle(.secondary)
            } else {
                ForEach(store.sortedSessons) {
                    session in VStack(alignment: .leading, spacing: 4) {
                        Text(session.projectName).fontWeight(.semibold)
                        Text("\(session.id.providerID.rawValue) · \(session.state.rawValue)").font(.caption).foregroundStyle(.secondary)
                        
                        HStack {
                            Button("Open") {
                                // Add SessionFocusService in Milestone 11.
                            }
                            Button("Mark handled") {
                                store.markHandled(session.id)
                            }
                        }
                    }
                    
                    Divider()
                }
            }
            
            #if DEBUG
            HStack {
                Button("Run") {store.receive(.mock(type: .workStarted))}
                Button("Wait") {store.receive(.mock(type: .attentionRequired))}
                Button("Approve") {store.receive(.mock(type: .approvalRequired))}
                Button("Fail") {store.receive(.mock(type: .failed))}
            }
            #endif
            
            SettingsLink {
                Label("Settings...", systemImage: "gearshape")
            }
            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
        }
        .padding()
        .frame(width: 320)
    }
}
