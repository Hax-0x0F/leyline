import Foundation
import LeylineFFI
import LeylineKit
import Testing

/// The rules of quick unlock (ADR 0004, decided on 2026-12-03), with a
/// store in memory and fake Touch ID: no test calls `SecItem*` or
/// LocalAuthentication.
@MainActor @Suite struct QuickUnlockTests {
    final class Items: QuickUnlockItems, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String: Data] = [:]
        private(set) var writes = 0
        private(set) var reads = 0
        private(set) var deletes: [String] = []
        private(set) var deleteAlls = 0
        /// What the next read gives instead of the item.
        var nextRead: QuickUnlockRead?

        func write(key: String, password: Data) -> QuickUnlockWrite {
            lock.withLock { writes += 1; stored[key] = password }
            return .written
        }

        func read(key: String, reason: String) -> QuickUnlockRead {
            lock.withLock {
                reads += 1
                if let next = nextRead { nextRead = nil; return next }
                return stored[key].map { .password($0) } ?? .invalidated
            }
        }

        func delete(key: String) { lock.withLock { deletes.append(key); stored[key] = nil } }
        func deleteAll() { lock.withLock { deleteAlls += 1; stored = [:] } }
        private var enrolments: [String: Data] = [:]
        var keepsEnrolments = true
        func enrolment(key: String) -> Data? { lock.withLock { enrolments[key] } }
        func saveEnrolment(key: String, state: Data) -> Bool {
            lock.withLock { if keepsEnrolments { enrolments[key] = state }; return keepsEnrolments }
        }
        func deleteEnrolment(key: String) { lock.withLock { enrolments[key] = nil } }
        func has(_ key: String) -> Bool { lock.withLock { stored[key] != nil } }
        func put(_ key: String) { lock.withLock { stored[key] = Data("left-behind".utf8) } }
    }

    final class Touch: Biometrics, @unchecked Sendable {
        var state: BiometryAvailability = .available
        var passes = true
        var asked = 0
        /// The fingers enrolled now.
        var enrolled: Data? = Data("fingers-1".utf8)
        func enrolledState() -> Data? { enrolled }
        func availability() -> BiometryAvailability { state }
        func confirm(reason: String) async -> Bool { asked += 1; return passes }
    }

    final class Choices: QuickUnlockChoices {
        var enabled: Set<String> = []
    }

    final class Clock: QuickUnlockClock, @unchecked Sendable {
        var seconds: TimeInterval = 1_000
        func now() -> TimeInterval { seconds }
    }

    /// What the core got.
    final class Core: @unchecked Sendable {
        var answer: Result<Void, UnlockFailure> = .success(())
        var got: [Data] = []
        func unlock(_ password: Data) -> Result<Void, UnlockFailure> { got.append(password); return answer }
    }

    let key = String(repeating: "a", count: 64)
    let typed = Data("synthetic-vault-password".utf8)
    let items = Items()
    let touch = Touch()
    let choices = Choices()
    let clock = Clock()
    let core = Core()

    func engine(signed: Bool = true) -> QuickUnlock {
        QuickUnlock(items: items, biometrics: touch, choices: choices, clock: clock, signed: signed)
    }

    func click(_ quick: QuickUnlock) async -> QuickUnlock.Outcome {
        let core = core
        return await quick.unlock(key, reason: "unlock", with: { core.unlock($0) })
    }

    /// On, as turning it on leaves it: the choice and the fingers enrolled.
    func enable() {
        choices.enabled = [key]
        _ = items.saveEnrolment(key: key, state: touch.enrolled ?? Data())
    }

    /// On, then one typed unlock in this run: the item is written.
    func ready() async -> QuickUnlock {
        let quick = engine()
        quick.start()
        enable()
        #expect(await quick.typedUnlock(key, password: typed) == .stored)
        return quick
    }

    @Test func itemsAreDeletedAtStartAndWhenTheAppQuits() async {
        items.put(key)
        enable()
        let quick = engine()
        quick.start()
        // Left behind by a crash: never offered, and deleted.
        #expect(quick.offer(key) == .password)
        _ = await quick.typedUnlock(nil, password: typed)
        #expect(await quick.typedUnlock(key, password: typed) == .stored)
        #expect(items.deleteAlls == 1)
        #expect(quick.offer(key) == .touchID)
        quick.quit()
        #expect(items.deleteAlls == 2)
        #expect(!items.has(key))
        #expect(quick.offer(key) == .password, "after a quit or logout, the password")
        #expect(await quick.typedUnlock(key, password: typed) == .nothing, "nothing is written after it")
        #expect(!items.has(key))
    }

    @Test func anItemIsWrittenOnlyAfterATypedUnlockInThisRun() async {
        let quick = engine()
        quick.start()
        enable()
        #expect(quick.offer(key) == .password, "the first unlock of each run takes the password")
        #expect(items.writes == 0)
        #expect(await quick.typedUnlock(key, password: typed) == .stored)
        #expect(items.writes == 1)
        #expect(quick.offer(key) == .touchID)
        // Off: a typed unlock writes nothing.
        let other = String(repeating: "b", count: 64)
        #expect(await quick.typedUnlock(other, password: typed) == .nothing)
        #expect(!items.has(other))
    }

    @Test func aTypedUnlockNeverWritesOverAnItem() async {
        let quick = await ready()
        #expect(await quick.typedUnlock(key, password: Data("another".utf8)) == .nothing)
        #expect(items.writes == 1, "fingers enrolled since are never bound silently")
    }

    @Test func theTouchIDPromptComesOnlyFromAClick() async {
        let quick = await ready()
        // Offering, typed unlocks, turning on and the 24 hours read nothing.
        _ = quick.offer(key)
        _ = await quick.typedUnlock(key, password: typed)
        _ = quick.isReady(key)
        #expect(items.reads == 0)
        #expect(touch.asked == 0)
        #expect(await click(quick) == .unlocked)
        #expect(items.reads == 1)
        #expect(core.got == [typed], "the core gets the password as typed")
    }

    @Test func twentyFourHoursAfterTheLastTypedUnlockThePasswordIsRequired() async {
        let quick = await ready()
        clock.seconds += QuickUnlock.limit - 1
        #expect(quick.offer(key) == .touchID)
        // A quick unlock does not extend it.
        #expect(await click(quick) == .unlocked)
        clock.seconds += 1
        #expect(quick.offer(key) == .password)
        #expect(await click(quick) == .typePassword(.notOffered))
        #expect(items.reads == 1)
        // The item is deleted, before the next typed unlock writes again.
        #expect(await quick.typedUnlock(key, password: typed) == .stored)
        #expect(items.deletes == [key])
        #expect(items.has(key))
        #expect(quick.offer(key) == .touchID)
    }

    @Test func aTypedUnlockStartsTheTwentyFourHoursAgain() async {
        let quick = await ready()
        clock.seconds += QuickUnlock.limit - 10
        _ = await quick.typedUnlock(key, password: typed)
        clock.seconds += 100
        #expect(quick.offer(key) == .touchID)
    }

    @Test func whenTouchIDIsNotAvailableTheItemStays() async {
        let quick = await ready()
        touch.state = .unavailableNow
        #expect(quick.offer(key) == .password)
        #expect(await click(quick) == .typePassword(.notOffered))
        #expect(items.has(key) && items.deletes.isEmpty)
        touch.state = .available
        #expect(quick.offer(key) == .touchID)
    }

    @Test func changedFingersDeleteTheItemTurnItOffAndOfferItAgain() async {
        let quick = await ready()
        items.nextRead = .invalidated
        #expect(await click(quick) == .typePassword(.invalidated))
        #expect(!quick.isOn(key))
        #expect(items.deletes == [key])
        #expect(core.got.isEmpty)
        #expect(quick.offer(key) == .password)
        // The next typed unlock offers to turn it on again, and writes
        // nothing by itself.
        #expect(await quick.typedUnlock(key, password: typed) == .offerToTurnOnAgain)
        #expect(items.writes == 1)
        // Turning it on again takes Touch ID with the fingers enrolled now.
        touch.passes = false
        #expect(await quick.turnOnAgain(key, password: typed, reason: "on") == .nothing)
        #expect(!quick.isOn(key))
        touch.passes = true
        _ = await quick.typedUnlock(key, password: typed)
        #expect(await quick.typedUnlock(key, password: typed) == .nothing, "offered once")
    }

    @Test func turningOnAgainWritesTheItemWithTheTypedPassword() async {
        let quick = await ready()
        items.nextRead = .invalidated
        _ = await click(quick)
        #expect(await quick.typedUnlock(key, password: typed) == .offerToTurnOnAgain)
        #expect(await quick.turnOnAgain(key, password: typed, reason: "on") == .stored)
        #expect(quick.isOn(key) && quick.offer(key) == .touchID)
        #expect(touch.asked == 1)
    }

    @Test func declinedOfferLeavesItOff() async {
        let quick = await ready()
        items.nextRead = .invalidated
        _ = await click(quick)
        #expect(await quick.typedUnlock(key, password: typed) == .offerToTurnOnAgain)
        quick.declineTurnOnAgain(key)
        #expect(await quick.typedUnlock(key, password: typed) == .nothing)
        #expect(!quick.isOn(key))
    }

    @Test func aRejectedStoredPasswordIsTriedOnceThenDeleted() async {
        let quick = await ready()
        core.answer = .failure(.WrongPassword)
        #expect(await click(quick) == .typePassword(.rejected))
        #expect(!items.has(key))
        #expect(quick.offer(key) == .password)
        #expect(await click(quick) == .typePassword(.notOffered))
        #expect(core.got.count == 1, "never tried again")
        // Still on: the next typed unlock writes the new password.
        core.answer = .success(())
        #expect(await quick.typedUnlock(key, password: Data("new".utf8)) == .stored)
    }

    @Test func bwThatNeedsALoginTakesTheTypedPasswordAndKeepsTheItem() async {
        let quick = await ready()
        core.answer = .failure(.NeedsTypedPassword)
        #expect(await click(quick) == .typePassword(.needsLogin))
        #expect(items.has(key))
    }

    @Test func aRemappedVaultLosesItsItem() async {
        let quick = await ready()
        core.answer = .failure(.MappingChanged)
        #expect(await click(quick) == .typePassword(.mappingChanged))
        #expect(!items.has(key))
        let again = await ready()
        await again.forget(key)
        #expect(!items.has(key) && !again.isOn(key))
    }

    @Test func otherFailuresKeepTheItem() async {
        let quick = await ready()
        items.nextRead = .cancelled
        #expect(await click(quick) == .typePassword(.cancelled))
        items.nextRead = .failed("synthetic")
        #expect(await click(quick) == .typePassword(.failed("synthetic")))
        core.answer = .failure(.Unavailable)
        #expect(await click(quick) == .typePassword(.core(.Unavailable)))
        #expect(items.has(key) && items.deletes.isEmpty)
        #expect(quick.offer(key) == .touchID)
    }

    @Test func turningOnTakesTouchIDAndTurningOffDeletes() async {
        let quick = engine()
        quick.start()
        touch.passes = false
        #expect(await !quick.turnOn(key, reason: "on"))
        #expect(!quick.isOn(key))
        touch.passes = true
        #expect(await quick.turnOn(key, reason: "on"))
        #expect(quick.isOn(key))
        #expect(items.writes == 0, "written at the next typed unlock")
        _ = await quick.typedUnlock(key, password: typed)
        await quick.turnOff(key)
        #expect(!items.has(key) && !quick.isOn(key) && quick.offer(key) == .password)
        touch.state = .unavailableNow
        #expect(await !quick.turnOn(key, reason: "on"))
    }

    @Test func withoutASignedBuildNothingIsKeptOrOffered() async {
        let quick = engine(signed: false)
        quick.start()
        #expect(quick.support == .notSigned)
        enable()
        #expect(await !quick.turnOn(key, reason: "on"))
        #expect(await quick.typedUnlock(key, password: typed) == .nothing)
        #expect(items.writes == 0)
        #expect(quick.offer(key) == .password)
        touch.state = .none
        #expect(quick.support == .noTouchID)
    }

    @Test func aMacWithoutTouchIDOffersNothing() async {
        touch.state = .none
        let quick = engine()
        quick.start()
        #expect(quick.support == .noTouchID)
        enable()
        #expect(await quick.typedUnlock(key, password: typed) == .nothing)
        #expect(quick.offer(key) == .password)
    }

    @Test func theChoicesAreKeptAsDigestsInTheLocalPreferences() throws {
        let defaults = try #require(UserDefaults(suiteName: "leyline.tests.quick-unlock"))
        defaults.removePersistentDomain(forName: "leyline.tests.quick-unlock")
        let stored = DefaultsQuickUnlockChoices(defaults: defaults)
        #expect(stored.enabled.isEmpty, "off by default")
        stored.enabled = [key]
        #expect(DefaultsQuickUnlockChoices(defaults: defaults).enabled == [key])
        #expect(defaults.stringArray(forKey: DefaultsQuickUnlockChoices.key) == [key])
        defaults.removePersistentDomain(forName: "leyline.tests.quick-unlock")
    }

    @Test func theClockCountsForward() {
        let a = ContinuousClockSeconds().now()
        #expect(ContinuousClockSeconds().now() >= a)
    }

    @Test func turningOnRecordsTheFingersEnrolledThen() async {
        let quick = engine()
        quick.start()
        #expect(await quick.turnOn(key, reason: "on"))
        #expect(items.enrolment(key: key) == touch.enrolled)
        // No finger enrolled, or the record cannot be kept: it stays off.
        let other = String(repeating: "c", count: 64)
        touch.enrolled = nil
        #expect(await !quick.turnOn(other, reason: "on"))
        touch.enrolled = Data("fingers-1".utf8)
        items.keepsEnrolments = false
        #expect(await !quick.turnOn(other, reason: "on"))
        #expect(!quick.isOn(other))
        // Turning it off forgets the record.
        await quick.turnOff(key)
        #expect(items.enrolment(key: key) == nil)
    }

    @Test func fingersChangedBetweenRunsWriteNoItem() async {
        // Turned on in an earlier run.
        let earlier = engine()
        earlier.start()
        #expect(await earlier.turnOn(key, reason: "on"))
        earlier.quit()
        // A finger was added before this run.
        touch.enrolled = Data("fingers-2".utf8)
        let quick = engine()
        quick.start()
        #expect(await quick.typedUnlock(key, password: typed) == .fingersChangedSinceTurnedOn)
        #expect(items.writes == 0, "no item bound to the new fingers")
        #expect(!quick.isOn(key))
        #expect(items.enrolment(key: key) == nil)
        #expect(quick.offer(key) == .password)
        // The same offer as after a change within a run.
        #expect(await quick.turnOnAgain(key, password: typed, reason: "on") == .stored)
        #expect(items.enrolment(key: key) == Data("fingers-2".utf8))
        #expect(quick.offer(key) == .touchID)
    }

    @Test func declinedAfterAChangeBetweenRunsItStaysOff() async {
        enable()
        touch.enrolled = Data("fingers-2".utf8)
        let quick = engine()
        quick.start()
        #expect(await quick.typedUnlock(key, password: typed) == .fingersChangedSinceTurnedOn)
        quick.declineTurnOnAgain(key)
        #expect(await quick.typedUnlock(key, password: typed) == .nothing)
        #expect(items.writes == 0 && !quick.isOn(key))
    }

    @Test func withoutARecordOrWhenTheFingersCannotBeReadNoItemIsWritten() async {
        // On without a record, as a choice kept before the record existed.
        choices.enabled = [key]
        let quick = engine()
        quick.start()
        #expect(await quick.typedUnlock(key, password: typed) == .fingersChangedSinceTurnedOn)
        #expect(items.writes == 0)
        // Fingers that cannot be read now: nothing is written, it stays on.
        enable()
        touch.enrolled = nil
        let again = engine()
        again.start()
        #expect(await again.typedUnlock(key, password: typed) == .nothing)
        #expect(items.writes == 0 && again.isOn(key))
    }

    @Test func theRecordOutlivesTheDeletionAtStart() async {
        enable()
        let quick = engine()
        quick.start()
        quick.quit()
        #expect(items.enrolment(key: key) != nil)
    }
}
