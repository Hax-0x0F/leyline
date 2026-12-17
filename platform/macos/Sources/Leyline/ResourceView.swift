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
    @State private var dismissedNotice: UUID?
    /// The widest label of all access entries: every entry's labels take
    /// this width, so the values line up from one entry to the next.
    @State private var accessLabelWidth: CGFloat = 0
    /// The page's width, so the access entries' value column fits a narrow tab.
    @State private var pageWidth: CGFloat = ViewLayout.pageWidth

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
                DetailSection(title: L("Notes")) {
                    if notes.isEmpty {
                        EmptyNote(text: L("No note names this resource."))
                    } else {
                        ShortList(items: notes, limit: 6) { note in
                            OpenLink(title: D(note.title), symbol: "doc.text", identifier: "resource.note.\(note.path)", keep: { actions.keepDocument(note.path) }) { actions.openDocument(note.path) }
                        }
                    }
                    if let add = actions.newNote {
                        Button(LN("New Note…")) { add(details.spaceFolder, details.file) }
                            .buttonStyle(.link)
                            .accessibilityIdentifier("resource.newNote")
                    }
                }
                DetailSection(title: L("Procedures")) {
                    if details.procedures.isEmpty {
                        EmptyNote(text: L("No procedure names this resource or its platform."))
                    } else {
                        ForEach(Array(details.procedures.enumerated()), id: \.offset) { _, p in
                            OpenLink(title: D(p.title), symbol: "list.number", identifier: "resource.procedure.\(p.path)", keep: { actions.keepDocument(p.path) }) { actions.openDocument(p.path) }
                        }
                    }
                    if let add = actions.newProcedure {
                        Button(LPf("New Procedure for “%@”…", D(details.name))) { add(details.spaceFolder, details.file) }
                            .buttonStyle(.link)
                            .accessibilityIdentifier("resource.newProcedure")
                    }
                }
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
        }
    }

    private func scroll(to access: String?, _ proxy: ScrollViewProxy) {
        guard let access else { return }
        proxy.scrollTo("access.\(access)", anchor: .center)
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
                             symbol: Format.resourceSymbol(category: child.category, type: child.resourceType),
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
            if let fields = details.fields {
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
            case let .resolved(space, location, access, complete):
                if !complete {
                    Label(L("Some values cannot be known, because a level that could set them cannot be read. Leyline does not guess them."), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("resource.incomplete")
                }
                if let problem = space.problem {
                    Text(Lf("The space's defaults cannot be read: %@.", Format.unresolved(problem))).foregroundStyle(.orange)
                }
                if let location, let problem = location.problem {
                    Text(Lf("The location %@ cannot be used: %@.", D(location.id), Format.unresolved(problem))).foregroundStyle(.orange)
                }
                if access.isEmpty {
                    EmptyNote(text: L("No access entries"))
                    if let add = actions.addAccess {
                        // Adds the entry in the form, which opens at once;
                        // nothing is written before Save.
                        Menu(LO("Add Access Entry")) {
                            ForEach(AccessProtocol.allForms, id: \.self) { p in
                                Button(Format.accessProtocol(p)) { add(details.file, p) }
                            }
                        }
                        .fixedSize()
                        .accessibilityIdentifier("resource.addAccess")
                    }
                }
                // The entry a link names, else the first that opens, has the
                // prominent Connect: one likely action (HIG, Buttons).
                let primary = access.first { $0.id == linkedAccess && SessionOpening.opens($0.protocol) }?.id
                    ?? access.first { SessionOpening.opens($0.protocol) }?.id
                ForEach(Array(access.enumerated()), id: \.offset) { _, entry in
                    AccessEntryView(entry: entry, linked: entry.id == linkedAccess, prominent: entry.id == primary, labelWidth: accessLabelWidth, valueWidth: ViewLayout.valueWidth(page: pageWidth, label: accessLabelWidth), names: { level in
                        switch level {
                        case .location: location.flatMap { $0.name.map(D) }
                        case .space: space.name.map(D)
                        default: nil
                        }
                    }, connect: { newTab in actions.openAccess(details.file, entry.id, newTab) })
                    .id("access.\(entry.id)")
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
                if !f.macs.isEmpty { FieldRow(label: L("MAC addresses"), value: f.macs.map(D).joined(separator: ", ")) }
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
    /// Opens this entry; with `newTab`, in another tab.
    var connect: (_ newTab: Bool) -> Void = { _ in }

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
                if SessionOpening.opens(entry.protocol) {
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
        .accessibilityIdentifier("resource.access.\(entry.id)")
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
