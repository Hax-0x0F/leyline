import AppKit
import LeylineFFI
import LeylineKit
import LeylineTerminal
import SwiftUI

/// A string from the settings catalogue, Resources/Settings.xcstrings (EN, PL).
func LT(_ key: String) -> String {
    L10n.bundle.localizedString(forKey: key, value: nil, table: "Settings")
}

/// A formatted string from the settings catalogue.
func LTf(_ key: String, _ args: CVarArg...) -> String {
    String(format: LT(key), locale: L10n.locale, arguments: args)
}

// MARK: Words

/// What the Vaults pane says, from the core's answers. Kept apart from the
/// views so the tests can read it.
@MainActor
enum VaultSettingsText {
    static func status(_ status: VaultSettingsRules.Status) -> String {
        switch status {
        case .notSetUp: LT("Not set up on this computer")
        case .locked: LT("Set up, locked")
        case .unlocked: LT("Set up, unlocked")
        }
    }

    static func symbol(_ status: VaultSettingsRules.Status) -> String {
        switch status {
        case .notSetUp: "questionmark.circle"
        case .locked: "lock.fill"
        case .unlocked: "lock.open.fill"
        }
    }

    /// Who names the vault, when the workspace does not.
    static func usage(_ row: VaultSetting) -> String? {
        if row.namedByWorkspace { return nil }
        if row.namedByOwnLogins { return LT("Used by your own logins on this computer.") }
        return LT("This workspace does not use it now.")
    }

    /// The lines that say where a vault is.
    static func details(_ mapping: VaultMappingValue) -> [String] {
        switch mapping {
        case let .kdbx(path, keyFile):
            [LTf("Database: %@", D(path))] + (keyFile.map { [LTf("Key file: %@", D($0))] } ?? [])
        case let .vaultwarden(server, email, caFile):
            [LTf("Server: %@", D(server)), LTf("Account: %@", D(email))]
                + (caFile.map { [LTf("Certificate authority file: %@", D($0))] } ?? [])
        }
    }

    static func part(_ part: MappingPart) -> String {
        switch part {
        case .alias: LT("The vault alias")
        case .database: LT("The database file")
        case .keyFile: LT("The key file")
        case .server: LT("The server address")
        case .email: LT("The account")
        case .caFile: LT("The certificate authority file")
        }
    }

    static func check(_ check: MappingCheck) -> String {
        switch check {
        case let .empty(p): LTf("%@ is missing.", Self.part(p))
        case let .notAbsolute(p): LTf("%@ must be a full path, starting with /.", Self.part(p))
        case let .controlCharacter(p): LTf("%@ contains a control character, such as a line break.", Self.part(p))
        case let .tooLong(p): LTf("%@ is too long.", Self.part(p))
        case .notHttps: LT("The server address must start with https://. The bw program refuses plain HTTP.")
        case .badServer: LT("The server address cannot be used: it needs a host name, and no user name, password, query, fragment or space.")
        case .badEmail: LT("The account must be one e-mail address, such as name@example.com.")
        case .badAlias: LT("The vault alias is not valid.")
        case .wrongKind: LT("This is not a vault of that kind.")
        }
    }

    static func failure(_ failure: MappingFailure) -> String {
        switch failure {
        case .UnknownVault: LT("Leyline does not know this vault.")
        case let .Invalid(c): Self.check(c)
        case .LocalState:
            LT("Leyline could not save this on this computer, so nothing changed. Check that the keychain is unlocked, then try again.")
        }
    }

    static func saved(_ saved: MappingSaved) -> String? {
        guard saved.changed else { return nil }
        if saved.droppedBindings == 0 { return LT("Saved on this computer. The vault is locked.") }
        return LT("Saved on this computer. The vault is locked.") + " "
            + LTf("%lld bindings of its entries were removed, so each use asks you again.", Int(saved.droppedBindings))
    }

    static func removed(_ saved: MappingSaved) -> String? {
        guard saved.changed else { return nil }
        if saved.droppedBindings == 0 { return LT("Removed from this computer. The vault is locked.") }
        return LT("Removed from this computer. The vault is locked.") + " "
            + LTf("%lld bindings of its entries were removed, so each use asks you again.", Int(saved.droppedBindings))
    }

    static func program(_ problem: VaultSettingsRules.ProgramProblem) -> String {
        switch problem {
        case .notAbsolute: LT("The path must be a full path, starting with /.")
        case .controlCharacter: LT("The path contains a control character, such as a line break.")
        }
    }

    static func noProgram() -> String { LT("No program was found at this path.") }

    static func minutesProblem() -> String { LT("Type a whole number of minutes from 1 to 240.") }

    static func unavailable(_ error: LoginsError) -> String {
        switch error {
        case .NoWorkspaceId: LT("This workspace has no id in leyline.yml, so its vaults cannot be set up.")
        case .LocalState:
            LT("Leyline cannot read its settings for this workspace on this computer. Check that the keychain is unlocked, then open Settings again.")
        default: LT("Leyline cannot set up vaults for this workspace now.")
        }
    }
}

// MARK: Model

/// The person's edit of one vault's place, in a sheet.
struct VaultEditor: Identifiable, Equatable {
    let id: String
    let kind: VaultKind
    let title: String
    let isChange: Bool
    var path = ""
    var keyFile = ""
    var server = ""
    var email = ""
    var caFile = ""
    var failure: String?
    var saving = false

    init(row: VaultSetting, title: String) {
        id = row.vault
        kind = row.kind
        self.title = title
        isChange = row.mapping != nil
        switch row.mapping {
        case let .kdbx(path, keyFile)?:
            self.path = path
            self.keyFile = keyFile ?? ""
        case let .vaultwarden(server, email, caFile)?:
            self.server = server
            self.email = email
            self.caFile = caFile ?? ""
        case nil: break
        }
    }

    var mapping: VaultMappingValue {
        kind == .kdbx
            ? VaultSettingsRules.kdbx(path: path, keyFile: keyFile)
            : VaultSettingsRules.vaultwarden(server: server, email: email, caFile: caFile)
    }

    var problem: MappingCheck? { VaultSettingsRules.problem(mapping) }
}

/// The Settings window's state. Every call to `Logins` runs off the main
/// thread; the automatic lock time is set on the main thread, which the
/// core allows.
@MainActor @Observable
final class SettingsModel {
    struct WorkspaceChoice: Identifiable, Hashable {
        let id: UUID
        let name: String
    }

    enum Vaults: Equatable {
        case noWorkspace
        case loading
        case unavailable(String)
        case ready([VaultSetting])
    }

    enum Program: Equatable {
        case unset
        case checking
        case version(String)
        case problem(String)

