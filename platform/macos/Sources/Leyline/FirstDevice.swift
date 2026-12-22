import AppKit
import LeylineFFI
import LeylineKit

/// `~/Leyline`, where Leyline puts the workspaces that it makes by itself
/// (ADR 0033, section 9). Not `~/Documents`: with iCloud's Desktop and
/// Documents turned on that is a synced folder.
@MainActor
enum LeylineFolder {
    /// Set by tests, so that they never write in the person's home folder.
    static var override: URL?

    static var url: URL {
        if let override { return override }
        #if DEBUG
        // A GUI loop's folder is next to its local state, which the launch
        // guard keeps under `.build/ui` or `$TMPDIR/leyline-ui-*`.
        if let state = SSHLocal.launchValue("--logins-state") {
            return URL(fileURLWithPath: state).deletingLastPathComponent().appendingPathComponent("Leyline", isDirectory: true)
        }
        if TestRun.isActive {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("leyline-tests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
                .appendingPathComponent("Leyline", isDirectory: true)
        }
        #endif
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Leyline", isDirectory: true)
    }

    /// Creates the folder if it is missing.
    nonisolated static func make(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// `name`, or `name 2` and so on: a name that nothing in `folder` has.
    /// Leyline never replaces a file or folder.
    nonisolated static func freeName(_ name: String, in folder: URL) -> String {
        for n in 1 ... 1000 {
            let candidate = n == 1 ? name : "\(name) \(n)"
            if NewWorkspace.taken(folder.appendingPathComponent(candidate)) == nil { return candidate }
        }
        return "\(name) \(UUID().uuidString.prefix(8))"
    }
}

/// The device that Add Your First Device asks for, and nothing else.
struct FirstDeviceInput: Equatable, Sendable {
    var name: String
    var address: String
    /// How the person connects to it, or `nil` for nothing yet.
    var connect: AccessProtocol?

    static let choices: [AccessProtocol?] = [.ssh, .web, .rdp, nil]

    static func title(_ proto: AccessProtocol?) -> String {
        switch proto {
        case .ssh: LWS("SSH")
        case .web: LWS("Web page (HTTPS)")
        case .rdp: LWS("Remote Desktop (RDP)")
        default: LWS("Nothing yet")
        }
    }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Whether Add can be used: a name, and an address when the person
    /// says how they connect, or the device would get no way to connect.
    var isComplete: Bool { !trimmedName.isEmpty && (connect == nil || FormText.optional(address) != nil) }

    /// The resource's form, as the standard form would make it: a device
    /// with one access entry when it has an address and a way to connect.
    var form: ResourceForm {
        let address = FormText.optional(address)
        var access: [AccessForm] = []
        if let connect, let address {
            var url: String?
            if connect == .web {
                // A literal IPv6 address needs brackets in a URL.
                let host = address.contains(":") && !address.hasPrefix("[") && address.filter({ $0 == ":" }).count > 1 ? "[\(address)]" : address
                url = "https://\(host)"
            }
            access = [AccessForm(id: nil, label: nil, protocol: connect, host: nil, port: nil, url: url,
                                 login: nil, route: nil, connector: nil, emergency: false)]
        }
        return ResourceForm(
            name: trimmedName, resourceType: .device, category: nil, platform: nil, version: nil, model: nil, serial: nil,
            status: .active, location: nil, parent: nil, address: address, tags: [], access: access, links: []
        )
    }
}

/// The new workspace that holds the first device, made off the main thread.
struct FirstDeviceWorkspace: Sendable {
    let folder: URL
    /// The files to commit, as the writes named them.
    var paths: [String]
    /// The space's folder.
    var space: String?
    /// The device's file, when it was saved.
    var device: String?
    /// Why a step did not work; the workspace is there all the same, up to
    /// that step.
    var problem: FirstDevice.Problem?
}

enum FirstDevice {
    /// Why a step of the making did not work, as the core typed it. The main
    /// thread turns it into words (`words`): the person never reads the name
    /// of a Swift case.
    enum Problem: Error, Sendable {
        /// The new folder or its `leyline.yml`.
        case workspace(ObjectWriteError, folder: String)
        /// `git init`.
        case repository(NewRepoFailure)
        /// The workspace did not read back.
        case open(OpenError)
        /// The space or the device.
        case object(ObjectWriteError)
        case other(String)

        @MainActor var words: String {
            switch self {
            case let .workspace(error, folder):
                return NewWorkspace.CreateFailure(error: error, folder: folder, newFolder: true).message
            case let .repository(failure):
                return WorkspaceCreation.text(failure)
            case let .open(error):
                return WorkspaceStore.describe(error)
            case let .object(error):
                switch error {
                case .SuspectedSecrets, .SuspectedSecretsInText:
                    // Never the text that was found.
                    return LWS("A field looks like it holds a secret. Check it in the form and save there.")
                case let .Invalid(problems):
                    if let first = problems.first { return first.displayText }
                default:
                    let reason = ObjectText.reason(error)
                    if !reason.isEmpty { return reason }
                }
                return LWS("The file could not be saved.")
            case let .other(message):
                return SafeText.line(message)
            }
        }
    }

    /// A git repository without a remote in a new folder `name` of `parent`,
    /// with a space `space` and the device in it (ADR 0033, section 9;
    /// ADR 0030, section 2). Worker-only: it writes files and runs git.
    nonisolated static func make(parent: URL, name: String, space: String, device: FirstDeviceInput,
                                 paths: GitPaths) -> Result<FirstDeviceWorkspace, Problem> {
        let folderName = LeylineFolder.freeName(name, in: parent)
        let created: CreatedWorkspace
        do {
            try LeylineFolder.make(parent)
            created = try createWorkspace(path: parent.standardizedFileURL.path, newFolder: folderName, name: name, limits: defaultLimits())
        } catch let error as ObjectWriteError {
            return .failure(.workspace(error, folder: folderName))
        } catch {
            return .failure(.other(error.localizedDescription))
        }
        var made = FirstDeviceWorkspace(folder: URL(fileURLWithPath: created.path, isDirectory: true), paths: ["leyline.yml"])
        do {
            try gitInitWorkspace(paths: paths, path: created.path)
            let core = try openWorkspace(path: created.path, limits: defaultLimits())
            guard let spacePath = core.suggestSpacePath(name: space) else { return .success(made) }
            let savedSpace = try core.saveSpace(path: spacePath, form: SpaceForm(name: space, description: nil, tags: [], defaults: []),
                                                baseVersion: nil, acceptSuspectedSecrets: false)
            made.paths.append(savedSpace.path)
            let parts = savedSpace.path.split(separator: "/").map(String.init)
            made.space = parts.count > 1 ? parts[1] : nil
            guard let folder = made.space,
                  let devicePath = savedSpace.workspace.suggestResourcePath(space: folder, name: device.trimmedName) else { return .success(made) }
            let savedDevice = try savedSpace.workspace.saveResource(path: devicePath, form: device.form, baseVersion: nil,
                                                                    acceptSuspectedSecrets: false)
            made.paths.append(savedDevice.path)
            made.device = savedDevice.path
        } catch let failure as NewRepoFailure {
            made.problem = .repository(failure)
        } catch let error as OpenError {
            made.problem = .open(error)
        } catch let error as ObjectWriteError {
            made.problem = .object(error)
        } catch {
            made.problem = .other(error.localizedDescription)
        }
        return .success(made)
    }
}

/// The sheet of Add Your First Device: the device's name, its address and
/// how to connect (HIG, Onboarding: postpone everything else). Cancel writes
/// nothing.
@MainActor
final class FirstDeviceSheet: NSObject, NSTextFieldDelegate {
    #if DEBUG
    /// The open sheet, for the Debug bridge.
    static weak var shown: FirstDeviceSheet?
    #endif

    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 240), styleMask: [.titled], backing: .buffered, defer: true)
    let nameField = NSTextField(string: "")
    let addressField = NSTextField(string: "")
    let connect = NSPopUpButton()
    private let add = NSButton(title: LWS("Add"), target: nil, action: nil)
    private var finish: ((FirstDeviceInput?) -> Void)?

