import AppKit
import Darwin
import LeylineFFI
import LeylineKit

/// Making a workspace in the app (issue #70): File › New Workspace… asks for
/// a place and a name in a save panel, and a folder without `leyline.yml`
/// that a person opens gets an offer to become one. The core writes the
/// workspace file (`createWorkspace`) and never overwrites one; the shell
/// only asks and opens the result.
@MainActor
enum NewWorkspace {
    #if DEBUG
    /// The open New Workspace panel, which the Debug bridge can answer.
    static weak var panel: NSSavePanel?
    /// The Debug bridge's answer to the panel. AppKit refuses `ok(_:)` from
    /// code, so the bridge checks the name with `taken(_:)`, sets this and
    /// ends the sheet.
    static var debugChoice: URL?
    #endif

    /// Asks where the new workspace's folder or file goes and what it is
    /// called. The folder's or file's name is the workspace's name.
    static func choose(in window: NSWindow?, kind: NewWorkspaceKind = .repository, name: String? = nil) async -> URL? {
        let panel = NSSavePanel()
        panel.title = L("New Workspace")
        switch kind {
        case .repository, .place:
            panel.message = LWS("Leyline makes a folder with this name, with the workspace file leyline.yml in it, and keeps the history of its changes.")
            panel.prompt = L("Create")
        case .file:
            panel.message = LWS("Leyline makes a .leyline file with this name, with the workspace file leyline.yml in it.")
            panel.prompt = L("Create")
            panel.allowedContentTypes = [FilePlace.contentType]
        }
        panel.nameFieldLabel = L("Name:")
        panel.nameFieldStringValue = name ?? (kind == .file ? LWS("Untitled Workspace.leyline") : L("Untitled Workspace"))
        panel.canCreateDirectories = true
        panel.showsTagField = false
        // Not Documents, which iCloud may sync (ADR 0033, section 9).
        try? LeylineFolder.make(LeylineFolder.url)
        panel.directoryURL = LeylineFolder.url
        let check = PanelCheck()
        panel.delegate = check
        #if DEBUG
        self.panel = panel
        DebugBridge.log("new workspace panel shown")
        #endif
        let response: NSApplication.ModalResponse
        if let window { response = await panel.beginSheetModal(for: window) } else { response = panel.runModal() }
        withExtendedLifetime(check) {}
        guard response == .OK else { return nil }
        #if DEBUG
        if let choice = debugChoice {
            debugChoice = nil
            return choice
        }
        #endif
        return panel.url
    }

    /// Why the panel refuses `url`: a file or folder is there already, and
    /// Leyline never replaces one. `nil` if the name is free.
    nonisolated static func taken(_ url: URL) -> NSError? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return NSError(domain: NSCocoaErrorDomain, code: NSFileWriteFileExistsError, userInfo: [
            NSLocalizedDescriptionKey: Lf("“%@” is here already", url.lastPathComponent),
            NSLocalizedRecoverySuggestionErrorKey: L("Choose another name. To make a workspace of a folder that is there already, open it with Open Workspace…"),
        ])
    }

    /// Refuses a taken name before the panel closes.
    private final class PanelCheck: NSObject, NSOpenSavePanelDelegate {
        func panel(_ sender: Any, validate url: URL) throws {
            if let error = NewWorkspace.taken(url) { throw error }
        }
    }

    /// The name that a folder's name gives, or `fallback` when it is only
    /// spaces.
    static func name(_ text: String, fallback: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    /// Writes `leyline.yml` through the core, off the main thread: in a new
    /// folder `newFolder` inside `parent`, or in `parent` itself. Gives the
    /// workspace's folder, or what to tell the person.
    static func create(in parent: URL, newFolder: String?, name: String) async -> Result<URL, CreateFailure> {
        let path = parent.standardizedFileURL.path
        return await Task.detached(priority: .userInitiated) {
            do {
                let created = try createWorkspace(path: path, newFolder: newFolder, name: name, limits: defaultLimits())
                return .success(URL(fileURLWithPath: created.path, isDirectory: true))
            } catch let error as ObjectWriteError {
                return .failure(CreateFailure(error: error, folder: newFolder ?? parent.lastPathComponent, newFolder: newFolder != nil))
            } catch {
                return .failure(CreateFailure(error: .Other(message: error.localizedDescription), folder: newFolder ?? parent.lastPathComponent, newFolder: newFolder != nil))
            }
        }.value
    }

    /// Why a workspace was not made.
    struct CreateFailure: Error {
        let error: ObjectWriteError
        /// The folder's name, as the person sees it.
        let folder: String
        let newFolder: Bool

        var message: String {
            switch error {
            case let .Conflict(kind, _, other, _, _, _):
                if kind == .similarName, let other {
                    return Lf("The folder has “%@”, which differs only in case or accents. Leyline does not add a second one.", SafeText.line(other))
                }
                return newFolder
                    ? Lf("A file or folder named “%@” is there already. Nothing was changed.", SafeText.line(folder))
                    : Lf("“%@” has a leyline.yml already, so it is a workspace. Nothing was changed. Open it with Open Workspace…", SafeText.line(folder))
            case let .Invalid(problems):
                let first = problems.first.map(\.displayText) ?? ""
                return L("The workspace file would not pass its checks.") + (first.isEmpty ? "" : " " + first)
            case let .NotAnObject(reason) where reason == .badPath:
                return L("The name cannot be a folder’s name.")
            default:
                return ObjectText.reason(error)
            }
        }
    }
}

