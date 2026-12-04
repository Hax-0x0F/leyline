import Foundation

/// The HTTP logins (Basic, Digest) of open web tabs, in memory only (ADR
/// 0004). WebKit gets each with persistence `.none`, so it keeps none itself
/// and asks again for every request (prototype 4, B7 and B8); this memory
/// answers those requests.
///
/// - A login **from a vault** went through the core for one connection,
///   which is one tab: it answers only that tab, and goes when the tab
///   closes, when vaults lock, and on every lock. Another tab, also one of
///   the same access entry, asks the core again, so emergency access is
///   confirmed for each connection and a binding check is never skipped.
/// - A login **the person typed** answers the open tabs of its own access
///   entry, never another entry of the same resource, and goes when the last
///   of them closes and on every lock, as a typed password does.
/// - Closing a workspace drops every login of its tabs.
///
/// Generic over the stored value so the rules can be tested without
/// WebKit.
public struct HTTPLoginMemory<Value> {
    /// One access entry of one resource in one workspace.
    public struct Entry: Hashable, Sendable {
        public var workspace: String
        public var resource: String
        public var access: String

        public init(workspace: String, resource: String, access: String) {
            self.workspace = workspace
            self.resource = resource
            self.access = access
        }
    }

    /// Where a login came from.
    public enum Source: Sendable {
        case typed
        case vault
    }

    private var entryOf: [UInt64: Entry] = [:]
    private var typed: [Entry: [String: Value]] = [:]
    private var vault: [UInt64: [String: Value]] = [:]
    private var nextTab: UInt64 = 1

    public init() {}

    /// A tab of `entry` opened; the number names it from now on.
    public mutating func open(_ entry: Entry) -> UInt64 {
        defer { nextTab += 1 }
        entryOf[nextTab] = entry
        return nextTab
    }

    /// The tab closed: its vault logins go, and its entry's typed ones when
    /// no other tab of the entry is open.
    public mutating func close(tab: UInt64) {
        vault[tab] = nil
        guard let entry = entryOf.removeValue(forKey: tab) else { return }
        if !entryOf.values.contains(entry) { typed[entry] = nil }
    }

    /// The login for a challenge of protection space `space` in `tab`, if
    /// one may answer it without asking.
    public func login(tab: UInt64, space: String) -> Value? {
        if let login = vault[tab]?[space] { return login }
        guard let entry = entryOf[tab] else { return nil }
        return typed[entry]?[space]
    }

    /// Keeps a login that answered `space` in `tab`.
    public mutating func keep(_ value: Value, source: Source, tab: UInt64, space: String) {
        switch source {
        case .vault:
            vault[tab, default: [:]][space] = value
        case .typed:
            guard let entry = entryOf[tab] else { return }
            typed[entry, default: [:]][space] = value
        }
    }

    /// The server rejected the login for `space`, or the tab asks the
    /// person: what `tab` would have sent goes.
    public mutating func forget(tab: UInt64, space: String) {
        vault[tab]?[space] = nil
        if let entry = entryOf[tab] { typed[entry]?[space] = nil }
    }

    /// A vault locked: every login from a vault goes.
    public mutating func vaultsLocked() {
        vault.removeAll()
    }

    /// The workspace closed: every login of its tabs goes, typed or from a
    /// vault, and its tabs are forgotten, so one still open asks again.
    public mutating func closeWorkspace(_ workspace: String) {
        let tabs = entryOf.filter { $0.value.workspace == workspace }.map(\.key)
        for tab in tabs {
            vault[tab] = nil
            entryOf[tab] = nil
        }
        typed = typed.filter { $0.key.workspace != workspace }
    }

    /// Leyline locked (a person, screen lock, logout, sleep): every login
    /// goes, typed ones too.
    public mutating func lock() {
        vault.removeAll()
        typed.removeAll()
    }
}
