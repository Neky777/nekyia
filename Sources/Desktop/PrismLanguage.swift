import Foundation

/// Resolved once, before menus or any per-project views are constructed. Changing
/// this never changes AppleLanguages, the shell locale, or a stored session.
enum PrismLanguage: String, CaseIterable {
    case system, russian = "ru", english = "en"

    static let key = "Prism.interfaceLanguage"
    static func selection(in prefs: UserDefaults) -> Self {
        Self(rawValue: prefs.string(forKey: key) ?? "") ?? .system
    }
    func resolve(_ preferences: [String]) -> Self {
        guard self == .system else { return self }
        for tag in preferences {
            let code = tag.lowercased().prefix { $0 != "-" && $0 != "_" }
            if let language = Self(rawValue:String(code)), language != .system { return language }
        }
        return .english
    }

    static let initial: Self = {
        // Test bundles and isolated demos should not inherit the real user's
        // settings. UI checks can opt into English without changing defaults.
        guard isPrism, !isCanvasLab, !isOpticsLab else { return .russian }
        let defaults = UserDefaults.standard
        if CommandLine.arguments.dropFirst().first?.hasPrefix("--check-") == true {
            let value = ProcessInfo.processInfo.environment["NEKYIA_CHECK_LANGUAGE"]
            return Self(rawValue:value ?? "") ?? .russian
        }
        return selection(in:defaults)
    }()
    static let current = initial.resolve(Locale.preferredLanguages)
    static var isEnglish: Bool { current == .english }
}

/// Choose the copy at its source. Keep data, identifiers and protocols outside L.
@inline(__always)
func L(_ ru: @autoclosure () -> String, _ en: @autoclosure () -> String) -> String {
    PrismLanguage.isEnglish ? en() : ru()
}
