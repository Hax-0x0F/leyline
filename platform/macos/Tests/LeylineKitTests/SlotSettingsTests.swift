import Foundation
import LeylineFFI
import Testing
@testable import LeylineKit

/// The Settings window's Logins pane: what a person chooses for a personal
/// login slot, and what each slot's state shows (ADR 0004). The core
/// decides what a slot's login may be; these check that the shell asks it.
@Suite struct SlotSettingsTests {
    private let key = "SHA256:c2xvdC1rZXktc3ludGhldGljLTAwMDAwMDAwMDAwMDA"
    private let entry = SlotMethodValue.vaultEntry(vault: "kdbx:lab", id: "aaaaaaaa-0007-4000-8000-000000000001",
                                                   field: "Password")

    private func row(status: SlotStatus, login: SlotLoginInfo? = nil, resources: [SlotResource] = [],
                     separateLogins: [SeparateLoginInfo] = []) -> LoginSlotRow {
        LoginSlotRow(name: "admin", namedByWorkspace: true, resources: resources, sharedMethods: [.key], emergency: false,
                     status: status, login: login, separateLogins: separateLogins)
    }

    private func shown(_ text: String) -> ShownText { ShownText(text: text, cut: false, suspicious: false) }

    private var alice: SlotLoginInfo {
        SlotLoginInfo(user: "alice", shownUser: shown("alice"),
                      methods: [SlotMethodInfo(kind: .key, vault: nil, itemId: nil, field: nil, fingerprint: key, detail: nil)],
                      preferred: .key)
    }

    /// Each state of a slot, and what it offers.
    @Test func eachSlotShowsItsState() {
        let a = SlotResource(file: "spaces/lab/resources/a.yml", name: shown("a"))
        let b = SlotResource(file: "spaces/lab/resources/b.yml", name: shown("b"))
        #expect(SlotSettingsRules.status(row(status: .notSetUp)) == .notSetUp)
        #expect(SlotSettingsRules.status(row(status: .setUp, login: alice)) == .setUp)
        #expect(SlotSettingsRules.status(row(status: .missingMethods(methods: [.password]), login: alice)) == .missing([.password]))
        #expect(!SlotSettingsRules.canRemove(row(status: .notSetUp)))
        #expect(SlotSettingsRules.canRemove(row(status: .setUp, login: alice)))
        #expect(!SlotSettingsRules.canHaveSeparateLogin(row(status: .notSetUp, resources: [a])), "set up the slot first")
        #expect(!SlotSettingsRules.canHaveSeparateLogin(row(status: .setUp, login: alice)), "no resource names it")
        let own = SeparateLoginInfo(resource: a, resourceId: "eeeeeeee-0000-4000-8000-0000000000a1", login: alice)
        let both = row(status: .setUp, login: alice, resources: [a, b], separateLogins: [own])
        #expect(SlotSettingsRules.canHaveSeparateLogin(both))
        #expect(SlotSettingsRules.withoutSeparateLogin(both) == [b], "a resource with its own login is not offered again")
    }

    /// A login from what the person chose: the entry first, then the key;
    /// a preference only for a method that was chosen.
    @Test func aLoginIsBuiltFromWhatWasChosen() {
        let both = SlotSettingsRules.login(user: "alice", entry: entry, keyFingerprint: key, preferred: .key)
        #expect(both.methods == [entry, .key(fingerprint: key)] && both.preferred == .key)
        let keyOnly = SlotSettingsRules.login(user: "alice", entry: nil, keyFingerprint: key, preferred: .password)
        #expect(keyOnly.methods == [.key(fingerprint: key)] && keyOnly.preferred == nil)
        let none = SlotSettingsRules.login(user: "alice", entry: nil, keyFingerprint: "", preferred: nil)
        #expect(none.methods.isEmpty)
        #expect(SlotSettingsRules.login(user: " alice", entry: entry, keyFingerprint: nil, preferred: nil).user == " alice",
                "kept as typed; the core refuses it")
    }

    /// The picker's choice of field: `password` if the entry has one.
    @Test func aVaultEntryUsesItsPasswordField() {
        #expect(SlotSettingsRules.entry(vault: "kdbx:lab", id: "x", secretFields: ["PIN", "Password"])
            == .vaultEntry(vault: "kdbx:lab", id: "x", field: "Password"))
        #expect(SlotSettingsRules.entry(vault: "vaultwarden", id: "y", secretFields: ["token"])
            == .vaultEntry(vault: "vaultwarden", id: "y", field: "token"))
    }

    /// Each rule of the core, asked through the FFI.
    @Test func theCoreChecksEachLogin() {
        let ok = SlotSettingsRules.login(user: "alice", entry: entry, keyFingerprint: key, preferred: .password)
        #expect(SlotSettingsRules.problem(name: "admin", login: ok) == nil)
        #expect(SlotSettingsRules.problem(name: "Admin", login: ok) == .badName)
        let cases: [(SlotLoginValue, SlotCheck)] = [
            (SlotSettingsRules.login(user: "", entry: entry, keyFingerprint: nil, preferred: nil), .badUser),
            (SlotSettingsRules.login(user: "al ice", entry: entry, keyFingerprint: nil, preferred: nil), .badUser),
            (SlotSettingsRules.login(user: "-oProxy", entry: entry, keyFingerprint: nil, preferred: nil), .badUser),
            (SlotSettingsRules.login(user: "alice", entry: nil, keyFingerprint: nil, preferred: nil), .noMethod),
            (SlotSettingsRules.login(user: "alice", entry: nil, keyFingerprint: "SHA256:short", preferred: nil), .badFingerprint),
            (SlotLoginValue(user: "alice", methods: [.key(fingerprint: key), .key(fingerprint: key)], preferred: nil), .twoOfOneMethod),
            (SlotLoginValue(user: "alice", methods: [.key(fingerprint: key)], preferred: .password), .preferredMissing),
            (SlotLoginValue(user: "alice", methods: [.vaultEntry(vault: "vaultwarden:team", id: "x", field: "password")],
                            preferred: nil), .badVault),
        ]
        for (login, check) in cases {
            #expect(SlotSettingsRules.problem(name: "admin", login: login) == check, "\(login)")
        }
        let empty = SlotSettingsRules.login(user: "", entry: nil, keyFingerprint: nil, preferred: nil)
        #expect(SlotSettingsRules.isOnlyEmpty(.badUser, login: empty))
        #expect(SlotSettingsRules.isOnlyEmpty(.noMethod, login: empty))
        #expect(!SlotSettingsRules.isOnlyEmpty(.badFingerprint, login: empty))
    }

    /// A method that is set up is saved again unchanged; certificates and
    /// tickets are not edited by the shell.
    @Test func aSetUpMethodRoundTrips() {
        let pw = SlotMethodInfo(kind: .password, vault: "kdbx:lab", itemId: "x", field: "Password", fingerprint: nil, detail: nil)
        #expect(SlotSettingsRules.value(pw) == .vaultEntry(vault: "kdbx:lab", id: "x", field: "Password"))
        #expect(SlotSettingsRules.value(alice.methods[0]) == .key(fingerprint: key))
        let cert = SlotMethodInfo(kind: .certificate, vault: nil, itemId: nil, field: nil, fingerprint: key, detail: nil)
        #expect(SlotSettingsRules.value(cert) == nil)
        #expect(SlotSettingsRules.editable == [.password, .key])
    }
}
