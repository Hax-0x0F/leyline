import AppKit
import LeylineFFI
import LeylineTerminal
import Testing
@testable import Leyline

/// Preferences in memory only. A suite of its own for each test would leave a
/// file in ~/Library/Preferences: `cfprefsd` writes it even after the domain
/// is removed.
private final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private var values: [String: Any] = [:]

    init() { super.init(suiteName: nil)! }

    override func set(_ value: Any?, forKey defaultName: String) { values[defaultName] = value }
    override func object(forKey defaultName: String) -> Any? { values[defaultName] }
    override func data(forKey defaultName: String) -> Data? { values[defaultName] as? Data }
    override func string(forKey defaultName: String) -> String? { values[defaultName] as? String }
}

/// The terminal's stored settings.
@MainActor
@Suite struct TerminalSettingsStoreTests {
    @Test func startsWithTheCoresDefaultsAndStoresNothing() {
        let defaults = MemoryDefaults()
        let store = TerminalSettingsStore(defaults: defaults)
        #expect(store.look == defaultTerminalLook())
        #expect(store.theme == .system)
        #expect(defaults.data(forKey: TerminalSettingsStore.lookKey) == nil)
    }

    @Test func whatIsChangedIsReadAgain() {
        let defaults = MemoryDefaults()
        let store = TerminalSettingsStore(defaults: defaults)
        store.setTheme(.dark)
        store.setFont("Menlo")
        store.setSize(18)
        let again = TerminalSettingsStore(defaults: defaults)
        #expect(again.theme == .dark)
        #expect(again.look.font == "Menlo")
        #expect(again.look.size == 18)
        #expect(again.style.fontSize == 18)
        #expect(again.style.light.ansi.count == 16)
    }

    @Test func theContrastPalettesAreTheCoresAndAreNotStored() {
        let defaults = MemoryDefaults()
        let store = TerminalSettingsStore(defaults: defaults)
        let more = terminalContrastPalettes()
        #expect(store.style.lightContrast.foreground.hex == more.light.foreground)
        #expect(store.style.darkContrast.background.hex == more.dark.background)
        #expect(store.style.darkContrast.ansi.map(\.hex) == more.dark.ansi)
        store.setSize(14)
        let stored = String(decoding: defaults.data(forKey: TerminalSettingsStore.lookKey) ?? Data(), as: UTF8.self)
        #expect(stored.contains("leyline.terminal/1"))
        #expect(!stored.lowercased().contains("contrast"))
    }

    @Test func theSizeStaysInTheCoresRange() throws {
        let defaults = MemoryDefaults()
        let store = TerminalSettingsStore(defaults: defaults)
        store.setSize(1)
        #expect(store.look.size == Double(TerminalSettingsStore.sizes.lowerBound))
        store.setSize(500)
        #expect(store.look.size == Double(TerminalSettingsStore.sizes.upperBound))
        var look = store.look
        look.size = Double(TerminalSettingsStore.sizes.upperBound + 1)
        #expect(throws: TerminalLookError.self) { try encodeTerminalLook(look: look) }
        look.size = Double(TerminalSettingsStore.sizes.lowerBound - 1)
        #expect(throws: TerminalLookError.self) { try encodeTerminalLook(look: look) }
    }

    @Test func damagedSettingsGiveTheDefaultsAndAreKept() {
        let defaults = MemoryDefaults()
        defaults.set(Data("not json".utf8), forKey: TerminalSettingsStore.lookKey)
        defaults.set("purple", forKey: TerminalSettingsStore.themeKey)
        let store = TerminalSettingsStore(defaults: defaults)
        #expect(store.look == defaultTerminalLook())
        #expect(store.theme == .system)
        #expect(defaults.data(forKey: TerminalSettingsStore.lookKey) == Data("not json".utf8))
    }

    @Test func aChangeReachesAnOpenTerminal() {
        let defaults = MemoryDefaults()
        let store = TerminalSettingsStore(defaults: defaults)
        let terminal = TerminalView(engine: TerminalEngine(cols: 20, rows: 3))
        store.attach(terminal, overlay: NSView())
        store.setSize(20)
        #expect(terminal.style?.fontSize == 20)
    }
}
