import LeylineFFI
import LeylineKit
import Observation
import SwiftUI

// MARK: - Values as read

/// The value read where the typed one equals it once both are trimmed.
private func untouched(_ typed: String?, _ read: String?) -> String? {
    typed == read.flatMap(FormText.optional) ? read : typed
}

private func untouchedName(_ typed: String, _ read: String) -> String {
    typed == read.trimmingCharacters(in: .whitespacesAndNewlines) ? read : typed
}

private func untouchedTags(_ typed: [String], _ read: [String]) -> [String] {
    typed == FormText.tags(FormText.tagsText(read)) ? read : typed
}

extension ResourceForm {
    /// This form with every text that the person did not change as `read`
    /// has it.
    func keepingUntouched(_ read: ResourceForm) -> ResourceForm {
        var form = self
        form.name = untouchedName(name, read.name)
        form.category = untouched(category, read.category)
        form.platform = untouched(platform, read.platform)
        form.version = untouched(version, read.version)
        form.model = untouched(model, read.model)
        form.serial = untouched(serial, read.serial)
        form.address = untouched(address, read.address)
        form.description = untouched(description, read.description)
        form.tags = untouchedTags(tags, read.tags)
        form.access = access.map { entry in
            guard let id = entry.id, let old = read.access.first(where: { $0.id == id }) else { return entry }
            var kept = entry
            kept.label = untouched(entry.label, old.label)
            kept.host = untouched(entry.host, old.host)
            kept.url = untouched(entry.url, old.url)
            kept.route = untouched(entry.route, old.route)
            kept.connector = untouched(entry.connector, old.connector)
            return kept
        }
        return form
    }
}

extension SpaceForm {
    /// This form with every text that the person did not change as `read`
    /// has it.
    func keepingUntouched(_ read: SpaceForm) -> SpaceForm {
        var form = self
        form.name = untouchedName(name, read.name)
        form.description = untouched(description, read.description)
        form.tags = untouchedTags(tags, read.tags)
        form.defaults = defaults.map { row in
            guard let old = read.defaults.first(where: { $0.protocol == row.protocol }) else { return row }
            var kept = row
            kept.route = untouched(row.route, old.route)
            return kept
        }
        return form
    }
}

// MARK: - Rows the form edits

/// An access entry while it is edited. `uid` keeps SwiftUI's rows stable
/// when entries are added or removed; the port is kept as typed.
struct AccessRow: Identifiable, Equatable {
    let uid = UUID()
    /// The entry's id in the file, or `nil` for a new one.
    var entryID: String?
    var proto: AccessProtocol
    var label = ""
    var host = ""
    var portText = ""
    var url = ""
    var route = ""
    var connector = ""
    var emergency = false
    var login: LoginSuggestion?

    var id: UUID { uid }

    init(_ form: AccessForm) {
        entryID = form.id
        proto = form.protocol
        label = form.label ?? ""
        host = form.host ?? ""
        portText = FormText.portText(form.port)
        url = form.url ?? ""
        route = form.route ?? ""
        connector = form.connector ?? ""
        emergency = form.emergency
        login = form.login
    }

    init(new proto: AccessProtocol) {
        self.proto = proto
    }

    var form: AccessForm {
        let port: UInt16? = if case let .value(p) = FormText.port(portText) { p } else { nil }
        return AccessForm(
            id: entryID, label: FormText.optional(label), protocol: proto, host: FormText.optional(host), port: port,
            url: FormText.optional(url), login: login, route: FormText.optional(route),
            connector: FormText.optional(connector), emergency: emergency
        )
    }
}

/// A link to a resource in another space, while it is edited. A new one
/// has no resource until the person picks one.
struct LinkRow: Identifiable, Equatable {
    let uid = UUID()
    var relation: Relation
    /// The linked resource and its space, as ids.
    var target: LinkTarget?

    var id: UUID { uid }

    init(_ form: ResourceLinkForm) {
        relation = form.relation
        target = LinkTarget(space: form.space, resource: form.resource)
    }

    init(new relation: Relation) {
        self.relation = relation
    }

    /// The link as saved, or `nil` while it names no resource.
    var form: ResourceLinkForm? {
        target.map { ResourceLinkForm(relation: relation, space: $0.space, resource: $0.resource) }
    }
}

/// A resource in another space, by the ids that a link names.
struct LinkTarget: Hashable {
    let space: String
    let resource: String
}

/// The defaults of one protocol in a space, while they are edited.
struct DefaultRow: Identifiable, Equatable {
    let uid = UUID()
    var proto: AccessProtocol
    var portText = ""
    var route = ""
    var login: LoginSuggestion?

    var id: UUID { uid }

    init(_ d: ProtocolDefault) {
        proto = d.protocol
        portText = FormText.portText(d.port)
        route = d.route ?? ""
        login = d.login
    }

    init(new proto: AccessProtocol) { self.proto = proto }

    var form: ProtocolDefault {
        let port: UInt16? = if case let .value(p) = FormText.port(portText) { p } else { nil }
        return ProtocolDefault(protocol: proto, login: login, port: port, route: FormText.optional(route))
    }

    /// The core takes no port or login in the defaults of a protocol that
    /// does not inherit them; a row that has one shows it, to remove it.
    var showsPort: Bool { InheritedValues.inheritsPortAndLogin(proto) || FormText.optional(portText) != nil }
    var showsLogin: Bool { InheritedValues.inheritsPortAndLogin(proto) || login != nil }

    /// The core writes no defaults for a protocol with nothing set.
    var isEmpty: Bool {
        FormText.optional(portText) == nil && FormText.optional(route) == nil && login == nil
    }
}

