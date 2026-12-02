import LeylineFFI
import LeylineKit
import SwiftUI

/// What a detail view can ask the window to open, within one workspace.
struct ViewActions {
    var openDocument: (String) -> Void = { _ in }
    var openResource: (String) -> Void = { _ in }
    var openOverview: (_ space: String, _ locationFile: String?) -> Void = { _, _ in }
    var showReport: () -> Void = {}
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
                Text("\(Format.severity(problem.severity)): \(SafeText.line(problem.message))")
                    .fixedSize(horizontal: false, vertical: true)
                Text(Lf("Fix: %@", SafeText.line(problem.hint)))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(details)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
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
