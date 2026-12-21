import AppKit
import LeylineKit

/// Styles the Markdown in a text storage as it is typed (issue #95): body
/// text in the system font, headings larger and bold, emphasis, code and
/// links styled, and the markers kept in the text, dimmed.
///
/// It only sets attributes. The characters are never changed, so the file
/// that is saved is byte for byte what the person typed. It restyles the
/// paragraphs an edit touched. Fenced code is the one thing that carries from
/// paragraph to paragraph, so each paragraph keeps the fence state it started
/// and ended with as attributes, and an edit goes on to the next paragraphs
/// only while their stored start state is not the new one.
///
/// Other views can use it on their own text storage (procedures, #98).
/// Fonts come from the system's text styles and colours from semantic
/// colours, so Dark Mode and Increase Contrast follow (HIG, *Typography* and
/// *Dark Mode*).
@MainActor
final class NoteStyler {
    /// Marks the three characters of a checklist box; the value is whether
    /// it is ticked.
    static let checkbox = NSAttributedString.Key("leyline.noteCheckbox")
    /// The fence that is open where a paragraph starts and ends, as
    /// `NoteFence.code`.
    static let fenceStart = NSAttributedString.Key("leyline.noteFenceStart")
    static let fenceEnd = NSAttributedString.Key("leyline.noteFenceEnd")

    /// How many paragraphs were read so far; a test counts them to show
    /// that a keystroke restyles one paragraph, not the note.
    private(set) var paragraphsStyled = 0

    private weak var storage: NSTextStorage?
    nonisolated(unsafe) private var observer: (any NSObjectProtocol)?
    private var styling = false
    /// Whether the person is composing a character (a dead key, an input
    /// method). The text view gives its composition its own attributes, so
    /// the paragraph is styled again when it ends, not while it lasts.
    var isComposing: () -> Bool = { false }

    init(storage: NSTextStorage) {
        self.storage = storage
        observer = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.processed() }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    // MARK: Fonts

    /// Fonts are made once: building one from a descriptor, and looking up a
    /// string, cost more than reading a paragraph.
    private struct Variant: Hashable {
        let font: NSFont
        let bold: Bool
        let italic: Bool
        let monospaced: Bool
    }

    private var variants: [Variant: NSFont] = [:]
    private var headings: [Int: NSFont] = [:]
    private let body = MarkdownText.body
    private let linkTip = LN("Command-click to open")
    private let boxTip = LN("Click to tick or untick")

    private func heading(_ level: Int) -> NSFont {
        if let font = headings[level] { return font }
        let font = MarkdownText.styled(MarkdownText.font(forHeading: level), bold: true)
        headings[level] = font
        return font
    }

    /// `font` with bold or italic added, or as the monospaced font of its
    /// size and weight.
    private func variant(_ font: NSFont, bold: Bool = false, italic: Bool = false, monospaced: Bool = false) -> NSFont {
        let key = Variant(font: font, bold: bold, italic: italic, monospaced: monospaced)
        if let made = variants[key] { return made }
        let made: NSFont
        if monospaced {
            let isBold = font.fontDescriptor.symbolicTraits.contains(.bold)
            // A little smaller: SF Mono at the size of SF Pro looks larger next to it.
            made = .monospacedSystemFont(ofSize: (font.pointSize * 0.9).rounded(), weight: isBold ? .bold : .regular)
        } else {
            made = MarkdownText.styled(font, bold: bold, italic: italic)
        }
        variants[key] = made
        return made
    }

    // MARK: Restyling

    /// Reads the whole text again.
    func restyleAll() {
        guard let storage else { return }
        style(from: 0, through: storage.length)
    }

    /// Styles the paragraphs that `range` touches, after a composition ends.
    func restyleParagraphs(around range: NSRange) {
        guard let storage else { return }
        let text = storage.string as NSString
        guard range.location <= text.length else { return }
        let paragraphs = text.paragraphRange(for: NSRange(location: range.location, length: min(range.length, text.length - range.location)))
        style(from: paragraphs.location, through: paragraphs.upperBound)
    }

    private func processed() {
        guard !styling, !isComposing(), let storage, storage.editedMask.contains(.editedCharacters) else { return }
        let text = storage.string as NSString
        let edited = storage.editedRange
        guard edited.location != NSNotFound, edited.location <= text.length else { return }
        var range = text.paragraphRange(for: NSRange(location: edited.location, length: min(edited.length, text.length - edited.location)))
        // Text that ended in a line break starts a paragraph that the edit
        // made: the rest of a line that was split.
        if edited.length > 0, range.upperBound < text.length {
            let last = text.character(at: min(edited.upperBound, text.length) - 1)
            if last == 10 || last == 13 || last == 0x2029 || last == 0x85 {
                range = NSUnionRange(range, text.paragraphRange(for: NSRange(location: range.upperBound, length: 0)))
            }
        }
        style(from: range.location, through: range.upperBound)
    }

