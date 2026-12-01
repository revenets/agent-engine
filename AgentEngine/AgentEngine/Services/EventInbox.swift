import Foundation

nonisolated enum AppPaths {
    static var supportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Agent Engine", isDirectory: true)
    }
}

/// A directory of one-file-per-event JSON documents. Hooks write into it whether or not the app
/// is running; the app drains it at launch and whenever the directory changes.
struct EventInbox {
    static let maxEventSize = 64 * 1024
    enum WriteError: Error { case eventTooLarge }

    let directory: URL

    init(directory: URL = AppPaths.supportDirectory.appendingPathComponent("inbox", isDirectory: true)) {
        self.directory = directory
    }

    func prepare() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    func write(_ event: AgentEvent) throws {
        try prepare()
        let data = try JSONEncoder().encode(event)
        guard data.count <= Self.maxEventSize else { throw WriteError.eventTooLarge }
        // File names sort chronologically, so draining replays events in order.
        let name = String(format: "%.6f", event.timestamp.timeIntervalSince1970) + "-" + event.id.uuidString
        try data.write(to: directory.appendingPathComponent("\(name).json"), options: .atomic)
    }

    func drain() -> [AgentEvent] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey]
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { url in
                guard let attributes = try? url.resourceValues(forKeys: keys),
                      attributes.isRegularFile == true else { return nil }
                defer { try? FileManager.default.removeItem(at: url) }
                guard let size = attributes.fileSize,
                      size <= Self.maxEventSize,
                      let data = try? Data(contentsOf: url), data.count <= Self.maxEventSize
                else { return nil }
                return try? JSONDecoder().decode(AgentEvent.self, from: data)
            }
    }
}

@MainActor
final class EventInboxWatcher {
    private let inbox: EventInbox
    private let handler: (AgentEvent) -> Void
    private var source: DispatchSourceFileSystemObject?

    init(inbox: EventInbox, handler: @escaping (AgentEvent) -> Void) {
        self.inbox = inbox
        self.handler = handler
    }

    func start() {
        try? inbox.prepare()
        let descriptor = open(inbox.directory.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.drain() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
        drain()
    }

    private func drain() {
        inbox.drain().forEach(handler)
    }
}
