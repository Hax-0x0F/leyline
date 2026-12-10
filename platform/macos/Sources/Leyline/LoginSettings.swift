import AppKit
import LeylineFFI
import LeylineKit
import SwiftUI

// The Settings window's Logins pane: a person's own logins for the
// workspace's personal login slots (ADR 0004). Everything here is local to
// this computer, kept in the keychain by the core, never in the workspace,
// and no value goes in or comes back: a vault entry is named by its vault
// and id, a key by its fingerprint.

// MARK: Words

/// What the Logins pane says, from the core's answers. Kept apart from the
/// views so the tests can read it.
@MainActor
enum SlotSettingsText {
    static func status(_ status: SlotSettingsRules.Status) -> String {
        switch status {
        case .notSetUp: LT("Not set up on this computer")
        case .setUp: LT("Set up")
        case let .missing(methods):
            LTf("Set up, without %@, which the workspace asks for", methods.map(method).joined(separator: ", "))
        }
    }

    static func symbol(_ status: SlotSettingsRules.Status) -> String {
        switch status {
        case .notSetUp: "questionmark.circle"
        case .setUp: "checkmark.circle"
        case .missing: "exclamationmark.triangle"
        }
    }

    static func method(_ kind: SlotMethodKind) -> String {
        switch kind {
        case .password: LT("Password")
        case .key: LT("SSH key")
        case .certificate: LT("SSH certificate")
        case .kerberos: LT("Kerberos ticket")
        }
    }

    /// One line for a method that is set up: what it uses, never a value.
    static func line(_ info: SlotMethodInfo) -> String {
        switch info.kind {
        case .password:
            LTf("Password: entry %@ in %@", D(info.itemId ?? ""), SSHLoginFlow.vaultName(info.vault ?? ""))
        case .key:
            LTf("SSH key: %@", D(info.fingerprint ?? ""))
        case .certificate:
            LTf("SSH certificate: %@", D(info.detail?.text ?? ""))
        case .kerberos:
            LTf("Kerberos ticket: %@", D(info.detail?.text ?? ""))
        }
    }

    /// The lines that say what a login is.
    static func details(_ login: SlotLoginInfo) -> [String] {
        [LTf("User name: %@", D(login.user))] + login.methods.map(line)
            + (login.preferred.map { [LTf("Preferred: %@", method($0))] } ?? [])
    }

    /// Where the workspace names the slot.
    static func usage(_ row: LoginSlotRow) -> String {
        guard row.namedByWorkspace else { return LT("This workspace does not use it now.") }
        let names = row.resources.prefix(3).map { D($0.name.text) }
        let more = row.resources.count - names.count
        let list = names.joined(separator: ", ")
        return more > 0 ? LTf("Used by %@ and %lld more.", list, more) : LTf("Used by %@.", list)
    }

    static func check(_ check: SlotCheck) -> String {
        switch check {
        case .badName: LT("The name of the slot is not valid.")
        case .badUser:
            LT("Type a user name without spaces, control characters or characters such as % ' \" ` $ ; & | < > ( ) { } * ? ! ~, and not starting with a hyphen.")
        case .noMethod: LT("Choose a vault entry, an SSH key or both.")
        case .twoOfOneMethod: LT("Choose at most one vault entry and one SSH key.")
        case .preferredMissing: LT("The preferred method must be one that you chose.")
        case .badFingerprint: LT("The SSH key’s fingerprint is not valid.")
        case .badVault: LT("This vault cannot be used for a personal login.")
        case .badItem: LT("The vault entry cannot be used.")
        case .badCertificateOrTicket: LT("The SSH certificate or Kerberos ticket is not complete.")
        case .notSetUp: LT("Set up the slot itself first.")
        }
    }

    static func failure(_ failure: SlotFailure) -> String {
        switch failure {
        case let .Invalid(c): Self.check(c)
        case .UnknownResource: LT("The resource is no longer in this workspace.")
        case .LocalState:
            LT("Leyline could not save this on this computer, so nothing changed. Check that the keychain is unlocked, then try again.")
        }
    }

