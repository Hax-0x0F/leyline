import LeylineKit
import Testing

/// The rules of the git sheets that need no window (ADR 0025).
@Suite struct GitRulesTests {
    @Test func aLinkIsResolvedAsTheCoreDoes() {
        #expect(GitRules.missingPath(note: "spaces/lab/notes/a.md", relative: "b.md") == "spaces/lab/notes/b.md")
        #expect(GitRules.missingPath(note: "spaces/lab/notes/a.md", relative: "./howto/../c.md") == "spaces/lab/notes/c.md")
        #expect(GitRules.missingPath(note: "spaces/lab/notes/a.md", relative: "../../office/notes/d.md") == "spaces/office/notes/d.md")
        #expect(GitRules.missingPath(note: "a.md", relative: "../x.md") == nil)
        #expect(GitRules.missingPath(note: "spaces/lab/notes/a.md", relative: "/etc/x.md") == nil)
    }

    @Test func aShownURLHasNoUserOrPassword() {
        #expect(GitRules.shownURL("ssh://git:secret@example.com:2222/srv/lab.git") == "ssh://example.com:2222/srv/lab.git")
        #expect(GitRules.shownURL("ssh://example.com/srv/lab.git") == "ssh://example.com/srv/lab.git")
        #expect(GitRules.shownURL("git@example.com:team/lab.git") == "example.com:team/lab.git")
        #expect(GitRules.shownURL("https://user:token@example.com/team/lab.git") == "https://example.com/team/lab.git")
    }

    @Test func anAuthorNeedsANameAndAnAddress() {
        #expect(GitRules.authorIsComplete(name: "Ann", email: "ann@example.com"))
        // The shell trims, as the core takes no space at the ends.
        #expect(GitRules.authorIsComplete(name: " Ann ", email: "ann@example.com "))
        #expect(!GitRules.authorIsComplete(name: "", email: ""))
        #expect(!GitRules.authorIsComplete(name: "Ann", email: "ann"))
        #expect(!GitRules.authorIsComplete(name: "Ann", email: "ann @example.com"))
        #expect(!GitRules.authorIsComplete(name: "Ann <a>", email: "ann@example.com"))
        #expect(!GitRules.authorIsComplete(name: String(repeating: "a", count: 257), email: "ann@example.com"))
    }

    @Test func theFirstLineNamesEachChangedObjectOnce() {
        #expect(GitRules.objectNames([
            "spaces/lab/notes/router01.md", "spaces/lab/resources/router01.yml",
            "spaces/lab/notes/README.md", "spaces/office/space.yml",
        ]) == ["router01", "lab", "office"])
    }

    @Test func onlyACertainRenameIsMarkedAsFromGit() {
        // Git found a note that has another file name.
        #expect(GitRules.fromGit(withGit: ["spaces/lab/notes/new.md", "spaces/office/notes/old.md"],
                                 plain: ["spaces/office/notes/old.md"]) == "spaces/lab/notes/new.md")
        // Nothing from git: the lists are the same.
        #expect(GitRules.fromGit(withGit: ["a.md"], plain: ["a.md"]) == nil)
        #expect(GitRules.fromGit(withGit: [], plain: []) == nil)
        // Git's note is also the first with the same file name: not marked.
        #expect(GitRules.fromGit(withGit: ["a.md", "b.md"], plain: ["a.md", "b.md"]) == nil)
        // Git's note is a later one with the same file name.
        #expect(GitRules.fromGit(withGit: ["b.md", "a.md"], plain: ["a.md", "b.md"]) == "b.md")
    }

    static let conflicted = """
    # Router
    <<<<<<< HEAD
    A's line
    =======
    B's line
    >>>>>>> 1234abc
    middle
    <<<<<<< HEAD
    one
    =======
    two
    >>>>>>> 1234abc
    end

    """

    @Test func conflictsAreSplitIntoParts() {
        let parts = ConflictMarkers.parse(Self.conflicted)
        #expect(parts == [
            .common("# Router\n"),
            .conflict(ours: "A's line\n", theirs: "B's line\n"),
            .common("middle\n"),
            .conflict(ours: "one\n", theirs: "two\n"),
            .common("end\n"),
        ])
        #expect(ConflictMarkers.count(Self.conflicted) == 2)
        #expect(ConflictMarkers.hasMarkers(Self.conflicted))
        #expect(!ConflictMarkers.hasMarkers("a ======= b\n========\n"))
    }

    @Test func aChoiceReplacesOneConflictAndKeepsTheOthersAsGitWroteThem() {
        let both = ConflictMarkers.resolve(Self.conflicted, conflict: 0, with: .both)
        #expect(both.hasPrefix("# Router\nA's line\nB's line\nmiddle\n<<<<<<< HEAD\none\n=======\ntwo\n>>>>>>> 1234abc\nend\n"))
        let done = ConflictMarkers.resolve(ConflictMarkers.resolve(both, conflict: 0, with: .theirs), conflict: 0, with: .ours)
        #expect(done == "# Router\nA's line\nB's line\nmiddle\ntwo\nend\n")
        #expect(!ConflictMarkers.hasMarkers(done))
    }

    @Test func anUnclosedConflictIsKeptAsText() {
        let text = "a\n<<<<<<< HEAD\nb\n=======\nc\n"
        #expect(ConflictMarkers.parse(text) == [.common(text)])
        #expect(ConflictMarkers.resolve(text, conflict: 0, with: .ours) == text)
    }
}
