import AppKit
import LeylineFFI
import LeylineKit
import SwiftUI

// MARK: - Writing off the main thread

/// What a save of a space or resource gave.
enum ObjectSaveResult: Sendable {
    case saved(path: String, version: String, id: String, read: ReadWorkspace)
    case failed(ObjectWriteError)
    /// A `.leyline` file could not be saved in place (ADR 0015).
    case fileFailed(FileFailure)
}

extension NoteWrites {
    /// Saves a space or resource in the same queue as notes, so the
    /// workspaces that come back replace each other in the order they were
    /// written. The workspace is read again here, off the main thread.
    func save(_ core: OpenWorkspace, path: String, form: ObjectFormValue, base: String?, accept: Bool) -> ObjectSaveResult {
        if let file = core.file() {
            // Checked as in a folder, then saved through the file.
            let step = saveInFile(file, check: {
                switch form {
                case let .resource(r): try file.resourceChange(path: path, form: r, baseVersion: base, acceptSuspectedSecrets: accept)
                case let .space(s) where ObjectFormModel.isSpaceFile(path): try file.spaceChange(path: path, form: s, baseVersion: base, acceptSuspectedSecrets: accept)
                case let .space(s): try file.locationChange(path: path, form: s, baseVersion: base, acceptSuspectedSecrets: accept)
                }
            }, failure: { ($0 as? ObjectWriteError) ?? .Other(message: $0.localizedDescription) })
            switch step {
            case let .success(.saved(saved, change)):
                return .saved(path: change.path(), version: saved.version ?? "", id: change.id() ?? "", read: ReadWorkspace(saved.workspace))
            case let .success(.failed(failure)):
                return .fileFailed(failure)
            case let .failure(error):
                return .failed(error)
            }
        }
        do {
            let saved = switch form {
            case let .resource(r): try core.saveResource(path: path, form: r, baseVersion: base, acceptSuspectedSecrets: accept)
            case let .space(s) where ObjectFormModel.isSpaceFile(path): try core.saveSpace(path: path, form: s, baseVersion: base, acceptSuspectedSecrets: accept)
            case let .space(s): try core.saveLocation(path: path, form: s, baseVersion: base, acceptSuspectedSecrets: accept)
            }
            return .saved(path: saved.path, version: saved.version, id: saved.id, read: ReadWorkspace(saved.workspace))
        } catch let error as ObjectWriteError {
            return .failed(error)
        } catch {
            return .failed(.Other(message: error.localizedDescription))
        }
    }
}

// MARK: - The tab

/// A resource's details, or a space's overview, in its tab, with a bar that
/// says where it is saved and offers Edit, as a note's tab does (ADR 0018,
/// ADR 0023). While editing, the tab shows a form with Save and Cancel. A
/// save names the version that editing started from, so a file that
/// changed on disk is never overwritten: the person reloads it and can
/// reapply their changes.
@MainActor
final class ObjectTabController: NSViewController {
    private(set) var object: ObjectFormModel.Kind
    let workspaceID: UUID
    /// A new space or resource that has no file yet: its file is made at the
    /// first save, at a path suggested then (ADR 0023). Until then the form
    /// is unsaved, and Cancel or Don't Save leave nothing on disk.
    private(set) var isNew = false
    /// The space of a new resource.
    private(set) var newSpaceFolder: String?
    /// The view while not editing: the resource's details or the overview.
    let reading: NSViewController
    private(set) var editing = false
    private(set) var saving = false
    private(set) var model: ObjectFormModel?
    /// Called when editing starts or ends, or the form changes.
    var onStateChange: (() -> Void)?
    /// Called by the bar's New Location… and Delete… buttons.
    var onNewLocation: (() -> Void)?
    var onDelete: (() -> Void)?
    /// Called when the object is gone and the tab should close.
    var onGone: (() -> Void)?
    /// Called when editing ended without a save, so the window shows the
    /// object as the workspace has it now.
    var onEnded: (() -> Void)?
    /// Called after a new space or resource was saved for the first time,
    /// with what it is now, before the workspace read again replaces the
    /// open one.
    var onCreated: ((ObjectFormModel.Kind) -> Void)?

    private let bar = NSView()
    private let buttons = NSStackView()
    private let placeLabel = NSTextField(wrappingLabelWithString: "")
    private let editButton = NSButton(title: "", target: nil, action: nil)
    private let saveButton = NSButton(title: "", target: nil, action: nil)
    private let cancelButton = NSButton(title: "", target: nil, action: nil)
    /// New Location… and Delete… in a pull-down, so that the bar stays
    /// narrow next to its text in a narrow tab (issue #66).
    private let moreButton = NSPopUpButton(frame: .zero, pullsDown: true)
    /// The banner under the bar while git has an operation in progress.
    private let warningRow = NSStackView()
    private let warningLabel = NSTextField(wrappingLabelWithString: "")
    private let combineButton = NSButton(title: "", target: nil, action: nil)
    private var lineUnderBar: NSLayoutConstraint?
    private var lineUnderWarning: NSLayoutConstraint?
    private let content = NSView()
    /// The sheet that holds the form while it is edited (ADR 0033, section 1).
    private(set) var sheet: ObjectFormSheet?
    /// The window the sheet opens over, for a form that has no tab, such as
    /// a new object's.
    var presentingWindow: (() -> NSWindow?)?
    /// Called after a save wrote the object and the workspace was read again.
    var onSaved: (() -> Void)?
    private var observing = false

    /// The window that alerts open on: the sheet while it is up, else the tab's.
    var alertWindow: NSWindow? { sheet?.window ?? view.window ?? presentingWindow?() }

