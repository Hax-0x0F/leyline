import AppKit
import LeylineFFI
import LeylineKit
import SwiftUI

/// The sync details window of one workspace (Sync › Sync Details): the program, the remote and its key,
/// the author, the branch, changed files, and the commits not pulled and
/// not pushed; Fetch, Pull, Commit… and Push…. Warnings and refusals are
/// text, never only colour or an icon (ADR 0020).
struct GitWindowView: View {
    @Bindable var model: GitWorkspaceModel
    @State private var audience = ""
    @State private var editingAudience = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    program
                    if let refusal = model.refusal {
                        Label(refusal, systemImage: "nosign")
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("git.refusal")
                        if model.availability == .noProgram {
                            Button(LG("Open Settings…")) { SettingsWindowController.shared.show(current: model.workspace, pane: .git) }
                        }
                    } else if let status = model.status {
                        remote
                        author
                        branch(status)
                        changes(status)
                        commits(LGf("Not sent (%lld)", Int64(status.notPushedCount)), status.notPushed,
                                total: status.notPushedCount, empty: LG("Everything here is on the server."), id: "git.notPushed")
                        commits(LGf("From others, not here yet (%lld)", Int64(status.notPulledCount)), status.notPulled,
                                total: status.notPulledCount, empty: LG("Nothing from others waits, as of the last check."), id: "git.notPulled")
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footer
        }
        .frame(minWidth: 560, minHeight: 480)
    }

    // MARK: Parts

    private var program: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(LGf("Sync details for %@", model.workspaceName)).font(.title3.weight(.semibold))
            if let version = model.version, let path = GitPlace.git {
                Text(LGf("%@ at %@", D(version.text), D(path)))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("git.program")
                if version.lacksSecurityFix {
                    GitSecurityWarning(info: version)
                }
            }
        }
    }

    private var remote: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                if let remote = model.remote {
                    LabeledContent(LG("Remote"), value: D(remote.name))
                    if let shown = remote.shown {
                        LabeledContent(LG("URL")) {
                            Text(D(shown)).font(.body.monospaced()).textSelection(.enabled)
                        }
                        .accessibilityIdentifier("git.remote.url")
                    }
                    if let refusal = remote.refusal {
                        Label(refusal, systemImage: "nosign")
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("git.remote.refusal")
                    } else if let url = remote.url, GitHTTPS.isHTTPS(url) {
                        GitTokenRow(url: url, model: model)
                        readers(remote)
                    } else if remote.url != nil {
                        LabeledContent(LG("Key")) {
                            HStack {
                                if let fingerprint = remote.keyFingerprint {
                                    VStack(alignment: .leading) {
                                        Text(D(fingerprint)).font(.caption.monospaced()).textSelection(.enabled)
                                        if let file = remote.keyFile {
                                            Text(D(file)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                        }
                                    }
                                    .accessibilityElement(children: .combine)
                                    .accessibilityLabel(LGf("Bound key: %@", D(fingerprint)))
                                } else {
                                    Text(remote.keyFile == nil ? LG("No key is bound on this computer.") : LG("The bound key file cannot be read."))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(remote.keyFile == nil ? LG("Choose Key…") : LG("Change Key…")) {
                                    if let url = remote.url { Task { await model.chooseKey(for: url) } }
                                }
                                .accessibilityIdentifier("git.key.choose")
                                if remote.keyFile != nil {
                                    Button(LG("Remove")) { Task { await model.unbindKey() } }
                                        .accessibilityLabel(LG("Remove the key binding"))
                                        .accessibilityIdentifier("git.key.remove")
                                }
                            }
                        }
                        readers(remote)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The person's own words about who reads the server.
    private func readers(_ remote: GitRemoteFacts) -> some View {
        LabeledContent(LG("Who reads it")) {
            VStack(alignment: .leading, spacing: 4) {
                if editingAudience {
                    HStack {
                        TextField(LG("For example: the network team, and the backup server"), text: $audience)
                            .accessibilityLabel(LG("Who reads this server"))
                            .accessibilityIdentifier("git.audience.field")
                        Button(LG("Save")) {
                            editingAudience = false
                            Task { await model.setAudience(audience) }
                        }
                        Button(LG("Cancel")) { editingAudience = false }
                    }
                } else {
                    HStack {
                        Text(remote.audience.map(D) ?? LG("Not described."))
                            .foregroundStyle(remote.audience == nil ? .secondary : .primary)
                        Spacer()
                        Button(LG("Describe…")) {
                            audience = remote.audience ?? ""
                            editingAudience = true
                        }
                        .accessibilityLabel(LG("Describe who reads this server"))
                    }
                }
                Text(LG("Your own words, shown before each send. Kept on this computer only; Leyline cannot see who reads the server."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var author: some View {
        LabeledContent(LG("Author")) {
            HStack {
                if let name = model.local?.authorName, let email = model.local?.authorEmail {
                    Text("\(D(name)) <\(D(email))>").textSelection(.enabled)
                } else {
                    Text(LG("Not set. Leyline asks at the first change.")).foregroundStyle(.secondary)
                }
                Spacer()
                Button(LG("Change…")) { Task { await model.changeAuthor() } }
                    .accessibilityLabel(LG("Change the author"))
                    .accessibilityIdentifier("git.author.change")
            }
        }
    }

    private func branch(_ status: GitStatusInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(LGf("Branch %@, with %@ on %@", D(status.branch), D(status.remoteBranch), D(status.remote)))
                .accessibilityIdentifier("git.branch")
            if let head = status.head {
                LabeledContent(LG("Latest commit")) {
                    Text(D(head)).font(.body.monospaced()).textSelection(.enabled)
                }
                .accessibilityIdentifier("git.head")
            }
            if status.merging {
                HStack {
                    Label(LG("Changes are waiting to be combined. Leyline saves nothing else in this workspace until you finish or stop."),
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("git.merging")
                    Spacer()
                    Button(LG("Combine Changes…")) { Task { await GitMergeSheets.shared.show(model) } }
                        .accessibilityIdentifier("git.merge.open")
                }
            }
        }
    }

    private func changes(_ status: GitStatusInfo) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(LGf("Changed files (%lld)", Int64(status.changes.count))).font(.headline)
            if status.changes.isEmpty {
                Text(LG("No file has a change.")).foregroundStyle(.secondary)
            }
            ForEach(status.changes, id: \.path) { change in
                HStack(alignment: .firstTextBaseline) {
                    Text(D(change.path)).font(.body.monospaced()).textSelection(.enabled)
                    Text(GitText.kind(change.kind)).foregroundStyle(.secondary)
                    if !change.leyline { Text(LG("not a Leyline file")).font(.caption).foregroundStyle(.secondary) }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .accessibilityIdentifier("git.changes")
    }

    private func commits(_ title: String, _ list: [GitCommitSummary], total: UInt32, empty: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            if list.isEmpty { Text(empty).foregroundStyle(.secondary) }
            ForEach(list, id: \.id) { commit in
                Text(GitText.commitLine(commit)).textSelection(.enabled)
            }
            if total > UInt32(list.count) {
                Text(LGf("and %lld more", Int64(total) - Int64(list.count))).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let busy = model.busy, busy != .reading {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(model.cancelling ? LG("Cancelling…") : busy.words)
                        .accessibilityIdentifier("git.progress")
                    Spacer()
                    if busy.cancellable {
                        Button(LG("Cancel")) { model.cancel() }
                            .disabled(model.cancelling)
                            .accessibilityIdentifier("git.cancel")
                    }
                }
            } else if let notice = model.notice {
                Text(notice).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("git.notice")
            }
            HStack {
                Button(LG("Check for Changes")) { Task { await model.fetch() } }
                    .help(LG("Read which changes wait on the server. Nothing in the workspace changes."))
                    .accessibilityIdentifier("git.fetch")
                Button(LG("Get Changes")) { Task { await model.pull() } }
                    .help(LG("Bring the changes from others into this workspace."))
                    .accessibilityIdentifier("git.pull")
                Spacer()
                Button(LG("Add to History…")) { Task { await model.commit() } }
                    .accessibilityIdentifier("git.commit")
                Button(LG("Send…")) { Task { await model.push() } }
                    .accessibilityIdentifier("git.push")
            }
            .disabled(model.busy != nil || model.availability != .ready)
        }
        .padding(12)
    }
}

extension GitWorkspaceModel {
    /// Change… in the git window: asks for the author again.
    func changeAuthor() async {
        let (alert, fields) = Self.authorAlert(local)
        Self.debugAuthorFields = fields
        let answer = Alerts.index(await Alerts.run(alert, in: sheetWindow))
        Self.debugAuthorFields = nil
        guard answer == 0 else { return }
        _ = await setAuthor(name: fields.name.stringValue, email: fields.email.stringValue)
    }
}

/// An HTTPS server takes an access token and no key: whether one is kept
/// for its host, and the step that adds or changes it (`GitHTTPS.tokenStep`).
/// The token itself is never read back.
private struct GitTokenRow: View {
    let url: String
    let model: GitWorkspaceModel
    @State private var kept: Bool?

    private var host: String {
        guard let view = try? gitRemoteView(url: url) else { return D(GitRules.shownURL(url)) }
        return view.port.map { "\(D(view.host)):\($0)" } ?? D(view.host)
    }

    var body: some View {
        LabeledContent(LG("Access token")) {
            HStack {
                Text(kept.map { $0 ? LGf("Saved for %@", host) : LG("None") } ?? "")
                    .accessibilityIdentifier("git.token.state")
                Spacer()
                Button(kept == true ? LG("Change Token…") : LG("Add Token…")) {
                    Task {
                        _ = await GitHTTPS.tokenStep(for: url, in: model.sheetWindow)
                        await read()
                    }
                }
                .accessibilityIdentifier("git.key.choose")
            }
        }
        // Read again after each operation, which may have asked for one.
        .task(id: "\(url) \(model.busy == nil)") { await read() }
    }

    private func read() async {
        let url = url
        let keychain = LoginsHub.keychain
        kept = await offMain { try? gitTokenKept(keychain: keychain, url: url) }
    }
}

/// One git window per workspace, like the check report.
@MainActor
final class GitWindows {
    static let shared = GitWindows()
    private var windows: [UUID: NSWindow] = [:]

    func show(_ workspace: LoadedWorkspace) {
        let model = GitModels.shared.model(workspace.id)
        if let window = windows[workspace.id] {
            AppActivation.show(window)
            Task { await model.refresh() }
            return
        }
        let host = NSHostingController(rootView: GitWindowView(model: model))
        host.sizingOptions = []
        let window = NSWindow(contentViewController: host)
        window.title = LGf("Sync Details — %@", workspace.name)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 640, height: 640))
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("Git")
        window.identifier = NSUserInterfaceItemIdentifier("git.window")
        model.window = window
        windows[workspace.id] = window
        AppActivation.show(window)
        DebugBridge.log("git window shown")
        Task { await model.refresh() }
    }

    func window(_ id: UUID) -> NSWindow? { windows[id] }

    func close(_ id: UUID) {
        windows[id]?.close()
        windows[id] = nil
        GitMergeSheets.shared.close(id)
        GitModels.shared.close(id)
    }
}