        /// The status as words, also the accessibility value of the status
        /// row (`settings.bw.status`): a warning is read as a value too.
        var statusText: String? {
            switch self {
            case let .version(version): LTf("Version %@", D(version))
            case let .problem(text): text
            case .unset, .checking: nil
            }
        }
    }

    var workspaces: [WorkspaceChoice] = []
    var selected: UUID?
    var vaults: Vaults = .noWorkspace
    var notice: String?
    var editing: VaultEditor?
    var removing: VaultSetting?

    var minutesText = String(LoginsHub.autoLockMinutes)
    var minutesProblem: String?
    var bwPath = LocalDefaults.store.string(forKey: LoginsHub.bwProgramKey) ?? ""
    var program: Program = .unset
    /// The path that was last committed, so leaving the field commits only a
    /// change.
    var committedBw = LocalDefaults.store.string(forKey: LoginsHub.bwProgramKey) ?? ""

    /// Whether anything is at a path. It only asks the file system. Tests
    /// replace it.
    var fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }

    /// The core's check that other users cannot change a `bw` program
    /// (owner, write permissions, ACLs, folders, interpreter). It reads file
    /// metadata only and never runs `bw`. Tests replace it.
    var checkBwProgram: @Sendable (String) -> Bool = { LeylineFFI.checkBwProgram(program: $0) }
    /// Whether Homebrew's bw passed that check when it was last asked.
    var homebrewBwPasses = false

    /// Homebrew's bw is offered only when it is not the path already set
    /// and it passes the same check that `commitProgram` applies, so a
    /// suggestion is never refused at once, for example when Homebrew
    /// belongs to another user of this Mac (issue #4, F6).
    var suggestsHomebrewBw: Bool {
        bwPath != VaultSettingsRules.suggestedBwProgram && homebrewBwPasses
    }

    /// Asks the check for Homebrew's bw, off the main thread.
    func checkSuggestion() async {
        let check = checkBwProgram
        homebrewBwPasses = await offMain { check(VaultSettingsRules.suggestedBwProgram) }
    }

    // Quick unlock (ADR 0004, decided on 2026-12-03).
    var quickSupport: QuickUnlock.Support = .noTouchID
    var quickNotice: String?
    /// Changes when quick unlock changes, so its rows read it again.
    var quickVersion = 0

    // The Logins pane (LoginSettings.swift).
    var slots: Slots = .noWorkspace
    var slotNotice: String?
    var slotEditing: SlotEditor?
    var slotRemoving: LoginSlotRow?
    var separateLoginRemoving: (slot: String, resource: SeparateLoginInfo)?

    // The `bw` folders that no mapped account uses (ADR 0004, issue #10).
    // Listed and removed only through the core, and only when a person
    // asks; nothing is removed by itself.
    var bwFolders: BwFolders?
    var bwFoldersShown = false
    var bwFolderRemoving: BwFolderRemoval?
    var bwFolderNotice: String?
    /// The core's list. Tests replace it.
    var listBwFolders: @MainActor () async -> BwFolders = SettingsModel.coreListBwFolders
    /// The core's removal. Tests replace it.
    var removeBwFoldersInCore: @MainActor ([String]) async -> BwRemoval = SettingsModel.coreRemoveBwFolders

    var bwFolderRows: [BwFolderRow] { BwFolderRules.shown(bwFolders) }

    func reloadBwFolders() async {
        bwFolders = await listBwFolders()
    }

    /// Removes the folders after the person confirmed, then lists again.
    func removeBwFolders(_ rows: [BwFolderRow]) async {
        let removal = await removeBwFoldersInCore(rows.map(\.name))
        bwFolderNotice = BwFolderText.removal(removal)
        DebugBridge.log("settings bw folders removed=\(removal.removed.count) failed=\(removal.failed.count)")
        await reloadBwFolders()
    }

    static func coreListBwFolders() async -> BwFolders {
        let (open, remembered) = await LoginsHub.shared.bwFolderContext()
        let bwData = LoginsHub.helperPaths.bwData
        let keychain = LoginsHub.keychain
        return await offMain { LeylineFFI.unusedBwFolders(bwData: bwData, keychain: keychain, open: open, remembered: remembered) }
    }

    static func coreRemoveBwFolders(_ names: [String]) async -> BwRemoval {
        let (open, remembered) = await LoginsHub.shared.bwFolderContext()
        let bwData = LoginsHub.helperPaths.bwData
        let keychain = LoginsHub.keychain
        return await offMain {
            LeylineFFI.removeBwFolders(bwData: bwData, keychain: keychain, open: open, remembered: remembered, names: names)
        }
    }

    var rows: [VaultSetting] {
        if case let .ready(rows) = vaults { return rows }
        return []
    }

    var selectedWorkspace: LoadedWorkspace? { selected.flatMap { WorkspaceStore.shared.workspace($0) } }

    /// Reads the open workspaces again, and the selected one's vaults.
    func refresh(preferring current: LoadedWorkspace? = nil) async {
        selectWorkspace(preferring: current)
        await reloadVaults()
        await reloadSlots()
        await reloadBwFolders()
    }

    /// Lists the open workspaces and selects one, without reading anything
    /// from the core.
    func selectWorkspace(preferring current: LoadedWorkspace? = nil) {
        workspaces = WorkspaceStore.shared.workspaces.map { WorkspaceChoice(id: $0.id, name: D($0.name)) }
        if let current, selected == nil || !workspaces.contains(where: { $0.id == selected }) {
            selected = current.id
        }
        if selected == nil || !workspaces.contains(where: { $0.id == selected }) { selected = workspaces.last?.id }
    }

    func reloadVaults() async {
        quickSupport = QuickUnlockHub.shared.support
        quickVersion += 1
        guard let workspace = selectedWorkspace else {
            vaults = .noWorkspace
            return
        }
        let id = workspace.id
        if rows.isEmpty { vaults = .loading }
        switch await LoginsHub.shared.logins(for: workspace, retry: true) {
        case let .success(logins):
            let found = await offMain { logins.vaultSettings() }
            guard selected == id else { return }
            vaults = .ready(found)
        case let .failure(error):
            guard selected == id else { return }
            vaults = .unavailable(VaultSettingsText.unavailable(error))
        }
    }

    func edit(_ row: VaultSetting) {
        notice = nil
        editing = VaultEditor(row: row, title: SSHLoginFlow.vaultName(row.vault))
    }

    /// Saves a vault's place through the core: checked, then saved in the
    /// keychain at once. The sheet and the Debug bridge both come here.
    func apply(_ vault: String, _ mapping: VaultMappingValue) async -> Result<MappingSaved, MappingFailure> {
        guard let workspace = selectedWorkspace,
              case let .success(logins) = await LoginsHub.shared.logins(for: workspace, retry: true) else {
            return .failure(.LocalState(message: "no logins"))
        }
        // The item of this row's own vault: `quickUnlockKey(vault:)` would
        // name the default Vaultwarden account for any Vaultwarden alias.
        let before = rows.first { $0.vault == vault }?.quickUnlockKey
        let result: Result<MappingSaved, MappingFailure> = await offMain {
            do { return .success(try logins.setVaultMapping(vault: vault, mapping: mapping)) } catch let e as MappingFailure {
                return .failure(e)
            } catch { return .failure(.LocalState(message: "\(error)")) }
        }
        if case let .success(saved) = result {
            // Remapping deletes the item and turns quick unlock off; the
            // new place has another item key (ADR 0004).
            if saved.changed, let before { await QuickUnlockHub.shared.forget(before) }
            notice = VaultSettingsText.saved(saved)
            DebugBridge.log("settings mapped vault=\(vault) changed=\(saved.changed) dropped=\(saved.droppedBindings)")
        }
        await reloadVaults()
        await reloadBwFolders()
        return result
    }

    func save() async {
        guard var editor = editing, editor.problem == nil else { return }
        editor.saving = true
        editor.failure = nil
        editing = editor
        switch await apply(editor.id, editor.mapping) {
        case .success:
            editing = nil
        case let .failure(failure):
            editor.saving = false
            editor.failure = VaultSettingsText.failure(failure)
            editing = editor
        }
    }

    func remove(_ row: VaultSetting) async -> Result<MappingSaved, MappingFailure> {
        guard let workspace = selectedWorkspace,
              case let .success(logins) = await LoginsHub.shared.logins(for: workspace, retry: true) else {
            return .failure(.LocalState(message: "no logins"))
        }
        let vault = row.vault
        let result: Result<MappingSaved, MappingFailure> = await offMain {
            do { return .success(try logins.removeVaultMapping(vault: vault)) } catch let e as MappingFailure {
                return .failure(e)
            } catch { return .failure(.LocalState(message: "\(error)")) }
        }
        if case .success = result, let key = row.quickUnlockKey { await QuickUnlockHub.shared.forget(key) }
        switch result {
        case let .success(saved): notice = VaultSettingsText.removed(saved)
        case let .failure(failure): notice = VaultSettingsText.failure(failure)
        }
        DebugBridge.log("settings removed vault=\(vault) ok=\((try? result.get()) != nil)")
        await reloadVaults()
        await reloadBwFolders()
        return result
    }

    /// The vaults a quick unlock can open, once each: two names of the
    /// default Vaultwarden account share one item.
    var quickRows: [VaultSetting] {
        var seen = Set<String>()
        return rows.filter { row in
            guard let key = row.quickUnlockKey else { return false }
            return seen.insert(key).inserted
        }
    }

    func isQuickOn(_ row: VaultSetting) -> Bool {
        _ = quickVersion
        return row.quickUnlockKey.map { QuickUnlockHub.shared.isOn($0) } ?? false
    }

    func isQuickReady(_ row: VaultSetting) -> Bool {
        _ = quickVersion
        return row.quickUnlockKey.map { QuickUnlockHub.shared.isReady($0) } ?? false
    }

    /// Turning quick unlock on shows what it adds, then takes Touch ID;
    /// the item is written at the vault's next typed unlock. Turning it off
    /// deletes the item.
    func setQuick(_ row: VaultSetting, on: Bool) async {
        guard let key = row.quickUnlockKey else { return }
        quickNotice = nil
        if on {
            if await QuickUnlockFlow.confirmTurnOn(vault: row.vault, again: false,
                                                   window: SettingsWindowController.shared.window) {
                let done = await QuickUnlockHub.shared.turnOn(key, reason: QuickUnlockText.turnOnReason(row.vault))
                if !done { quickNotice = LT("Touch ID did not confirm, so quick unlock stays off.") }
                DebugBridge.log("settings quick unlock on=\(done)")
            }
        } else {
            await QuickUnlockHub.shared.turnOff(key)
            DebugBridge.log("settings quick unlock off")
        }
        quickSupport = QuickUnlockHub.shared.support
        quickVersion += 1
    }

    /// The automatic lock time: kept as the local preference that
    /// `LoginsHub` reads, and given to every open workspace's logins.
    @discardableResult
    func commitMinutes() -> Bool {
        guard let minutes = VaultSettingsRules.minutes(minutesText) else {
            minutesProblem = VaultSettingsText.minutesProblem()
            return false
        }
        minutesProblem = nil
        minutesText = String(minutes)
        LoginsHub.shared.setAutoLockMinutes(minutes)
        return true
    }

    /// The automatic lock time as a number, for the stepper, which then
    /// reports the minutes as its accessibility value (a
    /// stepper with only increment and decrement actions reported 0). While
    /// the field holds a value that cannot be used, it reads the time in use.
    var lockMinutes: Int {
        get { Int(VaultSettingsRules.minutes(minutesText) ?? LoginsHub.autoLockMinutes) }
        set {
            let range = VaultSettingsRules.minutes
            minutesText = String(min(max(newValue, Int(range.lowerBound)), Int(range.upperBound)))
            commitMinutes()
        }
    }

    /// The stepper's range, from the core's rule.
    static var lockMinutesRange: ClosedRange<Int> {
        Int(VaultSettingsRules.minutes.lowerBound)...Int(VaultSettingsRules.minutes.upperBound)
    }

    /// The `bw` program: kept as a local preference, given to every open
    /// workspace's logins, and checked by the vault helper, which refuses a
    /// file that other users can change and reports its version.
    /// Commits the path when the person leaves the field with what they
    /// typed changed (Tab, a click elsewhere), as Return does.
    func commitProgramIfChanged() async {
        guard bwPath != committedBw else { return }
        await commitProgram()
    }

    func commitProgram() async {
        let path = bwPath
        committedBw = path
        if let problem = VaultSettingsRules.bwProgramProblem(path) {
            program = .problem(VaultSettingsText.program(problem))
            return
        }
        await LoginsHub.shared.setBwProgram(VaultSettingsRules.bwProgram(path))
        await checkProgram()
    }

    func checkProgram() async {
        await checkSuggestion()
        guard let path = VaultSettingsRules.bwProgram(bwPath) else {
            program = .unset
            return
        }
        if let problem = VaultSettingsRules.bwProgramProblem(path) {
            program = .problem(VaultSettingsText.program(problem))
            return
        }
        // A path with no file gets its own sentence, before the vault helper
        // is asked, which would only answer "Io".
        guard fileExists(path) else {
            program = .problem(VaultSettingsText.noProgram())
            return
        }
        program = .checking
        let paths = LoginsHub.helperPaths
        let result: Result<String, UnlockFailure> = await offMain {
            do { return .success(try bwProgramVersion(paths: paths, program: path)) } catch let e as UnlockFailure {
                return .failure(e)
            } catch { return .failure(.Unavailable) }
        }
        guard path == bwPath else { return }
        switch result {
        case let .success(version): program = .version(version)
        case let .failure(failure): program = .problem(SSHLoginFlow.unlockText(failure))
        }
        DebugBridge.log("settings bw \(program)")
    }
}

