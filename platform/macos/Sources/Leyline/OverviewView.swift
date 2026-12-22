import LeylineFFI
import LeylineKit
import SwiftUI

/// A space's overview, or a location's: the front page first, then notes,
/// procedures, warnings from the check and recent events (ADR 0018). It is a
/// view of existing data, not a dashboard.
struct OverviewView: View {
    let overview: SpaceOverview
    let actions: ViewActions
    /// The resources, first (ADR 0033, section 8).
    var table: OverviewTable?
    /// What the space (or the location) sets for access entries, by protocol.
    var defaults: [DefaultsRow] = []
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
            VStack(alignment: .leading, spacing: ViewLayout.sectionSpacing) {
                if let notice, dismissedNotice != notice.id {
                    LinkNoticeBar(notice: notice) { dismissedNotice = notice.id }
                }
                header
                if let table, !table.resources.isEmpty { table }
                if !overview.problems.isEmpty { warnings }
                if let front = overview.frontPage {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("Front page"))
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
                        var page = await Task.detached(priority: .userInitiated) {
                            Markdown.parse(Markdown.removingComments(linked?.text ?? markdown), maxBlocks: MarkdownView.maxBlocks)
                        }.value
                        // The page's title is above; a note that starts with
                        // the same one would show it twice.
                        if case let .heading(1, title)? = page.blocks.first, title == D(overview.name) || title == overview.name {
                            page.blocks.removeFirst()
                        }
                        frontPage = page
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
                        if let add = actions.newNote {
                            Button(LN("New Note…")) { add(overview.folder, nil) }
                                .buttonStyle(.link)
                                .accessibilityIdentifier("overview.newNote")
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
                if !defaults.isEmpty { defaultsSection }
                // Nothing to show until something happened here (issue #88).
                let events = allEvents ?? overview.events
                if !events.isEmpty {
                    DetailSection(title: L("Recent events")) {
                        ForEach(Array(events.enumerated()), id: \.offset) { _, e in EventRow(event: e, actions: actions) }
                        if overview.moreEvents, allEvents == nil {
                            Button(L("Show All Events")) { allEvents = loadAllEvents() }.buttonStyle(.link)
                        }
                    }
                    .accessibilityIdentifier("overview.events")
                }
            }
            .padding(.horizontal, ViewLayout.margin)
            .padding(.vertical, ViewLayout.pageInset)
            .frame(maxWidth: ViewLayout.pageWidth, alignment: .leading)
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
            if let add = actions.newResource {
                Button(LO("New Resource…")) { add(overview.folder, overview.location?.id) }
                    .buttonStyle(.link)
                    .accessibilityIdentifier("overview.newResource")
            }
        }
    }

    /// What this space (or location) sets for its access entries: the
    /// values they inherit, which a resource's page names by level.
    private var defaultsSection: some View {
        DetailSection(title: overview.location == nil ? LO("Defaults of this space") : LO("Defaults of this location")) {
            ForEach(defaults) { row in
                VStack(alignment: .leading, spacing: 4) {
                    Label(Format.accessProtocol(row.protocol), systemImage: Format.protocolSymbol(row.protocol))
                        .font(.body.weight(.semibold))
                    FieldGrid {
                        ForEach(row.values, id: \.label) { v in FieldRow(label: v.label, value: v.value) }
                    }
                }
            }
            Text(L("Access entries without their own value use these."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityIdentifier("overview.defaults")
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

/// One protocol's defaults of a space or location, in words. A login holds
/// references only, so it is safe to show.
struct DefaultsRow: Identifiable {
    var id: String { Format.accessProtocol(`protocol`) }
    let `protocol`: AccessProtocol
    let values: [(label: String, value: String)]

    /// The rows for `defaults`; `routeName` finds a route by its id.
    static func rows(_ defaults: [ProtocolDefault], routeName: (String) -> String?) -> [DefaultsRow] {
        defaults.compactMap { d in
            var values: [(label: String, value: String)] = []
            if let port = d.port { values.append((L("Port"), String(port))) }
            if let route = d.route { values.append((L("Route"), routeName(route).map(D) ?? D(route))) }
            if let login = d.login { values.append((L("Login"), Format.login(login).joined(separator: "\n"))) }
            return values.isEmpty ? nil : DefaultsRow(protocol: d.protocol, values: values)
        }
    }
}
