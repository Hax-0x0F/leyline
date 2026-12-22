import IOSurface
import Testing
@testable import LeylineRDP

/// The order the session reports surfaces and frames in, whatever order the
/// Mach port and the pipe give them.
struct SurfaceOrderTests {
    /// One surface whose width names its generation.
    func surfaces(_ generation: Int) -> [IOSurface] {
        [IOSurface(properties: [.width: generation, .height: 4, .bytesPerElement: 4,
                                .pixelFormat: 0x4247_5241])!]
    }

    func words(_ events: [RDPSessionEvent]) -> [String] {
        events.map { e in
            switch e {
            case .surfaces(let l): "surfaces \(l.first?.width ?? 0)"
            case .frame(let i): "frame \(i)"
            default: "other"
            }
        }
    }

    @Test func theEventFirstHoldsTheLatestFrameUntilTheSurfacesCome() {
        var o = SurfaceOrder()
        #expect(words(o.announce(1)) == [])
        #expect(words(o.frame(0)) == [])
        #expect(words(o.frame(1)) == [])
        #expect(words(o.receive(1, surfaces(1))) == ["surfaces 1", "frame 1"])
        #expect(words(o.frame(0)) == ["frame 0"])
    }

    @Test func theSurfacesFirstWaitForTheirEvent() {
        var o = SurfaceOrder()
        #expect(words(o.receive(1, surfaces(1))) == [])
        #expect(words(o.announce(1)) == ["surfaces 1"])
        #expect(words(o.frame(0)) == ["frame 0"])
        // The next size's surfaces do not replace the picture before the
        // last frames of this one have passed.
        #expect(words(o.receive(2, surfaces(2))) == [])
        #expect(words(o.frame(1)) == ["frame 1"])
        #expect(words(o.announce(2)) == ["surfaces 2"])
    }

    @Test func overlappingSizesShowTheLastOne() {
        var o = SurfaceOrder()
        #expect(words(o.announce(1)) == [])
        #expect(words(o.frame(0)) == [])
        #expect(words(o.announce(2)) == [])
        // Too late for the first size, and its frame is gone.
        #expect(words(o.receive(1, surfaces(1))) == [])
        #expect(words(o.receive(2, surfaces(2))) == ["surfaces 2"])
        // All the surfaces ahead of all the events.
        #expect(words(o.receive(3, surfaces(3))) == [])
        #expect(words(o.receive(4, surfaces(4))) == [])
        #expect(words(o.announce(3)) == ["surfaces 3"])
        #expect(words(o.announce(4)) == ["surfaces 4"])
    }

    /// Lost, refused or never sent: its frames are not shown, and the next
    /// size is, also after a lost link.
    @Test func aGenerationThatNeverComesHoldsBackOnlyItsOwnFrames() {
        var o = SurfaceOrder()
        _ = o.receive(1, surfaces(1))
        _ = o.announce(1)
        #expect(words(o.announce(2)) == [])
        #expect(words(o.frame(1)) == [])
        #expect(words(o.announce(3)) == [])
        #expect(words(o.receive(3, surfaces(3))) == ["surfaces 3"])
        #expect(words(o.frame(0)) == ["frame 0"])
    }

    @Test func theSurfacesKeptAheadAreBoundedAndTheNewestStay() {
        var o = SurfaceOrder()
        let last = UInt32(SurfaceOrder.aheadLimit + 1)
        for g in 1...last { _ = o.receive(g, surfaces(Int(g))) }
        #expect(words(o.announce(1)) == [])
        #expect(words(o.announce(last)) == ["surfaces \(last)"])
    }

    @Test func nothingIsReportedAfterTheEnd() {
        var o = SurfaceOrder()
        _ = o.announce(1)
        _ = o.frame(0)
        o.end()
        #expect(words(o.receive(1, surfaces(1))) == [])
        #expect(words(o.frame(1)) == [])
    }
}
