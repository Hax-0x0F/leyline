import AppKit
import LeylineFFI

/// Words for the core's typed values. Values themselves (names, ids, files)
/// are data and are shown as written.
enum Format {
    static func counts(_ c: ProblemCounts) -> String {
        switch (c.errors, c.warnings) {
        case (0, 0): L("No problems")
        case (let e, 0): Lf("%lld errors", Int(e))
        case (0, let w): Lf("%lld warnings", Int(w))
        case let (e, w): Lf("%@, %@", Lf("%lld errors", Int(e)), Lf("%lld warnings", Int(w)))
        }
    }

    static func severity(_ s: Severity) -> String {
        switch s {
        case .error: L("Error")
        case .warning: L("Warning")
        }
    }

    static func severitySymbol(_ s: Severity) -> String {
        switch s {
        case .error: "xmark.octagon.fill"
        case .warning: "exclamationmark.triangle.fill"
        }
    }

    static func severityColor(_ s: Severity) -> NSColor {
        switch s {
        case .error: .systemRed
        case .warning: .systemOrange
        }
    }

    /// `file:line:column`, as a person reads a place in a file.
    static func place(file: String?, line: UInt32?, column: UInt32? = nil) -> String {
        guard let file else { return L("The workspace as a whole") }
        var text = D(file)
        if let line {
            text += ":\(line)"
            if let column { text += ":\(column)" }
        }
        return text
    }

    static func accessProtocol(_ p: AccessProtocol) -> String {
        switch p {
        case .web: L("Web")
        case .ssh: L("SSH")
        case .sftp: L("SFTP")
        case .rdp: L("RDP")
        case .winbox: L("WinBox")
        case .telnet: L("Telnet")
        case .vnc: L("VNC")
        case .mcp: L("Connector")
        }
    }

    static func protocolSymbol(_ p: AccessProtocol) -> String {
        switch p {
        case .web: "globe"
        case .ssh: "terminal"
        case .sftp: "folder"
        case .rdp: "display"
        case .winbox: "slider.horizontal.3"
        case .telnet: "text.alignleft"
        case .vnc: "rectangle.on.rectangle"
        case .mcp: "puzzlepiece.extension"
        }
    }

    static func resourceType(_ t: ResourceType) -> String {
        switch t {
        case .device: L("Device")
        case .service: L("Service")
        }
    }

    static func status(_ s: ResourceStatus) -> String {
        switch s {
        case .discovered: L("Discovered, not confirmed by a person")
        case .active: L("Active")
        case .planned: L("Planned")
        case .retired: L("Retired")
        }
    }

    /// A symbol for a resource: from its category, else from the protocol
    /// of its first access entry, else from its type (ADR 0033, section 4;
    /// HIG, Sidebars: familiar SF Symbols). The recognised categories are
    /// listed in docs/editing-objects.md.
    static func resourceSymbol(category: String?, type: ResourceType?, protocol first: AccessProtocol? = nil) -> String {
        if let symbol = categorySymbol(category) { return symbol }
        if let first { return protocolSymbol(first) }
        return type == .service ? "app.connected.to.app.below.fill" : "desktopcomputer"
    }

    static func categorySymbol(_ category: String?) -> String? {
        switch category?.lowercased() {
        case "router": "arrow.triangle.branch"
        case "switch": "rectangle.connected.to.line.below"
        case "firewall": "shield.lefthalf.filled"
        case "access-point", "access point", "accesspoint", "ap": "wifi"
        case "server": "server.rack"
        // Not a stack of layers: that is the space's symbol.
        case "vm": "cube.transparent"
        case "nas", "storage": "externaldrive"
        case "camera": "web.camera"
        case "recorder", "nvr", "dvr": "video.badge.waveform"
        case "phone", "voip": "phone"
        case "ups": "bolt.batteryblock"
        case "printer": "printer"
        case "website", "web": "globe"
        default: nil
        }
    }

    /// The symbol of a resource's row. Its entries are resolved only when
    /// its category gives no symbol.
    @MainActor
    static func resourceSymbol(_ node: ResourceNode, in workspace: LoadedWorkspace) -> String {
        resourceSymbol(category: node.category, type: node.resourceType,
                       protocol: categorySymbol(node.category) == nil
                           ? SessionOpening.entries(workspace, node.file)?.first?.protocol : nil)
    }

    static func eventType(_ t: EventType) -> String {
        switch t {
        case .update: L("Update")
        case .replacement: L("Replacement")
        case .change: L("Change")
        case .drift: L("Difference from the intended state")
        case .incident: L("Problem")
        case .undo: L("Undo")
        }
    }

    static func eventSource(_ s: EventSource) -> String {
        switch s {
        case .reading: L("Noticed in a reading")
        case .plan: L("From a plan")
        case .person: L("Recorded by a person")
        }
    }

    static func planResult(_ r: PlanResult) -> String {
        switch r {
        case .done: L("Done")
        case .stopped: L("Stopped")
        case .unknown: L("Result unknown")
        }
    }

    /// What a procedure does to its resources, in words that say what
    /// changes ("Changes something" said nothing; issue #75).
    static func effect(_ e: Effect) -> String {
        switch e {
        case .read: L("Only reads: changes nothing on its resources")
        case .change: L("Changes settings or state of its resources")
        case .destructive: L("Can destroy data on its resources")
        }
    }

    static func relation(_ r: Relation) -> String {
        switch r {
        case .runsOn: L("Runs on")
        case .dependsOn: L("Depends on")
        case .related: L("Related to")
        }
    }

