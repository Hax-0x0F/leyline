import AppKit
import Testing
@testable import LeylineTerminal

@Suite @MainActor struct TerminalStyleTests {
    private func colors(_ n: UInt8) -> TerminalColors {
        TerminalColors(ansi: (0..<16).map { TerminalRGB(n, $0, 0) }, background: TerminalRGB(n, n, n),
                       foreground: TerminalRGB(1, 2, 3), cursor: TerminalRGB(4, 5, 6), selection: TerminalRGB(7, 8, 9))
    }

    private func style(_ theme: TerminalTheme, size: CGFloat = 13, font: String = TerminalFont.systemName) -> TerminalStyle {
        TerminalStyle(light: colors(200), dark: colors(20), theme: theme, fontName: font, fontSize: size)
    }

    @Test func hexColours() {
        #expect(TerminalRGB(hex: "#1D1d1f") == TerminalRGB(0x1D, 0x1D, 0x1F))
        #expect(TerminalRGB(0, 15, 255).hex == "#000fff")
        #expect(TerminalRGB(hex: "1d1d1f") == nil)
        #expect(TerminalRGB(hex: "#1d1d1") == nil)
    }

    @Test func aPaletteBecomesTheSixteenColours() {
        let engine = TerminalEngine(cols: 20, rows: 3)
        engine.setColors(colors(200))
        #expect(engine.paletteColor(0) == TerminalRGB(200, 0, 0))
        #expect(engine.paletteColor(15) == TerminalRGB(200, 15, 0))
        let builtIn = engine.paletteColor(196)
        engine.setColors(colors(20))
        #expect(engine.paletteColor(1) == TerminalRGB(20, 1, 0))
        #expect(engine.paletteColor(196) == builtIn)
    }

    @Test func themeAndAppearanceChooseThePalette() {
        let view = TerminalView(engine: TerminalEngine(cols: 20, rows: 3))
        let note = NSView()
        view.overlay = note
        view.style = style(.system)
        view.appearance = NSAppearance(named: .darkAqua)
        #expect(view.shownColors == colors(20))
        view.appearance = NSAppearance(named: .aqua)
        #expect(view.shownColors == colors(200))
        #expect(note.appearance == nil)
        view.style = style(.dark)
        #expect(view.shownColors == colors(20))
        #expect(note.appearance?.name == .darkAqua)
    }

    @Test func aLargerSizeGivesFewerCells() {
        let view = TerminalView(engine: TerminalEngine(cols: 80, rows: 24))
        view.setFrameSize(NSSize(width: 800, height: 400))
        var reported: (Int, Int)?
        view.onResize = { reported = ($0, $1) }
        let before = view.gridSize
        view.style = style(.system, size: 24)
        #expect(view.gridSize.cols < before.cols && view.gridSize.rows < before.rows)
        #expect(view.engine.cols == view.gridSize.cols)
        #expect(reported?.0 == view.gridSize.cols)
    }

    @Test func aMissingFontFallsBack() {
        #expect(TerminalFont.families().first == TerminalFont.systemName)
        let fallback = TerminalFont.resolve("No Such Font", size: 13)
        #expect(fallback.regular == NSFont.monospacedSystemFont(ofSize: 13, weight: .regular))
        #expect(TerminalFont.resolve("Menlo", size: 13).regular.familyName == "Menlo")
        #expect(TerminalFont.resolve("Helvetica", size: 13).regular == fallback.regular)
    }
}
