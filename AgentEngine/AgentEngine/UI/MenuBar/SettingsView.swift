//
//  SettingsView.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 07.09.2026.
//

import Foundation
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @AppStorage(SessionWidgetController.visibilityKey) private var widgetVisible = true
    @AppStorage(AlertSoundPlayer.enabledKey) private var soundsEnabled = true
    @AppStorage(SessionWidgetController.collapsesAutomaticallyKey) private var collapsesAutomatically = false
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var launchAtLoginError: String?
    
    private var isInstalled: Bool {
        Bundle.main.bundlePath.hasPrefix("/Applications/")
    }
    
    var body: some View {
        Form {
            Section("General") {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in setLaunchAtLogin(enabled) }
                if let launchAtLoginError {
                    Text(launchAtLoginError).font(.caption).foregroundStyle(.red)
                }
                Toggle("Show floating agent list", isOn: $widgetVisible)
                Toggle("Collapse the agent list automatically", isOn: $collapsesAutomatically)
                    .help("Keeps the list collapsed to the name and status, and expands it while the pointer is over it.")
                Toggle("Play sounds when an agent finishes, needs you or fails", isOn: $soundsEnabled)
                LabeledContent("Agent list position and size") {
                    Button("Reset") {
                        NotificationCenter.default.post(name: SessionWidgetController.resetPositionNotification, object: nil)
                    }
                }
            }
            
            Section {
                IntegrationRow(title: "Claude Code", configurator: .claude())
                IntegrationRow(title: "Codex CLI", configurator: .codex(),
                               note: "After connecting, run /hooks in Codex once and trust the Agent Engine hooks.")
            } header: {
                Text("Agents")
            } footer: {
                if !isInstalled {
                    Text("This copy runs from \(Bundle.main.bundlePath). Hooks point at the app that connects them, so connect from the copy installed in /Applications.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            
            Section {
                ForEach(EditorBridge.Editor.allCases.filter { $0.applicationURL != nil }) { editor in
                    EditorBridgeRow(editor: editor)
                }
            } header: {
                Text("Editor terminals")
            } footer: {
                Text("A small companion extension lets Agent Engine jump to the exact window and terminal tab inside the editor.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
    
    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = error.localizedDescription
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

private struct EditorBridgeRow: View {
    let editor: EditorBridge.Editor
    
    @State private var isInstalled = false
    @State private var isInstalling = false
    @State private var message: String?
    @State private var isError = false
    
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(editor.displayName)
                Text(isInstalled ? "Extension installed" : "Extension not installed")
                    .font(.caption).foregroundStyle(.secondary)
                if let message {
                    Text(message).font(.caption).foregroundStyle(isError ? .red : .secondary)
                }
            }
            Spacer()
            if isInstalling {
                ProgressView().controlSize(.small)
            } else {
                Button(isInstalled ? "Reinstall" : "Install") { install() }
            }
        }
        .onAppear { isInstalled = EditorBridge.isExtensionInstalled(in: editor) }
    }
    
    private func install() {
        isInstalling = true
        message = nil
        let editor = editor
        Task {
            let result = await Task.detached { Result { try EditorBridge.installExtension(in: editor) } }.value
            isInstalling = false
            isInstalled = EditorBridge.isExtensionInstalled(in: editor)
            switch result {
            case .success:
                isError = false
                message = "Reload open \(editor.displayName) windows if it doesn’t pick up the extension."
            case .failure(let error):
                isError = true
                message = error.localizedDescription
            }
        }
    }
}

private struct IntegrationRow: View {
    let title: String
    let configurator: HookConfigurator
    var note: String?
    
    @State private var status: HookConfigurator.Status = .notConnected
    @State private var errorMessage: String?
    
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(statusText).font(.caption).foregroundStyle(.secondary)
                if let note, status == .connected {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
                if let errorMessage {
                    Text(errorMessage).font(.caption).foregroundStyle(.red)
                }
            }
            Spacer()
            if status != .notConnected {
                Button("Disconnect") { perform(configurator.disconnect) }
            }
            if status != .connected {
                Button(connectTitle) { perform(configurator.connect) }
            }
        }
        .onAppear { status = configurator.status() }
    }
    
    private var statusText: String {
        switch status {
        case .connected: "Connected · \(configurator.configURL.path)"
        case .outdated: "Hooks are from an older version of Agent Engine"
        case .needsRepair: "Hooks point at a different copy of Agent Engine"
        case .notConnected: "Not connected"
        }
    }
    
    private var connectTitle: String {
        switch status {
        case .outdated: "Update"
        case .needsRepair: "Repair"
        default: "Connect"
        }
    }
    
    private func perform(_ action: () throws -> Void) {
        do {
            try action()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        status = configurator.status()
    }
}