/// The example workspace's copy (issue #72). The example inside the app
/// bundle is never opened: an edit would write into the bundle, break its
/// signature and be lost with the next update. The first Open Example
/// copies it to “Leyline Example” in Documents and opens the copy; later
/// ones open that copy. A folder of that name that is not the copy, because
/// its `leyline.yml` has another id or none, is never touched: the copy
/// then goes to “Leyline Example 2”, and so on.
enum ExampleCopy {
    /// The copy's folder name. Not translated, so that a change of the
    /// language still finds the same copy.
    static let folderName = "Leyline Example"
    static let maxCopies = 20

    /// Where the copy goes: the person's Documents. A GUI loop gives its own
    /// folder with `--example-folder`, or gets one in `.build/ui`, so a test
    /// never writes in the person's Documents.
    @MainActor static var documents: URL {
        #if DEBUG
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--example-folder"), i + 1 < args.count {
            return URL(fileURLWithPath: args[i + 1], isDirectory: true)
        }
        if UITestLaunch.isActive, let folder = DebugBridge.uiFolder {
            return URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent("documents", isDirectory: true)
        }
        #endif
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Documents", isDirectory: true)
    }

    /// Whether `url` is inside the app bundle, where nothing is written.
    static func inBundle(_ url: URL) -> Bool {
        let bundle = Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        return path == bundle || path.hasPrefix(bundle + "/")
    }

    enum Outcome: Sendable {
        case opened(URL)
        case copied(URL)
    }

    /// Finds the copy, or makes it. Reads and copies files: off the main
    /// thread only.
    nonisolated static func prepare(example: URL, in documents: URL) -> Result<Outcome, OpenFailure> {
        let manager = FileManager.default
        func fail(_ message: String) -> Result<Outcome, OpenFailure> {
            .failure(OpenFailure(url: example, message: message))
        }
        guard let exampleID = id(of: example) else {
            return fail(L("The example inside the app could not be read."))
        }
        do {
            try manager.createDirectory(at: documents, withIntermediateDirectories: true)
        } catch {
            return fail(error.localizedDescription)
        }
        for n in 1 ... maxCopies {
            let name = n == 1 ? folderName : "\(folderName) \(n)"
            let target = documents.appendingPathComponent(name, isDirectory: true)
            var info = stat()
            if lstat(target.path, &info) == 0 {
                // Only a folder whose workspace id is the example's is the copy.
                if (info.st_mode & S_IFMT) == S_IFDIR, id(of: target) == exampleID { return .success(.opened(target)) }
                continue
            }
            switch copy(example, to: target) {
            case .success: return .success(.copied(target))
            case .taken: continue
            case let .failed(message): return fail(message)
            }
        }
        return fail(Lf("Documents has too many folders named “%@” that are not the example’s copy. Move or rename some of them.", folderName))
    }

    /// The workspace id in `folder`'s `leyline.yml`, as the core reads it,
    /// or nil without one.
    nonisolated static func id(of folder: URL) -> String? {
        var info = stat()
        guard lstat(folder.appendingPathComponent("leyline.yml").path, &info) == 0 else { return nil }
        return (try? openWorkspace(path: folder.path, limits: defaultLimits()))?.info().id
    }

    private enum CopyResult { case success, taken, failed(String) }

    /// Copies the example next to `target` under a hidden name, then renames
    /// it into place in one step that refuses to replace anything, so a half
    /// copy never has the copy's name and nothing is overwritten.
    private nonisolated static func copy(_ example: URL, to target: URL) -> CopyResult {
        let manager = FileManager.default
        let temp = target.deletingLastPathComponent()
            .appendingPathComponent(".\(target.lastPathComponent).\(UUID().uuidString).partial", isDirectory: true)
        do {
            try manager.copyItem(at: example, to: temp)
            // The bundle's files may be read-only; the copy is for editing.
            if let walk = manager.enumerator(at: temp, includingPropertiesForKeys: nil) {
                for case let url as URL in walk { makeWritable(url) }
            }
            makeWritable(temp)
        } catch {
            try? manager.removeItem(at: temp)
            return .failed(error.localizedDescription)
        }
        if renamex_np(temp.path, target.path, UInt32(RENAME_EXCL)) == 0 { return .success }
        let code = errno
        try? manager.removeItem(at: temp)
        if code == EEXIST { return .taken }
        return .failed(String(cString: strerror(code)))
    }

    private nonisolated static func makeWritable(_ url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return }
        _ = chmod(url.path, info.st_mode & 0o7777 | S_IWUSR)
    }
}

