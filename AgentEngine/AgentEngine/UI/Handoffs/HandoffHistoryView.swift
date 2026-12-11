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
                            noteRow(note).tag(note.id)
                        }
                    } header: {
                        projectHeader(project)
                    }
                    .headerProminence(.increased)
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

    /// The project is the heading of its group: folder, full-contrast name and how many notes it holds.
    private func projectHeader(_ project: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "folder.fill").foregroundStyle(.secondary)
            Text(URL(fileURLWithPath: project).lastPathComponent)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            Text("\(notes.filter { $0.project == project }.count)")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
        }
        .textCase(nil)
        .padding(.top, 2)
        .padding(.bottom, 8)
    }

    private func noteRow(_ note: HandoffNote) -> some View {
        HStack(spacing: 8) {
            ProviderGlyph.image(for: note.owner.providerID, size: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: note.owner == .claude ? "Claude" : "Codex")
                Text(note.updated, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            statusBadge(note.status, isSelected: note.id == selection)
        }
        .padding(.vertical, 2)
        .padding(.leading, 10)
    }

    private func statusBadge(_ status: HandoffNote.Status, isSelected: Bool) -> some View {
        let color: Color = switch status {
        case .working: Color(red: 0.93, green: 0.63, blue: 0.27)
        case .ready: Color(red: 0.38, green: 0.78, blue: 0.48)
        case .done: .secondary
        }
        return Text(verbatim: language.string(status.rawValue.capitalized))
            .font(.caption)
            .foregroundStyle(isSelected ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(color))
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
