import Foundation
import LeylineFFI

// Quick unlock (PL Szybkie odblokowanie) on macOS, as ADR 0004 decided it on
// 2026-12-03. The rules live here, without Security or LocalAuthentication,
// so the tests check them with fakes; the app gives the Keychain item store
// and Touch ID (QuickUnlockKeychain.swift). Which vault an item is for comes
// from the core: `Logins.quickUnlockKey`, a digest of where the vault is
// mapped on this computer, never its alias. The core still holds no vault
// password after unlocking: the password goes in through
// `Logins.quickUnlock`, as a typed one does.

/// What reading a vault's item gave. Never logged.
public enum QuickUnlockRead: Equatable, Sendable {
    /// The vault password, exactly as the person typed it.
    case password(Data)
    /// The person cancelled the system's Touch ID prompt.
    case cancelled
    /// The item is gone: macOS invalidates a `.biometryCurrentSet` item
    /// when fingers are added or removed. It can also have been deleted
    /// outside Leyline.
    case invalidated
    /// Touch ID failed or cannot be used now; the item stays. The text is
    /// the system's description of the code, never a value.
    case failed(String)
}

/// What writing a vault's item did.
public enum QuickUnlockWrite: Equatable, Sendable {
    case written
    /// The system's description of the code, never a value.
    case failed(String)
}

/// The quick unlock items: one Keychain item for each vault, named by its
/// key. The app's store uses the data protection keychain with
/// `.biometryCurrentSet`; tests use a store in memory. Every call may wait
/// for the system, so the engine calls them off the main thread.
public protocol QuickUnlockItems: AnyObject, Sendable {
    /// Writes the item, replacing one with the same key. Never asks for
    /// Touch ID.
    func write(key: String, password: Data) -> QuickUnlockWrite
    /// Reads the item; the system shows its Touch ID prompt with `reason`.
    func read(key: String, reason: String) -> QuickUnlockRead
    /// Deletes the item, if there is one.
    func delete(key: String)
    /// Deletes every quick unlock item of this app. The enrolment records
    /// below stay: they must outlive a run.
    func deleteAll()

    /// The fingers enrolled when quick unlock was turned on for the vault
    /// (`LADomainStateBiometry.stateHash`), kept across runs next to its
    /// item, never in the workspace. Not a secret.
    func enrolment(key: String) -> Data?
    /// Keeps the enrolment record; false if it could not be kept.
    func saveEnrolment(key: String, state: Data) -> Bool
    func deleteEnrolment(key: String)
}

/// Whether Touch ID can be used.
public enum BiometryAvailability: Equatable, Sendable {
    /// Touch ID can be used now.
    case available
    /// The Mac has Touch ID, but it cannot be used now: the lid is closed
    /// without a Touch ID keyboard, no finger is enrolled, or too many
    /// attempts failed.
    case unavailableNow
    /// This Mac has no Touch ID.
    case none
}

/// Touch ID itself.
public protocol Biometrics: Sendable {
    func availability() -> BiometryAvailability
    /// Asks for Touch ID, with no password fallback; true if it passed.
    func confirm(reason: String) async -> Bool
    /// What identifies the fingers enrolled now; it changes when a finger
    /// is added or removed. `nil` when none is enrolled or it cannot be
    /// read now.
    func enrolledState() -> Data?
}

/// The vaults with quick unlock on: a local preference on this computer,
/// by item key, never shared data. Holds no secret.
public protocol QuickUnlockChoices: AnyObject {
    var enabled: Set<String> { get set }
}

/// Seconds on a clock that keeps counting while the Mac sleeps, so the
/// 24 hours include sleep.
public protocol QuickUnlockClock: Sendable {
    func now() -> TimeInterval
}

/// The rules of quick unlock for one run of the app.
@MainActor
public final class QuickUnlock {
    /// 24 hours after the last typed unlock of a vault, fixed, not a
    /// setting (ADR 0004).
    public static let limit: TimeInterval = 24 * 60 * 60

