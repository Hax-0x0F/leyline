import Foundation
import Testing

/// No git word in the main interface outside More › Info (ADR 0033, section
/// 10), checked on every string catalogue in both languages. A string with
/// such a word is listed here with the reason it may keep it.
@Suite struct GitWordsTests {
    private static let english = #"\b(git|commits?|committed|committing|uncommitted|push(ed|es|ing)?|pull(ed|s|ing)?|fetch(ed|es|ing)?|merg(e|ed|es|ing)|unmerged|branch(es)?|remotes?|repository|repositories|upstream|clon(e|ed|es|ing)|checkout|rebas\w*|diverged)\b"#
    private static let polish = #"\b(git\w*|z?a?commit\w*|push\w*|pull\w*|fetch\w*|merge\w*|ga[łl][ąęeź]\w*|remote\w*|repozytori\w*|klon\w*|checkout\w*)"#
    /// Removed before matching: the other "remote".
    private static let other = #"remote desktop|%(\d\$)?(@|lld|d)"#

    /// Keys of Git.xcstrings. Each must still be there and still need it.
    private static let git: [(reason: String, keys: [String])] = [
        ("names the program git, which the person installs and chooses in Settings › Git", [
            "Git", "Git program", "Choose the git program", "Choose the git program.", "Choose the git program in Settings › Git first.",
            "Choose git in Settings › Git", "Git could not start: %@", "The program chosen in Settings › Git is not git.",
            "The git or ssh program in Settings › Git cannot be used. Choose it again.", "Leyline needs git 2.45.0 or later. This one says “%@”.",
            "This git lacks a security fix", "This git (%@) may not have the fix for GHSA-vp2w-7xxj-jvxr. A hostile server can run code on this computer while it gets changes.",
            "Install a git with the fix: one of 2.50.2, 2.51.3, 2.52.1, 2.53.1, 2.54.1, 2.55.1 and 2.56.1, a later release in the same line, or 2.57 or later, for example with Homebrew (brew install git). Then choose it in Settings › Git. A vendor’s git, such as Apple’s, may have the fix without a new number; Leyline cannot tell.",
            "Update git to get changes", "Leyline does not get changes by itself because this git lacks a security fix; install a current git.",
            "Leyline does not get changes by itself with “%@”: it may lack a security fix. Get them by hand, or install a fixed git.",
        ]),
        ("says what another tool must change in the repository, so it names it as that tool does", [
            "Git refuses this repository because another user of this Mac owns it.",
            "Git does not see %@: the repository’s .gitignore leaves it out, or its name differs from git’s only in upper and lower case. The file is saved; commit it with another tool.",
            "Leyline refused to run git with %@. This is a bug in Leyline.",
            "No branch is checked out, so Leyline runs no git operations here. Check out a branch with another tool.",
            "The key “%@” in %@ can make git start other programs, so Leyline runs no git operations here. Remove the key with another tool; Leyline never edits this file.",
            "The key “%@” is given more than once in %@. Git would use a value that Leyline does not show, so Leyline runs no git operations here. Keep one line with another tool; Leyline never edits this file.",
            "The value of “%@” in %@ is not one Leyline passes to git: a remote or branch name with other characters, or a fetch refspec other than the standard one. Leyline runs no git operations here. Change it with another tool; Leyline never edits this file.",
            "The repository’s .git folder is in a folder above this workspace, so Leyline runs no git operations here.",
            "The repository’s .git folder is not at the top of this workspace’s folder, or keeps its data in another folder, so Leyline runs no git operations here.",
            "This workspace has submodules (.gitmodules), so Leyline runs no git operations here.",
            "%@ has the attribute %@ in .gitattributes, which would choose between two changes without you. Leyline did not get the changes. Change the attribute with another tool.",
        ]),
        ("what the person approves before a send, and the sync details: ADR 0033 keeps the facts", [
            "Remote", "Branch", "Latest commit", "%@ on the remote", "Branch %@, with %@ on %@",
            "Everyone who can read this repository on this host, now or later, may get these changes. Leyline cannot see who that is.",
            "This workspace never sent to %@ from this computer. Check the host: everyone who can read the repository there may get these changes.",
        ]),
        ("Settings › Git, HTTPS addresses and tokens: the first launch's task", [
            "SSH remotes",
            "It may have expired, been revoked, or lack read and write access to this repository.",
            "Choose git to commit, pull and push git workspaces. Everything else works without it.",
            "Each remote gets only the key bound to it in the workspace’s git window. Host keys are kept in Leyline’s own list for git on this computer, never in your ~/.ssh/known_hosts. Your ~/.ssh/config still applies.",
            "Leyline commits, pulls and pushes git workspaces with this program, with every way for a repository to start other programs turned off. It runs git --version before each operation, so an update of git needs no new choice.",
            "Leyline cannot use the remote’s address %@. It reaches SSH remotes, written as ssh://user@host/path or user@host:path, and HTTPS remotes, written as https://host/path: a user name of letters, digits, dots, hyphens and underscores, no password, and no brackets in the form with a colon.",
            "The remote’s address holds a password after the user name. Leyline never takes a password from an address and runs no git operations with it. Remove the password with another tool; Leyline never edits this file.",
            "Make an access token on your git server with read and write access to repositories, only to this one if the server can. Leyline keeps it in your keychain and gives it to %@ only.",
        ]),
    ]

