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
                         mapping: nil, unlocked: false, quickUnlockKey: nil)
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
                               namedByOwnLogins: false, mapping: nil, unlocked: false, quickUnlockKey: nil)
        var editor = VaultEditor(row: row, title: "Vaultwarden")
        #expect(!editor.isChange)
        #expect(editor.problem == .empty(part: .server))
        editor.server = "https://vault.example.com"
        editor.email = "ops@example.com"
        #expect(editor.problem == nil)
        let mapped = VaultSetting(vault: "kdbx:lab", kind: .kdbx, alias: "lab", namedByWorkspace: true, namedByOwnLogins: false,
                                  mapping: .kdbx(path: "/synthetic/lab.kdbx", keyFile: nil), unlocked: false, quickUnlockKey: nil)
        let change = VaultEditor(row: mapped, title: "lab")
        #expect(change.isChange && change.path == "/synthetic/lab.kdbx" && change.keyFile.isEmpty)
        #expect(change.mapping == .kdbx(path: "/synthetic/lab.kdbx", keyFile: nil))
    }
}

/// The words of the Settings window's Logins pane.
@MainActor
@Suite struct SlotSettingsTextTests {
    private func shown(_ text: String) -> ShownText { ShownText(text: text, cut: false, suspicious: false) }

    /// Each state has its own words and symbol; a missing method is named.
    @Test func eachStatusHasItsOwnWords() {
        let all: [SlotSettingsRules.Status] = [.notSetUp, .setUp, .missing([.key])]
        let words = all.map(SlotSettingsText.status)
        #expect(Set(words).count == 3 && words.allSatisfy { !$0.isEmpty && !$0.contains("%") })
        #expect(SlotSettingsText.status(.notSetUp) == LT("Not set up on this computer"))
        #expect(SlotSettingsText.status(.missing([.key])).contains(LT("SSH key")))
        #expect(Set(all.map(SlotSettingsText.symbol)).count == 3)
    }

    /// What a login shows: its user name, what each method uses, never a
    /// value, and the preferred method.
    @Test func detailsSayWhatALoginUses() {
        let login = SlotLoginInfo(user: "alice", shownUser: shown("alice"), methods: [
            SlotMethodInfo(kind: .password, vault: "kdbx:lab", itemId: "aaaaaaaa-0007-4000-8000-000000000001",
                           field: "Password", fingerprint: nil, detail: nil),
            SlotMethodInfo(kind: .key, vault: nil, itemId: nil, field: nil,
                           fingerprint: "SHA256:c2xvdC1rZXktc3ludGhldGljLTAwMDAwMDAwMDAwMDA", detail: nil),
        ], preferred: .key)
        let lines = SlotSettingsText.details(login)
        #expect(lines.count == 4)
        #expect(lines[0].contains("alice") && lines[1].contains("aaaaaaaa-0007") && lines[2].contains("SHA256:c2xv"))
        #expect(lines[3].contains(LT("SSH key")))
    }

    /// Where the workspace uses a slot, with plural forms.
    @Test func usageNamesTheResources() {
        func row(_ names: [String]) -> LoginSlotRow {
            LoginSlotRow(name: "admin", namedByWorkspace: !names.isEmpty,
                         resources: names.map { SlotResource(file: "r/\($0).yml", name: shown($0)) },
                         sharedMethods: [], emergency: false, status: .notSetUp, login: nil, separateLogins: [])
        }
        #expect(SlotSettingsText.usage(row([])) == LT("This workspace does not use it now."))
        #expect(SlotSettingsText.usage(row(["a", "b"])).contains("a, b"))
        // Names whose letters no translation uses, so the check does not
        // depend on the language: three are listed, the other two counted.
        let five = SlotSettingsText.usage(row(["qxa", "qxb", "qxc", "qxd", "qxe"]))
        #expect(five.contains("qxa, qxb, qxc") && five.contains("2") && !five.contains("%"))
        #expect(!five.contains("qxd") && !five.contains("qxe"))
    }