/// What a login field can offer: slots, entries of unlocked vaults, locked
/// vaults and the agent's keys. Metadata only, never a secret.
struct LoginChoices: Equatable {
    var slots: [String] = []
    var entries: [PickerEntry] = []
    var emergencyEntries: [PickerEntry] = []
    var lockedVaults: [String] = []
    var keys: [SSHPublicKey] = []
    var loaded = false
}

// MARK: - The form's model

/// A space or resource while it is edited. The form holds the fields of the
/// core's form (ADR 0023) as typed; `form` builds what is saved.
@MainActor
@Observable
final class ObjectFormModel {
    enum Kind: Equatable {
        case resource(file: String)
        case space(folder: String)
        /// A location's file. Its form has a space's fields
        /// (`ObjectFormValue.space`).
        case location(file: String)
    }

    let kind: Kind
    /// Whether New Location… in the pop-up is saving a location.
    var locationAdding = false

    /// Whether `path` is a space's own file; any other file of a space
    /// folder that a form saves is a location's.
    nonisolated static func isSpaceFile(_ path: String) -> Bool { path.hasSuffix("/space.yml") }

    /// The space folder of a location's file, `spaces/<space>/locations/…`.
    nonisolated static func spaceFolder(ofLocation file: String) -> String? {
        let parts = file.split(separator: "/").map(String.init)
        return parts.count > 1 && parts[0] == "spaces" ? parts[1] : nil
    }
    /// The form that editing started from, as the core gave it, and its
    /// version on disk.
    private(set) var base: ObjectFormValue
    private(set) var version: String

    // Resource fields.
    var name = ""
    var resourceType: ResourceType = .device
    var status: ResourceStatus = .active
    var category = ""
    var platform = ""
    var softwareVersion = ""
    var model = ""
    var serial = ""
    var location: String?
    var parent: String?
    var address = ""
    var tags = ""
    var access: [AccessRow] = []
    var links: [LinkRow] = []
    /// The short line under the name, and the colour (ADR 0033).
    var descriptionText = ""
    var colour: Colour?
    // Space fields.
    var defaults: [DefaultRow] = []

    /// Errors from the core's checks, placed at their fields by pointer.
    var problems: [Problem] = []
    /// Pointers of fields that looked like secrets at the last save.
    var suspected: Set<String> = []
    /// A message above the form, such as entries whose changes could not be
    /// reapplied after a conflict.
    var notice: String?
    var saving = false
    /// A new object: its form says which workspace it goes to, and a new
    /// resource or location has the space as a field.
    var isNew = false
    var workspaceName = ""
    /// The spaces to choose from, and the chosen one (a new resource or
    /// location only).
    var spaces: [(folder: String, name: String)] = []
    var spaceFolder: String?
    /// Messages that the shell finds before the core is asked, by pointer,
    /// such as an empty name; the person's next change to the field clears
    /// its message.
    var localProblems: [String: String] = [:]
    var choices = LoginChoices()
    /// Locations and resources of the space, for the pop-ups: id and name.
    var locations: [(id: String, name: String)] = []
    var resources: [(id: String, name: String)] = []
    /// The other spaces of the workspace and their resources, for links.
    var linkChoices: [(space: String, name: String, resources: [(id: String, name: String)])] = []
    /// The saved file's access entries as the core resolves them, and the
    /// space's defaults (`nil` if `space.yml` cannot be read), for what an
    /// empty field will use.
    var savedAccess: [AccessDetails] = []
    var spaceDefaults: [ProtocolDefault]? = []
    /// Categories and platforms that resources of the workspace have.
    var categories: [String] = []
    var platforms: [String] = []
    /// The name of the route of this space with an id.
    var routeName: (String) -> String? = { _ in nil }
    /// The routes of this space, by name, for the Route pop-ups.
    var routes: [(id: String, name: String)] = []

    init(kind: Kind, form: ObjectFormValue, version: String) {
        self.kind = kind
        base = form
        self.version = version
        load(form)
    }

    /// Starts again from a form: after a conflict, the one read from disk as
    /// the base, with the person's changes reapplied as the fields.
    func reset(base: ObjectFormValue, version: String, fields: ObjectFormValue) {
        self.base = base
        self.version = version
        problems = []
        suspected = []
        load(fields)
    }

    private func load(_ form: ObjectFormValue) {
        switch form {
        case let .resource(r):
            name = r.name
            descriptionText = r.description ?? ""
            colour = r.colour
            resourceType = r.resourceType
            status = r.status
            category = r.category ?? ""
            platform = r.platform ?? ""
            softwareVersion = r.version ?? ""
            model = r.model ?? ""
            serial = r.serial ?? ""
            location = r.location
            parent = r.parent
            address = r.address ?? ""
            tags = FormText.tagsText(r.tags)
            access = r.access.map(AccessRow.init)
            links = r.links.map(LinkRow.init)
        case let .space(s):
            name = s.name
            descriptionText = s.description ?? ""
            colour = s.colour
            tags = FormText.tagsText(s.tags)
            defaults = s.defaults.map(DefaultRow.init)
        }
    }

    /// The form as it would be saved. A text that is the one read once
    /// outer white space is dropped on both sides is sent as read: the form
    /// trims what is typed, and a value written by hand with outer spaces
    /// must not count as a change or be rewritten (ADR 0023).
    var form: ObjectFormValue {
        switch (typed, base) {
        case let (.resource(r), .resource(read)): .resource(r.keepingUntouched(read))
        case let (.space(s), .space(read)): .space(s.keepingUntouched(read))
        default: typed
        }
    }