    /// What a saved change did: each confirmed use that went asks again.
    static func saved(_ saved: SlotSaved, removed: Bool = false) -> String? {
        guard saved.changed else { return nil }
        var text = removed ? LT("Removed from this computer.") : LT("Saved on this computer.")
        if saved.droppedBindings > 0 {
            text += " " + LTf("%lld bindings were removed, so each use asks you again.", Int(saved.droppedBindings))
        }
        if saved.droppedLogins > 0 {
            text += " " + LTf("%lld remembered choices that used it were removed.", Int(saved.droppedLogins))
        }
        return text
    }

    static func unavailable(_ error: LoginsError) -> String {
        switch error {
        case .NoWorkspaceId: LT("This workspace has no id in leyline.yml, so its logins cannot be set up.")
        case .LocalState:
            LT("Leyline cannot read its settings for this workspace on this computer. Check that the keychain is unlocked, then open Settings again.")
        default: LT("Leyline cannot set up logins for this workspace now.")
        }
    }

    static func entryTitle(_ entry: PickerEntry) -> String {
        let user = entry.user.map { " · " + D($0.text) } ?? ""
        return D(entry.title.text) + user + " — " + SSHLoginFlow.vaultName(entry.vault)
    }

    static func keyTitle(_ key: SSHPublicKey) -> String {
        key.comment.isEmpty ? key.fingerprint : D(key.comment) + " — " + key.fingerprint
    }
}

// MARK: Model

/// The person's edit of one slot, or of a resource's own login for it.
struct SlotEditor: Identifiable, Equatable {
    var id: String { slot + "|" + (resource?.file ?? "") }
    let slot: String
    /// The resource that gets its own login; `nil` for the slot itself.
    let resource: SlotResource?
    let isChange: Bool
    var user = ""
    /// The chosen vault entry, kept as it was set up if it is not listed now.
    var entry: SlotMethodValue?
    var entryTitle: String?
    var keyFingerprint = ""
    var preferred: SlotMethodKind?
    /// Certificates and tickets that are set up: shown, kept, not edited.
    var kept: [SlotMethodInfo] = []
    var failure: String?
    var saving = false

    // What can be chosen, read off the main thread.
    var query = ""
    var entries: [PickerEntry] = []
    var lockedVaults: [String] = []
    var keys: [SSHPublicKey] = []
    var agentProblem = false

    @MainActor init(slot: String, resource: SlotResource?, login: SlotLoginInfo?) {
        self.slot = slot
        self.resource = resource
        isChange = login != nil
        guard let login else { return }
        user = login.user
        preferred = login.preferred
        for info in login.methods {
            switch info.kind {
            case .password:
                entry = SlotSettingsRules.value(info)
                entryTitle = SlotSettingsText.line(info)
            case .key: keyFingerprint = info.fingerprint ?? ""
            case .certificate, .kerberos: kept.append(info)
            }
        }
    }

    var login: SlotLoginValue {
        SlotSettingsRules.login(user: user, entry: entry, keyFingerprint: keyFingerprint, preferred: preferred)
    }

    var problem: SlotCheck? { SlotSettingsRules.problem(name: slot, login: login) }

    /// The methods chosen now, for the preferred method's menu.
    var chosen: [SlotMethodKind] { login.methods.map(SlotSettingsRules.kind) }
}

extension SettingsModel {
    enum Slots: Equatable {
        case noWorkspace
        case loading
        case unavailable(String)
        case ready([LoginSlotRow])
    }

    var slotRows: [LoginSlotRow] {
        if case let .ready(rows) = slots { return rows }
        return []
    }

    private func currentLogins() async -> Logins? {
        guard let workspace = selectedWorkspace,
              case let .success(logins) = await LoginsHub.shared.logins(for: workspace, retry: true) else { return nil }
        return logins
    }

    func reloadSlots() async {
        guard let workspace = selectedWorkspace else {
            slots = .noWorkspace
            return
        }
        let id = workspace.id
        if slotRows.isEmpty { slots = .loading }
        switch await LoginsHub.shared.logins(for: workspace, retry: true) {
        case let .success(logins):
            let found = await offMain { logins.loginSlots() }
            guard selected == id else { return }
            slots = .ready(found)
        case let .failure(error):
            guard selected == id else { return }
            slots = .unavailable(SlotSettingsText.unavailable(error))
        }
    }

    /// Opens the sheet for a slot, or for a resource's own login for it.
    func editSlot(_ slot: String, resource: SlotResource? = nil) async {
        slotNotice = nil
        let row = slotRows.first { $0.name == slot }
        let login = resource == nil
            ? row?.login
            : row?.separateLogins.first { $0.resource?.file == resource?.file }?.login
        slotEditing = SlotEditor(slot: slot, resource: resource, login: login)
        DebugBridge.log("settings slot editor opened slot=\(slot) resource=\(resource?.file ?? "-")")
        await refreshChoices()
    }

