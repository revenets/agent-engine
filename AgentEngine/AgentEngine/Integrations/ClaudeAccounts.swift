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

    static let defaultNameKey = "claudeDefaultAccountName"
    static let dismissedKey = "claudeDismissedAccounts"

    static func `default`(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                          defaults: UserDefaults = .standard) -> ClaudeAccount {
        ClaudeAccount(configDir: home.appendingPathComponent(".claude").path,
                      name: defaults.string(forKey: defaultNameKey) ?? "")
    }

    /// Config folders next to `~/.claude` (`~/.claude-work`, …) that look like a Claude Code account,
    /// minus the ones the user removed.
    static func discover(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                         defaults: UserDefaults = .standard) -> [ClaudeAccount] {
        let dismissed = Set(defaults.stringArray(forKey: dismissedKey) ?? [])
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
        return names.sorted().compactMap { name in
            guard name.hasPrefix(".claude-") else { return nil }
            let dir = home.appendingPathComponent(name, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDirectory), isDirectory.boolValue,
                  FileManager.default.fileExists(atPath: dir.appendingPathComponent(".claude.json").path)
                    || FileManager.default.fileExists(atPath: dir.appendingPathComponent("settings.json").path),
                  !dismissed.contains(dir.path)
            else { return nil }
            return ClaudeAccount(configDir: dir.path, name: "")
        }
    }

    static func dismiss(_ account: ClaudeAccount, defaults: UserDefaults = .standard) {
        defaults.set((defaults.stringArray(forKey: dismissedKey) ?? []) + [account.configDir], forKey: dismissedKey)
    }

    static func setName(_ name: String, for account: ClaudeAccount, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                        defaults: UserDefaults = .standard) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if account.accountID(home: home) == nil {
            defaults.set(trimmed, forKey: defaultNameKey)
            return
        }
        var stored = load(defaults)
        guard let index = stored.firstIndex(where: { $0.id == account.id }) else { return }
        stored[index].name = trimmed
        save(stored, defaults)
    }

    /// The label for an account in the widget and Settings. Nil for an unnamed default account.
    static func label(accountID: String?, defaults: UserDefaults = .standard) -> String? {
        if let accountID { return displayName(accountID: accountID, defaults: defaults) }
        let name = (defaults.string(forKey: defaultNameKey) ?? "").trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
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
