import AppKit
import LeylineFFI
import Testing
@testable import Leyline

// A web panel counts as the person's Connect (ADR 0033, section 5), so that
// someone who only opens local panels gets local checks. A restored tab
// does not.

@MainActor
@Suite(.serialized) struct ReachabilityConnectTests {
    /// The host names are `.invalid`, so nothing reaches a network.
    private func tab(scheme: String) throws -> (WebTabController, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-web-connect-\(UUID().uuidString)")
        let file = "spaces/lab/resources/panel.yml"
        try FileManager.default.createDirectory(at: root.appendingPathComponent("spaces/lab/resources"), withIntermediateDirectories: true)
        try "schema: leyline/v0\nkind: workspace\nid: eeeeeeee-0e2e-4000-8000-000000000004\nname: Web\n"
            .write(to: root.appendingPathComponent("leyline.yml"), atomically: true, encoding: .utf8)
        try "schema: leyline/v0\nkind: space\nid: eeeeeeee-0e2e-4000-8000-000000000040\nname: Lab\n"
            .write(to: root.appendingPathComponent("spaces/lab/space.yml"), atomically: true, encoding: .utf8)
        try """
        schema: leyline/v0
        kind: resource
        id: eeeeeeee-0e2e-4000-8000-000000000401
        name: panel
        type: device
        access:
          - id: panel
            protocol: web
            url: \(scheme)://panel.invalid/

        """.write(to: root.appendingPathComponent(file), atomically: true, encoding: .utf8)
        let core = try openWorkspace(path: root.path, limits: defaultLimits())
        let workspace = LoadedWorkspace(url: root, read: ReadWorkspace(core))
        guard case let .ready(target) = core.webTarget(file: file, accessId: "panel") else {
            throw CocoaError(.featureUnsupported)
        }
        let controller = WebTabController(workspace: workspace, file: file, target: target, resourceName: "panel", accessName: "Web")
        controller.loadViewIfNeeded()
        return (controller, root)
    }

    private func button(_ identifier: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.accessibilityIdentifier() == identifier { return button }
        return view.subviews.lazy.compactMap { self.button(identifier, in: $0) }.first
    }

    private func hosts(_ action: () async throws -> Void) async rethrows -> [String] {
        var seen: [String] = []
        ReachabilityCenter.shared.onPersonConnects = { seen.append($0) }
        defer { ReachabilityCenter.shared.onPersonConnects = { _ in } }
        try await action()
        try? await Task.sleep(for: .milliseconds(300))
        return seen
    }

    @Test func aRestoredTabDoesNotCount() async throws {
        let (controller, root) = try tab(scheme: "https")
        defer { try? FileManager.default.removeItem(at: root) }
        let seen = await hosts { controller.restored() }
        #expect(seen.isEmpty)
        controller.tabClosed()
    }

    @Test func openingAPanelCounts() async throws {
        let (controller, root) = try tab(scheme: "https")
        defer { try? FileManager.default.removeItem(at: root) }
        let seen = await hosts { controller.open() }
        #expect(seen == ["panel.invalid"])
        controller.tabClosed()
    }

    @Test func aPlainPanelCountsAtTheConsent() async throws {
        let (controller, root) = try tab(scheme: "http")
        defer { try? FileManager.default.removeItem(at: root) }
        let before = await hosts { controller.open() }
        #expect(before.isEmpty)
        let consent = try #require(button("web.panel.button", in: controller.view))
        let after = await hosts { consent.performClick(nil) }
        #expect(after == ["panel.invalid"])
        controller.tabClosed()
    }
}
