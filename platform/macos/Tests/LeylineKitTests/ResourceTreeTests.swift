import Foundation
import LeylineFFI
import Testing
@testable import LeylineKit

// The sidebar's tree of resources (issue #97): nesting under `parent`, data
// that the check reports as wrong, and the moves a drop may make.

private func node(_ name: String, id: String? = nil, parent: String? = nil) -> ResourceNode {
    ResourceNode(
        file: "spaces/lab/resources/\(name).yml", id: id ?? name, name: name, resourceType: .device, category: nil,
        platform: nil, address: nil, parent: parent, status: .active, problems: ProblemCounts(errors: 0, warnings: 0)
    )
}

private func space(_ resources: [ResourceNode], rack: [ResourceNode] = []) -> SpaceNode {
    let none = ProblemCounts(errors: 0, warnings: 0)
    return SpaceNode(
        folder: "lab", id: "lab-id", name: "Lab", problems: none,
        locations: [LocationNode(file: "spaces/lab/locations/rack.yml", id: "rack", name: "Rack", problems: none, resources: rack)],
        resources: resources
    )
}

private func names(_ branches: [ResourceBranch]) -> [String] {
    branches.map { b in b.children.isEmpty ? b.node.name : "\(b.node.name)(\(names(b.children).joined(separator: ",")))" }
}

@Suite struct ResourceTreeTests {
    @Test func aResourceIsNestedUnderItsParentWhereverTheParentIs() {
        let lab = space(
            [node("guest", parent: "host"), node("nas"), node("switch", parent: "router")],
            rack: [node("host"), node("router"), node("vm2", parent: "guest")]
        )
        let tree = ResourceTree.nest(lab)
        #expect(names(tree.top) == ["nas"])
        #expect(names(tree.locations[0]) == ["host(guest(vm2))", "router(switch)"])
        #expect(ResourceTree.children(of: node("host"), in: lab).map(\.name) == ["guest"])
    }

    /// Data that the check reports stays visible: a missing or repeated
    /// parent id, a resource as its own parent, and a loop.
    @Test func aWrongParentLeavesTheResourceInItsPlace() {
        let lab = space([
            node("orphan", parent: "missing"),
            node("twin-a", id: "twin"), node("twin-b", id: "twin"), node("child", parent: "twin"),
            node("self", parent: "self"),
            node("a", parent: "b"), node("b", parent: "a"), node("c", parent: "a"),
        ])
        let tree = ResourceTree.nest(lab)
        #expect(names(tree.top) == ["orphan", "twin-a", "twin-b", "child", "self", "a", "b", "c"])
    }

    @Test func aMoveThatWouldMakeALoopIsRefused() {
        let host = node("host"), guest = node("guest", parent: "host"), app = node("app", parent: "guest")
        let other = node("other")
        let lab = space([host, guest, app, other])
        #expect(ResourceTree.refusal(moving: host, under: app, in: lab) == .loop)
        #expect(ResourceTree.refusal(moving: host, under: guest, in: lab) == .loop)
        #expect(ResourceTree.refusal(moving: host, under: host, in: lab) == .itself)
        #expect(ResourceTree.refusal(moving: guest, under: host, in: lab) == .alreadyThere)
        #expect(ResourceTree.refusal(moving: app, under: host, in: lab) == nil)
        #expect(ResourceTree.refusal(moving: host, under: other, in: lab) == nil)
        #expect(ResourceTree.targets(for: host, in: lab).map(\.name) == ["other"])
        #expect(ResourceTree.targets(for: app, in: lab).map(\.name) == ["host", "other"])
    }

    @Test func aResourceWithoutAUniqueIDIsNoParent() {
        let lonely = ResourceNode(
            file: "spaces/lab/resources/x.yml", id: nil, name: "x", resourceType: nil, category: nil, platform: nil,
            address: nil, parent: nil, status: nil, problems: ProblemCounts(errors: 1, warnings: 0)
        )
        let lab = space([node("a"), lonely])
        #expect(ResourceTree.refusal(moving: node("a"), under: lonely, in: lab) == .targetWithoutID)
    }
}
