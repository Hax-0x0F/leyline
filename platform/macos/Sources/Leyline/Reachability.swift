import AppKit
import LeylineFFI
import LeylineKit
import Observation
import SwiftUI

/// The reachability of resources (ADR 0033, sections 4 and 5). The core
/// checks, on a background thread; this keeps the last results in memory and
/// says when to check: when a workspace opens, when a resource is selected,
/// and every 2 minutes for the resources on screen. A result younger than
/// that is not checked again. Each workspace can be turned off in Settings.
@MainActor
@Observable
final class ReachabilityCenter {
    static let shared = ReachabilityCenter()
    static let interval: TimeInterval = 120
    static let changed = Notification.Name("LeylineReachabilityChanged")
    /// Set at the person's first Connect to a local address: before it, no
    /// check brings up macOS's Local Network dialog.
    static let connectedKey = "ReachabilityFirstLocalConnect"

    struct State: Equatable {
        var mark: ReachabilityMark
        var why: ReachabilityWhy?
        /// Why a check that ran says nothing about the resource.
        var gap: Gap?
    }

    enum Gap: Equatable { case noEntry, unreadable }

    /// By workspace, then by resource id.
    private var results: [UUID: [String: State]] = [:]
    /// Whether the checks are on, once local state has been read.
    private(set) var enabled: [UUID: Bool] = [:]
    @ObservationIgnored private var checked: [UUID: [String: Date]] = [:]
    @ObservationIgnored private var checkers: [UUID: (core: ObjectIdentifier, checker: ReachabilityChecker)] = [:]
    @ObservationIgnored private var timer: Timer?
    /// The resources on screen, by workspace.
    /// Told of each connection a person starts, for tests.
    @ObservationIgnored var onPersonConnects: (String) -> Void = { _ in }
    @ObservationIgnored var shown: () -> [(LoadedWorkspace, [String])] = { [] }