    /// Whether quick unlock can be offered at all, for the settings.
    public enum Support: Equatable, Sendable {
        case ready
        /// This Mac has no Touch ID: the settings show nothing.
        case noTouchID
        /// This build cannot keep a quick unlock item: it is not signed
        /// with a provisioning profile that gives it a keychain access
        /// group (ad hoc builds, CI). The settings say why.
        case notSigned
    }

    /// What the unlock screen offers.
    public enum Offer: Equatable, Sendable {
        /// The password field and **Unlock with Touch ID**.
        case touchID
        /// The password field only.
        case password
    }

    /// Why a quick unlock ended with the password field.
    public enum Reason: Equatable, Sendable {
        /// The person cancelled the system's prompt; the item stays.
        case cancelled
        /// Touch ID failed or cannot be used now; the item stays.
        case failed(String)
        /// The item is gone, most likely because fingers changed: deleted,
        /// quick unlock turned off for this vault, offered again after the
        /// next typed unlock.
        case invalidated
        /// The vault rejected the stored password: the item is deleted and
        /// never tried again.
        case rejected
        /// `bw` is logged out and needs `login`, which takes typing.
        case needsLogin
        /// The vault was set up in another place: the item is deleted.
        case mappingChanged
        /// Another failure of the core; the item stays.
        case core(UnlockFailure)
        /// Nothing to offer any more, for example the 24 hours passed
        /// while the screen was open.
        case notOffered
    }

    public enum Outcome: Equatable, Sendable {
        case unlocked
        case typePassword(Reason)
    }

    /// What follows a typed unlock.
    public enum AfterTyped: Equatable, Sendable {
        case nothing
        /// The item was written for quick unlock from now on.
        case stored
        /// The item could not be written; quick unlock stays on and tries
        /// again at the next typed unlock.
        case notStored(String)
        /// Quick unlock was turned off because fingers changed: offer to
        /// turn it on again, with the fingers enrolled now.
        case offerToTurnOnAgain
        /// The fingers enrolled now differ from those when quick unlock was
        /// turned on: no item was written, quick unlock is off for the
        /// vault; say so and offer to turn it on again (decided on
        /// 2026-12-04).
        case fingersChangedSinceTurnedOn
    }

    private let items: QuickUnlockItems
    private let biometrics: Biometrics
    private let choices: QuickUnlockChoices
    private let clock: QuickUnlockClock
    private let signed: Bool

    /// When each vault was last unlocked with a typed password in this run.
    private var typedAt: [String: TimeInterval] = [:]
    /// The items written in this run. An item is only ever written after a
    /// typed unlock in the same run, and every item is deleted at start.
    private var stored: Set<String> = []
    /// Vaults whose item was invalidated: after the next typed unlock,
    /// Leyline offers to turn quick unlock on again.
    private var offerAgain: Set<String> = []
    /// The last operation on the items: each one runs after the one
    /// before, off the main thread, so a deletion never overtakes a later
    /// write.
    private var chain: Task<Void, Never>?
    /// Set when the app quits or the person logs out: nothing is written
    /// after that in this run.
    private var ended = false

    public init(items: QuickUnlockItems, biometrics: Biometrics, choices: QuickUnlockChoices,
                clock: QuickUnlockClock, signed: Bool) {
        self.items = items
        self.biometrics = biometrics
        self.choices = choices
        self.clock = clock
        self.signed = signed
    }

    public var support: Support {
        guard biometrics.availability() != .none else { return .noTouchID }
        return signed ? .ready : .notSigned
    }

    /// The app started: items left behind, for example by a crash, are
    /// deleted, so the first unlock of each run takes the password.
    public func start() {
        forgetRun()
        let items = items
        later { items.deleteAll() }
    }

    /// The app quits, or the person logs out: every item is deleted now,
    /// on the calling thread, because the process ends.
    public func quit() {
        ended = true
        forgetRun()
        items.deleteAll()
    }

    public func isOn(_ key: String) -> Bool { choices.enabled.contains(key) }

