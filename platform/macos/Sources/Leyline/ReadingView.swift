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

// MARK: - Reading tab (AppKit)

/// A text view that keeps the reading column about 70 characters wide and
/// centred, whatever the window's width.
final class ReadingTextView: NSTextView {
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let side = max(32, (newSize.width - MarkdownText.readingWidth) / 2)
        if abs(textContainerInset.width - side) > 0.5 {
            textContainerInset = NSSize(width: side, height: 24)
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
    private let textView = ReadingTextView(frame: .zero)
    private(set) var truncated = false
    private(set) var loaded = false

    init(document: ReadingDocument, actions: ViewActions) {
        self.document = document
        self.actions = actions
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
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 32, height: 24)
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
        let started = Date()
        Task {
            let built = await Task.detached(priority: .userInitiated) {
                MarkdownText.document(document, maxBlocks: Self.maxBlocks)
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
func inline(_ text: String) -> AttributedString {
    var out = AttributedString()
    for run in Inline.runs(text) {
        var piece = AttributedString(run.text)
        var intent: InlinePresentationIntent = []
        if run.strong { intent.insert(.stronglyEmphasized) }
        if run.emphasis { intent.insert(.emphasized) }
        if run.code { intent.insert(.code) }
        if run.strikethrough { intent.insert(.strikethrough) }
        if !intent.isEmpty { piece.inlinePresentationIntent = intent }
        if let url = run.link { piece.link = url }
        out += piece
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

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(Array(document.blocks.enumerated()), id: \.offset) { _, block in
                BlockView(block: block)
            }
        }
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            LinkOpener.confirmAndOpen(url, from: NSApp.keyWindow)
            return .handled
        })
    }
}

private struct BlockView: View {
    let block: MarkdownBlock

    var body: some View {
        switch block {
        case let .heading(level, text):
            Text(inline(text))
                .font(level == 1 ? .title : level == 2 ? .title2 : level == 3 ? .title3 : .headline)
                .padding(.top, level <= 2 ? 6 : 2)
                .accessibilityAddTraits(.isHeader)
        case let .paragraph(text):
            Text(inline(text)).fixedSize(horizontal: false, vertical: true)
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
                GridRow { ForEach(Array(header.enumerated()), id: \.offset) { _, h in Text(inline(h)).bold() } }
                Divider()
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow { ForEach(Array(row.enumerated()), id: \.offset) { _, c in Text(inline(c)) } }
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