    /// Every rule of the core has its own words, and a failure never shows
    /// the keychain's own text.
    @Test func everyCheckHasItsOwnText() {
        let checks: [SlotCheck] = [.badName, .badUser, .noMethod, .twoOfOneMethod, .preferredMissing, .badFingerprint,
                                   .badVault, .badItem, .badCertificateOrTicket, .notSetUp]
        let texts = checks.map(SlotSettingsText.check)
        #expect(Set(texts).count == texts.count && texts.allSatisfy { !$0.isEmpty })
        #expect(!SlotSettingsText.failure(.LocalState(message: "synthetic")).contains("synthetic"))
        #expect(!SlotSettingsText.failure(.UnknownResource).isEmpty)
    }

    /// A saved change says what it dropped.
    @Test func aSavedChangeSaysWhatItDropped() {
        #expect(SlotSettingsText.saved(SlotSaved(changed: false, droppedBindings: 0, droppedLogins: 0)) == nil)
        #expect(SlotSettingsText.saved(SlotSaved(changed: true, droppedBindings: 0, droppedLogins: 0)) == LT("Saved on this computer."))
        let text = SlotSettingsText.saved(SlotSaved(changed: true, droppedBindings: 2, droppedLogins: 1)) ?? ""
        #expect(text.contains("2") && text.contains("1") && !text.contains("%"))
        #expect(SlotSettingsText.saved(SlotSaved(changed: true, droppedBindings: 0, droppedLogins: 0), removed: true)
            == LT("Removed from this computer."))
    }

    /// The sheet starts from what is set up, keeps what it cannot edit, and
    /// asks the core.
    @Test func theEditorStartsFromTheLogin() {
        let fp = "SHA256:c2xvdC1rZXktc3ludGhldGljLTAwMDAwMDAwMDAwMDA"
        var editor = SlotEditor(slot: "admin", resource: nil, login: nil)
        #expect(!editor.isChange && editor.problem == .badUser)
        editor.user = "alice"
        #expect(editor.problem == .noMethod)
        editor.keyFingerprint = fp
        editor.preferred = .password
        #expect(editor.problem == nil && editor.login.preferred == nil, "a preference for a method not chosen is dropped")
        let set = SlotLoginInfo(user: "alice", shownUser: shown("alice"), methods: [
            SlotMethodInfo(kind: .key, vault: nil, itemId: nil, field: nil, fingerprint: fp, detail: nil),
            SlotMethodInfo(kind: .kerberos, vault: nil, itemId: nil, field: nil, fingerprint: nil, detail: shown("alice@EXAMPLE.COM")),
        ], preferred: .key)
        let change = SlotEditor(slot: "admin", resource: nil, login: set)
        #expect(change.isChange && change.user == "alice" && change.keyFingerprint == fp && change.preferred == .key)
        #expect(change.kept.count == 1 && change.chosen == [.key])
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
        #expect(polish.contains("Logowania"))
        #expect(polish.contains("Miejsca logowania"))
        #expect(polish.contains("Wpis sejfu"))
    }
}

/// The slot sheet's fields while it closes.
@MainActor
@Suite struct SlotEditorClosingTests {
    /// Save, Cancel, Escape and the bridge set the editor to `nil` while
    /// SwiftUI can still read the sheet's bindings: a read then gives the
    /// last value drawn, and a write changes nothing, with no crash.
    @Test func aFieldReadAfterTheEditorIsGoneKeepsTheLastValue() {
        let model = SettingsModel()
        var editor = SlotEditor(slot: "admin", resource: nil, login: nil)
        editor.user = "alice"
        editor.preferred = .key
        model.slotEditing = editor
        let user = SlotEditorView.field(model, \.user, last: editor)
        let preferred = SlotEditorView.field(model, \.preferred, last: editor)
        user.wrappedValue = "bob"
        #expect(model.slotEditing?.user == "bob")

        model.slotEditing = nil
        #expect(user.wrappedValue == "alice")
        #expect(preferred.wrappedValue == .key)
        user.wrappedValue = "carol"
        preferred.wrappedValue = nil
        #expect(model.slotEditing == nil)
    }