    /// Styles the paragraphs from `start` up to `end`, then goes on while
    /// the next paragraph was styled with another fence state.
    private func style(from start: Int, through end: Int) {
        guard let storage else { return }
        styling = true
        storage.beginEditing()
        defer {
            storage.endEditing()
            styling = false
        }
        let text = storage.string as NSString
        var location = start
        var fence = start == 0 ? nil : Self.fence(storage.attribute(Self.fenceEnd, at: start - 1, effectiveRange: nil) as? Int)
        while location < text.length {
            if location >= end {
                let stored = storage.attribute(Self.fenceStart, at: location, effectiveRange: nil) as? Int
                if stored == NoteFence.code(fence) { break }
            }
            let paragraph = text.paragraphRange(for: NSRange(location: location, length: 0))
            fence = style(paragraph, fence: fence, in: storage, text: text)
            location = paragraph.upperBound
        }
    }

    private static func fence(_ code: Int?) -> NoteFence? {
        guard let code, code > 0 else { return nil }
        return NoteFence(tilde: code & 1 == 1, length: code >> 1)
    }

    /// Styles one paragraph, and returns the fence that is open after it.
    private func style(_ paragraph: NSRange, fence: NoteFence?, in storage: NSTextStorage, text: NSString) -> NoteFence? {
        paragraphsStyled += 1
        var content = paragraph
        while content.length > 0 {
            let c = text.character(at: content.upperBound - 1)
            guard c == 10 || c == 13 || c == 0x2029 || c == 0x85 else { break }
            content.length -= 1
        }
        var units = [UInt16](repeating: 0, count: content.length)
        text.getCharacters(&units, range: content)
        let result = NoteStyle.scan(units, fence: fence)

        let built = NSMutableAttributedString(string: text.substring(with: paragraph), attributes: [
            .font: body,
            .foregroundColor: NSColor.labelColor,
            Self.fenceStart: NoteFence.code(fence),
            Self.fenceEnd: NoteFence.code(result.fence),
        ])
        for span in result.spans { apply(span, to: built) }
        if !storage.attributedSubstring(from: paragraph).isEqual(to: built) {
            built.enumerateAttributes(in: NSRange(location: 0, length: built.length)) { attributes, range, _ in
                storage.setAttributes(attributes, range: NSRange(location: range.location + paragraph.location, length: range.length))
            }
        }
        return result.fence
    }

    private func apply(_ span: NoteStyleSpan, to text: NSMutableAttributedString) {
        let range = span.range
        guard range.length > 0, range.upperBound <= text.length else { return }
        func fonts(_ change: (NSFont) -> NSFont) {
            var runs: [(NSRange, NSFont)] = []
            text.enumerateAttribute(.font, in: range) { value, run, _ in runs.append((run, (value as? NSFont) ?? body)) }
            for (run, font) in runs { text.addAttribute(.font, value: change(font), range: run) }
        }
        switch span.role {
        case let .heading(level):
            text.addAttribute(.font, value: heading(level), range: range)
        case .marker, .destination:
            text.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: range)
        case .strong:
            fonts { variant($0, bold: true) }
        case .emphasis:
            fonts { variant($0, italic: true) }
        case .strikethrough:
            text.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
        case .codeBlock:
            // No fill: one behind each line is as wide as its text, and the
            // page that reads the note shows none.
            fonts { variant($0, monospaced: true) }
        case .code:
            fonts { variant($0, monospaced: true) }
            // tertiary: the quaternary fill is hardly visible on a dark editor.
            text.addAttribute(.backgroundColor, value: NSColor.tertiarySystemFill, range: range)
        case .quote:
            // The text of a quote keeps the label colour: secondary text is
            // below 4.5:1 on a light editor, and this is text people read.
            // The dimmed `>` marker shows the quote.
            break
        case .link:
            text.addAttributes([
                .foregroundColor: NSColor.linkColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
                .toolTip: linkTip,
            ], range: range)
        case let .checkbox(checked):
            text.addAttributes([
                .foregroundColor: checked ? NSColor.labelColor : NSColor.secondaryLabelColor,
                Self.checkbox: checked,
                .toolTip: boxTip,
            ], range: range)
        }
    }
}
