//
//  AppLanguage.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 27.11.2026.
//

import Foundation
import ObjectiveC

/// Language of the Settings screen. The widget and menu stay in English,
/// because those strings are not in the catalog.
nonisolated enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case en
    case de
    case uk

    static let storageKey = "app.language"

    var id: String { rawValue }

    /// Name in the picker. Each language is written in itself, so it stays recognizable.
    /// "System" follows the language currently shown in Settings.
    func menuTitle(shownIn active: AppLanguage) -> String {
        switch self {
        case .system: active.string("System")
        case .en: "English"
        case .de: "Deutsch"
        case .uk: "Українська"
        }
    }

    static var current: AppLanguage {
        let stored = UserDefaults.standard.string(forKey: storageKey)
        return stored.flatMap(AppLanguage.init(rawValue:)) ?? .system
    }

    /// Settings copy for the language selected now. SwiftUI keeps catalog lookups from
    /// launch, so the Settings screen reads these strings itself and refreshes with them.
    func string(_ key: String, _ arguments: CVarArg...) -> String {
        let format = translated(key)
        guard !arguments.isEmpty else { return format }
        return String(format: format, locale: Locale(identifier: resolvedCode), arguments: arguments)
    }

    private var resolvedCode: String {
        switch self {
        case .system: Self.systemLanguageCode()
        case .en, .de, .uk: rawValue
        }
    }

    private func translated(_ key: String) -> String {
        let code = resolvedCode
        guard code != "en",
              let path = Bundle.main.path(forResource: code, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return key }
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }

    /// Installs the language saved from Settings, before any localized text is shown.
    @MainActor static func applyStored() {
        let stored = UserDefaults.standard.string(forKey: storageKey)
        (stored.flatMap(AppLanguage.init(rawValue:)) ?? .system).apply()
    }

    @MainActor func apply() {
        switch self {
        case .system:
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
            let code = Self.systemLanguageCode()
            BundleLanguage.install(code: code == "en" ? nil : code)
        case .en:
            UserDefaults.standard.set([rawValue], forKey: "AppleLanguages")
            BundleLanguage.install(code: nil)
        case .de, .uk:
            UserDefaults.standard.set([rawValue], forKey: "AppleLanguages")
            BundleLanguage.install(code: rawValue)
        }
    }

    /// The Mac's own language list, ignoring this app's override.
    private static func systemLanguageCode() -> String {
        let languages = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String] ?? []
        for language in languages {
            let code = language.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? language
            if code == "uk" || code == "de" || code == "en" { return code }
        }
        return "en"
    }
}

/// Points Settings lookups at one language without waiting for the next launch.
private enum BundleLanguage {
    nonisolated(unsafe) private static var overrideBundle: Bundle?
    nonisolated(unsafe) private static var useSourceLanguage = false
    nonisolated(unsafe) private static var installed = false
    private static let lock = NSLock()

    static func install(code: String?) {
        lock.lock()
        defer { lock.unlock() }
        if !installed {
            object_setClass(Bundle.main, LanguageBundle.self)
            installed = true
        }
        if let code,
           let path = Bundle.main.path(forResource: code, ofType: "lproj"),
           let bundle = Bundle(path: path) {
            overrideBundle = bundle
            useSourceLanguage = false
        } else {
            overrideBundle = nil
            useSourceLanguage = true
        }
    }

    static func string(key: String, value: String?, table: String?) -> String {
        lock.lock()
        let bundle = overrideBundle
        let source = useSourceLanguage
        lock.unlock()
        if source { return value ?? key }
        return bundle?.localizedString(forKey: key, value: value, table: table) ?? (value ?? key)
    }
}

private final class LanguageBundle: Bundle, @unchecked Sendable {
    override func localizedString(forKey key: String, value: String?, table tableName: String?) -> String {
        BundleLanguage.string(key: key, value: value, table: tableName)
    }
}
