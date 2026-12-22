import AppKit
import LeylineFFI
import LeylineKit
import UniformTypeIdentifiers

/// A string from the workspace catalogue (Resources/Workspaces.xcstrings):
/// making, cloning, renaming and removing workspaces (ADR 0030).
func LWS(_ key: String) -> String {
    L10n.bundle.localizedString(forKey: key, value: nil, table: "Workspaces")
}

/// A formatted string from the workspace catalogue.
func LWSf(_ key: String, _ args: CVarArg...) -> String {
    String(format: LWS(key), locale: L10n.locale, arguments: args)
}

/// What New Workspace… makes (ADR 0033, section 9; ADR 0030, section 1): a
/// git repository in the Leyline folder, and under More Options one in
/// another place or a single `.leyline` file. Joining a team's workspace is
/// Join a Team….
enum NewWorkspaceKind: String, CaseIterable, Sendable {
    /// A git repository in a new folder of `~/Leyline`.
    case repository
    /// A git repository in a folder that the person chooses.
    case place
    /// A single `.leyline` file.
    case file

    var title: String {
        switch self {
        case .repository: LWS("A folder in the Leyline folder")
        case .place: LWS("A folder in another place")
        case .file: LWS("A single .leyline file")
        }
    }

    /// One plain sentence on who it suits.
    var sentence: String {
        switch self {
        case .repository: LWS("Leyline keeps the history of every change, and a team can share it later.")
        case .place: LWS("The same, in a folder that you choose.")
        case .file: LWS("For one person who moves or sends the workspace as one file. It has no history.")
        }
    }
}

/// The sheet of New Workspace…: a name, and More Options for the other kinds
/// (HIG, Sheets: a sheet asks for the information a task needs; Disclosure
/// controls: hide what most people need not see).
@MainActor
final class NewWorkspaceSheet: NSObject, NSTextFieldDelegate {
    #if DEBUG
    /// The open sheet, for the Debug bridge.
    static weak var shown: NewWorkspaceSheet?
    #endif

    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
    let nameField = NSTextField(string: "")
    private var radios: [NewWorkspaceKind: NSButton] = [:]
    private(set) var chosen: NewWorkspaceKind = .repository
    private let more = NSButton()
    private let options = NSStackView()
    private let taken = NSTextField(wrappingLabelWithString: "")
    private let create = NSButton(title: LWS("Create"), target: nil, action: nil)
    private var finish: (((name: String, kind: NewWorkspaceKind)?) -> Void)?
    private let folder: URL

    private init(folder: URL) {
        self.folder = folder
        super.init()
        nameField.stringValue = LeylineFolder.freeName(L("Untitled Workspace"), in: folder)
        build()
    }

    /// Asks for the name and the kind; `nil` when the person cancelled.
    static func ask(in window: NSWindow?) async -> (name: String, kind: NewWorkspaceKind)? {
        let sheet = NewWorkspaceSheet(folder: LeylineFolder.url)
        return await withCheckedContinuation { continuation in
            sheet.finish = { continuation.resume(returning: $0) }
            #if DEBUG
            shown = sheet
            #endif
            DebugBridge.log("new workspace sheet shown")
            if let window {
                window.beginSheet(sheet.panel) { _ in }
            } else {
                sheet.panel.center()
                sheet.panel.makeKeyAndOrderFront(nil)
            }
        }
    }

