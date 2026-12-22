import LeylineFFI
import LeylineKit
import Observation
import SwiftUI

/// When a session to a resource last connected on this computer. Local
/// state, never workspace data.
@MainActor
@Observable
final class LastConnected {
    static let shared = LastConnected()
    static let key = "LastConnected"
    private(set) var times: [String: Double] = LocalDefaults.store.dictionary(forKey: LastConnected.key) as? [String: Double] ?? [:]

    static func name(_ workspaceDataID: String, _ resource: String) -> String { "\(workspaceDataID)\n\(resource)" }

    func date(_ workspaceDataID: String, resource: String?) -> Date? {
        resource.flatMap { times[Self.name(workspaceDataID, $0)] }.map(Date.init(timeIntervalSince1970:))
    }

    func record(_ workspaceDataID: String, resource: String, at date: Date = Date()) {
        times[Self.name(workspaceDataID, resource)] = date.timeIntervalSince1970
        LocalDefaults.store.set(times, forKey: Self.key)
    }
}

/// The table of resources that leads a space's or location's overview (ADR
/// 0033, section 8; HIG, Lists and tables: descriptive headings, columns
/// that sort and resize).
struct OverviewTable: View {
    /// What the workspace says about one resource.
    struct Resource: Identifiable {
        /// The resource's file.
        var id: String
        var resourceID: String?
        var name: String
        var symbol: String
        var colour: Colour?
        var address: String
        /// A user name or a slot, never a secret.
        var login: String
        /// What a slot's name is, in words; `nil` for a user name.
        var loginWords: String?
        /// What the check found in the resource's file, in words.
        var warning: String?
        /// Whether an access entry opens.
        var canConnect: Bool
        /// The resource can be read and has no access entry.
        var noEntry = false
    }

    /// A row with what this computer knows now, which the table sorts by.
    struct Row: Identifiable {
        var resource: Resource
        var state: ReachabilityCenter.State
        var last: Date?
        var id: String { resource.id }
        var name: String { resource.name }
        var address: String { resource.address }
        var login: String { resource.login }
        var reachability: String { ReachabilityText.text(state) }
        var lastSort: Date { last ?? .distantPast }
    }

    let workspaceID: UUID
    let workspaceDataID: String
    let resources: [Resource]
    let open: (String) -> Void
    let connect: (String) -> Void
    /// Adds an access entry to a resource's file; `nil` where nothing can
    /// be written.
    var addAccess: ((_ file: String, _ proto: AccessProtocol) -> Void)?

    @State private var order = [KeyPathComparator(\Row.name, comparator: .localizedStandard)]
    @State private var selection: String?
    static let rowHeight: CGFloat = 28
    /// A row whose words take a second line is this much higher.
    static let secondLine: CGFloat = 12
    /// The ideal widths of the two columns whose words wrap. With the others
    /// they fill the page of the default window (ADR 0033, section 8).
    static let loginWidth: CGFloat = 84
    static let reachabilityWidth: CGFloat = 183

    /// The width that the cells of those columns have now: a narrow tab, or a
    /// column that the person narrows, wraps more words than the ideal does.
    @State private var reachabilityRoom = Self.reachabilityWidth
    @State private var loginRoom = Self.loginWidth

    /// Whether the row's words need a second line in cells of these widths.
    /// The reachability cell has its mark before the words.
    static func twoLines(_ row: Row, reachability: CGFloat, login: CGFloat) -> Bool {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        func wider(_ text: String, than room: CGFloat) -> Bool {
            (text as NSString).size(withAttributes: [.font: font]).width > room
        }
        return wider(ReachabilityText.cell(row.state), than: reachability - 30)
            || row.resource.noEntry && wider(L("No access entries"), than: login - 4)
    }

    /// The header, the table's padding and every row.
    static func height(_ rows: [Row], reachability: CGFloat, login: CGFloat) -> CGFloat {
        rows.reduce(36) { $0 + rowHeight + (twoLines($1, reachability: reachability, login: login) ? secondLine : 0) }
    }

    private var rows: [Row] {
        resources.map { r in
            Row(resource: r, state: ReachabilityCenter.shared.state(workspaceID, resource: r.resourceID),
                last: LastConnected.shared.date(workspaceDataID, resource: r.resourceID))
        }
        .sorted(using: order)
    }

