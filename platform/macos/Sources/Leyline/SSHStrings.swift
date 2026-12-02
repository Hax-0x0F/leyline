import Foundation

/// A string from the SSH catalogue, Resources/SSH.xcstrings (EN and PL), so
/// the SSH tab's strings stay apart from the other catalogues.
func LS(_ key: String) -> String {
    L10n.bundle.localizedString(forKey: key, value: nil, table: "SSH")
}

/// A formatted string from the SSH catalogue.
func LSf(_ key: String, _ args: CVarArg...) -> String {
    String(format: LS(key), locale: L10n.locale, arguments: args)
}
