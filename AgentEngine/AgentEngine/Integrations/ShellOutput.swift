//
//  ShellOutput.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 01.12.2026.
//

import AppKit
import Darwin
import Foundation

/// Claude writes a background shell's output to `/private/tmp/claude-<uid>/<project>/<session>/tasks/<id>.output`.
/// Only that path is opened. The command itself is never read or stored.
nonisolated enum ShellOutputFile {
    private static let asciiAlphanumerics = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
    static let rootDirectory = URL(fileURLWithPath: "/private/tmp/claude-\(getuid())", isDirectory: true)

    static func url(sessionID: String, taskID: String, workingDirectory: String?, root: URL = rootDirectory) -> URL? {
        guard let directory = tasksDirectory(sessionID: sessionID, workingDirectory: workingDirectory, root: root),
              let task = component(taskID, extra: ""), task.count <= 32
        else { return nil }
        return directory.appendingPathComponent("\(task).output", isDirectory: false)
    }

    /// Hook IDs stay visible even when the shells are quiet. Recent files cover launches before a hook sees them.
    @MainActor
    static func visibleOutputs(for session: AgentSession, now: Date = .now, root: URL = rootDirectory) -> [URL] {
        guard session.id.providerID == .claude else { return [] }
        var outputs = Set(visibleOutputs(sessionID: session.id.externalSessionID, workingDirectory: session.workingDirectory,
                                         ids: session.shellTaskIDs, tracking: session.shellTaskTracking, now: now, root: root))
        for fork in (session.claudeForks ?? [:]).values {
            guard let sessionID = fork.sessionID else { continue }
            outputs.formUnion(visibleOutputs(sessionID: sessionID, workingDirectory: fork.workingDirectory ?? session.workingDirectory,
                                             ids: fork.shellTaskIDs ?? [], tracking: fork.shellTaskTracking, now: now, root: root))
        }
        return outputs.sorted { $0.path < $1.path }
    }

    private static func visibleOutputs(sessionID: String, workingDirectory: String?, ids: Set<String>,
                                       tracking: AgentSession.ShellTaskTracking?, now: Date, root: URL) -> [URL] {
        guard let directory = tasksDirectory(sessionID: sessionID, workingDirectory: workingDirectory, root: root) else { return [] }
        let cutoff = max(now.addingTimeInterval(-20), tracking?.snapshotAt ?? .distantPast)
        let recent = recentTaskIDs(in: directory, after: cutoff).filter { tracking?.changedAt[$0] == nil }
        return ids.union(recent).compactMap { id in
            guard let task = component(id, extra: ""), task.count <= 32 else { return nil }
            return directory.appendingPathComponent("\(task).output", isDirectory: false)
        }
    }

    private static func recentTaskIDs(in directory: URL, after cutoff: Date) -> Set<String> {
        guard let files = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])
        else { return [] }
        var ids = Set<String>()
        for file in files where file.pathExtension == "output" {
            let id = file.deletingPathExtension().lastPathComponent
            // Agent tasks write output files here too. Only the shell id shape is followed.
            guard isShellFileID(id),
                  let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  modified > cutoff
            else { continue }
            ids.insert(id)
        }
        return ids
    }

    /// Claude's background shell ids are a `b` plus eight lowercase letters or digits.
    static func isShellFileID(_ id: String) -> Bool {
        guard id.count == 9, id.first == "b" else { return false }
        return id.dropFirst().allSatisfy { character in
            character.isASCII && (character.isNumber || (character.isLetter && character.isLowercase))
        }
    }

    private static func tasksDirectory(sessionID: String, workingDirectory: String?, root: URL) -> URL? {
        guard let workingDirectory, !workingDirectory.isEmpty, let session = component(sessionID, extra: "-") else { return nil }
        let slug = String(workingDirectory.unicodeScalars.map { scalar in
            asciiAlphanumerics.contains(scalar) ? Character(scalar) : "-"
        })
        return root.appendingPathComponent(slug, isDirectory: true)
            .appendingPathComponent(session, isDirectory: true)
            .appendingPathComponent("tasks", isDirectory: true)
    }

    private static func component(_ value: String, extra: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let extras = CharacterSet(charactersIn: extra)
        guard (1...64).contains(trimmed.count),
              !trimmed.contains(".."),
              trimmed.unicodeScalars.allSatisfy({ asciiAlphanumerics.contains($0) || extras.contains($0) })
        else { return nil }
        return trimmed
    }
}

/// Opens each running shell's output in its own Terminal window.
nonisolated enum ShellOutputOpener {
    private static let safePathScalars = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789/.-_")

    static func open(_ outputs: [URL]) {
        let urls = outputs.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard let source = script(following: urls) else { return }
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
    }

    /// AppleScript that follows the output files. Nil unless every path is one this app built.
    static func script(following urls: [URL]) -> String? {
        let commands = urls.compactMap(command(for:))
        guard !commands.isEmpty, commands.count == urls.count else { return nil }
        return """
        tell application id "com.apple.Terminal"
            activate
            \(commands.joined(separator: "\n    "))
        end tell
        """
    }

    private static func command(for url: URL) -> String? {
        let path = url.path
        guard path.hasPrefix("/private/tmp/claude-"),
              !path.contains(".."),
              path.unicodeScalars.allSatisfy({ safePathScalars.contains($0) })
        else { return nil }
        let quoted = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let line = "tail -f \(quoted)".replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "do script \"\(line)\""
    }
}
