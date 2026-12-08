import AppKit
import LeylineFFI
import LeylineKit

// Adding and changing spaces and resources (ADR 0023), entered as notes are
// (ADR 0018): New… asks for a name, saves at once and opens the form; Edit
// shows the form in the object's own tab. Commands are in the File menu and
// in the sidebar's context menu (ADR 0020).

extension MainWindowController {
    /// The space's or resource's tab, if the selected tab is one.
    var selectedObject: ObjectTabController? { selected?.controller as? ObjectTabController }

    static func isEditing(_ tab: Tab) -> Bool { (tab.controller as? ObjectTabController)?.editing ?? false }

    /// Lets a space's or resource's tab say when editing starts or ends, or
    /// the form changes, and when the object is gone.
    func wireObject(_ tab: Tab, _ object: ObjectTabController) {
        object.onStateChange = { [weak self, weak tab, weak object] in
            guard let self, let tab, let object, tab.controller === object else { return }
            tab.edited = object.isDirty
            if object.editing { tab.symbol = object.isDirty ? "pencil.circle.fill" : "pencil" }
            self.updateDocumentEdited()
            self.tabChanged()
        }
        object.onGone = { [weak self, weak tab] in
            guard let self, let tab else { return }
            self.close(tab)
        }
        object.onEnded = { [weak self, weak tab, weak object] in
            guard let self, let tab, let object, tab.controller === object else { return }
            self.rebuild(tab)
        }
    }

    // MARK: Commands

    @objc func newSpace(_ sender: Any?) { Task { await createSpace() } }
    @objc func newResource(_ sender: Any?) { Task { await createResource(space: nil) } }
    @objc func editResource(_ sender: Any?) { Task { await selectedObject?.beginEditing() } }
    @objc func editSpace(_ sender: Any?) { Task { await selectedObject?.beginEditing() } }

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
        case #selector(editResource(_:)):
            guard let object = selectedObject, object.isResource else { return false }
            return !object.editing
        case #selector(editSpace(_:)):
            guard let object = selectedObject, !object.isResource else { return false }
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
        case let .workspace(w):
            guard objectRefusal(w) == nil else { return [] }
            items.append(item(LO("New Space…"), "sidebar.newSpace") { [weak self] in Task { await self?.createSpace(in: w) } })
        case let .space(w, space):
            guard objectRefusal(w) == nil else { return [] }
            items.append(item(LO("Edit Space"), "sidebar.editSpace") { [weak self] in
                self?.editInTab(.overview(workspace: w.id, space: space.folder, locationFile: nil))
            })
            items.append(item(LO("New Resource…"), "sidebar.newResource") { [weak self] in
                Task { await self?.createResource(space: space.folder, in: w) }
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
        case .location:
            break
        }
        return items
    }

    private func item(_ title: String, _ id: String, _ run: @escaping () -> Void) -> NSMenuItem {
        let item = ClosureMenuItem(title: title, run: run)
        item.setAccessibilityIdentifier(id)
        return item
    }

    /// Opens the object's tab and its form.
    func editInTab(_ content: TabContent) {
        guard show(content), let object = tabs.first(where: { $0.content == content })?.controller as? ObjectTabController else { return }
        Task { await object.beginEditing() }
    }

    // MARK: New space

