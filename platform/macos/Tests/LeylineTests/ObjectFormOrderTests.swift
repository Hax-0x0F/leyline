import AppKit
import LeylineFFI
import SwiftUI
import Testing
@testable import Leyline

// The order of a resource's edit sheet (issue #125): the access entries come
// right after the address, before what says more about the resource.
extension NoteEditingTests {
    private static func textFields(in view: NSView) -> [NSTextField] {
        ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap { textFields(in: $0) }
    }

    /// A description of two lines reads from the left (issue #125).
    @Test func aWrappedDescriptionIsNotPushedToTheRight() async throws {
        _ = NSApplication.shared
        let words = "value-description " + String(repeating: "that wraps onto a second line ", count: 6)
        let form = SpaceForm(name: "value-name", description: words, colour: nil, tags: [], defaults: [])
        let model = ObjectFormModel(kind: .space(folder: "lab"), form: .space(form), version: "v")
        let size = NSSize(width: 640, height: 900)
        let host = NSHostingView(rootView: ObjectFormView(model: model).frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }

        var description: NSTextField?
        for _ in 0 ..< 100 where description == nil {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
            description = Self.textFields(in: host).first { $0.stringValue == words }
        }
        let field = try #require(description)
        #expect(field.alignment == .left || field.alignment == .natural, "alignment \(field.alignment.rawValue)")
    }

    @Test func theAccessEntriesFollowTheAddress() async throws {
        _ = NSApplication.shared
        let access = AccessForm(id: "ssh", label: "value-label", protocol: .ssh, host: nil, port: nil, url: nil,
                                login: nil, route: nil, connector: nil, emergency: false)
        let form = ResourceForm(
            name: "value-name", resourceType: .device, description: nil, colour: nil, category: nil, platform: nil,
            version: "value-version", model: "value-model", serial: "value-serial", status: .active, location: nil,
            parent: nil, address: "value-address", tags: ["value-tags"], access: [access], links: []
        )
        let model = ObjectFormModel(kind: .resource(file: "spaces/lab/resources/box.yml"), form: .resource(form), version: "v")
        // Tall enough for every field to be there without scrolling.
        let size = NSSize(width: 640, height: 2400)
        let host = NSHostingView(rootView: ObjectFormView(model: model).frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }

        let wanted = ["value-name", "value-address", "value-label", "value-version", "value-model", "value-serial", "value-tags"]
        var tops: [String: CGFloat] = [:]
        for _ in 0 ..< 100 where tops.count < wanted.count {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
            for field in Self.textFields(in: host) where wanted.contains(field.stringValue) {
                // Window coordinates grow upwards.
                tops[field.stringValue] = -field.convert(field.bounds, to: nil).maxY
            }
        }
        let order = wanted.sorted { (tops[$0] ?? .infinity) < (tops[$1] ?? .infinity) }
        #expect(tops.count == wanted.count, "found \(tops.keys.sorted())")
        #expect(order == wanted)
    }
}
