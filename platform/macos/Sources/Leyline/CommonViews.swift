import AppKit
import LeylineFFI
import LeylineKit
import SwiftUI

/// The measures that the pages, the bar above them and the forms share, so
/// related elements line up from one view to the next (HIG, Layout).
enum ViewLayout {
    /// The left and right margin of a page, of the bar above it, and of a
    /// note's text.
    static let margin: CGFloat = 32
    /// The space above and below a page.
    static let pageInset: CGFloat = 24
    /// The space between a page's sections.
    static let sectionSpacing: CGFloat = 24
    /// The least width of a label in a list of values, so that the values
    /// of all lists start at one place.
    static let labelWidth: CGFloat = 150
    /// The width of a value next to such a label; a longer value wraps. It
    /// is fixed, not a least width, so the button at the end of the row
    /// stands at the same place in every list on a page, whatever the
    /// values or the language.
    static let valueWidth: CGFloat = 440
    /// The least width of a value column, in a narrow tab, before text wraps
    /// further instead of the page growing wider than its tab.
    static let leastValueWidth: CGFloat = 160

    /// `valueWidth`, or less when the page is narrower than the label, the
    /// value and the button at the end of the row need (the column spacing
    /// is 12 pt twice, the button about 20 pt). Every list on a page gets
    /// the same width for the same page width, so the button still stands
    /// at one place.
    static func valueWidth(page: CGFloat, label: CGFloat) -> CGFloat {
        let room = min(page, pageWidth) - 2 * margin - max(label, labelWidth) - 2 * 12 - 20
        return min(valueWidth, max(leastValueWidth, room))
    }
    /// A page's widest content; text lines stay readable.
    static let pageWidth: CGFloat = 900
}

/// What a detail view can ask the window to open, within one workspace.
struct ViewActions {
    var openDocument: (String) -> Void = { _ in }
    /// A double click on a note or procedure: opens it in a tab that stays
    /// (ADR 0033, section 2).
    var keepDocument: (String) -> Void = { _ in }
    var openResource: (String) -> Void = { _ in }
    /// Connect next to an access entry (ADR 0020, Opening a resource): opens
    /// that entry of the resource in `file`, as the sidebar's context menu
    /// does.
    var openAccess: (_ file: String, _ access: String, _ newTab: Bool) -> Void = { _, _, _ in }
    var openOverview: (_ space: String, _ locationFile: String?) -> Void = { _, _ in }
    /// Connect in an overview's table: the entry that Return opens.
    var connectResource: (_ file: String) -> Void = { _ in }
    var showReport: () -> Void = {}
    /// The core's links of a saved note, for reading it. Memory only.
    var noteLinks: (String) -> [NoteLink] = { _ in [] }
    /// A click on an object or note link in a note: it opens a tab, or says
    /// why it cannot, and never connects. `anchor` is where it was clicked.
    var followLink: (_ link: NoteLink, _ note: String, _ anchor: LinkAnchor?) -> Void = { _, _, _ in }
    /// Shows the out-of-date paths of a note and fixes them after a confirmation.
    var fixOutOfDate: (_ note: String) -> Void = { _ in }
    /// The list of every link that needs a fix in the workspace.
    var showLinksToFix: () -> Void = {}
    /// Renames or moves a note, with the links that point at it.
    var moveNote: (_ note: String) -> Void = { _ in }
    /// New Resource Under on a resource's page: the resource's file. `nil`
    /// where resources cannot be added.
    var newResourceUnder: ((_ file: String) -> Void)?
    /// New Procedure on a space's page, or for a resource on its page: the
    /// space folder and the resource's file. `nil` where nothing can be
    /// written (issue #98).
    var newProcedure: ((_ space: String?, _ resourceFile: String?) -> Void)?
    /// New Note on a space's page, or on a resource's page: the space
    /// folder and the resource's file. `nil` where nothing can be written.
    var newNote: ((_ space: String?, _ resourceFile: String?) -> Void)?
    /// New Resource on a space's or a location's page: the space folder.
    var newResource: ((_ space: String, _ location: String?) -> Void)?
    /// Add Access Entry on a resource's page: opens its form with a new
    /// entry of that protocol. `nil` where nothing can be written.
    var addAccess: ((_ file: String, _ proto: AccessProtocol) -> Void)?
    /// A procedure's front matter in a sheet.
    var editProcedureDetails: (_ path: String) -> Void = { _ in }
    /// Renames or moves a procedure.
    var moveProcedure: (_ path: String) -> Void = { _ in }
    /// Deletes a procedure, with one confirmation.
    var deleteProcedure: (_ path: String) -> Void = { _ in }
}

/// Where a link was clicked, so a menu can open there.
struct LinkAnchor {
    let view: NSView
    let point: NSPoint
}

/// A line above an object's view that says what a link from a note found:
/// its path is out of date, or the access entry it names is gone.
struct LinkNoticeModel {
    let id = UUID()
    let text: String
    var fixTitle: String?
    var fix: (() -> Void)?
}

