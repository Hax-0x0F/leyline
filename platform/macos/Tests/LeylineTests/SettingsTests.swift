import Foundation
import LeylineFFI
import LeylineKit
import Testing
@testable import Leyline

/// The words of the Settings window's Vaults pane.
@MainActor
@Suite struct SettingsTextTests {
    /// Each state has its own words, and only an unset vault is a warning.
    @Test func eachStatusHasItsOwnWords() {
        let all: [VaultSettingsRules.Status] = [.notSetUp, .locked, .unlocked]
        let words = all.map(VaultSettingsText.status)
        #expect(Set(words).count == 3)
        #expect(words.allSatisfy { !$0.isEmpty })
        #expect(VaultSettingsText.status(.notSetUp) == LT("Not set up on this computer"))
        #expect(Set(all.map(VaultSettingsText.symbol)).count == 3)
    }

    /// Who uses a vault: nothing when the workspace does.
    @Test func usageSaysWhoUsesAVault() {
        func row(_ workspace: Bool, _ own: Bool) -> VaultSetting {
            VaultSetting(vault: "kdbx:own", kind: .kdbx, alias: "own", namedByWorkspace: workspace, namedByOwnLogins: own,
                         mapping: nil, unlocked: false)
        }
        #expect(VaultSettingsText.usage(row(true, true)) == nil)
        #expect(VaultSettingsText.usage(row(false, true)) == LT("Used by your own logins on this computer."))
        #expect(VaultSettingsText.usage(row(false, false)) == LT("This workspace does not use it now."))
    }

    @Test func detailsSayWhereAVaultIs() {
        let kdbx = VaultSettingsText.details(.kdbx(path: "/synthetic/lab.kdbx", keyFile: "/synthetic/lab.keyx"))
        #expect(kdbx.count == 2 && kdbx[0].contains("/synthetic/lab.kdbx") && kdbx[1].contains("/synthetic/lab.keyx"))
        let vw = VaultSettingsText.details(.vaultwarden(server: "https://vault.example.com", email: "ops@example.com", caFile: nil))
        #expect(vw.count == 2 && vw[0].contains("vault.example.com") && vw[1].contains("ops@example.com"))
    }

    /// Every rule of the core has its own words.
    @Test func everyCheckHasItsOwnText() {
        let parts: [MappingPart] = [.alias, .database, .keyFile, .server, .email, .caFile]
        var checks: [MappingCheck] = [.notHttps, .badServer, .badEmail, .badAlias, .wrongKind]
        for part in parts { checks += [.empty(part: part), .notAbsolute(part: part), .controlCharacter(part: part), .tooLong(part: part)] }
        let texts = checks.map(VaultSettingsText.check)
        #expect(Set(texts).count == texts.count)
        #expect(texts.allSatisfy { !$0.isEmpty && !$0.contains("%@") })
        for failure in [MappingFailure.UnknownVault, .Invalid(check: .notHttps), .LocalState(message: "x")] {
            #expect(!VaultSettingsText.failure(failure).isEmpty)
        }
        #expect(!VaultSettingsText.failure(.LocalState(message: "synthetic")).contains("synthetic"),
                "the keychain's own words are not shown")
    }

    /// A saved change says how many bindings went, with plural forms.
    @Test func aSavedChangeSaysWhatItDid() {
        #expect(VaultSettingsText.saved(MappingSaved(changed: false, droppedBindings: 0)) == nil)
        #expect(VaultSettingsText.saved(MappingSaved(changed: true, droppedBindings: 0)) == LT("Saved on this computer. The vault is locked."))
        let two = VaultSettingsText.saved(MappingSaved(changed: true, droppedBindings: 2)) ?? ""
        #expect(two.contains("2") && !two.contains("%"))
        let one = VaultSettingsText.removed(MappingSaved(changed: true, droppedBindings: 1)) ?? ""
        #expect(one.contains("1") && !one.contains("%"))
    }

    @Test func theEditorAsksTheCore() {
        let row = VaultSetting(vault: "vaultwarden", kind: .vaultwarden, alias: nil, namedByWorkspace: true,
                               namedByOwnLogins: false, mapping: nil, unlocked: false)
        var editor = VaultEditor(row: row, title: "Vaultwarden")
        #expect(!editor.isChange)
        #expect(editor.problem == .empty(part: .server))
        editor.server = "https://vault.example.com"
        editor.email = "ops@example.com"
        #expect(editor.problem == nil)
        let mapped = VaultSetting(vault: "kdbx:lab", kind: .kdbx, alias: "lab", namedByWorkspace: true, namedByOwnLogins: false,
                                  mapping: .kdbx(path: "/synthetic/lab.kdbx", keyFile: nil), unlocked: false)
        let change = VaultEditor(row: mapped, title: "lab")
        #expect(change.isChange && change.path == "/synthetic/lab.kdbx" && change.keyFile.isEmpty)
        #expect(change.mapping == .kdbx(path: "/synthetic/lab.kdbx", keyFile: nil))
    }
}

/// Polish text of the Settings window, read from its catalogue.
@Suite struct SettingsCatalogueTests {
    private func catalogue() throws -> [String: [String: Any]] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Leyline/Resources/Settings.xcstrings")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        return json?["strings"] as? [String: [String: Any]] ?? [:]
    }

    @Test func everyStringHasPolishWithTheGlossarysTerms() throws {
        let strings = try catalogue()
        #expect(strings.count > 50)
        var polish: [String] = []
        for (key, entry) in strings {
            let pl = (entry["localizations"] as? [String: Any])?["pl"] as? [String: Any]
            let values: [String]
            if let unit = pl?["stringUnit"] as? [String: Any] {
                values = [unit["value"] as? String ?? ""]
            } else {
                let plural = ((pl?["variations"] as? [String: Any])?["plural"] as? [String: [String: Any]]) ?? [:]
                #expect(Set(plural.keys) == ["one", "few", "many", "other"], "\(key)")
                values = plural.values.map { (($0["stringUnit"] as? [String: Any])?["value"] as? String) ?? "" }
            }
            for value in values {
                #expect(!value.isEmpty, "\(key)")
                let args = { (s: String) in s.matches(of: /%(\d\$)?(@|d|lld)/).count }
                #expect(args(key) == args(value), "\(key)")
            }
            polish += values
        }
        // The glossary's terms (docs/glossary.md).
        #expect(polish.contains("Automatyczna blokada"))
        #expect(polish.contains("Sejfy"))
        #expect(polish.contains("Blokuj sejfy po"))
        #expect(polish.contains("min bez użycia"))
        #expect(polish.contains("Obszar roboczy"))
        #expect(polish.contains { $0.contains("powiązań") })
    }
}
