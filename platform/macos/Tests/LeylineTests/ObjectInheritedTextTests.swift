import AppKit
import Foundation
import LeylineFFI
import LeylineKit
import Testing
@testable import Leyline

// What the form of a space or resource says about a field left empty, on a
// copy of the example workspace. In the serialized suite of the note editing
// tests, which shares the workspace store.
extension NoteEditingTests {
    // The lab's SSH route: direct, so its entries connect on first run.
    private static let labRoute = "eeeeeeee-0000-4000-8000-000000000013"
    private static let labRouteName = "Local network"

    private func editing(_ object: ObjectFormModel.Kind, _ check: (ObjectFormModel) throws -> Void) async throws {
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: example, to: dir)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir) else { throw CocoaError(.fileReadUnknown) }
        defer {
            WorkspaceStore.shared.close(workspace.id)
            try? FileManager.default.removeItem(at: dir)
        }
        let tab = ObjectTabController(object: object, workspaceID: workspace.id, reading: NSViewController(nibName: nil, bundle: nil))
        tab.reading.view = NSView()
        _ = tab.view
        #expect(await tab.beginEditing())
        try check(try #require(tab.model))
    }

    @Test func anEmptyFieldOfANewEntrySaysWhatItWillUse() async throws {
        try await editing(.resource(file: "spaces/lab/resources/switch01.yml")) { model in
            let row = AccessRow(new: .ssh)
            model.location = nil
            let context = model.inheriting(row)
            // The space sets no SSH port, so it is the protocol's.
            #expect(ObjectText.portPlaceholder(InheritedValues.port(.ssh, context), .ssh)
                == LOf("%@, the %@ default", "22", Format.accessProtocol(.ssh)))
            // The route and the login come from the space, by name.
            #expect(ObjectText.routePlaceholder(InheritedValues.route(.ssh, context), name: model.routeName)
                == LOf("%@, from the space", Self.labRouteName))
            let login = try #require(ObjectText.inheritedLogin(InheritedValues.login(.ssh, context)))
            #expect(login.contains("admin"))
        }
    }

    @Test func aValueFromTheSpaceIsNamedAsSuch() {
        #expect(ObjectText.portPlaceholder(.inherited(2200, .space), .ssh) == LOf("%@, from the space", "2200"))
        #expect(ObjectText.portPlaceholder(.inherited(2200, .location), .ssh) == LOf("%@, from the location", "2200"))
        // A web entry has no port of its own to name.
        #expect(ObjectText.portPlaceholder(.unset, .web) == nil)
    }

    /// A route is typed as an id; the form says which route it is.
    @Test func aTypedRouteIdIsNamed() async throws {
        try await editing(.space(folder: "lab")) { model in
            #expect(model.routeNote(Self.labRoute) == LOf("Route: %@", Self.labRouteName))
            #expect(model.routeNote("eeeeeeee-0000-4000-8000-000000000099") == LO("No route in this space has this id."))
            // A route of another space is none of this one's.
            #expect(model.routeNote("eeeeeeee-0000-4000-8000-000000000043") == LO("No route in this space has this id."))
            #expect(model.routeNote("") == nil)
        }
    }

    @Test func aServiceShowsNoDeviceFieldsUnlessItHasThem() async throws {
        try await editing(.resource(file: "spaces/lab/resources/switch01.yml")) { model in
            model.model = ""
            model.serial = ""
            model.resourceType = .service
            #expect(!model.showsDeviceFields)
            model.serial = "AB12"
            #expect(model.showsDeviceFields)
            model.serial = ""
            model.resourceType = .device
            #expect(model.showsDeviceFields)
        }
    }

    @Test func categoriesAndPlatformsOfTheWorkspaceAreSuggested() async throws {
        try await editing(.resource(file: "spaces/lab/resources/switch01.yml")) { model in
            #expect(model.categories.contains("router"))
            #expect(model.platforms.contains("routeros"))
            #expect(Set(model.platforms).count == model.platforms.count)
        }
    }
}