    /// Whether this vault has an item that a click can use now, for the
    /// settings: written in this run and within its 24 hours.
    public func isReady(_ key: String) -> Bool {
        guard stored.contains(key), let typed = typedAt[key] else { return false }
        return clock.now() - typed < Self.limit
    }

    /// Turns quick unlock on for one vault after the person saw what it adds
    /// and passed Touch ID. The item is written at the vault's next typed
    /// unlock: the core keeps no password to write it now.
    /// The fingers enrolled at that moment are recorded, so a later run
    /// writes no item if they changed meanwhile.
    public func turnOn(_ key: String, reason: String) async -> Bool {
        guard support == .ready, biometrics.availability() == .available,
              await biometrics.confirm(reason: reason),
              let state = biometrics.enrolledState() else { return false }
        let items = items
        guard await run({ items.saveEnrolment(key: key, state: state) }) else { return false }
        choices.enabled.insert(key)
        offerAgain.remove(key)
        return true
    }

    /// Turns quick unlock off for one vault and deletes its item.
    public func turnOff(_ key: String) async {
        choices.enabled.remove(key)
        offerAgain.remove(key)
        await drop(key)
        let items = items
        await run { items.deleteEnrolment(key: key) }
    }

    /// The vault was remapped or its mapping removed: its item is deleted
    /// and quick unlock is off for it. A new mapping has another key.
    public func forget(_ key: String) async { await turnOff(key) }

    /// What the unlock screen of a vault offers. Reads nothing and never
    /// shows the Touch ID prompt.
    public func offer(_ key: String?) -> Offer {
        guard let key, !ended, signed, choices.enabled.contains(key), stored.contains(key),
              let typed = typedAt[key] else { return .password }
        guard clock.now() - typed < Self.limit else {
            // The 24 hours are over: the password is required, and the
            // item is no use any more.
            stored.remove(key)
            let items = items
            later { items.delete(key: key) }
            return .password
        }
        // Touch ID not available now: the password field, and the item
        // stays (ADR 0004).
        return biometrics.availability() == .available ? .touchID : .password
    }

    /// Only after a person's click on **Unlock with Touch ID**: reads the
    /// item, which shows the system's Touch ID prompt, and hands the
    /// password to `unlock`, which gives it to the core as a typed one. The
    /// engine's copy is cleared after (best effort).
    public func unlock(_ key: String, reason: String,
                       with unlock: @escaping @Sendable (Data) -> Result<Void, UnlockFailure>) async -> Outcome {
        // Checked again at the click: the screen may have been open a while.
        guard offer(key) == .touchID else { return .typePassword(.notOffered) }
        let items = items
        let result: Result<Void, UnlockFailure>
        switch await run({ Self.readAndUnlock(items, key, reason, unlock) }) {
        case let .done(done):
            result = done
        case .cancelled:
            return .typePassword(.cancelled)
        case let .failed(text):
            return .typePassword(.failed(text))
        case .invalidated:
            // Fingers changed: delete, say why, turn off, ask for the
            // password, then offer to turn it on again.
            choices.enabled.remove(key)
            offerAgain.insert(key)
            await drop(key)
            return .typePassword(.invalidated)
        }
        switch result {
        case .success:
            return .unlocked
        case .failure(.WrongPassword):
            // One attempt, then the item goes; never tried again.
            await drop(key)
            return .typePassword(.rejected)
        case .failure(.MappingChanged):
            await drop(key)
            return .typePassword(.mappingChanged)
        case .failure(.NeedsTypedPassword):
            return .typePassword(.needsLogin)
        case let .failure(failure):
            return .typePassword(.core(failure))
        }
    }

