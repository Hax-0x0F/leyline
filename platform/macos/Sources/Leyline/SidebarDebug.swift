import AppKit
import Foundation

/// The Debug bridge's actions for a resource row's access buttons and its
/// Connect With menu (scripts/ui-sidebar.sh, issue #99). Release builds
/// contain none of it. The bridge never moves the pointer: `sidebar-hover`
/// shows the buttons as the pointer over the row would.
@MainActor
enum SidebarDebug {
    #if DEBUG
    static func handle(_ action: String, _ info: [String: String], request id: String, main: MainWindowController) -> Bool {
        func log(_ message: String) { DebugBridge.log(message, request: id) }
        let object = info["id_value"] ?? ""
        switch action {
        case "sidebar-hover":
            let shown = main.sidebar.debugHover(objectID: object == "none" ? nil : object)
            log(shown ? "sidebar hover row=\(object)" : "error no row with id \(object)")
        case "sidebar-buttons":
            // Each row that shows its buttons: identifier|label|help tag.
            let rows = main.sidebar.debugAccessButtons
            let data = (try? JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys])) ?? Data()
            log("sidebar buttons rows=\(String(decoding: data, as: UTF8.self))")
        case "sidebar-press":
            let access = info["value"] ?? ""
            let pressed = main.sidebar.debugPressAccess(objectID: object, access: access)
            log(pressed ? "sidebar press asked access=\(access)" : "error no shown button \(access) on \(object)")
        case "sidebar-layout":
            // A LAYOUT line for .baseline/layout_diff.py; `value` is
            // `<kind> <step>`, kind start, type (hover) or scroll.
            let parts = (info["value"] ?? "start start").split(separator: " ", maxSplits: 1).map(String.init)
            let snapshot = main.sidebar.debugLayoutSnapshot(step: parts.count > 1 ? parts[1] : parts[0], kind: parts[0], field: "pointer")
            let data = (try? JSONSerialization.data(withJSONObject: snapshot, options: [.sortedKeys])) ?? Data()
            log("LAYOUT \(String(decoding: data, as: UTF8.self))")
        case "sidebar-width":
            // The sidebar's width in points, as dragging its divider does
            // (the window keeps its own limits: 200 to 420).
            // `current` only reads it.
            if info["value"] != "current" {
                main.split.splitView.setPosition(CGFloat(Double(info["value"] ?? "") ?? 0), ofDividerAt: 0)
                main.window?.layoutIfNeeded()
                main.window?.displayIfNeeded()
            }
            log("sidebar width=\(Int(main.sidebar.view.frame.width))")
        case "sidebar-fit":
            // `name|name width|width the text needs|fit` of a resource row.
            guard let fit = main.sidebar.debugRowFit(objectID: object) else { log("error no row with id \(object)"); return true }
            log("sidebar fit \(fit)")
        case "sidebar-compact-menu":
            guard let items = main.sidebar.debugCompactMenu(objectID: object) else { log("sidebar compact menu none"); return true }
            log("sidebar compact menu items=\(items)")
        case "sidebar-scroll":
            main.sidebar.debugScroll(by: CGFloat(Double(info["value"] ?? "") ?? 0))
            log("sidebar scrolled")
        case "sidebar-menu":
            guard let menu = main.sidebar.debugRowMenu(objectID: object) else { log("error no menu for \(object)"); return true }
            let connect = menu.items.first { $0.accessibilityIdentifier() == "sidebar.connectWith" }
            let entries = connect?.submenu?.items.filter { !$0.isAlternate }.map(\.title) ?? []
            log("sidebar menu items=\(menu.items.filter { !$0.isSeparatorItem }.map(\.title)) connectWith=\(entries)")
        case "sidebar-menu-run":
            // Runs Connect With › the entry with this id.
            let access = info["value"] ?? ""
            guard let item = main.sidebar.debugRowMenu(objectID: object)?.items
                .first(where: { $0.accessibilityIdentifier() == "sidebar.connectWith" })?.submenu?.items
                .first(where: { !$0.isAlternate && $0.accessibilityIdentifier() == "access.\(access)" }) as? ClosureMenuItem
            else { log("error no Connect With item \(access)"); return true }
            _ = item.target?.perform(item.action, with: item)
            log("sidebar menu ran access=\(access)")
        default:
            return false
        }
        return true
    }
    #else
    static func handle(_ action: String, _ info: [String: String], request id: String, main: MainWindowController) -> Bool { false }
    #endif
}
