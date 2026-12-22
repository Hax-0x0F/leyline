import AppKit
import LeylineFFI
import LeylineKit

/// What the git window, sheets and alerts say. Repository text (paths,
/// branches, authors, messages, hosts) is other people's data, so it goes
/// through `D`, and a URL is shown only without credentials.
@MainActor
enum GitText {
    /// The warning about a git without the fix for GHSA-vp2w-7xxj-jvxr
    /// (ADR 0025, section 1): the risk in plain words, and how to install a
    /// fixed git. Shown as text in Settings and the git window, and in an
    /// alert before each operation.
    static func securityWarning(_ info: GitProgramInfo) -> String {
        LGf("This git (%@) may not have the fix for GHSA-vp2w-7xxj-jvxr. A hostile server can run code on this computer while it gets changes.", D(info.number))
    }

    static var securityFixText: String {
        LG("Install a git with the fix: one of 2.50.2, 2.51.3, 2.52.1, 2.53.1, 2.54.1, 2.55.1 and 2.56.1, a later release in the same line, or 2.57 or later, for example with Homebrew (brew install git). Then choose it in Settings › Git. A vendor’s git, such as Apple’s, may have the fix without a new number; Leyline cannot tell.")
    }

    /// Why git operations do not run for a workspace, or why one failed, in
    /// words. The config key and the file are named (ADR 0025, section 2).
    static func failure(_ failure: GitFailure) -> String {
        switch failure {
        case .BadSetting: LG("The git or ssh program in Settings › Git cannot be used. Choose it again.")
        case let .Program(message): LGf("Git could not start: %@", D(message))
        case .NotGit: LG("The program chosen in Settings › Git is not git.")
        case let .TooOld(version): LGf("Leyline needs git 2.45.0 or later. This one says “%@”.", D(version))
        case .NotAtTop: LG("The repository’s .git folder is not at the top of this workspace’s folder, or keeps its data in another folder, so Leyline runs no git operations here.")
        case .NotSafe: LG("Git refuses this repository because another user of this Mac owns it.")
        case .Submodules: LG("This workspace has submodules (.gitmodules), so Leyline runs no git operations here.")
        case let .ConfigKey(key, file): LGf("The key “%@” in %@ can make git start other programs, so Leyline runs no git operations here. Remove the key with another tool; Leyline never edits this file.", D(key), D(file))
        case let .ConfigRepeated(key, file): LGf("The key “%@” is given more than once in %@. Git would use a value that Leyline does not show, so Leyline runs no git operations here. Keep one line with another tool; Leyline never edits this file.", D(key), D(file))
        case let .ConfigValue(key, file): LGf("The value of “%@” in %@ is not one Leyline passes to git: a remote or branch name with other characters, or a fetch refspec other than the standard one. Leyline runs no git operations here. Change it with another tool; Leyline never edits this file.", D(key), D(file))
        case .Detached: LG("No branch is checked out, so Leyline runs no git operations here. Check out a branch with another tool.")
        case .NoUpstream: LG("This workspace has no server to send to or get changes from yet. Saves are still kept here.")
        case let .HttpsNotYet(url): LGf("The HTTPS address %@ needs an access token on this computer.", D(GitRules.shownURL(url)))
        case let .UnsupportedRemote(url): LGf("Leyline cannot use the address %@. It reaches SSH servers, written as ssh://user@host/path or user@host:path, and HTTPS servers, written as https://host/path: a user name of letters, digits, dots, hyphens and underscores, no password, and no brackets in the form with a colon.", D(GitRules.shownURL(url)))
        case .PasswordInUrl: LG("The remote’s address holds a password after the user name. Leyline never takes a password from an address and runs no git operations with it. Remove the password with another tool; Leyline never edits this file.")
        case let .NotBound(url): GitHTTPS.isHTTPS(url)
            ? LGf("No access token is kept for %@ on this computer. Add one first.", D(GitRules.shownURL(url)))
            : LGf("No key is bound to %@ on this computer. Choose its public key file first.", D(GitRules.shownURL(url)))
        case let .NotAPublicKey(path): LGf("%@ is not an OpenSSH public key file.", D(path))
        case .HostKey, .HostKeyUnreadable: LG("Leyline could not read the server’s host key.")
        case let .HostKeyChanged(host): LGf("The host key of %@ changed. Leyline does not accept a new key for a host it already knows.", D(host))
        case .NotSsh: LG("The server is not reached over SSH.")
        case .NoAuthor: LG("The history needs an author: your name and e-mail address on this computer.")
        case .BadMessage: LG("The message is empty or too long.")
        case let .NotChanged(path): path.isEmpty ? LG("There is nothing to send yet.") : LGf("%@ has no change to add to the history.", D(path))
        case let .BadPath(path): LGf("%@ is not a path in this workspace.", D(path))
        case let .Unseen(path): LGf("Git does not see %@: the repository’s .gitignore leaves it out, or its name differs from git’s only in upper and lower case. The file is saved; commit it with another tool.", D(path))
        case .NotUtf8Path: LG("A path in this workspace is not UTF-8.")
        case let .Uncommitted(paths): LGf("These files have changes that are not in the history: %@.", list(paths))
        case .Merging: LG("Changes are waiting to be combined. Finish combining them first.")
        case .NotMerging: LG("There is nothing to combine.")
        case let .MergeAttribute(path, attribute): LGf("%@ has the attribute %@ in .gitattributes, which would choose between two changes without you. Leyline did not get the changes. Change the attribute with another tool.", D(path), D(attribute))
        case let .MarkersRemain(path, line): LGf("%@ still has conflict markers at line %lld.", D(path), Int64(line))
        case let .Unresolved(paths): LGf("These files still need your choice: %@.", list(paths))
        case let .ChoicesMissing(paths): LGf("A choice is still missing in %@.", list(paths))
        case let .ChoicesDoNotFit(paths): LGf("The choices in %@ do not fit together. Choose differently there.", list(paths))
        case let .EditedElsewhere(paths): LGf("Another program changed %@ while the changes waited, so nothing was saved.", list(paths))
        case let .CheckFailed(problems): checkFailed(problems)
        case let .Changed(path): LGf("%@ changed since it was read. Read it again.", D(path))
        case .SheetOutOfDate: LG("Something changed since this was shown.")
        case .NewRemoteNotConfirmed: LG("A first send to this server needs a second confirmation.")
        case let .PushRejected(reason): LGf("The server refused the changes: %@", D(reason))
        case let .Write(message): LGf("Leyline could not write the file: %@", D(message))
        case let .Forbidden(argument): LGf("Leyline refused to run git with %@. This is a bug in Leyline.", D(argument))
        case .Cancelled: LG("Cancelled. Nothing more is sent or received.")
        case let .TimedOut(seconds): LGf("This took longer than %lld seconds and was stopped.", Int64(seconds))
        case let .Failed(message): GitHTTPS.refusedHost(message).map { LGf("The server did not accept the token for %@.", D($0)) }
            ?? LGf("It did not work: %@", D(message))
        case let .LocalState(message): LGf("Leyline could not keep this setting on this computer: %@", D(message))
        case .UnknownToken: LG("This host key question is no longer open. Try again.")
        case .NotFromFolder: LG("Sync works only for a workspace folder, not a .leyline file.")
        case let .AutoPullOff(version): LGf("Leyline does not get changes by itself with “%@”: it may lack a security fix. Get them by hand, or install a fixed git.", D(version))
        case .NeedsTouch: LG("The key for this server needs a touch, so Leyline does not check for changes by itself. Check by hand.")
        case let .KeyRefused(message): LGf("The server did not accept the key without you, for example because it needs a passphrase or a confirmation. Check by hand. (%@)", D(message))
        case let .Unreachable(message): LGf("The server could not be reached: %@", D(message))
        }
    }

