import AppKit
import LeylineFFI
import LeylineKit

/// A link inside Leyline, such as a resource that a procedure names. Links
/// from a note's text are `URL`s and never this type.
final class InternalLink: NSObject {
    let file: String
    init(file: String) { self.file = file }
}

/// A link in a note that Leyline opens itself: an object or another note.
/// It is the number of the core's link in `LinkedMarkdown.links`, never a
/// URL, so a click can only ever open something inside Leyline.
final class NoteLinkRef: NSObject {
    let index: Int
    init(index: Int) { self.index = index }
}

/// An attributed string that is built off the main thread and handed to it.
struct BuiltText: @unchecked Sendable {
    let text: NSAttributedString
    let truncated: Bool
    /// The note's links as the core resolved them, which a `NoteLinkRef` names.
    var links: [NoteLink] = []
}

/// Markdown blocks as one attributed string for a reading tab's text view.
/// Inline text comes from `Inline.runs`, so it is made safe after entities are
/// decoded, links that Leyline never opens are plain text, and a link whose
/// text looks like another address shows its destination.
enum MarkdownText {
    /// About 70 characters of body text per line.
    static let readingWidth: CGFloat = 640
    static let indentStep: CGFloat = 24

    static var body: NSFont { .preferredFont(forTextStyle: .body) }

    static func font(forHeading level: Int) -> NSFont {
        switch level {
        case 1: .preferredFont(forTextStyle: .title1)
        case 2: .preferredFont(forTextStyle: .title2)
        case 3: .preferredFont(forTextStyle: .title3)
        default: .preferredFont(forTextStyle: .headline)
        }
    }

