import Testing
@testable import LeylineTerminal

/// The terminal fed with synthetic output, as a server would send it.
@Suite struct TerminalEngineTests {
    @Test func polishAndWideText() {
        let e = TerminalEngine(cols: 40, rows: 5)
        e.feed(Array("zażółć gęślą jaźń\r\n日本語 e\u{301}\r\n".utf8))
        let lines = e.screenText().components(separatedBy: "\n")
        #expect(lines[0] == "zażółć gęślą jaźń")
        #expect(lines[1].hasPrefix("日本語 e\u{301}") || lines[1].hasPrefix("日本語 é"))
    }

    @Test func outputSplitInsideACharacter() {
        let e = TerminalEngine(cols: 20, rows: 3)
        let bytes = Array("ąę".utf8)
        e.feed(Array(bytes[0..<1]))
        e.feed(Array(bytes[1...]))
        #expect(e.screenText().hasPrefix("ąę"))
    }

    @Test func largeOutputIsParsedInPieces() {
        let e = TerminalEngine(cols: 80, rows: 24)
        let line = Array(String(repeating: "x", count: 79).utf8) + [13, 10]
        var big: [UInt8] = []
        for _ in 0..<2000 { big += line }
        big += Array("end".utf8)
        e.feed(big)
        #expect(e.screenText().contains("end"))
        #expect(big.count > TerminalEngine.pieceSize * 10)
    }

    @Test func resizeReflows() {
        let e = TerminalEngine(cols: 10, rows: 4)
        e.feed(Array("0123456789abcdef".utf8))
        e.resize(cols: 20, rows: 4)
        #expect(e.cols == 20)
        #expect(e.screenText().components(separatedBy: "\n")[0] == "0123456789abcdef")
        e.resize(cols: 8, rows: 6)
        #expect(e.rows == 6)
    }

    @Test func clipboardIsRefusedAndRepliesGoToTheServer() {
        let e = TerminalEngine(cols: 20, rows: 3)
        var replies: [[UInt8]] = []
        e.onReply = { replies.append($0) }
        // OSC 52 write and read, then a cursor position query.
        e.feed(Array("\u{1b}]52;c;c3ludGhldGlj\u{07}\u{1b}]52;c;?\u{07}\u{1b}[6n".utf8))
        #expect(e.clipboardWrites == 1)
        #expect(e.clipboardReads == 1)
        let text = replies.map { String(decoding: $0, as: UTF8.self) }.joined()
        #expect(text.contains("\u{1b}[1;1R"))
        #expect(!text.contains("c3ludGhldGlj"))
    }

    @Test func pasteIsBracketedOnlyWhenAsked() {
        let e = TerminalEngine(cols: 20, rows: 3)
        #expect(e.pasteBytes("ls") == Array("ls".utf8))
        e.feed(Array("\u{1b}[?2004h".utf8))
        let bracketed = String(decoding: e.pasteBytes("ls"), as: UTF8.self)
        #expect(bracketed == "\u{1b}[200~ls\u{1b}[201~")
    }

    @Test func version() {
        #expect(TerminalEngine.version.hasPrefix("1.0.2"))
    }
}