    private var name: String { nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func build() {
        panel.title = LWS("New Workspace")
        let title = NSTextField(labelWithString: LWS("New Workspace"))
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        nameField.delegate = self
        nameField.setAccessibilityLabel(LWS("Name"))
        nameField.setAccessibilityIdentifier("newWorkspace.title")
        let nameRow = NSStackView(views: [NSTextField(labelWithString: LWS("Name:")), nameField])
        nameRow.spacing = 8
        nameField.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        taken.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        taken.textColor = .secondaryLabelColor
        taken.setAccessibilityIdentifier("newWorkspace.taken")

        more.setButtonType(.pushOnPushOff)
        more.bezelStyle = .disclosure
        more.title = ""
        more.target = self
        more.action = #selector(disclose(_:))
        more.setAccessibilityLabel(LWS("More Options"))
        more.setAccessibilityIdentifier("newWorkspace.more")
        let moreLabel = NSTextField(labelWithString: LWS("More Options"))
        moreLabel.setAccessibilityElement(false)
        let moreRow = NSStackView(views: [more, moreLabel])
        moreRow.spacing = 4

        options.orientation = .vertical
        options.alignment = .leading
        options.spacing = 10
        for kind in NewWorkspaceKind.allCases {
            let radio = NSButton(radioButtonWithTitle: kind.title, target: self, action: #selector(pick(_:)))
            radio.setAccessibilityIdentifier("newWorkspace.kind.\(kind.rawValue)")
            radio.setAccessibilityHelp(kind.sentence)
            radio.state = kind == chosen ? .on : .off
            radios[kind] = radio
            let sentence = NSTextField(wrappingLabelWithString: kind.sentence)
            sentence.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            sentence.textColor = .secondaryLabelColor
            sentence.setAccessibilityElement(false)
            sentence.preferredMaxLayoutWidth = 380
            let indent = NSStackView(views: [sentence])
            indent.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)
            let pair = NSStackView(views: [radio, indent])
            pair.orientation = .vertical
            pair.alignment = .leading
            pair.spacing = 2
            options.addArrangedSubview(pair)
        }
        options.isHidden = true

        let cancel = NSButton(title: LWS("Cancel"), target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        cancel.setAccessibilityIdentifier("newWorkspace.cancel")
        create.target = self
        create.action = #selector(confirm(_:))
        create.keyEquivalent = "\r"
        create.setAccessibilityIdentifier("newWorkspace.continue")
        let buttons = NSStackView(views: [NSView(), cancel, create])
        buttons.setHuggingPriority(.defaultLow, for: .horizontal)
        let stack = NSStackView(views: [title, nameRow, taken, moreRow, options, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in [buttons, taken] { view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true }
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: 460),
        ])
        panel.contentView = content
        panel.initialFirstResponder = nameField
        changed()
    }

    func controlTextDidChange(_ notification: Notification) { changed() }

    /// A name that the Leyline folder has already is said here, before
    /// Create, and Leyline never replaces anything.
    func changed() {
        let clash = chosen == .repository && !name.isEmpty && NewWorkspace.taken(folder.appendingPathComponent(name)) != nil
        taken.stringValue = clash ? LWSf("The Leyline folder has “%@” already. Choose another name.", D(name)) : ""
        taken.isHidden = !clash
        create.isEnabled = !name.isEmpty && !clash && !name.contains("/")
        // The other kinds ask for a place next.
        create.title = chosen == .repository ? LWS("Create") : LWS("Continue")
    }

    @objc private func disclose(_ sender: Any?) {
        options.isHidden = more.state != .on
        if let content = panel.contentView {
            content.layoutSubtreeIfNeeded()
            var frame = panel.frame
            let height = panel.frameRect(forContentRect: NSRect(origin: .zero, size: content.fittingSize)).height
            frame.origin.y -= height - frame.height
            frame.size.height = height
            panel.setFrame(frame, display: true)
        }
        DebugBridge.log("new workspace more options shown=\(!options.isHidden)")
    }

    @objc private func pick(_ sender: NSButton) {
        guard let kind = radios.first(where: { $0.value === sender })?.key else { return }
        chosen = kind
        for (k, radio) in radios { radio.state = k == kind ? .on : .off }
        changed()
        DebugBridge.log("new workspace kind picked kind=\(kind.rawValue)")
    }

    @objc private func confirm(_ sender: Any?) {
        // The Debug bridge sets the field without telling the delegate.
        changed()
        guard create.isEnabled else { return }
        end((name, chosen))
    }

    @objc private func cancel(_ sender: Any?) { end(nil) }

    private func end(_ result: (name: String, kind: NewWorkspaceKind)?) {
        if let parent = panel.sheetParent { parent.endSheet(panel) } else { panel.orderOut(nil) }
        DebugBridge.log(result.map { "new workspace kind chosen kind=\($0.kind.rawValue)" } ?? "new workspace kind cancelled")
        let finish = finish
        self.finish = nil
        finish?(result)
    }
}

/// A small sheet that shows that a clone runs, with Cancel (HIG, Progress
/// indicators: an indeterminate spinner, and a way to stop).
@MainActor
final class CloneProgressSheet: NSObject {
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
    private let onCancel: () -> Void
    private let cancelButton: NSButton

