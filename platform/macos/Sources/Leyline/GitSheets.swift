import AppKit
import LeylineFFI
import LeylineKit
import SwiftUI

/// Shows a SwiftUI view as a sheet of the git window and waits until it
/// ends. HIG, Sheets: a sheet for a short flow that belongs to its window,
/// with Cancel, and Escape to leave.
@MainActor
enum GitSheet {
    static func run<V: View>(_ view: (@escaping () -> Void) -> V, title: String, identifier: String,
                             size: NSSize, on parent: NSWindow?) async {
        let sheet = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
                             backing: .buffered, defer: false)
        sheet.title = title
        sheet.identifier = NSUserInterfaceItemIdentifier(identifier)
        // Swift holds the window; a window released on close as well was
        // freed twice.
        sheet.isReleasedWhenClosed = false
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            var ended = false
            let close = {
                guard !ended else { return }
                ended = true
                if let parent = sheet.sheetParent { parent.endSheet(sheet) } else { sheet.close() }
                done.resume()
            }
            let host = NSHostingController(rootView: view(close))
            host.sizingOptions = []
            sheet.contentViewController = host
            sheet.setContentSize(size)
            if let parent {
                parent.beginSheet(sheet)
            } else {
                sheet.center()
                AppActivation.show(sheet)
            }
        }
    }
}

// MARK: - Commit

/// The commit sheet (ADR 0025, section 4): every change, Leyline's files
/// checked, others unchecked and marked; the person's message, with a first
/// line that names the changed objects; the author, asked the first time.
@MainActor
@Observable
final class CommitSheetModel {
    struct Row: Identifiable, Equatable {
        let change: GitChangeInfo
        var checked: Bool
        var id: String { change.path }
    }

    var rows: [Row]
    var message: String
    var name: String
    var email: String
    let needsAuthor: Bool
    let workspaceName: String
    /// The answer: `true` for Commit.
    private(set) var committed = false

    init(status: GitStatusInfo, local: GitLocalInfo?, workspaceName: String) {
        // Unmerged files belong to the merge sheet; Finish commits them.
        let changes = status.changes.filter { $0.kind != .unmerged }
        rows = changes.map { Row(change: $0, checked: $0.leyline) }
        name = local?.authorName ?? ""
        email = local?.authorEmail ?? ""
        needsAuthor = local?.authorName == nil || local?.authorEmail == nil
        self.workspaceName = workspaceName
        message = ""
        message = suggestion
    }

    var checked: [String] { rows.filter(\.checked).map(\.change.path) }

    /// The first line Leyline suggests: the objects of the checked files.
    var suggestion: String {
        let names = GitRules.objectNames(checked).map(D)
        switch names.count {
        case 0: return ""
        case 1: return LGf("Update %@", names[0])
        case 2, 3: return LGf("Update %@", ListFormatter.localizedString(byJoining: names))
        default: return LGf("Update %@ and %lld more", names.prefix(2).joined(separator: ", "), Int64(names.count - 2))
        }
    }

    var othersChecked: Bool { rows.contains { $0.checked && !$0.change.leyline } }

    var canCommit: Bool {
        !checked.isEmpty && !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (!needsAuthor || (!name.trimmingCharacters(in: .whitespaces).isEmpty && !email.trimmingCharacters(in: .whitespaces).isEmpty))
    }

    func setChecked(_ path: String, _ on: Bool) -> Bool {
        guard let index = rows.firstIndex(where: { $0.change.path == path }) else { return false }
        rows[index].checked = on
        return true
    }

    var close: () -> Void = {}

    func commit() {
        guard canCommit else { return }
        committed = true
        close()
    }

    func cancel() { close() }

    var debugState: String {
        "rows=\(rows.map { "\($0.change.path):\($0.checked ? "on" : "off"):\($0.change.leyline ? "leyline" : "other")" }) "
            + "messageLines=\(message.split(separator: "\n").count) suggestion=\(message.hasPrefix(suggestion) && !suggestion.isEmpty) "
            + "needsAuthor=\(needsAuthor) canCommit=\(canCommit)"
    }
}

