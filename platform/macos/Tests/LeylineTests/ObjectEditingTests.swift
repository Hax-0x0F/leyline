import AppKit
import Foundation
import LeylineFFI
import LeylineKit
import Testing
@testable import Leyline

// Editing spaces and resources in their tab (ADR 0023), on copies of the
// example workspace. In the serialized suite of the note editing tests:
// both answer alerts through `Alerts.answer`, which is shared.
extension NoteEditingTests {
    static let switchFile = "spaces/lab/resources/switch01.yml"

    private func openObject(_ object: ObjectFormModel.Kind, prepare: (URL) throws -> Void = { _ in })
        async throws -> (URL, LoadedWorkspace, ObjectTabController) {
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: example, to: dir)
        try prepare(dir)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir) else { throw CocoaError(.fileReadUnknown) }
        let tab = ObjectTabController(object: object, workspaceID: workspace.id, reading: NSViewController(nibName: nil, bundle: nil))
        tab.reading.view = NSView()
        _ = tab.view
        return (dir, workspace, tab)
    }

    private func closeObject(_ dir: URL, _ workspace: LoadedWorkspace) {
        Alerts.answer = nil
        WorkspaceStore.shared.close(workspace.id)
        try? FileManager.default.removeItem(at: dir)
    }

    private func text(_ dir: URL, _ file: String = Self.switchFile) -> String {
        (try? String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8)) ?? ""
    }

    @Test func aChangedFieldIsSavedAsOneChangedLine() async throws {
        let (dir, workspace, tab) = try await openObject(.resource(file: Self.switchFile))
        defer { closeObject(dir, workspace) }
        let before = text(dir)
        #expect(await tab.beginEditing())
        #expect(!tab.isDirty)
        tab.model?.address = "192.0.2.12"
        #expect(tab.isDirty)
        #expect(await tab.save() == .saved)
        #expect(!tab.editing)
        let after = text(dir)
        let changed = zip(before.split(separator: "\n"), after.split(separator: "\n")).filter { $0 != $1 }
        #expect(changed.count == 1)
        #expect(after.contains("address: 192.0.2.12"))
        // The workspace read again replaced the open one.
        #expect(WorkspaceStore.shared.workspace(workspace.id)?.resourceNode(Self.switchFile)?.address == "192.0.2.12")
    }

    /// The form trims what is typed. A value written by hand with outer
    /// spaces is not a change when the form opens, and a save of another
    /// field leaves it as it is.
    @Test func aHandQuotedValueWithOuterSpacesIsNotAChange() async throws {
        let (dir, workspace, tab) = try await openObject(.resource(file: Self.switchFile)) { dir in
            let url = dir.appendingPathComponent(Self.switchFile)
            let text = try String(contentsOf: url, encoding: .utf8)
                .replacingOccurrences(of: "platform: swos", with: "platform: swos\nmodel: \" CSS610 \"")
                .replacingOccurrences(of: "name: switch01", with: "name: ' switch01'")
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        defer { closeObject(dir, workspace) }
        let before = text(dir)
        #expect(await tab.beginEditing())
        #expect(!tab.isDirty)
        tab.model?.address = "192.0.2.14"
        #expect(await tab.save() == .saved)
        #expect(text(dir) == before.replacingOccurrences(of: "192.0.2.2", with: "192.0.2.14"))
    }

    @Test func anAccessEntryIsAddedAndRemoved() async throws {
        let (dir, workspace, tab) = try await openObject(.resource(file: Self.switchFile))
        defer { closeObject(dir, workspace) }
        #expect(await tab.beginEditing())
        var ssh = AccessRow(new: .ssh)
        ssh.portText = "2222"
        ssh.login = .personal(slot: "admin", method: .key)
        tab.model?.access.append(ssh)
        #expect(await tab.save() == .saved)
        #expect(text(dir).contains("port: 2222"))
        #expect(await tab.beginEditing())
        #expect(tab.model?.access.map(\.entryID) == ["panel", "ssh"])
        tab.model?.access.removeLast()
        #expect(await tab.save() == .saved)
        #expect(!text(dir).contains("2222"))
    }

    @Test func aPortThatIsNotANumberIsNotSent() async throws {
        let (dir, workspace, tab) = try await openObject(.resource(file: Self.switchFile))
        defer { closeObject(dir, workspace) }
        #expect(await tab.beginEditing())
        tab.model?.access[0].portText = "eighty"
        var asked = 0
        Alerts.answer = { _ in asked += 1; return 0 }
        var wrote = false
        tab.writer = { _, _, _, _, _ in wrote = true; return .failed(.Other(message: "unused")) }
        #expect(await tab.save() == .notSaved)
        #expect(asked == 1)
        #expect(!wrote)
        #expect(tab.model?.portProblems == ["/access/0/port"])
    }

    @Test func invalidValuesArePlacedAtTheirField() async throws {
        let (dir, workspace, tab) = try await openObject(.resource(file: Self.switchFile))
        defer { closeObject(dir, workspace) }
        let before = text(dir)
        #expect(await tab.beginEditing())
        // A web entry without a URL does not pass the checks.
        tab.model?.access[0].url = ""
        #expect(await tab.save() == .notSaved)
        #expect(tab.editing)
        // The core names the entry that misses its URL; the form shows it
        // at the top of that entry's section.
        #expect(!(tab.model?.problems(at: "/access/0").isEmpty ?? true))
        #expect(tab.model?.unplacedProblems.isEmpty == true)
        #expect(text(dir) == before)
    }

    @Test func aSuspectedSecretAsksOncePerSaveAndSavesOnlyOnChoice() async throws {
        let (dir, workspace, tab) = try await openObject(.resource(file: Self.switchFile))
        defer { closeObject(dir, workspace) }
        #expect(await tab.beginEditing())
        tab.model?.access[0].label = "admin password: Tr0ub4dor-3"
        var titles: [String] = []
        Alerts.answer = { alert in titles.append(alert.messageText); return 0 } // Keep Editing.
        #expect(await tab.save() == .notSaved)
        #expect(titles == [LO("Some fields may contain a secret")])
        #expect(tab.model?.suspected == ["/access/0/label"])
        #expect(!text(dir).contains("Tr0ub4dor-3"))
        titles = []
        Alerts.answer = { alert in titles.append(alert.messageText); return 1 } // Save Anyway.
        #expect(await tab.save() == .saved)
        #expect(titles.count == 1)
        #expect(text(dir).contains("Tr0ub4dor-3"))
    }

    @Test func aSuspectInAFieldThatTheFormDoesNotShowIsToBeFixedByHand() async throws {
        let (dir, workspace, tab) = try await openObject(.resource(file: Self.switchFile)) { dir in
            let url = dir.appendingPathComponent(Self.switchFile)
            let text = try String(contentsOf: url, encoding: .utf8) + "facts:\n  banner: \"password: Tr0ub4dor-3\"\n"
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        defer { closeObject(dir, workspace) }
        #expect(await tab.beginEditing())
        tab.model?.address = "192.0.2.12"
        var alerts: [NSAlert] = []
        Alerts.answer = { alert in alerts.append(alert); return 0 } // Keep Editing.
        #expect(await tab.save() == .notSaved)
        #expect(alerts.count == 1)
        let info = alerts.first?.informativeText ?? ""
        #expect(info.contains(LOf("%@ (not in the form), line %lld: %@", "facts › banner", Int64(1), NoteText.secret(.assignment))))
        #expect(info.contains(LOf("A field that is not in the form cannot be changed here. Fix it by hand in %@.", Self.switchFile)))
        #expect(!text(dir).contains("192.0.2.12"))
        // Save Anyway still saves the change the person made.
        Alerts.answer = { _ in 1 }
        #expect(await tab.save() == .saved)
        #expect(text(dir).contains("192.0.2.12"))
    }

    @Test func aGeneratedResourceShowsNoForm() async throws {
        let file = "spaces/lab/resources/vm02.yml"
        let (dir, workspace, tab) = try await openObject(.resource(file: file)) { dir in
            try "schema: leyline/v0\nkind: resource\nid: eeeeeeee-0000-4000-8000-0000000000f3\nname: vm02\ntype: device\nsource: {system: inventory, key: vm02}\n"
                .write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        defer { closeObject(dir, workspace) }
        var alerts: [NSAlert] = []
        Alerts.answer = { alert in alerts.append(alert); return 0 }
        #expect(!(await tab.beginEditing()))
        #expect(!tab.editing)
        let words = ObjectText.notEditable(name: "vm02", path: file, reason: .generated, generatedBy: "inventory")
        #expect(alerts.first?.messageText == words.title)
        #expect(alerts.first?.informativeText == words.info)
        // A title and one sentence; the file's path is in More › Info.
        #expect(words.info.contains("inventory"))
        #expect(alerts.first?.buttons.map(\.title) == [LO("OK"), LO("Show in Finder")])
    }

    @Test func aFileThatDoesNotPassItsChecksShowsNoForm() async throws {
        let file = "spaces/lab/resources/broken.yml"
        let (dir, workspace, tab) = try await openObject(.resource(file: file)) { dir in
            try "schema: leyline/v0\nkind: resource\nid: eeeeeeee-0000-4000-8000-0000000000f1\nname: broken\ntype: spaceship\n"
                .write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        defer { closeObject(dir, workspace) }
        var titles: [String] = []
        Alerts.answer = { alert in titles.append(alert.messageText); return 0 }
        #expect(!(await tab.beginEditing()))
        #expect(titles.first == LOf("“%@” cannot be edited here", "broken"))
    }

    @Test func aConflictReloadsAndReappliesThePersonsChanges() async throws {
        let (dir, workspace, tab) = try await openObject(.resource(file: Self.switchFile))
        defer { closeObject(dir, workspace) }
        #expect(await tab.beginEditing())
        tab.model?.address = "192.0.2.12"
        // Someone else changes the platform while the form is open.
        let url = dir.appendingPathComponent(Self.switchFile)
        try text(dir).replacingOccurrences(of: "platform: swos", with: "platform: swos-lite").write(to: url, atomically: true, encoding: .utf8)
        var titles: [String] = []
        Alerts.answer = { alert in titles.append(alert.messageText); return 0 } // Reload and Reapply My Changes.
        #expect(await tab.save() == .notSaved)
        #expect(titles.first == LOf("“%@” changed on disk", "switch01"))
        // Nothing was overwritten, and the form holds both changes.
        #expect(text(dir).contains("address: 192.0.2.2\n"))
        #expect(tab.editing)
        #expect(tab.model?.platform == "swos-lite")
        #expect(tab.model?.address == "192.0.2.12")
        #expect(tab.model?.changedPointers == ["/address"])
        #expect(tab.model?.notice != nil)
        Alerts.answer = nil
        #expect(await tab.save() == .saved)
        #expect(text(dir).contains("platform: swos-lite"))
        #expect(text(dir).contains("address: 192.0.2.12"))
    }

    @Test func aConflictCanBeDiscarded() async throws {
        let (dir, workspace, tab) = try await openObject(.resource(file: Self.switchFile))
        defer { closeObject(dir, workspace) }
        #expect(await tab.beginEditing())
        tab.model?.address = "192.0.2.12"
        let url = dir.appendingPathComponent(Self.switchFile)
        try text(dir).replacingOccurrences(of: "platform: swos", with: "platform: swos-lite").write(to: url, atomically: true, encoding: .utf8)
        Alerts.answer = { _ in 2 } // Reload and Discard My Changes.
        #expect(await tab.save() == .discarded)
        #expect(!tab.editing)
        #expect(text(dir).contains("platform: swos-lite"))
        #expect(!text(dir).contains("192.0.2.12"))
    }

    @Test func aSpaceIsEditedWithItsDefaults() async throws {
        let (dir, workspace, tab) = try await openObject(.space(folder: "lab"))
        defer { closeObject(dir, workspace) }
        #expect(await tab.beginEditing())
        tab.model?.descriptionText = "A small lab."
        var rdp = DefaultRow(new: .rdp)
        rdp.portText = "3390"
        tab.model?.defaults.append(rdp)
        #expect(await tab.save() == .saved)
        let saved = text(dir, "spaces/lab/space.yml")
        #expect(saved.contains("description: A small lab."))
        #expect(saved.contains("rdp:"))
        #expect(saved.contains("port: 3390"))
        // Hand formatting of the defaults that did not change stays.
        #expect(saved.contains("login: {account: personal, slot: admin}"))
    }

    @Test func aReadOnlyWorkspaceRefusesEditingWithItsReason() async throws {
        let (dir, workspace, tab) = try await openObject(.resource(file: Self.switchFile)) { dir in
            try "schema: leyline/v0\nkind: resource\nid: eeeeeeee-0000-4000-8000-0000000000f2\nname: future\ntype: device\nfuture-field: 1\n"
                .write(to: dir.appendingPathComponent("spaces/lab/resources/future.yml"), atomically: true, encoding: .utf8)
        }
        defer { closeObject(dir, workspace) }
        guard let refusal = workspace.writing.refusal else {
            Issue.record("a field that schema v0 does not know should open the workspace read-only")
            return
        }
        var infos: [String] = []
        Alerts.answer = { alert in infos.append(alert.informativeText); return 0 }
        #expect(!(await tab.beginEditing()))
        #expect(infos == [ObjectText.refusal(refusal)])
    }

    @Test func closingAFormWithChangesAsks() async throws {
        let (dir, workspace, tab) = try await openObject(.resource(file: Self.switchFile))
        defer { closeObject(dir, workspace) }
        let before = text(dir)
        #expect(await tab.beginEditing())
        tab.model?.address = "192.0.2.13"
        Alerts.answer = { _ in 1 } // Cancel.
        #expect(!(await tab.mayClose()))
        Alerts.answer = { _ in 2 } // Don't Save.
        #expect(await tab.mayClose())
        #expect(text(dir) == before)
    }

    private func newResourceForm(_ name: String) -> ObjectFormValue {
        .resource(ResourceForm(name: name, resourceType: .device, category: nil, platform: nil, version: nil, model: nil,
                               serial: nil, status: .active, location: nil, parent: nil, address: nil, tags: [], access: [], links: []))
    }

    /// New objects cannot be deleted in the app, so nothing is written
    /// before the first Save: Cancel and Don't Save leave no file.
    @Test func aNewResourceIsWrittenOnlyAtTheFirstSave() async throws {
        let file = "spaces/lab/resources/edge02.yml"
        let (dir, workspace, tab) = try await openObject(.resource(file: file))
        defer { closeObject(dir, workspace) }
        var created: ObjectFormModel.Kind?
        tab.onCreated = { created = $0 }
        tab.beginNew(form: newResourceForm("edge02"), space: "lab")
        #expect(tab.editing && tab.isNew && tab.isDirty)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(file).path))
        tab.model?.address = "192.0.2.60"
        #expect(await tab.save() == .saved)
        #expect(!tab.isNew)
        #expect(created == .resource(file: file))
        #expect(text(dir, file).contains("name: edge02"))
        #expect(text(dir, file).contains("address: 192.0.2.60"))
    }

    @Test func cancellingANewResourceLeavesNoFile() async throws {
        let file = "spaces/lab/resources/edge03.yml"
        let (dir, workspace, tab) = try await openObject(.resource(file: file))
        defer { closeObject(dir, workspace) }
        var gone = false
        tab.onGone = { gone = true }
        tab.beginNew(form: newResourceForm("edge03"), space: "lab")
        var titles: [String] = []
        Alerts.answer = { alert in titles.append(alert.messageText); return 1 } // Discard.
        #expect(await tab.cancel())
        #expect(titles == [LOf("Discard the new “%@”?", "edge03")])
        #expect(gone)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(file).path))
    }

    @Test func closingANewSpaceWithoutSavingLeavesNoFolder() async throws {
        let (dir, workspace, tab) = try await openObject(.space(folder: "branch"))
        defer { closeObject(dir, workspace) }
        tab.beginNew(form: .space(SpaceForm(name: "branch", description: nil, tags: [], defaults: [])), space: nil)
        Alerts.answer = { _ in 2 } // Don't Save.
        #expect(await tab.mayClose())
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("spaces/branch").path))
        // Saved, the folder and its space.yml are made at the suggested path.
        let (dir2, workspace2, tab2) = try await openObject(.space(folder: "branch"))
        defer { closeObject(dir2, workspace2) }
        tab2.beginNew(form: .space(SpaceForm(name: "branch", description: "A branch office.", tags: [], defaults: [])), space: nil)
        #expect(await tab2.save() == .saved)
        #expect(text(dir2, "spaces/branch/space.yml").contains("description: A branch office."))
    }

    /// A folder under spaces/ that holds no readable space is not adopted
    /// by a new space: the save is refused, and the alert asks for another
    /// name.
    @Test func aNewSpaceDoesNotTakeAFolderThatIsThere() async throws {
        let (dir, workspace, tab) = try await openObject(.space(folder: "branch")) { dir in
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("spaces/branch"), withIntermediateDirectories: true)
        }
        defer { closeObject(dir, workspace) }
        tab.beginNew(form: .space(SpaceForm(name: "branch", description: nil, tags: [], defaults: [])), space: nil)
        var alerts: [NSAlert] = []
        Alerts.answer = { alert in alerts.append(alert); return 0 }
        #expect(await tab.save() == .notSaved)
        #expect(tab.isNew && tab.editing)
        #expect(alerts.first?.informativeText == ObjectText.createConflict(kind: .exists, other: "branch", otherIsFolder: true))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("spaces/branch/space.yml").path))
    }

    /// Two new resources with the same name suggest the same file. Each
    /// form is open in its own sheet until its first save, and the saved
    /// file then shows in the preview tab, never in the other unsaved form.
    @Test func anUnsavedNewObjectNeverTakesTheTabOfAFile() async throws {
        let (dir, workspace, _) = try await openObject(.resource(file: Self.switchFile))
        let main = MainWindowController()
        defer {
            main.close()
            closeObject(dir, workspace)
        }
        await main.createResource(space: "lab", in: workspace)
        await main.createResource(space: "lab", in: workspace)
        try #require(main.newForms.count == 2)
        let first = main.newForms[0]
        let second = main.newForms[1]
        first.model?.name = "twin"
        second.model?.name = "twin"
        #expect(await first.save() == .saved)
        let file = first.path
        #expect(main.tabs.count == 1)
        #expect(main.selected?.content == .resource(workspace: workspace.id, file: file))
        #expect(main.newForms.count == 1)
        #expect(second.isNew && second.editing)
        Alerts.answer = { _ in 2 } // Don't Save.
        #expect(await second.mayClose())
    }

    @Test func aNewResourceStartsAtTheLocationItWasMadeFrom() async throws {
        let (dir, workspace, _) = try await openObject(.resource(file: Self.switchFile))
        let main = MainWindowController()
        defer {
            main.close()
            closeObject(dir, workspace)
        }
        let rack = try #require(workspace.locationNode("spaces/lab/locations/rack.yml")?.location.id)
        await main.createResource(space: "lab", location: rack, in: workspace)
        // A location of another space is left out.
        await main.createResource(space: "office", location: rack, in: workspace)
        try #require(main.newForms.count == 2)
        #expect(main.newForms[0].model?.location == rack)
        #expect(main.newForms[1].model?.location == nil)
        Alerts.answer = { _ in 2 } // Don't Save.
        #expect(await main.newForms[0].mayClose())
        #expect(await main.newForms[0].mayClose())
    }

    @Test func aFieldIsNamedForPeopleByItsPointer() {
        let ssh = AccessForm(id: "ssh", label: nil, protocol: .ssh, host: nil, port: nil, url: nil, login: nil,
                             route: nil, connector: nil, emergency: false)
        #expect(ObjectText.pointer("/address") == LO("Address"))
        #expect(ObjectText.pointer("/access/0/label", access: [ssh]) == LOf("Access entry %lld (%@)", Int64(1), "SSH, ssh") + ": " + LO("Label"))
        // A label that looks like a secret never names its entry in an alert.
        var labelled = ssh
        labelled.label = "admin password: Tr0ub4dor-3"
        #expect(!ObjectText.pointer("/access/0/label", access: [labelled]).contains("Tr0ub4dor"))
        #expect(ObjectText.pointer("/access/3/url") == LOf("Access entry %lld", Int64(4)) + ": " + LO("URL"))
        #expect(ObjectText.pointer("/defaults/ssh/route") == LOf("Defaults for %@", "SSH") + ": " + LO("Route"))
    }
}
