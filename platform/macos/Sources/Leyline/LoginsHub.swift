import AppKit
import MachO
import LeylineFFI
import LeylineKit
import Security

/// The macOS Keychain as the core's store of local state (decided on
/// 2026-12-02): one generic password item per location, named by the core.
/// It holds the person's choices and bindings, never a secret value.
final class KeychainLocalState: KeychainStore, @unchecked Sendable {
    init() {
        #if DEBUG
        // Tests never use the person's Keychain: it may hold their real
        // state, and on an account without a keychain a search never returns.
        precondition(!TestRun.isActive, "A test reached the Keychain: tests use MemoryLocalState (LoginsHub.keychain)")
        precondition(!UITestLaunch.isActive, "A GUI loop reached the Keychain: it uses MemoryLocalState (--logins-state)")
        #endif
    }

    func load(service: String, account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess: return item as? Data
        case errSecItemNotFound: return nil
        default: throw KeychainError.Failed(message: Self.describe(status))
        }
    }

    func save(service: String, account: String, label: String, bytes: Data) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let update: [String: Any] = [kSecValueData as String: bytes, kSecAttrLabel as String: label]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add.merge(update) { $1 }
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError.Failed(message: Self.describe(status)) }
    }

    private static func describe(_ status: OSStatus) -> String {
        (SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)"
    }
}

#if DEBUG
/// Whether this process runs the Swift tests: it has loaded XCTest or Swift
/// Testing, which the app never links.
enum TestRun {
    static let isActive: Bool = (0..<_dyld_image_count()).contains { index in
        guard let name = _dyld_get_image_name(index) else { return false }
        let path = String(cString: name)
        return path.contains("/XCTest.framework/") || path.contains("/Testing.framework/")
            || path.hasSuffix("/libXCTestSwiftSupport.dylib") || path.hasSuffix("/lib_TestingInterop.dylib")
    }
}

#endif

/// Where the app keeps its local preferences: the standard user defaults.
/// The Swift tests use their own suite, emptied when a run starts, so a
/// test run never reads or writes the person's settings.
enum LocalDefaults {
    static let testSuite = "leyline.tests.local-defaults"

    nonisolated(unsafe) static let store: UserDefaults = {
        #if DEBUG
        if TestRun.isActive, let suite = UserDefaults(suiteName: testSuite) {
            suite.removePersistentDomain(forName: testSuite)
            return suite
        }
        #endif
        return .standard
    }()
}

#if DEBUG
/// A store in memory, for Debug launches with `--logins-state <file>`: the
/// file holds a synthetic local state (`leyline.local/1`) for one location,
/// so the login screens can be checked without the person's keychain. The
/// Swift tests use an empty one.
final class MemoryLocalState: KeychainStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    private var seed: Data?

    init(seed: Data?) { self.seed = seed }

    func load(service: String, account: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        if let item = items[account] { return item }
        // The seed answers the first read, which is the location's item;
        // the core checks that it names this workspace and location.
        // It becomes the location's item, so a save finds what was read.
        guard let seed else { return nil }
        items[account] = seed
        self.seed = nil
        return seed
    }

    func save(service: String, account: String, label: String, bytes: Data) throws {
        lock.lock()
        items[account] = bytes
        lock.unlock()
    }
}
#endif

/// The core's `Logins` for each open workspace, and what locks them
/// (ADR 0004). Opened once when a workspace opens, off the main thread;
/// every vault starts locked. A note saved later reads the workspace again,
/// but its resources and logins stay those of this load, so unlocked vaults
/// stay unlocked. Locks on screen lock, logout and sleep, and `tick` runs
/// every minute for the automatic lock.
@MainActor
final class LoginsHub {
    static let shared = LoginsHub()

    private var opened: [UUID: Task<Result<Logins, LoginsError>, Never>] = [:]
    /// The logins that finished opening, so locking never waits.
    private var ready: [UUID: Logins] = [:]
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var nextConnection: UInt64 = 1

    /// The local preference for the automatic lock, in minutes (1 to 240,
    /// 15 by default), set in the Settings window.
    static let autoLockKey = "LeylineAutoLockMinutes"
    /// The `bw` program, a local preference set in the Settings window.
    static let bwProgramKey = "LeylineBwProgram"

    static var autoLockMinutes: UInt32 {
        let stored = LocalDefaults.store.object(forKey: autoLockKey) as? Int
        return LoginRules.autoLockMinutes(stored)
    }

    static var helperPaths: HelperPaths {
        LoginRules.helperPaths(bundle: Bundle.main.bundleURL, support: SSHLocal.stateFolder.deletingLastPathComponent(),
                               bwProgram: LocalDefaults.store.string(forKey: bwProgramKey))
    }

    static var askpassHelper: String { LoginRules.askpassHelper(bundle: Bundle.main.bundleURL) }

    /// The store of local state for every workspace opened from now on: the
    /// Keychain. A Debug launch with `--logins-state` and the Swift tests use
    /// a store in memory; a test may set another before it opens a workspace.
    static var keychain: KeychainStore = {
        #if DEBUG
        UITestLaunch.stopIfRefused()
        if let path = SSHLocal.launchValue("--logins-state") {
            return MemoryLocalState(seed: FileManager.default.contents(atPath: path))
        }
        if TestRun.isActive { return MemoryLocalState(seed: nil) }
        #endif
        return KeychainLocalState()
    }()

