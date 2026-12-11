//
//  HandoffHistoryView.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 08.12.2026.
//

import AppKit
import SwiftUI

struct HandoffHistoryView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(HandoffSkill.enabledKey) private var enabled = false
    @AppStorage(AppLanguage.storageKey) private var languageCode = AppLanguage.system.rawValue
    @State private var notes: [HandoffNote] = []
    @State private var selection: HandoffNote.ID?
    @State private var collapsedProjects: Set<String> = []
    @State private var confirmProjectDelete = false

    private let handoffs = HandoffStore()

    private var language: AppLanguage { AppLanguage(rawValue: languageCode) ?? .system }

    private var selected: HandoffNote? { notes.first { $0.id == selection } }

    private var projects: [String] {
        var seen: [String] = []
        for note in notes where !seen.contains(note.project) { seen.append(note.project) }
        return seen
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(projects, id: \.self) { project in
                    Section(isExpanded: Binding(
                        get: { !collapsedProjects.contains(project) },
                        set: { expanded in
                            if expanded { collapsedProjects.remove(project) }
                            else { collapsedProjects.insert(project) }
                        }
                    )) {
                        ForEach(notes.filter { $0.project == project }) { note in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: rowTitle(note))
                                Text(note.updated, format: .relative(presentation: .named))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .tag(note.id)
                        }
                    } header: {
                        Text(URL(fileURLWithPath: project).lastPathComponent)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 220)
        } detail: {
            if let selected {
                noteDetail(selected)
            } else {
                Text(verbatim: language.string("No handoffs yet"))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 640, minHeight: 420)
        .background(HandoffSpaceAnchor())
        .task { await refresh() }
        .onChange(of: enabled) { _, on in
            if !on { dismiss() }
        }
    }

    private func noteDetail(_ note: HandoffNote) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    section("Goal", note.goal)
                    section("Decisions", note.decisions)
                    section("Done", note.done)
                    section("Next", note.next)
                    section("Check", note.check)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            Divider()
            HStack {
                Spacer()
                Button(language.string("Delete")) { delete(note) }
                Button(language.string("Delete project notes")) { confirmProjectDelete = true }
            }
            .padding(12)
        }
        .confirmationDialog(language.string("Delete every note for %@?", note.projectName),
                            isPresented: $confirmProjectDelete, titleVisibility: .visible) {
            Button(language.string("Delete project notes"), role: .destructive) {
                try? handoffs.deleteProject(at: note.project)
                reload()
            }
        }
    }

    private func section(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title).font(.headline)
            Text(verbatim: text.isEmpty ? "—" : text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func rowTitle(_ note: HandoffNote) -> String {
        let status = language.string(note.status.rawValue.capitalized)
        let owner = note.owner == .claude ? "Claude" : "Codex"
        return "\(owner) · \(status)"
    }

    private func delete(_ note: HandoffNote) {
        try? handoffs.delete(note)
        reload()
    }

    private func reload() {
        notes = handoffs.notes()
        if selection == nil { selection = notes.first?.id }
        if let selection, !notes.contains(where: { $0.id == selection }) {
            self.selection = notes.first?.id
        }
    }

    private func refresh() async {
        while !Task.isCancelled {
            reload()
            try? await Task.sleep(for: .seconds(2))
        }
    }
}

struct HandoffSpaceAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { HandoffSpaceView() }
    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window { HandoffWindow.note(window) }
    }
}

private final class HandoffSpaceView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        HandoffWindow.note(window)
    }
}