    /// Asks for a name, saves the space at once, and opens it for editing.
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
        alert.informativeText = LOf("The space is saved in the workspace at once. %@", NoteText.audience(workspace.writing))
        alert.accessoryView = grid
        alert.addButton(withTitle: LO("Create"))
        alert.addButton(withTitle: LO("Cancel"))
        alert.window.initialFirstResponder = field
        guard Alerts.index(await Alerts.run(alert, in: window)) == 0 else { return }
        let name = FormText.optional(field.stringValue) ?? LO("New Space")
        guard let path = workspace.core.suggestSpacePath(name: name) else {
            await failCreate(LO("The space was not created"), LO("No name for the space’s folder was found. Choose another name."))
            return
        }
        let form = SpaceForm(name: name, description: nil, tags: [], defaults: [])
        guard await saveNew(path: path, form: .space(form), in: workspace) else { return }
        let parts = path.split(separator: "/")
        guard parts.count == 3 else { return }
        editInTab(.overview(workspace: workspace.id, space: String(parts[1]), locationFile: nil))
    }

    // MARK: New resource

    /// Asks for a space and a name, saves the resource at once, and opens it
    /// for editing. The space is preset from the active tab or the row.
    func createResource(space preset: String?, in given: LoadedWorkspace? = nil) async {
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
        grid.frame = NSRect(x: 0, y: 0, width: 340, height: 56)
        let alert = NSAlert()
        alert.messageText = LO("New Resource")
        alert.informativeText = LOf("The resource is saved in the space at once, as a device without access entries, and opens for editing. %@", NoteText.audience(workspace.writing))
        alert.accessoryView = grid
        alert.addButton(withTitle: LO("Create"))
        alert.addButton(withTitle: LO("Cancel"))
        alert.window.initialFirstResponder = field
        guard Alerts.index(await Alerts.run(alert, in: window)) == 0 else { return }
        let space = spaces[max(0, popup.indexOfSelectedItem)].folder
        let name = FormText.optional(field.stringValue) ?? LO("New Resource")
        guard let path = workspace.core.suggestResourcePath(space: space, name: name) else {
            await failCreate(LO("The resource was not created"), LO("No name for the resource’s file was found. Choose another name."))
            return
        }
        let form = ResourceForm(
            name: name, resourceType: .device, category: nil, platform: nil, version: nil, model: nil, serial: nil,
            status: .active, location: nil, parent: nil, address: nil, tags: [], access: []
        )
        guard await saveNew(path: path, form: .resource(form), in: workspace) else { return }
        editInTab(.resource(workspace: workspace.id, file: path))
    }

    /// The space of the active tab, for a new resource.
    private func currentObjectSpace(_ workspace: LoadedWorkspace) -> String? {
        switch selected?.content {
        case let .overview(_, space, _)?: space
        case let .resource(_, file)?, let .session(_, file, _)?: workspace.core.resource(file: file)?.spaceFolder
        case .document?: selectedDocument?.document.reference.space
        case nil: workspace.tree.spaces.first?.folder
        }
    }

    /// Saves a new space or resource, asking about a suspected secret once.
    /// Returns whether it was saved.
    private func saveNew(path: String, form: ObjectFormValue, in workspace: LoadedWorkspace) async -> Bool {
        let title = if case .space = form { LO("The space was not created") } else { LO("The resource was not created") }
        var accept = false
        while true {
            switch await NoteWrites.shared.save(workspace.core, path: path, form: form, base: nil, accept: accept) {
            case let .saved(path, _, _, read):
                WorkspaceStore.shared.replace(workspace.id, with: read)
                DebugBridge.log("object created path=\(path.debugDescription)")
                return true
            case let .failed(.SuspectedSecrets(found)):
                // Only the name is in the form; say so and let the person
                // choose, as for any save.
                let ask = NSAlert()
                ask.alertStyle = .warning
                ask.messageText = LO("Some fields may contain a secret")
                ask.informativeText = ObjectText.secrets(found, access: []) + "\n\n"
                    + LO("The name looks like it holds a password or other secret. Spaces and resources are not for secrets.")
                ask.addButton(withTitle: LO("Cancel"))
                let anyway = ask.addButton(withTitle: LO("Save Anyway"))
                anyway.hasDestructiveAction = true
                guard Alerts.index(await Alerts.run(ask, in: window)) == 1 else { return false }
                accept = true
            case let .failed(.Conflict(kind, _, other, otherIsFolder, _, _)):
                await failCreate(title, ObjectText.createConflict(kind: kind, other: other, otherIsFolder: otherIsFolder))
                return false
            case let .failed(.Invalid(problems)):
                await failCreate(title, problems.map { SafeText.line($0.message) }.joined(separator: "\n"))
                return false
            case let .failed(error):
                await failCreate(title, ObjectText.reason(error))
                return false
            }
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
