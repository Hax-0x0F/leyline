import LeylineFFI
import LeylineKit
import SwiftUI

/// A resource's details: what it is, its access entries with every value
/// they inherit and where each value comes from, and its history. It shows
/// secret references, never a secret. It connects only when the person
/// presses Connect next to an access entry (ADR 0020).
struct ResourceView: View {
    let details: ResourceDetails
    let actions: ViewActions
    /// The resources whose parent this one is, by name (issue #97).
    var children: [ResourceNode] = []
    /// Whether it has an id, which a child's `parent` names.
    var canHaveChildren = false
    /// The notes that link to this resource (ADR 0018).
    var notes: [NoteMention] = []
    /// What a link from a note found here, and the access entry it names.
    var notice: LinkNoticeModel?
    var linkedAccess: String?
    /// The workspace, and the sessions open now, for the state under the name.
    var workspaceID: UUID?
    /// The resource's id, which reachability results are kept under.
    var resourceID: String?
    var sessions: OpenSessions?
    /// A child resource's symbol, as its sidebar row has it.
    var childSymbol: (ResourceNode) -> String = { Format.resourceSymbol(category: $0.category, type: $0.resourceType) }
    /// The entry that Return opens: the one opened last on this computer,
    /// else the first. Asked once; until it answers, the first that opens.
    var chooseEntry: (([AccessDetails]) async -> String?)?
    @State private var dismissedNotice: UUID?
    @State private var primaryID: String?
    /// The widest label of all access entries: every entry's labels take
    /// this width, so the values line up from one entry to the next.
    @State private var accessLabelWidth: CGFloat = 0
    /// The page's width, so the access entries' value column fits a narrow tab.
    @State private var pageWidth: CGFloat = ViewLayout.pageWidth
    @State private var showDetails = false

