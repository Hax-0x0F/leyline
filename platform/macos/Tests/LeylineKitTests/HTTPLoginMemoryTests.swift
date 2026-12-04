import Testing
@testable import LeylineKit

// The memory of HTTP logins (Basic, Digest) without WebKit (ADR 0004;
// review M3, S1). The web tab asks it for every challenge, since WebKit gets
// each login with persistence `.none`; the UI loop's HTTP login step checks
// the tab itself (scripts/ui-web.sh).

private typealias Memory = HTTPLoginMemory<String>

private let ordinary = Memory.Entry(workspace: "w", resource: "panel", access: "admin")
private let emergency = Memory.Entry(workspace: "w", resource: "panel", access: "break-glass")
private let space = "https\u{0}panel.example.com\u{0}443\u{0}lab\u{0}basic"

@Test func aVaultLoginAnswersOnlyTheTabItWasFilledIn() {
    var memory = Memory()
    let emergencyTab = memory.open(emergency)
    let secondEmergencyTab = memory.open(emergency)
    let ordinaryTab = memory.open(ordinary)
    memory.keep("vault-login", source: .vault, tab: emergencyTab, space: space)
    #expect(memory.login(tab: emergencyTab, space: space) == "vault-login")
    // Another entry of the same resource, and another connection of the same
    // emergency entry, ask the core again.
    #expect(memory.login(tab: ordinaryTab, space: space) == nil)
    #expect(memory.login(tab: secondEmergencyTab, space: space) == nil)
    #expect(memory.login(tab: emergencyTab, space: "another space") == nil)
    memory.close(tab: emergencyTab)
    #expect(memory.login(tab: emergencyTab, space: space) == nil)
}

@Test func aTypedLoginAnswersTheTabsOfItsOwnEntryOnly() {
    var memory = Memory()
    let first = memory.open(ordinary)
    let second = memory.open(ordinary)
    let other = memory.open(emergency)
    memory.keep("typed-login", source: .typed, tab: first, space: space)
    #expect(memory.login(tab: second, space: space) == "typed-login")
    #expect(memory.login(tab: other, space: space) == nil)
    memory.close(tab: first)
    #expect(memory.login(tab: second, space: space) == "typed-login", "a tab of the entry is still open")
    memory.close(tab: second)
    let reopened = memory.open(ordinary)
    #expect(memory.login(tab: reopened, space: space) == nil, "gone with the entry's last tab")
}

@Test func lockingForgetsVaultLoginsAndEveryLockForgetsAll() {
    var memory = Memory()
    let tab = memory.open(ordinary)
    let other = memory.open(emergency)
    memory.keep("typed-login", source: .typed, tab: other, space: space)
    memory.keep("vault-login", source: .vault, tab: tab, space: space)
    memory.vaultsLocked()
    #expect(memory.login(tab: tab, space: space) == nil)
    #expect(memory.login(tab: other, space: space) == "typed-login", "a vault lock leaves typed logins")
    memory.keep("vault-login", source: .vault, tab: tab, space: space)
    memory.lock()
    #expect(memory.login(tab: tab, space: space) == nil)
    #expect(memory.login(tab: other, space: space) == nil)
}

@Test func aRejectionForgetsWhatTheTabWouldSend() {
    var memory = Memory()
    let tab = memory.open(ordinary)
    let sibling = memory.open(ordinary)
    memory.keep("typed-login", source: .typed, tab: sibling, space: space)
    memory.keep("vault-login", source: .vault, tab: tab, space: space)
    memory.forget(tab: tab, space: space)
    #expect(memory.login(tab: tab, space: space) == nil)
    #expect(memory.login(tab: sibling, space: space) == nil)
    // A closed or unknown tab gets nothing and keeps nothing.
    memory.keep("typed-login", source: .typed, tab: 999, space: space)
    #expect(memory.login(tab: 999, space: space) == nil)
}

@Test func closingAWorkspaceDropsItsLoginsOnly() {
    var memory = Memory()
    let other = Memory.Entry(workspace: "w2", resource: "panel", access: "admin")
    let typedTab = memory.open(ordinary)
    let vaultTab = memory.open(emergency)
    let otherTab = memory.open(other)
    memory.keep("typed-login", source: .typed, tab: typedTab, space: space)
    memory.keep("vault-login", source: .vault, tab: vaultTab, space: space)
    memory.keep("other-login", source: .typed, tab: otherTab, space: space)
    memory.closeWorkspace("w")
    #expect(memory.login(tab: typedTab, space: space) == nil)
    #expect(memory.login(tab: vaultTab, space: space) == nil)
    #expect(memory.login(tab: otherTab, space: space) == "other-login")
    // A tab of the closed workspace that is still open keeps nothing new as
    // typed, and a new tab of the same entry starts empty.
    memory.keep("late", source: .typed, tab: typedTab, space: space)
    #expect(memory.login(tab: memory.open(ordinary), space: space) == nil)
}