    /// The check problems that stop a merge, one per line, in the
    /// interface language from the core's text ids (ProblemWords.swift), at
    /// most five, then how many more.
    static func checkFailed(_ problems: [MergeProblemInfo]) -> String {
        var lines = problems.prefix(5).map { problem in
            LGf("%1$@: %2$@ %3$@", D(problem.path), ProblemWords.text(problem.text), ProblemWords.text(problem.fix))
        }
        if problems.count > 5 { lines.append(LGf("And %lld more.", Int64(problems.count - 5))) }
        return ([LG("The combined files do not pass Leyline’s check:")] + lines).joined(separator: "\n")
    }

    /// Paths, comma-separated, at most five, then how many more.
    static func list(_ paths: [String]) -> String {
        let shown = paths.prefix(5).map(D).joined(separator: ", ")
        return paths.count > 5 ? LGf("%@ and %lld more", shown, Int64(paths.count - 5)) : shown
    }

    static func kind(_ kind: GitChangeKind) -> String {
        switch kind {
        case .added: LG("new")
        case .modified: LG("changed")
        case .deleted: LG("removed")
        case .typeChanged: LG("type changed")
        case .renamed: LG("renamed")
        case .unmerged: LG("changed on both sides")
        }
    }

    static func changes(_ count: Int) -> String { LGf("%lld changes", Int64(count)) }

    /// A commit's line in a list: its first line, author and date.
    static func commitLine(_ commit: GitCommitSummary) -> String {
        LGf("%@ — %@, %@", subject(commit.message), D(commit.author), date(commit.date))
    }

    /// The first line of a commit's message as the lists show it. Git's own
    /// words for a merge with the server's branch are said in the person's
    /// language; the commit keeps them. Only a line that is exactly those
    /// words and names is replaced, so no text that someone wrote is hidden.
    static func subject(_ message: String) -> String {
        let serverMerge = /Merge remote-tracking branch 'refs\/remotes\/[A-Za-z0-9._\/-]+'( into [A-Za-z0-9._\/-]+)?/
        return message.wholeMatch(of: serverMerge) != nil ? LG("Combined with changes from the server") : D(message)
    }

    /// An ISO 8601 date as the person's locale shows it, or the text as it
    /// is when it cannot be read.
    static func date(_ iso: String) -> String {
        let parser = ISO8601DateFormatter()
        guard let date = parser.date(from: iso) else { return D(iso) }
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(L10n.locale))
    }
}
