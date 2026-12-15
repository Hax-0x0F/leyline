import AppKit
import LeylineFFI
import LeylineKit

// Adding and changing spaces and resources (ADR 0023). Edit shows the form
// in the object's own tab, as a note's editor is shown (ADR 0018). New… asks
// for a name and opens the form in a new tab; its file is made at the first
// Save, so Cancel leaves nothing on disk, because objects cannot be deleted.
// Commands are in the File menu and in the sidebar's context menu (ADR 0020).

extension MainWindowController {
    /// The space's or resource's tab, if the selected tab is one.
    var selectedObject: ObjectTabController? { selected?.controller as? ObjectTabController }

    static func isEditing(_ tab: Tab) -> Bool { (tab.controller as? ObjectTabController)?.editing ?? false }

    /// Lets a space's or resource's tab say when editing starts or ends, or
    /// the form changes, and when the object is gone.
    func wireObject(_ tab: Tab, _ object: ObjectTabController) {
        object.onStateChange = { [weak self, weak tab, weak object] in
            guard let self, let tab, let object, tab.controller === object else { return }
            // The kind's symbol stays: the close button shows unsaved
            // changes (Tabs.swift).
            tab.edited = object.isDirty
            self.updateDocumentEdited()
            self.tabChanged()
        }
        // The bar's own object, not the selected tab: another tab group may
        // have the selection.
        object.onNewLocation = { [weak self, weak object] in
            guard let self, let object, case let .space(folder) = object.object else { return }
            Task { await self.createLocation(space: folder, in: WorkspaceStore.shared.workspace(object.workspaceID)) }
        }
        object.onDelete = { [weak self, weak object] in
            guard let self, let object, object.canDelete, let workspace = WorkspaceStore.shared.workspace(object.workspaceID) else { return }
            Task { await self.delete(object.deletionTarget, in: workspace) }
        }
        object.onGone = { [weak self, weak tab] in
            guard let self, let tab else { return }
            self.close(tab)
        }
        object.onEnded = { [weak self, weak tab, weak object] in
            guard let self, let tab, let object, tab.controller === object else { return }
            self.rebuild(tab)
        }
        // The tab names the file once it exists, so the workspace read again
        // builds its view.
        object.onCreated = { [weak tab] kind in
            guard let tab else { return }
            switch kind {
            case let .resource(file): tab.content = .resource(workspace: tab.content.workspace, file: file)
            case let .space(folder): tab.content = .overview(workspace: tab.content.workspace, space: folder, locationFile: nil)
            case let .location(file):
                guard let folder = ObjectFormModel.spaceFolder(ofLocation: file) else { return }
                tab.content = .overview(workspace: tab.content.workspace, space: folder, locationFile: file)
            }
        }
    }

    /// Opens the form of a new space or resource in a tab of its own. Nothing
    /// is written until the person saves.
    private func openNew(_ kind: ObjectFormModel.Kind, form: ObjectFormValue, space: String?, name: String, in workspace: LoadedWorkspace) {
        // Not the suggested path: a file with that path may appear, or another
        // new form may suggest the same one, and the sidebar would then select
        // this form instead of the file.
        let content = TabContent.newObject(workspace: workspace.id, id: UUID())
        let blank = NSViewController(nibName: nil, bundle: nil)
        blank.view = NSView()
        let controller = ObjectTabController(object: kind, workspaceID: workspace.id, reading: blank)
        let subtitle = space.map { "\(workspace.name) › \(workspace.spaceName($0))" } ?? workspace.name
        let symbol = switch kind {
        case .resource: Format.resourceSymbol(category: nil, type: nil)
        case .location: "building.2"
        case .space: "square.3.layers.3d"
        }
        let tab = Tab(content: content, title: name, subtitle: subtitle, symbol: symbol, controller: controller)
        tab.edited = true
        wireObject(tab, controller)
        addTab(tab)
        controller.beginNew(form: form, space: space)
        updateDocumentEdited()
    }

    // MARK: Commands

