import AppKit
import LeylineRDP

/// The Debug bridge's actions for the RDP tab (scripts/ui.sh, rdp-*), on the
/// selected tab. Release builds contain none of it. Nothing here reads or
/// logs a password: the login goes through the core's steps as for a person.
@MainActor
enum RDPDebug {
    #if DEBUG
    static func handle(_ action: String, _ info: [String: String], request id: String, main: MainWindowController) -> Bool {
        let log = { (text: String) in DebugBridge.log(text, request: id) }
        guard action.hasPrefix("rdp-") else { return false }
        guard let tab = main.selectedRDP else {
            log("error the selected tab is not an RDP tab")
            return true
        }
        let connection = tab.connection
        switch action {
        case "rdp-state":
            let size = tab.desktopView.shownSize.map { "\($0.0)x\($0.1)" } ?? "-"
            log("rdp \(connection.debugState) desktop=\(size) bar=\(tab.bar.stateLabel.stringValue.debugDescription) target=\(tab.bar.targetLabel.stringValue.debugDescription)")
        case "rdp-type":
            // Text as if typed; the stand-in helper reads `lose-link` and
            // `log-off` as what a server does. Only in a GUI loop, as
            // `rdp-share` with a folder: the request can come from any
            // process of this user (DebugBridge), and the text goes to the
            // server as keystrokes.
            guard UITestLaunch.isActive else {
                log("error rdp-type needs a launch with --ui-test (ADR 0027)")
                return true
            }
            connection.send(.text(info["value"] ?? ""))
            log("rdp typed")
        case "rdp-share":
            switch info["value"] {
            case "clipboard-on": connection.sharing.clipboard = true
            case "clipboard-off": connection.sharing.clipboard = false
            case "folder-off": connection.sharing.folder = nil
            default:
                // As the open panel's choice of a folder, but only a test
                // folder of a GUI loop: the request can come from any
                // process of this user (DebugBridge), and the folder goes
                // to the server.
                guard UITestLaunch.isActive else {
                    log("error rdp-share folder needs a launch with --ui-test (ADR 0027)")
                    return true
                }
                guard let path = info["path"],
                      let real = sharedFolder(path, uiFolder: DebugBridge.uiFolder, temporary: NSTemporaryDirectory()) else {
                    log("error the folder is not under the guard's roots: .build/ui or $TMPDIR/leyline-ui-<name> (ADR 0027)")
                    return true
                }
                connection.sharing.folder = real
            }
            log("rdp share \(connection.debugState)")
        case "rdp-stop-sharing":
            tab.stopSharing(nil)
            log("rdp stop sharing asked")
        case "rdp-disconnect":
            tab.disconnect(nil)
            log("rdp disconnect asked")
        case "rdp-connect":
            tab.connect()
            log("rdp connect asked")
        default:
            log("error unknown rdp action \(action)")
        }
        return true
    }

    /// The real path of `path` when it is a folder that the launch guard
    /// allows (scripts/launch-guard.sh, `in_roots`): this checkout's
    /// `.build/ui`, or a `leyline-ui-<name>` folder directly in the
    /// temporary folder, or below them. Links are resolved first, so none
    /// leads out. Nil for anything else.
    nonisolated static func sharedFolder(_ path: String, uiFolder: String?, temporary: String) -> String? {
        guard path.hasPrefix("/"), let real = resolved(path) else { return nil }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: real, isDirectory: &isFolder), isFolder.boolValue else { return nil }
        func under(_ root: String) -> Bool { real == root || real.hasPrefix(root + "/") }
        if let uiFolder, let ui = resolved(uiFolder), under(ui) { return real }
        guard let tmp = resolved(temporary), real.hasPrefix(tmp + "/") else { return nil }
        let first = real.dropFirst(tmp.count + 1).split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
        return first.hasPrefix("leyline-ui-") && first.count > "leyline-ui-".count ? real : nil
    }

    /// The real path, every link resolved, /private kept; nil when it does
    /// not exist.
    nonisolated private static func resolved(_ path: String) -> String? {
        guard let r = realpath(path, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }
    #else
    static func handle(_ action: String, _ info: [String: String], request id: String, main: MainWindowController) -> Bool { false }
    #endif
}