    /// A font with bold or italic added. NSFontDescriptor is safe off the
    /// main thread; NSFontManager is not documented to be.
    static func styled(_ font: NSFont, bold: Bool = false, italic: Bool = false) -> NSFont {
        guard bold || italic else { return font }
        var traits = font.fontDescriptor.symbolicTraits
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        return NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: font.pointSize) ?? font
    }

    static func paragraph(indent: CGFloat, first: CGFloat? = nil, before: CGFloat = 0, after: CGFloat = 8, tabs: [CGFloat] = []) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.headIndent = indent
        p.firstLineHeadIndent = first ?? indent
        p.paragraphSpacingBefore = before
        p.paragraphSpacing = after
        p.tabStops = tabs.map { NSTextTab(textAlignment: .left, location: $0) }
        p.defaultTabInterval = indentStep
        return p
    }

    /// Inline Markdown with a base font and colour. With `linked`, an object
    /// or note link is a `NoteLinkRef`, and a link that needs a fix says so in
    /// words after its text, so colour is never the only sign.
    static func inline(_ markdown: String, font: NSFont, color: NSColor = .labelColor, paragraph: NSParagraphStyle, linked: LinkedMarkdown? = nil) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let runs = Inline.runs(markdown, linked: linked)
        for (position, run) in runs.enumerated() {
            var f = font
            if run.code { f = .monospacedSystemFont(ofSize: font.pointSize * 0.95, weight: .regular) }
            f = styled(f, bold: run.strong, italic: run.emphasis)
            var attributes: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: color, .paragraphStyle: paragraph]
            if run.strikethrough { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            var mark = LinkMark.plain
            if let n = run.noteLink, let linked {
                let link = linked.links[n]
                mark = LinkMark(link)
                attributes[.link] = NoteLinkRef(index: n)
                attributes[.toolTip] = NoteLinkText.tooltip(link)
                if mark == .broken { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            } else if let url = run.link {
                attributes[.link] = url
                attributes[.toolTip] = url.absoluteString
            } else if let blocked = run.blockedLink {
                attributes[.toolTip] = Lf("Leyline does not open this kind of link: %@", SafeText.line(blocked.absoluteString))
            }
            out.append(NSAttributedString(string: run.text, attributes: attributes))
            if run.showsDestination, let url = run.link {
                out.append(NSAttributedString(string: " (\(SafeText.line(url.absoluteString)))", attributes: [
                    .font: font, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph,
                ]))
            }
            if mark != .plain, runs.indices.contains(position + 1) == false || runs[position + 1].noteLink != run.noteLink {
                out.append(NSAttributedString(string: " (" + NoteLinkText.markWords(mark) + ")", attributes: [
                    .font: font, .foregroundColor: mark == .broken ? NSColor.systemRed : NSColor.systemOrange, .paragraphStyle: paragraph,
                ]))
            }
        }
        return out
    }

    static func plain(_ text: String, font: NSFont, color: NSColor = .labelColor, paragraph: NSParagraphStyle) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    }

    /// A horizontal line as wide as the reading column.
    static func rule(paragraph: NSParagraphStyle) -> NSAttributedString {
        let image = NSImage(size: NSSize(width: readingWidth, height: 9), flipped: false) { rect in
            NSColor.separatorColor.setFill()
            NSRect(x: 0, y: 4, width: rect.width, height: 1).fill()
            return true
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        let s = NSMutableAttributedString(attachment: attachment)
        s.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: s.length))
        s.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: paragraph]))
        return s
    }

    static func append(_ blocks: [MarkdownBlock], to out: NSMutableAttributedString, level: Int = 0, color: NSColor = .labelColor, linked: LinkedMarkdown? = nil) {
        let indent = CGFloat(level) * indentStep
        for block in blocks {
            switch block {
            case let .heading(lvl, text):
                let p = paragraph(indent: indent, before: lvl <= 2 ? 14 : 8, after: 6)
                out.append(inline(text, font: font(forHeading: lvl), color: color, paragraph: p, linked: linked))
                out.append(plain("\n", font: body, paragraph: p))
            case let .paragraph(text):
                let p = paragraph(indent: indent)
                out.append(inline(text, font: body, color: color, paragraph: p, linked: linked))
                out.append(plain("\n", font: body, paragraph: p))
            case let .code(_, text):
                let p = paragraph(indent: indent + 16, after: 8)
                let mono = NSFont.monospacedSystemFont(ofSize: body.pointSize * 0.95, weight: .regular)
                out.append(plain(text + "\n", font: mono, color: color, paragraph: p))
            case let .quote(inner):
                append(inner, to: out, level: level + 1, color: .secondaryLabelColor, linked: linked)
            case let .list(ordered, start, items):
                let content = indent + indentStep
                for (i, item) in items.enumerated() {
                    let marker: String
                    if let checked = item.checked {
                        marker = checked ? "☑" : "☐"
                    } else {
                        marker = ordered ? "\(start + i)." : "•"
                    }
                    let p = paragraph(indent: content, first: indent, after: 4, tabs: [content])
                    out.append(plain(marker + "\t", font: body, color: .secondaryLabelColor, paragraph: p))
                    if case let .paragraph(first)? = item.blocks.first {
                        out.append(inline(first, font: body, color: color, paragraph: p, linked: linked))
                        out.append(plain("\n", font: body, paragraph: p))
                        append(Array(item.blocks.dropFirst()), to: out, level: level + 1, color: color, linked: linked)
                    } else {
                        out.append(plain("\n", font: body, paragraph: p))
                        append(item.blocks, to: out, level: level + 1, color: color, linked: linked)
                    }
                }
            case let .table(header, rows):
                // A text table, so that a long cell wraps inside its own
                // column (issue #111).
                let bold = styled(body, bold: true)
                let table = NSTextTable()
                table.numberOfColumns = header.count
                table.layoutAlgorithm = .automaticLayoutAlgorithm
                table.collapsesBorders = true
                table.hidesEmptyCells = false
                let all = [header] + rows
                // Each column's share follows its widest cell, so a column
                // of long text gets the room that short ones do not need.
                var widest = [CGFloat](repeating: 24, count: header.count)
                for row in all {
                    for (c, cell) in row.prefix(header.count).enumerated() {
                        let width = (String(cell.prefix(200)) as NSString).size(withAttributes: [.font: bold]).width
                        widest[c] = max(widest[c], min(width, 360) + 24)
                    }
                }
                let total = max(widest.reduce(0, +), 1)
                for (r, row) in all.enumerated() {
                    for c in 0..<header.count {
                        let block = NSTextTableBlock(table: table, startingRow: r, rowSpan: 1, startingColumn: c, columnSpan: 1)
                        block.setContentWidth(min(100, widest[c] / max(total, readingWidth) * 100), type: .percentageValueType)
                        block.setWidth(c == 0 ? 0 : 10, type: .absoluteValueType, for: .padding, edge: .minX)
                        block.setWidth(10, type: .absoluteValueType, for: .padding, edge: .maxX)
                        block.setWidth(3, type: .absoluteValueType, for: .padding, edge: .minY)
                        block.setWidth(3, type: .absoluteValueType, for: .padding, edge: .maxY)
                        if r < all.count - 1 {
                            block.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                            block.setBorderColor(.separatorColor, for: .maxY)
                        }
                        let p = NSMutableParagraphStyle()
                        p.textBlocks = [block]
                        p.headIndent = indent
                        p.firstLineHeadIndent = indent
                        p.paragraphSpacing = r == all.count - 1 ? 8 : 0
                        let cell = c < row.count ? row[c] : ""
                        out.append(inline(cell, font: r == 0 ? bold : body, color: color, paragraph: p, linked: linked))
                        out.append(plain("\n", font: body, paragraph: p))
                    }
                }
            case .rule:
                out.append(rule(paragraph: paragraph(indent: indent)))
            }
        }
    }

    /// The whole reading tab: what the document is, its problems, and its text.
    static func document(_ document: ReadingDocument, maxBlocks: Int, links: [NoteLink] = []) -> BuiltText {
        // A note's object and note links are tied to the core's, which read
        // the same bytes; other documents have no such links.
        let linked = links.isEmpty ? nil : LinkedMarkdown(source: document.markdown, links: links)
        let out = NSMutableAttributedString()
        let small = NSFont.preferredFont(forTextStyle: .caption1)
        let mono = NSFont.monospacedSystemFont(ofSize: small.pointSize, weight: .regular)
        // Comments are for whoever edits the file (issue #111).
        let parsed = Markdown.parse(Markdown.removingComments(linked?.text ?? document.markdown), maxBlocks: maxBlocks)
        // The title first, then the metadata, in a note and in a procedure
        // alike (issue #107).
        var rest = parsed.blocks
        if case .heading(1, _)? = rest.first { append([rest.removeFirst()], to: out, linked: linked) }
        // No kind and no path here: the tab says what it is, and More › Info
        // says where the file is, once.
        if let info = document.procedure {
            let row = paragraph(indent: 0, after: 3)
            func field(_ label: String, _ value: String) {
                out.append(plain(label + ": ", font: body, color: .secondaryLabelColor, paragraph: row))
                out.append(plain(value + "\n", font: body, paragraph: row))
            }
            field(L("Effect"), Format.effect(info.effect))
            field(L("Owner"), D(info.owner))
            if !info.platforms.isEmpty {
                var text = info.platforms.map(D).joined(separator: ", ")
                if let versions = info.versions { text += " · " + Lf("Versions: %@", D(versions)) }
                field(L("Platforms"), text)
            }
            if let checked = info.checked { field(L("Last checked"), "\(Format.date(checked.date)) · \(D(checked.environment))") }
            if let extends = info.extends { field(L("Extends"), D(extends.name ?? extends.id)) }
            if !info.resources.isEmpty {
                out.append(plain(L("Resources") + ": ", font: body, color: .secondaryLabelColor, paragraph: row))
                for (i, r) in info.resources.enumerated() {
                    if i > 0 { out.append(plain(", ", font: body, paragraph: row)) }
                    if let file = r.file {
                        out.append(NSAttributedString(string: D(r.name ?? r.id), attributes: [
                            .font: body, .link: InternalLink(file: file), .paragraphStyle: row,
                        ]))
                    } else {
                        out.append(plain(Lf("%@ (missing)", D(r.id)), font: body, color: .secondaryLabelColor, paragraph: row))
                    }
                }
                out.append(plain("\n", font: body, paragraph: row))
            }
            out.append(plain(L("A procedure describes the work. It never grants access, and Leyline does not run it.") + "\n",
                             font: small, color: .secondaryLabelColor, paragraph: paragraph(indent: 0, before: 4, after: 10)))
        }
        if !document.problems.isEmpty {
            out.append(plain(L("Problems from the check") + "\n", font: .preferredFont(forTextStyle: .headline), paragraph: paragraph(indent: 0, before: 6, after: 4)))
            for problem in document.problems {
                let pp = paragraph(indent: 16, first: 0, after: 2)
                out.append(plain("\(Format.severity(problem.severity)): \(problem.displayText)\n", font: body, color: Format.severityColor(problem.severity), paragraph: pp))
                // The label colour, as in ProblemRow: secondary text is under 4.5:1.
                out.append(plain(Lf("Fix: %@", problem.displayFix) + "\n", font: small, color: .labelColor, paragraph: pp))
                var where_ = D(problem.code)
                if let line = problem.line { where_ += " · " + Lf("line %lld", Int(line)) }
                out.append(plain(where_ + "\n", font: mono, color: .labelColor, paragraph: paragraph(indent: 16, after: 8)))
            }
        }
        if parsed.columnsCut {
            out.append(plain(Lf("A table has more than %lld columns, so only its first %lld are shown.", Markdown.maxColumns, Markdown.maxColumns) + "\n",
                             font: body, color: .systemOrange, paragraph: paragraph(indent: 0, before: 6, after: 10)))
        }
        if parsed.truncated {
            out.append(plain(Lf("This note is long, so Leyline shows only its first %lld parts. Open the file in another editor to read the rest.", maxBlocks) + "\n",
                             font: body, color: .systemOrange, paragraph: paragraph(indent: 0, before: 6, after: 10)))
        }
        if document.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let text = document.problems.isEmpty ? L("This file is empty.") : L("The text cannot be shown, because the file has errors.")
            out.append(plain(text + "\n", font: body, color: .secondaryLabelColor, paragraph: paragraph(indent: 0, before: 8)))
        } else {
            append(rest, to: out, linked: linked)
        }
        return BuiltText(text: out, truncated: parsed.truncated, links: links)
    }
}