    /// An optional field that the editor set to `nil` reads `nil`, not the
    /// last value drawn.
    @Test func anOptionalFieldOfALiveEditorIsReadFromIt() {
        let model = SettingsModel()
        var editor = SlotEditor(slot: "admin", resource: nil, login: nil)
        editor.preferred = .key
        model.slotEditing = editor
        let preferred = SlotEditorView.field(model, \.preferred, last: editor)
        model.slotEditing?.preferred = nil
        #expect(preferred.wrappedValue == nil)
    }
}

/// Issues #10 and #4 (F6): Homebrew's bw is offered only when it passes the
/// core's check that other users cannot change it, which never runs `bw`.
@MainActor
@Suite struct BwSuggestionTests {
    @Test func offeredWhenTheCheckPasses() async {
        let model = SettingsModel()
        model.bwPath = ""
        model.checkBwProgram = { $0 == VaultSettingsRules.suggestedBwProgram }
        await model.checkSuggestion()
        #expect(model.suggestsHomebrewBw)
    }

    /// A missing file, or a Homebrew that belongs to another user: the
    /// check refuses, so nothing is offered that would be refused at once.
    @Test func notOfferedWhenTheCheckRefuses() async {
        let model = SettingsModel()
        model.bwPath = ""
        model.checkBwProgram = { _ in false }
        await model.checkSuggestion()
        #expect(!model.suggestsHomebrewBw)
    }

    @Test func notOfferedWhenAlreadySet() async {
        let model = SettingsModel()
        model.bwPath = VaultSettingsRules.suggestedBwProgram
        model.checkBwProgram = { _ in true }
        await model.checkSuggestion()
        #expect(!model.suggestsHomebrewBw)
    }

    /// The suggestion is decided by the check, never by the file's
    /// execute bit alone.
    @Test func notOfferedBeforeTheCheck() {
        let model = SettingsModel()
        model.bwPath = ""
        #expect(!model.suggestsHomebrewBw)
    }
}

/// Issue #10: Settings shows the old `bw` folders that the core lists,
/// removes only what a person chose, through the core, and lists again.
/// The FFI is replaced.
@MainActor
@Suite struct BwFoldersSettingsTests {
    private let old = BwFolderRow(name: String(repeating: "c", count: 64), shared: false, bytes: 2048,
                                  modified: 1_800_000_000, problem: nil)
    private let shared = BwFolderRow(name: "shared", shared: true, bytes: 10, modified: nil, problem: nil)
    private let linked = BwFolderRow(name: String(repeating: "d", count: 64), shared: false, bytes: 0,
                                     modified: nil, problem: .link)

    @Test func theLineShowsOnlyWhatTheCoreListed() async {
        let model = SettingsModel()
        let listed = BwFolders.listed(folders: [old, shared])
        model.listBwFolders = { listed }
        model.removeBwFoldersInCore = { _ in Issue.record("nothing is removed by itself"); return BwRemoval(removed: [], failed: []) }
        await model.reloadBwFolders()
        #expect(BwFolderRules.showsLine(model.bwFolders))
        let line = BwFolderText.summary(model.bwFolderRows)
        #expect(line.contains("2") && !line.contains("%"))
        model.listBwFolders = { .unsure }
        await model.reloadBwFolders()
        #expect(!BwFolderRules.showsLine(model.bwFolders))
        #expect(model.bwFolderRows.isEmpty)
    }

    @Test func removingAsksTheCoreForTheChosenFoldersAndListsAgain() async {
        let model = SettingsModel()
        var listed = [old, shared, linked]
        var asked: [[String]] = []
        model.listBwFolders = { .listed(folders: listed) }
        model.removeBwFoldersInCore = { names in
            asked.append(names)
            listed.removeAll { names.contains($0.name) }
            return BwRemoval(removed: names, failed: [])
        }
        await model.reloadBwFolders()
        await model.removeBwFolders([old])
        #expect(asked == [[old.name]])
        #expect(model.bwFolderRows.map(\.name) == [shared.name, linked.name])
        #expect(model.bwFolderNotice == nil)

        await model.removeBwFolders(BwFolderRules.removable(model.bwFolderRows))
        #expect(asked.last == [shared.name], "a folder the core refuses is not asked for")
        #expect(model.bwFolderRows.map(\.name) == [linked.name])
    }