    /// A new connection id, unique for this run.
    func newConnection() -> UInt64 {
        defer { nextConnection += 1 }
        return nextConnection
    }

    /// Starts watching for locks, once.
    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in LoginsHub.shared.tick() }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in LoginsHub.shared.lockAll(.sleep) }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in LoginsHub.shared.lockAll(.loggedOut) }
        })
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { _ in
                Task { @MainActor in LoginsHub.shared.lockAll(.screenLocked) }
            })
    }

    /// Opens logins for a workspace that just opened, off the main thread.
    func prepare(_ workspace: LoadedWorkspace) {
        guard opened[workspace.id] == nil else { return }
        let core = workspace.core
        let location = workspace.url.path
        let keychain = Self.keychain
        let paths = Self.helperPaths
        let minutes = Self.autoLockMinutes
        let id = workspace.id
        let task = Task.detached(priority: .userInitiated) { () -> Result<Logins, LoginsError> in
            do {
                return .success(try openLogins(workspace: core, location: location, keychain: keychain,
                                               paths: paths, autoLockMinutes: minutes))
            } catch let error as LoginsError {
                return .failure(error)
            } catch {
                return .failure(.LocalState(message: error.localizedDescription))
            }
        }
        opened[id] = task
        Task {
            let result = await task.value
            switch result {
            case let .success(logins) where opened[id] != nil:
                ready[id] = logins
                DebugBridge.log("logins opened")
            case .success:
                break
            case let .failure(error):
                DebugBridge.log("logins not opened \(error)")
            }
        }
    }

    /// The workspace's logins, or why they cannot be used.
    func logins(for workspace: LoadedWorkspace) async -> Result<Logins, LoginsError> {
        prepare(workspace)
        guard let task = opened[workspace.id] else { return .failure(.NoWorkspaceId) }
        return await task.value
    }

    /// What the core needs to tell which `bw` folders are in use: the logins
    /// of every open workspace, and the locations of the open and recent
    /// workspaces, named as `prepare` names them (core/docs/local-state.md,
    /// *Vault mappings*).
    func bwFolderContext() async -> (open: [Logins], remembered: [String]) {
        var open: [Logins] = []
        for task in opened.values {
            if case let .success(logins) = await task.value { open.append(logins) }
        }
        var remembered: [String] = []
        let store = WorkspaceStore.shared
        for path in store.workspaces.map(\.url.path) + store.recent.map(\.path) where !remembered.contains(path) {
            remembered.append(path)
        }
        return (open, remembered)
    }

    /// The workspace closed: its HTTP logins go, its vaults lock and its
    /// helpers end.
    func close(_ workspace: LoadedWorkspace) {
        WebLogins.memory.closeWorkspace(workspace.dataID)
        guard let task = opened.removeValue(forKey: workspace.id) else { return }
        ready.removeValue(forKey: workspace.id)?.lockAll(event: .person)
        Task {
            if case let .success(logins) = await task.value { logins.lockAll(event: .person) }
        }
    }

    /// The automatic lock time changed in the Settings window: it is kept
    /// as the local preference, and every open workspace's logins use it
    /// at once. `set_auto_lock_minutes` never waits, so the main thread may
    /// call it.
    func setAutoLockMinutes(_ minutes: UInt32) {
        LocalDefaults.store.set(Int(minutes), forKey: Self.autoLockKey)
        for logins in ready.values { try? logins.setAutoLockMinutes(minutes: minutes) }
        DebugBridge.log("logins auto lock minutes=\(minutes)")
    }

    /// The `bw` program changed in the Settings window: kept as the local
    /// preference, and every open workspace's logins use it for their next
    /// Vaultwarden unlock.
    func setBwProgram(_ program: String?) async {
        if let program { LocalDefaults.store.set(program, forKey: Self.bwProgramKey) } else {
            LocalDefaults.store.removeObject(forKey: Self.bwProgramKey)
        }
        for task in opened.values {
            if case let .success(logins) = await task.value { await offMain { logins.setBwProgram(program: program) } }
        }
    }

    /// Locks every vault of every workspace and clears typed passwords.
    /// `lockAll` never waits for a helper, so the main thread may call it.
    func lockAll(_ event: LockEvent) {
        DebugBridge.log("logins lock event=\(event)")
        for logins in ready.values { logins.lockAll(event: event) }
        // HTTP logins of web tabs go too, typed ones as typed passwords do
        // (ADR 0004).
        WebLogins.memory.lock()
        // After a logout the password is required: the quick unlock items
        // go (ADR 0004, *After each kind of lock*). The other locks keep
        // them, within their 24 hours.
        if event == .loggedOut { QuickUnlockHub.shared.quit() }
    }

    private func tick() {
        var locked = false
        for logins in ready.values where logins.tick() { locked = true }
        // A vault locked after its idle time: logins from vaults that web
        // tabs keep for HTTP authentication go with it.
        if locked { WebLogins.memory.vaultsLocked() }
    }
}

/// Runs a worker-only call of `Logins` off the main thread.
func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await Task.detached(priority: .userInitiated) { work() }.value
}
