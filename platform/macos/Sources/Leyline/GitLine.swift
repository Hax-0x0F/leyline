import AppKit
import LeylineFFI
import LeylineKit

// The status line of a git workspace in the sidebar (ADR 0029, section 4):
// one row under the workspace's header that says where the workspace stands
// and offers the one next step. HIG, Sidebars: it is a row, not a toolbar
// item, and the Sync menu keeps every command.

/// What the line is about, in the order that wins when several are true.
enum GitLineState: Equatable {
    case reading
    case noProgram
    case refused(GitFailure)
    /// The branch has no upstream: saves are committed, nothing is fetched
    /// or sent.
    case noServer
    case busy(GitBusy)
    case merging
    case needsAuthor
    case notCommitted(GitFailure)
    /// Both sides have changes: Get Changes brings them together.
    case diverged
    /// New commits wait for files with uncommitted changes.
    case waitingForFiles
    case serverChanges
    /// A git without the security fix: nothing is fetched by itself.
    case oldGit
    /// A fetch stopped on something only the person can answer.
    case stopped(GitFailure)
    /// Leyline's files with changes that no commit took, such as saves
    /// whose commit failed or waited when the app quit. Read from the
    /// status, so they never vanish from the line.
    case uncommitted(Int)
    case notSent(Int)
    case fetching
    case offline(Date?)
    case synced(Date?)

    /// A code for the Debug bridge, without any text.
    var code: String {
        switch self {
        case .reading: "reading"
        case .noProgram: "noProgram"
        case .refused: "refused"
        case .noServer: "noServer"
        case let .busy(busy): "busy:\(busy)"
        case .merging: "merging"
        case .needsAuthor: "needsAuthor"
        case .notCommitted: "notCommitted"
        case let .uncommitted(count): "uncommitted:\(count)"
        case .diverged: "diverged"
        case .waitingForFiles: "waitingForFiles"
        case .serverChanges: "serverChanges"
        case .oldGit: "oldGit"
        case .stopped: "stopped"
        case let .notSent(count): "notSent:\(count)"
        case .fetching: "fetching"
        case .offline: "offline"
        case .synced: "synced"
        }
    }
}

/// What the line reads, as plain values, so the order of its states can be
/// tested without git.
struct GitLineFacts: Equatable {
    var availability: GitWorkspaceModel.Availability = .unknown
    var busy: GitBusy?
    var status: GitStatusInfo?
    /// The counts in words (`sync_counts`). `nil` until they were read.
    var counts: SyncCountsInfo?
    var lacksFix = false
    var queued = 0
    var waitingForAuthor = false
    var commitStop: GitFailure?
    /// The stop that paused the fetch by itself, if one did.
    var pausedBy: GitFailure?
    var syncing = false
    var offline = false
    var lastFetch: Date?
    var waitingPaths: [String] = []

    @MainActor
    static func live(_ id: UUID) -> GitLineFacts {
        let model = GitModels.shared.model(id)
        let auto = GitAutos.shared.existing(id)
        return GitLineFacts(
            availability: model.availability, busy: model.busy, status: model.status, counts: model.counts,
            lacksFix: model.version?.lacksSecurityFix ?? false,
            queued: auto?.queue.count ?? 0, waitingForAuthor: auto?.waitingForAuthor ?? false,
            commitStop: auto?.commitStop,
            pausedBy: auto?.paused == true ? auto?.lastStop : nil,
            syncing: auto?.syncing ?? false, offline: auto?.offline ?? false,
            lastFetch: auto?.lastFetch, waitingPaths: auto?.waitingPaths ?? [])
    }

    var state: GitLineState {
        switch availability {
        case .unknown, .plainFolder, .file, .above: return .reading
        case .noProgram: return .noProgram
        case let .refused(failure):
            // A repository without a server still commits, so a commit that
            // waits for an author comes first.
            if case .NoUpstream = failure { return waitingForAuthor && queued > 0 ? .needsAuthor : .noServer }
            return .refused(failure)
        case .ready: break
        }
        if let busy { return .busy(busy) }
        guard let status else { return .reading }
        if status.merging { return .merging }
        if waitingForAuthor && queued > 0 { return .needsAuthor }
        if let commitStop { return .notCommitted(commitStop) }
        // The words are about changes: the core counts them, also before
        // the first send (ADR 0033, section 10).
        let pulled = counts?.changesWaiting ?? (status.notPulledCount > 0)
        let notSent = Int(counts?.notSent ?? status.notPushedCount)
        let pushed = notSent > 0
        if pulled && pushed { return .diverged }
        if pulled {
            if !waitingPaths.isEmpty { return .waitingForFiles }
            if lacksFix { return .oldGit }
            if let pausedBy { return .stopped(pausedBy) }
            return .serverChanges
        }
        // Saved files that no commit took come before commits not sent,
        // which would leave without them. While commits are queued, their
        // files are uncommitted for a moment: only what is left counts.
        if queued == 0 {
            let leyline = status.changes.filter(\.leyline)
            if !leyline.isEmpty { return .uncommitted(leyline.count) }
        }
        // Commits not sent come before a stop: Send… fetches first and
        // says what the stop is. The stop stays in the line's details.
        if pushed { return .notSent(notSent) }
        if let pausedBy { return .stopped(pausedBy) }
        if lacksFix { return .oldGit }
        if offline { return .offline(lastFetch) }
        if syncing { return .fetching }
        return .synced(lastFetch)
    }
}

