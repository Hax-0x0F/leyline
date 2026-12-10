import AppKit
import LeylineFFI
import LeylineKit
import SwiftUI

/// Every problem the check found in one workspace, grouped by file.
struct CheckReportView: View {
    let workspaceName: String
    let report: CheckReport
    /// Opens a file in the main window, if it is a resource, note or procedure.
    let open: (String) -> Bool
    let canOpen: (String) -> Bool

    private var groups: [(file: String?, problems: [Problem])] {
        var order: [String?] = []
        var byFile: [String?: [Problem]] = [:]
        for p in report.problems {
            if byFile[p.file] == nil { order.append(p.file) }
            byFile[p.file, default: []].append(p)
        }
        return order.map { ($0, byFile[$0] ?? []) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The label colour throughout: secondaryLabelColor measured
            // 3.95:1 on a light window, under HIG's 4.5:1 (issue #74).
            VStack(alignment: .leading, spacing: 4) {
                Text(summaryLine).font(.headline)
                Text(Lf("Files read: %lld (objects: %lld, notes: %lld).", Int(report.summary.files), Int(report.summary.objects), Int(report.summary.notes)))
                if !report.summary.passed {
                    Text(L("Files with errors are shown as far as they can be read. Leyline never changes them."))
                }
                if report.summary.readOnly {
                    Text(L("Some files use a newer schema or fields that this version does not know. They are kept as they are, and an editor would open this workspace read-only."))
                }
                // Each problem is in the interface language (ProblemWords);
                // only words from the system or a library stay in English.
                if L10n.language != "en", report.problems.contains(where: \.hasEnglish) {
                    Text(L("Some details, such as messages from the system, stay in English."))
                        .font(.callout)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(16)
            Divider()
            if report.problems.isEmpty {
                ContentUnavailableView(L("No problems"), systemImage: "checkmark.circle", description: Text(L("The check found no errors and no warnings.")))
            } else {
                List {
                    ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                        Section {
                            // Ids unique across sections: with the offset
                            // alone, List reused the first section's rows
                            // in the next one.
                            ForEach(rows(group), id: \.id) { row in
                                ProblemRow(problem: row.problem, showFile: false).padding(.vertical, 2)
                            }
                        } header: {
                            HStack {
                                // The label colour, not the List header's grey,
                                // which was hard to read (HIG, Color: 4.5:1).
                                Text(group.file.map(D) ?? L("The workspace as a whole"))
                                    .font(.body.monospaced())
                                    .foregroundStyle(Color(nsColor: .labelColor))
                                Spacer()
                                if let file = group.file, canOpen(file) {
                                    Button(L("Show")) { _ = open(file) }
                                        .accessibilityLabel(Lf("Show %@", D(file)))
                                }
                            }
                        }
                    }
                }
                .accessibilityIdentifier("report.list")
            }
        }
        .frame(minWidth: 520, minHeight: 360)
    }

    /// A group's problems with ids that are unique in the whole list.
    private func rows(_ group: (file: String?, problems: [Problem])) -> [(id: String, problem: Problem)] {
        group.problems.enumerated().map { ("\(group.file ?? "")|\($0.offset)", $0.element) }
    }

    private var summaryLine: String {
        report.summary.passed
            ? Lf("%@: the check passed. %@", workspaceName, Format.counts(report.summary.problems))
            : Lf("%@: the check found %@", workspaceName, Format.counts(report.summary.problems))
    }
}

/// One report window per workspace.
@MainActor
final class CheckReportWindows {
    static let shared = CheckReportWindows()
    private var windows: [UUID: NSWindow] = [:]

    func show(_ workspace: LoadedWorkspace, main: MainWindowController) {
        if let window = windows[workspace.id] {
            AppActivation.show(window)
            return
        }
        let view = CheckReportView(
            workspaceName: workspace.name,
            report: workspace.report,
            open: { [weak main] file in main?.openFile(file, in: workspace) ?? false },
            canOpen: { [weak main] file in main?.canOpenFile(file, in: workspace) ?? false }
        )
        let host = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: host)
        window.title = Lf("Check Report — %@", workspace.name)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 680, height: 520))
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("CheckReport")
        window.identifier = NSUserInterfaceItemIdentifier("report.window")
        windows[workspace.id] = window
        AppActivation.show(window)
    }

    func close(_ id: UUID) {
        windows[id]?.close()
        windows[id] = nil
    }
}