    init(host: String, onCancel: @escaping () -> Void) {
        self.onCancel = onCancel
        cancelButton = NSButton(title: LWS("Cancel"), target: nil, action: nil)
        super.init()
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        let text = NSTextField(wrappingLabelWithString: LWSf("Fetching the workspace from %@ and checking its files…", D(host)))
        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.setAccessibilityIdentifier("clone.cancel")
        let line = NSStackView(views: [spinner, text])
        line.alignment = .centerY
        let buttons = NSStackView(views: [NSView(), cancelButton])
        let stack = NSStackView(views: [line, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: 380),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
        ])
        panel.contentView = content
    }

    func show(in window: NSWindow?) {
        if let window { window.beginSheet(panel) { _ in } } else { panel.center(); panel.orderFront(nil) }
    }

    func close() {
        if let parent = panel.sheetParent { parent.endSheet(panel) } else { panel.orderOut(nil) }
    }

    @objc private func cancel(_ sender: Any?) {
        cancelButton.isEnabled = false
        DebugBridge.log("clone cancel asked")
        onCancel()
    }
}

/// The steps of New Workspace…, Make It a Git Repository and the remote
/// that each git workspace may get once (ADR 0030, sections 1 to 4). The
/// core runs git; the shell asks and opens the result.
@MainActor
enum WorkspaceCreation {
    /// The commit line of a new workspace, in the interface language.
    nonisolated static func addMessage(_ name: String) -> String { LWSf("Add workspace %@", D(name)) }

    /// The commit line of a rename.
    nonisolated static func renameMessage(_ name: String) -> String { LWSf("Rename workspace to %@", D(name)) }

    /// The git program, or a word that it is missing, with a way to
    /// Settings (git runs only with the program the person chose).
    ///
    /// When none was chosen yet, the first one that Settings offers under
    /// "Found on this Mac" is used and remembered as the choice, as if the
    /// person had clicked Use there (the user's decision of 2026-12-15, issue
    /// #90): a first workspace on a fresh profile asks nothing. The warning
    /// about a git without the security fix stays in Settings and the
    /// sidebar's git line; this step adds no alert for it. A clone still has
    /// its own warning before it fetches (`acceptOldGit`).
    ///
    /// When this Mac offers no git, or the one offered cannot run (the
    /// developer tools are not installed, or it is too old), Open Settings
    /// shows the Git pane and waits there: when the person closes the window
    /// with a program chosen, the step goes on from where it was left.
    static func gitPaths(in window: NSWindow?) async -> GitPaths? {
        if let paths = GitPlace.paths() { return paths }
        if let first = GitPlace.suggestions.first {
            await GitProgramModel.shared.choose(first)
            DebugBridge.log("git program chosen without asking path=\(first.debugDescription) usable=\(GitProgramModel.shared.problem == nil)")
            if GitProgramModel.shared.problem == nil, let paths = GitPlace.paths() { return paths }
            // It cannot run: it is not kept as the choice, so closing Settings
            // without another one stops the step and the next one asks again.
            await GitProgramModel.shared.choose(nil)
        }
        let alert = NSAlert()
        alert.messageText = LWS("Choose the git program first")
        alert.informativeText = LWS("A new workspace is a git repository, and Leyline runs git only with the program you choose in Settings › Git.")
        alert.addButton(withTitle: LWS("Open Settings"))
        alert.addButton(withTitle: LWS("Cancel")).keyEquivalent = "\u{1b}"
        guard Alerts.index(await Alerts.run(alert, in: window)) == 0 else { return nil }
        return await GitSettingsWait.choose()
    }

