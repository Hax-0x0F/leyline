import LeylineFFI

/// The table of resources that leads a space's or location's overview.
enum OverviewTable {
    /// A location's resources, or every resource of the space.
    static func resources(_ space: SpaceNode, locationFile: String?) -> [ResourceNode] {
        if let locationFile { return space.locations.first { $0.file == locationFile }?.resources ?? [] }
        return space.resources + space.locations.flatMap(\.resources)
    }
}
