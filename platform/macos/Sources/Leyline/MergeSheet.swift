import AppKit
import LeylineFFI
import LeylineKit
import SwiftUI

/// The merge sheet (ADR 0033, section 10): what was combined by itself, a
/// choice for each place both sides changed, the result, the problems of
/// Leyline's check and one click on Finish. Reading the plan and the preview
/// writes nothing; nothing is chosen for the person. Files that are not
/// Leyline's are chosen in the old side by side view (`GitMergeView`), in
/// the same sheet.
@MainActor
@Observable
final class MergeSheetModel {
    let git: GitWorkspaceModel
    private(set) var state: MergeSheetState?
    /// The name of each file's object or note, by path.
    private(set) var names: [String: String] = [:]
    /// Why the sheet shows something else than a moment ago.
    private(set) var notice: String?
    /// Finish or Abort runs now.
    private(set) var working = false
    /// The old view, while the person chooses files by hand.
    private(set) var byHand: GitMergeModel?
    /// The sheet itself: alerts of its steps belong to it.
    weak var window: NSWindow?
    var close: () -> Void = {}

    init(git: GitWorkspaceModel) { self.git = git }

    // MARK: Reading

    /// Runs a call that writes nothing, in the queue of saves. `nil` when
    /// the repository does not open.
    private func read<T: Sendable>(_ work: @escaping @Sendable (GitRepo) throws -> T) async -> Result<T, GitFailure>? {
        guard let repo = await git.openRepoQuietly() else { return nil }
        return await NoteWrites.shared.git { try work(repo) }
    }

    /// Reads the plan again, keeping the choices whose places are as they
    /// were, then the preview.
    func load() async {
        let result = await read { repo in (try repo.mergePlan(), try repo.conflicts()) }
        switch result {
        case let .success((plan, files)):
            for file in files {
                let text = file.ours?.text ?? file.theirs?.text ?? file.base?.text
                names[file.path] = MergeNames.name(in: text) ?? Self.fileName(file.path)
            }
            if state != nil { state?.replace(plan: plan) } else { state = MergeSheetState(plan: plan) }
            DebugBridge.log("git merge files=\(plan.files.map(\.path)) choices=\(state?.choices.count ?? 0) byHand=\(state?.byHand.count ?? 0)")
            if let byHand, state?.byHand.isEmpty == true { backFromHand(byHand) }
            await preview()
        case .failure(.NotMerging):
            state = nil
            DebugBridge.log("git merge none")
            close()
        case let .failure(failure):
            unreadable(failure)
        case nil:
            notice = git.refusal ?? LG("Sync is off for this workspace")
        }
    }

    /// The result and the check for the choices as they are.
    func preview() async {
        guard let state else { return }
        let token = state.plan.token
        let picks = state.picked
        let result = await read { repo in try repo.mergePreview(token: token, picks: picks) }
        // A later choice or a new plan has its own preview.
        guard self.state?.plan.token == token, self.state?.picked == picks else { return }
        switch result {
        case let .success(preview):
            self.state?.set(preview: preview, for: picks)
            DebugBridge.log("git merge preview \(debugState)")
        case .failure(.SheetOutOfDate):
            await outOfDate()
        case let .failure(failure):
            unreadable(failure)
        case nil:
            break
        }
    }

    /// A read that failed is said in the sheet, not in an alert: it runs
    /// after a choice, not after a question.
    private func unreadable(_ failure: GitFailure) {
        notice = LGf("The changes cannot be combined now. %@", GitText.failure(failure))
        DebugBridge.log("git merge unreadable \(GitWorkspaceModel.code(failure))")
    }

    /// The repository is not as the sheet shows it: show it as it is.
    private func outOfDate() async {
        notice = LG("Something changed since this was shown. Look again before you finish.")
        DebugBridge.log("git merge out of date")
        await load()
    }

    // MARK: The person's steps

    func pick(_ id: UInt32, _ side: MergeSide) {
        guard !working else { return }
        notice = nil
        state?.pick(id, side)
        DebugBridge.log("git merge picked \(id) \(side)")
        Task { await preview() }
    }

