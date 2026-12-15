import Foundation
import LeylineFFI
import LeylineKit
import Testing

@testable import Leyline

/// Check problems in the interface language (issue #74): each core text has
/// Polish words, and what a person reads has no Markdown and no rule id.
@MainActor @Suite struct ProblemWordsTests {
    private static let macos = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func bundle(_ language: String) throws -> Bundle {
        let path = try #require(Bundle.module.path(forResource: language, ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    private static func backquotes(_ text: String) -> Int { text.filter { $0 == "`" }.count }

    /// Markdown code spans, emphasis, or a placeholder left unfilled.
    private static func markup(_ text: String) -> Bool {
        text.contains(#/`[^`\n]+`/#) || text.contains("**") || text.contains(#/\{[a-z_]+\}/#)
    }

    /// Every text and phrase of the core has Polish words with the same
    /// arguments, and the catalogue keeps the English it was translated
    /// from, so that a changed English text fails here until the Polish is
    /// checked again.
    @Test func everyCoreTextHasPolishWordsWithTheSameArguments() throws {
        let url = Self.macos.appendingPathComponent("Sources/Leyline/Resources/Problems.xcstrings")
        let catalogue = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let strings = catalogue?["strings"] as? [String: [String: Any]] ?? [:]
        let templates = problemTemplates()
        #expect(templates.count > 250)
        #expect(Set(strings.keys) == Set(templates.map(\.id)), "the catalogue and the core list other ids")
        for template in templates {
            let entry = strings[template.id] ?? [:]
            let pl = ((entry["localizations"] as? [String: Any])?["pl"] as? [String: Any])?["stringUnit"] as? [String: Any]
            let value = pl?["value"] as? String ?? ""
            #expect(!value.isEmpty, "\(template.id) has no Polish")
            #expect(entry["comment"] as? String == template.english, "\(template.id): the English changed; check the Polish")
            #expect(ProblemWords.placeholders(value) == Set(template.args), "\(template.id)")
            #expect(ProblemWords.placeholders(template.english) == Set(template.args), "\(template.id)")
            // Values stay marked in pairs; a lone backquote is a character
            // that a text names, so the count keeps its parity.
            #expect(Self.backquotes(value) % 2 == Self.backquotes(template.english) % 2, "\(template.id)")
        }
    }

    @Test func backquotesBecomeQuotationMarksAndOtherBracesStay() throws {
        let en = try bundle("en"), pl = try bundle("pl")
        #expect(ProblemWords.quote("Add `kind`.", bundle: en) == "Add “kind”.")
        #expect(ProblemWords.quote("Dodaj `kind`.", bundle: pl) == "Dodaj „kind”.")
        // A lone backquote, as in a list of characters, stays.
        #expect(ProblemWords.quote("such as @, `, * or %.", bundle: en) == "such as @, `, * or %.")
        let fix = ProblemText(id: "account_in_login_fix", english: "for example `login: {account: shared}`.", args: [])
        #expect(ProblemWords.text(fix, bundle: en).hasSuffix("“login: {account: shared}”."))
    }

    @Test func argumentsAndPhrasesAreFilledInTheInterfaceLanguage() throws {
        let pl = try bundle("pl")
        let phrase = ProblemPhrase(id: "phrase_login_of_entry", english: "the login of access entry `{id}`",
                                   args: [ProblemPhraseArg(name: "id", value: "ssh")])
        let text = ProblemText(id: "missing_field", english: "{holder} needs `{field}`.", args: [
            ProblemArg(name: "holder", value: .phrase(phrase: phrase)),
            ProblemArg(name: "field", value: .value(value: "account")),
        ])
        let en = try bundle("en")
        #expect(ProblemWords.text(text, bundle: en) == "The login of access entry “ssh” needs “account”.")
        #expect(ProblemWords.text(text, bundle: pl) == "Logowanie dostępu „ssh”: brak pola „account”.")
        let types = ProblemText(id: "wrong_type", english: "`{field}` must be {expected}, not {actual}.", args: [
            ProblemArg(name: "field", value: .value(value: "port")),
            ProblemArg(name: "expected", value: .phrases(phrases: [
                ProblemPhrase(id: "phrase_a_whole_number", english: "a whole number", args: []),
                ProblemPhrase(id: "phrase_a_list", english: "a list", args: []),
            ], join: .or)),
            ProblemArg(name: "actual", value: .phrase(phrase: ProblemPhrase(id: "phrase_a_mapping", english: "a mapping", args: []))),
        ])
        #expect(ProblemWords.text(types, bundle: pl) == "Pole „port” musi mieć typ: liczba całkowita lub lista, a ma: mapa pól.")
        // An id that the catalogue does not have falls back to English.
        let unknown = ProblemText(id: "not_in_the_catalogue", english: "Plain `x`.", args: [])
        #expect(ProblemWords.text(unknown, bundle: pl) == "Plain „x”.")
    }

    /// A copy of the schema's invalid examples, one per rule, in a synthetic
    /// workspace: each finding reads as plain text, without its rule id, in
    /// English and in Polish.
    @Test func findingsReadAsPlainTextWithoutTheirRuleId() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-problems-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let space = dir.appendingPathComponent("spaces/lab")
        try FileManager.default.createDirectory(at: space, withIntermediateDirectories: true)
        try """
        schema: leyline/v0
        kind: workspace
        id: 11111111-1111-4111-8111-111111111111
        name: Problems
        """.write(to: dir.appendingPathComponent("leyline.yml"), atomically: true, encoding: .utf8)
        try """
        schema: leyline/v0
        kind: space
        id: 22222222-2222-4222-8222-222222222222
        name: Lab
        """.write(to: space.appendingPathComponent("space.yml"), atomically: true, encoding: .utf8)
        let examples = Self.macos.appendingPathComponent("../../schema/v0/examples/invalid").standardized
        let folders = ["resource": "resources", "location": "locations", "network": "networks",
                       "route": "routes", "event": "events", "procedure": "procedures"]
        for file in try FileManager.default.contentsOfDirectory(at: examples, includingPropertiesForKeys: nil) {
            let text = try String(contentsOf: file, encoding: .utf8)
            let kind = text.firstMatch(of: #/(?m)^kind: (\w+)/#).map { String($0.1) } ?? "resource"
            let folder = space.appendingPathComponent(folders[kind] ?? "resources")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent))
        }
        // A file that is not part of the layout.
        try "x".write(to: space.appendingPathComponent("stray.txt"), atomically: true, encoding: .utf8)

        let problems = try openWorkspace(path: dir.path, limits: defaultLimits()).report().problems
        let ids = Set(problems.map(\.text.id))
        #expect(ids.count > 20, "\(ids.count) kinds of finding")
        let en = try bundle("en"), pl = try bundle("pl")
        for p in problems {
            for language in [en, pl] {
                for shown in [ProblemWords.text(p.text, bundle: language), ProblemWords.text(p.fix, bundle: language)] {
                    #expect(!shown.isEmpty)
                    #expect(!Self.markup(shown), "\(p.text.id): \(shown)")
                    #expect(!shown.contains(p.code), "\(p.text.id): \(shown)")
                }
            }
            if !ProblemWords.hasEnglish(p.text) {
                #expect(ProblemWords.text(p.text, bundle: pl) != ProblemWords.text(p.text, bundle: en), "\(p.text.id)")
            }
            #expect(ProblemWords.text(p.fix, bundle: pl) != ProblemWords.text(p.fix, bundle: en), "\(p.fix.id)")
        }
    }

    /// A warning of the check report, as it shows. The example is clean
    /// since its procedure got a Rollback section, so the warning comes from
    /// a temporary copy whose rotate-backup-disk.md has none, as in the
    /// core's own tests.
    @Test func aWarningOfTheCheckReportIsInPolish() throws {
        let example = Self.macos.appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.copyItem(at: example, to: dir)
        let file = dir.appendingPathComponent("spaces/office/procedures/rotate-backup-disk.md")
        let text = try String(contentsOf: file, encoding: .utf8)
        let kept = try #require(text.components(separatedBy: "## Rollback").first)
        try kept.write(to: file, atomically: true, encoding: .utf8)
        let problems = try openWorkspace(path: dir.path, limits: defaultLimits()).report().problems
        #expect(!problems.isEmpty)
        let pl = try bundle("pl")
        for p in problems {
            let text = ProblemWords.text(p.text, bundle: pl)
            #expect(!Self.markup(text) && !text.contains(p.code), "\(text)")
            #expect(text != p.message, "\(text)")
        }
    }
}
