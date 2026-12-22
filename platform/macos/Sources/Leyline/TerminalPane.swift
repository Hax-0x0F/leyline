import AppKit
import LeylineFFI
import LeylineTerminal
import SwiftUI

/// The terminal's look on this computer (ADR 0033, section 7): the core's
/// settings as its JSON, and the theme, both in the app's preferences. Never
/// workspace data. A change reaches every open terminal at once.
@MainActor @Observable
final class TerminalSettingsStore {
    static let shared = TerminalSettingsStore()

    static let lookKey = "LeylineTerminalLook"
    static let themeKey = "LeylineTerminalTheme"
    /// The core's range of sizes, in steps of 1 pt.
    static let sizes: ClosedRange<Int> = 8...48

    private(set) var look: TerminalLook
    private(set) var theme: TerminalTheme

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let terminals = NSHashTable<TerminalView>.weakObjects()

    init(defaults: UserDefaults = LocalDefaults.store) {
        self.defaults = defaults
        // Settings that the core refuses give the defaults; the stored bytes
        // stay until the person changes something.
        look = defaults.data(forKey: Self.lookKey).flatMap { try? decodeTerminalLook(bytes: $0) } ?? defaultTerminalLook()
        theme = defaults.string(forKey: Self.themeKey).flatMap(TerminalTheme.init) ?? .system
    }

    /// Styles a new terminal, and keeps it up to date while it exists.
    func attach(_ terminal: TerminalView, overlay: NSView? = nil) {
        terminals.add(terminal)
        terminal.overlay = overlay
        terminal.style = style
    }

    var style: TerminalStyle {
        // The Increase Contrast variants are the core's and are never stored.
        let more = terminalContrastPalettes()
        return TerminalStyle(light: Self.colors(look.light), dark: Self.colors(look.dark),
                             lightContrast: Self.colors(more.light), darkContrast: Self.colors(more.dark),
                             theme: theme, fontName: look.font, fontSize: look.size)
    }

    func setTheme(_ value: TerminalTheme) {
        theme = value
        defaults.set(value.rawValue, forKey: Self.themeKey)
        apply()
    }

    func setFont(_ name: String) {
        var next = look
        next.font = name
        save(next)
    }

    func setSize(_ points: Int) {
        var next = look
        next.size = Double(min(max(points, Self.sizes.lowerBound), Self.sizes.upperBound))
        save(next)
    }

    private func save(_ next: TerminalLook) {
        guard let data = try? encodeTerminalLook(look: next) else { return }
        look = next
        defaults.set(data, forKey: Self.lookKey)
        apply()
    }

    private func apply() {
        let style = style
        for terminal in terminals.allObjects { terminal.style = style }
    }

    private static func colors(_ p: TerminalPalette) -> TerminalColors {
        // The core has checked every colour, so the fallback is never used.
        func rgb(_ hex: String) -> TerminalRGB { TerminalRGB(hex: hex) ?? TerminalRGB(128, 128, 128) }
        return TerminalColors(ansi: p.ansi.map(rgb), background: rgb(p.background), foreground: rgb(p.foreground),
                              cursor: rgb(p.cursor), selection: rgb(p.selection))
    }
}

/// The Terminal pane (HIG, Settings: "Put general, infrequently changed
/// options in custom settings"; Typography: 13 pt is the default size).
struct TerminalPaneView: View {
    let store: TerminalSettingsStore
    private let fonts = TerminalFont.families()

    var body: some View {
        Form {
            Section {
                Picker(LT("Theme"), selection: Binding(get: { store.theme }, set: { store.setTheme($0) })) {
                    Text(LT("Follow System")).tag(TerminalTheme.system)
                    Text(LT("Light")).tag(TerminalTheme.light)
                    Text(LT("Dark")).tag(TerminalTheme.dark)
                }
                .accessibilityIdentifier("settings.terminal.theme")
                // A saved font that is not installed shows as SF Mono, which
                // the terminal then uses.
                Picker(LT("Font"), selection: Binding(
                    get: { fonts.contains(store.look.font) ? store.look.font : TerminalFont.systemName },
                    set: { store.setFont($0) })) {
                    ForEach(fonts, id: \.self) { Text(verbatim: $0).tag($0) }
                }
                .accessibilityIdentifier("settings.terminal.font")
                Stepper(value: Binding(get: { Int(store.look.size) }, set: { store.setSize($0) }),
                        in: TerminalSettingsStore.sizes) {
                    Text(LTf("Size: %lld pt", Int64(store.look.size)))
                }
                .accessibilityValue(String(Int(store.look.size)))
                .accessibilityIdentifier("settings.terminal.size")
            } footer: {
                Text(LT("Kept on this computer only, never in a workspace. A change applies to open terminals at once."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 560, idealWidth: 620, maxWidth: .infinity, minHeight: 240, idealHeight: 640, maxHeight: .infinity)
    }
}
