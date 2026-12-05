import Foundation
import LeylineFFI
import Testing
@testable import LeylineKit

/// The Settings window's Vaults pane: what a person types or chooses, and
/// what each vault's state shows (ADR 0004). The core decides what a mapping
/// may be; these check that the shell asks it and keeps what was chosen.
@Suite struct VaultSettingsTests {
    @Test func minutesAreAWholeNumberFromOneTo240() {
        #expect(VaultSettingsRules.minutes("15") == 15)
        #expect(VaultSettingsRules.minutes("1") == 1)
        #expect(VaultSettingsRules.minutes("240") == 240)
        #expect(VaultSettingsRules.minutes(" 30 ") == 30, "spaces around it are ignored")
        for wrong in ["", "0", "241", "-5", "1.5", "15m", "abc", "1000", "٣", "１５", "+5", "0x10"] {
            #expect(VaultSettingsRules.minutes(wrong) == nil, "\(wrong)")
        }
    }

    private func row(mapping: VaultMappingValue?, unlocked: Bool = false, workspace: Bool = true) -> VaultSetting {
        VaultSetting(vault: "kdbx:lab", kind: .kdbx, alias: "lab", namedByWorkspace: workspace, namedByOwnLogins: false,
                     mapping: mapping, unlocked: unlocked, quickUnlockKey: nil)
    }

    /// Each state of a vault, and whether Remove is offered.
    @Test func eachVaultShowsItsState() {
        let mapped = VaultMappingValue.kdbx(path: "/synthetic/lab.kdbx", keyFile: nil)
        #expect(VaultSettingsRules.status(row(mapping: nil)) == .notSetUp)
        #expect(VaultSettingsRules.status(row(mapping: mapped)) == .locked)
        #expect(VaultSettingsRules.status(row(mapping: mapped, unlocked: true)) == .unlocked)
        #expect(!VaultSettingsRules.canRemove(row(mapping: nil)))
        #expect(VaultSettingsRules.canRemove(row(mapping: mapped)))
    }

    /// Paths are kept exactly as chosen; an empty optional file is none.
    @Test func pathsAreKeptAsChosen() {
        let chosen = "/Volumes/Synthetic Vaults/../zespół/lab vault.kdbx "
        #expect(VaultSettingsRules.kdbx(path: chosen, keyFile: "") == .kdbx(path: chosen, keyFile: nil))
        #expect(VaultSettingsRules.kdbx(path: chosen, keyFile: "/k/./lab.keyx") == .kdbx(path: chosen, keyFile: "/k/./lab.keyx"))
        #expect(VaultSettingsRules.problem(.kdbx(path: chosen, keyFile: nil)) == nil)
        #expect(VaultSettingsRules.problem(.kdbx(path: "", keyFile: nil)) == .empty(part: .database))
        #expect(VaultSettingsRules.problem(.kdbx(path: "lab.kdbx", keyFile: nil)) == .notAbsolute(part: .database))
        #expect(VaultSettingsRules.problem(.kdbx(path: "~/lab.kdbx", keyFile: nil)) == .notAbsolute(part: .database))
        #expect(VaultSettingsRules.problem(.kdbx(path: "/v/a\nb.kdbx", keyFile: nil)) == .controlCharacter(part: .database))
        #expect(VaultSettingsRules.problem(.kdbx(path: "/v/lab.kdbx", keyFile: "lab.key")) == .notAbsolute(part: .keyFile))
    }

    /// The server's address must be HTTPS, with no user name, query or
    /// fragment; typed spaces around it are dropped.
    @Test func serversAndAccountsAreCheckedByTheCore() {
        let ok = VaultSettingsRules.vaultwarden(server: "  https://vault.example.com ", email: " ops@example.com\n", caFile: "")
        #expect(ok == .vaultwarden(server: "https://vault.example.com", email: "ops@example.com", caFile: nil))
        #expect(VaultSettingsRules.problem(ok) == nil)
        let cases: [(String, String, String, MappingCheck)] = [
            ("http://vault.example.com", "ops@example.com", "", .notHttps),
            ("vault.example.com", "ops@example.com", "", .notHttps),
            ("https://ops:pw@vault.example.com", "ops@example.com", "", .badServer),
            ("https://vault.example.com/?a=1", "ops@example.com", "", .badServer),
            ("https://vault.example.com:0", "ops@example.com", "", .badServer),
            ("", "ops@example.com", "", .empty(part: .server)),
            ("https://vault.example.com", "ops", "", .badEmail),
            ("https://vault.example.com", "", "", .empty(part: .email)),
            ("https://vault.example.com", "ops@example.com", "ca.pem", .notAbsolute(part: .caFile)),
        ]
        for (server, email, ca, check) in cases {
            let mapping = VaultSettingsRules.vaultwarden(server: server, email: email, caFile: ca)
            #expect(VaultSettingsRules.problem(mapping) == check, "\(server) \(email) \(ca)")
        }
        #expect(VaultSettingsRules.vaultwarden(server: "https://v.example.com", email: "a@example.com", caFile: "/ca/my ca.pem")
            == .vaultwarden(server: "https://v.example.com", email: "a@example.com", caFile: "/ca/my ca.pem"))
    }

    /// The `bw` path: empty means none; otherwise a full path, as typed.
    @Test func theBwPathIsAFullPathOrNone() {
        #expect(VaultSettingsRules.bwProgramProblem("") == nil)
        #expect(VaultSettingsRules.bwProgram("") == nil)
        #expect(VaultSettingsRules.bwProgramProblem(VaultSettingsRules.suggestedBwProgram) == nil)
        #expect(VaultSettingsRules.suggestedBwProgram == "/opt/homebrew/bin/bw")
        #expect(VaultSettingsRules.bwProgramProblem("bw") == .notAbsolute)
        #expect(VaultSettingsRules.bwProgramProblem("~/bin/bw") == .notAbsolute)
        #expect(VaultSettingsRules.bwProgramProblem("/opt/bw\n") == .controlCharacter)
        #expect(VaultSettingsRules.bwProgram("/opt/my tools/bw") == "/opt/my tools/bw")
    }
}

/// Issue #10: the old `bw` folders that Settings shows come only from a
/// list the core is sure of.
@Suite struct BwFolderRulesTests {
    private func row(_ name: String, bytes: UInt64 = 10, problem: BwFolderProblem? = nil, shared: Bool = false) -> BwFolderRow {
        BwFolderRow(name: name, shared: shared, bytes: bytes, modified: 1_800_000_000, problem: problem)
    }

    @Test func onlyAListedAnswerIsShown() {
        let digest = String(repeating: "ab", count: 32)
        let listed = BwFolders.listed(folders: [row(digest), row("shared", bytes: 5, shared: true)])
        #expect(BwFolderRules.shown(listed).count == 2)
        #expect(BwFolderRules.showsLine(listed))
        for nothing in [nil, BwFolders.unsure, .unreadable, .listed(folders: [])] {
            #expect(BwFolderRules.shown(nothing).isEmpty)
            #expect(!BwFolderRules.showsLine(nothing), "when unsure, keep: nothing is offered")
        }
        #expect(BwFolderRules.totalBytes(BwFolderRules.shown(listed)) == 15)
        #expect(BwFolderRules.shortName(row(digest)) == "abababab")
        #expect(BwFolderRules.shortName(row("shared", shared: true)) == nil)
    }

    @Test func removeAllLeavesOutWhatTheCoreRefuses() {
        let rows = [row("a"), row("b", problem: .link), row("c", problem: .otherOwner), row("d")]
        #expect(BwFolderRules.removable(rows).map(\.name) == ["a", "d"])
    }
}
