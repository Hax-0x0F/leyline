import AppKit
import LeylineFFI
import LeylineTerminal
import Testing
@testable import Leyline

/// The terminal's stored settings.
@MainActor
@Suite struct TerminalSettingsStoreTests {
    private func defaults() -> UserDefaults {
        let name = "leyline.tests.terminal-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func startsWithTheCoresDefaultsAndStoresNothing() {
        let defaults = defaults()
        let store = TerminalSettingsStore(defaults: defaults)
        #expect(store.look == defaultTerminalLook())
        #expect(store.theme == .system)
        #expect(defaults.data(forKey: TerminalSettingsStore.lookKey) == nil)
    }

    @Test func whatIsChangedIsReadAgain() {
        let defaults = defaults()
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
        let defaults = defaults()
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
        let store = TerminalSettingsStore(defaults: defaults())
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
        let defaults = defaults()
        defaults.set(Data("not json".utf8), forKey: TerminalSettingsStore.lookKey)
        defaults.set("purple", forKey: TerminalSettingsStore.themeKey)
        let store = TerminalSettingsStore(defaults: defaults)
        #expect(store.look == defaultTerminalLook())
        #expect(store.theme == .system)
        #expect(defaults.data(forKey: TerminalSettingsStore.lookKey) == Data("not json".utf8))
    }

    @Test func aChangeReachesAnOpenTerminal() {
        let store = TerminalSettingsStore(defaults: defaults())
        let terminal = TerminalView(engine: TerminalEngine(cols: 20, rows: 3))
        store.attach(terminal, overlay: NSView())
        store.setSize(20)
        #expect(terminal.style?.fontSize == 20)
    }
}
