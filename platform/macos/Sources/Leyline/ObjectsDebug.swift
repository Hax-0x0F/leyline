import AppKit
import LeylineFFI
import LeylineKit

/// The Debug bridge's actions for editing spaces and resources
/// (scripts/ui-objects.sh). Release builds contain none of it. A field is
/// named by its JSON Pointer; the log names pointers, never field values.
@MainActor
enum ObjectsDebug {
    #if DEBUG
    static func handle(_ action: String, _ info: [String: String], request id: String, main: MainWindowController) -> Bool {
        func log(_ message: String) { DebugBridge.log(message, request: id) }
        switch action {
        case "object-new-space":
            main.newSpace(nil)
            log("object new space asked")
        case "object-new-resource":
            main.newResource(nil)
            log("object new resource asked")
        case "object-new-location":
            main.newLocation(nil)
            log("object new location asked")
        case "object-delete":
            guard main.selectedObject != nil else { log("error the selected tab is not a space, location or resource"); return true }
            main.deleteObject(nil)
            log("object delete asked")
        case "object-new-location-in-form":
            guard let object = main.selectedObject, object.editing else { log("error no form is open"); return true }
            Task { await object.newLocationFromForm() }
            log("object new location in form asked")
        case "object-command-i":
            // File › Edit… by its key, as the menu runs it.
            func find(_ menu: NSMenu) -> NSMenuItem? {
                menu.items.lazy.compactMap { item in
                    item.keyEquivalent == "i" && item.keyEquivalentModifierMask == .command
                        ? item : item.submenu.flatMap(find)
                }.first
            }
            guard let item = NSApp.mainMenu.flatMap(find), let action = item.action else {
                log("error no menu item has Command-I"); return true
            }
            guard main.validateMenuItem(item) else { log("object command-i disabled"); return true }
            main.perform(action, with: item)
            log("object command-i ran")
        case "object-edit":
            guard let object = main.selectedObject else { log("error the selected tab is not a space or resource"); return true }
            Task { await object.beginEditing() }
            log("object edit asked path=\(object.path.debugDescription)")
        case "object-state":
            guard let object = main.selectedObject else { log("error the selected tab is not a space or resource"); return true }
            log("object state \(object.debugState) title=\(object.objectName.debugDescription) edited=\(object.isDirty)")
        case "object-set":
            guard let model = main.selectedObject?.model else { log("error no form is open"); return true }
            let pointer = info["pointer"] ?? ""
            log(set(model, pointer, info["value"] ?? "") ? "object set \(pointer)" : "error cannot set \(pointer)")
        case "object-add-access":
            guard let model = main.selectedObject?.model, let proto = FieldPointer.proto(named: info["value"] ?? "") else {
                log("error no form is open, or an unknown protocol"); return true
            }
            model.access.append(AccessRow(new: proto))
            log("object access added index=\(model.access.count - 1)")
        case "object-remove-access":
            guard let model = main.selectedObject?.model, let i = Int(info["value"] ?? ""), model.access.indices.contains(i) else {
                log("error no such access entry"); return true
            }
            model.access.remove(at: i)
            log("object access removed index=\(i)")
        case "object-add-defaults":
            guard let model = main.selectedObject?.model, let proto = FieldPointer.proto(named: info["value"] ?? ""),
                  model.protocolsWithoutDefaults.contains(proto) else {
                log("error no form is open, or the protocol has defaults"); return true
            }
            model.defaults.append(DefaultRow(new: proto))
            log("object defaults added \(FieldPointer.name(of: proto))")
        case "object-save":
            guard main.selectedObject?.editing == true else { log("error no form is open"); return true }
            main.saveNote(nil)
            log("object save asked")
        case "object-cancel":
            guard main.selectedObject?.editing == true else { log("error no form is open"); return true }
            main.cancelNoteEditing(nil)
            log("object cancel asked")
        case "object-menu", "object-menu-run":
            guard let kind = rowKind(info["id_value"] ?? "") else { log("error no space, location or resource with id \(info["id_value"] ?? "")"); return true }
            let items = main.objectMenuItems(for: kind)
            // An item is named by its place (from 0) or by its title.
            let value = info["value"] ?? ""
            let index = Int(value) ?? items.firstIndex { $0.title == value }
            if action == "object-menu" {
                log("object menu items=\(items.map(\.title))")
            } else if let n = index, items.indices.contains(n), let item = items[n] as? ClosureMenuItem {
                _ = item.target?.perform(item.action, with: item)
                log("object menu ran \(item.title.debugDescription)")
            } else {
                log("error no menu item \(info["value"] ?? "")")
            }
        case "object-add-link":
            guard let model = main.selectedObject?.model else { log("error no form is open"); return true }
            model.links.append(LinkRow(new: .runsOn))
            log("object link added index=\(model.links.count - 1)")
        case "object-remove-link":
            guard let model = main.selectedObject?.model, let i = Int(info["value"] ?? ""), model.links.indices.contains(i) else {
                log("error no such link"); return true
            }
            model.links.remove(at: i)
            log("object link removed index=\(i)")
        case "sidebar-tree":
            log("sidebar tree rows=\(main.sidebar.debugRows)")
        case "sidebar-drop":
            let file = info["value"] ?? "", target = info["id_value"] ?? ""
            let moved = main.sidebar.debugDrop(file: file, onto: target)
            log("sidebar drop asked moves=\(moved)")
        case "undo", "redo":
            guard let undo = main.window?.undoManager else { log("error no undo manager"); return true }
            let title = action == "undo" ? undo.undoMenuItemTitle : undo.redoMenuItemTitle
            let can = action == "undo" ? undo.canUndo : undo.canRedo
            if can { action == "undo" ? undo.undo() : undo.redo() }
            log("\(action) ran=\(can) title=\(title.debugDescription)")
        case "object-menu-validate":
            let item = NSMenuItem(title: "", action: selector(info["value"] ?? ""), keyEquivalent: "")
            let enabled = main.validateMenuItem(item)
            log("object menu-validate enabled=\(enabled) reason=\((item.toolTip ?? "-").debugDescription)")
        default:
            return false
        }
        return true
    }

