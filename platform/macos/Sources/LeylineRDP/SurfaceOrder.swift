// The surfaces come over a Mach port and the events about them over the
// helper's standard output, so the two can arrive in either order. This puts
// them in one: a generation's surfaces, then its frames.
import IOSurface

/// The helper writes, in this order, a `surfaces` event with a generation
/// and then the frames on those surfaces (`announce`, `frame`). The surfaces
/// of that generation come by themselves (`receive`). Each call returns what
/// to report now. Nothing waits: until a generation's surfaces are here, only
/// its latest frame is kept, and the next generation drops it.
struct SurfaceOrder {
    /// The most surfaces kept ahead of their event. More than one only when
    /// sizes change faster than the events are read; past this the oldest go.
    static let aheadLimit = 4

    /// The generation of the last `surfaces` event.
    private var announced: UInt32 = 0
    /// The generation whose surfaces were reported.
    private var reported: UInt32 = 0
    /// Received and not yet announced, oldest first.
    private var ahead: [(generation: UInt32, surfaces: [IOSurface])] = []
    private var heldFrame: Int?
    private var over = false

    mutating func announce(_ generation: UInt32) -> [RDPSessionEvent] {
        announced = generation
        // It names a surface of the generation before.
        heldFrame = nil
        return report()
    }

    mutating func receive(_ generation: UInt32, _ surfaces: [IOSurface]) -> [RDPSessionEvent] {
        // An older size than the helper draws now is of no use.
        guard generation >= announced else { return [] }
        ahead.append((generation, surfaces))
        if ahead.count > Self.aheadLimit { ahead.removeFirst() }
        return report()
    }

    mutating func frame(_ index: Int) -> [RDPSessionEvent] {
        guard !over else { return [] }
        if reported == announced { return [.frame(index: index)] }
        heldFrame = index
        return []
    }

    /// The session ended: nothing more is reported.
    mutating func end() {
        over = true
        ahead = []
    }

    private mutating func report() -> [RDPSessionEvent] {
        guard !over, reported != announced,
              let found = ahead.first(where: { $0.generation == announced }) else { return [] }
        reported = announced
        ahead.removeAll { $0.generation <= announced }
        var events: [RDPSessionEvent] = [.surfaces(found.surfaces)]
        if let index = heldFrame { events.append(.frame(index: index)) }
        heldFrame = nil
        return events
    }
}