#if DEBUG
/// The Debug bridge's commands for making workspaces (ui.sh new-workspace…).
@MainActor
enum WorkspaceDebug {
    static func handle(_ action: String, _ info: [String: String], request id: String) -> Bool {
        switch action {
        case "new-workspace":
            NSApp.sendAction(#selector(AppDelegate.newWorkspace(_:)), to: nil, from: nil)
            DebugBridge.log("new workspace asked", request: id)
        case "new-workspace-choose":
            // Answers the open panel as a person would: a folder and a name,
            // then Create. The folder must be one that GUI loops may use.
            guard let panel = NewWorkspace.panel, panel.isVisible else {
                DebugBridge.log("error no New Workspace panel", request: id)
                return true
            }
            let folder = info["folder"] ?? ""
            guard allowed(folder) else {
                DebugBridge.log("error the folder must be under .build/ui or $TMPDIR/leyline-ui-<name>", request: id)
                return true
            }
            let choice = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(info["name"] ?? "")
            // The panel's own check, which keeps the panel open.
            if NewWorkspace.taken(choice) != nil {
                DebugBridge.log("new workspace name taken", request: id)
                return true
            }
            NewWorkspace.debugChoice = choice
            if let parent = panel.sheetParent { parent.endSheet(panel, returnCode: .OK) } else { NSApp.stopModal(withCode: .OK) }
            DebugBridge.log("new workspace panel answered", request: id)
        case "first-device-set", "first-device-connect":
            // Fills Add Your First Device as a person would: value and
            // value2 are the name and address, or the way to connect.
            guard let sheet = FirstDeviceSheet.shown else {
                DebugBridge.log("error no first device sheet", request: id)
                return true
            }
            if action == "first-device-set" {
                sheet.nameField.stringValue = info["value"] ?? ""
                sheet.addressField.stringValue = info["value2"] ?? ""
            } else {
                let names = ["ssh", "web", "rdp", "none"]
                guard let n = names.firstIndex(of: info["value"] ?? "") else {
                    DebugBridge.log("error value is ssh, web, rdp or none", request: id)
                    return true
                }
                sheet.connect.selectItem(at: n)
            }
            sheet.changed()
            DebugBridge.log("first device filled connect=\(sheet.input.connect.map { "\($0)" } ?? "none")", request: id)
        case "new-workspace-cancel":
            guard let panel = NewWorkspace.panel, panel.isVisible else {
                DebugBridge.log("error no New Workspace panel", request: id)
                return true
            }
            NewWorkspace.debugChoice = nil
            if let parent = panel.sheetParent { parent.endSheet(panel, returnCode: .cancel) } else { NSApp.stopModal(withCode: .cancel) }
            DebugBridge.log("new workspace panel cancelled", request: id)
        case "workspace-command":
            // File › Rename Workspace…, Make It a Git Repository…, Add
            // Remote… and Remove Workspace…, for the workspace in front.
            let selectors: [String: Selector] = [
                "rename": #selector(AppDelegate.renameWorkspaceCommand(_:)),
                "remove": #selector(AppDelegate.removeWorkspaceCommand(_:)),
                "make-git": #selector(AppDelegate.makeGitRepositoryCommand(_:)),
                "add-remote": #selector(AppDelegate.addGitServerCommand(_:)),
            ]
            if info["value"] == "join", let delegate = NSApp.delegate as? AppDelegate {
                delegate.joinTeam(nil)
                DebugBridge.log("workspace command join enabled=true", request: id)
                return true
            }
            guard let selector = selectors[info["value"] ?? ""], let delegate = NSApp.delegate as? AppDelegate else {
                DebugBridge.log("error value is rename, remove, make-git or add-remote", request: id)
                return true
            }
            let enabled = delegate.validateWorkspaceCommand(selector) ?? false
            if enabled { NSApp.sendAction(selector, to: delegate, from: nil) }
            DebugBridge.log("workspace command \(info["value"] ?? "") enabled=\(enabled)", request: id)
        case "open-example":
            NSApp.sendAction(#selector(AppDelegate.openExampleWorkspace(_:)), to: nil, from: nil)
            DebugBridge.log("open example asked", request: id)
        case "open-folder":
            let folder = info["folder"] ?? ""
            guard allowed(folder), let delegate = NSApp.delegate as? AppDelegate else {
                DebugBridge.log("error the folder must be under .build/ui or $TMPDIR/leyline-ui-<name>", request: id)
                return true
            }
            DebugBridge.log("open folder asked", request: id)
            Task { await delegate.open(URL(fileURLWithPath: folder, isDirectory: true), offerGit: true) }
        default:
            return false
        }
        return true
    }

    /// A folder under this checkout's `.build/ui`, or a `leyline-ui-` folder
    /// in the temporary folder, as the launch guard allows (ADR 0027).
    private static func allowed(_ path: String) -> Bool {
        guard path.hasPrefix("/") else { return false }
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        var roots: [String] = []
        if let ui = DebugBridge.uiFolder { roots.append(URL(fileURLWithPath: ui).resolvingSymlinksInPath().standardizedFileURL.path) }
        let temp = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().standardizedFileURL.path
        if real.hasPrefix(temp + "/leyline-ui-") { return true }
        return roots.contains { real == $0 || real.hasPrefix($0 + "/") }
    }
}
#endif