    static func fact(_ v: FactValue) -> String {
        switch v {
        case let .text(value): D(value)
        case let .number(value): D(value)
        case let .bool(value): value ? L("Yes") : L("No")
        case let .list(values): values.map(D).joined(separator: ", ")
        }
    }

    static func unresolved(_ u: Unresolved) -> String {
        switch u {
        case .notFound: L("no object that could be read has this id")
        case .duplicateId: L("more than one file has this id")
        case .wrongKind: L("the object with this id is of another kind")
        case .outsideSpace: L("the object is in another space")
        case .fileHasErrors: L("the file has errors")
        case .fileMissing: L("the file does not exist")
        }
    }

    static func loginMethod(_ m: LoginMethod) -> String {
        switch m {
        case .password: L("password")
        case .key: L("SSH key")
        case .certificate: L("SSH certificate")
        case .kerberos: L("Kerberos")
        }
    }

    static func secret(_ s: SecretReference) -> String {
        switch s {
        case let .keepass(database, entry, field):
            var text = Lf("KeePassXC database “%@”, entry %@", D(database), D(entry))
            if let field { text += " · " + Lf("field %@", D(field)) }
            return text
        case let .vaultwarden(item, field):
            var text = Lf("Vaultwarden item %@", D(item))
            if let field { text += " · " + Lf("field %@", D(field)) }
            return text
        case let .local(slot):
            return Lf("this computer's slot “%@”", D(slot))
        }
    }

    static func key(_ k: KeyReference) -> String {
        switch k {
        case let .sshAgent(fingerprint): Lf("key in the SSH agent, %@", D(fingerprint))
        case let .local(slot): Lf("key in this computer's slot “%@”", D(slot))
        }
    }

    /// A suggested login, as a whole. It names references, never a secret.
    static func login(_ l: LoginSuggestion) -> [String] {
        switch l {
        case let .personal(slot, method):
            var lines = [Lf("Personal account, slot “%@”", D(slot))]
            if let method { lines.append(Lf("Method: %@", loginMethod(method))) }
            return lines
        case let .shared(user, secret, key):
            var lines = [user.map { Lf("Shared account “%@”", D($0)) } ?? L("Shared account")]
            if let secret { lines.append(Lf("Secret: %@", self.secret(secret))) }
            if let key { lines.append(Lf("Key: %@", self.key(key))) }
            return lines
        }
    }

    /// Where a value comes from, for people.
    static func source(_ from: ValueSource, names: (Level) -> String?) -> String {
        let place = from.line.map { "\(D(from.file)):\($0)" } ?? D(from.file)
        let what: String
        switch from.level {
        case .access: what = L("set on the access entry")
        case .resource: what = L("from the resource's address")
        case .location: what = names(.location).map { Lf("from location “%@”", $0) } ?? L("from the location")
        case .space: what = names(.space).map { Lf("from space “%@”", $0) } ?? L("from the space")
        }
        return "\(what) · \(D(from.field)) · \(place)"
    }

    static func level(_ l: Level) -> String {
        switch l {
        case .access: L("the access entry")
        case .resource: L("the resource")
        case .location: L("the location")
        case .space: L("the space")
        }
    }

    static func documentKind(_ k: DocumentKind) -> String {
        switch k {
        case .note: L("Note")
        case .frontPage: L("Front page")
        case .procedure: L("Procedure")
        }
    }

    static func documentSymbol(_ k: DocumentKind) -> String {
        switch k {
        case .note: "note.text"
        case .frontPage: "doc.richtext"
        case .procedure: "list.number"
        }
    }

    static func foundKind(_ k: FoundKind) -> String {
        switch k {
        case .workspace: L("Workspace")
        case .space: L("Space")
        case .location: L("Location")
        case .network: L("Network")
        case .route: L("Route")
        case .resource: L("Resource")
        case .procedure: L("Procedure")
        case .event: L("Event")
        case .note: L("Note")
        case .unknown: L("File")
        }
    }

    static func foundSymbol(_ k: FoundKind) -> String {
        switch k {
        case .workspace: "tray.full"
        case .space: "square.3.layers.3d"
        case .location: "building.2"
        case .network: "network"
        case .route: "point.topleft.down.to.point.bottomright.curvepath"
        case .resource: "desktopcomputer"
        case .procedure: "list.number"
        case .event: "clock.arrow.circlepath"
        case .note: "note.text"
        case .unknown: "doc"
        }
    }

    /// Reads `YYYY-MM-DD`. Made once: a formatter is costly to create.
    private static let dateParser: DateFormatter = {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(identifier: "UTC")
        parser.dateFormat = "yyyy-MM-dd"
        return parser
    }()

    /// Writes a date in the interface language, which does not change while
    /// the app runs.
    private static let dateWriter: DateFormatter = {
        let out = DateFormatter()
        out.locale = L10n.locale
        out.timeZone = TimeZone(identifier: "UTC")
        out.dateStyle = .medium
        out.timeStyle = .none
        return out
    }()

    /// A date as written (YYYY-MM-DD), shown in the interface language.
    /// DateFormatter is thread-safe for formatting and parsing.
    static func date(_ text: String) -> String {
        guard let date = dateParser.date(from: text) else { return D(text) }
        return dateWriter.string(from: date)
    }

    /// A moment on this computer, such as the last connection.
    static func dateAndTime(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .numeric, time: .shortened).locale(L10n.locale))
    }

    /// The last part of a path, without `.yml` or `.md`.
    static func stem(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        return (name as NSString).deletingPathExtension
    }
}
