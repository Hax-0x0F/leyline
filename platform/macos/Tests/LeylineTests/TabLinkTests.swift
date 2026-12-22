import AppKit
import LeylineKit
import Testing
@testable import Leyline

/// A session tab that is not connected says so beside its title and on its
/// colour bar, not by colour alone (issue #125, D14).
@MainActor
@Suite struct TabLinkTests {
    @Test func onlyAConnectedSessionReadsAsConnected() {
        #expect(SessionOpening.link(SSHState.connected, kind: .ssh) == .connected)
        #expect(SessionOpening.link(SSHState.connecting, kind: .ssh) == .connecting)
        #expect(SessionOpening.link(SSHState.idle, kind: .ssh) == .notConnected)
        #expect(SessionOpening.link(SSHState.ended(.authenticated), kind: .ssh) == .notConnected)
        #expect(SessionOpening.link(SSHState.ended(.rejected), kind: .ssh) == .failed)
        #expect(SessionOpening.link(SSHState.unreachable("no route"), kind: .ssh) == .failed)
        #expect(SessionOpening.link(SSHState.stopped("no", hard: true), kind: .ssh) == .failed)
        #expect(SessionOpening.link(RDPState.connected) == .connected)
        #expect(SessionOpening.link(RDPState.idle) == .notConnected)
        #expect(SessionOpening.link(RDPState.connectionLost) == .notConnected)
        #expect(SessionOpening.link(RDPState.ended(.disconnected)) == .notConnected)
        #expect(SessionOpening.link(RDPState.ended(.unreachable)) == .failed)
        #expect(SessionOpening.link(WebState.loaded, notStarted: false) == .connected)
        #expect(SessionOpening.link(WebState.loading, notStarted: false) == .connecting)
        #expect(SessionOpening.link(WebState.preparing, notStarted: true) == .notConnected)
        #expect(SessionOpening.link(WebState.stopped("no", hard: false), notStarted: false) == .failed)
        #expect(SessionOpening.link(nil) == .none)
    }

    @Test func theTabMarksALostSessionInShapeAndWords() throws {
        let tab = Tab(content: .session(workspace: UUID(), file: "spaces/lab/resources/a.yml", access: "ssh"),
                      title: "console", subtitle: "", symbol: "terminal", controller: NSViewController())
        tab.colour = .systemGreen
        let bar = TabBarView()
        let item = TabItemView(tab: tab, bar: bar)
        let colourBar = try #require(item.subviews.compactMap { $0 as? TabColourBar }.first)
        func marks() -> [NSImageView] {
            func views(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + views($0) } }
            return views(item).compactMap { $0 as? NSImageView }.filter { !$0.isHidden && $0.image != nil }
        }
        for (link, down) in [(TabLink.connected, false), (.connecting, false), (.notConnected, true), (.failed, true)] {
            tab.link = link
            item.refresh()
            #expect(colourBar.dashed == down, "\(link)")
            // The colour stays the object's.
            #expect(colourBar.colour == .systemGreen && !colourBar.isHidden)
            #expect(marks().count == (down ? 2 : 1), "\(link)")
            #expect(item.accessibilityLabel() == (down ? Lf("%@, not connected", "console") : "console"), "\(link)")
        }
        tab.link = .failed
        #expect(TabLink.failed.mark?.symbol == SSHTabController.failedSymbol)
        #expect(TabLink.failed.mark?.symbol != TabLink.notConnected.mark?.symbol)
    }
}
