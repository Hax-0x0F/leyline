import Darwin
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

    func ports(_ bytes: [UInt8], received: Int = 256) -> [mach_port_t]? {
        bytes.withUnsafeBytes { HelperProcess.surfacePorts($0.baseAddress!, received: received) }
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
        #expect(ports(message(), received: HelperProcess.surfacesMessageSize - 1) == nil)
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
}