    /// Finish: the core checks the plan, the choices and the merged result
    /// again before it writes anything.
    func finish() async {
        guard let state, state.canFinish, !working else { return }
        let token = state.plan.token
        let picks = state.picked
        working = true
        defer { working = false }
        let result = await git.perform(.merge, warn: true, in: window) { repo, logins -> (String, ReadWorkspace) in
            let done = try repo.finishMergePlan(token: token, picks: picks, logins: logins)
            return (done.commit, ReadWorkspace(done.workspace))
        }
        switch result {
        case let .success((commit, read)):
            git.replace(with: read)
            git.setNotice(LG("The changes are combined. Send… shares the result."))
            DebugBridge.log("git merge finished \(commit)")
            close()
            GitMergeSheets.shared.forget(git.workspaceID)
            await git.refresh()
        case .failure(.SheetOutOfDate):
            await outOfDate()
        case let .failure(failure):
            DebugBridge.log("git merge not finished \(GitWorkspaceModel.code(failure))")
            await git.tell(LG("The changes are not combined yet"), GitText.failure(failure), in: window)
            await load()
        case nil:
            break
        }
    }

    /// Reads again after the person dealt with a file that another program
    /// changed.
    func checkAgain() {
        guard !working else { return }
        notice = nil
        Task { await load() }
    }

    /// `git merge --abort` after a confirmation: the choices are lost, and
    /// so is a change that another program made to a file of the merge; no
    /// commit is. It is destructive and never the default.
    func abort() async {
        guard !working else { return }
        // Read now: a file may have been changed since the sheet was.
        await preview()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = LG("Stop combining?")
        alert.informativeText = LG("The workspace goes back to how it was before you got the changes. What you chose here is lost. The changes from others stay on the server, and you can get them again.")
        if let edited = state?.edited, !edited.isEmpty {
            alert.informativeText += "\n\n" + LGf("A change that another program made to %@ is lost too. Copy it first.", GitText.list(edited))
        }
        alert.addButton(withTitle: LG("Cancel")).keyEquivalent = "\u{1b}"
        let stop = alert.addButton(withTitle: LG("Stop Combining"))
        stop.keyEquivalent = ""
        stop.hasDestructiveAction = true
        guard Alerts.index(await Alerts.run(alert, in: window)) == 1 else { return }
        working = true
        defer { working = false }
        let result = await git.perform(.merge, warn: true, in: window) { repo, _ in ReadWorkspace(try repo.abortMerge()) }
        switch result {
        case let .success(read):
            git.replace(with: read)
            git.setNotice(LG("Combining stopped. The workspace is as it was before you got the changes."))
            DebugBridge.log("git merge aborted")
            close()
            GitMergeSheets.shared.forget(git.workspaceID)
            await git.refresh()
        case let .failure(failure):
            await git.tell(LG("Combining was not stopped"), GitText.failure(failure), in: window)
        case nil:
            break
        }
    }

    // MARK: Files that are not Leyline's

    func chooseByHand() async {
        guard let paths = state?.byHand, !paths.isEmpty else { return }
        let model = GitMergeModel(git: git, paths: Set(paths))
        model.window = window
        model.saved = { [weak self] in await self?.load() }
        byHand = model
        DebugBridge.log("git merge by hand paths=\(paths)")
        await model.load()
    }

    func backFromHand(_ model: GitMergeModel) {
        guard byHand === model else { return }
        byHand = nil
    }

    // MARK: Words

    static func fileName(_ path: String) -> String {
        D(((path as NSString).lastPathComponent as NSString).deletingPathExtension)
    }

    func name(_ path: String) -> String { D(names[path] ?? Self.fileName(path)) }

    /// Where in the object or note a change is, in words.
    static func place(_ place: MergePlace) -> String {
        switch place.kind {
        case .field where !place.name.hasPrefix("(body)"):
            return ObjectText.field(place.name)
        case .field, .section:
            return MergeNames.heading(place.name).map { LGf("Section “%@”", D($0)) } ?? LG("Text before the first heading")
        case .object: return LG("The whole object")
        case .note: return LG("The whole note")
        case .file: return LG("The whole file")
        }
    }

    static func by(_ by: MergeChangedBy, _ place: String) -> String {
        switch by {
        case .mine: LGf("%@ (yours)", place)
        case .theirs: LGf("%@ (from others)", place)
        case .both: LGf("%@ (both, the same)", place)
        }
    }

    func combinedLine(_ row: MergeCombinedRow) -> String {
        LGf("%@: %@", name(row.path), row.items.map { Self.by($0.by, Self.place($0.place)) }.joined(separator: ", "))
    }

    static func why(_ why: MergeChoiceWhy) -> String {
        switch why {
        case .bothChanged: LG("Both sides changed it")
        case .deletedAndChanged: LG("One side removed it, the other changed it")
        case .bothAdded: LG("Both sides added it, differently")
        }
    }

