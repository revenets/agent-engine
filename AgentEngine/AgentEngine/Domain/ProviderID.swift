import Foundation

nonisolated struct ProviderID: RawRepresentable, Codable, Hashable, Sendable {
    let rawValue: String
    
    init(rawValue: String) {
        self.rawValue = rawValue
    }
    
    static let codex = ProviderID(rawValue: "codex")
    static let claude = ProviderID(rawValue: "claude")
}
