import Foundation
import LeylineFFI

/// The sidebar's filter. It narrows the tree to resources whose name,
/// address, platform, category or id contains the text, ignoring case and
/// diacritics. A space or location whose name matches keeps everything in it.
public enum TreeFilter {
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    static func contains(_ text: String?, _ query: String) -> Bool {
        guard let text else { return false }
        return fold(text).contains(query)
    }

    public static func matches(_ resource: ResourceNode, _ query: String) -> Bool {
        let q = fold(query)
        return contains(resource.name, q) || contains(resource.address, q) || contains(resource.platform, q)
            || contains(resource.category, q) || contains(resource.id, q)
    }

    /// The tree narrowed by `query`. An empty query keeps the whole tree.
    public static func apply(_ query: String, to tree: WorkspaceTree) -> WorkspaceTree {
        let q = fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !q.isEmpty else { return tree }
        var result = tree
        result.spaces = tree.spaces.compactMap { space in
            if contains(space.name, q) || contains(space.folder, q) { return space }
            var kept = space
            kept.locations = space.locations.compactMap { location in
                if contains(location.name, q) { return location }
                var narrowed = location
                narrowed.resources = location.resources.filter { matches($0, q) }
                return narrowed.resources.isEmpty ? nil : narrowed
            }
            kept.resources = space.resources.filter { matches($0, q) }
            return kept.locations.isEmpty && kept.resources.isEmpty ? nil : kept
        }
        result.sharedProcedures = tree.sharedProcedures.filter { contains($0.title, q) }
        return result
    }
}