    /// The File menu's commands, by a short name.
    private static func selector(_ name: String) -> Selector? {
        switch name {
        case "new-space": #selector(MainWindowController.newSpace(_:))
        case "new-resource": #selector(MainWindowController.newResource(_:))
        case "new-location": #selector(MainWindowController.newLocation(_:))
        case "edit", "edit-location", "edit-space", "edit-resource": #selector(MainWindowController.editObjectCommand(_:))
        case "delete": #selector(MainWindowController.deleteObject(_:))
        default: nil
        }
    }

    /// The sidebar row of a space or resource with this id.
    private static func rowKind(_ id: String) -> SidebarNode.Kind? {
        for w in WorkspaceStore.shared.workspaces {
            if w.tree.workspace.id == id { return .workspace(w) }
            for space in w.tree.spaces {
                if space.id == id { return .space(w, space) }
                for l in space.locations where l.id == id { return .location(w, space: space.folder, l) }
                for r in space.resources + space.locations.flatMap(\.resources) where r.id == id { return .resource(w, r) }
            }
        }
        return nil
    }

    /// Sets a field as typing or a choice would. Logins: `none`,
    /// `personal:<slot>` or `shared:<user>`.
    private static func set(_ model: ObjectFormModel, _ pointer: String, _ value: String) -> Bool {
        switch FieldPointer.place(pointer) {
        case let .object(key):
            switch key {
            case "name": model.name = value
            case "space":
                // A new resource's or location's space, by its folder.
                guard model.spaces.contains(where: { $0.folder == value }) else { return false }
                model.spaceFolder = value
            case "type": model.resourceType = value == "service" ? .service : .device
            case "status":
                let statuses: [String: ResourceStatus] = ["active": .active, "planned": .planned, "discovered": .discovered, "retired": .retired]
                guard let s = statuses[value] else { return false }
                model.status = s
            case "category": model.category = value
            case "platform": model.platform = value
            case "version": model.softwareVersion = value
            case "model": model.model = value
            case "serial": model.serial = value
            case "address": model.address = value
            case "tags": model.tags = value
            case "description": model.descriptionText = value
            case "colour":
                guard value.isEmpty || Colour.all.contains(where: { $0.fileName == value }) else { return false }
                model.colour = Colour.all.first { $0.fileName == value }
            case "location": model.location = value.isEmpty ? nil : value
            case "parent": model.parent = value.isEmpty ? nil : value
            default:
                // A link: /links/<n>/relation (runs-on, depends-on,
                // related) or /links/<n>/resource (<space id>/<resource id>).
                let parts = pointer.split(separator: "/").map(String.init)
                guard parts.count == 3, parts[0] == "links", let i = Int(parts[1]), model.links.indices.contains(i) else { return false }
                switch parts[2] {
                case "relation":
                    let relations: [String: Relation] = ["runs-on": .runsOn, "depends-on": .dependsOn, "related": .related]
                    guard let r = relations[value] else { return false }
                    model.links[i].relation = r
                case "resource":
                    let ids = value.split(separator: "/").map(String.init)
                    guard ids.count == 2 else { return false }
                    model.links[i].target = LinkTarget(space: ids[0], resource: ids[1])
                default: return false
                }
            }
            return true
        case let .access(i, key?):
            guard model.access.indices.contains(i) else { return false }
            switch key {
            case "label": model.access[i].label = value
            case "protocol":
                guard let p = FieldPointer.proto(named: value) else { return false }
                model.access[i].proto = p
            case "host": model.access[i].host = value
            case "port": model.access[i].portText = value
            case "url": model.access[i].url = value
            case "route": model.access[i].route = value
            case "connector": model.access[i].connector = value
            case "emergency": model.access[i].emergency = value == "true"
            case "login":
                guard let login = login(value) else { return false }
                model.access[i].login = login.value
            default: return false
            }
            return true
        case let .defaults(name, key?):
            guard let i = model.defaults.firstIndex(where: { FieldPointer.name(of: $0.proto) == name }) else { return false }
            switch key {
            case "port": model.defaults[i].portText = value
            case "route": model.defaults[i].route = value
            case "login":
                guard let login = login(value) else { return false }
                model.defaults[i].login = login.value
            default: return false
            }
            return true
        default:
            return false
        }
    }

    private static func login(_ value: String) -> (value: LoginSuggestion?, Void)? {
        if value == "none" { return (nil, ()) }
        if value.hasPrefix("personal:") { return (.personal(slot: String(value.dropFirst(9)), method: nil), ()) }
        if value.hasPrefix("shared:") { return (.shared(user: String(value.dropFirst(7)), secret: nil, key: nil), ()) }
        return nil
    }
    #else
    static func handle(_ action: String, _ info: [String: String], request id: String, main: MainWindowController) -> Bool { false }
    #endif
}
