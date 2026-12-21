import AppKit
import LeylineFFI
import LeylineKit
import SwiftUI

/// Opens a link from a note's text only after the person confirms it, with
/// the full destination in the alert. Only web and mail links ever open.
@MainActor
enum LinkOpener {
    static func confirmAndOpen(_ url: URL, from window: NSWindow?) {
        guard SafeText.mayOpen(url) else { return }
        let alert = NSAlert()
        alert.messageText = L("Open this link?")
        var info = Lf("It opens outside Leyline:\n%@", SafeText.line(url.absoluteString))
        if url.scheme?.lowercased() == "http" {
            info += "\n\n" + L("This link does not use HTTPS, so what it opens is not encrypted.")
        }
        alert.informativeText = info
        alert.addButton(withTitle: L("Open Link"))
        alert.addButton(withTitle: L("Cancel"))
        DebugBridge.log("link confirm \(url.absoluteString)")
        let open = { (response: NSApplication.ModalResponse) in
            if response == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: open) } else { open(alert.runModal()) }
    }
}

/// The handle of an object or note link in SwiftUI text, which only this
/// app makes: a link in a note that uses it is never a URL (`Inline`).
enum NoteLinkOpen {
    static let scheme = "leyline-open"
    static func index(of url: URL) -> Int? {
        guard url.scheme == scheme else { return nil }
        return Int(url.absoluteString.dropFirst(scheme.count + 1))
    }
}

// MARK: - Reading tab (AppKit)

/// A text view whose reading column starts at the page's left margin, as
/// the pages of resources and spaces do, and is about 70 characters wide at
/// most, whatever the window's width (HIG, Layout: align related elements).
class ReadingTextView: NSTextView {
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let width = max(200, min(MarkdownText.readingWidth, newSize.width - 2 * ViewLayout.margin))
        if let container = textContainer, abs(container.size.width - width) > 0.5 {
            container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        }
    }
}

/// A note or procedure in a reading tab: one non-editable, selectable text
/// view, which TextKit 2 lays out lazily. The text is built off the main
/// thread, and at most `maxBlocks` blocks are shown, so a large note cannot
/// stop the window from answering.
@MainActor
final class ReadingViewController: NSViewController, NSTextViewDelegate {
    /// Enough for any ordinary note; a note at the core's 1 MiB limit with
    /// tens of thousands of paragraphs is cut, and the tab says so.
    nonisolated static let maxBlocks = 5_000

    let document: ReadingDocument
    let actions: ViewActions
    /// The note's links as the core resolved them; a `NoteLinkRef` names one.
    private(set) var links: [NoteLink]
    private let textView = ReadingTextView(frame: .zero)
    private(set) var truncated = false
    private(set) var loaded = false

    init(document: ReadingDocument, actions: ViewActions, links: [NoteLink] = []) {
        self.document = document
        self.actions = actions
        self.links = links
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        // The width follows `ReadingTextView.setFrameSize`; with no padding
        // in the lines the text starts exactly at the margin.
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainerInset = NSSize(width: ViewLayout.margin, height: ViewLayout.pageInset)
        textView.delegate = self
        textView.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand]
        textView.setAccessibilityIdentifier("reading.document")
        textView.setAccessibilityLabel(SafeText.line(document.reference.title))
        textView.string = L("Loading…")
        textView.textColor = .secondaryLabelColor
        scroll.documentView = textView
        view = scroll
        load()
    }

    private func load() {
        let document = self.document
        let links = self.links
        let started = Date()
        Task {
            let built = await Task.detached(priority: .userInitiated) {
                MarkdownText.document(document, maxBlocks: Self.maxBlocks, links: links)
            }.value
            self.textView.textStorage?.setAttributedString(built.text)
            self.truncated = built.truncated
            self.loaded = true
            DebugBridge.log("reading loaded path=\(document.reference.path.debugDescription) truncated=\(built.truncated) ms=\(Int(Date().timeIntervalSince(started) * 1000))")
        }
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        switch link {
        case let inside as InternalLink:
            actions.openResource(inside.file)
        case let ref as NoteLinkRef:
            guard links.indices.contains(ref.index) else { break }
            // The place of the click; touching `layoutManager` would drop
            // the text view out of TextKit 2. A key press has no place.
            var point = NSPoint(x: textView.bounds.midX, y: textView.visibleRect.midY)
            if let event = NSApp.currentEvent, event.window === textView.window, event.type == .leftMouseUp || event.type == .leftMouseDown {
                point = textView.convert(event.locationInWindow, from: nil)
            }
            actions.followLink(links[ref.index], document.reference.path, LinkAnchor(view: textView, point: point))
        case let url as URL:
            LinkOpener.confirmAndOpen(url, from: view.window)
        default:
            break
        }
        // Handled here: AppKit never opens a link from a note by itself.
        return true
    }
}

