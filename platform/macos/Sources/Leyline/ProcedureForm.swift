import AppKit
import LeylineFFI
import LeylineKit
import Observation
import SwiftUI

// The form of a procedure's front matter (issue #98): title, effect, owner,
// and what it applies to, picked from the workspace's resources and
// platforms. Other fields of the front matter stay as they are; the core
// changes the file by a minimal edit (ADR 0023). The text after the front
// matter is edited in the note editor, not here.

private func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

/// What the form holds, and what it can choose from.
@MainActor
@Observable
final class ProcedureFormModel {
    /// A resource that the procedure can name.
    struct ResourceChoice: Identifiable, Hashable {
        let id: String
        let name: String
        /// The space folder it is in.
        let space: String
        /// The space's name, shown for a shared procedure.
        let spaceName: String
    }

    /// A space the new procedure can go to; `folder` is nil for the shared
    /// procedures.
    struct SpaceChoice: Hashable {
        let folder: String?
        let name: String
    }

    /// `nil` for a new procedure, or the file and the version it was read at.
    let path: String?
    var version: String?
    /// For a new procedure: where it goes.
    let spaces: [SpaceChoice]
    var space: String? {
        didSet { if path == nil { dropOtherSpaces() } }
    }
    var title: String
    /// What the person says it does. A new procedure has none until they
    /// choose: Leyline does not assume that it only reads.
    var effect: Effect?
    var owner: String
    var platforms: Set<String>
    var resources: Set<String>
    /// Every resource with an id, and every platform, in the workspace.
    let allResources: [ResourceChoice]
    let allPlatforms: [String]
    /// The form as it was read, so that untouched text is sent back as it
    /// was, and the order of lists is kept.
    let read: ProcedureForm?
    var saving = false
    /// Errors that the check found in the result.
    var problems: [Problem] = []
    /// A line above the fields, such as after the file was read again.
    var notice: String?

