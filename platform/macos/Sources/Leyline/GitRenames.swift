import AppKit
import LeylineFFI
import LeylineKit

/// What a broken link to a note offers: the note that git recorded the
/// missing one was renamed to, marked as from git, then the notes with the
/// same file name (issue #54, ADR 0025, section 10).
struct NoteSuggestions: Equatable {
    var paths: [String]
    /// The entry that certainly comes from git; see `GitRules.fromGit`.
    var fromGit: String?
}

@MainActor
enum GitRenames {
    /// The suggestions for `link` in the note at `note`. Without a git
    /// workspace or a chosen git, or when git fails, only `plain`, the
    /// notes with the same file name, as ADR 0018 says. Reads git off the
    /// main thread; nothing changes.
    static func suggestions(note: String, link: NoteLink, plain: [String], in workspace: LoadedWorkspace) async -> NoteSuggestions {
        let none = NoteSuggestions(paths: plain, fromGit: nil)
        guard GitWorkspaceModel.isGitWorkspace(workspace), GitPlace.git != nil,
              case let .note(relative, _) = link.target,
              let missing = GitRules.missingPath(note: note, relative: relative) else { return none }
        let model = GitModels.shared.model(workspace.id)
        // A fetch, pull or push holds the queue: offer the plain notes now
        // rather than a menu that waits for it.
        guard model.busy == nil else { return none }
        guard let found = await model.noteSuggestions(note: note, missing: missing) else { return none }
        return NoteSuggestions(paths: found, fromGit: GitRules.fromGit(withGit: found, plain: plain))
    }

    /// A suggestion's title in a menu: the path, and "renamed, as git
    /// recorded" for git's.
    static func title(_ path: String, in suggestions: NoteSuggestions) -> String {
        path == suggestions.fromGit ? LGf("%@ (renamed, as the history shows)", D(path)) : D(path)
    }
}

extension GitWorkspaceModel {
    /// The core's suggestions with git's rename first, or `nil` when the
    /// repository cannot be opened. Shows no alert.
    func noteSuggestions(note: String, missing: String) async -> [String]? {
        guard let repo = await openRepoQuietly() else { return nil }
        let found = await NoteWrites.shared.git { repo.noteSuggestions(note: note, missing: missing) }
        guard case let .success(paths) = found else { return nil }
        DebugBridge.log("git rename suggestions count=\(paths.count)")
        return paths
    }
}
