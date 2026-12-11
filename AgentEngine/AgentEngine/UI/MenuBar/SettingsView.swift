//
//  SettingsView.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 07.09.2026.
//

import AppKit
import Foundation
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @AppStorage(SessionWidgetController.alwaysOnTopKey) private var alwaysOnTop = false
    @AppStorage(AlertSoundPlayer.codexApprovalsEnabledKey) private var codexApprovalSoundsEnabled = true
    @AppStorage(AlertSoundPlayer.enabledKey) private var soundsEnabled = true
    @AppStorage(AlertSoundPlayer.volumeKey) private var soundVolume = AlertSoundPlayer.defaultVolume
    @AppStorage(SessionWidgetController.collapsesAutomaticallyKey) private var collapsesAutomatically = false
    @AppStorage(SessionWidgetController.followsActiveDisplayKey) private var followsActiveDisplay = false
    @AppStorage(AppLanguage.storageKey) private var languageCode = AppLanguage.system.rawValue
    @AppStorage(CodexRateLimits.executablePathKey) private var codexExecutablePath = ""
    @AppStorage(HandoffSkill.enabledKey) private var handoffsEnabled = false
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var launchAtLoginError: String?
    @State private var invalidCodexExecutable = false
    @State private var handoffError: String?
    @State private var accounts = ClaudeAccounts.all()
    
    private func addAccount() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        panel.message = language.string("Choose the account's config folder (CLAUDE_CONFIG_DIR), for example ~/.claude-work")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let account = ClaudeAccount(configDir: url.path, name: "")
        UserDefaults.standard.set((UserDefaults.standard.stringArray(forKey: ClaudeAccounts.dismissedKey) ?? [])
            .filter { $0 != url.path }, forKey: ClaudeAccounts.dismissedKey)
        let updated = ClaudeAccounts.adding(account, to: ClaudeAccounts.load())
        ClaudeAccounts.save(updated)
        accounts = ClaudeAccounts.all()
    }

    private func rename(_ account: ClaudeAccount, to name: String) {
        ClaudeAccounts.setName(name, for: account)
        accounts = ClaudeAccounts.all()
    }

    /// Picks up `~/.claude-*` folders so a second account shows up without being added by hand.
    private func discoverAccounts() {
        var stored = ClaudeAccounts.load()
        for account in ClaudeAccounts.discover() { stored = ClaudeAccounts.adding(account, to: stored) }
        ClaudeAccounts.save(stored)
        accounts = ClaudeAccounts.all()
    }

    private func remove(_ account: ClaudeAccount) {
        try? HookConfigurator.claude(configDirectory: account.url).disconnect()
        ClaudeAccounts.dismiss(account)
        ClaudeAccounts.save(ClaudeAccounts.load().filter { $0.id != account.id })
        accounts = ClaudeAccounts.all()
    }

    private var isInstalled: Bool {
        Bundle.main.bundlePath.hasPrefix("/Applications/")
    }
    
    private var language: AppLanguage {
        AppLanguage(rawValue: languageCode) ?? .system
    }

    private enum Tab: String, CaseIterable, Identifiable {
        case general = "General", claude = "Claude Code", codex = "Codex", editors = "Editor terminals"
        var id: String { rawValue }
        @ViewBuilder var icon: some View {
            switch self {
            case .general: Image(systemName: "gearshape")
            case .claude: Self.providerIcon("ProviderClaudeOutline")
            case .codex: Self.providerIcon("ProviderCodex")
            case .editors: Image(systemName: "terminal")
            }
        }

        /// The sidebar sizes SwiftUI images itself and makes them small and soft. An NSImage with its own
        /// point size is drawn as given.
        private static func providerIcon(_ name: String) -> some View {
            let size = NSSize(width: 20, height: 20)
            let image = (NSImage(named: name)?.copy() as? NSImage) ?? NSImage()
            image.size = size
            image.isTemplate = true
            return Image(nsImage: image).interpolation(.high)
        }
    }

    @State private var tab = Tab.general

    var body: some View {
        NavigationSplitView {
            List(Tab.allCases, selection: $tab) { item in
                Label { Text(language.string(item.rawValue)) } icon: { item.icon }.tag(item)
            }
            .navigationSplitViewColumnWidth(180)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            Group {
                switch tab {
                case .general: generalTab
                case .claude: claudeTab
                case .codex: codexTab
                case .editors: editorsTab
                }
            }
            .formStyle(.grouped)
            .navigationTitle(language.string(tab.rawValue))
        }
        .frame(width: 780, height: 560)
        .background(SettingsSpaceAnchor())
        .onAppear(perform: discoverAccounts)
        .alert(language.string("Choose an executable Codex file."), isPresented: $invalidCodexExecutable) {}
    }

    private var generalTab: some View {
        Form {
            Section {
                Picker(language.string("Language"), selection: languageSelection) {
                    ForEach(AppLanguage.allCases) { option in
                        Text(verbatim: option.menuTitle(shownIn: language)).tag(option.rawValue)
                    }
                }
                Toggle(language.string("Launch at login"), isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in setLaunchAtLogin(enabled) }
                if let launchAtLoginError {
                    Text(verbatim: launchAtLoginError).font(.caption).foregroundStyle(.red)
                }
                Toggle(isOn: $alwaysOnTop) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: language.string("Keep the agent widget above other windows"))
                        Text(verbatim: language.string("When off, the widget comes to the front for 5 seconds when an agent changes status."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $collapsesAutomatically) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: language.string("Keep the agent list compact"))
                        Text(verbatim: language.string("Keeps all agents visible. Hover to see usage details for up to 10 seconds."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $followsActiveDisplay) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: language.string("Show the agent widget on the active display"))
                        Text(verbatim: language.string("With more than one display, the widget moves to the display of the window you are working in."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle(language.string("Play sounds when an agent finishes, needs you or fails"), isOn: $soundsEnabled)
                if soundsEnabled {
                    Toggle(language.string("Play sounds for Codex approval requests"), isOn: $codexApprovalSoundsEnabled)
                    Text(verbatim: language.string("Turn off when using Approve for me. Approval requests remain visible in the agent list."))
                        .font(.caption).foregroundStyle(.secondary)
                    LabeledContent(language.string("Alert volume")) {
                        HStack(spacing: 6) {
                            Image(systemName: "speaker.fill")
                                .accessibilityHidden(true)
                            Group {
                                if #available(macOS 26.0, *) {
                                    Slider(value: $soundVolume, in: 0...1, step: 0.1, label: { EmptyView() }, tick: { value in
                                        SliderTick(value)
                                    })
                                } else {
                                    Slider(value: $soundVolume, in: 0...1, step: 0.1)
                                }
                            }
                            .tint(.gray)
                            .accessibilityLabel(language.string("Alert volume"))
                            Image(systemName: "speaker.wave.3.fill")
                                .accessibilityHidden(true)
                        }
                        .foregroundStyle(.secondary)
                        .frame(width: 240)
                    }
                }
                LabeledContent(language.string("Agent list position and size")) {
                    Button(language.string("Reset")) {
                        NotificationCenter.default.post(name: SessionWidgetController.resetPositionNotification, object: nil)
                    }
                }
            } header: {
                Text(verbatim: language.string("General"))
            }
            

            Section {
                Toggle(isOn: $handoffsEnabled) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: language.string("Handoff notes"))
                        Text(verbatim: language.string("Install skills to save task notes and resume them manually with handoff-resume in Claude or Codex."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .onChange(of: handoffsEnabled) { _, enabled in
                    if enabled {
                        do {
                            try HandoffSkill().install()
                            handoffError = nil
                        } catch {
                            handoffError = error.localizedDescription
                            handoffsEnabled = false
                        }
                    } else if handoffError == nil {
                        HandoffSkill().remove()
                    }
                }
                if let handoffError {
                    Text(verbatim: handoffError).font(.caption).foregroundStyle(.red)
                }
                if handoffsEnabled {
                    Text(verbatim: language.string("If an agent is already running, reload skills in Claude or restart Codex."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text(verbatim: language.string("Handoff notes"))
            }
        }
    }

    private var claudeTab: some View {
        Form {
            Section {
                ForEach(accounts) { account in
                    ClaudeAccountRow(account: account, language: language,
                                     onRename: { rename(account, to: $0) },
                                     onRemove: account.accountID() == nil ? nil : { remove(account) })
                }
                Button(language.string("Add Claude account…")) { addAccount() }
            } header: {
                Text(verbatim: language.string("Claude Code accounts"))
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: language.string("Each account reports its own usage limits. Names appear in the agent list."))
                    if !isInstalled {
                        Text(verbatim: language.string("This copy runs from %@. Hooks point at the app that connects them, so connect from the copy installed in /Applications.", Bundle.main.bundlePath))
                            .foregroundStyle(.orange)
                    }
                }
                .font(.caption)
            }
        }
    }

    private var codexTab: some View {
        Form {
            Section {
                IntegrationRow(title: "Codex CLI", configurator: .codex(), language: language,
                               note: language.string("After connecting, run /hooks in Codex once and trust the Agent Engine hooks."))
                if !codexExecutablePath.isEmpty || CodexRateLimits.executable(configuredPath: nil) == nil {
                    LabeledContent {
                        if !codexExecutablePath.isEmpty {
                            Button(language.string("Reset")) { codexExecutablePath = "" }
                        }
                        Button(language.string("Choose…"), action: chooseCodexExecutable)
                    } label: {
                        Text(verbatim: language.string("Codex executable for plan limits"))
                        if !codexExecutablePath.isEmpty {
                            Text(verbatim: codexExecutablePath)
                                .font(.caption)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(codexExecutablePath)
                        }
                    }
                }
            } header: {
                Text(verbatim: "Codex CLI")
            }
        }
    }

    private var editorsTab: some View {
        Form {
            Section {
                ForEach(EditorBridge.Editor.allCases.filter { $0.applicationURL != nil }) { editor in
                    EditorBridgeRow(editor: editor, language: language)
                }
            } header: {
                Text(verbatim: language.string("Editor terminals"))
            } footer: {
                Text(verbatim: language.string("A small companion extension lets Agent Engine jump to the exact window and terminal tab inside the editor."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func chooseCodexExecutable() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.resolvesAliases = true
        panel.showsHiddenFiles = true
        guard panel.runModal() == .OK, let path = panel.url?.path else { return }
        guard CodexRateLimits.executableFile(at: path) != nil else {
            invalidCodexExecutable = true
            return
        }
        codexExecutablePath = path
    }

    private var languageSelection: Binding<String> {
        Binding {
            languageCode
        } set: { newValue in
            guard let language = AppLanguage(rawValue: newValue) else { return }
            language.apply()
            languageCode = newValue
        }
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
    let language: AppLanguage
    
    @State private var isInstalled = false
    @State private var isInstalling = false
    @State private var message: String?
    @State private var isError = false
    
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: editor.displayName)
                Text(verbatim: language.string(isInstalled ? "Extension installed" : "Extension not installed"))
                    .font(.caption).foregroundStyle(.secondary)
                if let message {
                    Text(message).font(.caption).foregroundStyle(isError ? .red : .secondary)
                }
            }
            Spacer()
            if isInstalling {
                ProgressView().controlSize(.small)
            } else {
                Button(language.string(isInstalled ? "Reinstall" : "Install")) { install() }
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
                message = language.string("Reload open %@ windows if it doesn’t pick up the extension.", editor.displayName)
            case .failure(let error):
                isError = true
                message = error.localizedDescription
            }
        }
    }
}

/// One Claude account: connect its hooks; rename, copy the launch command and remove live in the "…" menu.
private struct ClaudeAccountRow: View {
    let account: ClaudeAccount
    let language: AppLanguage
    let onRename: (String) -> Void
    let onRemove: (() -> Void)?

    @State private var isRenaming = false
    @State private var draft = ""

    var body: some View {
        IntegrationRow(title: title, configurator: .claude(configDirectory: account.url), language: language) {
            Menu {
                Button(language.string("Rename…")) {
                    draft = account.name
                    isRenaming = true
                }
                Button(language.string("Copy launch command")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(account.launchCommand, forType: .string)
                }
                if let onRemove {
                    Divider()
                    Button(language.string("Remove"), role: .destructive, action: onRemove)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(language.string("Options"))
        }
        .alert(language.string("Rename account"), isPresented: $isRenaming) {
            TextField(language.string("Account name"), text: $draft)
            Button(language.string("Save")) { onRename(draft) }
            Button(language.string("Cancel"), role: .cancel) {}
        }
    }

    private var title: String {
        let label = ClaudeAccounts.label(accountID: account.accountID())
        return label.map { "Claude Code · \($0)" } ?? "Claude Code"
    }
}

private struct IntegrationRow<Extra: View>: View {
    let title: String
    let configurator: HookConfigurator
    let language: AppLanguage
    var note: String?
    @ViewBuilder var extra: Extra
    
    @State private var status: HookConfigurator.Status = .notConnected
    @State private var errorMessage: String?
    
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title)
                Text(verbatim: statusText).font(.caption).foregroundStyle(.secondary)
                if let note, status == .connected {
                    Text(verbatim: note).font(.caption).foregroundStyle(.secondary)
                }
                if let errorMessage {
                    Text(errorMessage).font(.caption).foregroundStyle(.red)
                }
            }
            Spacer()
            if status != .notConnected {
                Button(language.string("Disconnect")) { perform(configurator.disconnect) }
            }
            if status != .connected {
                Button(language.string(connectTitle)) { perform(configurator.connect) }
            }
            extra
        }
        .onAppear { status = configurator.status() }
    }
    
    private var statusText: String {
        switch status {
        case .connected: language.string("Connected · %@", configurator.configURL.path)
        case .outdated: language.string("Hooks are from an older version of Agent Engine")
        case .needsRepair: language.string("Hooks point at a different copy of Agent Engine")
        case .notConnected: language.string("Not connected")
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

extension IntegrationRow where Extra == EmptyView {
    init(title: String, configurator: HookConfigurator, language: AppLanguage, note: String? = nil) {
        self.init(title: title, configurator: configurator, language: language, note: note) { EmptyView() }
    }
}
