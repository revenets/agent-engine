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

    /// Slug and window numbers from a catalog document. Prompt strings are skipped, not copied.
    static func windows(in data: Data) -> [String: Size] {
        var models: [String: Size] = [:]
        var depth = 0
        var inString = false
        var escape = false
        var expectingKey = false
        var pendingKey = ""
        var capturingKey = false
        var keyTooLong = false
        var keyBuffer = ""
        var capturingSlug = false
        var slugTooLong = false
        var slugBuffer = ""
        var numberKey: String?
        var number = 0
        var sawDigit = false
        var currentSlug: String?
        var currentWindow: Int?
        var currentEffective: Int?

        func finishNumber() {
            defer {
                numberKey = nil
                number = 0
                sawDigit = false
            }
            guard sawDigit, depth == 2 else { return }
            switch numberKey {
            case "context_window": currentWindow = number
            case "effective_context_window_percent": currentEffective = number
            default: break
            }
        }

        func flushModel() {
            if let currentSlug, let currentWindow, currentWindow > 0 {
                let effective = min(100, max(1, currentEffective ?? 100))
                models[currentSlug] = Size(tokens: currentWindow, effectivePercent: effective)
            }
            currentSlug = nil
            currentWindow = nil
            currentEffective = nil
        }

        for byte in data {
            if inString {
                if escape {
                    escape = false
                    capturingSlug = false
                    slugTooLong = true
                    continue
                }
                if byte == UInt8(ascii: "\\") {
                    escape = true
                    continue
                }
                if byte == UInt8(ascii: "\"") {
                    inString = false
                    if capturingKey {
                        pendingKey = keyTooLong ? "" : keyBuffer
                        capturingKey = false
                    } else if capturingSlug, !slugTooLong, sanitize(slugBuffer) != nil {
                        currentSlug = slugBuffer
                    }
                    capturingSlug = false
                    continue
                }
                if capturingKey, !keyTooLong {
                    if keyBuffer.count == 40 {
                        keyTooLong = true
                        keyBuffer = ""
                    } else if let scalar = UnicodeScalar(UInt32(byte)) {
                        keyBuffer.append(Character(scalar))
                    }
                } else if capturingSlug, !slugTooLong {
                    if slugBuffer.count == 64 {
                        slugTooLong = true
                        slugBuffer = ""
                    } else if byte < 128, let scalar = UnicodeScalar(UInt32(byte)) {
                        slugBuffer.append(Character(scalar))
                    } else {
                        slugTooLong = true
                    }
                }
                continue
            }

            if numberKey != nil {
                if byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") {
                    sawDigit = true
                    number = number * 10 + Int(byte - UInt8(ascii: "0"))
                    continue
                }
                finishNumber()
            }

            switch byte {
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                if byte == UInt8(ascii: "{") {
                    depth += 1
                    expectingKey = true
                }
                pendingKey = ""
            case UInt8(ascii: "}"):
                if depth == 2 { flushModel() }
                depth = max(0, depth - 1)
                expectingKey = false
                pendingKey = ""
            case UInt8(ascii: ","):
                expectingKey = true
                pendingKey = ""
            case UInt8(ascii: ":"):
                expectingKey = false
            case UInt8(ascii: "\""):
                inString = true
                escape = false
                if depth == 2, expectingKey {
                    capturingKey = true
                    keyTooLong = false
                    keyBuffer = ""
                } else if depth == 2, pendingKey == "slug" {
                    capturingSlug = true
                    slugTooLong = false
                    slugBuffer = ""
                }
            case UInt8(ascii: "0")...UInt8(ascii: "9"):
                if depth == 2, pendingKey == "context_window" || pendingKey == "effective_context_window_percent" {
                    numberKey = pendingKey
                    number = Int(byte - UInt8(ascii: "0"))
                    sawDigit = true
                }
            default:
                break
            }
        }
        finishNumber()
        return models
    }

    private static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    private static func load() -> [String: Size] {
        lock.lock()
        defer { lock.unlock() }
        let url = directory.appendingPathComponent("models_cache.json")
        let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if let cached, cached.modified == modified {
            return cached.windows
        }
        guard let data = try? Data(contentsOf: url), data.count <= maxCacheBytes else {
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