    /// The form as typed, trimmed.
    private var typed: ObjectFormValue {
        switch kind {
        case .resource:
            .resource(ResourceForm(
                name: name.trimmingCharacters(in: .whitespacesAndNewlines), resourceType: resourceType,
                description: FormText.optional(descriptionText), colour: colour,
                category: FormText.optional(category), platform: FormText.optional(platform),
                version: FormText.optional(softwareVersion), model: FormText.optional(model),
                serial: FormText.optional(serial), status: status, location: location, parent: parent,
                address: FormText.optional(address), tags: FormText.tags(tags), access: access.map(\.form),
                links: links.compactMap(\.form)
            ))
        case .space, .location:
            .space(SpaceForm(
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                description: FormText.optional(descriptionText), colour: colour, tags: FormText.tags(tags),
                defaults: defaults.map(\.form)
            ))
        }
    }

    var accessForms: [AccessForm] { access.map(\.form) }

    private var baseResource: ResourceForm? {
        if case let .resource(r) = base { r } else { nil }
    }

    /// What is known about where an entry's empty fields get their values.
    /// The core's resolution of the saved entry counts only while the form
    /// has its protocol and the resource's location.
    func inheriting(_ row: AccessRow) -> InheritedValues.Context {
        let saved = location == baseResource?.location
            ? savedAccess.first { $0.id == row.entryID && $0.protocol == row.proto } : nil
        return InheritedValues.Context(saved: saved, hasLocation: location != nil, space: spaceDefaults)
    }

    /// Model and serial number belong to a device. A service shows them
    /// only if its file has them or something is typed in them.
    var showsDeviceFields: Bool {
        resourceType == .device
            || [model, serial, baseResource?.model, baseResource?.serial].contains { $0.flatMap(FormText.optional) != nil }
    }

    /// A web entry opens its URL. It shows a host and port only if it has
    /// them already, so that they can be removed.
    func showsAddressFields(_ row: AccessRow) -> Bool {
        switch row.proto {
        case .mcp: return false
        case .web:
            let read = baseResource?.access.first { $0.id != nil && $0.id == row.entryID }
            return FormText.optional(row.host) != nil || FormText.optional(row.portText) != nil
                || read?.host != nil || read?.port != nil
        default: return true
        }
    }

    /// Whether the form differs from the one editing started from, or holds
    /// a port that is not a number.
    var isDirty: Bool { form != base || !portProblems.isEmpty || !linkProblems.isEmpty }

    /// Links that name no resource yet: checked here, before anything is
    /// sent, because the form leaves them out.
    var linkProblems: [String] {
        links.indices.filter { links[$0].target == nil }.map { FieldPointer.object("links") + "/\($0)" }
    }

    /// The name of a linked resource and its space, if the workspace has
    /// them.
    func linkName(_ target: LinkTarget) -> (space: String, resource: String)? {
        guard let space = linkChoices.first(where: { $0.space == target.space }),
              let resource = space.resources.first(where: { $0.id == target.resource }) else { return nil }
        return (space.name, resource.name)
    }

    /// Fields whose typed port is not a number from 1 to 65535: checked here,
    /// before anything is sent, because the form holds a number.
    var portProblems: [String] {
        var found: [String] = []
        for (i, row) in access.enumerated() where FormText.port(row.portText) == .invalid {
            found.append(FieldPointer.access(i, "port"))
        }
        for row in defaults where FormText.port(row.portText) == .invalid {
            found.append(FieldPointer.defaults(row.proto, "port"))
        }
        return found
    }

    /// Every field the form shows, by pointer, to place problems.
    var fieldPointers: [String] {
        switch kind {
        case .resource:
            var all = ["name", "description", "colour", "type", "category", "platform", "version", "model", "serial", "status", "location",
                       "parent", "address", "tags", "access", "links"].map(FieldPointer.object)
            for i in links.indices { all.append(FieldPointer.object("links") + "/\(i)") }
            for i in access.indices {
                all.append(FieldPointer.access(i))
                for key in ["label", "protocol", "host", "port", "url", "route", "connector", "emergency", "login"] {
                    all.append(FieldPointer.access(i, key))
                }
            }
            return all
        case .space, .location:
            var all = ["name", "description", "colour", "tags", "defaults"].map(FieldPointer.object)
            for row in defaults {
                all.append(FieldPointer.defaults(row.proto))
                for key in ["port", "route", "login"] { all.append(FieldPointer.defaults(row.proto, key)) }
            }
            return all
        }
    }

    /// The problems shown at a field.
    func problems(at pointer: String) -> [Problem] {
        let fields = fieldPointers
        return problems.filter { FieldPointer.owner(of: $0.pointer ?? "", in: fields) == pointer }
    }

    /// Problems that no field of the form shows: at the top.
    var unplacedProblems: [Problem] {
        let fields = fieldPointers
        return problems.filter { FieldPointer.owner(of: $0.pointer ?? "", in: fields) == nil }
    }

    /// Pointers of the fields that differ from the base form, for the Debug
    /// bridge. Values are never logged.
    var changedPointers: [String] {
        switch (form, base) {
        case let (.resource(a), .resource(b)):
            var changed: [String] = []
            let pairs: [(String, Bool)] = [
                ("name", a.name != b.name), ("type", a.resourceType != b.resourceType), ("category", a.category != b.category),
                ("platform", a.platform != b.platform), ("version", a.version != b.version), ("model", a.model != b.model),
                ("serial", a.serial != b.serial), ("status", a.status != b.status), ("location", a.location != b.location),
                ("parent", a.parent != b.parent), ("address", a.address != b.address), ("tags", a.tags != b.tags),
                ("description", a.description != b.description), ("colour", a.colour != b.colour),
            ]
            changed += pairs.filter(\.1).map { FieldPointer.object($0.0) }
            if a.access != b.access { changed.append(FieldPointer.object("access")) }
            if a.links != b.links { changed.append(FieldPointer.object("links")) }
            return changed
        case let (.space(a), .space(b)):
            let pairs: [(String, Bool)] = [
                ("name", a.name != b.name), ("description", a.description != b.description), ("tags", a.tags != b.tags),
                ("colour", a.colour != b.colour), ("defaults", a.defaults != b.defaults),
            ]
            return pairs.filter(\.1).map { FieldPointer.object($0.0) }
        default:
            return []
        }
    }

