import LeylineFFI
import LeylineKit
import SwiftUI

/// Markdown blocks as text. Inline markup goes through `AttributedString`;
/// links open only when clicked, and only web and mail links (`SafeText`).
struct MarkdownView: View {
    let blocks: [MarkdownBlock]

    init(markdown: String) { blocks = Markdown.parse(markdown) }
    init(blocks: [MarkdownBlock]) { self.blocks = blocks }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                BlockView(block: block)
            }
        }
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            SafeText.mayOpen(url) ? .systemAction : .discarded
        })
    }
}

/// Inline Markdown in one block of text. Images and HTML are never loaded.
func inline(_ text: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(
        allowsExtendedAttributes: false,
        interpretedSyntax: .inlineOnlyPreservingWhitespace,
        failurePolicy: .returnPartiallyParsedIfPossible
    )
    return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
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
                Text(text)
                    .font(.system(.body, design: .monospaced))
                    .fixedSize()
            }
            .padding(.leading, 12)
            .accessibilityLabel(Lf("Code: %@", text))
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

/// A note or procedure in a reading tab, with a comfortable line length.
struct ReadingView: View {
    let document: ReadingDocument
    let actions: ViewActions

    /// About 70 characters of body text per line.
    static let maxWidth: CGFloat = 640

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if !document.problems.isEmpty {
                    DetailSection(title: L("Problems from the check")) {
                        ForEach(Array(document.problems.enumerated()), id: \.offset) { _, p in ProblemRow(problem: p, showFile: false) }
                    }
                }
                if document.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    EmptyNote(text: document.problems.isEmpty ? L("This file is empty.") : L("The text cannot be shown, because the file has errors."))
                } else {
                    MarkdownView(markdown: document.markdown)
                }
            }
            .frame(maxWidth: Self.maxWidth, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("reading.document")
    }

    @ViewBuilder
    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Format.documentKind(document.reference.kind)).font(.caption).foregroundStyle(.secondary)
            Text(D(document.path)).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            if let info = document.procedure {
                FieldGrid {
                    FieldRow(label: L("Effect"), value: Format.effect(info.effect))
                    FieldRow(label: L("Owner"), value: D(info.owner))
                    if !info.platforms.isEmpty {
                        FieldRow(label: L("Platforms"), value: info.platforms.map(D).joined(separator: ", "), detail: info.versions.map { Lf("Versions: %@", D($0)) })
                    }
                    if let checked = info.checked {
                        FieldRow(label: L("Last checked"), value: Format.date(checked.date), detail: D(checked.environment))
                    }
                    if let extends = info.extends {
                        FieldRow(label: L("Extends"), value: D(extends.name ?? extends.id))
                    }
                }
                .padding(.top, 6)
                if !info.resources.isEmpty {
                    HStack(alignment: .firstTextBaseline) {
                        Text(L("Resources")).foregroundStyle(.secondary)
                        ForEach(Array(info.resources.enumerated()), id: \.offset) { _, r in
                            if let file = r.file {
                                OpenLink(title: D(r.name ?? r.id)) { actions.openResource(file) }
                            } else {
                                Text(Lf("%@ (missing)", D(r.id))).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Text(L("A procedure describes the work. It never grants access, and Leyline does not run it."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private extension ReadingDocument {
    var path: String { reference.path }
}
