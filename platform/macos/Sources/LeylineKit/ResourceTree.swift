import Foundation
import LeylineFFI

/// A resource in the sidebar with the resources nested under it.
public struct ResourceBranch: Equatable {
    public let node: ResourceNode
    public var children: [ResourceBranch]

    public init(node: ResourceNode, children: [ResourceBranch] = []) {
        self.node = node
        self.children = children
    }
}

/// A space's resources as a tree: a resource whose `parent` names another
/// resource of the space is shown under it (data model: `parent` stays in
/// its space). The tree is built from what the core read, also from files
/// with errors, so it never trusts the data:
///
/// - A parent id that no resource of the space has, or that several have,
///   leaves the resource where it would be without a parent.
/// - Resources whose parents form a loop stay where they would be without
///   a parent, so none of them disappears; the check reports the loop.
/// - Children keep the order of the space's lists, which is by name.
public enum ResourceTree {
    /// Every resource of the space, at its location or not.
    public static func all(_ space: SpaceNode) -> [ResourceNode] {
        space.resources + space.locations.flatMap(\.resources)
    }

    /// The resource whose id is `id`, if exactly one in the space has it.
    public static func resource(id: String, in space: SpaceNode) -> ResourceNode? {
        let found = all(space).filter { $0.id == id }
        return found.count == 1 ? found[0] : nil
    }

    /// The parent that the sidebar nests `node` under: one resource of the
    /// space, not in a loop of parents with it.
    public static func shownParent(of node: ResourceNode, in space: SpaceNode) -> ResourceNode? {
        guard let id = node.parent, let parent = resource(id: id, in: space), parent.file != node.file else { return nil }
        return inLoop(node, space) ? nil : parent
    }

    /// Whether following parents from `node` comes back to a resource met
    /// before.
    static func inLoop(_ node: ResourceNode, _ space: SpaceNode) -> Bool {
        var seen: Set<String> = [node.file]
        var current = node
        while let id = current.parent, let next = resource(id: id, in: space) {
            if !seen.insert(next.file).inserted { return true }
            current = next
        }
        return false
    }

    /// The space's resources nested under their parents: those of each
    /// location, in the order of `space.locations`, and those without one.
    /// A child shows under its parent wherever the parent is.
    public static func nest(_ space: SpaceNode) -> (locations: [[ResourceBranch]], top: [ResourceBranch]) {
        var children: [String: [ResourceNode]] = [:]
        var nested: Set<String> = []
        for node in all(space) {
            if let parent = shownParent(of: node, in: space) {
                children[parent.file, default: []].append(node)
                nested.insert(node.file)
            }
        }
        func branch(_ node: ResourceNode) -> ResourceBranch {
            ResourceBranch(node: node, children: (children[node.file] ?? []).map(branch))
        }
        func roots(_ list: [ResourceNode]) -> [ResourceBranch] {
            list.filter { !nested.contains($0.file) }.map(branch)
        }
        return (space.locations.map { roots($0.resources) }, roots(space.resources))
    }

    /// The resources whose shown parent is `node`, by name.
    public static func children(of node: ResourceNode, in space: SpaceNode) -> [ResourceNode] {
        all(space)
            .filter { shownParent(of: $0, in: space)?.file == node.file }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Whether `node` is `ancestor`, or has it among its parents.
    public static func isWithin(_ node: ResourceNode, _ ancestor: ResourceNode, in space: SpaceNode) -> Bool {
        var seen: Set<String> = []
        var current: ResourceNode? = node
        while let c = current, seen.insert(c.file).inserted {
            if c.file == ancestor.file { return true }
            current = c.parent.flatMap { resource(id: $0, in: space) }
        }
        return false
    }

    /// Why `node` cannot be moved under `target`, or `nil` if it can. Both
    /// are resources of `space`. Checked before anything is saved; the
    /// core checks the saved file again.
    public static func refusal(moving node: ResourceNode, under target: ResourceNode, in space: SpaceNode) -> MoveRefusal? {
        if node.file == target.file { return .itself }
        guard let id = target.id, resource(id: id, in: space) != nil else { return .targetWithoutID }
        if node.parent == id { return .alreadyThere }
        if isWithin(target, node, in: space) { return .loop }
        return nil
    }

    /// Resources of the space that `node` can be moved under, by name.
    public static func targets(for node: ResourceNode, in space: SpaceNode) -> [ResourceNode] {
        all(space)
            .filter { refusal(moving: node, under: $0, in: space) == nil }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// Why a resource is not moved under another.
public enum MoveRefusal: Equatable {
    /// Onto itself.
    case itself
    /// The other resource has no id, or its id is not unique in its space.
    case targetWithoutID
    /// It is there already.
    case alreadyThere
    /// The other resource is under it, so the parents would form a loop.
    case loop
    /// The other resource is in another space or workspace.
    case otherSpace
}
