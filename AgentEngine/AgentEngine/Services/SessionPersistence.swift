import Foundation

struct SessionPersistence {
    let fileURL: URL

    init(fileURL: URL = AppPaths.supportDirectory.appendingPathComponent("sessions.json")) {
        self.fileURL = fileURL
    }

    /// Entries that no longer decode (for example after a model change) are skipped instead of dropping the whole file.
    func load() -> [AgentSession] {
        guard let data = try? Data(contentsOf: fileURL),
              let entries = try? JSONDecoder().decode([Lossy<AgentSession>].self, from: data)
        else { return [] }
        return entries.compactMap(\.value)
    }

    func save(_ sessions: [AgentSession]) {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(sessions).write(to: fileURL, options: .atomic)
        } catch {
            NSLog("Agent Engine: failed to save sessions: \(error)")
        }
    }
}

private struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}