/// The next step that the line offers.
enum GitLineAction: Equatable {
    case combine, setAuthor, details, commit, get, check, send

    var title: String {
        switch self {
        case .combine: LG("Combine…")
        case .setAuthor: LG("Set Author…")
        case .details: LG("Details…")
        case .commit: LG("Add to History…")
        case .get: LG("Get Changes")
        case .check: LG("Check…")
        case .send: LG("Send…")
        }
    }
}

/// The line as shown: a short text, the step it offers, and the whole
/// explanation for the tooltip and VoiceOver.
struct GitLine: Equatable {
    var text: String
    var action: GitLineAction?
    var detail: String?
    /// Fewer words for the row, where `text` is longer than the sidebar at
    /// its default width. The tooltip and VoiceOver have `text`.
    var short: String? = nil

    /// What the row reads.
    var shown: String { short ?? text }

    /// The whole line for VoiceOver: text, details and the step.
    var spoken: String {
        [text, detail, action?.title].compactMap { part -> String? in
            guard var part else { return nil }
            while part.hasSuffix(".") { part.removeLast() }
            return part
        }.joined(separator: ". ")
    }

    @MainActor
    static func of(_ facts: GitLineFacts, now: Date = Date()) -> GitLine {
        let state = facts.state
        switch state {
        case .reading: return GitLine(text: LG("Reading the workspace…"))
        case .noProgram: return GitLine(text: LG("Choose git in Settings › Git"))
        case let .refused(failure): return GitLine(text: LG("Sync is off for this workspace"), detail: GitText.failure(failure))
        case .noServer:
            return GitLine(text: LG("No server yet"), detail: LG("Your saves are kept in this computer’s history. This workspace has no server yet to send to or to get changes from."))
        case let .busy(busy): return GitLine(text: busy.words)
        case .merging: return GitLine(text: LG("Changes to combine"), action: .combine)
        case .needsAuthor:
            return GitLine(text: LG("No author yet"), action: .setAuthor,
                           detail: LG("Your saves are written. They go into the history once you give a name and an e-mail address."))
        case let .notCommitted(failure):
            return GitLine(text: LG("Saved, not in history"), action: .details, detail: GitText.failure(failure))
        case let .uncommitted(count):
            let paths = facts.status?.changes.filter(\.leyline).map(\.path) ?? []
            return GitLine(text: LGf("%lld files not in history", Int64(count)), action: .commit,
                           detail: LGf("These files are not in the history yet: %@. Add to History… records them with your description.", GitText.list(paths)))
        case .diverged:
            return waiting(detail: LG("The server and this computer both have new changes. Get Changes brings them together."))
        case .waitingForFiles:
            return waiting(detail: LGf("Changes from others wait for files with changes that are not in the history: %@.", GitText.list(facts.waitingPaths)))
        case .serverChanges: return waiting(detail: nil)
        case .oldGit:
            return GitLine(text: LG("Update git to get changes"), action: .get,
                           detail: LG("Leyline does not get changes by itself because this git lacks a security fix; install a current git."))
        case let .stopped(failure):
            return GitLine(text: stopText(failure), action: .check, detail: GitText.failure(failure))
        case let .notSent(count):
            var detail: String?
            if let stopped = facts.pausedBy { detail = GitText.failure(stopped) } else if facts.lacksFix { detail = LG("Leyline does not get changes by itself because this git lacks a security fix; install a current git.") }
            return GitLine(text: LGf("%lld changes not sent", Int64(count)), action: .send, detail: detail)
        case .fetching: return GitLine(text: LG("Checking for changes…"))
        case let .offline(date):
            return GitLine(text: date.map { LGf("Offline, checked %@", ago($0, now: now)) } ?? LG("Offline"),
                           detail: LG("The server could not be reached. Leyline tries again in a few minutes."))
        case let .synced(date):
            return GitLine(text: date.map { LGf("Up to date, checked %@", ago($0, now: now)) } ?? LG("Up to date"))
        }
    }

    @MainActor private static func waiting(detail: String?) -> GitLine {
        GitLine(text: LG("Changes from others are waiting"), action: .get, detail: detail, short: LG("Changes are waiting"))
    }

