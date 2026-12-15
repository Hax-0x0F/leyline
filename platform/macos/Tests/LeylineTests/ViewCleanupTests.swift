import AppKit
import LeylineFFI
import Testing
@testable import Leyline

// The cleanup of the space, resource, note and procedure views (issues #88,
// #89). These tests need no workspace and no window.
@MainActor @Suite struct ViewCleanupTests {
    private let folder = NoteWriting(refusal: nil, gitWorkingTree: false, gitRepositoryAbove: false, gitOperation: nil)

    /// The bar says where the file is in one line, never twice and never a
    /// sentence that is cut in the middle; who gets a change is its help.
    @Test func theBarHasOneShortLineAndTheAudienceAsHelp() {
        let place = NoteText.place(path: "spaces/lab/notes/a.md", writing: folder)
        #expect(place.line == Lf("File: %@", "spaces/lab/notes/a.md"))
        #expect(place.notice == nil)
        #expect(place.text == place.line)
        #expect(place.help == NoteText.audience(folder))
    }

    @Test func theLineWrapsOnlyWhenThereIsSomethingToRead() {
        let label = NSTextField(wrappingLabelWithString: "")
        ContentBar.show(PlaceLine(line: "File: a", notice: nil, help: "Help"), in: label)
        #expect(label.maximumNumberOfLines == 1)
        #expect(label.lineBreakMode == .byTruncatingMiddle)
        #expect(label.toolTip == "Help")
        ContentBar.show(notice: "Read this", in: label)
        #expect(label.maximumNumberOfLines == 0)
        #expect(label.lineBreakMode == .byWordWrapping)
    }

    /// An editor says who gets a change (ADR 0018), in the bar.
    @Test func anEditorShowsTheAudienceInTheBar() {
        let label = NSTextField(wrappingLabelWithString: "")
        let place = NoteText.place(path: "spaces/lab/notes/a.md", writing: folder)
        ContentBar.show(place, editing: true, in: label)
        #expect(label.stringValue.contains(place.line))
        #expect(label.stringValue.contains(place.help))
        ContentBar.show(place, editing: false, in: label)
        #expect(label.stringValue == place.line)
    }

    /// A failed connection looks the same in every tab: the SSH tab's red
    /// symbol (issue #89).
    @Test func failedConnectionsShareTheSSHSymbolAndColour() {
        let ssh = SSHTabController.describe(.unreachable("no route"))
        #expect(ssh.1 == SSHTabController.failedSymbol)
        for state in [RDPState.ended(.unreachable), .ended(.lost), .ended(.helperFailed), .ended(.loginRefused(.accountLocked)),
                      .stopped("why", hard: false)] {
            let rdp = RDPTabController.describe(state)
            #expect(rdp.1 == SSHTabController.failedSymbol, "\(state)")
            #expect(rdp.2 == ssh.2, "\(state)")
        }
    }

    /// Defaults are shown by protocol, in words, and a protocol that sets
    /// nothing is left out.
    @Test func defaultsShowWhatTheyDoSet() {
        let rows = DefaultsRow.rows([
            ProtocolDefault(protocol: .ssh, login: .personal(slot: "admin", method: nil), port: 2222, route: "route-id"),
            ProtocolDefault(protocol: .web, login: nil, port: nil, route: nil),
        ], routeName: { $0 == "route-id" ? "Rack link" : nil })
        #expect(rows.count == 1)
        #expect(rows[0].protocol == .ssh)
        #expect(rows[0].values.map(\.label) == [L("Port"), L("Route"), L("Login")])
        #expect(rows[0].values[0].value == "2222")
        #expect(rows[0].values[1].value == "Rack link")
    }
}
