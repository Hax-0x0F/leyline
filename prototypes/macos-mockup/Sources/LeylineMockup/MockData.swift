import Foundation

// Synthetic, static data for the mock-up. Names, addresses and ids are made up.
// Addresses use the documentation ranges, and domains use example.com. Several
// ids and values follow schema/v0/examples/valid/ in the repository.

enum ResourceKind: String {
    case router, server, hypervisor, virtualMachine, windowsHost, storage

    var symbol: String {
        switch self {
        case .router: "wifi.router"
        case .server: "server.rack"
        case .hypervisor: "square.stack.3d.down.right"
        case .virtualMachine: "macwindow"
        case .windowsHost: "desktopcomputer"
        case .storage: "externaldrive.connected.to.line.below"
        }
    }

    var nameKey: String {
        switch self {
        case .router: "Router"
        case .server: "Linux server"
        case .hypervisor: "Hypervisor"
        case .virtualMachine: "Virtual machine"
        case .windowsHost: "Windows host"
        case .storage: "Network storage"
        }
    }
}

/// What the sidebar shows next to a resource. This is not monitoring: a status
/// comes from an open session or from the last reading while one was open.
enum ResourceStatus {
    case none
    case sessionOpen
    case warning(String)  // localisation key of the short text
    case routeProblem

    var symbol: String? {
        switch self {
        case .none: nil
        case .sessionOpen: "circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .routeProblem: "xmark.octagon.fill"
        }
    }
}

enum AccessProtocol: String {
    case ssh, web, winbox, rdp, mcp

    var symbol: String {
        switch self {
        case .ssh: "terminal"
        case .web: "globe"
        case .winbox: "arrow.up.forward.app"
        case .rdp: "display"
        case .mcp: "point.3.connected.trianglepath.dotted"
        }
    }

    var nameKey: String {
        switch self {
        case .ssh: "SSH"
        case .web: "Web panel"
        case .winbox: "WinBox"
        case .rdp: "Remote desktop"
        case .mcp: "Connector"
        }
    }

    /// Whether the access opens as a tab in the session area.
    var opensAsTab: Bool { self == .ssh || self == .web || self == .rdp }
}

struct Access {
    let id: String
    let proto: AccessProtocol
    let titleKey: String  // tab title suffix, for example "SSH" or "WebFig"
    let account: String  // user name or slot, never a secret
    let accountKindKey: String  // "shared" or "personal"
    let methodKey: String
    var url: String? = nil
    var emergency = false
}

struct Reading {
    let labelKey: String
    let value: String
    var warningKey: String? = nil
    var stale = false
}

struct StatusStripData {
    let readings: [Reading]
    let minutesAgo: Int
    var stale = false
    var failureKey: String? = nil
    var unsupported = false
}

struct HistoryEvent {
    let date: String
    let summaryKey: String
    let sourceKey: String
}

struct Resource {
    let id: String
    let name: String
    let kind: ResourceKind
    let platform: String
    let version: String?
    let address: String
    let routeName: String
    let accesses: [Access]
    var status: ResourceStatus = .none
    var facts: [(String, String)] = []
    var noteIDs: [String] = []
    var procedureIDs: [String] = []
    var events: [HistoryEvent] = []
    var related: [(relationKey: String, resourceID: String)] = []
    var strip: StatusStripData? = nil

    var defaultAccess: Access? { accesses.first { $0.proto.opensAsTab } }
    func access(_ id: String) -> Access? { accesses.first { $0.id == id } }
}

struct Location {
    let id: String
    let name: String
    let resourceIDs: [String]
    var description = ""
}

struct Space {
    let id: String
    let name: String
    let locations: [Location]
    let looseResourceIDs: [String]
    var description = ""

    var resourceIDs: [String] { locations.flatMap(\.resourceIDs) + looseResourceIDs }
}

struct Workspace {
    let id: String
    let name: String
    let spaces: [Space]
}