    private override init() {
        super.init()
        build()
    }

    /// Where the device goes, and what a space is: the person meets the space
    /// here first (HIG, Onboarding: teach where it is needed).
    static var lead: String {
        LWSf("Leyline keeps it in the space “%@” of a new workspace, in the Leyline folder in your home folder. A space is a separate area, such as a lab or a site. You can rename everything later.",
             LWS("Main"))
    }

    var input: FirstDeviceInput {
        FirstDeviceInput(name: nameField.stringValue, address: addressField.stringValue,
                         connect: FirstDeviceInput.choices[max(0, connect.indexOfSelectedItem)])
    }

    /// Asks for the device; `nil` when the person cancelled.
    static func ask(in window: NSWindow?) async -> FirstDeviceInput? {
        let sheet = FirstDeviceSheet()
        return await withCheckedContinuation { continuation in
            sheet.finish = { continuation.resume(returning: $0) }
            #if DEBUG
            shown = sheet
            #endif
            DebugBridge.log("first device sheet shown")
            if let window {
                window.beginSheet(sheet.panel) { _ in }
            } else {
                sheet.panel.center()
                sheet.panel.makeKeyAndOrderFront(nil)
            }
        }
    }

    private func build() {
        panel.title = LWS("Add Your First Device")
        let title = NSTextField(labelWithString: LWS("Add Your First Device"))
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let lead = NSTextField(wrappingLabelWithString: Self.lead)
        nameField.placeholderString = "router01"
        nameField.delegate = self
        nameField.setAccessibilityLabel(LWS("Name"))
        nameField.setAccessibilityIdentifier("firstDevice.name")
        addressField.placeholderString = "192.0.2.1"
        addressField.setAccessibilityLabel(LWS("Address"))
        addressField.setAccessibilityIdentifier("firstDevice.address")
        for proto in FirstDeviceInput.choices { connect.addItem(withTitle: FirstDeviceInput.title(proto)) }
        connect.setAccessibilityLabel(LWS("Connect with"))
        connect.setAccessibilityIdentifier("firstDevice.connect")
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: LWS("Name:")), nameField],
            [NSTextField(labelWithString: LWS("Address:")), addressField],
            [NSTextField(labelWithString: LWS("Connect with:")), connect],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 8
        nameField.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        addressField.widthAnchor.constraint(equalTo: nameField.widthAnchor).isActive = true

        let cancel = NSButton(title: LWS("Cancel"), target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        cancel.setAccessibilityIdentifier("firstDevice.cancel")
        add.target = self
        add.action = #selector(confirm(_:))
        add.keyEquivalent = "\r"
        add.isEnabled = false
        add.setAccessibilityIdentifier("firstDevice.add")
        connect.target = self
        connect.action = #selector(connectChanged(_:))
        let buttons = NSStackView(views: [NSView(), cancel, add])
        buttons.setHuggingPriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [title, lead, grid, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in [lead, buttons] { view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true }
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: 440),
        ])
        panel.contentView = content
        panel.initialFirstResponder = nameField
    }

    func controlTextDidChange(_ notification: Notification) { changed() }

    /// Add is dimmed until the form is complete (HIG, Sheets).
    func changed() { add.isEnabled = input.isComplete }

    @objc private func connectChanged(_ sender: Any?) { changed() }

    @objc private func confirm(_ sender: Any?) {
        guard input.isComplete else { return }
        end(input)
    }

    @objc private func cancel(_ sender: Any?) { end(nil) }

    private func end(_ result: FirstDeviceInput?) {
        if let parent = panel.sheetParent { parent.endSheet(panel) } else { panel.orderOut(nil) }
        DebugBridge.log(result == nil ? "first device cancelled" : "first device confirmed")
        let finish = finish
        self.finish = nil
        finish?(result)
    }
}

