import Foundation
import LeylineFFI

/// The small rules of the Settings window's Vaults pane (ADR 0004), without
/// AppKit, so they can be tested. What is safe is decided by the core: a
/// mapping is checked by `checkVaultMapping` and saved by `Logins`; these
/// only read what the person typed or chose, and map the core's answers.
public enum VaultSettingsRules {
    /// The automatic lock time, in minutes (decided on 2026-12-02).
    public static let minutes: ClosedRange<UInt32> = 1...240

    /// The minutes that a person typed, or `nil` if they are not a whole
    /// number from 1 to 240. Spaces around the number are ignored.
    public static func minutes(_ text: String) -> UInt32? {
        let digits = text.trimmingCharacters(in: .whitespaces)
        guard !digits.isEmpty, digits.count <= 3, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber),
              let value = UInt32(digits), minutes.contains(value) else { return nil }
        return value
    }

    /// What a vault's row says about it.
    public enum Status: Equatable, Sendable {
        /// This computer does not know where the vault is.
        case notSetUp
        /// It is set up and locked.
        case locked
        /// It is set up and unlocked.
        case unlocked
    }

    public static func status(_ row: VaultSetting) -> Status {
        guard row.mapping != nil else { return .notSetUp }
        return row.unlocked ? .unlocked : .locked
    }

    /// Whether a row offers Remove: only a vault that is set up.
    public static func canRemove(_ row: VaultSetting) -> Bool { row.mapping != nil }

    /// Where Homebrew installs `bw` on Apple silicon: a suggestion only,
    /// which the person accepts (decided on 2026-12-02).
    public static let suggestedBwProgram = "/opt/homebrew/bin/bw"

    /// Why a `bw` path cannot be used, before the core checks the file.
    public enum ProgramProblem: Equatable, Sendable {
        /// Not a full path, from `/`.
        case notAbsolute
        /// A control character, such as a line break.
        case controlCharacter
    }

    /// `nil` when the path can be given to the core; an empty path means
    /// that no `bw` program is set. The path is kept as typed.
    public static func bwProgramProblem(_ path: String) -> ProgramProblem? {
        if path.isEmpty { return nil }
        if path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { return .controlCharacter }
        if !path.hasPrefix("/") { return .notAbsolute }
        return nil
    }

    /// The `bw` program for `HelperPaths`: `nil` when none is set.
    public static func bwProgram(_ path: String) -> String? { path.isEmpty ? nil : path }

    /// A KDBX mapping from the paths that the person chose. Paths are kept
    /// exactly as chosen; an empty key file is none.
    public static func kdbx(path: String, keyFile: String) -> VaultMappingValue {
        .kdbx(path: path, keyFile: keyFile.isEmpty ? nil : keyFile)
    }

    /// A Vaultwarden mapping from what the person typed. Spaces around the
    /// server's address and the account are dropped, since neither can hold
    /// one; the CA file's path is kept as chosen, and an empty one is none.
    public static func vaultwarden(server: String, email: String, caFile: String) -> VaultMappingValue {
        .vaultwarden(server: server.trimmingCharacters(in: .whitespacesAndNewlines),
                     email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                     caFile: caFile.isEmpty ? nil : caFile)
    }

    /// The core's verdict on a mapping, or `nil` when it can be saved.
    public static func problem(_ mapping: VaultMappingValue) -> MappingCheck? {
        checkVaultMapping(mapping: mapping)
    }
}

/// The Settings rule for the `bw` folders that no mapped Vaultwarden account
/// uses (ADR 0004: such a folder "stays until the person removes it"). The
/// core decides which folders are in use and removes them; these only read
/// its answer.
public enum BwFolderRules {
    /// The folders that Settings shows: only from a list that the core is
    /// sure of. When a local state cannot be read (`unsure`) or Leyline's
    /// `bw` folder cannot (`unreadable`), nothing is shown and every folder
    /// stays.
    public static func shown(_ found: BwFolders?) -> [BwFolderRow] {
        guard case let .listed(folders)? = found else { return [] }
        return folders
    }

    /// Whether the Vaults pane shows its short line about old folders.
    public static func showsLine(_ found: BwFolders?) -> Bool { !shown(found).isEmpty }

    /// The folders that Remove All asks the core to remove: those it does
    /// not refuse already.
    public static func removable(_ rows: [BwFolderRow]) -> [BwFolderRow] { rows.filter { $0.problem == nil } }

    /// The size of all the folders, in bytes.
    public static func totalBytes(_ rows: [BwFolderRow]) -> UInt64 { rows.reduce(0) { $0 &+ $1.bytes } }

    /// A short name for an account folder, the start of its digest; `nil`
    /// for the earlier shared folder.
    public static func shortName(_ row: BwFolderRow) -> String? { row.shared ? nil : String(row.name.prefix(8)) }
}
