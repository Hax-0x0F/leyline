import Foundation
import LeylineKit
import LocalAuthentication
import Security

// The system side of quick unlock (ADR 0004, decided on 2026-12-03): the
// Keychain items and Touch ID. The rules are in LeylineKit's `QuickUnlock`,
// which the tests check with fakes; nothing here runs in a test.
//
// Apple's pages, read on 2026-12-04 in their JSON form:
// - TN3137 "On Mac keychain APIs and implementations": protecting an item
//   with biometrics needs the data protection keychain, and "macOS builds
//   the list of data protection keychain access groups available to your
//   program from its code signing entitlements. ... These entitlements must
//   be authorized by a provisioning profile." So only a build signed with a
//   profile can keep an item (run.sh, LEYLINE_PROVISIONING_PROFILE).
// - "Sharing access to keychain items among a collection of apps": without
//   `keychain-access-groups`, "the app ID is the default" access group, so
//   `com.apple.application-identifier` alone is enough.
// - `SecAccessControlCreateFlags.biometryCurrentSet`: "The item is
//   invalidated if fingers are added or removed for Touch ID."
// - "Accessing keychain items with Face ID or Touch ID":
//   `touchIDAuthenticationAllowableReuseDuration` lets a recent Mac unlock
//   count; Leyline keeps it at 0, so every read asks for a finger.

/// The quick unlock items in the data protection keychain: one generic
/// password for each vault, named by the core's item key. Only the vault's
/// own password, as typed; never logged.
final class QuickUnlockKeychain: QuickUnlockItems, @unchecked Sendable {
    /// The service of every quick unlock item. The app's default access
    /// group already keeps them apart from other apps' items.
    static let service = "Leyline quick unlock"

    init() {
        #if DEBUG
        // Tests never use the person's Keychain (as for KeychainLocalState).
        precondition(!TestRun.isActive, "A test reached the quick unlock Keychain: tests use a fake QuickUnlockItems")
        precondition(!UITestLaunch.isActive, "A GUI loop reached the quick unlock Keychain: it needs --logins-state")
        #endif
    }

    private func query(_ key: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let key { query[kSecAttrAccount as String] = key }
        return query
    }

