import LeylineFFI

/// What a field of an access entry gets when its form leaves it empty (data
/// model, Inheritance): port and login for `ssh`, `rdp` and `winbox`, the
/// route for every protocol but `mcp`, from the location first and then the
/// space. The core resolves a saved file; a form holds entries that are new
/// or changed, so this reads what the core gave and says when that is not
/// enough. It never guesses: the shell cannot read a location's defaults.
public enum InheritedValues {
    /// Where the value of an empty field comes from.
    public enum Source<Value: Equatable>: Equatable {
        /// A location's or the space's defaults set it.
        case inherited(Value, Level)
        /// No level sets it.
        case unset
        /// The resource's location may set it, or else the space.
        case locationOrSpace
        /// A level that could set it cannot be read.
        case unreadable
    }

    /// What is known about the entry that a form shows.
    public struct Context: Equatable {
        /// The entry as the core resolved it in the saved file, if the form
        /// still shows that entry with the same protocol and location.
        public var saved: AccessDetails?
        /// Whether the form names a location for the resource.
        public var hasLocation: Bool
        /// The space's defaults, or `nil` if `space.yml` cannot be read.
        public var space: [ProtocolDefault]?

        public init(saved: AccessDetails? = nil, hasLocation: Bool = false, space: [ProtocolDefault]? = []) {
            self.saved = saved
            self.hasLocation = hasLocation
            self.space = space
        }
    }

    public static func inheritsPortAndLogin(_ proto: AccessProtocol) -> Bool {
        switch proto {
        case .ssh, .rdp, .winbox: true
        case .web, .sftp, .telnet, .vnc, .mcp: false
        }
    }

    /// The port that is used when no level sets one, or `nil` where Leyline
    /// does not choose one: a web entry takes it from its URL, and WinBox
    /// and connectors do not open yet.
    public static func standardPort(_ proto: AccessProtocol) -> UInt16? {
        switch proto {
        case .ssh, .sftp: LoginRules.port(nil)
        case .rdp: RDPAddressRule.defaultPort
        case .telnet: TelnetChannel.defaultPort
        // Screen Sharing's, when the link names none (`VNCLink`).
        case .vnc: 5900
        case .web, .winbox, .mcp: nil
        }
    }

    public static func port(_ proto: AccessProtocol, _ context: Context) -> Source<UInt16> {
        guard inheritsPortAndLogin(proto) else { return .unset }
        let saved: Source<UInt16>? = switch context.saved?.port {
        case let .set(value, from) where from.level != .access: .inherited(value, from.level)
        case .notSet: .unset
        case let .unknown(level) where level != .access: .unreadable
        default: nil
        }
        return saved ?? resolve(proto, context) { $0.port }
    }

    /// The id of the inherited route, and its name if the core gave one.
    public struct Route: Equatable {
        public var id: String
        public var name: String?

        public init(id: String, name: String? = nil) {
            self.id = id
            self.name = name
        }
    }

    public static func route(_ proto: AccessProtocol, _ context: Context) -> Source<Route> {
        guard proto != .mcp else { return .unset }
        let saved: Source<Route>? = switch context.saved?.route {
        case let .set(value, from) where from.level != .access: .inherited(Route(id: value.id, name: value.name), from.level)
        case .notSet: .unset
        case let .unknown(level) where level != .access: .unreadable
        default: nil
        }
        return saved ?? resolve(proto, context) { d in d.route.map { Route(id: $0) } }
    }

    public static func login(_ proto: AccessProtocol, _ context: Context) -> Source<LoginSuggestion> {
        guard inheritsPortAndLogin(proto) else { return .unset }
        let saved: Source<LoginSuggestion>? = switch context.saved?.login {
        case let .set(value, from) where from.level != .access: .inherited(value, from.level)
        case .notSet: .unset
        case let .unknown(level) where level != .access: .unreadable
        default: nil
        }
        return saved ?? resolve(proto, context) { $0.login }
    }

    /// Without the core's resolution of this entry: the space's defaults
    /// answer only where no location can come first.
    private static func resolve<Value>(_ proto: AccessProtocol, _ context: Context,
                                       _ value: (ProtocolDefault) -> Value?) -> Source<Value> {
        if context.hasLocation { return .locationOrSpace }
        guard let space = context.space else { return .unreadable }
        guard let found = space.first(where: { $0.protocol == proto }).flatMap(value) else { return .unset }
        return .inherited(found, .space)
    }
}
