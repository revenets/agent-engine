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

    static func url(sessionID: String, taskID: String, workingDirectory: String?) -> URL? {
        guard let workingDirectory, !workingDirectory.isEmpty,
              let session = component(sessionID, extra: "-"),
              let task = component(taskID, extra: ""),
              (1...32).contains(task.count)
        else { return nil }
        let slug = String(workingDirectory.unicodeScalars.map { scalar in
            asciiAlphanumerics.contains(scalar) ? Character(scalar) : "-"
        })
        guard !slug.isEmpty, !slug.contains("..") else { return nil }
        return URL(fileURLWithPath: "/private/tmp/claude-\(getuid())/\(slug)/\(session)/tasks/\(task).output", isDirectory: false)
    }

    /// Shells whose output file was written moments ago. A quiet command is not listed here; the Stop hook covers that.
    static func recentTaskIDs(sessionID: String, workingDirectory: String?, within age: TimeInterval = 20, now: Date = .now) -> Set<String> {
        guard let directory = tasksDirectory(sessionID: sessionID, workingDirectory: workingDirectory),
              let files = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])
        else { return [] }
        var ids = Set<String>()
        for file in files where file.pathExtension == "output" {
            let id = file.deletingPathExtension().lastPathComponent
            // Agent tasks write output files here too. Only the shell id shape is followed.
            guard isShellFileID(id),
                  let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(modified) < age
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

    private static func tasksDirectory(sessionID: String, workingDirectory: String?) -> URL? {
        guard let file = url(sessionID: sessionID, taskID: "task", workingDirectory: workingDirectory) else { return nil }
        return file.deletingLastPathComponent()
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

    static func open(_ session: AgentSession, taskIDs: [String]) {
        let urls = taskIDs.compactMap {
            ShellOutputFile.url(sessionID: session.id.externalSessionID, taskID: $0, workingDirectory: session.workingDirectory)
        }.filter { FileManager.default.fileExists(atPath: $0.path) }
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