    /// A typed unlock of the vault worked. Starts its 24 hours, and writes
    /// its item if quick unlock is on and none was written in this run. An
    /// item that exists is kept, never written over, so a typed password
    /// cannot silently bind fingers enrolled since it was written.
    public func typedUnlock(_ key: String?, password: Data) async -> AfterTyped {
        guard let key else { return .nothing }
        typedAt[key] = clock.now()
        if offerAgain.contains(key) {
            return support == .ready ? .offerToTurnOnAgain : .nothing
        }
        guard !ended, support == .ready, choices.enabled.contains(key), !stored.contains(key) else { return .nothing }
        // Items die with the app, so each run writes a new one, bound to
        // the fingers enrolled then. Fingers added between runs must not be
        // bound without the person knowing (decided on 2026-12-04).
        guard let now = biometrics.enrolledState() else { return .nothing }
        let items = items
        let then = await run { items.enrolment(key: key) }
        guard then == now else {
            choices.enabled.remove(key)
            offerAgain.insert(key)
            await run { items.deleteEnrolment(key: key) }
            return .fingersChangedSinceTurnedOn
        }
        return await write(key, password)
    }

    /// The person answered the offer after fingers changed. Turning it on
    /// takes Touch ID with the fingers enrolled now, and writes the item
    /// with the password just typed.
    public func turnOnAgain(_ key: String, password: Data, reason: String) async -> AfterTyped {
        offerAgain.remove(key)
        guard await turnOn(key, reason: reason) else { return .nothing }
        return await write(key, password)
    }

    /// The person declined the offer.
    public func declineTurnOnAgain(_ key: String) { offerAgain.remove(key) }

    private enum ReadAndUnlock: Sendable {
        case done(Result<Void, UnlockFailure>)
        case cancelled
        case failed(String)
        case invalidated
    }

    /// Reads the item and hands the password on, off the main thread. The
    /// read's own reference is dropped first, so clearing the bytes after
    /// the core took its copy reaches the buffer the Keychain gave (best
    /// effort: the system and the FFI made their own copies).
    nonisolated private static func readAndUnlock(
        _ items: QuickUnlockItems, _ key: String, _ reason: String,
        _ unlock: @Sendable (Data) -> Result<Void, UnlockFailure>
    ) -> ReadAndUnlock {
        var read = items.read(key: key, reason: reason)
        switch read {
        case var .password(password):
            read = .cancelled
            defer { password.resetBytes(in: 0..<password.count) }
            return .done(unlock(password))
        case .cancelled: return .cancelled
        case let .failed(text): return .failed(text)
        case .invalidated: return .invalidated
        }
    }

    private func write(_ key: String, _ password: Data) async -> AfterTyped {
        let items = items
        let result = await run { items.write(key: key, password: password) }
        // The app quit or the person logged out meanwhile.
        if ended {
            items.delete(key: key)
            return .nothing
        }
        switch result {
        case .written:
            stored.insert(key)
            return .stored
        case let .failed(text):
            return .notStored(text)
        }
    }

    private func drop(_ key: String) async {
        stored.remove(key)
        let items = items
        await run { items.delete(key: key) }
    }

    /// Runs `work` after every earlier operation, and waits for it.
    private func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        let before = chain
        let task = Task.detached(priority: .userInitiated) { () -> T in
            await before?.value
            return work()
        }
        chain = Task { _ = await task.value }
        return await task.value
    }

    /// Runs `work` after every earlier operation, without waiting.
    private func later(_ work: @escaping @Sendable () -> Void) {
        let before = chain
        chain = Task.detached(priority: .userInitiated) {
            await before?.value
            work()
        }
    }

    private func forgetRun() {
        typedAt = [:]
        stored = []
        offerAgain = []
    }
}

/// The choices in the app's local preferences.
public final class DefaultsQuickUnlockChoices: QuickUnlockChoices {
    /// The local preference: the item keys of the vaults with quick unlock
    /// on. Digests only; no path, alias or secret.
    public static let key = "LeylineQuickUnlockVaults"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var enabled: Set<String> {
        get { Set(defaults.stringArray(forKey: Self.key) ?? []) }
        set { defaults.set(newValue.sorted(), forKey: Self.key) }
    }
}

/// A clock that counts sleep: `CLOCK_MONOTONIC` on macOS keeps running
/// while the Mac sleeps, unlike `ProcessInfo.systemUptime`.
public struct ContinuousClockSeconds: QuickUnlockClock {
    public init() {}
    public func now() -> TimeInterval { TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000 }
}