enum DocKind { case procedure, note, help }

enum DocBlock {
    case paragraph(String)
    case steps([String])
    case command(String)
}

struct DocSection {
    let heading: String
    let blocks: [DocBlock]
}

struct Doc {
    let id: String
    let kind: DocKind
    let title: String
    let summary: String
    let resourceIDs: [String]
    let sections: [DocSection]
    var meta: [(String, String)] = []
    /// The space whose folder holds it; nil for a procedure shared by the workspace.
    var spaceID: String? = nil
    /// Plain Markdown, for notes shown as they are (notes/README.md).
    var markdown: String? = nil
}

enum MockData {
    // MARK: Resources

    static let resources: [Resource] = [
        Resource(
            id: "11111111-1111-4111-8111-111111111107", name: "router01", kind: .router,
            platform: "RouterOS", version: "7.24.7", address: "192.0.2.1", routeName: "Lab WireGuard",
            accesses: [
                Access(id: "ssh", proto: .ssh, titleKey: "SSH", account: "backup", accountKindKey: "shared", methodKey: "key from ssh-agent"),
                Access(id: "panel", proto: .web, titleKey: "WebFig", account: "operator", accountKindKey: "shared", methodKey: "password from the vault", url: "https://router01.example.com:8443/"),
                Access(id: "winbox", proto: .winbox, titleKey: "WinBox", account: "operator", accountKindKey: "shared", methodKey: "typed by you"),
                Access(id: "api", proto: .mcp, titleKey: "Connector", account: "api", accountKindKey: "shared", methodKey: "password from the vault"),
            ],
            status: .sessionOpen,
            facts: [("interfaces", "ether1, ether2, wg-lab"), ("memory-mib", "1024")],
            noteIDs: ["note-router01"], procedureIDs: ["proc-vpn", "proc-peer"],
            events: [
                HistoryEvent(date: "2026-12-01", summaryKey: "The management VLAN was changed", sourceKey: "plan · done"),
                HistoryEvent(date: "2026-11-18", summaryKey: "System version 7.24.7 was noticed", sourceKey: "reading · approved"),
            ],
            related: [("depends-on", "11111111-1111-4111-8111-111111111120")],
            strip: StatusStripData(readings: [
                Reading(labelKey: "CPU", value: "4 %"),
                Reading(labelKey: "Memory free", value: "712 MiB / 1 GiB"),
                Reading(labelKey: "Disk", value: "39 %"),
                Reading(labelKey: "Uptime", value: "21 d 4 h"),
            ], minutesAgo: 2)
        ),
        Resource(
            id: "11111111-1111-4111-8111-111111111120", name: "server01", kind: .server,
            platform: "Linux", version: "6.12", address: "192.0.2.20", routeName: "Lab WireGuard",
            accesses: [
                Access(id: "ssh", proto: .ssh, titleKey: "SSH", account: "admin", accountKindKey: "personal", methodKey: "key"),
                Access(id: "ssh-emergency", proto: .ssh, titleKey: "SSH (emergency)", account: "root", accountKindKey: "shared", methodKey: "key", emergency: true),
            ],
            status: .warning("Disk 91 %"),
            facts: [("cpu-count", "4"), ("memory-mib", "8192")],
            noteIDs: ["note-server01"], procedureIDs: ["proc-disk"],
            events: [HistoryEvent(date: "2026-12-01", summaryKey: "The disk is full", sourceKey: "reading · incident")],
            related: [("runs-on", "11111111-1111-4111-8111-111111111131")],
            strip: StatusStripData(readings: [
                Reading(labelKey: "Load", value: "0.42 0.38 0.35"),
                Reading(labelKey: "Memory available", value: "5.1 GiB / 8 GiB"),
                Reading(labelKey: "Disk", value: "91 %", warningKey: "At least 90 % full"),
                Reading(labelKey: "Uptime", value: "63 d"),
            ], minutesAgo: 3)
        ),
        Resource(
            id: "11111111-1111-4111-8111-111111111131", name: "hv01", kind: .hypervisor,
            platform: "Linux, KVM", version: nil, address: "192.0.2.40", routeName: "Lab WireGuard",
            accesses: [
                Access(id: "panel", proto: .web, titleKey: "Web panel", account: "admin", accountKindKey: "personal", methodKey: "password from the vault", url: "https://hv01.example.com:8006/"),
                Access(id: "ssh", proto: .ssh, titleKey: "SSH", account: "admin", accountKindKey: "personal", methodKey: "key"),
            ],
            procedureIDs: [],
            strip: StatusStripData(readings: [
                Reading(labelKey: "Load", value: "1.20 1.05 0.98"),
                Reading(labelKey: "Memory available", value: "41 GiB / 64 GiB"),
                Reading(labelKey: "Disk", value: "52 %"),
                Reading(labelKey: "Uptime", value: "112 d"),
            ], minutesAgo: 4)
        ),
        Resource(
            id: "11111111-1111-4111-8111-111111111140", name: "web01", kind: .server,
            platform: "Linux", version: "6.12", address: "198.51.100.10", routeName: "Direct",
            accesses: [Access(id: "ssh", proto: .ssh, titleKey: "SSH", account: "deploy", accountKindKey: "shared", methodKey: "own key")],
            strip: StatusStripData(readings: [
                Reading(labelKey: "Load", value: "0.08 0.10 0.09"),
                Reading(labelKey: "Memory available", value: "1.6 GiB / 2 GiB"),
                Reading(labelKey: "Disk", value: "34 %"),
                Reading(labelKey: "Uptime", value: "9 d"),
            ], minutesAgo: 1)
        ),
        Resource(
            id: "11111111-1111-4111-8111-111111111133", name: "vm01", kind: .virtualMachine,
            platform: "Linux", version: "6.1", address: "198.51.100.30", routeName: "Direct",
            accesses: [Access(id: "ssh", proto: .ssh, titleKey: "SSH", account: "admin", accountKindKey: "personal", methodKey: "certificate")],
            related: [("runs-on", "11111111-1111-4111-8111-111111111131")],
            strip: StatusStripData(readings: [], minutesAgo: 0, unsupported: false)
        ),
        Resource(
            id: "11111111-1111-4111-8111-111111111111", name: "router02", kind: .router,
            platform: "RouterOS", version: "7.24.7", address: "192.0.2.1", routeName: "Org B NetBird",
            accesses: [
                Access(id: "ssh", proto: .ssh, titleKey: "SSH", account: "backup", accountKindKey: "shared", methodKey: "key from ssh-agent"),
                Access(id: "panel", proto: .web, titleKey: "WebFig", account: "operator", accountKindKey: "shared", methodKey: "password from the vault", url: "https://router02.example.com/"),
            ],
            status: .routeProblem,
            facts: [("interfaces", "ether1, ether2"), ("memory-mib", "1024")],
            procedureIDs: ["proc-vpn"],
            strip: StatusStripData(readings: [
                Reading(labelKey: "CPU", value: "11 %", stale: true),
                Reading(labelKey: "Memory free", value: "655 MiB / 1 GiB", stale: true),
                Reading(labelKey: "Disk", value: "41 %", stale: true),
                Reading(labelKey: "Uptime", value: "2 d 7 h", stale: true),
            ], minutesAgo: 47, stale: true, failureKey: "Last reading failed: the route is not confirmed")
        ),
        Resource(
            id: "11111111-1111-4111-8111-111111111150", name: "files01", kind: .windowsHost,
            platform: "Windows Server", version: "2025", address: "203.0.113.20", routeName: "Org B NetBird",
            accesses: [Access(id: "rdp", proto: .rdp, titleKey: "Remote desktop", account: "files-admin", accountKindKey: "personal", methodKey: "password from the vault")],
            status: .warning("Backup failed"),
            noteIDs: ["note-files01"], procedureIDs: [],
            events: [HistoryEvent(date: "2026-12-02", summaryKey: "The last backup failed", sourceKey: "reading · incident")],
            related: [("depends-on", "11111111-1111-4111-8111-111111111151")],
            strip: StatusStripData(readings: [], minutesAgo: 0, unsupported: true)
        ),
        Resource(
            id: "11111111-1111-4111-8111-111111111151", name: "nas01", kind: .storage,
            platform: "Linux", version: nil, address: "203.0.113.30", routeName: "Org B NetBird",
            accesses: [
                Access(id: "panel", proto: .web, titleKey: "Web panel", account: "admin", accountKindKey: "shared", methodKey: "password from the vault", url: "https://nas01.example.com/"),
                Access(id: "ssh", proto: .ssh, titleKey: "SSH", account: "admin", accountKindKey: "shared", methodKey: "key"),
            ],
            strip: StatusStripData(readings: [
                Reading(labelKey: "Load", value: "0.30 0.25 0.20"),
                Reading(labelKey: "Memory available", value: "2.9 GiB / 4 GiB"),
                Reading(labelKey: "Disk", value: "77 %"),
                Reading(labelKey: "Uptime", value: "30 d"),
            ], minutesAgo: 6)
        ),
        Resource(
            id: "11111111-1111-4111-8111-111111111160", name: "home-router", kind: .router,
            platform: "RouterOS", version: "7.24.7", address: "192.0.2.254", routeName: "Home network",
            accesses: [
                Access(id: "panel", proto: .web, titleKey: "WebFig", account: "admin", accountKindKey: "personal", methodKey: "password from the vault", url: "https://home-router.example.com/"),
                Access(id: "ssh", proto: .ssh, titleKey: "SSH", account: "admin", accountKindKey: "personal", methodKey: "key"),
            ],
            strip: StatusStripData(readings: [
                Reading(labelKey: "CPU", value: "2 %"),
                Reading(labelKey: "Memory free", value: "201 MiB / 256 MiB"),
                Reading(labelKey: "Disk", value: "18 %"),
                Reading(labelKey: "Uptime", value: "44 d"),
            ], minutesAgo: 5)
        ),
        Resource(
            id: "11111111-1111-4111-8111-111111111161", name: "pi01", kind: .server,
            platform: "Linux", version: "6.12", address: "192.0.2.60", routeName: "Home network",
            accesses: [Access(id: "ssh", proto: .ssh, titleKey: "SSH", account: "pi", accountKindKey: "personal", methodKey: "key")],
            strip: StatusStripData(readings: [
                Reading(labelKey: "Load", value: "0.02 0.05 0.01"),
                Reading(labelKey: "Memory available", value: "3.4 GiB / 4 GiB"),
                Reading(labelKey: "Disk", value: "22 %"),
                Reading(labelKey: "Uptime", value: "17 d"),
            ], minutesAgo: 2)
        ),
    ]

