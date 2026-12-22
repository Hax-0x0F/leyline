import AppKit
import LeylineFFI
import SwiftUI
import Testing
@testable import Leyline

/// The overview's table at the default window size (issue #125, G13).
@MainActor
@Suite struct OverviewTableTests {
    /// The page's width in the default 1200 point window: `ViewLayout.pageWidth`
    /// less its margins.
    private let width = ViewLayout.pageWidth - 2 * ViewLayout.margin

    private func resource(_ id: String, noEntry: Bool = false) -> OverviewTable.Resource {
        OverviewTable.Resource(id: "spaces/lab/resources/\(id).yml", resourceID: id, name: "access-point-04",
                               symbol: "wifi", colour: nil, address: "192.0.2.104", login: "admin",
                               loginWords: nil, warning: nil, canConnect: !noEntry, noEntry: noEntry)
    }

    /// Shows the table of these resources and reads it from AppKit, after
    /// `change`, as a person's resizing would.
    private func shown<T>(_ resources: [OverviewTable.Resource], workspace: UUID, width: CGFloat? = nil,
                          change: (NSTableView) -> Void = { _ in },
                          _ read: (NSTableView) throws -> T) async throws -> T {
        _ = NSApplication.shared
        let table = OverviewTable(workspaceID: workspace, workspaceDataID: "test", resources: resources,
                                  open: { _ in }, connect: { _ in }, addAccess: { _, _ in })
        let width = width ?? self.width
        // Without a fixed width, so that `change` can narrow the window.
        let host = NSHostingView(rootView: table.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top))
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: width, height: 400)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        func find(_ view: NSView) -> NSTableView? {
            (view as? NSTableView) ?? view.subviews.lazy.compactMap(find).first
        }
        func settle() async throws {
            for _ in 0 ..< 20 {
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(30))
            }
        }
        try await settle()
        change(try #require(find(host)))
        try await settle()
        return try read(try #require(find(host)))
    }

    /// Every reason shows whole on two lines at most, the date stays whole
    /// (383c35f), and the columns do not leave the page.
    @Test func theColumnsHoldTheirWords() async throws {
        let (columns, table, clip) = try await shown([resource("a")], workspace: UUID()) {
            ($0.tableColumns.map(\.width), $0.frame.width, $0.enclosingScrollView?.contentView.bounds.width ?? 0)
        }
        #expect(columns.count == 6)
        #expect(table <= clip + 1, "the table scrolls sideways: \(columns)")
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        func size(_ text: String) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) }
        func lines(_ text: String, _ room: CGFloat) -> Int {
            let box = (text as NSString).boundingRect(with: NSSize(width: room, height: 1000),
                                                      options: .usesLineFragmentOrigin, attributes: [.font: font])
            return Int((box.height / NSLayoutManager().defaultLineHeight(for: font)).rounded())
        }
        let catalogue = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Leyline/Resources/Localizable.xcstrings")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: catalogue)) as? [String: Any])
        let strings = try #require(json["strings"] as? [String: [String: Any]])
        func both(_ key: String) throws -> [String] {
            let pl = (((strings[key]?["localizations"] as? [String: Any])?["pl"] as? [String: Any])?["stringUnit"]
                as? [String: Any])?["value"] as? String
            return [key, try #require(pl, "\(key)")]
        }
        let reasons = try (["Port %lld answered", "Port %lld refused", "No answer in %lld s", "No route to the host",
                            "Name not found", "The check failed", "Checks off"]
            + strings.keys.filter { $0.hasPrefix("Not checked") }).flatMap(both)
        #expect(reasons.count > 30)
        // The mark, its space and the cell's own padding.
        let room = columns[3] - 28
        for text in reasons.map({ $0.replacingOccurrences(of: "%lld", with: $0.hasPrefix("Port") ? "65535" : "3") }) {
            #expect(lines(text, room) <= 2, "“\(text)” takes \(lines(text, room)) lines of \(room) pt")
        }
        for text in try both("No access entries") {
            #expect(lines(text, columns[2] - 4) <= 2, "“\(text)” in \(columns[2]) pt")
        }
        // The longest of each: a two-digit month and day, in both languages.
        for date in ["12/28/2026, 12:59 PM", "28.12.2026, 12:59"] {
            #expect(size(date) + 8 <= columns[4], "\(date) in \(columns[4]) pt")
        }
    }

    /// A row with words on two lines is higher, and the table grows with it,
    /// so that no row is cut off.
    @Test func theTableIsAsHighAsItsRows() async throws {
        let workspace = UUID()
        let found = ReachabilityResult(mark: .unknown, why: .routeChosenLater, text: "")
        ReachabilityCenter.shared.record([ResourceReachability(resource: "b", summary: found, entries: [])],
                                         due: ["b"], in: workspace) { _ in false }
        let resources = [resource("a"), resource("b"), resource("c", noEntry: true)]
        let (rows, last, room) = try await shown(resources, workspace: workspace) { table in
            ((0 ..< table.numberOfRows).map { table.rect(ofRow: $0).height },
             table.rect(ofRow: table.numberOfRows - 1).maxY,
             (table.enclosingScrollView?.frame.height ?? 0) - (table.headerView?.frame.height ?? 0))
        }
        #expect(rows.contains { $0 > OverviewTable.rowHeight }, "no row has two lines: \(rows)")
        #expect(last <= room + 1, "the rows end at \(last) pt of \(room): \(rows)")
        #expect(room - last <= OverviewTable.secondLine, "empty room under the rows: \(last) pt of \(room)")
    }

    /// In a narrow tab, or after a column is made narrower, words wrap that
    /// had one line at the ideal widths: the table still shows every row.
    @Test(arguments: [(500.0, nil), (nil, 90.0)] as [(Double?, Double?)])
    func theTableKeepsItsRowsWhenColumnsNarrow(page: Double?, reachability: Double?) async throws {
        let workspace = UUID()
        let found = ReachabilityResult(mark: .reachable, why: .answered(port: 65535), text: "")
        let ids = ["a", "b", "c", "d"]
        ReachabilityCenter.shared.record(ids.map { ResourceReachability(resource: $0, summary: found, entries: []) },
                                         due: ids, in: workspace) { _ in false }
        let resources = ids.map { resource($0, noEntry: $0 == "d") }
        let (rows, last, room) = try await shown(resources, workspace: workspace) { table in
            if let page { table.window?.setContentSize(NSSize(width: page, height: 400)) }
            if let reachability { table.tableColumns[3].width = reachability }
        } _: { table in
            ((0 ..< table.numberOfRows).map { table.rect(ofRow: $0).height },
             table.rect(ofRow: table.numberOfRows - 1).maxY,
             (table.enclosingScrollView?.frame.height ?? 0) - (table.headerView?.frame.height ?? 0))
        }
        #expect(rows.contains { $0 > OverviewTable.rowHeight }, "nothing wrapped: \(rows)")
        #expect(last <= room + 1, "the rows end at \(last) pt of \(room): \(rows)")
        #expect(room - last <= OverviewTable.secondLine, "empty room under the rows: \(last) pt of \(room)")
    }
}
