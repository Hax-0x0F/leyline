import AppKit
import LeylineKit

/// Interface text comes from Resources/Localizable.xcstrings, in English and
/// Polish. The key is the English text. The language follows the system, or
/// `-AppleLanguages '(pl)'`. Workspace data is never translated.
enum L10n {
    static let bundle: Bundle = {
        let module = Bundle.module
        let preferred = Bundle.preferredLocalizations(from: module.localizations, forPreferences: Locale.preferredLanguages)
        for lang in preferred + ["en"] {
            if let path = module.path(forResource: lang, ofType: "lproj"), let b = Bundle(path: path) { return b }
        }
        return module
    }()

    static var language: String {
        Bundle.preferredLocalizations(from: Bundle.module.localizations, forPreferences: Locale.preferredLanguages).first ?? "en"
    }

    static var locale: Locale { Locale(identifier: language) }
}

/// A string from the catalogue.
func L(_ key: String) -> String {
    L10n.bundle.localizedString(forKey: key, value: nil, table: nil)
}

/// A formatted string from the catalogue, with plural forms where Polish needs them.
func Lf(_ key: String, _ args: CVarArg...) -> String {
    String(format: L(key), locale: L10n.locale, arguments: args)
}

/// Workspace text for one line: names, ids, addresses (see `SafeText`).
func D(_ text: String) -> String { SafeText.line(text) }

var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
