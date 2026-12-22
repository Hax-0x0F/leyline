import LeylineFFI
import Testing
@testable import Leyline

/// What a refused token reads as (ADR 0033, section 10). The messages are
/// git's with `LC_ALL=C`, as a local server gave them on 2026-12-22.
@MainActor @Suite struct GitTokenTests {
    // As the FFI gives a failed call: the core's words, then git's.
    private let unauthorized = "git failed: fatal: Authentication failed for 'https://example.com/team/ws.git/'"
    private let forbidden = "git failed: remote: Permission to team/ws.git denied.\nfatal: unable to access 'https://git.example.com:8443/team/ws.git/': The requested URL returned error: 403"

    @Test func aRefusedLoginNamesItsHost() {
        #expect(GitHTTPS.refusedHost(unauthorized) == "example.com")
        #expect(GitHTTPS.refusedHost(forbidden) == "git.example.com:8443")
    }

    @Test func otherFailuresAndWordsOfAServerAreNoRefusedToken() {
        for message in [
            "fatal: unable to access 'https://example.com/x.git/': Could not resolve host: example.com",
            "fatal: unable to access 'https://example.com/x.git/': The requested URL returned error: 500",
            "git@example.com: Permission denied (publickey).",
            // A server cannot say it for git: its lines start with "remote:".
            "remote: fatal: Authentication failed for 'https://other.example/'",
            "git failed: remote: fatal: Authentication failed for 'https://other.example/'",
            "fatal: Authentication failed for 'ssh://example.com/x.git'",
        ] {
            #expect(GitHTTPS.refusedHost(message) == nil, "\(message)")
        }
    }

    @Test func theSentenceHasTheHostAndNoWordsOfGit() {
        for message in [unauthorized, forbidden] {
            let text = GitText.failure(.Failed(message: message))
            #expect(text.contains("example.com"), "\(text)")
            #expect(!text.contains("fatal") && !text.contains("https://") && !text.contains("remote:"), "\(text)")
        }
    }
}