    static let workspaces: [Workspace] = [
        Workspace(id: "11111111-1111-4111-8111-111111111101", name: "Example workspace", spaces: [
            Space(id: "11111111-1111-4111-8111-111111111102", name: "Org A", locations: [
                Location(id: "11111111-1111-4111-8111-111111111103", name: "Rack", resourceIDs: [
                    "11111111-1111-4111-8111-111111111107",
                    "11111111-1111-4111-8111-111111111120",
                    "11111111-1111-4111-8111-111111111131",
                ], description: "The server room at the main office."),
                Location(id: "11111111-1111-4111-8111-111111111104", name: "Hosting", resourceIDs: [
                    "11111111-1111-4111-8111-111111111140",
                    "11111111-1111-4111-8111-111111111133",
                ], description: "Virtual servers at a hosting provider."),
            ], looseResourceIDs: [], description: "A customer with an office rack and a few servers at a hosting provider."),
            Space(id: "11111111-1111-4111-8111-111111111130", name: "Org B", locations: [
                Location(id: "11111111-1111-4111-8111-111111111135", name: "Branch office", resourceIDs: [
                    "11111111-1111-4111-8111-111111111111",
                    "11111111-1111-4111-8111-111111111150",
                    "11111111-1111-4111-8111-111111111151",
                ], description: "The network cabinet at the branch."),
            ], looseResourceIDs: [], description: "A customer with one branch office, reached over NetBird."),
        ]),
        Workspace(id: "11111111-1111-4111-8111-111111111170", name: "Personal", spaces: [
            Space(id: "11111111-1111-4111-8111-111111111171", name: "Home lab", locations: [], looseResourceIDs: [
                "11111111-1111-4111-8111-111111111160",
                "11111111-1111-4111-8111-111111111161",
            ], description: "A small lab at home."),
        ]),
    ]