    /// What still stands between the person and Finish.
    var status: String {
        guard let state else { return LG("Reading the changes…") }
        if state.open > 0 { return LGf("%lld places to choose", Int64(state.open)) }
        if !state.byHand.isEmpty { return LGf("%lld files to choose by hand", Int64(state.byHand.count)) }
        if !state.previewIsCurrent { return LG("Checking the result…") }
        if !state.unfit.isEmpty || !state.problems.isEmpty || !state.edited.isEmpty { return LG("The result cannot be saved yet") }
        return LG("Ready to finish")
    }

    /// For the Debug bridge: counts, ids, paths and sides, never a text.
    var debugState: String {
        guard let state else { return "none" }
        let choices = state.choices.map { "\($0.id):\($0.choice.place.name):\(state.picks[$0.id].map { "\($0)" } ?? "-")" }
        return "files=\(state.plan.files.map(\.path)) choices=\(choices) open=\(state.open) byHand=\(state.byHand) "
            + "combined=\(state.combined.map { $0.items.count }) unfit=\(state.unfit) problems=\(state.problems.count) "
            + "current=\(state.previewIsCurrent) canFinish=\(state.canFinish) view=\(byHand == nil ? "plan" : "byHand") edited=\(state.edited)"
    }
}

struct MergeSheetView: View {
    @Bindable var model: MergeSheetModel

    var body: some View {
        if let byHand = model.byHand {
            GitMergeView(model: byHand) { model.backFromHand(byHand) }
        } else {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        header
                        if let state = model.state {
                            problems(state)
                            choices(state)
                            byHandFiles(state)
                            combined(state)
                            results(state)
                        } else if model.notice == nil {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                footer
            }
            .frame(minWidth: 640, minHeight: 480)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(LGf("Combine Changes in %@", model.git.workspaceName))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(model.state?.choices.isEmpty == true
                ? LG("No place was changed by both sides. Look at what was combined, then finish.")
                : LG("Choose what to keep where both sides changed the same thing. The rest is already combined."))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let notice = model.notice {
                warning(notice).accessibilityIdentifier("git.merge.notice")
            }
        }
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
    }