    /// Whether the app connects by itself. A GUI loop reaches synthetic
    /// servers only, so there the Debug bridge injects results or asks for a
    /// check.
    static var probesByItself: Bool {
        #if DEBUG
        !UITestLaunch.isActive && !TestRun.isActive
        #else
        true
        #endif
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkShown() }
        }
    }

    func checkShown() {
        for (workspace, ids) in shown() { check(workspace, ids) }
    }

    /// The state to show for a resource; unknown until something says more.
    func state(_ workspace: UUID, resource id: String?) -> State {
        if enabled[workspace] == false { return State(mark: .unknown, why: .checksOff) }
        return id.flatMap { results[workspace]?[$0] } ?? State(mark: .unknown, why: nil)
    }

    /// Checks the resources whose results are old, unless the checks are off.
    /// `force` also checks young ones, for the Debug bridge.
    func check(_ workspace: LoadedWorkspace, _ ids: [String], force: Bool = false) {
        let now = Date()
        // A little early counts, so the 2-minute round does not slip to the
        // next tick.
        let due = ids.filter { force || now.timeIntervalSince(checked[workspace.id]?[$0] ?? .distantPast) >= Self.interval - 5 }
        guard !due.isEmpty else { return }
        for id in due { checked[workspace.id, default: [:]][id] = now }
        Task {
            let on = await checksOn(workspace)
            guard on, force || Self.probesByItself else { return }
            let checker = checker(for: workspace)
            let local: LocalNetworkPolicy = LocalDefaults.store.bool(forKey: Self.connectedKey) ? .allowed : .afterFirstConnect
            let found = await Task.detached(priority: .utility) {
                checker.check(resources: due, checksOn: true, local: local)
            }.value
            // The workspace may have closed, or the checks been turned off.
            guard WorkspaceStore.shared.workspace(workspace.id) != nil, enabled[workspace.id] != false else { return }
            record(found, due: due, in: workspace.id) { id in
                WorkspaceStore.shared.workspace(workspace.id).map { Self.hasNoEntry($0, id) } ?? false
            }
        }
    }

    /// Whether the resource with this id can be read and has no access
    /// entry.
    static func hasNoEntry(_ workspace: LoadedWorkspace, _ id: String) -> Bool {
        workspace.tree.spaces.contains { space in
            ResourceTree.resource(id: id, in: space).map { SessionOpening.entries(workspace, $0.file)?.isEmpty == true } ?? false
        }
    }

    /// Keeps what a check found. The core answers nothing for a resource
    /// without an access entry, which is said, and for one whose file cannot
    /// be read, which is only "Not checked". Both are due again at the next
    /// round, when that may have changed.
    func record(_ found: [ResourceReachability], due: [String], in workspace: UUID, noEntry: (String) -> Bool) {
        for r in found { results[workspace, default: [:]][r.resource] = State(mark: r.summary.mark, why: r.summary.why) }
        for id in Set(due).subtracting(found.map(\.resource)) {
            results[workspace, default: [:]][id] = State(mark: .unknown, why: nil, gap: noEntry(id) ? .noEntry : .unreadable)
            checked[workspace]?[id] = nil
        }
        post()
    }

    private func checker(for workspace: LoadedWorkspace) -> ReachabilityChecker {
        let core = workspace.core
        if let known = checkers[workspace.id], known.core == ObjectIdentifier(core) { return known.checker }
        let made = ReachabilityChecker(workspace: core)
        checkers[workspace.id] = (ObjectIdentifier(core), made)
        return made
    }

    /// The workspace's switch, from local state. If local state cannot be
    /// read, the person may have turned the checks off: they stay off.
    @discardableResult
    func checksOn(_ workspace: LoadedWorkspace) async -> Bool {
        if let known = enabled[workspace.id] { return known }
        var on = false
        if case let .success(logins) = await LoginsHub.shared.logins(for: workspace) {
            on = await Task.detached { logins.reachabilityChecksOn() }.value
        }
        // A choice made meanwhile wins.
        if let known = enabled[workspace.id] { return known }
        enabled[workspace.id] = on
        post()
        return on
    }

    /// Turns a workspace's checks on or off and saves the choice on this
    /// computer. Returns whether it was saved.
    func setChecks(_ on: Bool, for workspace: LoadedWorkspace) async -> Bool {
        guard case let .success(logins) = await LoginsHub.shared.logins(for: workspace, retry: true) else { return false }
        let saved = await Task.detached { (try? logins.setReachabilityChecksOn(on: on)) != nil }.value
        guard saved else { return false }
        enabled[workspace.id] = on
        results[workspace.id] = nil
        checked[workspace.id] = nil
        checkers[workspace.id]?.checker.forget()
        post()
        if on { checkShown() }
        return true
    }

    /// Forgets the closed workspaces.
    func keep(_ open: Set<UUID>) {
        for id in Set(checkers.keys).union(results.keys).union(enabled.keys).subtracting(open) {
            checkers[id] = nil
            results[id] = nil
            checked[id] = nil
            enabled[id] = nil
        }
    }

    /// The person connects to `host`. From the first local one on, checks
    /// may reach the local network.
    func personConnects(to host: String) {
        onPersonConnects(host)
        guard !LocalDefaults.store.bool(forKey: Self.connectedKey) else { return }
        Task {
            guard await Task.detached(operation: { LocalAddress.isLocalLookingUp(host) }).value else { return }
            LocalDefaults.store.set(true, forKey: Self.connectedKey)
            DebugBridge.log("reachability local network allowed")
            checked = [:]
            checkShown()
        }
    }

    /// Sets a result as a check would, for the Debug bridge: GUI loops reach
    /// loopback only, which the core never checks.
    func inject(_ workspace: UUID, resource: String, _ state: State) {
        results[workspace, default: [:]][resource] = state
        post()
    }

    private func post() { NotificationCenter.default.post(name: Self.changed, object: nil) }
}

/// What a mark says, in words and as a symbol. The three differ in shape as
/// well as colour (HIG, Accessibility).
enum ReachabilityText {
    static func state(_ mark: ReachabilityMark) -> String {
        switch mark {
        case .reachable: L("Reachable")
        case .unreachable: L("Unreachable")
        case .unknown: L("Not checked")
        }
    }

    static func reason(_ why: ReachabilityWhy?) -> String? {
        guard let why else { return nil }
        return switch why {
        case let .answered(port): Lf("Port %lld answered", Int64(port))
        case let .refused(port): Lf("Port %lld refused", Int64(port))
        case let .noAnswer(seconds): Lf("No answer in %lld s", Int64(seconds))
        case .noRoute: L("No route to the host")
        case .nameNotFound: L("Name not found")
        case .failed: L("The check failed")
        case .checksOff: L("Checks off")
        case .behindJumpHost: L("Not checked: behind a jump host")
        case .externalRoute: L("Not checked: the route is outside Leyline")
        case .routeChosenLater: L("Not checked: the route is chosen at Connect")
        case .routeUnreadable: L("Not checked: the route cannot be read")
        case .noAddress: L("Not checked: no address")
        case .connector: L("Not checked: reached through a connector")
        case .loopback: L("Not checked: this computer’s own address")
        case .untilFirstConnect: L("Not checked until the first Connect")
        }
    }

    /// The mark's VoiceOver label and the text in the details and the
    /// table's help. "Not checked" always says why.
    static func text(_ state: ReachabilityCenter.State) -> String {
        guard let reason = reason(state.why) else {
            guard state.mark == .unknown else { return self.state(state.mark) }
            return switch state.gap {
            case .noEntry: L("Not checked: no access entries")
            case .unreadable: self.state(.unknown)
            case nil: L("Not checked yet")
            }
        }
        return state.mark == .unknown ? reason : Lf("%@: %@", self.state(state.mark), reason)
    }