    static let defaultFavourites = [
        "11111111-1111-4111-8111-111111111107",
        "11111111-1111-4111-8111-111111111120",
    ]

    static func resource(_ id: String) -> Resource? { resources.first { $0.id == id } }
    static func resourceNamed(_ name: String) -> Resource? { resources.first { $0.name == name } }

    /// "Org A › Rack" for a resource.
    static func path(of resourceID: String) -> (workspace: String, space: String, location: String?) {
        for w in workspaces {
            for s in w.spaces {
                if s.looseResourceIDs.contains(resourceID) { return (w.name, s.name, nil) }
                for l in s.locations where l.resourceIDs.contains(resourceID) { return (w.name, s.name, l.name) }
            }
        }
        return ("", "", nil)
    }

    // MARK: Documents (workspace data, so not translated)

    static let docs: [Doc] = [
        Doc(
            id: "proc-vpn", kind: .procedure, title: "Check a failed VPN tunnel",
            summary: "Read the tunnel state and its route. Changes nothing.",
            resourceIDs: ["11111111-1111-4111-8111-111111111107", "11111111-1111-4111-8111-111111111111"],
            sections: [
                DocSection(heading: "When to use it", blocks: [
                    .paragraph("The tunnel is down and the router is reachable. Use it before you change anything, so that the cause is known first."),
                ]),
                DocSection(heading: "Steps", blocks: [
                    .steps(["Read the state of the tunnel and the time of its last handshake."]),
                    .command("/interface wireguard peers print detail where interface=wg-lab"),
                    .steps(["Check that the route to the remote network uses the tunnel."]),
                    .command("/ip route print where dst-address=198.51.100.0/24"),
                    .steps(["If the handshake is older than two minutes, check the endpoint from the router."]),
                    .command("/ping 203.0.113.7 count=3"),
                ]),
                DocSection(heading: "Expected result", blocks: [
                    .paragraph("The cause is known. Nothing has changed on the router."),
                ]),
                DocSection(heading: "Verification", blocks: [
                    .paragraph("Not needed, because nothing changes."),
                ]),
                DocSection(heading: "Rollback", blocks: [
                    .paragraph("Not needed. A fix is a separate procedure and needs an approved plan."),
                ]),
            ],
            meta: [("effect", "read"), ("owner", "Network team"), ("applies to", "RouterOS 7.x"), ("checked", "2026-12-01, format example only")]
        ),
        Doc(
            id: "proc-peer", kind: .procedure, title: "Restart a WireGuard peer",
            summary: "Disable and enable one peer. Interrupts the tunnel for a few seconds.",
            resourceIDs: ["11111111-1111-4111-8111-111111111107"],
            sections: [
                DocSection(heading: "When to use it", blocks: [
                    .paragraph("The peer has no recent handshake, the endpoint answers, and the configuration is correct."),
                ]),
                DocSection(heading: "Steps", blocks: [
                    .steps(["Disable the peer."]),
                    .command("/interface wireguard peers disable [find comment=\"org-b\"]"),
                    .steps(["Enable it again."]),
                    .command("/interface wireguard peers enable [find comment=\"org-b\"]"),
                ]),
                DocSection(heading: "Expected result", blocks: [
                    .paragraph("A new handshake within two minutes."),
                ]),
                DocSection(heading: "Verification", blocks: [
                    .command("/interface wireguard peers print where comment=\"org-b\""),
                ]),
                DocSection(heading: "Rollback", blocks: [
                    .paragraph("Enable the peer if it stays disabled."),
                    .command("/interface wireguard peers enable [find comment=\"org-b\"]"),
                ]),
            ],
            meta: [("effect", "change"), ("owner", "Network team"), ("applies to", "RouterOS 7.x")],
            spaceID: "11111111-1111-4111-8111-111111111102"
        ),
        Doc(
            id: "proc-disk", kind: .procedure, title: "Free disk space on a Linux server",
            summary: "Find what fills the disk. Removing files is a separate, approved step.",
            resourceIDs: ["11111111-1111-4111-8111-111111111120"],
            sections: [
                DocSection(heading: "When to use it", blocks: [
                    .paragraph("A disk is at least 90 % full."),
                ]),
                DocSection(heading: "Steps", blocks: [
                    .steps(["Show the usage of each file system."]),
                    .command("df -h"),
                    .steps(["Find the largest folders under /var."]),
                    .command("du -xh /var --max-depth=2 | sort -h | tail -n 15"),
                    .steps(["Check the size of the system journal."]),
                    .command("journalctl --disk-usage"),
                ]),
                DocSection(heading: "Expected result", blocks: [
                    .paragraph("You know which folder grew. Nothing is removed yet."),
                ]),
                DocSection(heading: "Verification", blocks: [.paragraph("Not needed, because nothing changes.")]),
                DocSection(heading: "Rollback", blocks: [.paragraph("Not needed.")]),
            ],
            meta: [("effect", "read"), ("owner", "Server team"), ("applies to", "Linux with systemd")],
            spaceID: "11111111-1111-4111-8111-111111111102"
        ),
        Doc(
            id: "note-router01", kind: .note, title: "router01: WireGuard to the branch",
            summary: "Why the tunnel has a keepalive, and who to call at the provider.",
            resourceIDs: ["11111111-1111-4111-8111-111111111107"],
            sections: [
                DocSection(heading: "Keepalive", blocks: [
                    .paragraph("The provider drops idle UDP flows after 60 seconds, so the peer has a keepalive of 25 seconds. Do not remove it."),
                ]),
                DocSection(heading: "Provider", blocks: [
                    .paragraph("Support is reachable at support@example.com. The contract number is in the vault item, not here."),
                ]),
            ],
            meta: [("saved in", "Example workspace (git)"), ("visible to", "everyone with access to the workspace")],
            spaceID: "11111111-1111-4111-8111-111111111102"
        ),
        Doc(
            id: "note-server01", kind: .note, title: "server01: log rotation",
            summary: "The application writes large logs to /var/log/app.",
            resourceIDs: ["11111111-1111-4111-8111-111111111120"],
            sections: [
                DocSection(heading: "Logs", blocks: [
                    .paragraph("The application keeps 14 days of logs. Rotation runs at 03:10. After an update, check that the rotation file still exists."),
                    .command("ls -l /etc/logrotate.d/app"),
                ]),
            ],
            meta: [("saved in", "Example workspace (git)"), ("visible to", "everyone with access to the workspace")],
            spaceID: "11111111-1111-4111-8111-111111111102"
        ),
        Doc(
            id: "readme-org-a", kind: .note, title: "README", summary: "", resourceIDs: [], sections: [],
            spaceID: "11111111-1111-4111-8111-111111111102",
            markdown: """
            # Org A

            Two places: the rack at the main office, and a few virtual servers at a hosting provider. Lab WireGuard reaches the office network from outside.

            ## Where things are

            - Network documentation: [docs.example.com/org-a](https://docs.example.com/org-a)
            - Tracker: [tracker.example.com/org-a](https://tracker.example.com/org-a)
            - Server configuration lives in the infrastructure repository. Change it there first.

            ## Before you change something

            Check **Needs attention** below, and tell the customer's contact in the tracker.
            """
        ),
        Doc(
            id: "readme-org-b", kind: .note, title: "README", summary: "", resourceIDs: [], sections: [],
            spaceID: "11111111-1111-4111-8111-111111111130",
            markdown: """
            # Org B

            One branch office, reached over NetBird. Its address range overlaps Org A, so **check the route** before you connect.

            - Tracker: [tracker.example.com/org-b](https://tracker.example.com/org-b)
            - Backup runbook: [docs.example.com/org-b/backup](https://docs.example.com/org-b/backup)
            """
        ),
        Doc(
            id: "readme-home", kind: .note, title: "README", summary: "", resourceIDs: [], sections: [],
            spaceID: "11111111-1111-4111-8111-111111111171",
            markdown: """
            # Home lab

            A router and a small server. Nothing here is urgent.
            """
        ),
        Doc(
            id: "note-files01", kind: .note, title: "files01: backup schedule",
            summary: "When the backup runs, and where it writes.",
            resourceIDs: ["11111111-1111-4111-8111-111111111150"],
            sections: [
                DocSection(heading: "Schedule", blocks: [
                    .paragraph("The backup runs at 01:00 and writes to the share on nas01. It takes about 40 minutes."),
                ]),
            ],
            meta: [("saved in", "Example workspace (git)"), ("visible to", "everyone with access to the workspace")],
            spaceID: "11111111-1111-4111-8111-111111111130"
        ),
    ]