struct LinkNoticeBar: View {
    let notice: LinkNoticeModel
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
            Text(notice.text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let title = notice.fixTitle, let fix = notice.fix {
                Button(title, action: fix).accessibilityIdentifier("links.notice.fix")
            }
            Button(LN("Dismiss"), action: dismiss).accessibilityIdentifier("links.notice.dismiss")
        }
        .padding(10)
        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(LN("Link notice") + ": " + notice.text)
        .accessibilityIdentifier("links.notice")
    }
}

/// The links of a note that a Markdown view shows, tied to the core's.
private struct NoteLinksKey: EnvironmentKey { static let defaultValue: LinkedMarkdown? = nil }
extension EnvironmentValues {
    var noteLinks: LinkedMarkdown? {
        get { self[NoteLinksKey.self] }
        set { self[NoteLinksKey.self] = newValue }
    }
}

/// A section with a header and no box around it.
struct DetailSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A label and value in two columns.
struct FieldGrid<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
            content
        }
    }
}

struct FieldRow: View {
    let label: String
    let value: String
    var detail: String?

    var body: some View {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(minWidth: ViewLayout.labelWidth, alignment: .trailing)
                .gridColumnAlignment(.trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text(value).textSelection(.enabled)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A problem from the check, in words: severity as text, never only colour.
struct ProblemRow: View {
    let problem: Problem
    var showFile = true

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: Format.severitySymbol(problem.severity))
                .foregroundStyle(Color(nsColor: Format.severityColor(problem.severity)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(Format.severity(problem.severity)): \(problem.displayText)")
                    .fixedSize(horizontal: false, vertical: true)
                // The label colour, not the secondary one: secondaryLabelColor
                // measured 3.95:1 on a light window, under HIG's 4.5:1 for
                // text up to 17 pt (issue #74). Size and the monospaced
                // details keep the order of importance.
                Text(Lf("Fix: %@", problem.displayFix))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Text(details)
                    .font(.caption.monospaced())
            }
            .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

    private var details: String {
        var parts = [D(problem.code)]
        if showFile {
            parts.append(Format.place(file: problem.file, line: problem.line, column: problem.column))
        } else if let line = problem.line {
            parts.append(Lf("line %lld", Int(line)))
        }
        if let field = problem.field { parts.append(D(field)) }
        for related in problem.related {
            parts.append(Lf("see %@", Format.place(file: related.file, line: related.line)))
        }
        return parts.joined(separator: " · ")
    }
}

/// A button that looks like a link and opens something inside Leyline.
struct OpenLink: View {
    let title: String
    var symbol: String?
    var identifier: String?
    /// A double click, for a document: opens it in a tab that stays.
    var keep: (() -> Void)?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if let symbol {
                Label(title, systemImage: symbol)
            } else {
                Text(title)
            }
        }
        .buttonStyle(.link)
        .accessibilityIdentifier(identifier ?? "")
        .simultaneousGesture(TapGesture(count: 2).onEnded { keep?() })
    }
}

/// An event in a list: date, what happened and to which resource.
struct EventRow: View {
    let event: EventSummary
    var showResource = true
    let actions: ViewActions

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(Format.date(event.noticed)).foregroundStyle(.secondary).monospacedDigit()
                Text(SafeText.line(event.summary))
            }
            Text(kindText).font(.caption).foregroundStyle(.secondary)
            ForEach(Array(event.changes.enumerated()), id: \.offset) { _, change in
                Text(changeText(change)).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            if let reason = event.reason {
                Text(Lf("Reason: %@", SafeText.line(reason))).font(.caption).foregroundStyle(.secondary)
            }
            if let task = event.task {
                Text(Lf("Task in a tracker: %@", D(task))).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if showResource {
                if let file = event.resourceFile {
                    OpenLink(title: D(event.resource.name ?? event.resource.id)) { actions.openResource(file) }
                        .font(.caption)
                } else {
                    Text(Lf("Resource %@ is missing", D(event.resource.id))).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var kindText: String {
        var parts = [Format.eventType(event.eventType), Format.eventSource(event.source)]
        if let result = event.result { parts.append(Format.planResult(result)) }
        return parts.joined(separator: " · ")
    }

    private func changeText(_ change: EventChange) -> String {
        let from = change.from.map(Format.fact) ?? "—"
        let to = change.to.map(Format.fact) ?? "—"
        return "\(D(change.field)): \(from) → \(to)"
    }
}

/// A short list with Show All, so long lists stay short by default.
struct ShortList<Item, Row: View>: View {
    let items: [Item]
    var limit = 5
    let row: (Item) -> Row
    @State private var all = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array((all ? items : Array(items.prefix(limit))).enumerated()), id: \.offset) { _, item in
                row(item)
            }
            if items.count > limit {
                Button(all ? L("Show Less") : Lf("Show All (%lld)", items.count)) { all.toggle() }
                    .buttonStyle(.link)
            }
        }
    }
}

/// Text shown when a section has nothing.
struct EmptyNote: View {
    let text: String
    var body: some View { Text(text).foregroundStyle(.secondary) }
}