    static func tell(_ title: String, _ text: String, in window: NSWindow?) async {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: LWS("OK"))
        _ = await Alerts.run(alert, in: window)
    }

    // MARK: The remote's address

    /// Asks for a git server's address until the core can show it, or the
    /// person stops. `purpose` is the alert's title.
    static func askURL(title: String, text: String, skip: String, in window: NSWindow?) async -> (url: String, view: RemoteShown)? {
        var typed = ""
        var asked = text
        while true {
            let field = NSTextField(string: typed)
            field.placeholderString = "git@example.com:team/workspace.git"
            field.setAccessibilityLabel(LWS("Address"))
            field.setAccessibilityIdentifier("remote.url")
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 320).isActive = true
            field.setFrameSize(NSSize(width: 320, height: 22))
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = asked
            alert.accessoryView = field
            alert.addButton(withTitle: LWS("Continue"))
            alert.addButton(withTitle: skip).keyEquivalent = "\u{1b}"
            alert.window.initialFirstResponder = field
            guard Alerts.index(await Alerts.run(alert, in: window)) == 0 else { return nil }
            typed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            // An empty field asks again, and says why, instead of repeating
            // the same words as if nothing had happened.
            guard !typed.isEmpty else {
                asked = text + "\n\n" + LWS("Type the remote’s address first.")
                continue
            }
            let url = typed
            let view = await offMain { () -> Result<RemoteShown, NewRepoFailure> in
                do { return .success(try gitRemoteView(url: url)) } catch let f as NewRepoFailure { return .failure(f) } catch {
                    return .failure(.Git(failure: .Failed(message: error.localizedDescription)))
                }
            }
            switch view {
            case let .success(shown):
                DebugBridge.log("remote url shown host=\(shown.host)")
                return (url, shown)
            case let .failure(failure):
                DebugBridge.log("remote url refused")
                await tell(LWS("Leyline cannot use this address"), WorkspaceCreation.text(failure), in: window)
            }
        }
    }

    /// The address without a user name or token, its host in large type,
    /// and what follows from it; the person confirms (ADR 0030, section 2).
    /// Cancel is the default, as for a host key.
    static func confirmServer(_ shown: RemoteShown, title: String, text: String, confirm: String, in window: NSWindow?) async -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        let host = NSTextField(labelWithString: shown.port.map { "\(D(shown.host)):\($0)" } ?? D(shown.host))
        host.font = .systemFont(ofSize: 22, weight: .semibold)
        host.setAccessibilityLabel(LWSf("Host %@", D(shown.host)))
        host.setAccessibilityIdentifier("remote.host")
        let address = NSTextField(labelWithString: D(shown.shown))
        address.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        address.isSelectable = true
        address.lineBreakMode = .byCharWrapping
        address.maximumNumberOfLines = 3
        address.preferredMaxLayoutWidth = 320
        address.setAccessibilityIdentifier("remote.shown")
        let stack = NSStackView(views: [host, address])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.setFrameSize(NSSize(width: 320, height: stack.fittingSize.height))
        alert.accessoryView = stack
        alert.addButton(withTitle: LWS("Cancel")).keyEquivalent = "\u{1b}"
        let go = alert.addButton(withTitle: confirm)
        go.keyEquivalent = ""
        return Alerts.index(await Alerts.run(alert, in: window)) == 1
    }

    // MARK: Words

    /// What the person reads for a failure.
    static func text(_ failure: NewRepoFailure) -> String {
        switch failure {
        case let .Git(failure): GitText.failure(failure)
        case .AlreadyRepository: LWS("The folder is a git repository already.")
        case let .NotEmpty(name): LWSf("“%@” is there already, or is not a name a new folder may have. Choose another name.", D(name))
        case .EmptyRemote: LWS("The remote has no branch yet, so there is nothing to clone. Make a new repository on this computer and add this remote to it.")
        case .NoDefaultBranch: LWS("The remote did not name a default branch that Leyline can use.")
        case let .RemoteExists(key): LWSf("This repository has a remote already (%@). Leyline adds one and never changes it.", D(key))
        case let .Refused(problem, path, other): refusal(problem, path: path, other: other)
        case .PasswordInUrl: LWS("The URL holds a password after the user name. Leyline never takes a password from a URL: remove it and type the URL again.")
        }
    }

    /// What the check of a clone found, and where (ADR 0030, section 3),
    /// with what to change on the server.
    static func refusal(_ problem: CloneProblemKind, path: String, other: String?) -> String {
        let p = D(path)
        switch problem {
        case .symbolicLink: return LWSf("“%@” is a symbolic link. Leyline does not write links from a remote; replace it with a file in the repository.", p)
        case .submodule: return LWSf("“%@” is a submodule. Leyline does not clone submodules; remove it from the repository.", p)
        case .submoduleFile: return LWSf("“%@” defines submodules. Leyline does not clone them; remove the file from the repository.", p)
        case .gitName: return LWSf("“%@” has a part named .git, which git keeps for itself.", p)
        case .notAFile: return LWSf("“%@” is not a regular file.", p)
        case .unsafeName: return LWSf("“%@” has a name that Leyline does not write to disk: absolute, with “..”, a backslash or a control character.", p)
        case .pathTooLong: return LWSf("The path “%@” is longer than Leyline reads.", p)
        case .sameName: return LWSf("“%1$@” and “%2$@” differ only in upper and lower case or accents, so they would be one file on this Mac.", p, D(other ?? ""))
        case .changedOnDisk: return LWSf("After the checkout, “%@” on disk differs from the repository: two of its names are one file on this Mac. Rename one of them in the repository.", p)
        case .tooLarge: return LWSf("“%@” is larger than Leyline reads in a workspace.", p)
        case .tooManyFiles: return LWS("The repository has more files than Leyline reads in a workspace.")
        case .tooLargeInAll: return LWS("The repository’s files are larger in all than Leyline reads in a workspace.")
        case .noWorkspaceFile: return LWS("The repository has no leyline.yml at its top, so it is not a Leyline workspace.")
        case .notAWorkspace: return LWSf("“%@” is not a workspace file that passes its checks.", p)
        }
    }
}