    @Test func aRefusalIsShown() async {
        let model = SettingsModel()
        model.listBwFolders = { .listed(folders: [self.old]) }
        model.removeBwFoldersInCore = { names in
            BwRemoval(removed: [], failed: names.map { BwFolderFailed(name: $0, failure: .inUse) })
        }
        await model.removeBwFolders([old])
        let notice = model.bwFolderNotice ?? ""
        #expect(notice.contains("1") && notice.contains(BwFolderText.failure(.inUse)) && !notice.contains("%"))
    }

    @Test func everyFolderTextIsItsOwn() {
        let problems: [BwFolderProblem] = [.link, .notPlain, .otherOwner, .tooDeep, .unreadable]
        let texts = problems.map(BwFolderText.problem)
        #expect(Set(texts).count == texts.count)
        let failures: [BwRemoveFailure] = [.unsure, .inUse, .unlocked, .missing, .notABwFolder, .failed]
        #expect(Set(failures.map(BwFolderText.failure)).count == failures.count)
        #expect(BwFolderText.name(old).contains("cccccccc"))
        #expect(BwFolderText.name(shared) == LT("Earlier shared folder"))
        #expect(BwFolderText.detail(linked) == BwFolderText.problem(.link))
        #expect(!BwFolderText.detail(old).contains("%"))
        for title in [BwFolderText.title(.one(old)), BwFolderText.title(.all([old, shared]))] {
            #expect(!title.contains("%") && title.hasSuffix("?"))
        }
    }
}

/// Issue #10: VoiceOver reads each row's buttons with the row they act on,
/// and each row is a group named after it.
@Suite struct SettingsLabelsTests {
    @Test func everyRowLabelNamesItsRow() {
        let name = "KeePassXC (lab)"
        let labels = [
            SettingsLabels.remove(name), SettingsLabels.setUp(name), SettingsLabels.change(name),
            SettingsLabels.edit(name, setUp: true), SettingsLabels.edit(name, setUp: false),
            SettingsLabels.slot(name), SettingsLabels.separateLoginMenu(name), SettingsLabels.separateLogin(name),
            SettingsLabels.removeSeparateLogin(name), SettingsLabels.changeSeparateLogin(name),
        ]
        for label in labels {
            #expect(label.contains(name) && !label.contains("%"), "\(label)")
        }
        #expect(SettingsLabels.edit(name, setUp: true) == SettingsLabels.change(name))
        #expect(SettingsLabels.edit(name, setUp: false) == SettingsLabels.setUp(name))
        #expect(Set(labels).count == labels.count - 2)
        #expect(SettingsLabels.remove(name) != SettingsLabels.remove("Vaultwarden"))
    }
}

/// GUI #4 F6: the bw path field commits on leaving it, and a path with no
/// file says so.
@MainActor
@Suite struct BwPathCommitTests {
    @Test func aPathWithNoFileSaysNoProgramWasFound() async {
        let model = SettingsModel()
        model.bwPath = "/nonexistent/example/bw"
        model.fileExists = { _ in false }
        await model.checkProgram()
        guard case let .problem(text) = model.program else { Issue.record("expected a problem"); return }
        #expect(text == VaultSettingsText.noProgram())
        #expect(!text.contains("Io"))
    }

    @Test func leavingTheFieldUnchangedCommitsNothing() async {
        let model = SettingsModel()
        model.bwPath = "/opt/example/bw"
        model.committedBw = "/opt/example/bw"
        model.fileExists = { _ in Issue.record("nothing should be checked"); return true }
        await model.commitProgramIfChanged()
        #expect(model.program == .unset)
    }
}

@MainActor @Suite struct BwStatusTextTests {
    /// `settings.bw.status` gets its text as the accessibility value, for a
    /// warning too (GUI round 5).
    @Test func theProgramStatusIsWordsForEveryShownState() {
        #expect(SettingsModel.Program.problem("The program can be changed by other users of this Mac.").statusText
            == "The program can be changed by other users of this Mac.")
        #expect(SettingsModel.Program.version("2025.1.0").statusText?.contains("2025.1.0") == true)
        #expect(SettingsModel.Program.unset.statusText == nil)
        #expect(SettingsModel.Program.checking.statusText == nil)
    }
}