    func write(key: String, password: Data) -> QuickUnlockWrite {
        var error: Unmanaged<CFError>?
        // Only enrolled fingers, with no passcode, user presence or
        // companion fallback; only while the Mac has a password, on this
        // Mac only, never synchronised (ADR 0004).
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                           .biometryCurrentSet, &error) else {
            let text = error.map { CFErrorCopyDescription($0.takeRetainedValue()) as String } ?? "access control"
            return .failed(text)
        }
        // Updating an item that Touch ID protects would ask for a finger;
        // a new item does not.
        delete(key: key)
        var add = query(key)
        add[kSecAttrAccessControl as String] = access
        add[kSecAttrSynchronizable as String] = false
        add[kSecAttrLabel as String] = "Leyline quick unlock"
        add[kSecValueData as String] = password
        let status = SecItemAdd(add as CFDictionary, nil)
        return status == errSecSuccess ? .written : .failed(Self.describe(status))
    }

    func read(key: String, reason: String) -> QuickUnlockRead {
        let context = LAContext()
        context.localizedReason = reason
        // No password button in the system's prompt: Leyline's own field is
        // the way to type the password.
        context.localizedFallbackTitle = ""
        context.touchIDAuthenticationAllowableReuseDuration = 0
        var read = query(key)
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        read[kSecUseAuthenticationContext as String] = context
        var item: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else { return .failed("no data") }
            return .password(data)
        case errSecUserCanceled:
            return .cancelled
        case errSecItemNotFound:
            // Written in this run and gone now: macOS invalidated it
            // because fingers changed, or it was deleted outside Leyline.
            return .invalidated
        default:
            return .failed(Self.describe(status))
        }
    }

    func delete(key: String) {
        SecItemDelete(query(key) as CFDictionary)
    }

    func deleteAll() {
        SecItemDelete(query(nil) as CFDictionary)
    }

    /// The enrolment records: a service of their own, so the deletion at
    /// start leaves them. No access control beyond the app's access group:
    /// they hold no secret, and Leyline reads them without Touch ID.
    static let enrolmentService = "Leyline quick unlock enrolment"

    private func enrolmentQuery(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.enrolmentService,
            kSecAttrAccount as String: key,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    func enrolment(key: String) -> Data? {
        var read = enrolmentQuery(key)
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(read as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    func saveEnrolment(key: String, state: Data) -> Bool {
        deleteEnrolment(key: key)
        var add = enrolmentQuery(key)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        add[kSecAttrSynchronizable as String] = false
        add[kSecAttrLabel as String] = "Leyline quick unlock enrolment"
        add[kSecValueData as String] = state
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    func deleteEnrolment(key: String) {
        SecItemDelete(enrolmentQuery(key) as CFDictionary)
    }

    private static func describe(_ status: OSStatus) -> String {
        (SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)"
    }
}

/// Touch ID through LocalAuthentication, with no password fallback.
struct SystemBiometrics: Biometrics {
    init() {
        #if DEBUG
        precondition(!TestRun.isActive, "A test reached LocalAuthentication: tests use a fake Biometrics")
        precondition(!UITestLaunch.isActive, "A GUI loop reached LocalAuthentication: it needs --logins-state")
        #endif
    }

    func availability() -> BiometryAvailability {
        let context = LAContext()
        var error: NSError?
        let usable = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        // `biometryType` is set by `canEvaluatePolicy`, whatever it returns.
        guard context.biometryType == .touchID else { return .none }
        return usable ? .available : .unavailableNow
    }

    /// `LAContext.domainState.biometry.stateHash` (macOS 15 and later):
    /// "If biometric database was modified (fingers, faces were removed or
    /// added), stateHash data will change" (Apple, read on 2026-12-04).
    /// `evaluatedPolicyDomainState` is deprecated since macOS 15.
    func enrolledState() -> Data? {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else { return nil }
        return context.domainState.biometry.stateHash
    }

    func confirm(reason: String) async -> Bool {
        let context = LAContext()
        context.localizedFallbackTitle = ""
        context.touchIDAuthenticationAllowableReuseDuration = 0
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
        } catch {
            return false
        }
    }
}

/// Whether this build can keep a quick unlock item: it is signed with an
/// application identifier, which only a provisioning profile authorises.
/// Ad hoc builds and CI have none.
enum BuildSigning {
    static let hasApplicationIdentifier: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(task, "com.apple.application-identifier" as CFString, nil)
        return (value as? String)?.isEmpty == false
    }()
}

/// The app's quick unlock for this run.
@MainActor
enum QuickUnlockHub {
    static let shared: QuickUnlock = {
        #if DEBUG
        // The Swift tests and Debug launches with synthetic local state never
        // reach the Keychain or Touch ID: quick unlock is off there. A GUI
        // loop's launch without --logins-state ends here, at the start.
        UITestLaunch.stopIfRefused()
        if TestRun.isActive || SSHLocal.launchValue("--logins-state") != nil {
            return QuickUnlock(items: NoQuickUnlockItems(), biometrics: NoBiometrics(),
                               choices: MemoryQuickUnlockChoices(), clock: ContinuousClockSeconds(), signed: false)
        }
        #endif
        return QuickUnlock(items: QuickUnlockKeychain(), biometrics: SystemBiometrics(),
                           choices: DefaultsQuickUnlockChoices(defaults: LocalDefaults.store), clock: ContinuousClockSeconds(),
                           signed: BuildSigning.hasApplicationIdentifier)
    }()
}

#if DEBUG
/// No items: what tests and synthetic Debug launches use.
final class NoQuickUnlockItems: QuickUnlockItems, @unchecked Sendable {
    func write(key: String, password: Data) -> QuickUnlockWrite { .failed("not in this run") }
    func read(key: String, reason: String) -> QuickUnlockRead { .failed("not in this run") }
    func delete(key: String) {}
    func deleteAll() {}
    func enrolment(key: String) -> Data? { nil }
    func saveEnrolment(key: String, state: Data) -> Bool { false }
    func deleteEnrolment(key: String) {}
}

/// No Touch ID: the settings show nothing.
struct NoBiometrics: Biometrics {
    func availability() -> BiometryAvailability { .none }
    func confirm(reason: String) async -> Bool { false }
    func enrolledState() -> Data? { nil }
}

final class MemoryQuickUnlockChoices: QuickUnlockChoices {
    var enabled: Set<String> = []
}
#endif
