import Foundation
import LeylineFFI
import LeylineKit

/// The words of a check problem in the interface language, as plain text.
///
/// The core gives each text as a stable id, its English template and the
/// arguments (`core/crates/leyline-core/src/message.rs`, the one home of the
/// English words). The other languages are in `Resources/Problems.xcstrings`,
/// keyed by id. A template names an argument in braces, such as `{field}`,
/// and puts backquotes around a value as written in the workspace; here the
/// backquotes become quotation marks, so no Markdown reaches the interface.
enum ProblemWords {
    static let table = "Problems"

    /// The id of a text that the core keeps in English: words from the
    /// system or a library, or the inside of a refused `.leyline` file.
    static let untranslated = "untranslated"

    /// The template for `id` in the interface language, or `english` when
    /// the catalogue has none.
    static func template(id: String, english: String, bundle: Bundle = L10n.bundle) -> String {
        let missing = "\u{1}"
        let found = bundle.localizedString(forKey: id, value: missing, table: table)
        return found == missing || found == id || found.isEmpty ? english : found
    }

    /// A problem text, filled in and capitalised.
    static func text(_ text: ProblemText, bundle: Bundle = L10n.bundle) -> String {
        let filled = fill(quote(template(id: text.id, english: text.english, bundle: bundle), bundle: bundle)) { name in
            text.args.first { $0.name == name }.map { arg(arg: $0.value, bundle: bundle) }
        }
        return capitalised(filled)
    }

    /// Whether some words of the text stay in English whatever the
    /// interface language.
    static func hasEnglish(_ text: ProblemText) -> Bool {
        text.id == untranslated || text.args.contains {
            if case .detail = $0.value { return true }
            return false
        }
    }

    static func phrase(_ phrase: ProblemPhrase, bundle: Bundle) -> String {
        fill(quote(template(id: phrase.id, english: phrase.english, bundle: bundle), bundle: bundle)) { name in
            phrase.args.first { $0.name == name }.map { D($0.value) }
        }
    }

    private static func arg(arg: ProblemArgValue, bundle: Bundle) -> String {
        switch arg {
        case let .value(value): D(value)
        case let .number(value): String(value)
        case let .detail(text): D(text)
        case let .values(values, join): joined(values.map { quoted(D($0), bundle: bundle) }, join, bundle: bundle)
        case let .phrase(p): phrase(p, bundle: bundle)
        case let .phrases(phrases, join): joined(phrases.map { phrase($0, bundle: bundle) }, join, bundle: bundle)
        }
    }

    private static func joined(_ items: [String], _ join: ProblemListJoin, bundle: Bundle) -> String {
        switch join {
        case .list:
            return items.joined(separator: ", ")
        case .path:
            return items.joined(separator: " → ")
        case .or:
            guard let last = items.last, items.count > 1 else { return items.first ?? "" }
            let rest = items.dropLast().joined(separator: ", ")
            // The core's own phrase for "a, b or c", so that the word "or"
            // has one home too.
            let template = template(id: "phrase_list_or", english: "{rest} or {last}", bundle: bundle)
            return fill(template) { ["rest": rest, "last": last][$0] }
        }
    }

    private static func quoted(_ value: String, bundle: Bundle) -> String {
        let format = bundle.localizedString(forKey: "“%@”", value: "“%@”", table: nil)
        return String(format: format, value)
    }

    /// Turns each pair of backquotes into quotation marks. A lone backquote,
    /// as in a list of characters, stays as it is.
    static func quote(_ template: String, bundle: Bundle = L10n.bundle) -> String {
        let format = bundle.localizedString(forKey: "“%@”", value: "“%@”", table: nil)
        let parts = format.components(separatedBy: "%@")
        let (open, close) = parts.count == 2 ? (parts[0], parts[1]) : ("“", "”")
        var out = ""
        var rest = Substring(template)
        while let start = rest.firstIndex(of: "`") {
            let after = rest[rest.index(after: start)...]
            guard let end = after.firstIndex(of: "`") else { break }
            out += rest[..<start] + open + after[..<end] + close
            rest = after[after.index(after: end)...]
        }
        return out + rest
    }

    /// Puts arguments into `{name}` placeholders. Other braces stay.
    static func fill(_ template: String, _ value: (String) -> String?) -> String {
        var out = ""
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "{") {
            out += rest[..<open]
            let after = rest[rest.index(after: open)...]
            if let close = after.firstIndex(of: "}"),
               case let name = String(after[..<close]),
               !name.isEmpty, name.allSatisfy({ $0.isASCII && ($0.isLowercase || $0 == "_") }),
               let filled = value(name) {
                out += filled
                rest = after[after.index(after: close)...]
            } else {
                out += "{"
                rest = after
            }
        }
        return out + rest
    }

    /// The names of the placeholders in a template.
    static func placeholders(_ template: String) -> Set<String> {
        var names: Set<String> = []
        _ = fill(template) { names.insert($0); return "" }
        return names
    }

    private static func capitalised(_ text: String) -> String {
        guard let first = text.first, first.isLetter else { return text }
        return first.uppercased() + text.dropFirst()
    }
}

extension Problem {
    /// What is wrong, in the interface language, as plain text.
    var displayText: String { ProblemWords.text(text) }

    /// What is wrong, with the file's key of the field replaced by the
    /// words the form shows for it.
    func displayText(field: String) -> String {
        var named = text
        named.args = named.args.map { arg in
            arg.name == "field" ? ProblemArg(name: arg.name, value: .value(value: field)) : arg
        }
        return ProblemWords.text(named)
    }

    /// How to fix it, in the interface language, as plain text.
    var displayFix: String { ProblemWords.text(fix) }

    /// Whether some of its words stay in English.
    var hasEnglish: Bool { ProblemWords.hasEnglish(text) || ProblemWords.hasEnglish(fix) }
}