    /// A warning as text with a sign, never colour alone.
    private func warning(_ text: String) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        } icon: {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
        }
    }

    @ViewBuilder
    private func problems(_ state: MergeSheetState) -> some View {
        if !state.edited.isEmpty {
            ForEach(state.edited, id: \.self) { path in
                warning(LGf("Another program changed %1$@ (%2$@) while these changes waited, so Finish would write over it. Copy that change to another place first. Then undo it in the file and choose Check Again, or choose Stop Combining and get the changes again.", model.name(path), D(path)))
                    .accessibilityIdentifier("git.merge.edited")
            }
            Button(LG("Check Again")) { model.checkAgain() }
                .disabled(model.working)
                .accessibilityIdentifier("git.merge.checkAgain")
        }
        ForEach(state.unfit, id: \.self) { path in
            warning(LGf("These choices do not fit together in %@. Choose differently, for example keep the same side for every place there.", model.name(path)))
                .accessibilityIdentifier("git.merge.unfit")
        }
        if !state.problems.isEmpty {
            warning(GitText.checkFailed(state.problems)).accessibilityIdentifier("git.merge.problems")
        }
    }

    @ViewBuilder
    private func choices(_ state: MergeSheetState) -> some View {
        ForEach(state.choices) { row in
            VStack(alignment: .leading, spacing: 6) {
                title(LGf("%@ — %@", model.name(row.path), MergeSheetModel.place(row.choice.place)))
                Text(MergeSheetModel.why(row.choice.why)).font(.callout).foregroundStyle(.secondary)
                MergeVersionsView(choice: row.choice)
                // No side is selected until the person selects one.
                Picker(selection: Binding(get: { state.picks[row.id] }, set: { side in
                    if let side { model.pick(row.id, side) }
                })) {
                    Text(LG("Keep yours")).tag(MergeSide?.some(.mine))
                    Text(LG("Keep from others")).tag(MergeSide?.some(.theirs))
                } label: {
                    Text(LGf("Choice for %@", LGf("%@ — %@", model.name(row.path), MergeSheetModel.place(row.choice.place))))
                }
                .labelsHidden()
                .pickerStyle(.radioGroup)
                .horizontalRadioGroupLayout()
                .disabled(model.working)
                .accessibilityIdentifier("git.merge.choice.\(row.id)")
            }
        }
    }

    /// The result of a file, as it will be saved.
    private func box(_ text: String, height: CGFloat) -> some View {
        ScrollView {
            Text(SafeText.block(text)).font(.body.monospaced()).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .mergeBox(height: height)
    }

    @ViewBuilder
    private func byHandFiles(_ state: MergeSheetState) -> some View {
        if !state.byHand.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                title(LG("Files that Leyline does not combine"))
                ForEach(state.byHand, id: \.self) { path in
                    Text(LGf("%@ is not a file Leyline can combine.", D(path)))
                        .textSelection(.enabled)
                }
                Button(LG("Choose by Hand…")) { Task { await model.chooseByHand() } }
                    .accessibilityIdentifier("git.merge.byHand")
            }
        }
    }

    @ViewBuilder
    private func combined(_ state: MergeSheetState) -> some View {
        if !state.combined.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                title(LG("Combined"))
                ForEach(state.combined) { row in
                    Text(model.combinedLine(row))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("git.merge.combined")
        }
    }

    @ViewBuilder
    private func results(_ state: MergeSheetState) -> some View {
        let files = state.plan.files.filter { $0.byHand == nil }
        if !files.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                title(LG("Result"))
                ForEach(files, id: \.path) { file in
                    DisclosureGroup(model.name(file.path)) {
                        let result = state.result(file.path)
                        switch result?.kind {
                        case .text: box(result?.text ?? "", height: 180)
                        case .deleted: Text(LG("The file is removed.")).foregroundStyle(.secondary)
                        case .open, nil: Text(LG("Choose first.")).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("git.merge.result")
        }
    }

    private var footer: some View {
        HStack {
            Button(LG("Stop Combining…")) { Task { await model.abort() } }
                .disabled(model.working)
                .accessibilityIdentifier("git.merge.abort")
            Spacer()
            if model.working { ProgressView().controlSize(.small) }
            Text(model.status)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("git.merge.status")
            // HIG, Sheets: a way out that changes nothing. The changes keep
            // waiting, and the choices stay for the next time.
            Button(LG("Not Now")) { model.close() }
                .keyboardShortcut(.cancelAction)
                .disabled(model.working)
                .accessibilityIdentifier("git.merge.later")
            Button(LG("Finish")) { Task { await model.finish() } }
                .keyboardShortcut(.defaultAction)
                .disabled(model.state?.canFinish != true || model.working || model.git.busy != nil)
                .accessibilityIdentifier("git.merge.finish")
        }
        .padding(12)
    }
}

/// The three versions of a choice: the words before, this computer's and the
/// remote's, with what differs from before marked by a sign and by the line
/// through or under the words, never by colour alone. Long unchanged runs are
/// folded, and each box starts at its first change.
struct MergeVersionsView: View {
    let choice: MergeChoiceInfo
    @State private var all = false

    var body: some View {
        let compared = VersionComparison(base: choice.base, mine: choice.mine, theirs: choice.theirs, all: all)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                version("before", LG("Before"), compared.before, missing: LG("Not there"), signs: false)
                version("mine", LG("Yours"), compared.mine, missing: LG("Removed"), signs: compared.compared)
                version("theirs", LG("From others"), compared.theirs, missing: LG("Removed"), signs: compared.compared)
            }
            if compared.folds {
                Button(all ? LG("Show Less") : LG("Show All")) {
                    all.toggle()
                    DebugBridge.log("git merge show all \(choice.id) \(all)")
                }
                .controlSize(.small)
                .accessibilityIdentifier("git.merge.showAll.\(choice.id)")
            }
        }
    }

    private func version(_ id: String, _ title: String, _ column: DiffColumn?, missing: String, signs: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout.weight(.medium))
            if column?.onlyEndings == true {
                Text(LG("Only the line endings differ")).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            box(column, missing: missing, signs: signs)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("git.merge.\(id).\(choice.id)")
    }

    private func box(_ column: DiffColumn?, missing: String, signs: Bool) -> some View {
        // Long lines wrap, so the difference is in sight without scrolling
        // sideways in each of the three boxes.
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let column {
                        ForEach(column.rows) { row in line(row, signs: signs).id(row.id) }
                    } else {
                        Text(missing).foregroundStyle(.secondary)
                    }
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear { show(column?.start, proxy) }
            .onChange(of: column) { _, new in show(new?.start, proxy) }
        }
        .mergeBox(height: 190)
    }

    /// After the rows are laid out: a row cannot be scrolled to before.
    private func show(_ row: Int?, _ proxy: ScrollViewProxy) {
        guard let row, row > 0 else { return }
        Task { @MainActor in proxy.scrollTo(row, anchor: .top) }
    }

    @ViewBuilder
    private func line(_ row: DiffRow, signs: Bool) -> some View {
        switch row.content {
        case let .gap(count):
            Text(LGf("%lld unchanged lines", Int64(count)))
                .font(.callout).foregroundStyle(.secondary)
                .padding(.vertical, 2)
        case let .line(kind, spans):
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if signs {
                    Text(verbatim: kind == .added ? "+" : kind == .removed ? "\u{2212}" : " ")
                        .font(.body.monospaced().weight(.bold))
                }
                Text(Self.styled(kind, spans)).font(.body.monospaced()).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 2)
            .background(kind == .added ? Color.green.opacity(0.18) : kind == .removed ? Color.red.opacity(0.18) : .clear)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityLabel(Self.spoken(kind, spans))
        }
    }

    /// Changed words of an added line are underlined, of a removed one struck
    /// through.
    static func styled(_ kind: DiffRow.Kind, _ spans: [DiffSpan]) -> AttributedString {
        var out = AttributedString()
        for span in spans {
            var part = AttributedString(SafeText.block(span.text))
            if span.changed, kind == .added { part.underlineStyle = .single }
            if span.changed, kind == .removed { part.strikethroughStyle = .single }
            out += part
        }
        // An empty line keeps its height.
        if out.characters.isEmpty { out = AttributedString(" ") }
        return out
    }

    /// What VoiceOver says for a line: the sign and the marks in words.
    static func spoken(_ kind: DiffRow.Kind, _ spans: [DiffSpan]) -> String {
        let text = SafeText.line(spans.map(\.text).joined())
        let words = spans.filter { $0.changed && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { SafeText.line($0.text).trimmingCharacters(in: .whitespaces) }
            .joined(separator: ", ")
        let line = switch kind {
        case .same: text
        case .added: LGf("Added: %@", text)
        case .removed: LGf("Removed: %@", text)
        }
        return words.isEmpty || kind == .same ? line : LGf("%@. Changed words: %@", line, words)
    }
}