// MARK: Views

struct SettingsView: View {
    @Bindable var model: SettingsModel
    @FocusState private var bwFieldFocused: Bool

    var body: some View {
        Form {
            vaultsSection
            programSection
            lockSection
            quickSection
        }
        .formStyle(.grouped)
        .settingsPaneFrame()
        .sheet(item: $model.editing) { _ in
            VaultEditorView(model: model)
        }
        .sheet(isPresented: $model.bwFoldersShown) {
            BwFoldersView(model: model)
        }
        .confirmationDialog(removeTitle, isPresented: removingShown, titleVisibility: .visible, presenting: model.removing) { row in
            Button(LT("Remove"), role: .destructive) { Task { _ = await model.remove(row) } }
            Button(LT("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(LT("Leyline forgets where this vault is on this computer and locks it. The workspace is not changed. Logins that use the vault ask you to set it up again, and each confirmed use asks again."))
        }
        .accessibilityIdentifier("settings.form")
    }

    private var removingShown: Binding<Bool> {
        Binding(get: { model.removing != nil }, set: { if !$0 { model.removing = nil } })
    }

    private var removeTitle: String {
        model.removing.map { LTf("Remove the setup of %@?", SSHLoginFlow.vaultName($0.vault)) } ?? ""
    }

    // MARK: Vaults

    @ViewBuilder
    private var vaultsSection: some View {
        Section {
            if model.workspaces.count > 1 {
                Picker(LT("Workspace"), selection: $model.selected) {
                    ForEach(model.workspaces) { w in Text(w.name).tag(Optional(w.id)) }
                }
                .accessibilityIdentifier("settings.workspace")
                .onChange(of: model.selected) { Task { await model.reloadVaults(); await model.reloadSlots() } }
            } else if let only = model.workspaces.first {
                LabeledContent(LT("Workspace"), value: only.name)
            }
            switch model.vaults {
            case .noWorkspace:
                Text(LT("Open a workspace to set up the vaults it uses.")).foregroundStyle(.secondary)
            case .loading:
                ProgressView().controlSize(.small)
            case let .unavailable(text):
                Label(text, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("settings.vaults.unavailable")
            case let .ready(rows) where rows.isEmpty:
                Text(LT("This workspace uses no vaults.")).foregroundStyle(.secondary)
            case let .ready(rows):
                ForEach(rows, id: \.vault) { row in VaultRow(row: row, model: model) }
            }
            if let notice = model.notice {
                Text(notice).font(.callout).accessibilityIdentifier("settings.notice")
            }
        } header: {
            Text(LT("Vaults"))
        } footer: {
            Text(LT("Where each vault is on this computer. It is kept in this Mac’s keychain, never in the workspace, and it holds no password."))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    // MARK: The bw program

    private var programSection: some View {
        Section {
            // One accessible name: the field's own; the visible label is for
            // the eye only, or VoiceOver reads "Path, Path of the bw program".
            LabeledContent {
                HStack {
                    TextField(LT("Path"), text: $model.bwPath, prompt: Text(VaultSettingsRules.suggestedBwProgram))
                        .labelsHidden()
                        .focused($bwFieldFocused)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel(LT("Path of the bw program"))
                        .accessibilityIdentifier("settings.bw.path")
                        .onSubmit { Task { await model.commitProgram() } }
                        .onChange(of: bwFieldFocused) { if !bwFieldFocused { Task { await model.commitProgramIfChanged() } } }
                    Button(LT("Choose…")) {
                        Task {
                            if let path = await chooseFile(message: LT("Choose the bw program.")) {
                                model.bwPath = path
                                await model.commitProgram()
                            }
                        }
                    }
                }
            } label: {
                Text(LT("Path")).accessibilityHidden(true)
            }
            if model.suggestsHomebrewBw {
                Button(LTf("Use %@ (Homebrew)", VaultSettingsRules.suggestedBwProgram)) {
                    model.bwPath = VaultSettingsRules.suggestedBwProgram
                    Task { await model.commitProgram() }
                }
                .accessibilityIdentifier("settings.bw.suggested")
            }
            programStatus
            if BwFolderRules.showsLine(model.bwFolders) {
                LabeledContent {
                    Button(LT("Show…")) {
                        model.bwFolderNotice = nil
                        model.bwFoldersShown = true
                    }
                    .accessibilityLabel(LT("Show the old bw folders"))
                    .accessibilityIdentifier("settings.bw.folders.show")
                } label: {
                    Text(BwFolderText.summary(model.bwFolderRows))
                        .accessibilityIdentifier("settings.bw.folders.line")
                }
            }
        } header: {
            Text(LT("The bw program"))
        } footer: {
            Text(LT("Leyline reads Vaultwarden through the bw program, with its own settings folder. It refuses a program that other users of this Mac can change."))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var programStatus: some View {
        switch model.program {
        case .unset:
            Text(LT("Not set. Vaultwarden vaults cannot be unlocked until it is.")).foregroundStyle(.secondary)
        case .checking:
            HStack { ProgressView().controlSize(.small); Text(LT("Checking the program…")) }
        case let .version(version):
            Label(LTf("Version %@", D(version)), systemImage: "checkmark.circle")
                .accessibilityValue(model.program.statusText ?? "")
                .accessibilityIdentifier("settings.bw.status")
        case let .problem(text):
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityValue(text)
                .accessibilityIdentifier("settings.bw.status")
        }
    }

    // MARK: Automatic lock

    private var lockSection: some View {
        Section {
            HStack(spacing: 6) {
                Text(LT("Lock vaults after"))
                TextField(LT("Minutes"), text: $model.minutesText)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 56)
                    .accessibilityLabel(LT("Minutes without use before vaults lock"))
                    .accessibilityIdentifier("settings.minutes")
                    .onSubmit { model.commitMinutes() }
                    .onChange(of: model.minutesText) { if VaultSettingsRules.minutes(model.minutesText) != nil { model.commitMinutes() } }
                Stepper(LT("Minutes"), value: $model.lockMinutes, in: SettingsModel.lockMinutesRange)
                    .labelsHidden()
                    .accessibilityLabel(LT("Minutes without use before vaults lock"))
                    .accessibilityValue(String(model.lockMinutes))
                    .accessibilityIdentifier("settings.minutes.stepper")
                Text(LT("minutes without use"))
            }
            if let problem = model.minutesProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            Text(LT("Vaults also lock when the screen locks, when you log out and when the Mac sleeps. No setting turns that off. Open sessions continue."))
                .font(.callout).foregroundStyle(.secondary)
        } header: {
            Text(LT("Automatic lock"))
        }
    }
}

extension SettingsView {
    // MARK: Quick unlock

    /// Shown only when the Mac has Touch ID (ADR 0004, *The automatic lock
    /// setting*). A build that cannot keep the items says why instead.
    @ViewBuilder
    var quickSection: some View {
        switch model.quickSupport {
        case .noTouchID:
            EmptyView()
        case .notSigned:
            Section {
                Label(LT("This build of Leyline cannot keep vault passwords behind Touch ID, because it is not signed with a provisioning profile. Vaults unlock with their password."),
                      systemImage: "info.circle")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("settings.quick-unlock.unavailable")
            } header: {
                Text(LT("Quick unlock"))
            }
        case .ready:
            Section {
                if model.quickRows.isEmpty {
                    Text(LT("Set up a vault above to use quick unlock with it.")).foregroundStyle(.secondary)
                }
                ForEach(model.quickRows, id: \.vault) { row in QuickUnlockRow(row: row, model: model) }
                if let notice = model.quickNotice {
                    Label(notice, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        .accessibilityIdentifier("settings.quick-unlock.notice")
                }
            } header: {
                Text(LT("Quick unlock"))
            } footer: {
                Text(LT("Off by default, for each vault. With it on, you type the password after each start of Leyline and 24 hours after you last typed it. Turning it off, or changing or removing where the vault is, deletes the kept password."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

/// One vault's quick unlock: a switch in a list row, with the vault as
/// its title (HIG, *Toggles*: "Use the switch style only in a list row").
struct QuickUnlockRow: View {
    let row: VaultSetting
    let model: SettingsModel

    var body: some View {
        let on = model.isQuickOn(row)
        Toggle(isOn: Binding(get: { on }, set: { value in Task { await model.setQuick(row, on: value) } })) {
            Text(SSHLoginFlow.vaultName(row.vault))
            Text(status(on: on))
        }
        .toggleStyle(.switch)
        .accessibilityIdentifier("settings.quick-unlock.\(row.vault)")
    }

    private func status(on: Bool) -> String {
        guard on else { return LT("Unlock with Touch ID") }
        return model.isQuickReady(row) ? LT("Unlock with Touch ID: ready.")
            : LT("Unlock with Touch ID: on. Leyline keeps the password the next time you type it.")
    }
}

/// VoiceOver labels for the rows of Settings: each button names its row,
/// and each row is a group named after its vault, slot or resource, so
/// "Remove…" is never read without saying what it removes (HIG,
/// Accessibility: VoiceOver; describe what a control does in its context).
enum SettingsLabels {
    static func remove(_ name: String) -> String { LTf("Remove %@", name) }
    static func setUp(_ name: String) -> String { LTf("Set Up %@", name) }
    static func change(_ name: String) -> String { LTf("Change %@", name) }
    static func edit(_ name: String, setUp: Bool) -> String { setUp ? change(name) : self.setUp(name) }
    static func slot(_ name: String) -> String { LTf("Slot %@", name) }
    static func separateLoginMenu(_ slot: String) -> String { LTf("Separate Login for a Resource: %@", slot) }
    static func separateLogin(_ resource: String) -> String { LTf("Separate login on %@", resource) }
    static func removeSeparateLogin(_ resource: String) -> String { LTf("Remove the separate login on %@", resource) }
    static func changeSeparateLogin(_ resource: String) -> String { LTf("Change the separate login on %@", resource) }
}

/// One vault: what it is, where it is on this computer, and its state.
struct VaultRow: View {
    let row: VaultSetting
    let model: SettingsModel

    var body: some View {
        let status = VaultSettingsRules.status(row)
        let name = SSHLoginFlow.vaultName(row.vault)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).fontWeight(.medium)
                Spacer()
                Label(VaultSettingsText.status(status), systemImage: VaultSettingsText.symbol(status))
                    .foregroundStyle(status == .notSetUp ? .orange : .secondary)
                    .accessibilityIdentifier("settings.vault.\(row.vault).status")
            }
            if let mapping = row.mapping {
                ForEach(VaultSettingsText.details(mapping), id: \.self) { line in
                    Text(line).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                }
            }
            if let usage = VaultSettingsText.usage(row) {
                Text(usage).font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                if VaultSettingsRules.canRemove(row) {
                    Button(LT("Remove…")) { model.removing = row }
                        .accessibilityLabel(SettingsLabels.remove(name))
                        .accessibilityIdentifier("settings.vault.\(row.vault).remove")
                }
                Button(row.mapping == nil ? LT("Set Up…") : LT("Change…")) { model.edit(row) }
                    .accessibilityLabel(SettingsLabels.edit(name, setUp: row.mapping != nil))
                    .accessibilityIdentifier("settings.vault.\(row.vault).edit")
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
        .accessibilityIdentifier("settings.vault.\(row.vault)")
    }
}

/// The sheet that sets where one vault is. The core checks every field;
/// Save stays off while it refuses them.
struct VaultEditorView: View {
    @Bindable var model: SettingsModel
    @State private var tried = false

    var body: some View {
        if let editor = model.editing {
            VStack(alignment: .leading, spacing: 12) {
                Text(editor.isChange ? LTf("Change %@", editor.title) : LTf("Set Up %@", editor.title))
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Form {
                    if editor.kind == .kdbx { kdbxFields } else { vaultwardenFields }
                }
                .formStyle(.grouped)
                if let problem = editor.problem, tried || !isOnlyEmpty(problem) {
                    Label(VaultSettingsText.check(problem), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("settings.editor.problem")
                }
                if let failure = editor.failure {
                    Label(failure, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                }
                if editor.isChange {
                    Text(LT("Changing where this vault is locks it, and each confirmed use of its entries asks you again."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button(LT("Cancel"), role: .cancel) { model.editing = nil }
                        .keyboardShortcut(.cancelAction)
                    Button(LT("Save")) {
                        tried = true
                        Task { await model.save() }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(editor.saving || editor.problem != nil)
                    .accessibilityIdentifier("settings.editor.save")
                }
            }
            .padding(20)
            .frame(width: 520)
        }
    }

    private func isOnlyEmpty(_ check: MappingCheck) -> Bool {
        if case .empty = check { return true }
        return false
    }

    private func binding(_ key: WritableKeyPath<VaultEditor, String>) -> Binding<String> {
        Binding(get: { model.editing?[keyPath: key] ?? "" }, set: { model.editing?[keyPath: key] = $0 })
    }

    @ViewBuilder
    private var kdbxFields: some View {
        PathRow(label: LT("Database file"), path: binding(\.path), message: LT("Choose the KeePassXC database."),
                optional: false, identifier: "settings.editor.database")
        PathRow(label: LT("Key file"), path: binding(\.keyFile), message: LT("Choose the database’s key file, if it has one."),
                optional: true, identifier: "settings.editor.keyfile")
        Text(LT("Leyline opens its own copy of the database and never changes it. It asks for the password when you unlock the vault."))
            .font(.callout).foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var vaultwardenFields: some View {
        TextField(LT("Server"), text: binding(\.server), prompt: Text(verbatim: "https://vault.example.com"))
            .accessibilityIdentifier("settings.editor.server")
        TextField(LT("Account"), text: binding(\.email), prompt: Text(verbatim: "name@example.com"))
            .accessibilityIdentifier("settings.editor.email")
        PathRow(label: LT("Certificate authority file"), path: binding(\.caFile),
                message: LT("Choose the certificate authority file of a server with a self-signed certificate."),
                optional: true, identifier: "settings.editor.cafile")
        Text(LT("Only for a server with a self-signed certificate. Leyline gives this file only to the bw program."))
            .font(.callout).foregroundStyle(.secondary)
    }
}

/// A path chosen with an open panel, shown as it was chosen.
struct PathRow: View {
    let label: String
    @Binding var path: String
    let message: String
    let optional: Bool
    let identifier: String

    var body: some View {
        LabeledContent(label) {
            HStack {
                Text(path.isEmpty ? (optional ? LT("None") : LT("Not chosen")) : D(path))
                    .foregroundStyle(path.isEmpty ? .secondary : .primary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .accessibilityIdentifier(identifier)
                Spacer()
                if optional && !path.isEmpty {
                    Button(LT("Clear")) { path = "" }
                        .accessibilityLabel(LTf("Clear %@", label))
                }
                Button(LT("Choose…")) {
                    Task { if let chosen = await chooseFile(message: message) { path = chosen } }
                }
                .accessibilityLabel(LTf("Choose %@", label))
            }
        }
    }
}

/// An open panel for one file. The path is kept as the panel gives it,
/// never resolved.
@MainActor
func chooseFile(message: String) async -> String? {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.resolvesAliases = false
    panel.message = message
    panel.prompt = LT("Choose")
    let response = await withCheckedContinuation { (done: CheckedContinuation<NSApplication.ModalResponse, Never>) in
        panel.begin { done.resume(returning: $0) }
    }
    guard response == .OK, let url = panel.url else { return nil }
    return url.path
}

// MARK: Window

/// The panes of the settings window.
enum SettingsPane: String {
    case vaults
    case logins
    case terminal
    case reachability
    case files
    case git
}

/// The Files pane: how many backups of each `.leyline` file this computer
/// keeps (ADR 0015: "Backups follow a local limit that the user can see").
struct FilesPaneView: View {
    @State private var backups = FilePlace.backups

    var body: some View {
        Form {
            Section {
                Stepper(value: $backups, in: FilePlace.backupRange) {
                    Text(LTf("Backups kept of each file: %lld", Int64(backups)))
                }
                .accessibilityValue(String(backups))
                .accessibilityIdentifier("settings.files.backups")
                .onChange(of: backups) { FilePlace.backups = backups }
            } header: {
                Text(LT(".leyline files"))
            } footer: {
                Text(LT("Leyline keeps a backup each time it saves a .leyline file, on this computer only. A deleted note stays only in them, until newer saves replace them. File › Show Backups in Finder shows those of an open file. A new number applies to files opened after the change."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .settingsPaneFrame()
    }
}

extension View {
    /// The frame of a settings pane: the window's width, and whatever height
    /// the window has (`SettingsWindowSize`).
    func settingsPaneFrame() -> some View {
        frame(minWidth: 560, idealWidth: 620, maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// How high the settings window is: as high as the shown pane's content
/// (HIG, Settings: panes fit their content).
enum SettingsWindowSize {
    /// `frame` of the window resized for `content` points, with `chrome`
    /// points of title bar and toolbar above them. The top edge stays where
    /// it is. The window is never higher than `screen`, where the pane
    /// scrolls, and never reaches below it. A screen with no room below the
    /// chrome, as a session without a display reports, limits nothing: the
    /// window would otherwise shrink to nothing.
    static func frame(_ frame: NSRect, content: CGFloat, chrome: CGFloat, screen: NSRect) -> NSRect {
        let wanted = (content + chrome).rounded(.up)
        guard screen.height > chrome else {
            return NSRect(x: frame.minX, y: frame.maxY - wanted, width: frame.width, height: wanted)
        }
        let height = min(wanted, screen.height)
        return NSRect(x: frame.minX, y: max(frame.maxY - height, screen.minY), width: frame.width, height: height)
    }
}

/// The settings window's toolbar of panes (HIG, Settings: a visible,
/// noncustomizable toolbar that marks the active pane; the window is titled
/// for its pane, and the last pane comes back).
@MainActor
final class SettingsTabs: NSTabViewController {
    static let paneKey = "LeylineSettingsPane"
    var paneChanged: () -> Void = {}

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        if let id = tabViewItem?.identifier as? String {
            LocalDefaults.store.set(id, forKey: Self.paneKey)
            view.window?.title = tabViewItem?.label ?? ""
        }
        paneChanged()
    }
}

/// Where a pane says how high its content is; the window is made after the
/// panes.
@MainActor
private final class PaneHeights {
    var changed: (SettingsPane, CGFloat) -> Void = { _, _ in }
}

/// The standard settings window (App menu, ⌘,), with six panes: Vaults
/// (where vaults are, the bw program and the automatic lock), Logins (the
/// person's own logins for personal login slots), Terminal
/// (TerminalPane.swift), Reachability (Reachability.swift), Files (backups of
/// `.leyline` files) and Git (GitSettings.swift). Minimise and zoom
/// are off.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static let shared = SettingsWindowController()
    let model = SettingsModel()
    private let tabs = SettingsTabs()
    /// The height of each pane's content, as last laid out.
    private var contentHeights: [SettingsPane: CGFloat] = [:]
    private let heights = PaneHeights()
    /// The room the window may take. A test gives its own, so it does not
    /// depend on the screen of the machine it runs on.
    var visibleScreen: (NSWindow) -> NSRect = { ($0.screen ?? NSScreen.main)?.visibleFrame ?? .zero }

    private init() {
        tabs.tabStyle = .toolbar
        let panes: [(SettingsPane, String, String, AnyView)] = [
            (.vaults, LT("Vaults"), "lock.rectangle.stack", AnyView(SettingsView(model: model))),
            (.logins, LT("Logins"), "person.badge.key", AnyView(LoginsPaneView(model: model))),
            (.terminal, LT("Terminal"), "terminal", AnyView(TerminalPaneView(store: .shared))),
            (.reachability, L("Reachability"), "dot.radiowaves.left.and.right", AnyView(ReachabilityPaneView())),
            (.files, LT("Files"), "doc.on.doc", AnyView(FilesPaneView())),
            (.git, LG("Git"), "arrow.triangle.branch", AnyView(GitSettingsPane())),
        ]
        for (pane, label, symbol, view) in panes {
            // The pane's Form is a scroll view; its content's height is the
            // pane's.
            let host = NSHostingController(rootView: view.onScrollGeometryChange(for: CGFloat.self, of: \.contentSize.height) { [heights] _, height in
                heights.changed(pane, height)
            })
            host.sizingOptions = [.minSize]
            host.title = label
            let item = NSTabViewItem(viewController: host)
            item.identifier = pane.rawValue
            item.label = label
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            tabs.addTabViewItem(item)
        }
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable, .resizable]
        window.identifier = NSUserInterfaceItemIdentifier("settings")
        window.setAccessibilityIdentifier("settings.window")
        window.toolbar?.allowsUserCustomization = false
        window.setContentSize(NSSize(width: 620, height: 640))
        window.setFrameAutosaveName("LeylineSettings")
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        super.init(window: window)
        window.delegate = self
        heights.changed = { [weak self] pane, height in
            self?.contentHeights[pane] = height
            // After this layout pass, which must not resize its own window.
            DispatchQueue.main.async { self?.fit() }
        }
        tabs.paneChanged = { [weak self] in self?.fit() }
        let last = LocalDefaults.store.string(forKey: SettingsTabs.paneKey).flatMap(SettingsPane.init) ?? .vaults
        select(last)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The pane shown now.
    var pane: SettingsPane {
        let index = tabs.selectedTabViewItemIndex
        guard index >= 0, index < tabs.tabViewItems.count,
              let id = tabs.tabViewItems[index].identifier as? String else { return .vaults }
        return SettingsPane(rawValue: id) ?? .vaults
    }

    func select(_ pane: SettingsPane) {
        if let index = tabs.tabViewItems.firstIndex(where: { ($0.identifier as? String) == pane.rawValue }) {
            tabs.selectedTabViewItemIndex = index
            window?.title = tabs.tabViewItems[index].label
        }
    }

    /// Gives the window the size of the shown pane's content.
    private func fit() {
        guard let window, let content = contentHeights[pane], content > 0 else { return }
        let chrome = window.frame.height - window.contentLayoutRect.height
        let frame = SettingsWindowSize.frame(window.frame, content: content, chrome: chrome,
                                             screen: visibleScreen(window))
        guard abs(frame.height - window.frame.height) >= 1 else { return }
        window.setFrame(frame, display: true,
                        animate: window.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func show(current: LoadedWorkspace?, pane: SettingsPane? = nil) {
        if let pane { select(pane) }
        if window?.isVisible != true { window?.center() }
        if let window { AppActivation.keepBehind(window) }
        showWindow(nil)
        AppActivation.show(window)
        Task {
            await model.refresh(preferring: current)
            await model.checkProgram()
        }
    }

    /// Opens the Logins pane with the sheet for `slot`: the picker offers it
    /// when the workspace asks for a personal login that is not set up.
    func setUpSlot(_ slot: String, current: LoadedWorkspace?) {
        show(current: current, pane: .logins)
        Task {
            await model.refresh(preferring: current)
            await model.editSlot(slot)
        }
    }

    /// The window comes back to the front: workspaces may have opened or
    /// closed, and vaults may have locked.
    func windowDidBecomeKey(_ notification: Notification) {
        Task { await model.refresh() }
    }

    /// Minutes that were typed but not confirmed are kept if they are valid.
    func windowWillClose(_ notification: Notification) {
        if VaultSettingsRules.minutes(model.minutesText) != nil { model.commitMinutes() }
    }
}

// MARK: Debug bridge

/// The Debug bridge's actions for the Settings window (scripts/ui.sh,
/// settings-*). `settings-map-kdbx` saves a mapping through the same call
/// as the sheet's Save, without the open panel. Release builds contain none
/// of it.
@MainActor
enum SettingsDebug {
    #if DEBUG
    static func handle(_ action: String, _ info: [String: String], request id: String, main: MainWindowController) -> Bool {
        let log = { (text: String) in DebugBridge.log(text, request: id) }
        let settings = SettingsWindowController.shared
        let model = settings.model
        switch action {
        case "settings-open":
            settings.show(current: main.currentWorkspace)
            log("settings opened")
        case "settings-state":
            Task {
                await model.refresh(preferring: main.currentWorkspace)
                let rows = model.rows.map { row -> String in
                    let place = switch row.mapping {
                    case let .kdbx(path, keyFile)?: "kdbx path=\(path.debugDescription) key=\((keyFile ?? "-").debugDescription)"
                    case let .vaultwarden(server, email, _)?: "vaultwarden server=\(server.debugDescription) account=\(email.debugDescription)"
                    case nil: "none"
                    }
                    return "[\(row.vault) status=\(VaultSettingsRules.status(row)) workspace=\(row.namedByWorkspace) mapping=\(place)]"
                }
                log("settings vaults=\(rows.joined(separator: " ")) minutes=\(LoginsHub.autoLockMinutes) bw=\(model.program)")
            }
        case "settings-map-kdbx":
            Task {
                await model.refresh(preferring: main.currentWorkspace)
                let mapping = VaultSettingsRules.kdbx(path: info["path"] ?? "", keyFile: info["key"] ?? "")
                switch await model.apply(info["vault"] ?? "", mapping) {
                case let .success(saved): log("settings map ok changed=\(saved.changed) dropped=\(saved.droppedBindings)")
                case let .failure(failure): log("settings map failed \(failure)")
                }
            }
        case "settings-remove":
            Task {
                await model.refresh(preferring: main.currentWorkspace)
                guard let row = model.rows.first(where: { $0.vault == info["vault"] }) else { return log("error no such vault") }
                switch await model.remove(row) {
                case let .success(saved): log("settings remove ok changed=\(saved.changed) dropped=\(saved.droppedBindings)")
                case let .failure(failure): log("settings remove failed \(failure)")
                }
            }
        case "settings-minutes":
            model.minutesText = info["value"] ?? ""
            let ok = model.commitMinutes()
            log("settings minutes ok=\(ok) now=\(LoginsHub.autoLockMinutes)")
        case "settings-terminal":
            // As the pane's pickers and stepper.
            let store = TerminalSettingsStore.shared
            let value = info["value"] ?? ""
            switch info["field"] {
            case "theme": store.setTheme(TerminalTheme(rawValue: value) ?? .system)
            case "font": store.setFont(value)
            case "size": store.setSize(Int(value) ?? 0)
            case "contrast":
                // Stands in for the system's Increase Contrast, and tells the
                // terminals as macOS does. The app cannot make a
                // high-contrast appearance while the setting is off.
                TerminalView.debugIncreasesContrast = value == "on" ? true : nil
                NSWorkspace.shared.notificationCenter.post(
                    name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: NSWorkspace.shared)
            default: log("error theme, font, size or contrast"); return true
            }
            log("settings terminal set")
        case "settings-terminal-state":
            let store = TerminalSettingsStore.shared
            let settingsText = "theme=\(store.theme.rawValue) font=\(store.look.font.debugDescription) size=\(Int(store.look.size))"
            guard let s = main.selectedSession, let terminal = s.terminal else { log("terminal \(settingsText)"); return true }
            // `fg` and `red` are read from the engine, so they show what is drawn.
            log("terminal \(settingsText) dark=\(terminal.showsDarkPalette) bg=\(terminal.shownColors?.background.hex ?? "-") "
                + "contrast=\(terminal.showsIncreasedContrast) fg=\(terminal.shownColors?.foreground.hex ?? "-") "
                + "red=\(s.engine.paletteColor(1).hex) "
                + "cell=\(Int(terminal.cellSize.width))x\(Int(terminal.cellSize.height)) grid=\(s.engine.cols)x\(s.engine.rows)")
        case "settings-terminal-sample":
            // Synthetic output with the 16 ANSI colours, for snapshots.
            guard let terminal = main.selectedSession?.terminal else { log("error no session"); return true }
            let row = { (base: Int) in (0..<8).map { "\u{1b}[\(base + $0)m color\(base + $0) " }.joined() + "\u{1b}[0m\r\n" }
            terminal.receive(Array("\r\n\(row(30))\(row(90))\u{1b}[1mbold\u{1b}[0m zażółć gęślą jaźń 0123456789\r\n".utf8))
            log("terminal sample shown")
        case "settings-pane":
            settings.select(SettingsPane(rawValue: info["value"] ?? "") ?? .vaults)
            log("settings pane=\(settings.pane.rawValue) title=\"\(settings.window?.title ?? "")\"")
        case "settings-slots-state":
            Task {
                await model.refresh(preferring: main.currentWorkspace)
                let rows = model.slotRows.map { row -> String in
                    let login = row.login.map { l in
                        "user=\(l.user.debugDescription) methods=\(l.methods.map { "\($0.kind)" }.joined(separator: ","))"
                            + " preferred=\(l.preferred.map { "\($0)" } ?? "-")"
                    } ?? "none"
                    let own = row.separateLogins.map { "\($0.resource?.file ?? $0.resourceId):\($0.login.user)" }.joined(separator: ",")
                    return "[\(row.name) status=\(SlotSettingsRules.status(row)) workspace=\(row.namedByWorkspace) login=\(login) separate=\(own.isEmpty ? "-" : own)]"
                }
                let editing = model.slotEditing.map { "\($0.slot)" } ?? "-"
                log("settings slots=\(rows.joined(separator: " ")) editing=\(editing)")
            }
        case "settings-slot-key", "settings-slot-entry":
            // The answer comes once the slot is saved; reading the panes
            // again comes after it. Reading them first could pass the
            // script's 10 s limit although the slot was saved.
            Task {
                model.selectWorkspace(preferring: main.currentWorkspace)
                let method: SlotMethodValue = action == "settings-slot-key"
                    ? .key(fingerprint: info["fingerprint"] ?? "")
                    : .vaultEntry(vault: info["vault"] ?? "", id: info["id"] ?? "", field: info["field"] ?? "")
                let login = SlotLoginValue(user: info["user"] ?? "", methods: [method], preferred: SlotSettingsRules.kind(method))
                let resource = info["resource"].flatMap { $0.isEmpty ? nil : $0 }
                switch await model.applySlot(info["slot"] ?? "", resource: resource, login, reload: false) {
                case let .success(saved):
                    model.slotEditing = nil
                    log("settings slot ok changed=\(saved.changed) dropped=\(saved.droppedBindings) logins=\(saved.droppedLogins)")
                case let .failure(failure): log("settings slot failed \(failure)")
                }
                await model.refresh(preferring: main.currentWorkspace)
            }
        case "settings-slot-remove":
            Task {
                await model.refresh(preferring: main.currentWorkspace)
                let resource = info["resource"].flatMap { $0.isEmpty ? nil : $0 }
                switch await model.removeSlot(info["slot"] ?? "", resource: resource) {
                case let .success(saved): log("settings slot remove ok changed=\(saved.changed) dropped=\(saved.droppedBindings)")
                case let .failure(failure): log("settings slot remove failed \(failure)")
                }
            }
        case "settings-slot-edit":
            // As the row's Set Up… or Change…: opens the slot's sheet.
            Task {
                model.selectWorkspace(preferring: main.currentWorkspace)
                await model.reloadSlots()
                settings.show(current: main.currentWorkspace, pane: .logins)
                await model.editSlot(info["slot"] ?? "")
                log("settings slot edit editing=\(model.slotEditing?.slot ?? "-")")
            }
        case "settings-slot-escape":
            // Escape, as the keyboard sends it, to the open sheet: its
            // Cancel button has the cancel action's shortcut.
            guard let sheet = settings.window?.attachedSheet,
                  let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                               windowNumber: sheet.windowNumber, context: nil, characters: "\u{1b}",
                                               charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)
            else { log("error no sheet"); return true }
            // Through the application, as a typed key goes: key equivalents
            // first (the sheet's Cancel), then the key window.
            AppActivation.show(sheet)
            NSApp.sendEvent(event)
            log("settings slot escape sent")
        case "settings-close":
            model.slotEditing = nil
            settings.close()
            log("settings closed")
        default:
            return false
        }
        return true
    }
    #else
    static func handle(_ action: String, _ info: [String: String], request id: String, main: MainWindowController) -> Bool { false }
    #endif
}
