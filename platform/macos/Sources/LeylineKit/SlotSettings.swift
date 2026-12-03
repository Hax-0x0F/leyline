import Foundation
import LeylineFFI

/// The small rules of the Settings window's Logins pane (ADR 0004), without
/// AppKit, so they can be tested. What is safe is decided by the core: a
/// slot's login is checked by `checkSlotLogin` and saved by `Logins`; these
/// only read what the person chose, and map the core's answers.
public enum SlotSettingsRules {
    /// What a slot's row says about it.
    public enum Status: Equatable, Sendable {
        /// Not set up on this computer: an entry that names it opens the
        /// picker.
        case notSetUp
        /// Set up, with every method that the workspace names for it.
        case setUp
        /// Set up, without a method that the workspace names: those entries
        /// open the picker and send nothing.
        case missing([SlotMethodKind])
    }

    public static func status(_ row: LoginSlotRow) -> Status {
        switch row.status {
        case .notSetUp: .notSetUp
        case .setUp: .setUp
        case let .missingMethods(methods): .missing(methods)
        }
    }

    /// Whether a row offers Remove: only a slot that is set up.
    public static func canRemove(_ row: LoginSlotRow) -> Bool { row.login != nil }

    /// Whether a row offers another login for one of its resources: only a
    /// slot that is set up and that the workspace names on a resource.
    public static func canHaveSeparateLogin(_ row: LoginSlotRow) -> Bool { row.login != nil && !row.resources.isEmpty }

    /// The resources that can get their own login: those that name the slot
    /// and have none yet.
    public static func withoutSeparateLogin(_ row: LoginSlotRow) -> [SlotResource] {
        let taken = Set(row.separateLogins.compactMap { $0.resource?.file })
        return row.resources.filter { !taken.contains($0.file) }
    }

    /// The methods that the shell sets up. Certificates and tickets are
    /// shown, but stay off until their tests pass (ADR 0004).
    public static let editable: [SlotMethodKind] = [.password, .key]

    /// A slot's login from what the person chose: a vault entry, a key, or
    /// both, and a preferred method. The user name is kept exactly as typed:
    /// the core refuses one with a space.
    public static func login(user: String, entry: SlotMethodValue?, keyFingerprint: String?,
                             preferred: SlotMethodKind?) -> SlotLoginValue {
        var methods: [SlotMethodValue] = []
        if let entry { methods.append(entry) }
        if let keyFingerprint, !keyFingerprint.isEmpty { methods.append(.key(fingerprint: keyFingerprint)) }
        let kinds = Set(methods.map(kind))
        return SlotLoginValue(user: user, methods: methods, preferred: preferred.flatMap { kinds.contains($0) ? $0 : nil })
    }

    /// The method of a value.
    public static func kind(_ value: SlotMethodValue) -> SlotMethodKind {
        switch value {
        case .vaultEntry: .password
        case .key: .key
        }
    }

    /// A vault entry chosen in the picker, with the field that holds its
    /// password: the one called `password` if it has one, else its first
    /// secret field, as the picker does.
    public static func entry(vault: String, id: String, secretFields: [String]) -> SlotMethodValue {
        let field = secretFields.first { $0.lowercased() == "password" } ?? secretFields.first ?? "password"
        return .vaultEntry(vault: vault, id: id, field: field)
    }

    /// A method that is set up, as a value to save again unchanged.
    public static func value(_ info: SlotMethodInfo) -> SlotMethodValue? {
        switch info.kind {
        case .password:
            guard let vault = info.vault, let id = info.itemId else { return nil }
            return .vaultEntry(vault: vault, id: id, field: info.field ?? "")
        case .key:
            return info.fingerprint.map { .key(fingerprint: $0) }
        case .certificate, .kerberos:
            return nil
        }
    }

    /// The core's verdict on a slot's login, or `nil` when it can be saved.
    public static func problem(name: String, login: SlotLoginValue) -> SlotCheck? {
        checkSlotLogin(name: name, login: login)
    }

    /// Whether a problem is only that nothing is filled in yet, which the
    /// sheet does not shout about before the person tries to save.
    public static func isOnlyEmpty(_ check: SlotCheck, login: SlotLoginValue) -> Bool {
        switch check {
        case .noMethod: true
        case .badUser: login.user.isEmpty
        default: false
        }
    }
}