    /// The entries of unlocked vaults, the locked vaults, and the agent's
    /// keys, for the sheet: metadata only, off the main thread.
    func refreshChoices() async {
        guard let editor = slotEditing, let logins = await currentLogins() else { return }
        let query = editor.query
        // No resource: an emergency account's entry on any resource is
        // listed apart, and so never offered here.
        let results = await offMain { logins.pickerSearch(resourceFile: nil, query: query, limit: 50) }
        let statuses = await offMain { logins.vaultStatuses() }
        let socket = SSHLocal.agentSocket
        let usable = socket.map(SSHCommand.agentSocketIsUsable) ?? true
        let keys = if let socket, usable { await SSHLocal.agentKeys(socket: socket) } else { [SSHPublicKey]() }
        guard slotEditing?.id == editor.id else { return }
        // Emergency accounts are never offered for an everyday login.
        slotEditing?.entries = results.entries.filter { !$0.deleted && !$0.secretFields.isEmpty }
        slotEditing?.lockedVaults = statuses.filter { !$0.unlocked }.map(\.vault)
        slotEditing?.keys = keys
        slotEditing?.agentProblem = !usable
    }

    func unlockForSlot(_ vault: String) async {
        guard let logins = await currentLogins() else { return }
        if await SSHLoginFlow.unlock(vault: vault, logins: logins, window: SettingsWindowController.shared.window) {
            await refreshChoices()
        }
    }

    /// Saves a slot's login, or a resource's own login, through the core:
    /// checked, then saved in the keychain at once. The sheet and the Debug
    /// bridge both come here. `reload: false` leaves reading the slots
    /// again to the caller, after it has answered.
    func applySlot(_ slot: String, resource: String?, _ login: SlotLoginValue,
                   reload: Bool = true) async -> Result<SlotSaved, SlotFailure> {
        guard let logins = await currentLogins() else { return .failure(.LocalState(message: "no logins")) }
        let result: Result<SlotSaved, SlotFailure> = await offMain {
            do {
                if let resource {
                    return .success(try logins.setSeparateLogin(name: slot, resourceFile: resource, login: login))
                }
                return .success(try logins.setLoginSlot(name: slot, login: login))
            } catch let e as SlotFailure {
                return .failure(e)
            } catch { return .failure(.LocalState(message: "\(error)")) }
        }
        if case let .success(saved) = result {
            slotNotice = SlotSettingsText.saved(saved)
            DebugBridge.log("settings slot saved slot=\(slot) resource=\(resource ?? "-") changed=\(saved.changed) dropped=\(saved.droppedBindings) logins=\(saved.droppedLogins)")
        }
        if reload { await reloadSlots() }
        return result
    }

    func saveSlot() async {
        guard var editor = slotEditing, editor.problem == nil else { return }
        editor.saving = true
        editor.failure = nil
        slotEditing = editor
        switch await applySlot(editor.slot, resource: editor.resource?.file, editor.login) {
        case .success:
            slotEditing = nil
        case let .failure(failure):
            editor.saving = false
            editor.failure = SlotSettingsText.failure(failure)
            slotEditing = editor
        }
    }

    /// Removes a slot, or a resource's own login for it (`resource`: its
    /// file, or its id when the workspace no longer has it).
    func removeSlot(_ slot: String, resource: String? = nil) async -> Result<SlotSaved, SlotFailure> {
        guard let logins = await currentLogins() else { return .failure(.LocalState(message: "no logins")) }
        let result: Result<SlotSaved, SlotFailure> = await offMain {
            do {
                if let resource { return .success(try logins.removeSeparateLogin(name: slot, resource: resource)) }
                return .success(try logins.removeLoginSlot(name: slot))
            } catch let e as SlotFailure {
                return .failure(e)
            } catch { return .failure(.LocalState(message: "\(error)")) }
        }
        switch result {
        case let .success(saved): slotNotice = SlotSettingsText.saved(saved, removed: true)
        case let .failure(failure): slotNotice = SlotSettingsText.failure(failure)
        }
        DebugBridge.log("settings slot removed slot=\(slot) resource=\(resource ?? "-") ok=\((try? result.get()) != nil)")
        await reloadSlots()
        return result
    }
}

