import LeylineFFI
import LeylineKit
import SwiftUI

/// A space's overview, or a location's: the front page first, then notes,
/// procedures, warnings from the check and recent events (ADR 0018). It is a
/// view of existing data, not a dashboard.
struct OverviewView: View {
    let overview: SpaceOverview
    let actions: ViewActions
    /// Asks for more events than the first few.
    let loadAllEvents: () -> [EventSummary]
    @State private var allEvents: [EventSummary]?
    /// The front page, parsed off the main thread.
    @State private var frontPage: MarkdownDocument?
    /// Its links, tied to the core's.
    @State private var frontLinked: LinkedMarkdown?
    /// What a link from a note found here.
    var notice: LinkNoticeModel?
    @State private var dismissedNotice: UUID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let notice, dismissedNotice != notice.id {
                    LinkNoticeBar(notice: notice) { dismissedNotice = notice.id }
                }
                header
                if !overview.problems.isEmpty { warnings }
                if let front = overview.frontPage {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(Lf("Front page · %@", D(front.reference.path)))
                            .font(.caption).foregroundStyle(.secondary)
                        if let frontPage {
                            MarkdownView(document: frontPage, linked: frontLinked) { link in
                                actions.followLink(link, front.reference.path, nil)
                            }
                            if frontPage.truncated || frontPage.columnsCut {
                                HStack {
                                    Text(L("The front page continues."))
                                        .foregroundStyle(.secondary)
                                    OpenLink(title: L("Read All"), identifier: "overview.frontPage.readAll") {
                                        actions.openDocument(front.reference.path)
                                    }
                                }
                            }
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .accessibilityIdentifier("overview.frontPage")
                    .task(id: front.reference.path) {
                        let markdown = front.markdown
                        let links = actions.noteLinks(front.reference.path)
                        let linked = links.isEmpty ? nil : LinkedMarkdown(source: markdown, links: links)
                        frontPage = await Task.detached(priority: .userInitiated) {
                            Markdown.parse(linked?.text ?? markdown, maxBlocks: MarkdownView.maxBlocks)
                        }.value
                        frontLinked = linked
                    }
                }
                HStack(alignment: .top, spacing: 32) {
                    DetailSection(title: L("Notes")) {
                        if overview.notes.isEmpty {
                            EmptyNote(text: L("No notes"))
                        } else {
                            ShortList(items: overview.notes, limit: 6) { note in
                                OpenLink(title: D(note.title), symbol: Format.documentSymbol(note.kind), identifier: "overview.note.\(note.path)") {
                                    actions.openDocument(note.path)
                                }
                            }
                        }
                    }
                    DetailSection(title: L("Procedures")) {
                        if overview.procedures.isEmpty {
                            EmptyNote(text: L("No procedures"))
                        } else {
                            ShortList(items: overview.procedures, limit: 6) { p in
                                VStack(alignment: .leading, spacing: 1) {
                                    OpenLink(title: D(p.title), symbol: "list.number", identifier: "overview.procedure.\(p.path)") {
                                        actions.openDocument(p.path)
                                    }
                                    if p.space == nil {
                                        Text(L("Shared by every space")).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        if let add = actions.newProcedure {
                            Button(LP("New Procedure…")) { add(overview.folder, nil) }
                                .buttonStyle(.link)
                                .accessibilityIdentifier("overview.newProcedure")
                        }
                    }
                }
                DetailSection(title: L("Recent events")) {
                    let events = allEvents ?? overview.events
                    if events.isEmpty {
                        EmptyNote(text: L("No events"))
                    } else {
                        ForEach(Array(events.enumerated()), id: \.offset) { _, e in EventRow(event: e, actions: actions) }
                        if overview.moreEvents, allEvents == nil {
                            Button(L("Show All Events")) { allEvents = loadAllEvents() }.buttonStyle(.link)
                        }
                    }
                }
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 24)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("overview")
    }

    @ViewBuilder
    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let location = overview.location {
                Text(Lf("Location in %@", D(overview.name))).font(.callout).foregroundStyle(.secondary)
                Text(D(location.name)).font(.largeTitle).accessibilityAddTraits(.isHeader)
                if let d = location.description { Text(SafeText.line(d)).foregroundStyle(.secondary) }
                OpenLink(title: Lf("Overview of %@", D(overview.name))) { actions.openOverview(overview.folder, nil) }
            } else {
                Text(D(overview.name)).font(.largeTitle).accessibilityAddTraits(.isHeader)
                if let d = overview.description { Text(SafeText.line(d)).foregroundStyle(.secondary) }
            }
            Text(summary).font(.callout).foregroundStyle(.secondary)
        }
    }

    private var summary: String {
        var parts = [Lf("%lld resources", Int(overview.resourceCount))]
        if overview.location == nil { parts.append(Lf("%lld locations", Int(overview.locationCount))) }
        if !overview.tags.isEmpty { parts.append(overview.tags.map(D).joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    private var warnings: some View {
        DetailSection(title: L("Warnings from the check")) {
            ShortList(items: overview.problems, limit: 3) { p in ProblemRow(problem: p) }
            Button(L("Show Check Report")) { actions.showReport() }.buttonStyle(.link)
        }
        .accessibilityIdentifier("overview.warnings")
    }
}