    /// Protocols that have no defaults yet, for Add Defaults.
    var protocolsWithoutDefaults: [AccessProtocol] {
        AccessProtocol.allForms.filter { p in p != .mcp && !defaults.contains { $0.proto == p } }
    }
}

/// A space's, location's or resource's form, as the core takes it. A
/// location has a space's fields, so its form is a `SpaceForm` too.
enum ObjectFormValue: Equatable {
    case resource(ResourceForm)
    case space(SpaceForm)
}

// MARK: - Views

/// The form of a space or resource, in its tab. Every control is named by
/// its field's pointer for accessibility and the Debug bridge, and the core's
/// problems are shown under the field they name.
struct ObjectFormView: View {
    @Bindable var model: ObjectFormModel
    /// Called when a new object's space is chosen again.
    var spaceChanged: (() -> Void)?
    @FocusState private var nameFocused: Bool
    /// Unlocks a vault, to choose one of its entries.
    var unlock: (String) -> Void = { _ in }
    /// Searches the unlocked vaults' entries.
    var search: (String) -> Void = { _ in }
    /// New Location… in the Location pop-up: makes a location and chooses
    /// it (issue #92). `nil` hides the item.
    var newLocation: (() -> Void)?

    /// The pop-up item that makes a new location; never an id.
    static let newLocationTag = "\u{0}new-location"