extension AppDelegate {
    @objc func addFirstDevice(_ sender: Any?) {
        Task { await addFirstDevice() }
    }

    /// Add Your First Device (ADR 0033, section 9): the person names the
    /// device only. The workspace and its space get names that can be
    /// renamed, and the commit that needs an author waits for the next save.
    func addFirstDevice() async {
        let window = main.window
        guard let paths = await WorkspaceCreation.gitPaths(in: window) else { return }
        guard let device = await FirstDeviceSheet.ask(in: window) else { return }
        let parent = LeylineFolder.url
        let name = LWS("My Devices")
        let space = LWS("Main")
        let result = await offMain { FirstDevice.make(parent: parent, name: name, space: space, device: device, paths: paths) }
        let made: FirstDeviceWorkspace
        switch result {
        case let .success(value): made = value
        case let .failure(failure):
            DebugBridge.log("first device not made")
            await WorkspaceCreation.tell(L("The workspace was not created"), failure.words, in: window)
            return
        }
        DebugBridge.log("first device made path=\(made.folder.path.debugDescription) files=\(made.paths) problem=\(made.problem != nil)")
        guard let workspace = await open(made.folder) else { return }
        // One commit of the new files. It needs an author, which is not
        // asked for now.
        if GitWorkspaceModel.isGitWorkspace(workspace) {
            let auto = GitAutos.shared.auto(workspace.id)
            auto.start()
            auto.saved(paths: made.paths, message: WorkspaceCreation.addMessage(workspace.name), askLater: true)
        }
        if let file = made.device, workspace.resourceNode(file) != nil {
            main.show(.resource(workspace: workspace.id, file: file))
        } else if let problem = made.problem {
            DebugBridge.log("first device problem shown")
            // The standard form, with what was typed: it shows each problem
            // at its field, and asks about a suspected secret.
            await WorkspaceCreation.tell(LWS("The device was not saved"), problem.words, in: window)
            if let folder = made.space {
                main.openNewDevice(device.form, space: folder, in: workspace)
            }
        }
    }
}