    /// Why a fetch needs a person, in a few words; the details have the
    /// whole sentence.
    static func stopText(_ failure: GitFailure) -> String {
        switch failure {
        case .NeedsTouch: LG("Key needs a touch")
        case .KeyRefused: LG("Key not accepted")
        case .HostKey: LG("Host key unknown")
        case .TimedOut: LG("Server not answering")
        case let .NotBound(url): GitHTTPS.isHTTPS(url) ? LG("No access token") : LG("No key chosen")
        case let .Failed(message) where GitHTTPS.refusedHost(message) != nil: LG("Token not accepted")
        default: LG("Check by hand")
        }
    }

    /// "2 min ago", or "just now" within the minute.
    static func ago(_ date: Date, now: Date) -> String {
        if now.timeIntervalSince(date) < 60 { return LG("just now") }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = L10n.locale
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: now)
    }
}

/// The git line's row: a short text and, when there is a next step, a small
/// button under it. Without a step the text may take both lines. The row has
/// one height in every state, so no other row moves when the state changes;
/// the tooltip and VoiceOver have the whole explanation.
@MainActor
final class GitStatusCell: NSTableCellView {
    /// Two lines of small text.
    static let rowHeight: CGFloat = 34
    let workspaceID: UUID
    private let label = NSTextField(labelWithString: "")
    private let button = NSButton(title: "", target: nil, action: nil)
    private var line = GitLine(text: "")
    private var observer: NSObjectProtocol?
    private var timer: Timer?
    /// The click on the button: opens the sheet or window of the step.
    var onAction: ((GitLineAction) -> Void)?

    init(workspaceID: UUID) {
        self.workspaceID = workspaceID
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        // Supporting text (HIG, Color): the line must read quieter than the
        // rows it sits above. The step keeps the link colour.
        label.textColor = .secondaryLabelColor
        label.cell?.truncatesLastVisibleLine = true
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.allowsExpansionToolTips = true
        // A link-coloured title, not the inline bezel: the bezel's text is
        // secondary grey on the sidebar material (pixel extremes in the GUI
        // loop, window not key: 1.9:1 in light, 2.4:1 in dark) and dims
        // further when the window is not key. The system link colour
        // measured 4.2:1 in light and 5.3:1 in dark the same way: under 4.5:1
        // in light for 11 pt text, which is the system's own colour.
        button.isBordered = false
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        button.target = self
        button.action = #selector(pressed)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.setAccessibilityIdentifier("sidebar.gitline.action")
        // The step is under the text, so that each has the row's width: side
        // by side the text was cut at the sidebar's default width.
        let stack = NSStackView(views: [label, button])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 1
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        setAccessibilityIdentifier("sidebar.gitline")
        setAccessibilityRole(.group)
        // No `object:` filter: a Swift UUID reaches the center as a new
        // NSUUID each time, and the center compares objects by identity, so
        // a filter would never match (seen in the GUI loop: the row stayed
        // at "Reading the repository…").
        observer = NotificationCenter.default.addObserver(forName: .gitStatusChanged, object: nil, queue: .main) { [weak self] note in
            let id = note.object as? UUID
            MainActor.assumeIsolated {
                guard let self, id == self.workspaceID else { return }
                self.update()
            }
        }
        update()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    isolated deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        timer?.invalidate()
    }

    /// The line as it is now.
    var current: GitLine { line }

    func update() {
        show(GitLine.of(.live(workspaceID)))
    }

    func show(_ line: GitLine) {
        self.line = line
        label.stringValue = line.shown
        label.maximumNumberOfLines = line.action == nil ? 2 : 1
        label.lineBreakMode = line.action == nil ? .byWordWrapping : .byTruncatingTail
        label.setAccessibilityValue(line.text)
        button.isHidden = line.action == nil
        let title = line.action?.title ?? ""
        button.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.linkColor,
        ])
        button.setAccessibilityLabel(line.action?.title)
        let tip = [line.text, line.detail].compactMap { $0 }.joined(separator: "\n")
        toolTip = tip
        setAccessibilityLabel(line.spoken)
    }

    /// "fetched 2 min ago" ages while nothing else changes: redraw once a
    /// minute while the row is on screen.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
    }

    @objc private func pressed() {
        if let action = line.action { onAction?(action) }
    }
}

/// What each step of the line does, for a click and for the Debug bridge.
@MainActor
enum GitLineActions {
    static func perform(_ action: GitLineAction, in id: UUID, host: NSWindow?) {
        let model = GitModels.shared.model(id)
        Task {
            await model.run(from: host) { model in
                switch action {
                case .combine: await GitMergeSheets.shared.show(model)
                case .setAuthor: _ = await model.askForAuthor(in: host)
                case .details:
                    if let failure = GitAutos.shared.existing(id)?.commitStop {
                        await model.tell(LG("Saved, not in history"), GitText.failure(failure) + "\n\n" + LG("The files are saved. Add to History… in the Sync menu records them."))
                    }
                case .commit: await model.commit()
                case .get: await model.pull()
                case .check: await model.fetch()
                case .send: await model.push()
                }
            }
        }
    }
}