    init(object: ObjectFormModel.Kind, workspaceID: UUID, reading: NSViewController) {
        self.object = object
        self.workspaceID = workspaceID
        self.reading = reading
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private var workspace: LoadedWorkspace? { WorkspaceStore.shared.workspace(workspaceID) }

    /// The file: a resource's, or a space's space.yml.
    var path: String {
        switch object {
        case let .resource(file): file
        case let .space(folder): "spaces/\(folder)/space.yml"
        case let .location(file): file
        }
    }

    /// The name for alerts: as the workspace has it now.
    var objectName: String {
        if isNew {
            let typed = FormText.optional(model?.name ?? "")
            return typed.map(D) ?? (isResource ? LO("New Resource") : isLocation ? LO("New Location") : LO("New Space"))
        }
        guard let workspace else { return D(path) }
        switch object {
        case let .resource(file): return workspace.resourceNode(file).map { D($0.name) } ?? D(file)
        case let .space(folder): return workspace.spaceName(folder)
        case let .location(file): return workspace.locationNode(file).map { D($0.location.name) } ?? D(file)
        }
    }

    var isResource: Bool { if case .resource = object { true } else { false } }
    var isLocation: Bool { if case .location = object { true } else { false } }

    /// Whether there are changes that are not saved.
    var isDirty: Bool { editing && (isNew || (model?.isDirty ?? false)) }

    // MARK: View

    override func loadView() {
        let root = NSView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.setAccessibilityIdentifier("object.bar")
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.translatesAutoresizingMaskIntoConstraints = false
        buttons.setHuggingPriority(.required, for: .horizontal)
        placeLabel.translatesAutoresizingMaskIntoConstraints = false
        ContentBar.stylePlace(placeLabel)
        placeLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        placeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        placeLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        placeLabel.setAccessibilityIdentifier("object.place")
        for (button, title, id, action) in [
            (editButton, LO("Edit…"), "object.edit", #selector(editObject(_:))),
        ] {
            button.title = title
            ContentBar.styleButton(button)
            button.target = self
            button.action = action
            button.setAccessibilityIdentifier(id)
        }
        editButton.toolTip = isResource ? LO("Edit this resource and its access entries") : isLocation ? LO("Edit this location") : LO("Edit this space")
        moreButton.setAccessibilityIdentifier("object.more")
        moreButton.setAccessibilityLabel(LO("More"))
        moreButton.toolTip = LO("More commands for this object")
        moreButton.controlSize = .regular
        moreButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        // Save and Cancel are in the form's sheet.
        for button in [editButton, moreButton] { buttons.addArrangedSubview(button) }
        bar.addSubview(placeLabel)
        bar.addSubview(buttons)
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        buildWarningRow()
        root.addSubview(warningRow)
        root.addSubview(bar)
        root.addSubview(line)
        root.addSubview(content)
        // The bar is as low as its text and buttons allow, whatever is under
        // it: left to the stack view and the hosted content, short content
        // stretched the bar over most of the tab (issue #66).
        let lowest = bar.heightAnchor.constraint(equalToConstant: 0)
        lowest.priority = .fittingSizeCompression
        let insets = ContentBar.insets
        let underBar = line.topAnchor.constraint(equalTo: bar.bottomAnchor)
        lineUnderBar = underBar
        lineUnderWarning = line.topAnchor.constraint(equalTo: warningRow.bottomAnchor)
        NSLayoutConstraint.activate([
            underBar,
            warningRow.topAnchor.constraint(equalTo: bar.bottomAnchor),
            warningRow.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            warningRow.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            lowest,
            bar.heightAnchor.constraint(greaterThanOrEqualToConstant: ContentBar.minimumHeight),
            placeLabel.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: insets.left),
            placeLabel.trailingAnchor.constraint(equalTo: buttons.leadingAnchor, constant: -8),
            placeLabel.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            placeLabel.topAnchor.constraint(greaterThanOrEqualTo: bar.topAnchor, constant: insets.top),
            buttons.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -insets.right),
            buttons.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            buttons.topAnchor.constraint(greaterThanOrEqualTo: bar.topAnchor, constant: insets.top),
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            line.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.topAnchor.constraint(equalTo: line.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        addChild(reading)
        fill(reading.view)
        updateBar()
    }

    private func buildWarningRow() {
        let icon = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .systemYellow
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setAccessibilityElement(false)
        warningLabel.font = .preferredFont(forTextStyle: .subheadline)
        warningLabel.isSelectable = true
        warningLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        warningLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        warningLabel.setAccessibilityIdentifier("object.warning")
        CombineButton.style(combineButton, id: "object.warning.combine", target: self, action: #selector(combineChanges(_:)))
        warningRow.orientation = .horizontal
        warningRow.alignment = .firstBaseline
        warningRow.spacing = 6
        warningRow.edgeInsets = NSEdgeInsets(top: 0, left: ContentBar.insets.left, bottom: 6, right: ContentBar.insets.right)
        warningRow.translatesAutoresizingMaskIntoConstraints = false
        for view in [icon, warningLabel, combineButton] { warningRow.addArrangedSubview(view) }
        warningRow.isHidden = true
    }

    private func updateWarningRow() {
        let operation = workspace?.writing.gitOperation
        warningLabel.stringValue = operation.map(ObjectText.gitOperation) ?? ""
        warningLabel.setAccessibilityLabel(LN("Warning") + ": " + warningLabel.stringValue)
        combineButton.isHidden = operation != .merge
        warningRow.isHidden = operation == nil
        lineUnderBar?.isActive = false
        lineUnderWarning?.isActive = false
        (operation == nil ? lineUnderBar : lineUnderWarning)?.isActive = true
    }

    @objc private func combineChanges(_ sender: Any?) {
        GitLineActions.perform(.combine, in: workspaceID, host: view.window)
    }

    private func fill(_ child: NSView) {
        for v in content.subviews { v.removeFromSuperview() }
        child.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            child.topAnchor.constraint(equalTo: content.topAnchor),
            child.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
    }

    /// The bar: where it is saved and Edit, or why nothing here can be
    /// edited; while editing, Save and Cancel.
    func updateBar() {
        guard isViewLoaded else { return }
        let workspace = workspace
        let refusal = workspace?.writing.refusal
        editButton.isHidden = editing || refusal != nil
        // A space adds locations; any saved object can be deleted. Copying
        // the identifier writes nothing, so it stays in a read-only workspace.
        let isSpace = !isResource && !isLocation
        let canWrite = refusal == nil
        moreButton.removeAllItems()
        moreButton.addItem(withTitle: LO("More"))
        // File paths, the workspace's kind and git words are here, not on
        // the page (ADR 0033, section 6).
        if !isNew, workspace != nil {
            let info = NSMenuItem(title: LO("Info"), action: #selector(showInfo(_:)), keyEquivalent: "")
            info.target = self
            info.toolTip = LO("Where this is saved, and who gets a change")
            info.setAccessibilityIdentifier("object.info")
            moreButton.menu?.addItem(info)
        }
        if isSpace, canWrite {
            let item = NSMenuItem(title: LO("New Location…"), action: #selector(newLocationPressed(_:)), keyEquivalent: "")
            item.target = self
            item.toolTip = LO("Add a location to this space")
            item.setAccessibilityIdentifier("object.newLocation")
            moreButton.menu?.addItem(item)
        }
        if objectIdentifier != nil {
            let copy = NSMenuItem(title: LO("Copy Identifier"), action: #selector(copyIdentifier(_:)), keyEquivalent: "")
            copy.target = self
            copy.toolTip = LO("Copy the id that links and other files use to name this object")
            copy.setAccessibilityIdentifier("object.copyIdentifier")
            moreButton.menu?.addItem(copy)
        }
        if canWrite {
            let delete = NSMenuItem(title: LO("Delete…"), action: #selector(deletePressed(_:)), keyEquivalent: "")
            delete.target = self
            delete.toolTip = isResource ? LO("Delete this resource") : isLocation ? LO("Delete this location") : LO("Delete this space and everything in it")
            delete.setAccessibilityIdentifier("object.delete")
            moreButton.menu?.addItem(delete)
        }
        moreButton.isHidden = editing || isNew || moreButton.numberOfItems < 2
        sheet?.setSaving(saving)
        updateWarningRow()
        // The bar says only why nothing can be edited, in one line; the
        // rest is in More › Info.
        if let refusal {
            ContentBar.show(PlaceLine(line: ObjectText.refusal(refusal), help: ObjectText.refusal(refusal)), in: placeLabel)
        } else {
            ContentBar.show(PlaceLine(line: "", help: ""), in: placeLabel)
        }
    }

    /// More › Info: the file's path, the workspace's kind, who gets a change
    /// in a popover.
    @objc private func showInfo(_ sender: Any?) {
        guard let workspace else { return }
        let place = ObjectText.place(path: path, in: workspace, resource: isResource, location: isLocation)
        let kind = workspace.isFile ? LO("one file") : LO("a folder")
        let text = [place.line, LOf("Workspace: %@ (%@)", workspace.name, kind), place.notice, place.help]
            .compactMap { $0 }.joined(separator: "\n\n")
        let label = NSTextField(wrappingLabelWithString: text)
        label.isSelectable = true
        label.setAccessibilityIdentifier("object.info.text")
        InfoPopover.show(label, for: workspace, id: "object.info", relativeTo: moreButton)
        DebugBridge.log("object info shown path=\(path.debugDescription)")
    }

    /// The person's last change to the form: the tab's edited mark follows it.
    private func observe() {
        guard let model, editing else { return }
        withObservationTracking {
            _ = model.isDirty
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.editing else { return }
                self.onStateChange?()
                self.observe()
            }
        }
    }

    // MARK: Editing

    @objc func editObject(_ sender: Any?) { Task { await beginEditing() } }
    @objc private func newLocationPressed(_ sender: Any?) { onNewLocation?() }
    @objc private func deletePressed(_ sender: Any?) { onDelete?() }

    /// The object's id, which a link or another file uses to name it.
    var objectIdentifier: String? {
        guard let workspace else { return nil }
        switch object {
        case let .resource(file): return workspace.resourceNode(file)?.id
        case let .space(folder): return workspace.space(folder)?.id
        case let .location(file): return workspace.locationNode(file)?.location.id
        }
    }

    @objc private func copyIdentifier(_ sender: Any?) {
        guard let id = objectIdentifier else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(id, forType: .string)
        DebugBridge.log("object identifier copied path=\(path.debugDescription)")
    }

    /// Reads the form from the core and shows it. A workspace that cannot be
    /// written, a generated resource and a file that does not pass its checks
    /// show no form; an alert says why and that the file can be edited by
    /// hand. Returns whether the form is shown.
    @discardableResult
    func beginEditing() async -> Bool {
        guard !editing, let workspace else { return editing }
        if let refusal = workspace.writing.refusal {
            DebugBridge.log("object refused path=\(path.debugDescription) reason=workspace")
            await tell(title: LOf("“%@” cannot be edited here", objectName), info: ObjectText.refusal(refusal))
            return false
        }
        let edit: (form: ObjectFormValue, version: String)
        do {
            switch object {
            case let .resource(file):
                let e = try workspace.core.editResource(file: file)
                edit = (.resource(e.form), e.version)
            case let .space(folder):
                let e = try workspace.core.editSpace(space: folder)
                edit = (.space(e.form), e.version)
            case let .location(file):
                let e = try workspace.core.editLocation(file: file)
                edit = (.space(e.form), e.version)
            }
        } catch let error as ObjectWriteError {
            await refuse(error)
            return false
        } catch {
            await tell(title: LOf("“%@” cannot be edited here", objectName), info: SafeText.line("\(error)"))
            return false
        }
        showForm(ObjectFormModel(kind: object, form: edit.form, version: edit.version), workspace)
        return true
    }

    /// Opens the form of a new space or resource, with nothing on disk yet.
    /// `space` is a new resource's or location's space.
    func beginNew(form: ObjectFormValue, space: String?) {
        guard !editing, let workspace else { return }
        isNew = true
        newSpaceFolder = space
        let model = ObjectFormModel(kind: object, form: form, version: "")
        model.isNew = true
        model.workspaceName = workspace.name
        if isResource || isLocation {
            model.spaces = workspace.tree.spaces.map { ($0.folder, $0.name) }
            model.spaceFolder = space
        }
        showForm(model, workspace)
    }

    /// What the form's sheet is for.
    private var sheetHeading: String {
        if isNew { return isResource ? LO("New Resource") : isLocation ? LO("New Location") : LO("New Space") }
        return isResource ? LO("Edit Resource") : isLocation ? LO("Edit Location") : LO("Edit Space")
    }

    private func showForm(_ model: ObjectFormModel, _ workspace: LoadedWorkspace) {
        fillChoices(model, workspace)
        self.model = model
        editing = true
        let form = ObjectFormView(
            model: model,
            spaceChanged: { [weak self, weak model] in
                guard let self, let model, let workspace = self.workspace else { return }
                // The choices follow the space; what was chosen in the other
                // one does not exist here.
                self.newSpaceFolder = model.spaceFolder
                model.parent = nil
                model.location = nil
                self.fillChoices(model, workspace)
            },
            unlock: { [weak self] vault in Task { await self?.unlock(vault) } },
            search: { [weak self] query in Task { await self?.loadChoices(query: query) } },
            newLocation: isResource && workspace.writing.refusal == nil ? { [weak self] in Task { await self?.newLocationFromForm() } } : nil
        )
        let sheet = ObjectFormSheet(
            form: AnyView(form.onExitCommand { [weak self] in self?.cancelEditing(nil) }), heading: sheetHeading,
            onSave: { [weak self] in self?.saveObject(nil) }, onCancel: { [weak self] in self?.cancelEditing(nil) }
        )
        self.sheet = sheet
        if let parent = view.window ?? presentingWindow?() { sheet.present(over: parent) }
        updateBar()
        observe()
        onStateChange?()
        Task { await loadChoices(query: "") }
        DebugBridge.log("object editing path=\(path.debugDescription) new=\(isNew)")
    }

    /// What the form offers and shows from the workspace: the space's routes
    /// by name, and for a resource the space's locations and resources, the
    /// values it inherits, and the categories and platforms in use.
    private func fillChoices(_ model: ObjectFormModel, _ workspace: LoadedWorkspace) {
        let details: ResourceDetails? = if case let .resource(file) = object { workspace.core.resource(file: file) } else { nil }
        let spaceFolder: String? = switch object {
        case .resource: newSpaceFolder ?? details?.spaceFolder
        case let .space(folder): folder
        case let .location(file): ObjectFormModel.spaceFolder(ofLocation: file)
        }
        guard let spaceFolder else { return }
        let routes = Self.routes(workspace.core, space: spaceFolder)
        model.routes = routes
        model.routeName = { id in routes.first { $0.id == id }?.name }
        guard case let .resource(file) = object, let space = workspace.space(spaceFolder) else { return }
        if case let .resolved(_, _, access, _)? = details?.inheritance { model.savedAccess = access }
        model.spaceDefaults = (try? workspace.core.editSpace(space: spaceFolder))?.form.defaults
        let everywhere = workspace.tree.spaces.flatMap { $0.resources + $0.locations.flatMap(\.resources) }
        model.categories = ComboBox.offered(everywhere.compactMap(\.category))
        model.platforms = ComboBox.offered(everywhere.compactMap(\.platform))
        model.locations = space.locations.compactMap { l in l.id.map { ($0, l.name) } }
        let all = space.resources + space.locations.flatMap(\.resources)
        let own = workspace.resourceNode(file)?.id
        model.resources = all.compactMap { r in r.id.flatMap { $0 == own ? nil : ($0, r.name) } }
        // A link names a resource of another space (data model: Links).
        model.linkChoices = workspace.tree.spaces.compactMap { other in
            guard other.folder != spaceFolder, let id = other.id else { return nil }
            let resources = ResourceTree.all(other).compactMap { r in r.id.map { ($0, r.name) } }
                .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
            return (id, other.name, resources)
        }
    }

    /// The routes of a space, by name. The core has no list of them, but
    /// every object's id holds a hyphen, so a search for one finds each
    /// route file.
    static func routes(_ core: OpenWorkspace, space: String) -> [(id: String, name: String)] {
        var found: [String: String] = [:]
        for hit in core.search(query: "-", limit: .max).hits where hit.kind == .route && hit.space == space {
            if let id = hit.id, let name = hit.name { found[id] = name }
        }
        return found.map { (id: $0.key, name: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Finds a route's name by its id, for the overview's defaults.
    static func routeNames(_ core: OpenWorkspace, space: String) -> (String) -> String? {
        let all = routes(core, space: space)
        return { id in all.first { $0.id == id }?.name }
    }

    /// The slots, vault entries, locked vaults and agent keys that a login
    /// can name: metadata only, off the main thread.
    func loadChoices(query: String) async {
        guard let workspace, let model,
              case let .success(logins) = await LoginsHub.shared.logins(for: workspace) else { return }
        let slots = await offMain { logins.loginSlots().map(\.name) }
        let results = await offMain { logins.pickerSearch(resourceFile: nil, query: query, limit: 50) }
        let statuses = await offMain { logins.vaultStatuses() }
        let socket = SSHLocal.agentSocket
        let usable = socket.map(SSHCommand.agentSocketIsUsable) ?? true
        let keys = if let socket, usable { await SSHLocal.agentKeys(socket: socket) } else { [SSHPublicKey]() }
        guard self.model === model else { return }
        model.choices = LoginChoices(
            slots: slots,
            entries: results.entries.filter { !$0.deleted && !$0.secretFields.isEmpty },
            emergencyEntries: results.emergency.filter { !$0.deleted && !$0.secretFields.isEmpty },
            lockedVaults: statuses.filter { !$0.unlocked }.map(\.vault),
            keys: keys, loaded: true
        )
    }

    /// New Location… in the form's Location pop-up: asks for a name, saves
    /// a location with only that name at once (it is a file of its own, not
    /// a field of this form), and chooses it. The form keeps the person's
    /// other changes; its own file is not touched.
    func newLocationFromForm() async {
        guard editing, !saving, let model, let workspace, model.locationAdding == false,
              let space = newSpaceFolder ?? workspace.core.resource(file: path)?.spaceFolder else { return }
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
        alert.messageText = LO("New Location")
        alert.informativeText = LOf("It is saved in the space “%@” now and chosen here; this form keeps your changes.", workspace.spaceName(space))
        alert.accessoryView = grid
        alert.addButton(withTitle: LO("Add"))
        alert.addButton(withTitle: LO("Cancel"))
        alert.window.initialFirstResponder = field
        guard Alerts.index(await Alerts.run(alert, in: alertWindow)) == 0 else { return }
        let name = FormText.optional(field.stringValue) ?? LO("New Location")
        guard let target = workspace.core.suggestLocationPath(space: space, name: name) else {
            await tell(title: LO("The location was not created"), info: LO("No name for the location’s file was found. Choose another name."))
            return
        }
        model.locationAdding = true
        defer { model.locationAdding = false }
        let form = SpaceForm(name: name, description: nil, tags: [], defaults: [])
        switch await write(workspace.core, path: target, form: .space(form), base: nil, accept: false) {
        case let .saved(savedPath, _, id, read):
            WorkspaceStore.shared.replace(workspaceID, with: read)
            if self.model === model, let fresh = self.workspace {
                fillChoices(model, fresh)
                model.location = id
            }
            DebugBridge.log("location added from form path=\(savedPath.debugDescription)")
        case let .failed(error):
            if case .Conflict = error { _ = await WorkspaceStore.shared.reload(workspaceID) }
            let info = ObjectText.reason(error)
            await tell(title: LO("The location was not created"), info: info)
        case let .fileFailed(failure):
            guard let workspace = self.workspace else { return }
            switch await FileSaveFlow.resolve(failure, in: workspace, window: alertWindow) {
            case .copied, .keepEditing: break
            case .written, .reload, .reapply: _ = await WorkspaceStore.shared.reload(workspaceID)
            }
        }
    }

    private func unlock(_ vault: String) async {
        guard let workspace, case let .success(logins) = await LoginsHub.shared.logins(for: workspace) else { return }
        if await SSHLoginFlow.unlock(vault: vault, logins: logins, window: alertWindow) {
            await loadChoices(query: "")
        }
    }

    /// Ends editing without saving. Asks first if there are changes.
    @objc func cancelEditing(_ sender: Any?) { Task { await cancel() } }

    /// Ends editing without saving, after asking if there are changes.
    /// Returns whether editing ended.
    @discardableResult
    func cancel() async -> Bool {
        guard editing, !saving else { return false }
        do {
            if isDirty {
                let alert = NSAlert()
                alert.messageText = isNew ? LOf("Discard the new “%@”?", objectName) : LOf("Discard your changes to “%@”?", objectName)
                alert.informativeText = isNew ? LO("Nothing was saved, and nothing is left on disk.") : LO("The file stays as it was saved.")
                // Keep Editing is the cancel button: Escape chooses it.
                let keep = alert.addButton(withTitle: LO("Keep Editing"))
                keep.keyEquivalent = "\u{1b}"
                let discard = alert.addButton(withTitle: LO("Discard Changes"))
                discard.hasDestructiveAction = true
                guard Alerts.index(await Alerts.run(alert, in: alertWindow)) == 1 else { return false }
            }
            DebugBridge.log("object editing cancelled path=\(path.debugDescription) new=\(isNew)")
            if isNew {
                // Nothing is on disk: the tab has nothing to show.
                editing = false
                model = nil
                dismissSheet()
                onGone?()
            } else {
                endEditing()
            }
            return true
        }
    }

    /// Closes the form's sheet.
    private func dismissSheet() {
        sheet?.dismiss()
        sheet = nil
    }

    /// Leaves edit mode and shows the object as the workspace has it.
    func endEditing() {
        editing = false
        model = nil
        dismissSheet()
        updateBar()
        onStateChange?()
        onEnded?()
    }

    // MARK: Saving

    enum SaveOutcome: Equatable {
        case saved
        case discarded
        case notSaved
    }

    /// Writes in place of `NoteWrites`. Tests set it.
    var writer: ((OpenWorkspace, _ path: String, _ form: ObjectFormValue, _ base: String?, _ accept: Bool) async -> ObjectSaveResult)?

    private func write(_ core: OpenWorkspace, path: String, form: ObjectFormValue, base: String?, accept: Bool) async -> ObjectSaveResult {
        if let writer { return await writer(core, path, form, base, accept) }
        return await NoteWrites.shared.save(core, path: path, form: form, base: base, accept: accept)
    }

    private var saveWaiters: [CheckedContinuation<Void, Never>] = []

    func waitForSave() async {
        guard saving else { return }
        await withCheckedContinuation { saveWaiters.append($0) }
    }

    @objc func saveObject(_ sender: Any?) { Task { _ = await save() } }

    /// Saves the form. It takes no input while the save runs.
    @discardableResult
    func save() async -> SaveOutcome {
        guard editing, !saving, let model, let workspace else { return .notSaved }
        if let pointer = model.portProblems.first {
            await tell(title: LOf("“%@” was not saved", objectName),
                       info: LOf("%@: a port is a number from 1 to 65535.", ObjectText.pointer(pointer, access: model.accessForms)))
            return .notSaved
        }
        if !model.linkProblems.isEmpty {
            await tell(title: LOf("“%@” was not saved", objectName),
                       info: LO("A link names no resource yet. Choose the resource to link to, or remove the link."))
            return .notSaved
        }
        if FormText.optional(model.name) == nil {
            model.localProblems["/name"] = LO("Enter a name.")
            DebugBridge.log("object not saved path=\(path.debugDescription) reason=empty-name")
            return .notSaved
        }
        let form = model.form
        // A new object gets its path now, from the name in the form.
        var target = path
        if isNew {
            let name = FormText.optional(model.name) ?? objectName
            let suggested = switch object {
            case .resource: newSpaceFolder.flatMap { workspace.core.suggestResourcePath(space: $0, name: name) }
            case .space: workspace.core.suggestSpacePath(name: name)
            case .location: newSpaceFolder.flatMap { workspace.core.suggestLocationPath(space: $0, name: name) }
            }
            guard let suggested else {
                await tell(title: LOf("“%@” was not saved", objectName), info: LO("No free name for its file was found. Choose another name."))
                return .notSaved
            }
            target = suggested
        }
        saving = true
        model.saving = true
        updateBar()
        defer {
            saving = false
            self.model?.saving = false
            updateBar()
            let waiters = saveWaiters
            saveWaiters = []
            for waiter in waiters { waiter.resume() }
        }
        model.suspected = []
        var accept = false
        while true {
            switch await write(workspace.core, path: target, form: form, base: isNew ? nil : model.version, accept: accept) {
            case let .saved(savedPath, version, _, read):
                if isNew {
                    let parts = savedPath.split(separator: "/").map(String.init)
                    object = isResource ? .resource(file: savedPath)
                        : isLocation ? .location(file: savedPath)
                        : .space(folder: parts.count > 1 ? parts[1] : savedPath)
                    isNew = false
                    newSpaceFolder = nil
                    onCreated?(object)
                    DebugBridge.log("object created path=\(savedPath.debugDescription)")
                }
                model.problems = []
                editing = false
                self.model = nil
                dismissSheet()
                updateBar()
                onStateChange?()
                // Every tab of the workspace, this one too, shows the
                // workspace read again; the sidebar follows.
                WorkspaceStore.shared.replace(workspaceID, with: read)
                onSaved?()
                DebugBridge.log("object saved path=\(path.debugDescription) version=\(version)")
                return .saved
            case let .failed(.SuspectedSecrets(found)):
                model.suspected = Set(found.map(\.field))
                DebugBridge.log("object suspected secrets path=\(path.debugDescription) fields=\(found.map(\.field))")
                guard await confirmSecrets(found, access: model.accessForms) else { return .notSaved }
                accept = true
            case let .failed(.Invalid(problems)):
                model.problems = problems
                DebugBridge.log("object invalid path=\(path.debugDescription) pointers=\(problems.map { $0.pointer ?? "-" })")
                return .notSaved
            case let .failed(.Conflict(kind, _, other, otherIsFolder, _, _)) where isNew:
                // A file with this name appeared since the path was chosen.
                DebugBridge.log("object not created path=\(target.debugDescription) kind=\(kind)")
                await tell(title: LOf("“%@” was not saved", objectName),
                           info: ObjectText.createConflict(kind: kind, other: other, otherIsFolder: otherIsFolder))
                return .notSaved
            case let .failed(.Conflict(kind, current, _, _, kept, written)):
                DebugBridge.log("object conflict path=\(path.debugDescription) kind=\(kind) written=\(written) current=\(current ?? "-")")
                return await conflict(kind: kind, kept: kept, written: written)
            case let .failed(.NotEditable(reason, field, _)):
                DebugBridge.log("object not editable path=\(path.debugDescription) reason=\(reason) field=\(field ?? "-")")
                await tell(title: LOf("“%@” was not saved", objectName),
                           info: ObjectText.notEditableOnSave(reason: reason, field: field, path: path, access: model.accessForms)
                               + "\n\n" + LO("Your changes are still in the form."))
                return .notSaved
            case let .fileFailed(failure):
                return await fileFailed(failure)
            case let .failed(error):
                DebugBridge.log("object not saved path=\(path.debugDescription) error=\(error)")
                let info = ObjectText.reason(error)
                await tell(title: LOf("“%@” was not saved", objectName),
                           info: info + (info.isEmpty ? "" : "\n\n") + LO("Your changes are still in the form."))
                return .notSaved
            }
        }
    }

    /// A `.leyline` file could not be saved in place. The person saved a
    /// copy, reloads, or reapplies: the file is opened again as it is on
    /// disk and the changed fields are put back on it, for the person to
    /// check and save, as after a conflict in a folder (ADR 0015).
    private func fileFailed(_ failure: FileFailure) async -> SaveOutcome {
        guard let workspace else { return .notSaved }
        switch await FileSaveFlow.resolve(failure, in: workspace, window: alertWindow) {
        case .copied:
            closeOrEnd()
            return .saved
        case .written:
            editing = false
            _ = await WorkspaceStore.shared.reload(workspaceID)
            closeOrEnd()
            return .saved
        case .reload:
            editing = false
            _ = await WorkspaceStore.shared.reload(workspaceID)
            closeOrEnd()
            DebugBridge.log("object reloaded path=\(path.debugDescription)")
            return .discarded
        case let .reapply(conflicts):
            if isNew {
                // A new object has nothing on disk to put changes on: the
                // form stays, and its next save is checked against the file
                // as it is now.
                _ = await WorkspaceStore.shared.reload(workspaceID)
                model?.notice = LO("The file was read again and your changes were put back on it. Check them, then save.")
                onStateChange?()
                return .notSaved
            }
            return await reapply(conflicts: conflicts, id: failure.change.id()) ? .notSaved : .discarded
        case .keepEditing:
            return .notSaved
        }
    }

    /// Ends editing; a new object, which has no file in the opened
    /// workspace, closes its tab.
    private func closeOrEnd() {
        if isNew {
            editing = false
            model = nil
            dismissSheet()
            onGone?()
        } else {
            endEditing()
        }
    }

    /// Asks once per save whether to save fields that look like secrets.
    /// Keep Editing is the default; saving is never the default.
    private func confirmSecrets(_ found: [SuspectedField], access: [AccessForm]) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = LO("Some fields may contain a secret")
        alert.informativeText = ObjectText.secrets(found, access: access, path: path)
        alert.addButton(withTitle: LO("Keep Editing"))
        let anyway = alert.addButton(withTitle: LO("Save Anyway"))
        anyway.hasDestructiveAction = true
        anyway.keyEquivalent = ""
        return Alerts.index(await Alerts.run(alert, in: alertWindow)) == 1
    }

    /// The file on disk is not what editing started from. Nothing was saved
    /// or overwritten. The person reloads and reapplies their changes, keeps
    /// editing, or reloads and discards them.
    private func conflict(kind: ConflictKind, kept: String?, written: Bool) async -> SaveOutcome {
        let text = ObjectText.conflict(kind: kind, name: objectName, kept: kept, written: written)
        if written {
            await tell(title: text.title, info: text.info)
            editing = false
            _ = await WorkspaceStore.shared.reload(workspaceID)
            endEditing()
            return .saved
        }
        let alert = NSAlert()
        alert.messageText = text.title
        alert.informativeText = text.info
        if !text.primary.isEmpty { alert.addButton(withTitle: text.primary) }
        // Keep Editing is the cancel button: Escape chooses it.
        let keep = alert.addButton(withTitle: LO("Keep Editing"))
        keep.keyEquivalent = "\u{1b}"
        let discard = alert.addButton(withTitle: text.destructive)
        discard.hasDestructiveAction = true
        let index = Alerts.index(await Alerts.run(alert, in: alertWindow)) - (text.primary.isEmpty ? 1 : 0)
        switch index {
        case 0:
            return await reapply() ? .notSaved : .discarded
        case 2:
            editing = false
            _ = await WorkspaceStore.shared.reload(workspaceID)
            endEditing()
            if kind == .removed { onGone?() }
            DebugBridge.log("object reloaded path=\(path.debugDescription)")
            return .discarded
        default:
            return .notSaved
        }
    }

    /// Reads the file again and puts the person's changes on it. The form
    /// stays open, so the person checks the result and saves. Returns
    /// whether the form is still open.
    private func reapply(conflicts: [FileDifference] = [], id: String? = nil) async -> Bool {
        guard let model else { return false }
        let mine = model.form
        let base = model.base
        // The name as it was: after the reload, an object that is gone has
        // only its path.
        let name = objectName
        _ = await WorkspaceStore.shared.reload(workspaceID)
        guard let workspace else { return false }
        do {
            switch (object, mine, base) {
            case let (.resource(file), .resource(m), .resource(b)):
                let fresh = try workspace.core.editResource(file: file)
                let merged = FormReapply.resource(disk: fresh.form, base: b, mine: m)
                model.reset(base: .resource(fresh.form), version: fresh.version, fields: .resource(merged.form))
                model.notice = merged.gone.isEmpty ? nil
                    : LOf("Your changes to these access entries were not put back, because they were removed on disk: %@.", merged.gone.map(D).joined(separator: ", "))
                DebugBridge.log("object reapplied path=\(path.debugDescription) gone=\(merged.gone.count)")
            case let (.space(folder), .space(m), .space(b)):
                let fresh = try workspace.core.editSpace(space: folder)
                let merged = FormReapply.space(disk: fresh.form, base: b, mine: m)
                model.reset(base: .space(fresh.form), version: fresh.version, fields: .space(merged.form))
                model.notice = merged.gone.isEmpty ? nil
                    : LOf("Your changes to the defaults for %@ were not put back, because they were removed on disk.", merged.gone.map(D).joined(separator: ", "))
                DebugBridge.log("object reapplied path=\(path.debugDescription) gone=\(merged.gone.count)")
            case let (.location(file), .space(m), .space(b)):
                let fresh = try workspace.core.editLocation(file: file)
                let merged = FormReapply.space(disk: fresh.form, base: b, mine: m)
                model.reset(base: .space(fresh.form), version: fresh.version, fields: .space(merged.form))
                model.notice = merged.gone.isEmpty ? nil
                    : LOf("Your changes to the defaults for %@ were not put back, because they were removed on disk.", merged.gone.map(D).joined(separator: ", "))
                DebugBridge.log("object reapplied path=\(path.debugDescription) gone=\(merged.gone.count)")
            default:
                return true
            }
            if let fields = FileText.reappliedFields(conflicts, id: id, onDisk: { Self.value($0, of: model.base) }) {
                model.notice = [fields, model.notice].compactMap { $0 }.joined(separator: " ")
            }
            if model.notice == nil {
                model.notice = LO("The file was read again and your changes were put back on it. Check them, then save.")
            }
            fillChoices(model, workspace)
            onStateChange?()
            return true
        } catch let error as ObjectWriteError {
            await refuse(error, name: name)
            endEditing()
            return false
        } catch {
            endEditing()
            return false
        }
    }

    /// A top-level field's value in a form, as text, for the notice after
    /// Reapply; `nil` for a field that has no one value, such as the
    /// access entries.
    static func value(_ field: String, of form: ObjectFormValue) -> String? {
        switch form {
        case let .resource(r):
            switch field {
            case "name": return r.name
            case "description": return r.description ?? ""
            case "colour": return r.colour?.fileName ?? ""
            case "type": return "\(r.resourceType)"
            case "category": return r.category ?? ""
            case "platform": return r.platform ?? ""
            case "version": return r.version ?? ""
            case "model": return r.model ?? ""
            case "serial": return r.serial ?? ""
            case "status": return "\(r.status)"
            case "address": return r.address ?? ""
            case "tags": return r.tags.joined(separator: ", ")
            default: return nil
            }
        case let .space(s):
            switch field {
            case "name": return s.name
            case "description": return s.description ?? ""
            case "colour": return s.colour?.fileName ?? ""
            case "tags": return s.tags.joined(separator: ", ")
            default: return nil
            }
        }
    }

    /// Says why no form can be shown, with Show in Finder for a file that
    /// can be edited by hand.
    private func refuse(_ error: ObjectWriteError, name: String? = nil) async {
        let objectName = name ?? self.objectName
        let title: String, info: String
        var byHand = false
        switch error {
        case let .NotEditable(reason, _, _):
            let source = isResource ? workspace?.core.resource(file: path)?.fields?.source?.system : nil
            (title, info) = ObjectText.notEditable(name: objectName, path: path, reason: reason, generatedBy: source)
            byHand = true
            DebugBridge.log("object refused path=\(path.debugDescription) reason=\(reason)")
        default:
            title = LOf("“%@” cannot be edited here", objectName)
            info = ObjectText.reason(error)
            DebugBridge.log("object refused path=\(path.debugDescription) error=\(error)")
        }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.addButton(withTitle: LO("OK"))
        if byHand { alert.addButton(withTitle: LO("Show in Finder")) }
        if Alerts.index(await Alerts.run(alert, in: alertWindow)) == 1, let workspace {
            AppActivation.revealInFinder([workspace.url.appendingPathComponent(path)])
        }
    }

    /// An alert with only OK.
    private func tell(title: String, info: String) async {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.addButton(withTitle: LO("OK"))
        _ = await Alerts.run(alert, in: alertWindow)
    }

    // MARK: Closing

    /// The tab, or the workspace of a new object's form, is closing: a form
    /// that is open goes with its sheet, as the person already answered
    /// about unsaved changes. Without this the sheet would stay over the
    /// window with buttons that act on nothing.
    func closing() {
        guard editing else { return }
        editing = false
        model = nil
        dismissSheet()
    }

    /// Asks what to do with unsaved changes before the tab closes. Returns
    /// whether it may close.
    func mayClose() async -> Bool {
        await waitForSave()
        guard isDirty else { return true }
        let alert = NSAlert()
        alert.messageText = LOf("Do you want to save the changes to “%@”?", objectName)
        alert.informativeText = LO("Your changes are lost if you don’t save them.")
        alert.addButton(withTitle: LO("Save"))
        alert.addButton(withTitle: LO("Cancel"))
        let discard = alert.addButton(withTitle: LO("Don’t Save"))
        discard.hasDestructiveAction = true
        discard.keyEquivalent = "d"
        discard.keyEquivalentModifierMask = [.command]
        switch Alerts.index(await Alerts.run(alert, in: alertWindow)) {
        // Discarded after a conflict leaves nothing to save either.
        case 0: return await save() != .notSaved
        case 2: return true
        default: return false
        }
    }

    // MARK: Notices from links

    /// What a link from a note found here (MainWindowLinks).
    func setNotice(_ notice: LinkNoticeModel?, access: String?) {
        switch reading {
        case let host as NSHostingController<ResourceView>:
            host.rootView.notice = notice
            host.rootView.linkedAccess = access
        case let host as NSHostingController<OverviewView>:
            host.rootView.notice = notice
        default:
            break
        }
    }

    // MARK: Debug

    var debugState: String {
        guard let model else {
            return "path=\(path.debugDescription) editing=false saving=\(saving)"
        }
        if isNew { return "path=\(path.debugDescription) editing=\(editing) new=true dirty=\(isDirty) saving=\(saving) problems=\(model.problems.compactMap(\.pointer)) suspected=\(model.suspected.sorted())" }
        let placed = model.problems.compactMap(\.pointer)
        return "path=\(path.debugDescription) editing=\(editing) dirty=\(isDirty) saving=\(saving) changed=\(model.changedPointers) problems=\(placed) unplaced=\(model.unplacedProblems.count) suspected=\(model.suspected.sorted()) access=\(model.access.map { $0.entryID ?? "new" }) notice=\(model.notice != nil)"
    }
}

/// The button of the "changes to combine" banner, in notes and objects
/// (HIG, Buttons: a title that says the action; the ellipsis says that a
/// sheet asks for more).
@MainActor
enum CombineButton {
    static func style(_ button: NSButton, id: String, target: AnyObject, action: Selector) {
        button.title = LG("Combine…")
        button.bezelStyle = .push
        button.controlSize = .small
        button.target = target
        button.action = action
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.setAccessibilityIdentifier(id)
    }
}

/// The popover of More › Info: its text and, for a workspace that syncs, a
/// button to the sync details, where the latest commit, branch and server
/// address are (HIG, Popovers: a small amount of information).
@MainActor
final class InfoPopover: NSObject {
    private let popover = NSPopover()
    private let workspace: LoadedWorkspace
    private static var current: InfoPopover?

    private init(_ workspace: LoadedWorkspace) { self.workspace = workspace }

    static func show(_ label: NSTextField, for workspace: LoadedWorkspace, id: String, relativeTo anchor: NSView) {
        let info = InfoPopover(workspace)
        let width: CGFloat = 320
        label.preferredMaxLayoutWidth = width
        let box = NSView()
        label.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(label)
        var constraints = [
            label.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -12),
            // A fixed width: the wrapped text's height follows from it, so
            // the popover cuts no line.
            label.widthAnchor.constraint(equalToConstant: width),
        ]
        var last: NSView = label
        if GitWorkspaceModel.isGitWorkspace(workspace) {
            let details = NSButton(title: LG("Sync Details"), target: info, action: #selector(showDetails(_:)))
            details.bezelStyle = .push
            details.setAccessibilityIdentifier(id + ".sync")
            details.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(details)
            constraints += [
                details.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 10),
                details.leadingAnchor.constraint(equalTo: label.leadingAnchor),
                details.trailingAnchor.constraint(lessThanOrEqualTo: label.trailingAnchor),
            ]
            last = details
        }
        constraints.append(last.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -12))
        NSLayoutConstraint.activate(constraints)
        let content = NSViewController()
        content.view = box
        info.popover.behavior = .transient
        info.popover.contentViewController = content
        info.popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        current = info
    }

    @objc private func showDetails(_ sender: Any?) {
        popover.close()
        GitWindows.shared.show(workspace)
    }
}