// MARK: - Front page in the overview (SwiftUI)

/// Inline Markdown for SwiftUI, from the same safe runs as the reading tab.
func inline(_ text: String, linked: LinkedMarkdown? = nil) -> AttributedString {
    var out = AttributedString()
    let runs = Inline.runs(text, linked: linked)
    for (position, run) in runs.enumerated() {
        var piece = AttributedString(run.text)
        var intent: InlinePresentationIntent = []
        if run.strong { intent.insert(.stronglyEmphasized) }
        if run.emphasis { intent.insert(.emphasized) }
        if run.code { intent.insert(.code) }
        if run.strikethrough { intent.insert(.strikethrough) }
        if !intent.isEmpty { piece.inlinePresentationIntent = intent }
        var mark = LinkMark.plain
        if let n = run.noteLink, let linked {
            // Opened by Leyline itself: the URL is only a handle for the click.
            piece.link = URL(string: "\(NoteLinkOpen.scheme):\(n)")
            mark = LinkMark(linked.links[n])
            if mark == .broken { piece.strikethroughStyle = .single }
        } else if let url = run.link {
            piece.link = url
        }
        // As in the reading tab: a link in text is underlined, so that
        // colour is not the only sign of it (ADR 0033, issue #107).
        if piece.link != nil { piece.underlineStyle = .single }
        out += piece
        if mark != .plain, !runs.indices.contains(position + 1) || runs[position + 1].noteLink != run.noteLink {
            var words = AttributedString(" (" + NoteLinkText.markWords(mark) + ")")
            words.foregroundColor = mark == .broken ? .red : .orange
            out += words
        }
        if run.showsDestination, let url = run.link {
            var destination = AttributedString(" (\(SafeText.line(url.absoluteString)))")
            destination.foregroundColor = .secondary
            out += destination
        }
    }
    return out
}

/// Markdown blocks as SwiftUI text, for the front page in an overview. It
/// shows at most `maxBlocks` blocks; the reading tab shows more.
struct MarkdownView: View {
    nonisolated static let maxBlocks = 80
    let document: MarkdownDocument
    /// The note's links, tied to the core's, and what a click on one does.
    var linked: LinkedMarkdown?
    var follow: ((NoteLink) -> Void)?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(Array(document.blocks.enumerated()), id: \.offset) { _, block in
                BlockView(block: block)
            }
        }
        .textSelection(.enabled)
        .environment(\.noteLinks, linked)
        .environment(\.openURL, OpenURLAction { url in
            if let n = NoteLinkOpen.index(of: url), let linked, linked.links.indices.contains(n) {
                follow?(linked.links[n])
                return .handled
            }
            LinkOpener.confirmAndOpen(url, from: NSApp.keyWindow)
            return .handled
        })
    }
}

private struct BlockView: View {
    let block: MarkdownBlock
    @Environment(\.noteLinks) private var linked

    var body: some View {
        switch block {
        case let .heading(level, text):
            Text(inline(text, linked: linked))
                .font(level == 1 ? .title : level == 2 ? .title2 : level == 3 ? .title3 : .headline)
                .padding(.top, level <= 2 ? 6 : 2)
                .accessibilityAddTraits(.isHeader)
        case let .paragraph(text):
            Text(inline(text, linked: linked)).fixedSize(horizontal: false, vertical: true)
        case let .code(_, text):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(text).font(.system(.body, design: .monospaced)).fixedSize()
            }
            .padding(.leading, 12)
        case let .quote(blocks):
            HStack(alignment: .top, spacing: 10) {
                Rectangle().fill(.tertiary).frame(width: 3).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in BlockView(block: b) }
                }
                .foregroundStyle(.secondary)
            }
        case let .list(ordered, start, items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        marker(ordered: ordered, number: start + index, checked: item.checked)
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(item.blocks.enumerated()), id: \.offset) { _, b in BlockView(block: b) }
                        }
                    }
                }
            }
            .padding(.leading, 4)
        case let .table(header, rows):
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow { ForEach(Array(header.enumerated()), id: \.offset) { _, h in Text(inline(h, linked: linked)).bold() } }
                Divider()
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow { ForEach(Array(row.enumerated()), id: \.offset) { _, c in Text(inline(c, linked: linked)) } }
                }
            }
        case .rule:
            Divider()
        }
    }

    @ViewBuilder
    private func marker(ordered: Bool, number: Int, checked: Bool?) -> some View {
        if let checked {
            Image(systemName: checked ? "checkmark.square" : "square")
                .accessibilityLabel(checked ? L("Done") : L("Not done"))
        } else if ordered {
            Text("\(number).").monospacedDigit().foregroundStyle(.secondary)
        } else {
            Text("•").foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }
}