    var body: some View {
        Form {
            if model.isNew {
                Section {
                    Text(LOf("It will be saved in the workspace “%@”.", model.workspaceName))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("object.workspace")
                }
            }
            if let notice = model.notice {
                Section {
                    Label(notice, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("object.notice")
                }
            }
            if !model.unplacedProblems.isEmpty {
                Section(LO("Problems")) {
                    ForEach(Array(model.unplacedProblems.enumerated()), id: \.offset) { _, p in ProblemRow(problem: p, showFile: false) }
                }
                .accessibilityIdentifier("object.problems")
            }
            switch model.kind {
            case .resource: resourceSections
            case .space: spaceSections(location: false)
            case .location: spaceSections(location: true)
            }
        }
        .formStyle(.grouped)
        // Every field looks like one that can be typed in, also when empty,
        // in one style (ADR 0033, issue #87; HIG, Text fields).
        .textFieldStyle(.roundedBorder)
        .disabled(model.saving)
        .accessibilityIdentifier("object.form")
        .onAppear {
            // A new object's form opens with the cursor in Name.
            guard model.isNew else { return }
            DispatchQueue.main.async { nameFocused = true }
        }
        .onChange(of: model.name) { model.localProblems["/name"] = nil }
    }

    /// What an access entry is, shown where the form first names one.
    private static var accessEntryHelp: String {
        LO("An access entry is one way to connect to the resource, such as SSH or a web page.")
    }

    private func help(_ text: String, _ identifier: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(identifier)
    }

    // MARK: Resource

    /// The access entries come right after the address they use; what says
    /// more about the resource follows them.
    @ViewBuilder
    private var resourceSections: some View {
        Section(LO("Resource")) {
            help(LO("A resource is a device or a service that you keep in Leyline."), "object.resourceHelp")
            field("name") { TextField(LO("Name"), text: $model.name).focused($nameFocused) }
            spaceField
            field("type", help: LO("A device is a machine, physical or virtual. A service is something that runs on one, such as a website.")) {
                Picker(LO("Type"), selection: $model.resourceType) {
                    Text(Format.resourceType(.device)).tag(ResourceType.device)
                    Text(Format.resourceType(.service)).tag(ResourceType.service)
                }
            }
            field("status") {
                Picker(LO("Status"), selection: $model.status) {
                    ForEach([ResourceStatus.active, .planned, .discovered, .retired], id: \.self) { s in
                        Text(Format.status(s)).tag(s)
                    }
                }
            }
            field("address") { TextField(LO("Address"), text: $model.address, prompt: Text(verbatim: "192.0.2.10")) }
        }
        ForEach($model.access) { $row in
            let index = model.access.firstIndex { $0.uid == row.uid } ?? 0
            AccessRowSection(model: model, row: $row, index: index, unlock: unlock, search: search,
                             explanation: index == 0 ? Self.accessEntryHelp : nil)
        }
        Section {
            if model.access.isEmpty { help(Self.accessEntryHelp, "object.access.help") }
            Menu(LO("Add Access Entry")) {
                ForEach(AccessProtocol.allForms, id: \.self) { p in
                    Button(Format.accessProtocol(p)) { model.access.append(AccessRow(new: p)) }
                }
            }
            .accessibilityIdentifier("object.access.add")
            Text(LO("Access entries keep their order. A new one is added at the end."))
                .font(.callout).foregroundStyle(.secondary)
        }
        Section(LO("Details")) {
            descriptionField
            colourField(none: LO("Same as the location or space"))
            field("category", help: LO("The kind of thing, such as router or server. It picks the icon in the sidebar.")) {
                comboBox(LO("Category"), text: $model.category, choices: model.categories, key: "category")
            }
            field("platform", help: LO("The system it runs, such as routeros or linux. Procedures name their platforms with exactly this spelling.")) {
                comboBox(LO("Platform"), text: $model.platform, choices: model.platforms, key: "platform")
            }
            field("version") { TextField(LO("Version"), text: $model.softwareVersion) }
            if model.showsDeviceFields {
                field("model") { TextField(LO("Model"), text: $model.model) }
                field("serial") { TextField(LO("Serial number"), text: $model.serial) }
            }
            field("location") { locationPicker }
            field("parent") { idPicker(LO("Parent"), selection: $model.parent, choices: model.resources) }
            field("tags", help: LO("Separate tags with commas.")) { TextField(LO("Tags"), text: $model.tags) }
        }
        linkSection
    }

    // MARK: Links

    /// Links to resources in other spaces of the workspace: added, changed
    /// and removed here, kept in their order (ADR 0023).
    private var linkSection: some View {
        Section {
            ForEach($model.links) { $row in
                let index = model.links.firstIndex { $0.uid == row.uid } ?? 0
                LinkRowView(model: model, row: $row, index: index)
            }
            Button(LO("Add Link")) { model.links.append(LinkRow(new: .runsOn)) }
                .disabled(model.linkChoices.allSatisfy(\.resources.isEmpty))
                .accessibilityIdentifier("object.links.add")
            Text(model.linkChoices.allSatisfy(\.resources.isEmpty)
                ? LO("No other space of this workspace has a resource to link to.")
                : L("A link is for information only. It gives no access and is not a route."))
                .font(.callout).foregroundStyle(.secondary)
        } header: {
            Text(L("Links to other spaces")).accessibilityIdentifier("object.links")
        }
    }

    // MARK: Space

    @ViewBuilder
    private func spaceSections(location: Bool) -> some View {
        Section(location ? LO("Location") : LO("Space")) {
            field("name") { TextField(LO("Name"), text: $model.name).focused($nameFocused) }
            if location { spaceField }
            descriptionField
            colourField(none: location ? LO("Same as the space") : LO("None"))
            field("tags", help: LO("Separate tags with commas.")) { TextField(LO("Tags"), text: $model.tags) }
        }
        ForEach($model.defaults) { $row in
            DefaultRowSection(model: model, row: $row, unlock: unlock, search: search)
        }
        Section {
            Menu(LO("Add Defaults")) {
                ForEach(model.protocolsWithoutDefaults, id: \.self) { p in
                    Button(Format.accessProtocol(p)) { model.defaults.append(DefaultRow(new: p)) }
                }
            }
            .disabled(model.protocolsWithoutDefaults.isEmpty)
            .accessibilityIdentifier("object.defaults.add")
            Text(location
                ? LO("Access entries of resources at this location use these values when they set none of their own, before the space’s.")
                : LO("Access entries in this space use these values when they set none of their own."))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var descriptionField: some View {
        field("description", help: LO("A short line under the name that says what it is for.")) {
            // A wrapped paragraph reads from the left, unlike a short value
            // at the end of its row (HIG, Text fields). A grouped form
            // aligns a titled field to the end whatever it is told, so the
            // title is the row's own.
            LabeledContent(LO("Description")) {
                TextField(LO("Description"), text: $model.descriptionText, axis: .vertical).lineLimit(1 ... 6)
                    .labelsHidden()
                    .multilineTextAlignment(.leading)
            }
        }
    }

    private func colourField(none: String) -> some View {
        field("colour", help: LO("It tints the icon in the sidebar and draws a bar on the tab. Leyline gives no colour a meaning.")) {
            ColourPicker(colour: $model.colour, none: none)
        }
    }

    /// The space of a new resource or location. A saved one stays in its space.
    @ViewBuilder
    private var spaceField: some View {
        if model.isNew, !model.spaces.isEmpty {
            LabeledContent(LO("Space")) {
                Picker(LO("Space"), selection: $model.spaceFolder) {
                    ForEach(model.spaces, id: \.folder) { s in Text(D(s.name)).tag(String?.some(s.folder)) }
                }
                .labelsHidden()
                .accessibilityIdentifier("object.field.space")
                .accessibilityLabel(LO("Space"))
            }
            .onChange(of: model.spaceFolder) { spaceChanged?() }
        }
    }

    private func field<Content: View>(_ key: String, help: String? = nil, @ViewBuilder _ content: @escaping () -> Content) -> some View {
        FieldView(model: model, pointer: FieldPointer.object(key), help: help, content: content)
    }

    private func comboBox(_ title: String, text: Binding<String>, choices: [String], key: String) -> some View {
        LabeledContent(title) {
            ComboBox(label: title, text: text, choices: choices,
                     identifier: "object.field.\(FieldPointer.object(key))")
        }
    }

    /// The Location pop-up, with New Location… at its end (HIG, Pop-up
    /// buttons: an item that adds a choice). Choosing it keeps the location
    /// as it was until the new one is saved.
    private var locationPicker: some View {
        Picker(LO("Location"), selection: $model.location) {
            Text(LO("None")).tag(String?.none)
            if let current = model.location, current != Self.newLocationTag, !model.locations.contains(where: { $0.id == current }) {
                Text(LOf("Unknown (%@)", D(current))).tag(String?.some(current))
            }
            ForEach(model.locations, id: \.id) { c in Text(D(c.name)).tag(String?.some(c.id)) }
            if newLocation != nil {
                Divider()
                Text(LO("New Location…")).tag(String?.some(Self.newLocationTag))
            }
        }
        .onChange(of: model.location) { old, new in
            guard new == Self.newLocationTag else { return }
            model.location = old
            newLocation?()
        }
    }

    private func idPicker(_ title: String, selection: Binding<String?>, choices: [(id: String, name: String)]) -> some View {
        Picker(title, selection: selection) {
            Text(LO("None")).tag(String?.none)
            if let current = selection.wrappedValue, !choices.contains(where: { $0.id == current }) {
                Text(LOf("Unknown (%@)", D(current))).tag(String?.some(current))
            }
            ForEach(choices, id: \.id) { c in Text(D(c.name)).tag(String?.some(c.id)) }
        }
    }
}

/// A field with the problems that the core found in it, and whether it
/// looked like a secret.
struct FieldView<Content: View>: View {
    let model: ObjectFormModel
    let pointer: String
    var help: String?
    /// What the shell can say about the value, above the field's help.
    var note: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        let problems = model.problems(at: pointer)
        let secret = model.suspected.contains(pointer)
        let portInvalid = model.portProblems.contains(pointer)
        let linkMissing = model.linkProblems.contains(pointer)
        VStack(alignment: .leading, spacing: 4) {
            // The control keeps its own value for VoiceOver; a problem adds a
            // hint, and the problem's label below is read on its own.
            content()
                .accessibilityIdentifier("object.field.\(pointer)")
                .accessibilityHint(problems.isEmpty && !secret && !portInvalid && !linkMissing ? "" : LO("Has a problem"))
            ForEach(Array(problems.enumerated()), id: \.offset) { _, p in
                Label(p.displayText(field: ObjectText.field(FieldPointer.lastKey(pointer))), systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("object.problem.\(pointer)")
            }
            if let local = model.localProblems[pointer] {
                Label(local, systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red).font(.callout)
                    .accessibilityIdentifier("object.problem.\(pointer)")
            }
            if portInvalid {
                Label(LO("A port is a number from 1 to 65535."), systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red).font(.callout)
                    .accessibilityIdentifier("object.problem.\(pointer)")
            }
            if linkMissing {
                Label(LO("Choose the resource to link to, or remove the link."), systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red).font(.callout)
                    .accessibilityIdentifier("object.problem.\(pointer)")
            }
            if secret {
                Label(LO("This looks like a secret. Refer to a vault item instead."), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("object.secret.\(pointer)")
            }
            if let note {
                Text(note).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("object.note.\(pointer)")
            }
            if let help {
                Text(help).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The routes of the space by name; `empty` says what no route means here.
/// An id that no route of the space has stays, so that it can be changed.
@MainActor
private func routePicker(selection: Binding<String>, empty: String, model: ObjectFormModel) -> some View {
    Picker(LO("Route"), selection: selection) {
        Text(verbatim: empty).tag("")
        if !selection.wrappedValue.isEmpty, !model.routes.contains(where: { $0.id == selection.wrappedValue }) {
            Text(LOf("Unknown (%@)", D(selection.wrappedValue))).tag(selection.wrappedValue)
        }
        ForEach(model.routes, id: \.id) { r in Text(D(r.name)).tag(r.id) }
    }
}

/// Problems that the core found in an access entry, or in one protocol's
/// defaults, as a whole, such as a web entry without a URL.
struct EntryProblems: View {
    let model: ObjectFormModel
    let pointer: String

    var body: some View {
        ForEach(Array(model.problems(at: pointer).enumerated()), id: \.offset) { _, p in
            Label(p.displayText, systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("object.problem.\(pointer)")
        }
    }
}

/// One access entry's section.
struct AccessRowSection: View {
    let model: ObjectFormModel
    @Binding var row: AccessRow
    let index: Int
    let unlock: (String) -> Void
    let search: (String) -> Void
    /// What an access entry is, on the first one.
    var explanation: String?

    var body: some View {
        Section {
            if let explanation {
                Text(explanation).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("object.access.help")
            }
            EntryProblems(model: model, pointer: FieldPointer.access(index))
            field("protocol") {
                Picker(LO("Protocol"), selection: $row.proto) {
                    ForEach(AccessProtocol.allForms, id: \.self) { p in Text(Format.accessProtocol(p)).tag(p) }
                }
            }
            field("label") { TextField(LO("Label"), text: $row.label) }
            if row.proto == .web {
                field("url", help: LO("Leyline opens this URL. A web entry needs no host or port.")) {
                    TextField(LO("URL"), text: $row.url, prompt: Text(verbatim: "https://example.com/"))
                }
            } else if row.proto == .mcp {
                field("connector") { TextField(LO("Connector"), text: $row.connector) }
            }
            if model.showsAddressFields(row) {
                let unused = row.proto == .web ? LO("Not used: Leyline opens the URL.") : nil
                field("host", help: unused ?? LO("Leave empty to use the resource’s address.")) {
                    TextField(LO("Host"), text: $row.host, prompt: hostPrompt.map { Text(verbatim: $0) })
                }
                field("port", help: unused) {
                    TextField(LO("Port"), text: $row.portText,
                              prompt: ObjectText.portPlaceholder(InheritedValues.port(row.proto, context), row.proto)
                                  .map { Text(verbatim: $0) })
                }
            }
            field("route") {
                routePicker(selection: $row.route, empty: row.proto == .mcp ? LO("Direct")
                    : ObjectText.routePlaceholder(InheritedValues.route(row.proto, context), name: model.routeName),
                    model: model)
            }
            if row.proto != .mcp || row.login != nil {
                let inherits = InheritedValues.inheritsPortAndLogin(row.proto)
                field("login", note: row.login == nil && !row.emergency
                    ? ObjectText.inheritedLogin(InheritedValues.login(row.proto, context)) : nil) {
                    LoginEditor(login: $row.login, pointer: FieldPointer.access(index, "login"), choices: model.choices,
                                noLogin: LO("None"), noLoginNote: ObjectText.noLoginNote(inherits: inherits, emergency: row.emergency),
                                emergency: row.emergency, unlock: unlock, search: search)
                }
            }
            field("emergency") {
                Toggle(LO("Only for emergencies"), isOn: $row.emergency)
            }
            Button(LO("Remove Access Entry"), role: .destructive) {
                model.access.removeAll { $0.uid == row.uid }
            }
            // Small: removing a part of the form is never the action that
            // looks most important (HIG, Buttons); Save is in the tab's bar.
            .controlSize(.small)
            .accessibilityIdentifier("object.access.\(index).remove")
        } header: {
            // The id, unless it only repeats the protocol ("ssh" under SSH).
            Text(ObjectText.entryHeading(index, row.form)
                + (row.entryID.map { $0.lowercased() == FieldPointer.name(of: row.proto) ? "" : " · \(D($0))" } ?? " · " + LO("new")))
                .accessibilityIdentifier("object.access.\(index)")
        }
    }

    private var context: InheritedValues.Context { model.inheriting(row) }

    private var hostPrompt: String? {
        guard row.proto != .web else { return nil }
        return FormText.optional(model.address).map { LOf("%@, the resource’s address", D($0)) }
    }

    private func field<Content: View>(_ key: String, help: String? = nil, note: String? = nil,
                                      @ViewBuilder _ content: @escaping () -> Content) -> some View {
        FieldView(model: model, pointer: FieldPointer.access(index, key), help: help, note: note, content: content)
    }
}

/// One link: how the resource relates, to which resource, and Remove.
struct LinkRowView: View {
    let model: ObjectFormModel
    @Binding var row: LinkRow
    let index: Int

    var body: some View {
        FieldView(model: model, pointer: FieldPointer.object("links") + "/\(index)", help: nil) {
            HStack(alignment: .firstTextBaseline) {
                Picker(LO("Relation"), selection: $row.relation) {
                    ForEach([Relation.runsOn, .dependsOn, .related], id: \.self) { r in Text(Format.relation(r)).tag(r) }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel(LOf("Link %lld, relation", Int64(index + 1)))
                .accessibilityIdentifier("object.links.\(index).relation")
                Picker(LO("Resource"), selection: $row.target) {
                    Text(LO("Choose a Resource")).tag(LinkTarget?.none)
                    if let target = row.target, model.linkName(target) == nil {
                        Text(LOf("Unknown (%@)", D(target.resource))).tag(LinkTarget?.some(target))
                    }
                    ForEach(model.linkChoices, id: \.space) { space in
                        Section(D(space.name)) {
                            ForEach(space.resources, id: \.id) { r in
                                Text(D(r.name)).tag(LinkTarget?.some(LinkTarget(space: space.space, resource: r.id)))
                            }
                        }
                    }
                }
                .labelsHidden()
                .accessibilityLabel(LOf("Link %lld, resource", Int64(index + 1)))
                .accessibilityIdentifier("object.links.\(index).resource")
                Button(role: .destructive) {
                    model.links.removeAll { $0.uid == row.uid }
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
                .help(LO("Remove Link"))
                .accessibilityLabel(LOf("Remove link %lld", Int64(index + 1)))
                .accessibilityIdentifier("object.links.\(index).remove")
            }
        }
    }
}

/// The defaults of one protocol in a space.
struct DefaultRowSection: View {
    let model: ObjectFormModel
    @Binding var row: DefaultRow
    let unlock: (String) -> Void
    let search: (String) -> Void

    var body: some View {
        Section {
            EntryProblems(model: model, pointer: FieldPointer.defaults(row.proto))
            if row.showsPort {
                field("port") {
                    TextField(LO("Port"), text: $row.portText,
                              prompt: ObjectText.portPlaceholder(.unset, row.proto).map { Text(verbatim: $0) })
                }
            }
            field("route") {
                routePicker(selection: $row.route, empty: ObjectText.routePlaceholder(.unset, name: model.routeName),
                            model: model)
            }
            if row.showsLogin {
                field("login") {
                    LoginEditor(login: $row.login, pointer: FieldPointer.defaults(row.proto, "login"), choices: model.choices,
                                noLogin: LO("None"), noLoginNote: ObjectText.noLoginNote(inherits: false, emergency: false, spaceDefaults: true),
                                emergency: false, unlock: unlock, search: search)
                }
            }
            if !InheritedValues.inheritsPortAndLogin(row.proto) {
                Text(LOf("For %@, access entries take only the route from here.", Format.accessProtocol(row.proto)))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if row.isEmpty {
                // How it works, not a fault: no symbol, and the words of help.
                Text(LO("These defaults are saved once you set a value here."))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("object.defaults.\(FieldPointer.name(of: row.proto)).empty")
            }
            Button(LO("Remove Defaults"), role: .destructive) {
                model.defaults.removeAll { $0.uid == row.uid }
            }
            // Small: removing a part of the form is never the action that
            // looks most important (HIG, Buttons); Save is in the tab's bar.
            .controlSize(.small)
            .accessibilityIdentifier("object.defaults.\(FieldPointer.name(of: row.proto)).remove")
        } header: {
            Text(LOf("Defaults for %@", Format.accessProtocol(row.proto)))
        }
    }

    private func field<Content: View>(_ key: String, help: String? = nil, note: String? = nil,
                                      @ViewBuilder _ content: @escaping () -> Content) -> some View {
        FieldView(model: model, pointer: FieldPointer.defaults(row.proto, key), help: help, note: note, content: content)
    }
}

// MARK: - Logins

/// A suggested login, chosen as references only (ADR 0004): a personal
/// account through a slot, or a shared account with a user name and
/// references to its secret and key. There is no field for a secret value.
struct LoginEditor: View {
    @Binding var login: LoginSuggestion?
    let pointer: String
    let choices: LoginChoices
    /// The words for no login, which depend on where this is.
    let noLogin: String
    /// What no login means here, shown under the pop-up while it is chosen.
    var noLoginNote: String?
    let emergency: Bool
    let unlock: (String) -> Void
    let search: (String) -> Void
    @State private var query = ""

    private enum Account: Hashable { case none, personal, shared }

    private var account: Binding<Account> {
        Binding(
            get: {
                switch login {
                case nil: .none
                case .personal?: .personal
                case .shared?: .shared
                }
            },
            set: { new in
                switch new {
                case .none: login = nil
                case .personal: login = .personal(slot: choices.slots.first ?? "", method: nil)
                case .shared: login = .shared(user: nil, secret: nil, key: nil)
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(LO("Login"), selection: account) {
                Text(noLogin).tag(Account.none)
                Text(LO("Personal account")).tag(Account.personal)
                Text(LO("Shared account")).tag(Account.shared)
            }
            .accessibilityIdentifier("object.login.\(pointer).account")
            switch login {
            case let .personal(slot, method)?:
                personal(slot: slot, method: method)
            case let .shared(user, secret, key)?:
                shared(user: user, secret: secret, key: key)
            case nil:
                if let noLoginNote {
                    Text(noLoginNote).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("object.login.\(pointer).none")
                }
            }
        }
    }

    // MARK: Personal

    @ViewBuilder
    private func personal(slot: String, method: LoginMethod?) -> some View {
        LabeledContent(LO("Slot")) {
            ComboBox(label: LO("Slot"), text: Binding(
                get: { slot },
                set: { login = .personal(slot: $0.trimmingCharacters(in: .whitespaces), method: method) }
            ), choices: ComboBox.offered(choices.slots), identifier: "object.login.\(pointer).slot")
        }
        Text(LO("A name such as admin. Each person sets up their own login for it in Settings."))
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        Picker(LO("Method"), selection: Binding(
            get: { method },
            set: { login = .personal(slot: slot, method: $0) }
        )) {
            Text(LO("Any")).tag(LoginMethod?.none)
            ForEach([LoginMethod.password, .key, .certificate, .kerberos], id: \.self) { m in
                Text(Format.loginMethod(m)).tag(Optional(m))
            }
        }
        .accessibilityIdentifier("object.login.\(pointer).method")
    }

    // MARK: Shared

    @ViewBuilder
    private func shared(user: String?, secret: SecretReference?, key: KeyReference?) -> some View {
        TextField(LO("User name"), text: Binding(
            get: { user ?? "" },
            set: { login = .shared(user: FormText.optional($0), secret: secret, key: key) }
        ))
        .accessibilityIdentifier("object.login.\(pointer).user")
        Picker(LO("Secret"), selection: Binding(
            get: { secret.map(SecretTag.init) },
            set: { login = .shared(user: user, secret: $0?.reference, key: key) }
        )) {
            Text(LO("None")).tag(SecretTag?.none)
            if let secret, !secretOffers.contains(SecretTag(secret)) {
                Text(Format.secret(secret)).tag(Optional(SecretTag(secret)))
            }
            ForEach(secretOffers, id: \.self) { tag in Text(tag.title).tag(Optional(tag)) }
        }
        .accessibilityIdentifier("object.login.\(pointer).secret")
        HStack {
            TextField(LO("Search unlocked vaults"), text: $query)
                .onSubmit { search(query) }
                .accessibilityIdentifier("object.login.\(pointer).search")
            ForEach(choices.lockedVaults, id: \.self) { vault in
                Button(LOf("Unlock %@…", SSHLoginFlow.vaultName(vault))) { unlock(vault) }
            }
        }
        Picker(LO("Key"), selection: Binding(
            get: { key },
            set: { login = .shared(user: user, secret: secret, key: $0) }
        )) {
            Text(LO("None")).tag(KeyReference?.none)
            if let key, !keyOffers.contains(key) {
                Text(Format.key(key)).tag(Optional(key))
            }
            ForEach(keyOffers, id: \.self) { k in Text(Format.key(k)).tag(Optional(k)) }
        }
        .accessibilityIdentifier("object.login.\(pointer).key")
        Text(LO("Only references are saved: which vault entry or key to use. Leyline reads a secret only when you connect."))
            .font(.callout).foregroundStyle(.secondary)
    }

    /// The vault entries and slots that a shared account's secret can name.
    private var secretOffers: [SecretTag] {
        let entries = choices.entries + (emergency ? choices.emergencyEntries : [])
        return entries.compactMap(SecretTag.init(entry:)) + choices.slots.map { SecretTag(.local(slot: $0)) }
    }

    private var keyOffers: [KeyReference] {
        choices.keys.map { .sshAgent(fingerprint: $0.fingerprint) } + choices.slots.map { .local(slot: $0) }
    }
}

/// A secret reference in a pop-up, with the title of its vault entry when
/// it came from one.
struct SecretTag: Hashable {
    let reference: SecretReference
    let title: String

    @MainActor
    init(_ reference: SecretReference) {
        self.reference = reference
        title = Format.secret(reference)
    }

    /// A vault entry from the picker's search, as a reference: a KeePassXC
    /// database by its alias, or a Vaultwarden item. The password field is
    /// the default, so it is not named.
    @MainActor
    init?(entry: PickerEntry) {
        let field = entry.secretFields.first { $0.lowercased() == "password" } == nil ? entry.secretFields.first : nil
        if entry.vault.hasPrefix("kdbx:") {
            reference = .keepass(database: String(entry.vault.dropFirst(5)), entry: entry.id, field: field)
        } else if entry.vault.hasPrefix("vaultwarden") {
            reference = .vaultwarden(item: entry.id, field: field)
        } else {
            return nil
        }
        title = SlotSettingsText.entryTitle(entry)
    }

    static func == (a: SecretTag, b: SecretTag) -> Bool { a.reference == b.reference }
    func hash(into hasher: inout Hasher) { hasher.combine(reference) }
}
