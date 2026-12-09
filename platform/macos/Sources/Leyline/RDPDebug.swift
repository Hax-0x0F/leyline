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
            // `log-off` as what a server does.
            connection.send(.text(info["value"] ?? ""))
            log("rdp typed")
        case "rdp-share":
            switch info["value"] {
            case "clipboard-on": connection.sharing.clipboard = true
            case "clipboard-off": connection.sharing.clipboard = false
            case "folder-off": connection.sharing.folder = nil
            default:
                // As the open panel's choice of a folder.
                guard let path = info["path"], path.hasPrefix("/") else { log("error no folder"); return true }
                connection.sharing.folder = path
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
    #else
    static func handle(_ action: String, _ info: [String: String], request id: String, main: MainWindowController) -> Bool { false }
    #endif
}