    @objc func newSpace(_ sender: Any?) { Task { await createSpace() } }
    @objc func newResource(_ sender: Any?) { Task { await createResource(space: nil, parent: selectedResourceForNew) } }
    @objc func newLocation(_ sender: Any?) { Task { await createLocation(space: nil) } }
    @objc func deleteObject(_ sender: Any?) { Task { await deleteSelectedObject() } }
    @objc func editResource(_ sender: Any?) { Task { await selectedObject?.beginEditing() } }
    @objc func editSpace(_ sender: Any?) { Task { await selectedObject?.beginEditing() } }
    @objc func editLocation(_ sender: Any?) { Task { await selectedObject?.beginEditing() } }

    /// Why spaces and resources cannot be added or changed in a workspace,
    /// or `nil` if they can.
    func objectRefusal(_ workspace: LoadedWorkspace?) -> String? {
        guard let workspace else { return LO("No workspace is open.") }
        return workspace.writing.refusal.map(ObjectText.refusal)
    }

    /// Menu items for spaces and resources. A disabled item says why in its
    /// tooltip; the tab's bar says it too, so the reason is not only there.
    func validateObjectItem(_ item: NSMenuItem) -> Bool {
        let workspace = currentWorkspace
        let refusal = objectRefusal(workspace)
        item.toolTip = refusal
        guard refusal == nil, let workspace else { return false }
        switch item.action {
        case #selector(newSpace(_:)):
            return true
        case #selector(newResource(_:)):
            if workspace.tree.spaces.isEmpty {
                item.toolTip = LO("Add a space first.")
                return false
            }
            return true
        case #selector(newLocation(_:)):
            if workspace.tree.spaces.isEmpty {
                item.toolTip = LO("Add a space first.")
                return false
            }
            return true
        case #selector(deleteObject(_:)):
            // The title follows what is selected, as Move to Trash follows a
            // note.
            item.title = Self.deleteTitle(selectedObject)
            guard let object = selectedObject else { return false }
            return object.canDelete
        case #selector(editResource(_:)):
            guard let object = selectedObject, object.isResource else { return false }
            return !object.editing
        case #selector(editSpace(_:)):
            guard let object = selectedObject, !object.isResource, !object.isLocation else { return false }
            return !object.editing
        case #selector(editLocation(_:)):
            guard let object = selectedObject, object.isLocation else { return false }
            return !object.editing
        default:
            return false
        }
    }

