//
//  HandoffStore.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 08.12.2026.
//

import Foundation

/// The task notes agents write outside the project. One folder per project, one file per rewrite.
nonisolated struct HandoffStore: Sendable {
    static let maxFileSize = 32 * 1024
    /// Older rewrites are not used. The newest note is the one the other agent reads.
    static let notesKeptPerProject = 5

    let directory: URL

    init(directory: URL = AppPaths.supportDirectory.appendingPathComponent("handoffs", isDirectory: true)) {
        self.directory = directory
    }

    /// The same name Claude and Codex compute from a working directory. Slashes become "--".
    static func folderName(forProjectPath path: String) -> String {
        let absolute = URL(fileURLWithPath: path).standardizedFileURL.path
        let trimmed = absolute.hasPrefix("/") ? String(absolute.dropFirst()) : absolute
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: true).map { part -> String in
            let mapped = part.map { character -> Character in
                character.isLetter || character.isNumber || character == "." || character == "_" || character == "-"
                    ? character : "-"
            }
            let collapsed = collapseDashes(String(mapped))
            return collapsed.isEmpty ? "x" : collapsed
        }
        let joined = parts.joined(separator: "--")
        guard joined.count > 120 else { return joined.isEmpty ? "project" : joined }
        return "\(joined.prefix(50))--\(joined.suffix(50))"
    }

    func notes() -> [HandoffNote] {
        let root = directory.standardizedFileURL
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        let parsed = folders.flatMap { folder -> [HandoffNote] in
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  isInside(folder, root) else { return [] }
            let files = (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles])) ?? []
            return files.compactMap { url in
                guard url.pathExtension == "md", isInside(url, root),
                      let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true, let size = values.fileSize, size <= Self.maxFileSize,
                      let text = try? String(contentsOf: url, encoding: .utf8), text.utf8.count <= Self.maxFileSize
                else { return nil }
                return HandoffNote.parse(text, fileURL: url)
            }
        }
        return prune(parsed, root: root).sorted { $0.updated > $1.updated }
    }

    private func prune(_ notes: [HandoffNote], root: URL) -> [HandoffNote] {
        var drop: Set<String> = []
        for group in Dictionary(grouping: notes, by: \.project).values {
            let sorted = group.sorted {
                if $0.updated != $1.updated { return $0.updated > $1.updated }
                return ($0.fileURL?.path ?? "") > ($1.fileURL?.path ?? "")
            }
            for note in sorted.dropFirst(Self.notesKeptPerProject) {
                guard let url = note.fileURL, isInside(url, root) else { continue }
                try? FileManager.default.removeItem(at: url)
                drop.insert(url.standardizedFileURL.path)
                let folder = url.deletingLastPathComponent()
                if isInside(folder, root),
                   (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
                    try? FileManager.default.removeItem(at: folder)
                }
            }
        }
        return notes.filter { note in
            guard let path = note.fileURL?.standardizedFileURL.path else { return true }
            return !drop.contains(path)
        }
    }

    func delete(_ note: HandoffNote) throws {
        guard let url = note.fileURL, isInside(url, directory.standardizedFileURL) else { return }
        try FileManager.default.removeItem(at: url)
    }

    func deleteProject(at path: String) throws {
        let folder = directory.appendingPathComponent(Self.folderName(forProjectPath: path), isDirectory: true)
        guard isInside(folder, directory.standardizedFileURL),
              FileManager.default.fileExists(atPath: folder.path) else { return }
        try FileManager.default.removeItem(at: folder)
    }

    private func isInside(_ url: URL, _ root: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
        return path.hasPrefix(base)
    }

    private static func collapseDashes(_ text: String) -> String {
        var result = ""
        for character in text {
            if character == "-", result.last == "-" { continue }
            result.append(character)
        }
        return result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }
}