    /// Keys of the other catalogues.
    private static let elsewhere: [String: (reason: String, keys: [String])] = [
        "Notes": ("More › Info, and notes' own messages about a repository; the first is an operation that another tool started and only it can finish", [
            "A git %@ is in progress in this workspace’s repository. Notes are not saved until it is finished or aborted with git.",
            "A sync tool made a conflict copy of this note: %@. Compare them, keep what you need in this note, then remove the copy. Leyline never merges or deletes it.",
            "It is in a git repository above this folder: others get it after a commit and push. Anyone with access to this folder may also see it at once.",
            "Others get it after a commit and push.",
            "Others see that it was deleted after a commit and push.",
            "The note on disk has git conflict markers from line %lld. Resolve the conflict with git or another editor first.",
            "The text has git conflict markers from line %lld. Remove them before you save.",
        ]),
        "Objects": ("More › Info, and forms' own messages about a repository; the first is an operation that another tool started and only it can finish", [
            "A git %@ is in progress in this workspace’s repository. Nothing is saved until it is finished or aborted with git.",
            "Others get the location after a commit and push.",
            "Others get the resource after a commit and push.",
            "Others get the space after a commit and push.",
            "The file on disk has git conflict markers from line %lld. Resolve the conflict with git or another editor first.",
            "The location is in a git repository above this folder: others get it after a commit and push. Anyone with access to this folder may also see it at once.",
            "The resource is in a git repository above this folder: others get it after a commit and push. Anyone with access to this folder may also see it at once.",
            "The space is in a git repository above this folder: others get it after a commit and push. Anyone with access to this folder may also see it at once.",
        ]),
        "Problems": ("the check report's advice", ["archive_size_fix"]),
        "Workspaces": ("names the program git that the person chooses in Settings › Git, or a .git or .gitignore name on disk", [
            "Choose the git program first",
            "Leyline keeps the history of a new workspace with git, and runs git only with the program you choose in Settings › Git.",
            "Leyline started the history of this folder, but none of Leyline’s files can be added to it: a .gitignore file leaves them out, or they belong to another history inside this folder. Change that, then add them with another tool.",
            "“%@” has a part named .git, which git keeps for itself.",
        ]),
        "SingleFile": ("advice on what kind of workspace to use", [
            "Leyline compares every change made elsewhere and never overwrites a conflict it finds. When others use the same data, a git workspace is safer.",
        ]),
    ]

    /// In Polish "połącz" is for devices and servers; joining changes is
    /// "scal", so the two never stand next to each other with one word.
    private static let connect = #"\b(po|z|roz)?łąc[zł]"#
    /// Keys of Git.xcstrings whose "łącz" is about reaching a server.
    private static let reaching: Set<String> = [
        "Leyline cannot use the remote’s address %@. It reaches SSH remotes, written as ssh://user@host/path or user@host:path, and HTTPS remotes, written as https://host/path: a user name of letters, digits, dots, hyphens and underscores, no password, and no brackets in the form with a colon.",
        "The server could not be reached. Leyline tries again in a few minutes.",
        "The server could not be reached: %@",
        "The server is not reached over SSH.",
        "This is the first time this computer reaches %@ for sync. Compare the fingerprint with the server’s owner before you trust it.",
    ]

    @Test func combiningIsNeverCalledConnectingInPolish() throws {
        let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Leyline/Resources")
        var banners = 0
        for name in ["Git", "Notes", "Objects"] {
            let url = resources.appendingPathComponent(name + ".xcstrings")
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
            for (key, entry) in json?["strings"] as? [String: [String: Any]] ?? [:] {
                let localized = entry["localizations"] as? [String: Any] ?? [:]
                let pl = localized["pl"].map(Self.values) ?? []
                let combining = key.range(of: "combine|combining", options: [.regularExpression, .caseInsensitive]) != nil
                if combining, name != "Git" { banners += 1 }
                // Notes and objects also speak of connections.
                guard combining || (name == "Git" && !Self.reaching.contains(key)) else { continue }
                for text in pl {
                    #expect(text.range(of: Self.connect, options: [.regularExpression, .caseInsensitive]) == nil, "\(name): \(key)")
                }
            }
        }
        #expect(banners == 2)
    }

    private static func values(_ node: Any) -> [String] {
        guard let map = node as? [String: Any] else { return [] }
        if let value = map["value"] as? String { return [value] }
        return map.values.flatMap(values)
    }

    private static func hasGitWord(_ text: String, _ pattern: String) -> Bool {
        let plain = text.replacingOccurrences(of: other, with: "", options: [.regularExpression, .caseInsensitive])
        return plain.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    @Test func noGitWordInTheMainInterface() throws {
        let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Leyline/Resources")
        let catalogues = try FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "xcstrings" }
        #expect(catalogues.count > 8)
        let listed = Self.git.flatMap(\.keys)
        let all = listed.map { "Git: \($0)" } + Self.elsewhere.flatMap { name, entry in entry.keys.map { "\(name): \($0)" } }
        var needed: Set<String> = []
        for url in catalogues {
            let name = url.deletingPathExtension().lastPathComponent
            let allowed = Set(name == "Git" ? listed : Self.elsewhere[name]?.keys ?? [])
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
            for (key, entry) in json?["strings"] as? [String: [String: Any]] ?? [:] {
                let localized = entry["localizations"] as? [String: Any] ?? [:]
                let en = localized["en"].map(Self.values) ?? [key]
                let pl = localized["pl"].map(Self.values) ?? []
                let found = en.contains { Self.hasGitWord($0, Self.english) } || pl.contains { Self.hasGitWord($0, Self.polish) }
                guard found else { continue }
                if allowed.contains(key) {
                    needed.insert("\(name): \(key)")
                } else {
                    Issue.record("\(name): \(key)")
                }
            }
        }
        #expect(Set(all).subtracting(needed).sorted() == [], "listed, but gone or without a git word")
    }
}