// MARK: Views

struct LoginsPaneView: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Form {
            Section {
                if model.workspaces.count > 1 {
                    Picker(LT("Workspace"), selection: $model.selected) {
                        ForEach(model.workspaces) { w in Text(w.name).tag(Optional(w.id)) }
                    }
                    .accessibilityIdentifier("settings.logins.workspace")
                    .onChange(of: model.selected) { Task { await model.reloadVaults(); await model.reloadSlots() } }
                } else if let only = model.workspaces.first {
                    LabeledContent(LT("Workspace"), value: only.name)
                }
                switch model.slots {
                case .noWorkspace:
                    Text(LT("Open a workspace to set up the logins it asks for.")).foregroundStyle(.secondary)
                case .loading:
                    ProgressView().controlSize(.small)
                case let .unavailable(text):
                    Label(text, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("settings.slots.unavailable")
                case let .ready(rows) where rows.isEmpty:
                    Text(LT("This workspace names no slots.")).foregroundStyle(.secondary)
                case let .ready(rows):
                    ForEach(rows, id: \.name) { row in SlotRow(row: row, model: model) }
                }
                if let notice = model.slotNotice {
                    Text(notice).font(.callout).accessibilityIdentifier("settings.slots.notice")
                }
            } header: {
                Text(LT("Slots"))
            } footer: {
                Text(LT("The workspace names a slot, such as admin, where each person uses their own account. Your user name and the vault entry or SSH key for each slot are kept in this Mac’s keychain, never in the workspace, and hold no password."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 560, idealWidth: 620, maxWidth: .infinity, minHeight: 420, idealHeight: 640, maxHeight: .infinity)
        .sheet(item: $model.slotEditing) { _ in SlotEditorView(model: model) }
        .confirmationDialog(removeTitle, isPresented: removingShown, titleVisibility: .visible) {
            Button(LT("Remove"), role: .destructive) {
                if let row = model.slotRemoving { Task { _ = await model.removeSlot(row.name) } }
                if let (slot, own) = model.separateLoginRemoving {
                    Task { _ = await model.removeSlot(slot, resource: own.resource?.file ?? own.resourceId) }
                }
            }
            Button(LT("Cancel"), role: .cancel) {}
        } message: {
            Text(LT("Leyline forgets this login on this computer. The workspace is not changed. Each confirmed use of it asks you again; emergency limits stay."))
        }
        .accessibilityIdentifier("settings.logins")
    }

    private var removingShown: Binding<Bool> {
        Binding(get: { model.slotRemoving != nil || model.separateLoginRemoving != nil },
                set: { if !$0 { model.slotRemoving = nil; model.separateLoginRemoving = nil } })
    }

    private var removeTitle: String {
        if let row = model.slotRemoving { return LTf("Remove your login for “%@”?", D(row.name)) }
        if let (slot, own) = model.separateLoginRemoving {
            return LTf("Remove your login for “%@” on %@?", D(slot), D(own.resource?.name.text ?? own.resourceId))
        }
        return ""
    }
}

/// One slot: its name, where the workspace uses it, its state and login,
/// and the resources with their own login for it.
struct SlotRow: View {
    let row: LoginSlotRow
    let model: SettingsModel

    var body: some View {
        let status = SlotSettingsRules.status(row)
        let name = D(row.name)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).fontWeight(.medium)
                Spacer()
                Label(SlotSettingsText.status(status), systemImage: SlotSettingsText.symbol(status))
                    .foregroundStyle(status == .setUp ? .secondary : Color.orange)
                    .accessibilityIdentifier("settings.slot.\(row.name).status")
            }
            if let login = row.login {
                ForEach(SlotSettingsText.details(login), id: \.self) { line in
                    Text(line).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                }
            }
            Text(SlotSettingsText.usage(row)).font(.callout).foregroundStyle(.secondary)
            if row.emergency {
                Label(LT("An emergency access entry uses this slot. Leyline never uses it automatically there."),
                      systemImage: "exclamationmark.shield")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(row.separateLogins, id: \.resourceId) { own in
                SeparateLoginRow(slot: row.name, own: own, model: model)
            }
            HStack {
                Spacer()
                if SlotSettingsRules.canHaveSeparateLogin(row) {
                    Menu(LT("Separate Login for a Resource")) {
                        ForEach(SlotSettingsRules.withoutSeparateLogin(row), id: \.file) { resource in
                            Button(D(resource.name.text)) { Task { await model.editSlot(row.name, resource: resource) } }
                        }
                    }
                    .fixedSize()
                    .disabled(SlotSettingsRules.withoutSeparateLogin(row).isEmpty)
                    .accessibilityLabel(SettingsLabels.separateLoginMenu(name))
                    .accessibilityIdentifier("settings.slot.\(row.name).separate")
                }
                if SlotSettingsRules.canRemove(row) {
                    Button(LT("Remove…")) { model.slotRemoving = row }
                        .accessibilityLabel(SettingsLabels.remove(name))
                        .accessibilityIdentifier("settings.slot.\(row.name).remove")
                }
                Button(row.login == nil ? LT("Set Up…") : LT("Change…")) { Task { await model.editSlot(row.name) } }
                    .accessibilityLabel(SettingsLabels.edit(name, setUp: row.login != nil))
                    .accessibilityIdentifier("settings.slot.\(row.name).edit")
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(SettingsLabels.slot(name))
        .accessibilityIdentifier("settings.slot.\(row.name)")
    }
}

/// A resource's own login for a slot.
struct SeparateLoginRow: View {
    let slot: String
    let own: SeparateLoginInfo
    let model: SettingsModel

    var body: some View {
        let resource = D(own.resource?.name.text ?? own.resourceId)
        VStack(alignment: .leading, spacing: 2) {
            Text(LTf("On %@:", resource)).font(.callout)
            ForEach(SlotSettingsText.details(own.login), id: \.self) { line in
                Text(line).font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            }
            HStack {
                Spacer()
                Button(LT("Remove…")) { model.separateLoginRemoving = (slot, own) }
                    .accessibilityLabel(SettingsLabels.removeSeparateLogin(resource))
                if let target = own.resource {
                    Button(LT("Change…")) { Task { await model.editSlot(slot, resource: target) } }
                        .accessibilityLabel(SettingsLabels.changeSeparateLogin(resource))
                }
            }
        }
        .padding(.leading, 12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(SettingsLabels.separateLogin(resource))
    }
}

/// The sheet that sets up a slot, or a resource's own login for it: a user
/// name, a vault entry chosen from the unlocked vaults, a key from the SSH
/// agent, and a preferred method. The core checks it; Save stays off while
/// it refuses it.
struct SlotEditorView: View {
    @Bindable var model: SettingsModel
    @State private var tried = false

    var body: some View {
        if let editor = model.slotEditing {
            VStack(alignment: .leading, spacing: 12) {
                Text(title(editor)).font(.headline).accessibilityAddTraits(.isHeader)
                Form {
                    TextField(LT("User name"), text: binding(\.user, editor))
                        .accessibilityIdentifier("settings.slot.editor.user")
                    entrySection(editor)
                    keySection(editor)
                    Picker(LT("Preferred method"), selection: binding(\.preferred, editor)) {
                        Text(LT("None")).tag(SlotMethodKind?.none)
                        ForEach(editor.chosen, id: \.self) { kind in
                            Text(SlotSettingsText.method(kind)).tag(Optional(kind))
                        }
                    }
                    .accessibilityIdentifier("settings.slot.editor.preferred")
                    Text(LT("Used when the workspace names no method. Without one, the key is used if there is one, and otherwise the password."))
                        .font(.callout).foregroundStyle(.secondary)
                    ForEach(editor.kept, id: \.self) { info in
                        Text(SlotSettingsText.line(info) + " " + LT("(kept; it cannot be changed here)"))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .formStyle(.grouped)
                if let problem = editor.problem, tried || !SlotSettingsRules.isOnlyEmpty(problem, login: editor.login) {
                    Label(SlotSettingsText.check(problem), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("settings.slot.editor.problem")
                }
                if let failure = editor.failure {
                    Label(failure, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                }
                Text(editor.resource == nil
                    ? LT("Changing your login asks you again before each confirmed use of it.")
                    : LT("On this resource, this login replaces your login for the slot as a whole."))
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button(LT("Cancel"), role: .cancel) { model.slotEditing = nil }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("settings.slot.editor.cancel")
                    Button(LT("Save")) {
                        tried = true
                        Task { await model.saveSlot() }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(editor.saving || editor.problem != nil)
                    .accessibilityIdentifier("settings.slot.editor.save")
                }
            }
            .padding(20)
            .frame(width: 560)
        }
    }

    private func title(_ editor: SlotEditor) -> String {
        if let resource = editor.resource {
            return LTf("Your Login for “%@” on %@", D(editor.slot), D(resource.name.text))
        }
        return editor.isChange ? LTf("Change Your Login for “%@”", D(editor.slot))
            : LTf("Set Up Your Login for “%@”", D(editor.slot))
    }

    private func binding<T>(_ key: WritableKeyPath<SlotEditor, T>, _ editor: SlotEditor) -> Binding<T> {
        Self.field(model, key, last: editor)
    }

    /// A field of the sheet's editor. Save, Cancel, Escape and the debug
    /// bridge set `slotEditing` to `nil` while SwiftUI may still read the
    /// sheet's bindings as it closes it: a field then reads the editor this
    /// view drew last, and a write to an editor that is gone is dropped.
    /// Never a force unwrap here: that crashed the app.
    static func field<T>(_ model: SettingsModel, _ key: WritableKeyPath<SlotEditor, T>,
                         last: SlotEditor) -> Binding<T> {
        Binding(get: { model.slotEditing.map { $0[keyPath: key] } ?? last[keyPath: key] },
                set: { model.slotEditing?[keyPath: key] = $0 })
    }

    /// The vault entry: a choice from the unlocked vaults' entries.
    @ViewBuilder
    private func entrySection(_ editor: SlotEditor) -> some View {
        let selection = Binding<String>(
            get: {
                guard case let .vaultEntry(vault, id, _)? = model.slotEditing?.entry else { return "" }
                return vault + "|" + id
            },
            set: { tag in
                if tag.isEmpty {
                    model.slotEditing?.entry = nil
                    model.slotEditing?.entryTitle = nil
                } else if let e = model.slotEditing?.entries.first(where: { $0.vault + "|" + $0.id == tag }) {
                    model.slotEditing?.entry = SlotSettingsRules.entry(vault: e.vault, id: e.id, secretFields: e.secretFields)
                    model.slotEditing?.entryTitle = SlotSettingsText.entryTitle(e)
                }
            })
        TextField(LT("Search unlocked vaults"), text: binding(\.query, editor))
            .onSubmit { Task { await model.refreshChoices() } }
            .accessibilityIdentifier("settings.slot.editor.search")
        Picker(LT("Vault entry"), selection: selection) {
            Text(LT("None")).tag("")
            if case let .vaultEntry(vault, id, _)? = editor.entry,
               !editor.entries.contains(where: { $0.vault == vault && $0.id == id }) {
                Text(editor.entryTitle ?? id).tag(vault + "|" + id)
            }
            ForEach(editor.entries, id: \.self) { e in
                Text(SlotSettingsText.entryTitle(e)).tag(e.vault + "|" + e.id)
            }
        }
        .accessibilityIdentifier("settings.slot.editor.entry")
        ForEach(editor.lockedVaults, id: \.self) { vault in
            Button(LTf("Unlock %@…", SSHLoginFlow.vaultName(vault))) { Task { await model.unlockForSlot(vault) } }
        }
        Text(LT("A vault entry is used with the user name above. Leyline reads its password only when you connect."))
            .font(.callout).foregroundStyle(.secondary)
    }

    /// The SSH key: a choice from the agent's keys, by fingerprint.
    @ViewBuilder
    private func keySection(_ editor: SlotEditor) -> some View {
        Picker(LT("SSH key"), selection: binding(\.keyFingerprint, editor)) {
            Text(LT("None")).tag("")
            if !editor.keyFingerprint.isEmpty, !editor.keys.contains(where: { $0.fingerprint == editor.keyFingerprint }) {
                Text(LTf("%@ (not in the SSH agent now)", editor.keyFingerprint)).tag(editor.keyFingerprint)
            }
            ForEach(editor.keys, id: \.self) { key in
                Text(SlotSettingsText.keyTitle(key)).tag(key.fingerprint)
            }
        }
        .accessibilityIdentifier("settings.slot.editor.key")
        if editor.agentProblem {
            Text(LT("The path of your SSH agent’s socket cannot be passed to OpenSSH safely, so its keys are not listed."))
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}
