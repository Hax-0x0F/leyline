import LeylineFFI

/// Text a person types into a form field, as the core's form holds it
/// (ADR 0023). The core decides what is valid; this only turns typed text
/// into the form's values and back.
public enum FormText {
    /// A text field: `nil` when it holds only white space, which leaves the
    /// field out of the file. Surrounding white space is dropped.
    public static func optional(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Tags typed as one line, separated by commas.
    public static func tags(_ text: String) -> [String] {
        text.split(separator: ",").compactMap { optional(String($0)) }
    }

    public static func tagsText(_ tags: [String]) -> String { tags.joined(separator: ", ") }

    /// What a port field holds.
    public enum Port: Equatable {
        case empty
        case value(UInt16)
        /// Not a number from 1 to 65535.
        case invalid
    }

    public static func port(_ text: String) -> Port {
        guard let trimmed = optional(text) else { return .empty }
        guard trimmed.allSatisfy(\.isASCII), let number = UInt16(trimmed), number > 0 else { return .invalid }
        return .value(number)
    }

    public static func portText(_ port: UInt16?) -> String { port.map(String.init) ?? "" }
}

/// A field of a space or resource, named by the JSON Pointer that the core
/// uses for it in problems and suspected secrets, such as `/access/0/url`.
/// The same pointer names the field's control for accessibility and for the
/// Debug bridge.
public enum FieldPointer {
    public static func object(_ key: String) -> String { "/\(key)" }
    public static func access(_ index: Int, _ key: String? = nil) -> String {
        key.map { "/access/\(index)/\($0)" } ?? "/access/\(index)"
    }

    public static func defaults(_ proto: AccessProtocol) -> String { "/defaults/\(name(of: proto))" }
    public static func defaults(_ proto: AccessProtocol, _ key: String) -> String { "/defaults/\(name(of: proto))/\(key)" }

    /// The protocol as the file writes it.
    public static func name(of proto: AccessProtocol) -> String {
        switch proto {
        case .web: "web"
        case .ssh: "ssh"
        case .sftp: "sftp"
        case .rdp: "rdp"
        case .winbox: "winbox"
        case .telnet: "telnet"
        case .vnc: "vnc"
        case .mcp: "mcp"
        }
    }

    public static func proto(named name: String) -> AccessProtocol? {
        AccessProtocol.allForms.first { Self.name(of: $0) == name }
    }

    /// The last key of a pointer, such as `url` of `/access/0/url`.
    public static func lastKey(_ pointer: String) -> String {
        String(pointer.split(separator: "/").last ?? "")
    }

    /// The field among `fields` that `pointer` falls in: the same pointer, or
    /// the longest one that it continues, so `/access/0/login/user` belongs to
    /// `/access/0/login`. `nil` if none, so the problem is shown at the top.
    public static func owner(of pointer: String, in fields: [String]) -> String? {
        fields.filter { pointer == $0 || pointer.hasPrefix($0 + "/") }.max { $0.count < $1.count }
    }

    /// Where a pointer points, in parts that the shell names for people.
    public enum Place: Equatable {
        /// A field of the space or resource itself, such as `address`.
        case object(String)
        /// A field of an access entry, by its place in the form, from 0;
        /// `nil` for the entry as a whole.
        case access(Int, String?)
        /// A field of the defaults of one protocol.
        case defaults(String, String?)
        case unknown
    }

    public static func place(_ pointer: String) -> Place {
        let parts = pointer.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
        guard let first = parts.first, !first.isEmpty else { return .unknown }
        switch first {
        case "access":
            guard parts.count >= 2, let index = Int(parts[1]) else { return .object("access") }
            return .access(index, parts.count >= 3 ? parts[2] : nil)
        case "defaults":
            guard parts.count >= 2 else { return .object("defaults") }
            return .defaults(parts[1], parts.count >= 3 ? parts[2] : nil)
        default:
            return .object(first)
        }
    }
}

extension AccessProtocol {
    /// Every protocol, in the order a menu lists them.
    public static let allForms: [AccessProtocol] = [.ssh, .web, .sftp, .rdp, .winbox, .telnet, .vnc, .mcp]
}

/// Puts a person's changes onto a form read again after a conflict
/// (ADR 0023, as for notes: nothing is overwritten). Only the fields the
/// person changed, compared with the form that editing started from, are
/// taken; every other field shows what is on disk now. Access entries are
/// matched by id. Nothing is saved: the person checks the result and saves.
public enum FormReapply {
    public struct Result<Form: Equatable>: Equatable {
        public var form: Form
        /// Access entries (by id) or defaults (by protocol name) that the
        /// person changed but that are no longer on disk. Their changes are
        /// not in `form`.
        public var gone: [String]
    }

