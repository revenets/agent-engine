import Foundation

/// Codex hooks report how many tokens are in context, not the share of the window.
/// The window size comes from Codex's model catalog. Only the slug and the two window
/// numbers are kept; the catalog's prompt text is skipped and never stored.
nonisolated enum CodexContextWindow {
    struct Size: Equatable, Sendable {
        /// Advertised context window, in tokens.
        var tokens: Int
        /// Share of that window Codex will fill before compacting, 1...100.
        var effectivePercent: Int
    }

    private static let maxCacheBytes = 8 * 1024 * 1024
    private static let slugCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")
    private static let lock = NSLock()
    /// A successful read, remembered with the file's modification date. A failed read is not kept.
    private static var cached: (modified: Date?, windows: [String: Size])?

    /// Context window for a model slug. A nil slug uses the model selected in Codex's config.
    /// A slug that is not in the catalog does not fall back to the configured model.
    static func size(forModel model: String?) -> Size? {
        let slug = model == nil ? configuredModel() : sanitize(model)
        guard let slug else { return nil }
        return load()[slug]
    }

    /// Share of the usable window those tokens occupy. The usable window is the advertised
    /// size scaled by `effectivePercent`, which is where Codex compacts.
    static func percent(tokens: Int, window: Size) -> Double? {
        let usable = Double(window.tokens) * Double(window.effectivePercent) / 100
        guard usable > 0, tokens >= 0 else { return nil }
        return min(100, Double(tokens) / usable * 100)
    }

    /// The top-level `model = "..."` in `~/.codex/config.toml`, before any table.
    static func configuredModel(directory: URL = Self.directory) -> String? {
        guard let text = try? String(contentsOf: directory.appendingPathComponent("config.toml"), encoding: .utf8) else {
            return nil
        }
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") { return nil }
            guard !trimmed.hasPrefix("#"),
                  let eq = trimmed.firstIndex(of: "=")
            else { continue }
            let key = trimmed[..<eq].trimmingCharacters(in: .whitespaces)
            guard key == "model" else { continue }
            let raw = trimmed[trimmed.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            guard raw.count >= 2, raw.hasPrefix("\""), raw.hasSuffix("\"") else { return nil }
            return sanitize(String(raw.dropFirst().dropLast()))
        }
        return nil
    }

    /// Decode only model slugs and window numbers. Other fields are skipped.
    static func windows(in data: Data) -> [String: Size] {
        guard let catalog = try? JSONDecoder().decode(Catalog.self, from: data) else { return [:] }
        var windows: [String: Size] = [:]
        for model in catalog.models {
            guard let slug = sanitize(model.slug), let tokens = model.contextWindow, tokens > 0 else { continue }
            let effective = min(100, max(1, model.effectivePercent ?? 100))
            windows[slug] = Size(tokens: tokens, effectivePercent: effective)
        }
        return windows
    }

    private struct Catalog: Decodable {
        let models: [Model]

        struct Model: Decodable {
            let slug: String?
            let contextWindow: Int?
            let effectivePercent: Int?

            enum CodingKeys: String, CodingKey {
                case slug
                case contextWindow = "context_window"
                case effectivePercent = "effective_context_window_percent"
            }

            init(from decoder: Decoder) {
                let fields = try? decoder.container(keyedBy: CodingKeys.self)
                slug = try? fields?.decode(String.self, forKey: .slug)
                contextWindow = try? fields?.decode(Int.self, forKey: .contextWindow)
                effectivePercent = try? fields?.decode(Int.self, forKey: .effectivePercent)
            }
        }
    }

    private static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    private static func load() -> [String: Size] {
        lock.lock()
        defer { lock.unlock() }
        let url = directory.appendingPathComponent("models_cache.json")
        let attributes = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let modified = attributes?.contentModificationDate
        if let cached, cached.modified == modified {
            return cached.windows
        }
        guard let size = attributes?.fileSize, size <= maxCacheBytes,
              let data = try? Data(contentsOf: url), data.count <= maxCacheBytes
        else {
            return cached?.windows ?? [:]
        }
        let parsed = windows(in: data)
        guard !parsed.isEmpty else { return cached?.windows ?? [:] }
        cached = (modified, parsed)
        return parsed
    }

    /// A model slug, never free text. Anything else is ignored.
    private static func sanitize(_ value: String?) -> String? {
        guard let value else { return nil }
        let slug = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...64).contains(slug.count),
              slug.unicodeScalars.allSatisfy({ slugCharacters.contains($0) })
        else { return nil }
        return slug
    }
}