/// The wait of a step that needs the git program: Settings opens on the Git
/// pane, and the step goes on when the person closes the window. One wait
/// at a time: a second request ends the first, which then stops.
@MainActor
final class GitSettingsWait {
    private static var current: GitSettingsWait?
    private var continuation: CheckedContinuation<Void, Never>?
    private var token: NSObjectProtocol?
    private var superseded = false

    /// The paths of the program that the person chose, or `nil` when they
    /// closed Settings without one, or asked for the step again.
    static func choose() async -> GitPaths? {
        let wait = GitSettingsWait()
        current?.superseded = true
        current?.finish()
        current = wait
        defer { if current === wait { current = nil } }
        let controller = SettingsWindowController.shared
        let app = NSApp.delegate as? AppDelegate
        controller.show(current: app?.main?.currentWorkspace, pane: .git)
        guard let settings = controller.window else { return nil }
        DebugBridge.log("git program asked in settings")
        await wait.waitForClose(of: settings)
        guard !wait.superseded else { return nil }
        let paths = GitPlace.paths()
        DebugBridge.log("git program settings closed chosen=\(paths != nil)")
        if paths != nil, let window = app?.main?.window { window.makeKeyAndOrderFront(nil) }
        return paths
    }

    private func waitForClose(of window: NSWindow) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            self.continuation = continuation
            token = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.finish() }
            }
        }
    }

    private func finish() {
        if let token { NotificationCenter.default.removeObserver(token) }
        token = nil
        let waiting = continuation
        continuation = nil
        waiting?.resume()
    }
}