struct CommitSheetView: View {
    @Bindable var model: CommitSheetModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(LGf("Add Changes to the History of %@", model.workspaceName)).font(.headline)
            Text(LG("These changes stay on this computer until you send them. Leyline adds only the files you check."))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List {
                ForEach($model.rows) { $row in
                    Toggle(isOn: $row.checked) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(D(row.change.path)).font(.body.monospaced())
                            Text(row.change.leyline ? GitText.kind(row.change.kind)
                                : GitText.kind(row.change.kind) + " · " + LG("Not a Leyline file: not checked for secrets"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel(row.change.leyline ? LGf("%@, %@", D(row.change.path), GitText.kind(row.change.kind))
                        : LGf("%@, %@, not a Leyline file, not checked for secrets", D(row.change.path), GitText.kind(row.change.kind)))
                    .accessibilityIdentifier("git.commit.file.\(row.change.path)")
                }
            }
            .frame(minHeight: 140)
            .accessibilityIdentifier("git.commit.files")
            if model.othersChecked {
                Label(LG("You checked files that are not Leyline’s. Leyline did not check them for secrets."), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("git.commit.othersWarning")
            }
            Text(LG("Description")).font(.subheadline)
            TextEditor(text: $model.message)
                .font(.body)
                .frame(minHeight: 70)
                .border(Color(nsColor: .separatorColor))
                .accessibilityLabel(LG("Description of the changes"))
                .accessibilityIdentifier("git.commit.message")
            if model.needsAuthor {
                Text(LG("Author, kept for this workspace on this computer. Everyone who gets these changes sees it."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    TextField(LG("Name"), text: $model.name)
                        .accessibilityIdentifier("git.commit.authorName")
                    TextField(LG("E-mail address"), text: $model.email)
                        .accessibilityIdentifier("git.commit.authorEmail")
                }
            } else {
                Text(LGf("Author: %@ <%@>", D(model.name), D(model.email)))
                    .font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("git.commit.author")
            }
            HStack {
                Spacer()
                Button(LG("Cancel")) { model.cancel() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("git.commit.cancel")
                Button(LG("Add")) { model.commit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canCommit)
                    .accessibilityIdentifier("git.commit.confirm")
            }
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 460)
    }
}

// MARK: - Push

/// The push sheet (ADR 0025, section 5): the remote's name, its URL without
/// credentials, its host in large type, the branch, the commits and files
/// that leave, who may get them, and the person's own description. No
/// button is the default, so Return never pushes.
@MainActor
@Observable
final class PushSheetModel {
    let sheet: PushSheet
    let remoteName: String
    private(set) var approved = false
    var close: () -> Void = {}

    init(sheet: PushSheet, remoteName: String) {
        self.sheet = sheet
        self.remoteName = remoteName
    }

    var hostLine: String {
        sheet.port.map { "\(D(sheet.host)):\($0)" } ?? D(sheet.host)
    }

    func push() {
        approved = true
        close()
    }

    func cancel() { close() }

    var debugState: String {
        "host=\(sheet.host) url=\(sheet.shownUrl) remote=\(sheet.remote) branch=\(sheet.remoteBranch) commits=\(sheet.commitCount) "
            + "files=\(sheet.files.map(\.path)) pushedBefore=\(sheet.pushedBefore) audience=\(sheet.audience != nil) "
            + "key=\(sheet.keyFingerprint ?? "-")"
    }
}

struct PushSheetView: View {
    let model: PushSheetModel

    var body: some View {
        let sheet = model.sheet
        VStack(alignment: .leading, spacing: 10) {
            Text(LG("Send to")).font(.headline)
            Text(model.hostLine)
                .font(.system(size: 28, weight: .semibold))
                .textSelection(.enabled)
                .accessibilityLabel(LGf("Host: %@", model.hostLine))
                .accessibilityIdentifier("git.push.host")
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow {
                    Text(LG("Remote")).foregroundStyle(.secondary)
                    Text(D(sheet.remote)).textSelection(.enabled)
                }
                GridRow {
                    Text(LG("URL")).foregroundStyle(.secondary)
                    Text(D(sheet.shownUrl)).font(.body.monospaced()).textSelection(.enabled)
                        .accessibilityIdentifier("git.push.url")
                }
                GridRow {
                    Text(LG("Branch")).foregroundStyle(.secondary)
                    Text(LGf("%@ on the remote", D(sheet.remoteBranch)))
                }
                if let key = sheet.keyFingerprint {
                    GridRow {
                        Text(LG("Key")).foregroundStyle(.secondary)
                        Text(D(key)).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
            }
            Text(LG("Everyone who can read this repository on this host, now or later, may get these changes. Leyline cannot see who that is."))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("git.push.audienceSentence")
            if let audience = sheet.audience {
                Text(LGf("Who reads it, as you described: %@", D(audience)))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("git.push.audience")
            }
            if !sheet.pushedBefore {
                Label(LGf("This workspace never sent to %@ from this computer. Leyline asks once more.", model.hostLine), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            List {
                Section(LGf("Changes that leave (%lld)", Int64(sheet.commitCount))) {
                    ForEach(sheet.commits, id: \.id) { commit in
                        Text(GitText.commitLine(commit)).textSelection(.enabled)
                    }
                    if sheet.commitCount > UInt32(sheet.commits.count) {
                        Text(LGf("and %lld more", Int64(sheet.commitCount) - Int64(sheet.commits.count))).foregroundStyle(.secondary)
                    }
                }
                Section(LGf("Files they change (%lld)", Int64(sheet.files.count))) {
                    ForEach(sheet.files, id: \.path) { file in
                        Text(D(file.path) + " — " + GitText.kind(file.kind)).font(.body.monospaced())
                    }
                }
            }
            .accessibilityIdentifier("git.push.list")
            HStack {
                Spacer()
                Button(LG("Cancel")) { model.cancel() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("git.push.cancel")
                Button(LG("Send")) { model.push() }
                    .accessibilityIdentifier("git.push.confirm")
            }
        }
        .padding(20)
        .frame(minWidth: 540, minHeight: 520)
    }
}