    private var entries: [AccessDetails] {
        if case let .resolved(_, _, access, _) = details.inheritance { access } else { [] }
    }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: ViewLayout.sectionSpacing) {
                if let notice, dismissedNotice != notice.id {
                    LinkNoticeBar(notice: notice) { dismissedNotice = notice.id }
                }
                header
                if !details.problems.isEmpty {
                    DetailSection(title: L("Problems from the check")) {
                        ForEach(Array(details.problems.enumerated()), id: \.offset) { _, p in ProblemRow(problem: p, showFile: false) }
                        Button(L("Show Check Report")) { actions.showReport() }.buttonStyle(.link)
                    }
                    .accessibilityIdentifier("resource.problems")
                }
                connectList
                // An empty section is not shown (ADR 0033, section 1).
                if !notes.isEmpty {
                    DetailSection(title: L("Notes")) {
                        ShortList(items: notes, limit: 6) { note in
                            OpenLink(title: D(note.title), symbol: "doc.text", identifier: "resource.note.\(note.path)", keep: { actions.keepDocument(note.path) }) { actions.openDocument(note.path) }
                        }
                    }
                    .accessibilityIdentifier("resource.notes")
                }
                if !details.procedures.isEmpty {
                    DetailSection(title: L("Procedures")) {
                        ForEach(Array(details.procedures.enumerated()), id: \.offset) { _, p in
                            OpenLink(title: D(p.title), symbol: "list.number", identifier: "resource.procedure.\(p.path)", keep: { actions.keepDocument(p.path) }) { actions.openDocument(p.path) }
                        }
                    }
                    .accessibilityIdentifier("resource.procedures")
                }
                addMenu
                DisclosureGroup(L("Details"), isExpanded: $showDetails) {
                    VStack(alignment: .leading, spacing: ViewLayout.sectionSpacing) {
                        accessSection
                        if let fields = details.fields { fieldSections(fields) }
                        childSection
                        DetailSection(title: L("History")) {
                            if details.events.isEmpty {
                                EmptyNote(text: L("No events"))
                            } else {
                                ShortList(items: details.events, limit: 5) { e in EventRow(event: e, showResource: false, actions: actions) }
                            }
                        }
                    }
                    .padding(.top, 8)
                    // Keeps the group's identifier off what is inside it.
                    .accessibilityElement(children: .contain)
                }
                .accessibilityIdentifier("resource.moreDetails")
            }
            .padding(.horizontal, ViewLayout.margin)
            .padding(.vertical, ViewLayout.pageInset)
            .frame(maxWidth: ViewLayout.pageWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("resource.details")
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
        .onAppear { scroll(to: linkedAccess, proxy) }
        .onChange(of: linkedAccess) { _, access in scroll(to: access, proxy) }
        .task(id: details.file) { primaryID = await chooseEntry?(entries) }
        }
    }

    private func scroll(to access: String?, _ proxy: ScrollViewProxy) {
        guard let access else { return }
        proxy.scrollTo("access.\(access)", anchor: .center)
    }

    // MARK: Connect

    /// Whether this resource has a session open now.
    private var hasSession: Bool {
        guard let sessions, let workspaceID else { return false }
        return sessions.isOpen(workspace: workspaceID, file: details.file)
    }

    /// One row for each access entry, each with its Connect. The entry that
    /// Return opens has the prominent one; the others are standard buttons
    /// of the same size (ADR 0033, section 1; HIG, Buttons: one prominent
    /// button per view, distinguished by style, not size).
    @ViewBuilder
    private var connectList: some View {
        switch details.inheritance {
        case let .unavailable(reason):
            Label(unavailableText(reason), systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        case let .resolved(_, _, access, complete):
            let primary = access.first { $0.id == linkedAccess && SessionOpening.opens($0.protocol) }?.id
                ?? primaryID.flatMap { id in access.first { $0.id == id && SessionOpening.opens($0.protocol) }?.id }
                ?? access.first { SessionOpening.opens($0.protocol) }?.id
            VStack(alignment: .leading, spacing: 10) {
                if !complete {
                    Label(L("Some values cannot be known, because a level that could set them cannot be read. Leyline does not guess them."), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("resource.incomplete")
                }
                // Why there is no Connect; "+" below adds an entry (HIG,
                // Writing: a clear next step).
                if access.isEmpty {
                    Text(LS("This resource has no access entries."))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("resource.noAccess")
                }
                ForEach(Array(access.enumerated()), id: \.offset) { _, entry in
                    ConnectRow(entry: entry, linked: entry.id == linkedAccess, prominent: entry.id == primary,
                               open: sessions?.isOpen(workspace: workspaceID ?? UUID(), file: details.file, access: entry.id) ?? false,
                               connect: { newTab in actions.openAccess(details.file, entry.id, newTab) })
                        .id("access.\(entry.id)")
                }
            }
            .accessibilityIdentifier("resource.connect")
        }
    }

    /// The one "+" menu: a note, a procedure or an access entry. Not shown
    /// where nothing can be written.
    @ViewBuilder
    private var addMenu: some View {
        if actions.newNote != nil || actions.newProcedure != nil || actions.addAccess != nil {
            Menu {
                if let add = actions.newNote {
                    Button(LN("New Note…")) { add(details.spaceFolder, details.file) }
                        .accessibilityIdentifier("resource.newNote")
                }
                if let add = actions.newProcedure {
                    Button(LP("New Procedure…")) { add(details.spaceFolder, details.file) }
                        .accessibilityIdentifier("resource.newProcedure")
                }
                if let add = actions.addAccess {
                    Menu(LO("Add Access Entry")) {
                        ForEach(AccessProtocol.allForms, id: \.self) { p in
                            Button(Format.accessProtocol(p)) { add(details.file, p) }
                        }
                    }
                    .accessibilityIdentifier("resource.addAccess")
                }
            } label: {
                Label(L("Add"), systemImage: "plus")
            }
            .menuStyle(.button)
            .fixedSize()
            .help(L("Add a note, a procedure or an access entry"))
            .accessibilityIdentifier("resource.add")
        }
    }

    // MARK: Child resources

    /// The resources under this one, each opening its page, and New
    /// Resource Under where resources can be added.
    @ViewBuilder
    private var childSection: some View {
        let add = canHaveChildren ? actions.newResourceUnder : nil
        if !children.isEmpty || add != nil {
            DetailSection(title: L("Child resources")) {
                if children.isEmpty {
                    EmptyNote(text: L("No resource has this one as its parent."))
                }
                ForEach(children, id: \.file) { child in
                    OpenLink(title: D(child.name),
                             symbol: childSymbol(child),
                             identifier: "resource.child.\(child.file)") { actions.openResource(child.file) }
                }
                if let add {
                    Button(Lf("New Resource Under “%@”…", D(details.name))) { add(details.file) }
                        .buttonStyle(.link)
                        .accessibilityIdentifier("resource.newChild")
                }
            }
            .accessibilityIdentifier("resource.children")
        }
    }

    // MARK: Header

    @ViewBuilder
    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(D(details.name)).font(.largeTitle).accessibilityAddTraits(.isHeader).textSelection(.enabled)
                .accessibilityIdentifier("resource.name")
            if let fields = details.fields {
                // What it is for, as written; without a description, what it
                // is, built from its fields (ADR 0033, section 1).
                if let description = fields.description, !description.isEmpty {
                    Text(SafeText.line(description)).foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("resource.description")
                } else if case let line = ResourceLine.text(for: fields), !line.isEmpty {
                    Text(line).foregroundStyle(.secondary).textSelection(.enabled)
                        .accessibilityIdentifier("resource.line")
                }
                if let address = fields.address {
                    Text(D(address)).textSelection(.enabled).accessibilityIdentifier("resource.address")
                }
                if let workspaceID {
                    ReachabilityLabel(state: ReachabilityCenter.shared.state(workspaceID, resource: resourceID))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("resource.reachability")
                }
                if hasSession {
                    Label(L("Session open"), systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("resource.sessionOpen")
                }
                if fields.status != .active {
                    Label(Format.status(fields.status), systemImage: fields.status == .discovered ? "questionmark.circle" : "info.circle")
                }
                if let source = fields.source {
                    Text(Lf("Generated by %@ (key %@). Change it there: Leyline treats it as read-only.", D(source.system), D(source.key)))
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else {
                Label(L("The file has errors, so only its name and problems are shown."), systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red)
            }
        }
    }

    // MARK: Access entries

    @ViewBuilder
    private var accessSection: some View {
        DetailSection(title: L("Access entries")) {
            switch details.inheritance {
            case let .unavailable(reason):
                Label(unavailableText(reason), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            case let .resolved(space, location, access, _):
                if let problem = space.problem {
                    Text(Lf("The space's defaults cannot be read: %@.", Format.unresolved(problem))).foregroundStyle(.orange)
                }
                if let location, let problem = location.problem {
                    Text(Lf("The location %@ cannot be used: %@.", D(location.id), Format.unresolved(problem))).foregroundStyle(.orange)
                }
                if access.isEmpty { EmptyNote(text: L("No access entries")) }
                ForEach(Array(access.enumerated()), id: \.offset) { _, entry in
                    AccessEntryView(entry: entry, linked: false, prominent: false, labelWidth: accessLabelWidth, valueWidth: ViewLayout.valueWidth(page: pageWidth, label: accessLabelWidth), names: { level in
                        switch level {
                        case .location: location.flatMap { $0.name.map(D) }
                        case .space: space.name.map(D)
                        default: nil
                        }
                    }, connect: nil)
                }
                if !access.isEmpty {
                    Text(L("Values are suggestions from the workspace."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .onPreferenceChange(AccessLabelWidth.self) { accessLabelWidth = $0 }
    }

    private func unavailableText(_ reason: InheritanceUnavailable) -> String {
        switch reason {
        case .fileHasErrors: L("Access entries cannot be shown, because the resource's file has errors.")
        case let .duplicateId(files): Lf("Access entries cannot be shown, because these files have the same id: %@.", files.map(D).joined(separator: ", "))
        case .noId: L("Access entries cannot be shown, because the resource has no id.")
        }
    }

    // MARK: Fields

    @ViewBuilder
    private func fieldSections(_ f: ResourceFields) -> some View {
        DetailSection(title: L("Resource")) {
            FieldGrid {
                FieldRow(label: LO("Type"), value: Format.resourceType(f.resourceType))
                if let category = f.category { FieldRow(label: L("Category"), value: D(category)) }
                if let platform = f.platform { FieldRow(label: L("Platform"), value: D(platform)) }
                if let version = f.version { FieldRow(label: L("Version"), value: D(version)) }
                if let address = f.address { FieldRow(label: L("Address"), value: D(address)) }
                if let model = f.model { FieldRow(label: L("Model"), value: D(model)) }
                if let serial = f.serial { FieldRow(label: L("Serial number"), value: D(serial)) }
                if let colour = f.effectiveColour { FieldRow(label: LO("Colour"), value: colour.name) }
                if !f.macs.isEmpty { FieldRow(label: f.macs.count == 1 ? L("MAC address") : L("MAC addresses"), value: f.macs.map(D).joined(separator: ", ")) }
                if let verified = f.verified { FieldRow(label: L("Confirmed"), value: Format.date(verified)) }
                if !f.tags.isEmpty { FieldRow(label: L("Tags"), value: f.tags.map(D).joined(separator: ", ")) }
            }
            if let parent = f.parent {
                HStack {
                    Text(L("Parent")).foregroundStyle(.secondary)
                    if let file = parent.file {
                        OpenLink(title: D(parent.name ?? parent.id)) { actions.openResource(file) }
                    } else {
                        Text(Lf("%@ (missing)", D(parent.id)))
                    }
                }
            }
        }
        if !f.facts.isEmpty || !f.intended.isEmpty {
            HStack(alignment: .top, spacing: 32) {
                if !f.facts.isEmpty {
                    DetailSection(title: L("Facts")) {
                        FieldGrid { ForEach(Array(f.facts.enumerated()), id: \.offset) { _, fact in FieldRow(label: D(fact.name), value: Format.fact(fact.value)) } }
                    }
                }
                if !f.intended.isEmpty {
                    DetailSection(title: L("Intended state")) {
                        FieldGrid { ForEach(Array(f.intended.enumerated()), id: \.offset) { _, fact in FieldRow(label: D(fact.name), value: Format.fact(fact.value)) } }
                    }
                }
            }
        }
        if !f.links.isEmpty {
            DetailSection(title: L("Links to other spaces")) {
                ForEach(Array(f.links.enumerated()), id: \.offset) { _, link in
                    HStack(alignment: .firstTextBaseline) {
                        Text(Format.relation(link.relation)).foregroundStyle(.secondary)
                        if let file = link.resource.file {
                            OpenLink(title: D(link.resource.name ?? link.resource.id)) { actions.openResource(file) }
                        } else {
                            Text(Lf("%@ (missing)", D(link.resource.id)))
                        }
                        Text(Lf("in %@", D(link.space.name ?? link.space.id))).foregroundStyle(.secondary)
                    }
                }
                Text(L("A link is for information only. It gives no access and is not a route."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if !f.evidence.isEmpty {
            DetailSection(title: L("Evidence")) {
                ForEach(Array(f.evidence.enumerated()), id: \.offset) { _, e in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(Format.date(e.date)) · \(SafeText.line(e.source))").foregroundStyle(.secondary)
                        Text(SafeText.line(e.finding))
                    }
                }
            }
        }
    }
}

/// One access entry: each value, or why it is not set or not known, and where
/// it comes from.
struct AccessEntryView: View {
    let entry: AccessDetails
    /// A link in a note names this entry: it is selected, and says so in
    /// words, not only by its background.
    var linked = false
    /// Its Connect is the prominent button of the page.
    var prominent = false
    /// The width of the label column, shared by all entries of the
    /// resource (HIG, Layout: align labels and values so a person can scan
    /// them; the columns no longer jump between SSH and Web entries).
    var labelWidth: CGFloat = 0
    /// The width of the value column (`ViewLayout.valueWidth(page:label:)`).
    var valueWidth: CGFloat = ViewLayout.valueWidth
    let names: (Level) -> String?
    /// Opens this entry; with `newTab`, in another tab. `nil`: the entry
    /// shows its values only, as in the page's details.
    var connect: ((_ newTab: Bool) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: Format.protocolSymbol(entry.protocol)).accessibilityHidden(true)
                Text(title).font(.body.weight(.semibold))
                if linked {
                    Label(LN("Linked from a note"), systemImage: "link")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let connect, SessionOpening.opens(entry.protocol) {
                    // Never the default button: Return in this view must not
                    // connect by chance. Option opens a new tab, as a
                    // double-click in the sidebar does.
                    Button(L("Connect")) {
                        connect(NSApp.currentEvent?.modifierFlags.contains(.option) ?? false)
                    }
                    .buttonStyle(ProminentWhen(prominent))
                    .controlSize(.small)
                    .padding(.leading, 6)
                    .accessibilityLabel(Lf("Connect %@", SessionOpening.name(entry)))
                    .accessibilityIdentifier("resource.access.\(entry.id).connect")
                }
            }
            if !SessionOpening.opens(entry.protocol) {
                Label(LS("This kind of access entry does not open in this version."), systemImage: "info.circle")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if entry.emergency {
                Label(L("Emergency access: never used automatically, and a person confirms each new connection."), systemImage: "exclamationmark.shield")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if entry.protocol == .vnc {
                Label(L("Opens in Screen Sharing, outside Leyline, for a person only."), systemImage: "arrow.up.forward.app")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if entry.protocol == .telnet {
                Label(L("Plain text, without encryption: Leyline asks before each connection."), systemImage: "lock.open")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                if entry.protocol != .web && entry.protocol != .mcp {
                    row(L("Host"), host, id: "host")
                    row(L("Port"), port, id: "port")
                }
                if let url = entry.url { row(L("URL"), Shown(value: D(url)), id: "url") }
                if let connector = entry.connector { row(L("Connector"), Shown(value: D(connector)), id: "connector") }
                if entry.protocol != .mcp { row(L("Route"), route, id: "route") }
                row(L("Login"), login, id: "login")
                if let identity = entry.identity {
                    if !identity.ssh.isEmpty {
                        row(L("Expected host key"), Shown(value: identity.ssh.map(D).joined(separator: "\n"), about: L("Expected, never trusted: each person confirms it.")), id: "hostKey")
                    }
                    if !identity.tlsSpki.isEmpty {
                        row(L("Expected TLS key"), Shown(value: identity.tlsSpki.map(D).joined(separator: "\n"), about: L("Expected, never trusted: each person confirms it.")), id: "tlsKey")
                    }
                }
            }
        }
        .padding(linked ? 8 : 0)
        .background(linked ? Color.accentColor.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(linked ? .isSelected : [])
        .accessibilityIdentifier(connect == nil ? "resource.access.\(entry.id).values" : "resource.access.\(entry.id)")
    }

    /// One name per entry, as the sidebar, the menus and the tab give it:
    /// its label, or its protocol and id; the symbol before it shows the
    /// protocol (issue #89).
    private var title: String { SessionOpening.name(entry) }

    /// A value, and what is shown on demand: where it comes from, or why it
    /// is not set. A warning is always shown as text, next to the value.
    struct Shown {
        var value: String
        var about: String?
        var warning: String?
    }

    /// A row of three columns: the label, the value, and at the same place
    /// in every row the button that says where the value comes from, if
    /// that adds something (HIG, Layout: a fixed place for a repeated control).
    private func row(_ label: String, _ shown: Shown, id: String) -> some View {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
                .fixedSize()
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: AccessLabelWidth.self, value: proxy.size.width)
                })
                .frame(minWidth: max(labelWidth, ViewLayout.labelWidth), alignment: .trailing)
                .gridColumnAlignment(.trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text(shown.value).textSelection(.enabled)
                if let warning = shown.warning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: valueWidth, alignment: .leading)
            if let about = shown.about {
                SourceButton(label: label, text: about)
                    .accessibilityIdentifier("resource.access.\(entry.id).\(id).source")
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func from(_ source: ValueSource) -> String { Format.source(source, names: names) }

    /// Where a value comes from, only when that is not the entry itself: a
    /// value written on the entry needs no explanation (issue #88).
    private func inherited(_ source: ValueSource) -> String? { source.level == .access ? nil : from(source) }

    private func unknown(_ level: Level) -> Shown {
        Shown(value: L("Unknown"), warning: Lf("Unknown: %@ cannot be read", Format.level(level)))
    }

    private var host: Shown {
        switch entry.host {
        case let .set(value, source): Shown(value: D(value), about: inherited(source))
        case .notSet: Shown(value: L("Not set"), about: L("Neither the entry nor the resource has an address."))
        case let .unknown(level): unknown(level)
        }
    }

    private var port: Shown {
        switch entry.port {
        case let .set(value, source): Shown(value: String(value), about: inherited(source))
        case .notSet:
            // The value says it: nothing more to look up.
            if let standard = InheritedValues.standardPort(entry.protocol) {
                Shown(value: Lf("%@, the %@ default", String(standard), Format.accessProtocol(entry.protocol)))
            } else {
                Shown(value: L("The program’s default"))
            }
        case let .unknown(level): unknown(level)
        }
    }

    /// A route that does not resolve is still the value, and where it is
    /// written matters most then: that is the file to fix.
    static func route(_ route: ResolvedRoute, names: (Level) -> String?) -> Shown {
        switch route {
        case let .set(value, source):
            return Shown(
                value: D(value.name ?? value.id),
                about: source.level == .access ? nil : Format.source(source, names: names),
                warning: value.problem.map { Lf("does not resolve: %@", Format.unresolved($0)) }
            )
        case .notSet: return Shown(value: L("No route"), about: L("No level sets a route, so Leyline connects directly."))
        case let .unknown(level): return Shown(value: L("Unknown"), warning: Lf("Unknown: %@ cannot be read", Format.level(level)))
        }
    }

    private var route: Shown { Self.route(entry.route, names: names) }

    private var login: Shown {
        switch entry.login {
        case let .set(value, source): Shown(value: Format.login(value).joined(separator: "\n"), about: inherited(source))
        case .notSet: Shown(value: L("Chosen when you connect"))
        case let .unknown(level): unknown(level)
        }
    }
}

/// The widest access entry label of a resource.
struct AccessLabelWidth: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// A small button that shows where a value comes from: a help tag on hover,
/// and a popover on click or with the keyboard, so hover is never the only way.
struct SourceButton: View {
    let label: String
    let text: String
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "info.circle")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help(text)
        .accessibilityLabel(Lf("Where %@ comes from", label))
        .accessibilityValue(text)
        .popover(isPresented: $shown, arrowEdge: .trailing) {
            Text(text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 360, alignment: .leading)
                .padding(12)
        }
    }
}

/// A note that names a resource, by its link: its path and title.
struct NoteMention: Hashable {
    let path: String
    let title: String

    /// The notes of the workspace whose text holds the resource's id, which
    /// is what an object link carries. Memory only.
    static func naming(id: String?, in core: OpenWorkspace) -> [NoteMention] {
        guard let id, UUID(uuidString: id) != nil else { return [] }
        var seen = Set<String>()
        return core.search(query: id, limit: 200).hits.compactMap { hit in
            guard hit.kind == .note, seen.insert(hit.file).inserted else { return nil }
            return NoteMention(path: hit.file, title: hit.name ?? hit.file)
        }
    }
}

/// The prominent button style for one button, the plain bordered one for the
/// others.
struct ProminentWhen: PrimitiveButtonStyle {
    let prominent: Bool
    init(_ prominent: Bool) { self.prominent = prominent }

    func makeBody(configuration: Configuration) -> some View {
        if prominent {
            Button(configuration).buttonStyle(.borderedProminent)
        } else {
            Button(configuration).buttonStyle(.bordered)
        }
    }
}

/// One access entry in the page's list: its name and where it connects, and
/// Connect. The prominent Connect is the one that Return opens; the others
/// are standard buttons of the same size (HIG, Buttons).
struct ConnectRow: View {
    let entry: AccessDetails
    var linked = false
    var prominent = false
    /// A session of this entry is open.
    var open = false
    let connect: (_ newTab: Bool) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: Format.protocolSymbol(entry.protocol)).accessibilityHidden(true)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(SessionOpening.name(entry)).font(.body.weight(.semibold))
                    if linked {
                        Label(LN("Linked from a note"), systemImage: "link").font(.caption).foregroundStyle(.secondary)
                    }
                    if open { Text(L("open")).font(.caption).foregroundStyle(.secondary) }
                }
                if let place = SessionOpening.place(entry) {
                    Text(place).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if entry.emergency {
                    Label(L("Emergency access: never used automatically, and a person confirms each new connection."), systemImage: "exclamationmark.shield")
                        .font(.callout).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !SessionOpening.opens(entry.protocol) {
                    Text(LS("This kind of access entry does not open in this version."))
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if SessionOpening.opens(entry.protocol) {
                // Return connects the prominent entry; a click on any button
                // does too, and Option opens a new tab.
                Button(L("Connect")) { connect(NSApp.currentEvent?.modifierFlags.contains(.option) ?? false) }
                    .buttonStyle(ProminentWhen(prominent))
                    .keyboardShortcut(prominent ? .defaultAction : nil)
                    .frame(minWidth: 96)
                    .accessibilityLabel(Lf("Connect %@", SessionOpening.name(entry)))
                    .accessibilityIdentifier("resource.access.\(entry.id).connect")
            }
        }
        .padding(linked ? 8 : 0)
        .background(linked ? Color.accentColor.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(linked ? .isSelected : [])
        .accessibilityIdentifier("resource.access.\(entry.id)")
    }
}

/// Which sessions are open in the window, for the state under a resource's
/// name. The window keeps it up to date.
@MainActor @Observable
final class OpenSessions {
    private(set) var entries: Set<String> = []

    private static func key(_ workspace: UUID, _ file: String, _ access: String) -> String { "\(workspace)|\(file)|\(access)" }

    func update(_ open: [(workspace: UUID, file: String, access: String)]) {
        let now = Set(open.map { Self.key($0.workspace, $0.file, $0.access) })
        if now != entries { entries = now }
    }

    func isOpen(workspace: UUID, file: String, access: String) -> Bool { entries.contains(Self.key(workspace, file, access)) }

    func isOpen(workspace: UUID, file: String) -> Bool {
        entries.contains { $0.hasPrefix("\(workspace)|\(file)|") }
    }
}

/// The line under a resource's name: its type, category, platform with
/// version, and its parent; a part that is empty is left out.
enum ResourceLine {
    static func text(for f: ResourceFields) -> String {
        text(type: Format.resourceType(f.resourceType), category: f.category, platform: f.platform, version: f.version,
             parent: f.parent.map { $0.name ?? $0.id })
    }

    static func text(type: String, category: String?, platform: String?, version: String?, parent: String?) -> String {
        var parts = [type]
        if let category { parts.append(D(category)) }
        let system = [platform, version].compactMap { $0 }.map(D).joined(separator: " ")
        if !system.isEmpty { parts.append(system) }
        if let parent { parts.append(Lf("on %@", D(parent))) }
        return parts.joined(separator: " · ")
    }
}