    /// The sidebar's context menu items for a row: hidden, not dimmed, where
    /// they cannot be used (HIG, Context menus).
    func objectMenuItems(for kind: SidebarNode.Kind) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        switch kind {
        case .git: return []
        case let .workspace(w):
            if objectRefusal(w) == nil {
                items.append(item(LO("New Space…"), "sidebar.newSpace") { [weak self] in Task { await self?.createSpace(in: w) } })
                items.append(.separator())
            }
            // Rename and Remove are the File menu's commands for this row's
            // workspace (ADR 0030, section 5). Rename is hidden where the
            // workspace cannot be written; Close and Remove always work.
            if w.writing.refusal == nil || w.isFile {
                items.append(item(LWS("Rename Workspace…"), "sidebar.renameWorkspace") {
                    guard let app = NSApp.delegate as? AppDelegate else { return }
                    Task { await app.renameWorkspace(w) }
                })
            }
            // Also for a workspace that cannot be written.
            items.append(item(L("Close Workspace"), "sidebar.closeWorkspace") { [weak self] in self?.close(workspace: w) })
            items.append(.separator())
            items.append(item(LWS("Remove Workspace…"), "sidebar.removeWorkspace") {
                guard let app = NSApp.delegate as? AppDelegate else { return }
                Task { await app.removeWorkspace(w) }
            })
        case let .space(w, space):
            guard objectRefusal(w) == nil else { return [] }
            items.append(item(LO("Edit Space"), "sidebar.editSpace") { [weak self] in
                self?.editInTab(.overview(workspace: w.id, space: space.folder, locationFile: nil))
            })
            items.append(item(LO("New Resource…"), "sidebar.newResource") { [weak self] in
                Task { await self?.createResource(space: space.folder, in: w) }
            })
            items.append(item(LO("New Location…"), "sidebar.newLocation") { [weak self] in
                Task { await self?.createLocation(space: space.folder, in: w) }
            })
            items.append(item(LN("New Note…"), "sidebar.newNote") { [weak self] in
                Task { await self?.createNote(space: space.folder, in: w) }
            })
            items.append(item(LP("New Procedure…"), "sidebar.newProcedure") { [weak self] in
                Task { await self?.createProcedure(space: space.folder, resourceFile: nil, in: w) }
            })
            items.append(.separator())
            items.append(item(LO("Delete Space…"), "sidebar.deleteSpace") { [weak self] in
                Task { await self?.delete(.space(folder: space.folder), in: w) }
            })
        case let .resource(w, resource):
            guard objectRefusal(w) == nil else { return [] }
            items.append(item(LO("Edit Resource"), "sidebar.editResource") { [weak self] in
                self?.editInTab(.resource(workspace: w.id, file: resource.file))
            })
            let space = w.core.resource(file: resource.file)?.spaceFolder
            items.append(item(LO("New Resource…"), "sidebar.newResource") { [weak self] in
                Task { await self?.createResource(space: space, in: w) }
            })
            // Where the person is: a child of this resource (issue #97).
            if let id = resource.id {
                items.append(item(LOf("New Resource Under “%@”…", D(resource.name)), "sidebar.newResourceUnder") { [weak self] in
                    Task { await self?.createResource(space: space, parent: id, in: w) }
                })
            }
            // The moves a drag makes, for the keyboard and VoiceOver (HIG,
            // Drag and drop: offer alternatives).
            items.append(.separator())
            items.append(item(LO("Move Under…"), "sidebar.moveUnder") { [weak self] in
                Task { await self?.moveUnder(resource, in: w) }
            })
            if resource.parent != nil {
                items.append(item(LO("Move to Top Level"), "sidebar.moveToTop") { [weak self] in
                    self?.moveResource(resource, to: .topLevel, in: w)
                })
            }
            items.append(.separator())
            items.append(item(LO("Delete Resource…"), "sidebar.deleteResource") { [weak self] in
                Task { await self?.delete(.object(path: resource.file), in: w) }
            })
        case let .location(w, space, location):
            guard objectRefusal(w) == nil else { return [] }
            items.append(item(LO("Edit Location"), "sidebar.editLocation") { [weak self] in
                self?.editInTab(.overview(workspace: w.id, space: space, locationFile: location.file))
            })
            items.append(item(LO("New Resource…"), "sidebar.newResource") { [weak self] in
                Task { await self?.createResource(space: space, in: w) }
            })
            items.append(item(LO("New Location…"), "sidebar.newLocation") { [weak self] in
                Task { await self?.createLocation(space: space, in: w) }
            })
            items.append(.separator())
            items.append(item(LO("Delete Location…"), "sidebar.deleteLocation") { [weak self] in
                Task { await self?.delete(.object(path: location.file), in: w) }
            })
        }
        return items
    }

    private func item(_ title: String, _ id: String, _ run: @escaping () -> Void) -> NSMenuItem {
        let item = ClosureMenuItem(title: title, run: run)
        item.setAccessibilityIdentifier(id)
        return item
    }

    /// Opens a resource's form with a new access entry of `proto`, ready to
    /// fill in. Nothing is written until Save.
    func addAccessEntry(file: String, proto: AccessProtocol, in workspace: LoadedWorkspace) async {
        let content = TabContent.resource(workspace: workspace.id, file: file)
        guard show(content), let object = tabs.first(where: { $0.content == content })?.controller as? ObjectTabController,
              await object.beginEditing(), let model = object.model else { return }
        model.access.append(AccessRow(new: proto))
        DebugBridge.log("object access added from page index=\(model.access.count - 1)")
    }

    /// Opens the object's tab and its form.
    func editInTab(_ content: TabContent) {
        guard show(content), let object = tabs.first(where: { $0.content == content })?.controller as? ObjectTabController else { return }
        Task { await object.beginEditing() }
    }

    // MARK: New space

    /// Asks for a name and opens the new space's form. Its folder and file
    /// are made at the first Save.
    func createSpace(in given: LoadedWorkspace? = nil) async {
        guard let workspace = given ?? currentWorkspace, objectRefusal(workspace) == nil else { return }
        let field = NSTextField(string: "")
        field.placeholderString = LO("Name")
        field.setAccessibilityLabel(LO("Name"))
        field.setAccessibilityIdentifier("newObject.name")
        field.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        let grid = NSGridView(views: [[NSTextField(labelWithString: LO("Name:")), field]])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.frame = NSRect(x: 0, y: 0, width: 340, height: 28)
        let alert = NSAlert()
        alert.messageText = LO("New Space")
        // Says where the space goes: with several workspaces open, the
        // command's target is not otherwise on the sheet (HIG, Alerts).
        alert.informativeText = LOf("The space will be created in the workspace “%@”. Its form opens next, and its folder is made when you save it.", workspace.name)
        alert.accessoryView = grid
        alert.addButton(withTitle: LO("Continue"))
        alert.addButton(withTitle: LO("Cancel"))
        alert.window.initialFirstResponder = field
        guard Alerts.index(await Alerts.run(alert, in: window)) == 0 else { return }
        let name = FormText.optional(field.stringValue) ?? LO("New Space")
        // The path for the tab until the first save, which asks again.
        guard let path = workspace.core.suggestSpacePath(name: name) else {
            await failCreate(LO("The space was not created"), LO("No name for the space’s folder was found. Choose another name."))
            return
        }
        let parts = path.split(separator: "/").map(String.init)
        let form = SpaceForm(name: name, description: nil, tags: [], defaults: [])
        openNew(.space(folder: parts.count > 1 ? parts[1] : name), form: .space(form), space: nil, name: D(name), in: workspace)
    }

    // MARK: New location

    /// Asks for a space and a name and opens the new location's form. Its
    /// file is made at the first Save, as a resource's is.
    func createLocation(space preset: String?, in given: LoadedWorkspace? = nil) async {
        guard let workspace = given ?? currentWorkspace, objectRefusal(workspace) == nil, !workspace.tree.spaces.isEmpty else { return }
        let spaces = workspace.tree.spaces
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        for space in spaces { popup.addItem(withTitle: D(space.name)) }
        let current = preset ?? currentObjectSpace(workspace)
        if let current, let index = spaces.firstIndex(where: { $0.folder == current }) { popup.selectItem(at: index) }
        popup.setAccessibilityLabel(LO("Space"))
        popup.setAccessibilityIdentifier("newObject.space")
        let field = NSTextField(string: "")
        field.placeholderString = LO("Name")
        field.setAccessibilityLabel(LO("Name"))
        field.setAccessibilityIdentifier("newObject.name")
        field.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: LO("Space:")), popup],
            [NSTextField(labelWithString: LO("Name:")), field],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.frame = NSRect(x: 0, y: 0, width: 340, height: 58)
        let alert = NSAlert()
        alert.messageText = LO("New Location")
        alert.informativeText = LOf("The location will be created in the workspace “%@”. Its form opens next, and its file is made when you save it.", workspace.name)
        alert.accessoryView = grid
        alert.addButton(withTitle: LO("Continue"))
        alert.addButton(withTitle: LO("Cancel"))
        alert.window.initialFirstResponder = field
        guard Alerts.index(await Alerts.run(alert, in: window)) == 0 else { return }
        let space = spaces[max(0, popup.indexOfSelectedItem)].folder
        let name = FormText.optional(field.stringValue) ?? LO("New Location")
        guard let path = workspace.core.suggestLocationPath(space: space, name: name) else {
            await failCreate(LO("The location was not created"), LO("No name for the location’s file was found. Choose another name."))
            return
        }
        let form = SpaceForm(name: name, description: nil, tags: [], defaults: [])
        openNew(.location(file: path), form: .space(form), space: space, name: D(name), in: workspace)
    }

    // MARK: New resource

    /// The resource of the active tab, which File › New Resource… presets
    /// as the new one's parent (issue #97), with its space.
    private var selectedResourceForNew: String? {
        guard case let .resource(id, file)? = selected?.content,
              let workspace = WorkspaceStore.shared.workspace(id) else { return nil }
        return workspace.resourceNode(file)?.id
    }

    /// Asks for a space, a parent and a name and opens the new resource's
    /// form. Its file is made at the first Save. The space is preset from
    /// the active tab or the row; the parent from the command, if it is a
    /// resource of that space.
    func createResource(space preset: String?, parent presetParent: String? = nil, in given: LoadedWorkspace? = nil) async {
        guard let workspace = given ?? currentWorkspace, objectRefusal(workspace) == nil, !workspace.tree.spaces.isEmpty else { return }
        let spaces = workspace.tree.spaces
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        for space in spaces { popup.addItem(withTitle: D(space.name)) }
        let current = preset ?? currentObjectSpace(workspace)
        if let current, let index = spaces.firstIndex(where: { $0.folder == current }) { popup.selectItem(at: index) }
        popup.setAccessibilityLabel(LO("Space"))
        popup.setAccessibilityIdentifier("newObject.space")
        // The parent: None, or a resource with an id of the chosen space. It
        // follows the space pop-up.
        let parentPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        parentPopup.setAccessibilityLabel(LO("Parent"))
        parentPopup.setAccessibilityIdentifier("newObject.parent")
        var parents: [ResourceNode] = []
        let fillParents = {
            let space = spaces[max(0, popup.indexOfSelectedItem)]
            let chosen = parentPopup.indexOfSelectedItem > 0 ? parents[parentPopup.indexOfSelectedItem - 1].id : presetParent
            parents = ResourceTree.all(space).filter { r in r.id.map { ResourceTree.resource(id: $0, in: space) != nil } ?? false }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            parentPopup.removeAllItems()
            parentPopup.addItem(withTitle: LO("None"))
            for r in parents { parentPopup.addItem(withTitle: D(r.name)) }
            if let chosen, let index = parents.firstIndex(where: { $0.id == chosen }) { parentPopup.selectItem(at: index + 1) }
        }
        fillParents()
        let follow = PopUpFollower(fillParents)
        popup.target = follow
        popup.action = #selector(PopUpFollower.changed)
        let field = NSTextField(string: "")
        field.placeholderString = LO("Name")
        field.setAccessibilityLabel(LO("Name"))
        field.setAccessibilityIdentifier("newObject.name")
        field.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: LO("Space:")), popup],
            [NSTextField(labelWithString: LO("Parent:")), parentPopup],
            [NSTextField(labelWithString: LO("Name:")), field],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.frame = NSRect(x: 0, y: 0, width: 340, height: 86)
        let alert = NSAlert()
        alert.messageText = LO("New Resource")
        alert.informativeText = LOf("The resource will be created in the workspace “%@”. Its form opens next, and its file is made when you save it.", workspace.name)
        alert.accessoryView = grid
        alert.addButton(withTitle: LO("Continue"))
        alert.addButton(withTitle: LO("Cancel"))
        alert.window.initialFirstResponder = field
        let answer = Alerts.index(await Alerts.run(alert, in: window))
        withExtendedLifetime(follow) {}
        guard answer == 0 else { return }
        let space = spaces[max(0, popup.indexOfSelectedItem)].folder
        let parent = parentPopup.indexOfSelectedItem > 0 ? parents[parentPopup.indexOfSelectedItem - 1].id : nil
        let name = FormText.optional(field.stringValue) ?? LO("New Resource")
        guard let path = workspace.core.suggestResourcePath(space: space, name: name) else {
            await failCreate(LO("The resource was not created"), LO("No name for the resource’s file was found. Choose another name."))
            return
        }
        let form = ResourceForm(
            name: name, resourceType: .device, category: nil, platform: nil, version: nil, model: nil, serial: nil,
            status: .active, location: nil, parent: parent, address: nil, tags: [], access: [], links: []
        )
        openNew(.resource(file: path), form: .resource(form), space: space, name: D(name), in: workspace)
    }

    /// The space of the active tab, for a new resource.
    private func currentObjectSpace(_ workspace: LoadedWorkspace) -> String? {
        switch selected?.content {
        case let .overview(_, space, _)?: space
        case let .resource(_, file)?, let .session(_, file, _)?: workspace.core.resource(file: file)?.spaceFolder
        case .document?: selectedDocument?.document.reference.space
        case .newObject?: selectedObject?.newSpaceFolder
        case nil: workspace.tree.spaces.first?.folder
        }
    }

    private func failCreate(_ title: String, _ info: String) async {
        DebugBridge.log("object not created")
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.addButton(withTitle: LO("OK"))
        _ = await Alerts.run(alert, in: window)
    }
}

/// Runs a closure when a pop-up's choice changes, such as the parents that
/// follow the chosen space.
final class PopUpFollower: NSObject {
    private let run: () -> Void

    init(_ run: @escaping () -> Void) { self.run = run }

    @objc func changed() { run() }
}