    init(workspace: LoadedWorkspace, path: String?, version: String?, form: ProcedureForm, space: String?) {
        self.path = path
        self.version = version
        self.read = path == nil ? nil : form
        title = form.title
        effect = path == nil ? nil : form.effect
        owner = form.owner
        platforms = Set(form.platforms)
        resources = Set(form.resources)
        var spaces = workspace.tree.spaces.map { SpaceChoice(folder: $0.folder, name: D($0.name)) }
        spaces.append(SpaceChoice(folder: nil, name: LP("Shared by every space")))
        self.spaces = spaces
        self.space = space
        var resources: [ResourceChoice] = []
        var platforms = Set(form.platforms)
        for s in workspace.tree.spaces {
            for r in ResourceTree.all(s) {
                if let p = r.platform, !p.isEmpty { platforms.insert(p) }
                guard let id = r.id else { continue }
                resources.append(ResourceChoice(id: id, name: D(r.name), space: s.folder, spaceName: D(s.name)))
            }
        }
        allResources = resources.sorted { ($0.name, $0.spaceName) < ($1.name, $1.spaceName) }
        allPlatforms = platforms.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The resources that this procedure may name: a space's own, or every
    /// one for a shared procedure (data model, Procedures).
    var resourceChoices: [ResourceChoice] {
        let shown = space.map { s in allResources.filter { $0.space == s } } ?? allResources
        // A resource the file names that is not among them stays visible,
        // so that it can be removed.
        let missing = resources.subtracting(shown.map(\.id)).sorted().map {
            ResourceChoice(id: $0, name: Lf("%@ (missing)", D($0)), space: "", spaceName: "")
        }
        return shown + missing
    }

    /// Whether the procedure is shared, so resources show their space.
    var isShared: Bool { space == nil }

    var canSave: Bool { !saving && !trim(title).isEmpty && !trim(owner).isEmpty && effect != nil }

    /// Why a procedure without an effect cannot be saved, under the Effect
    /// pop-up.
    var effectReason: String? {
        guard effect == nil else { return nil }
        return path == nil ? LP("Choose an effect to create it. Leyline does not assume one.")
            : LP("Choose an effect to save it. Leyline does not assume one.")
    }

    /// The note under the resources: platforms are mentioned only when there
    /// are some to choose.
    var resourcesNote: String {
        if isShared { return LP("A shared procedure can name resources of any space.") }
        return allPlatforms.isEmpty ? LP("A procedure of a space can name only that space’s resources.")
            : LP("A procedure of a space can name only that space’s resources. It also applies to every resource of the platforms above.")
    }

    /// The form to save: the lists in the order they were read, new items
    /// after, and text the person did not change as it was read.
    var form: ProcedureForm {
        func ordered(_ chosen: Set<String>, _ before: [String], _ all: [String]) -> [String] {
            before.filter(chosen.contains) + all.filter { chosen.contains($0) && !before.contains($0) }
                + chosen.subtracting(before).subtracting(all).sorted()
        }
        let title = trim(self.title)
        let owner = trim(self.owner)
        return ProcedureForm(
            title: read.map { title == trim($0.title) ? $0.title : title } ?? title,
            // `canSave` keeps a form without a choice from being saved; if
            // one ever were, it would claim more rather than less.
            effect: effect ?? .destructive,
            owner: read.map { owner == trim($0.owner) ? $0.owner : owner } ?? owner,
            platforms: ordered(platforms, read?.platforms ?? [], allPlatforms),
            resources: ordered(resources, read?.resources ?? [], allResources.map(\.id))
        )
    }

    /// A new procedure in a space names only that space's resources.
    private func dropOtherSpaces() {
        guard let space else { return }
        let own = Set(allResources.filter { $0.space == space }.map(\.id))
        resources = resources.intersection(own)
    }
}

/// The form as a sheet's content.
struct ProcedureFormView: View {
    @Bindable var model: ProcedureFormModel
    /// A macOS sheet shows no window title, so the form says what it is for.
    let title: String
    let cancel: () -> Void
    let save: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("procedure.heading")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding([.horizontal, .top], 20)
            Form {
                if let notice = model.notice {
                    Text(notice).foregroundStyle(.secondary).accessibilityIdentifier("procedure.notice")
                }
                if !model.problems.isEmpty {
                    Section {
                        ForEach(Array(model.problems.enumerated()), id: \.offset) { _, p in
                            ProblemRow(problem: p, showFile: false)
                        }
                    }
                    .accessibilityIdentifier("procedure.problems")
                }
                Section {
                    if model.path == nil {
                        Picker(LP("Space"), selection: $model.space) {
                            ForEach(model.spaces, id: \.self) { s in Text(s.name).tag(s.folder) }
                        }
                        .accessibilityIdentifier("procedure.space")
                    }
                    TextField(LP("Title"), text: $model.title, prompt: Text(LP("What the procedure does")))
                        .accessibilityIdentifier("procedure.title")
                    VStack(alignment: .leading, spacing: 4) {
                        Picker(LP("Effect"), selection: $model.effect) {
                            if model.effect == nil { Text(LP("Choose an Effect")).tag(Effect?.none) }
                            ForEach([Effect.read, .change, .destructive], id: \.self) { e in Text(Format.effect(e)).tag(Effect?.some(e)) }
                        }
                        .accessibilityIdentifier("procedure.effect")
                        if let reason = model.effectReason {
                            Text(reason).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("procedure.effectReason")
                        }
                    }
                    TextField(LP("Owner"), text: $model.owner, prompt: Text(LP("Who looks after it, such as a team")))
                        .accessibilityIdentifier("procedure.owner")
                } footer: {
                    Text(LP("The effect only describes the procedure. It never grants access, and Leyline does not run it."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section(LP("Applies to platforms")) {
                    if model.allPlatforms.isEmpty {
                        Text(LP("No resource in this workspace has a platform.")).foregroundStyle(.secondary)
                    }
                    ForEach(model.allPlatforms, id: \.self) { p in
                        Toggle(D(p), isOn: member(p, of: \.platforms))
                            .toggleStyle(.checkbox)
                            .accessibilityIdentifier("procedure.platform.\(p)")
                    }
                }
                Section {
                    let choices = model.resourceChoices
                    if choices.isEmpty {
                        Text(LP("This space has no resource with an id yet.")).foregroundStyle(.secondary)
                    }
                    ForEach(choices) { r in
                        Toggle(model.isShared && !r.spaceName.isEmpty ? "\(r.name) · \(r.spaceName)" : r.name,
                               isOn: member(r.id, of: \.resources))
                            .toggleStyle(.checkbox)
                            .accessibilityIdentifier("procedure.resource.\(r.id)")
                    }
                } header: {
                    Text(LP("Applies to resources"))
                } footer: {
                    Text(model.resourcesNote).font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            // Every field looks like one that can be typed in, as in the
            // forms of spaces and resources (HIG, Text fields).
            .textFieldStyle(.roundedBorder)
            // One background for the heading and the form.
            .scrollContentBackground(.hidden)
            .disabled(model.saving)
            Divider()
            HStack {
                if model.saving { ProgressView().controlSize(.small) }
                Spacer()
                Button(LP("Cancel"), action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("procedure.cancel")
                Button(model.path == nil ? LP("Create") : LP("Save"), action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canSave)
                    .accessibilityIdentifier("procedure.save")
            }
            .padding(12)
        }
        .frame(minWidth: 460, minHeight: 300)
    }

    private func member(_ item: String, of key: ReferenceWritableKeyPath<ProcedureFormModel, Set<String>>) -> Binding<Bool> {
        Binding(
            get: { model[keyPath: key].contains(item) },
            set: { on in
                if on { model[keyPath: key].insert(item) } else { model[keyPath: key].remove(item) }
            }
        )
    }
}

/// Shows the form as a sheet of the main window and waits until it ends.
/// HIG, Sheets: a short, focused task that belongs to its window, with
/// Cancel and Escape to leave and the default button for Return.
@MainActor
final class ProcedureSheet {
    /// The open sheet, for the Debug bridge.
    static var current: ProcedureSheet?

    let model: ProcedureFormModel
    let window: NSWindow
    private var done: CheckedContinuation<Void, Never>?
    /// Saves the form; returns whether the sheet can close.
    var onSave: (ProcedureSheet) async -> Bool = { _ in true }

    init(model: ProcedureFormModel, title: String) {
        self.model = model
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 560), styleMask: [.titled, .resizable],
                          backing: .buffered, defer: false)
        window.title = title
        window.identifier = NSUserInterfaceItemIdentifier("procedure.sheet")
        // Swift holds the window; a window released on close as well was
        // freed twice (GitSheet).
        window.isReleasedWhenClosed = false
    }

    /// Shows the sheet on `parent` and returns when it closes.
    func run(on parent: NSWindow?) async {
        let host = NSHostingController(rootView: ProcedureFormView(model: model, title: window.title, cancel: { [weak self] in self?.close() }) { [weak self] in
            guard let self else { return }
            Task { await self.save() }
        })
        host.sizingOptions = []
        window.contentViewController = host
        // HIG, Sheets: a size that keeps the window's context. A sheet taller
        // than its window hangs below it, so the form scrolls instead.
        let height = parent.map { max(300, min(560, $0.contentLayoutRect.height - 40)) } ?? 560
        window.setContentSize(NSSize(width: 500, height: height))
        Self.current = self
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            self.done = done
            if let parent {
                parent.beginSheet(window)
            } else {
                window.center()
                AppActivation.show(window)
            }
            DebugBridge.log("procedure sheet shown path=\(model.path.debugDescription)")
        }
    }

    func save() async {
        guard model.canSave else { return }
        if await onSave(self) { close() }
    }

    func close() {
        guard let done else { return }
        self.done = nil
        if Self.current === self { Self.current = nil }
        if let parent = window.sheetParent { parent.endSheet(window) } else { window.close() }
        done.resume()
    }

    /// An alert on the sheet, with only OK.
    func tell(_ title: String, _ info: String) async {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.addButton(withTitle: LP("OK"))
        _ = await Alerts.run(alert, in: window)
    }
}
