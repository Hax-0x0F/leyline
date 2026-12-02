import AppKit
import SwiftUI

/// The overview of a space, or of one location in it. Everything comes from
/// existing data: the description, notes/README.md, notes, procedures, events
/// and the state of resources. No new fields and no wiki.
struct OverviewView: View {
    let spaceID: String
    let locationID: String?

    @State private var allNotes = false
    @State private var allProcedures = false
    @State private var allAttention = false
    @State private var allChanges = false
    @State private var linkNotice: URL?

    private static let shortList = 3

    private var context: (Workspace, Space)? { MockData.space(spaceID) }
    private var location: Location? { context?.1.locations.first { $0.id == locationID } }
    private var resources: [Resource] {
        guard let (_, space) = context else { return [] }
        return (location?.resourceIDs ?? space.resourceIDs).compactMap { MockData.resource($0) }
    }

    private var notes: [Doc] {
        let ids = Set(resources.map(\.id))
        return MockData.docs.filter { d in
            d.kind == .note && d.markdown == nil && d.spaceID == spaceID
                && (location == nil || d.resourceIDs.contains(where: ids.contains))
        }
    }

    private var procedures: [Doc] {
        let ids = Set(resources.map(\.id))
        return MockData.docs.filter { d in
            d.kind == .procedure && d.resourceIDs.contains(where: ids.contains)
        }
    }

    /// Only warnings and route problems.
    private var attention: [(Resource, String)] {
        resources.compactMap { r in
            switch r.status {
            case let .warning(key): (r, L(key))
            case .routeProblem: (r, L("Route not confirmed"))
            default: nil
            }
        }
    }

    private var changes: [(Resource, HistoryEvent)] {
        resources.flatMap { r in r.events.map { (r, $0) } }.sorted { $0.1.date > $1.1.date }
    }

    private var runningThreads: [ClaudeThread] {
        ClaudeMock.threads.filter { $0.spaceID == spaceID && $0.stateKey != "Finished" }
    }

    private var readme: Doc? {
        location == nil ? MockData.docs.first { $0.spaceID == spaceID && $0.markdown != nil } : nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                header
                if let readme, let md = readme.markdown {
                    section(L("Start")) { MarkdownBlocks(markdown: md) }
                }
                lists
                if !attention.isEmpty {
                    section(L("Needs Attention")) {
                        ForEach(limited(attention, allAttention), id: \.0.id) { r, text in
                            Button {
                                AppState.shared.main?.showInfo(for: r)
                            } label: {
                                Label {
                                    Text(verbatim: "\(r.name) — \(text)")
                                } icon: {
                                    Image(systemName: r.status.isRouteProblem ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                                        .symbolRenderingMode(.multicolor)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Lf("Warning: %@", "\(r.name), \(text)"))
                        }
                        showAll(attention.count, $allAttention)
                    }
                }
                if !changes.isEmpty {
                    section(L("Recent Changes")) {
                        ForEach(Array(limited(changes, allChanges).enumerated()), id: \.offset) { _, item in
                            let (r, e) = item
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(verbatim: e.date).foregroundStyle(.secondary).monospacedDigit()
                                Text(verbatim: "\(r.name): \(L(e.summaryKey))")
                            }
                            .help(L(e.sourceKey))
                            .accessibilityElement(children: .combine)
                        }
                        showAll(changes.count, $allChanges)
                    }
                }
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .environment(\.openURL, OpenURLAction { url in
            linkNotice = url
            return .handled
        })
        .alert(L("Links are not opened in this mock-up"), isPresented: Binding(get: { linkNotice != nil }, set: { if !$0 { linkNotice = nil } })) {
            Button(L("OK")) { linkNotice = nil }
        } message: {
            Text(verbatim: linkNotice?.absoluteString ?? "")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: location.map { "\(context?.1.name ?? "") › \($0.name)" } ?? context?.1.name ?? "")
                .font(.largeTitle.weight(.bold))
            Text(verbatim: location?.description ?? context?.1.description ?? "")
                .font(.title3)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 18) {
                if !attention.isEmpty {
                    Label(Lf("%d warnings", attention.count), systemImage: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                }
                if !runningThreads.isEmpty {
                    Label(Lf("%d threads with Claude", runningThreads.count), systemImage: "bubble.left.and.text.bubble.right")
                        .foregroundStyle(.secondary)
                        .help(runningThreads.map { L($0.titleKey) }.joined(separator: "\n"))
                }
            }
            .font(.callout)
            .padding(.top, 4)
        }
    }

    /// Notes and Procedures side by side, or one above the other when narrow.
    private var lists: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 40) {
                docList(L("Notes"), notes, $allNotes).frame(minWidth: 240, alignment: .leading)
                docList(L("Procedures"), procedures, $allProcedures).frame(minWidth: 240, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 28) {
                docList(L("Notes"), notes, $allNotes)
                docList(L("Procedures"), procedures, $allProcedures)
            }
        }
    }

    private func docList(_ title: String, _ docs: [Doc], _ all: Binding<Bool>) -> some View {
        section(title) {
            if docs.isEmpty {
                Text(L("None yet.")).foregroundStyle(.secondary)
            }
            ForEach(limited(docs, all.wrappedValue), id: \.id) { d in
                Button {
                    AppState.shared.open(.document(d.id))
                } label: {
                    Label(d.title, systemImage: d.kind == .procedure ? "list.number" : "note.text")
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.link)
            }
            showAll(docs.count, all)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    @ViewBuilder
    private func showAll(_ count: Int, _ all: Binding<Bool>) -> some View {
        if count > Self.shortList {
            Button(all.wrappedValue ? L("Show Less") : Lf("Show All (%d)", count)) { all.wrappedValue.toggle() }
                .buttonStyle(.link)
                .font(.callout)
        }
    }

    private func limited<T>(_ items: [T], _ all: Bool) -> [T] {
        all ? items : Array(items.prefix(Self.shortList))
    }
}

/// Renders plain Markdown: headings, paragraphs and lists, with inline links
/// and emphasis. Enough for a README; not a full Markdown engine.
struct MarkdownBlocks: View {
    let markdown: String

    private enum Block { case heading(Int, String), item(String), paragraph(String) }

    private var blocks: [Block] {
        var result: [Block] = []
        var paragraph: [String] = []
        func flush() {
            if !paragraph.isEmpty { result.append(.paragraph(paragraph.joined(separator: " "))); paragraph = [] }
        }
        for raw in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("#") {
                flush()
                let level = line.prefix(while: { $0 == "#" }).count
                result.append(.heading(level, String(line.dropFirst(level)).trimmingCharacters(in: .whitespaces)))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                flush()
                result.append(.item(String(line.dropFirst(2))))
            } else {
                paragraph.append(line)
            }
        }
        flush()
        // The first heading repeats the space name, which the page already shows.
        if case .heading(1, _)? = result.first { result.removeFirst() }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case let .heading(_, text):
                    Text(inline(text)).font(.headline).padding(.top, 6).accessibilityAddTraits(.isHeader)
                case let .item(text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "•").foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(inline(text)).fixedSize(horizontal: false, vertical: true)
                    }
                case let .paragraph(text):
                    Text(inline(text)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .textSelection(.enabled)
        .font(.body)
        .lineSpacing(2)
    }

    private func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}