    var body: some View {
        DetailSection(title: L("Resources")) {
            Table(rows, selection: $selection, sortOrder: $order) {
                TableColumn(L("Name"), value: \.name, comparator: .localizedStandard) { row in
                    HStack(spacing: 5) {
                        Image(systemName: row.resource.symbol)
                            .foregroundStyle(row.resource.colour.map { Color(nsColor: $0.system) } ?? .secondary)
                            .accessibilityHidden(true)
                        Text(row.name).help(row.name)
                        if let warning = row.resource.warning {
                            Label(warning, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.secondary).font(.callout).help(warning)
                        }
                    }
                    .lineLimit(1)
                }
                .width(min: 100, ideal: 131)
                TableColumn(L("Address"), value: \.address, comparator: .localizedStandard) { row in
                    Text(row.address).lineLimit(1).help(row.address)
                }
                .width(min: 80, ideal: 95)
                TableColumn(L("Login"), value: \.login, comparator: .localizedStandard) { row in
                    loginCell(row)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { loginRoom = $0 }
                }
                .width(min: 60, ideal: Self.loginWidth)
                TableColumn(L("Reachability"), value: \.reachability) { row in
                    ReachabilityLabel(state: row.state, inCell: true)
                        .help(row.reachability)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(row.reachability)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { reachabilityRoom = $0 }
                }
                .width(min: 90, ideal: Self.reachabilityWidth)
                TableColumn(L("Last Connected"), value: \.lastSort) { row in
                    Text(row.last.map(Format.dateAndTime) ?? L("Never"))
                        .foregroundStyle(row.last == nil ? .secondary : .primary).lineLimit(1)
                        .help(row.last.map(Format.dateAndTime) ?? L("Never"))
                }
                // A date with its time, in English too ("12/22/2026, 12:15 PM").
                .width(min: 80, ideal: 146)
                TableColumn(L("Connect")) { row in
                    // With no access entry, the next step takes Connect's
                    // place.
                    if row.resource.noEntry, let addAccess {
                        Menu(L("Add")) {
                            Section(LO("Add Access Entry")) {
                                ForEach(AccessProtocol.allForms, id: \.self) { p in
                                    Button(Format.accessProtocol(p)) { addAccess(row.id, p) }
                                }
                            }
                        }
                        .menuStyle(.button)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                        .help(LO("Add Access Entry"))
                        .accessibilityLabel(Lf("%@: %@", LO("Add Access Entry"), row.name))
                        .accessibilityIdentifier("overview.addAccess.\(row.id)")
                    } else {
                        Button(L("Connect")) { connect(row.id) }
                            // A button in a table cell is borderless by
                            // default, which reads as dimmed text (HIG, Buttons).
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(!row.resource.canConnect)
                            .help(row.resource.noEntry ? LS("This resource has no access entries.") : "")
                            .accessibilityLabel(Lf("Connect to %@", row.name))
                            .accessibilityIdentifier("overview.connect.\(row.id)")
                    }
                }
                .width(min: 64, ideal: 66)
            }
            .contextMenu(forSelectionType: String.self) { _ in } primaryAction: { ids in
                if let file = ids.first { open(file) }
            }
            // As high as its rows, so the page scrolls and the table does so
            // only sideways, in a narrow tab.
            .frame(height: Self.height(rows, reachability: reachabilityRoom, login: loginRoom))
            .accessibilityIdentifier("overview.table")
        }
    }

    @ViewBuilder
    private func loginCell(_ row: Row) -> some View {
        // Why Connect is not offered, in the row itself.
        if row.resource.noEntry {
            Text(L("No access entries")).foregroundStyle(.secondary).lineLimit(2)
                .help(LS("This resource has no access entries."))
        } else {
            HStack(spacing: 4) {
                // A symbol and the name alone, so it fits in every language;
                // the words are its help and label.
                if row.resource.loginWords != nil {
                    Image(systemName: "person.badge.key").foregroundStyle(.secondary)
                }
                Text(row.login).lineLimit(1)
            }
            .help(row.resource.loginWords ?? row.login)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.resource.loginWords ?? row.login)
        }
    }

    /// A location's resources, or every resource of the space.
    static func resources(_ space: SpaceNode, locationFile: String?) -> [ResourceNode] {
        if let locationFile { return space.locations.first { $0.file == locationFile }?.resources ?? [] }
        return space.resources + space.locations.flatMap(\.resources)
    }

    /// The rows of an overview. The login is that of the first entry that
    /// opens, or of the first entry.
    @MainActor
    static func build(_ workspace: LoadedWorkspace, space: String, locationFile: String?) -> [Resource] {
        guard let node = workspace.space(space) else { return [] }
        return resources(node, locationFile: locationFile).map { r in
            let read = SessionOpening.entries(workspace, r.file)
            let entries = read ?? []
            let entry = entries.first { SessionOpening.opens($0.protocol) } ?? entries.first
            let login = entry.map { Self.login($0.login) } ?? (name: "", words: nil)
            let count = r.problems.errors + r.problems.warnings
            return Resource(id: r.file, resourceID: r.id, name: D(r.name), symbol: Format.resourceSymbol(r, in: workspace),
                            colour: r.colour, address: r.address.map(D) ?? "", login: login.name, loginWords: login.words,
                            warning: count > 0 ? Format.counts(r.problems) : nil,
                            canConnect: entries.contains { SessionOpening.opens($0.protocol) },
                            noEntry: read?.isEmpty == true)
        }
    }

    static func login(_ login: ResolvedLogin) -> (name: String, words: String?) {
        guard case let .set(value, _) = login else { return ("", nil) }
        switch value {
        case let .personal(slot, _): return (D(slot), Lf("Slot “%@”", D(slot)))
        case let .shared(user, _, _): return (user.map(D) ?? L("Shared account"), nil)
        }
    }
}
