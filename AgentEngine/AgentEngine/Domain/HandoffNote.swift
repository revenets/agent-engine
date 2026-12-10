//
//  HandoffNote.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 08.12.2026.
//

import Foundation

/// One rewrite of the task note an agent stores so the other agent can continue.
nonisolated struct HandoffNote: Equatable, Identifiable, Sendable {
    enum Status: String, Sendable {
        case working, ready, done
    }

    enum Owner: String, Sendable {
        case claude, codex

        var providerID: ProviderID {
            switch self {
            case .claude: .claude
            case .codex: .codex
            }
        }

        var other: Owner { self == .claude ? .codex : .claude }
    }

    var status: Status
    var owner: Owner
    var updated: Date
    var project: String
    var goal: String
    var decisions: String
    var done: String
    var next: String
    var check: String
    /// Set when the note was read from disk.
    var fileURL: URL?

    var id: String { fileURL?.path ?? "\(project)-\(updated.timeIntervalSince1970)" }
    var projectName: String { URL(fileURLWithPath: project).lastPathComponent }

    /// Reads a note an agent wrote. Anything that is not this format is ignored.
    static func parse(_ text: String, fileURL: URL? = nil) -> HandoffNote? {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "# Handoff" else { return nil }
        var fields: [String: String] = [:]
        var index = 1
        while index < lines.count, !lines[index].hasPrefix("## ") {
            let line = lines[index]
            index += 1
            guard let separator = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<separator]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
            if !key.isEmpty { fields[key] = value }
        }
        guard let status = fields["status"].flatMap(Status.init(rawValue:)),
              let owner = fields["owner"].flatMap(Owner.init(rawValue:)),
              let updated = fields["updated"].flatMap(Self.date(from:)),
              let project = fields["project"], Self.isProjectPath(project)
        else { return nil }
        var sections: [String: String] = [:]
        var title: String?
        var body: [String] = []
        func finish() {
            guard let title else { return }
            sections[title] = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        while index < lines.count {
            if lines[index].hasPrefix("## ") {
                finish()
                title = String(lines[index].dropFirst(3)).trimmingCharacters(in: .whitespaces)
                body = []
            } else {
                body.append(lines[index])
            }
            index += 1
        }
        finish()
        return HandoffNote(status: status, owner: owner, updated: updated, project: project,
                           goal: sections["Goal"] ?? "", decisions: sections["Decisions"] ?? "",
                           done: sections["Done"] ?? "", next: sections["Next"] ?? "",
                           check: sections["Check"] ?? "", fileURL: fileURL)
    }

    func markdown() -> String {
        """
        # Handoff

        status: \(status.rawValue)
        owner: \(owner.rawValue)
        updated: \(Self.stamp(updated))
        project: \(project)

        ## Goal
        \(goal)

        ## Decisions
        \(decisions)

        ## Done
        \(done)

        ## Next
        \(next)

        ## Check
        \(check)
        """
    }

    private static func isProjectPath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains("\n") && path.count <= 1024 && !path.contains("\0")
    }

    private static func date(from text: String) -> Date? {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime]
        return parser.date(from: text)
    }

    static func stamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}
