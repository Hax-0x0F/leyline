import Foundation
import LeylineFFI
import Testing
@testable import LeylineKit

// What an empty field of a form gets (data model, Inheritance), checked
// against what the core resolves for the example workspace.

private let spaceDefaults = [
    ProtocolDefault(protocol: .ssh, login: .personal(slot: "admin", method: nil), port: 2200, route: "route-1"),
    ProtocolDefault(protocol: .web, login: nil, port: nil, route: "route-2"),
]

@Suite struct InheritedValuesTests {
    @Test func anEmptyPortTakesTheSpacesThenTheProtocolsDefault() {
        let context = InheritedValues.Context(space: spaceDefaults)
        #expect(InheritedValues.port(.ssh, context) == .inherited(2200, .space))
        #expect(InheritedValues.port(.rdp, context) == .unset)
        #expect(InheritedValues.standardPort(.rdp) == 3389)
        #expect(InheritedValues.standardPort(.ssh) == 22)
        #expect(InheritedValues.standardPort(.sftp) == 22)
        #expect(InheritedValues.standardPort(.telnet) == 23)
        #expect(InheritedValues.standardPort(.vnc) == 5900)
        #expect(InheritedValues.standardPort(.web) == nil)
    }

    /// An `sftp` entry does not take the port or login of `ssh` defaults,
    /// and a `web` entry inherits only the route.
    @Test func onlySomeProtocolsInheritPortAndLogin() {
        let sftp = [ProtocolDefault(protocol: .sftp, login: nil, port: 2222, route: nil)]
        #expect(InheritedValues.port(.sftp, .init(space: sftp)) == .unset)
        #expect(InheritedValues.login(.web, .init(space: spaceDefaults)) == .unset)
        #expect(InheritedValues.route(.web, .init(space: spaceDefaults)) == .inherited(.init(id: "route-2"), .space))
        #expect(InheritedValues.route(.mcp, .init(space: spaceDefaults)) == .unset)
        #expect(InheritedValues.login(.ssh, .init(space: spaceDefaults))
            == .inherited(.personal(slot: "admin", method: nil), .space))
    }

    /// A location comes before the space, and the shell cannot read its
    /// defaults: it names neither.
    @Test func aLocationIsNeverSkipped() {
        let context = InheritedValues.Context(hasLocation: true, space: spaceDefaults)
        #expect(InheritedValues.port(.ssh, context) == .locationOrSpace)
        #expect(InheritedValues.route(.ssh, context) == .locationOrSpace)
        #expect(InheritedValues.login(.ssh, context) == .locationOrSpace)
    }

    @Test func aSpaceThatCannotBeReadIsSaidSo() {
        #expect(InheritedValues.port(.ssh, .init(space: nil)) == .unreadable)
    }

    /// For an entry of the saved file, the core's own resolution wins: it
    /// knows the location. An entry's own value is not an inherited one.
    @Test func aSavedEntryUsesWhatTheCoreResolved() throws {
        let here = URL(fileURLWithPath: #filePath)
        let example = here.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let core = try openWorkspace(path: example.path, limits: defaultLimits())
        let details = try #require(core.resource(file: "spaces/lab/resources/router01.yml"))
        guard case let .resolved(_, _, access, _) = details.inheritance else {
            Issue.record("router01 does not resolve")
            return
        }
        let ssh = try #require(access.first { $0.protocol == .ssh })
        let context = InheritedValues.Context(saved: ssh, hasLocation: true, space: nil)
        guard case let .inherited(route, level) = InheritedValues.route(.ssh, context) else {
            Issue.record("the route is not inherited: \(InheritedValues.route(.ssh, context))")
            return
        }
        #expect(level == .space || level == .location)
        #expect(route.name?.isEmpty == false)

        var own = ssh
        own.port = .set(value: 2022, from: ValueSource(level: .access, objectId: "x", file: "f", pointer: "/p",
                                                       field: "port", line: nil))
        #expect(InheritedValues.port(.ssh, .init(saved: own, hasLocation: true)) == .locationOrSpace)
    }
}