    /// The table cell's words: the reason alone, since the mark beside it
    /// already says the state in its shape (ADR 0033, section 4, "Port 22
    /// refused"). The cell's help and VoiceOver have the whole text.
    static func cell(_ state: ReachabilityCenter.State) -> String {
        reason(state.why) ?? text(state)
    }

    static func symbol(_ mark: ReachabilityMark) -> String {
        switch mark {
        case .reachable: "circle.fill"
        case .unreachable: "xmark.circle.fill"
        case .unknown: "circle"
        }
    }

    static func color(_ mark: ReachabilityMark) -> NSColor {
        switch mark {
        case .reachable: .systemGreen
        case .unreachable: .systemRed
        case .unknown: .secondaryLabelColor
        }
    }
}

/// The mark and its words, for the details and the overview table.
struct ReachabilityLabel: View {
    let state: ReachabilityCenter.State
    /// In a table cell: shorter words, on two lines where they need them.
    var inCell = false

    var body: some View {
        Label {
            Text(inCell ? ReachabilityText.cell(state) : ReachabilityText.text(state))
                .lineLimit(inCell ? 2 : nil)
        } icon: {
            Image(systemName: ReachabilityText.symbol(state.mark))
                .foregroundStyle(Color(nsColor: ReachabilityText.color(state.mark)))
                .imageScale(.small)
        }
        .labelStyle(.titleAndIcon)
    }
}

/// Settings, Reachability: one switch for each open workspace.
struct ReachabilityPaneView: View {
    @State private var failed = false
    private var center = ReachabilityCenter.shared

    var body: some View {
        Form {
            Section {
                if WorkspaceStore.shared.workspaces.isEmpty {
                    Text(L("Open a workspace to set its checks.")).foregroundStyle(.secondary)
                }
                ForEach(WorkspaceStore.shared.workspaces, id: \.id) { workspace in
                    Toggle(Lf("Check reachability in %@", workspace.name), isOn: Binding(
                        get: { center.enabled[workspace.id] ?? false },
                        set: { on in Task { failed = !(await center.setChecks(on, for: workspace)) } }
                    ))
                    .disabled(center.enabled[workspace.id] == nil)
                    .accessibilityIdentifier("settings.reachability.\(workspace.tree.workspace.id ?? workspace.name)")
                    .task { await center.checksOn(workspace) }
                }
                if failed {
                    Label(L("The setting could not be saved. Check that the keychain is unlocked."), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            } footer: {
                Text(L("Leyline opens a connection to each address and port and closes it at once. It sends nothing and never logs in. A device may record each check. The setting stays on this computer."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .settingsPaneFrame()
    }
}

#if DEBUG
/// The Debug bridge's reachability commands.
@MainActor
enum ReachabilityDebug {
    static func handle(_ action: String, _ info: [String: String], request id: String, main: MainWindowController) -> Bool {
        let center = ReachabilityCenter.shared
        switch action {
        case "reachability":
            // `value` is "<mark> [why] [number]", such as "unreachable refused 22".
            let parts = (info["value"] ?? "").split(separator: " ").map(String.init)
            let object = info["id_value"] ?? ""
            let marks: [String: ReachabilityMark] = ["reachable": .reachable, "unreachable": .unreachable, "unknown": .unknown]
            guard let workspace = main.currentWorkspace, let mark = parts.first.flatMap({ marks[$0] }) else {
                DebugBridge.log("error reachability <object id> reachable|unreachable|unknown [reason] [number]", request: id)
                return true
            }
            let number = parts.count > 2 ? UInt16(parts[2]) ?? 0 : 0
            let why: ReachabilityWhy? = switch parts.count > 1 ? parts[1] : "" {
            case "answered": .answered(port: number)
            case "refused": .refused(port: number)
            case "no-answer": .noAnswer(seconds: UInt64(number))
            case "jump": .behindJumpHost
            case "off": .checksOff
            case "until-connect": .untilFirstConnect
            default: nil
            }
            center.inject(workspace.id, resource: object, ReachabilityCenter.State(mark: mark, why: why))
            DebugBridge.log("reachability set \(object)", request: id)
        case "reachability-check":
            for (workspace, ids) in center.shown() { center.check(workspace, ids, force: true) }
            DebugBridge.log("reachability checking", request: id)
        case "reachability-state":
            for (workspace, ids) in center.shown() {
                for resource in ids {
                    DebugBridge.log("reachability \(resource) \(ReachabilityText.text(center.state(workspace.id, resource: resource)).debugDescription)")
                }
            }
            DebugBridge.log("reachability done", request: id)
        default:
            return false
        }
        return true
    }
}
#endif