    static func space(_ id: String) -> (Workspace, Space)? {
        for w in workspaces { if let s = w.spaces.first(where: { $0.id == id }) { return (w, s) } }
        return nil
    }

    static func doc(_ id: String) -> Doc? { id == "help" ? helpDoc : docs.first { $0.id == id } }

    // MARK: Fake terminal output (device output, so not translated)

    static func terminalText(for r: Resource, access: Access) -> String {
        if r.platform == "RouterOS" {
            return """
            Connected to \(r.name) (\(r.address)) as \(access.account).
            Host key SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA confirmed on 2026-11-20.

            [\(access.account)@\(r.name)] > /system resource print
                               uptime: 3w0d4h12m
                              version: 7.24.7 (long-term)
                          free-memory: 712.0MiB
                         total-memory: 1024.0MiB
                            cpu-count: 1
                             cpu-load: 4%
                       free-hdd-space: 78.4MiB
                      total-hdd-space: 128.0MiB
                    architecture-name: x86_64
                           board-name: CHR
            [\(access.account)@\(r.name)] > /interface wireguard peers print
            Columns: INTERFACE, PUBLIC-KEY, ENDPOINT-ADDRESS, ALLOWED-ADDRESS, LAST-HANDSHAKE
            #  INTERFACE  PUBLIC-KEY      ENDPOINT-ADDRESS  ALLOWED-ADDRESS    LAST-HANDSHAKE
            0  wg-lab     BBBBBBBBBBB...  203.0.113.7       198.51.100.0/24    3h12m40s
            [\(access.account)@\(r.name)] >
            """
        }
        return """
        Connected to \(r.name) (\(r.address)) as \(access.account).
        Host key SHA256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB confirmed on 2026-10-02.

        \(access.account)@\(r.name):~$ uptime
         14:02:11 up 63 days,  2:41,  1 user,  load average: 0.42, 0.38, 0.35
        \(access.account)@\(r.name):~$ df -h /
        Filesystem      Size  Used Avail Use% Mounted on
        /dev/vda1        40G   36G  3.6G  91% /
        \(access.account)@\(r.name):~$
        """
    }
}