    public static func resource(disk: ResourceForm, base: ResourceForm, mine: ResourceForm) -> Result<ResourceForm> {
        var form = disk
        func take<T: Equatable>(_ key: WritableKeyPath<ResourceForm, T>) {
            if mine[keyPath: key] != base[keyPath: key] { form[keyPath: key] = mine[keyPath: key] }
        }
        take(\.name)
        take(\.resourceType)
        take(\.category)
        take(\.platform)
        take(\.version)
        take(\.model)
        take(\.serial)
        take(\.status)
        take(\.location)
        take(\.parent)
        take(\.address)
        take(\.tags)
        take(\.description)
        take(\.colour)
        var gone: [String] = []
        var access = disk.access
        for old in base.access {
            guard let id = old.id else { continue }
            let onDisk = access.firstIndex { $0.id == id }
            guard let mineEntry = mine.access.first(where: { $0.id == id }) else {
                // The person removed it: remove it, if it is still there.
                if let onDisk { access.remove(at: onDisk) }
                continue
            }
            guard mineEntry != old else { continue }
            guard let onDisk else {
                gone.append(id)
                continue
            }
            access[onDisk] = entry(disk: access[onDisk], base: old, mine: mineEntry)
        }
        // New entries go at the end, as the form adds them.
        access.append(contentsOf: mine.access.filter { $0.id == nil })
        form.access = access
        return Result(form: form, gone: gone)
    }

    static func entry(disk: AccessForm, base: AccessForm, mine: AccessForm) -> AccessForm {
        var entry = disk
        func take<T: Equatable>(_ key: WritableKeyPath<AccessForm, T>) {
            if mine[keyPath: key] != base[keyPath: key] { entry[keyPath: key] = mine[keyPath: key] }
        }
        take(\.label)
        take(\.protocol)
        take(\.host)
        take(\.port)
        take(\.url)
        take(\.login)
        take(\.route)
        take(\.connector)
        take(\.emergency)
        return entry
    }

    public static func space(disk: SpaceForm, base: SpaceForm, mine: SpaceForm) -> Result<SpaceForm> {
        var form = disk
        if mine.name != base.name { form.name = mine.name }
        if mine.description != base.description { form.description = mine.description }
        if mine.colour != base.colour { form.colour = mine.colour }
        if mine.tags != base.tags { form.tags = mine.tags }
        var defaults = disk.defaults
        var gone: [String] = []
        for proto in AccessProtocol.allForms {
            let old = base.defaults.first { $0.protocol == proto }
            let new = mine.defaults.first { $0.protocol == proto }
            guard old != new else { continue }
            let onDisk = defaults.firstIndex { $0.protocol == proto }
            switch (old, new, onDisk) {
            case (_, nil, let i?):
                defaults.remove(at: i)
            case (nil, let new?, nil):
                defaults.append(new)
            case let (old?, new?, i?):
                var merged = defaults[i]
                if new.login != old.login { merged.login = new.login }
                if new.port != old.port { merged.port = new.port }
                if new.route != old.route { merged.route = new.route }
                defaults[i] = merged
            case (nil, let new?, let i?):
                // Added here and on disk: the person's values win where set.
                defaults[i] = new
            case (_?, _?, nil):
                gone.append(FieldPointer.name(of: proto))
            case (_, nil, nil):
                break
            }
        }
        form.defaults = defaults
        return Result(form: form, gone: gone)
    }
}
