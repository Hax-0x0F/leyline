import Darwin
import IOSurface
import Testing
@testable import LeylineRDP

/// What the app takes from a received surfaces message: only the two send
/// rights of a message laid out as surface.rs sends it. Anything else goes
/// to `mach_msg_destroy`, never to `mach_port_deallocate`.
struct SurfaceMessageTests {
    /// A received surfaces message as the kernel writes it, with two names
    /// that are not ports of this task: the function only reads them.
    func message(_ change: (UnsafeMutableRawPointer) -> Void = { _ in }) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 256)
        bytes.withUnsafeMutableBytes { b in
            let p = b.baseAddress!
            p.storeBytes(of: UInt32(MACH_MSGH_BITS_COMPLEX) | 17, toByteOffset: 0, as: UInt32.self)
            p.storeBytes(of: UInt32(HelperProcess.surfacesMessageSize), toByteOffset: 4, as: UInt32.self)
            p.storeBytes(of: HelperProcess.surfacesMessageID, toByteOffset: 20, as: Int32.self)
            p.storeBytes(of: UInt32(2), toByteOffset: 24, as: UInt32.self)
            for (i, name) in [mach_port_t(0x1103), 0x1207].enumerated() {
                let d = 28 + 12 * i
                p.storeBytes(of: name, toByteOffset: d, as: mach_port_t.self)
                p.storeBytes(of: UInt8(MACH_MSG_TYPE_PORT_SEND), toByteOffset: d + 10, as: UInt8.self)
                p.storeBytes(of: UInt8(MACH_MSG_PORT_DESCRIPTOR), toByteOffset: d + 11, as: UInt8.self)
            }
            change(p)
        }
        return bytes
    }

    func ports(_ bytes: [UInt8]) -> [mach_port_t]? {
        bytes.withUnsafeBytes { HelperProcess.surfacePorts($0.baseAddress!) }
    }

    @Test func theHelpersMessageGivesItsTwoSendRights() {
        #expect(ports(message()) == [0x1103, 0x1207])
    }

    @Test func anotherIdOrASimpleMessageIsRefused() {
        #expect(ports(message { $0.storeBytes(of: Int32(0x4C59_0007), toByteOffset: 20, as: Int32.self) }) == nil)
        #expect(ports(message { $0.storeBytes(of: UInt32(17), toByteOffset: 0, as: UInt32.self) }) == nil)
    }

    @Test func anotherSizeOrDescriptorCountIsRefused() {
        for size in [HelperProcess.surfacesMessageSize - 4, HelperProcess.surfacesMessageSize + 12] {
            #expect(ports(message { $0.storeBytes(of: UInt32(size), toByteOffset: 4, as: UInt32.self) }) == nil)
        }
        for count in [UInt32(0), 1, 3, 0xFFFF_FFFF] {
            #expect(ports(message { $0.storeBytes(of: count, toByteOffset: 24, as: UInt32.self) }) == nil)
        }
    }

    /// Out-of-line memory or ports in the place of a port, or a receive or
    /// send-once right: `mach_port_deallocate` would leak or misuse them.
    @Test func aDescriptorThatIsNotOneSendRightIsRefused() {
        for i in 0..<2 {
            let d = 28 + 12 * i
            for kind in [MACH_MSG_OOL_DESCRIPTOR, MACH_MSG_OOL_PORTS_DESCRIPTOR, MACH_MSG_OOL_VOLATILE_DESCRIPTOR] {
                #expect(ports(message { $0.storeBytes(of: UInt8(kind), toByteOffset: d + 11, as: UInt8.self) }) == nil)
            }
            for disposition in [MACH_MSG_TYPE_PORT_RECEIVE, MACH_MSG_TYPE_PORT_SEND_ONCE] {
                #expect(ports(message { $0.storeBytes(of: UInt8(disposition), toByteOffset: d + 10, as: UInt8.self) }) == nil)
            }
        }
    }

    /// Sends this task a surfaces message for `surfaces` with a reply port,
    /// as another process could, and receives it: what the surface thread
    /// gets from the kernel.
    func receive(_ surfaces: [IOSurface], id: mach_msg_id_t = HelperProcess.surfacesMessageID,
                 reply: mach_port_t, into buf: UnsafeMutableRawPointer) throws {
        let task = mach_task_self_
        var port: mach_port_t = 0
        try #require(mach_port_allocate(task, MACH_PORT_RIGHT_RECEIVE, &port) == KERN_SUCCESS)
        defer { mach_port_destruct(task, port, 0, 0) }
        let names = surfaces.map { IOSurfaceCreateMachPort($0) }
        defer { for n in names { mach_port_deallocate(task, n) } }
        let size = HelperProcess.surfacesMessageSize
        buf.initializeMemory(as: UInt8.self, repeating: 0, count: 256)
        let bits = UInt32(MACH_MSG_TYPE_MAKE_SEND) | UInt32(MACH_MSG_TYPE_MAKE_SEND) << 8
        buf.storeBytes(of: bits | UInt32(MACH_MSGH_BITS_COMPLEX), toByteOffset: 0, as: UInt32.self)
        buf.storeBytes(of: UInt32(size), toByteOffset: 4, as: UInt32.self)
        buf.storeBytes(of: port, toByteOffset: 8, as: mach_port_t.self)
        buf.storeBytes(of: reply, toByteOffset: 12, as: mach_port_t.self)
        buf.storeBytes(of: id, toByteOffset: 20, as: Int32.self)
        buf.storeBytes(of: UInt32(names.count), toByteOffset: 24, as: UInt32.self)
        for (i, name) in names.enumerated() {
            let d = 28 + 12 * i
            buf.storeBytes(of: name, toByteOffset: d, as: mach_port_t.self)
            buf.storeBytes(of: UInt8(MACH_MSG_TYPE_COPY_SEND), toByteOffset: d + 10, as: UInt8.self)
            buf.storeBytes(of: UInt8(MACH_MSG_PORT_DESCRIPTOR), toByteOffset: d + 11, as: UInt8.self)
        }
        let hdr = buf.assumingMemoryBound(to: mach_msg_header_t.self)
        try #require(mach_msg(hdr, MACH_SEND_MSG, mach_msg_size_t(size), 0, 0, 0, 0) == KERN_SUCCESS)
        try #require(mach_msg(hdr, MACH_RCV_MSG, 0, 256, port, 0, 0) == KERN_SUCCESS)
    }

    func sendRefs(_ name: mach_port_t) -> mach_port_urefs_t {
        var n: mach_port_urefs_t = 0
        mach_port_get_refs(mach_task_self_, name, MACH_PORT_RIGHT_SEND, &n)
        return n
    }

    func surface() throws -> IOSurface {
        try #require(IOSurface(properties: [.width: 4, .height: 4, .bytesPerElement: 4,
                                            .pixelFormat: 0x4247_5241]))  // 'BGRA'
    }

    /// A well-formed message may still carry a reply port (or a voucher)
    /// in its header. Taking its surfaces releases that right too, and the
    /// descriptors' send rights; the surfaces stay with the app.
    @Test func takingTheSurfacesReleasesEveryRightTheMessageBrought() throws {
        let task = mach_task_self_
        var reply: mach_port_t = 0
        try #require(mach_port_allocate(task, MACH_PORT_RIGHT_RECEIVE, &reply) == KERN_SUCCESS)
        defer { mach_port_destruct(task, reply, 0, 0) }
        let surfaces = [try surface(), try surface()]
        let buf = UnsafeMutableRawPointer.allocate(byteCount: 256, alignment: 8)
        defer { buf.deallocate() }
        try receive(surfaces, reply: reply, into: buf)
        let names = try #require(HelperProcess.surfacePorts(buf))
        #expect(sendRefs(reply) == 1)
        #expect(names.map(sendRefs) == [1, 1])

        let got = try #require(HelperProcess.takeSurfaces(buf.assumingMemoryBound(to: mach_msg_header_t.self)))
        #expect(got.map(IOSurfaceGetID) == surfaces.map(IOSurfaceGetID))
        #expect(sendRefs(reply) == 0)
        #expect(names.map(sendRefs) == [0, 0])
    }

    /// A message refused is released the same way.
    @Test func aRefusedMessageReleasesEveryRightItBrought() throws {
        let task = mach_task_self_
        var reply: mach_port_t = 0
        try #require(mach_port_allocate(task, MACH_PORT_RIGHT_RECEIVE, &reply) == KERN_SUCCESS)
        defer { mach_port_destruct(task, reply, 0, 0) }
        let buf = UnsafeMutableRawPointer.allocate(byteCount: 256, alignment: 8)
        defer { buf.deallocate() }
        try receive([try surface(), try surface()], id: 0x4C59_0007, reply: reply, into: buf)
        let names = (0..<2).map { buf.load(fromByteOffset: 28 + 12 * $0, as: mach_port_t.self) }
        #expect(sendRefs(reply) == 1)
        #expect(HelperProcess.takeSurfaces(buf.assumingMemoryBound(to: mach_msg_header_t.self)) == nil)
        #expect(sendRefs(reply) == 0)
        #expect(names.map(sendRefs) == [0, 0])
    }
}
