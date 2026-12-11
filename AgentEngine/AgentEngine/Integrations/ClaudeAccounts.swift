import Foundation

/// A Claude Code account is a config directory (`CLAUDE_CONFIG_DIR`). `~/.claude` is the default one;
/// others are added by the user, e.g. `~/.claude-work` behind a `claude-work` alias.
nonisolated struct ClaudeAccount: Codable, Equatable, Identifiable, Sendable {
    var configDir: String
    var name: String

    var id: String { configDir }
    var url: URL { URL(fileURLWithPath: configDir, isDirectory: true) }

    /// The id usage reports carry for this directory. Nil for `~/.claude`.
    func accountID(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        UsageReport.accountID(configDir: configDir, home: home)
    }

    /// The shell command that starts Claude Code with this account.
    var launchCommand: String { "CLAUDE_CONFIG_DIR=\(Self.shellQuoted(configDir)) claude" }

    private static func shellQuoted(_ path: String) -> String {
        path.range(of: #"^[A-Za-z0-9_./~-]+$"#, options: .regularExpression) != nil
            ? path : "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// The extra accounts, kept in UserDefaults. The default account is implicit and cannot be removed.
nonisolated enum ClaudeAccounts {
    static let storageKey = "claudeAccounts"

    static func load(_ defaults: UserDefaults = .standard) -> [ClaudeAccount] {
        guard let data = defaults.data(forKey: storageKey),
              let accounts = try? JSONDecoder().decode([ClaudeAccount].self, from: data)
        else { return [] }
        return accounts
    }

    static func save(_ accounts: [ClaudeAccount], _ defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(accounts), forKey: storageKey)
    }

    static func `default`(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> ClaudeAccount {
        ClaudeAccount(configDir: home.appendingPathComponent(".claude").path, name: "")
    }

    /// Adds a directory unless it is already known or is the default one.
    static func adding(_ account: ClaudeAccount, to accounts: [ClaudeAccount],
                       home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [ClaudeAccount] {
        let id = account.accountID(home: home)
        guard id != nil, !accounts.contains(where: { $0.accountID(home: home) == id }) else { return accounts }
        return accounts + [account]
    }

    /// Default account first, then the added ones.
    static func all(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                    defaults: UserDefaults = .standard) -> [ClaudeAccount] {
        [Self.default(home: home)] + load(defaults)
    }

    /// The name shown in the widget: the user's name for the account, else the directory's own name.
    static func displayName(accountID: String, defaults: UserDefaults = .standard,
                            home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        if let named = load(defaults).first(where: { $0.accountID(home: home) == accountID }),
           !named.name.trimmingCharacters(in: .whitespaces).isEmpty { return named.name }
        return accountID.hasPrefix("claude-") ? String(accountID.dropFirst("claude-".count)) : accountID
    }
}