private extension View {
    /// A box of text in the merge sheet.
    func mergeBox(height: CGFloat) -> some View {
        frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: height)
            .defaultScrollAnchor(.topLeading)
            .background(Color(nsColor: .textBackgroundColor))
            .border(Color(nsColor: .separatorColor))
    }
}

/// One merge sheet per workspace, on the window the step came from.
@MainActor
final class GitMergeSheets {
    static let shared = GitMergeSheets()
    private var windows: [UUID: NSWindow] = [:]
    private(set) var models: [UUID: MergeSheetModel] = [:]

    /// Shows the sheet, with the choices made before if it was closed. It
    /// returns when the plan is read, not when the sheet closes.
    func show(_ git: GitWorkspaceModel) async {
        let id = git.workspaceID
        let model = models[id] ?? MergeSheetModel(git: git)
        models[id] = model
        if let window = windows[id], window.isVisible {
            AppActivation.show(window.sheetParent ?? window)
            await model.load()
            return
        }
        let parent = git.sheetWindow
        let host = NSHostingController(rootView: MergeSheetView(model: model))
        host.sizingOptions = []
        let size = NSSize(width: 860, height: 640)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.title = LG("Combine Changes")
        window.identifier = NSUserInterfaceItemIdentifier("git.merge.window")
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        window.setContentSize(size)
        model.window = window
        model.close = { [weak window] in
            guard let window else { return }
            if let parent = window.sheetParent { parent.endSheet(window) } else { window.close() }
            DebugBridge.log("git merge sheet closed")
        }
        windows[id] = window
        if let parent, parent.isVisible {
            parent.beginSheet(window, completionHandler: nil)
        } else {
            window.center()
            AppActivation.show(window)
        }
        await model.load()
    }

    func model(_ id: UUID) -> MergeSheetModel? { models[id] }

    /// The merge ended: the next one starts without choices.
    func forget(_ id: UUID) {
        windows[id] = nil
        models[id] = nil
    }

    func close(_ id: UUID) {
        models[id]?.close()
        forget(id)
    }
}
