import AppKit

/// A colour of the terminal, in sRGB.
public struct TerminalRGB: Equatable, Sendable {
    public var r, g, b: UInt8

    public init(_ r: UInt8, _ g: UInt8, _ b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    /// Reads `#rrggbb`, as the core writes it.
    public init?(hex: String) {
        guard hex.count == 7, hex.first == "#", let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        self.init(UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF))
    }

    public var hex: String { String(format: "#%02x%02x%02x", r, g, b) }

    var color: NSColor { NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1) }
}

/// One palette: the 16 ANSI colours, background, foreground, cursor and
/// selection (ADR 0033, section 7).
public struct TerminalColors: Equatable, Sendable {
    public var ansi: [TerminalRGB]
    public var background, foreground, cursor, selection: TerminalRGB

    public init(ansi: [TerminalRGB], background: TerminalRGB, foreground: TerminalRGB, cursor: TerminalRGB,
                selection: TerminalRGB) {
        self.ansi = ansi
        self.background = background
        self.foreground = foreground
        self.cursor = cursor
        self.selection = selection
    }
}

/// Which palette the terminal shows.
public enum TerminalTheme: String, CaseIterable, Sendable {
    case system, light, dark
}

/// How a terminal looks: the palettes for a light and a dark appearance,
/// their Increase Contrast variants, the theme, the font and its size.
public struct TerminalStyle: Equatable, Sendable {
    public var light, dark: TerminalColors
    public var lightContrast, darkContrast: TerminalColors
    public var theme: TerminalTheme
    public var fontName: String
    public var fontSize: CGFloat

    public init(light: TerminalColors, dark: TerminalColors, lightContrast: TerminalColors,
                darkContrast: TerminalColors, theme: TerminalTheme, fontName: String, fontSize: CGFloat) {
        self.light = light
        self.dark = dark
        self.lightContrast = lightContrast
        self.darkContrast = darkContrast
        self.theme = theme
        self.fontName = fontName
        self.fontSize = fontSize
    }
}

/// The monospaced fonts that the terminal offers.
public enum TerminalFont {
    /// The default: the system's monospaced font.
    public static let systemName = "SF Mono"

    /// The system's font first, then the installed fixed-pitch families.
    @MainActor
    public static func families() -> [String] {
        let manager = NSFontManager.shared
        let installed = manager.availableFontFamilies.filter { family in
            family != systemName && !family.hasPrefix(".")
                && manager.font(withFamily: family, traits: [], weight: 5, size: 13)?.isFixedPitch == true
        }
        return [systemName] + installed.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The regular and bold fonts of `name`. A font that is missing or not
    /// fixed-pitch gives the system's monospaced font.
    @MainActor
    static func resolve(_ name: String, size: CGFloat) -> (regular: NSFont, bold: NSFont) {
        let manager = NSFontManager.shared
        if name != systemName, let regular = manager.font(withFamily: name, traits: [], weight: 5, size: size),
           regular.isFixedPitch {
            return (regular, manager.convert(regular, toHaveTrait: .boldFontMask))
        }
        return (NSFont.monospacedSystemFont(ofSize: size, weight: .regular),
                NSFont.monospacedSystemFont(ofSize: size, weight: .bold))
    }
}
