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
    @EnvironmentObject private var usage: UsageStore
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @AppStorage(HandoffSkill.enabledKey) private var handoffsEnabled = false
    private let focusService = SessionFocusService()
    
    @ObservedObject private var flyout = MenuFlyout.shared
    @State private var cardTops: [AccountSlot.ID: CGFloat] = [:]

    var body: some View {
        let sessions = store.sortedSessions
        VStack(alignment: .leading, spacing: 0) {
            overview(sessions)
            #if DEBUG
            Divider().padding(.vertical, 6)
            DisclosureGroup("Debug events") {
                VStack(alignment: .leading, spacing: 4) {
                    debugControls(title: "Codex", providerID: .codex, sessionID: "demo-codex", projectName: "Creatext", terminal: "com.apple.Terminal")
                    debugControls(title: "Claude", providerID: .claude, sessionID: "demo-claude", projectName: "Budgeterian", terminal: "com.googlecode.iterm2")
                }
                .padding(.top, 4)
            }
            .font(.caption)
            .padding(.horizontal, 8)
            #endif

            Divider().padding(.vertical, 6)
            if handoffsEnabled {
                MenuItemButton(title: "Handoffs") {
                    HandoffWindow.openOnActiveSpace { openWindow(id: "handoffs") }
                }
            }
            MenuItemButton(title: "Settings…", shortcut: "⌘,") {
                SettingsWindow.openOnActiveSpace { openSettings() }
            }
            .keyboardShortcut(",", modifiers: .command)
            MenuItemButton(title: "Quit Agent Engine", shortcut: "⌘Q") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
        }
        .padding(6)
        .frame(width: 340, alignment: .leading)
        .background(MenuPanelAnchor())
        .onDisappear { flyout.hide() }
    }

    /// The same cards every time, so the panel keeps its height when sessions come and go.
    private func overview(_ sessions: [AgentSession]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header(for: sessions)
            Divider().padding(.vertical, 6)
            TimelineView(.periodic(from: .now, by: usage.showsFiveHourCountdown ? 1 : 30)) { context in
                VStack(spacing: 6) {
                    ForEach(AccountSlot.all()) { slot in
                        let own = slot.sessions(in: sessions, usage: usage)
                        AccountCard(slot: slot, sessions: own,
                                    limits: usage.planLimits[.init(providerID: slot.providerID, accountID: slot.accountID)],
                                    isSelected: flyout.slotID == slot.id,
                                    now: context.date) {
                            flyout.toggle(slot, cardTop: cardTops[slot.id] ?? 0, store: store, usage: usage)
                        }
                        .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).minY }) { cardTops[slot.id] = $0 }
                    }
                }
            }
        }
    }

    private func header(for sessions: [AgentSession]) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Agent Engine").font(.headline)
            Spacer()
            Text(summary(of: sessions)).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.top, 4)
    }
    
    private func summary(of sessions: [AgentSession]) -> String {
        let needAction = sessions.filter(\.needsAction).count
        let working = sessions.filter { $0.displayState == .running }.count
        let done = sessions.filter { $0.state == .completed }.count
        var parts: [String] = []
        if needAction > 0 { parts.append("\(needAction) need\(needAction == 1 ? "s" : "") you") }
        if working > 0 { parts.append("\(working) working") }
        if done > 0 { parts.append("\(done) done") }
        if parts.isEmpty { return sessions.isEmpty ? "" : "All quiet" }
        return parts.joined(separator: " · ")
    }
    
    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "terminal")
                .font(.system(size: 22))
                .foregroundStyle(.tertiary)
            Text("No agent sessions")
                .font(.system(size: 12, weight: .medium))
            Text("Start Claude Code or Codex in a terminal to see its agents here.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .padding(.horizontal, 12)
    }
    
    #if DEBUG
    private func debugControls(title: String, providerID: ProviderID, sessionID: String, projectName: String, terminal: String) -> some View {
        HStack(spacing: 4) {
            Text(title).frame(width: 40, alignment: .leading)
            ForEach([("Run", AgentEventType.workStarted), ("Done", .turnCompleted), ("Ask", .attentionRequired), ("Approve", .approvalRequired), ("Fail", .failed), ("End", .sessionEnded)], id: \.0) { label, type in
                Button(label) {
                    store.receive(.mock(type: type, providerID: providerID, sessionID: sessionID, projectName: projectName, terminalBundleID: terminal))
                }
                .controlSize(.mini)
            }
        }
    }
    #endif
}

private struct MenuItemButton: View {
    let title: String
    var shortcut: String?
    let action: () -> Void
    
    @State private var isHovered = false
    
    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                if let shortcut {
                    Text(shortcut).foregroundStyle(isHovered ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.secondary))
                }
            }
            .font(.system(size: 13))
            .foregroundStyle(isHovered ? .white : .primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(isHovered ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
