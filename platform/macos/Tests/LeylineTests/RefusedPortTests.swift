import Foundation
import Testing
@testable import Leyline
@testable import LeylineKit

// A port that refuses is told apart from a device that does not answer:
// the SSH tab says that the device answered and the port or service is the
// question (ssh-keyscan writes the same line for both).
struct RefusedPortTests {
    @Test func aClosedPortIsRefusedAndAListeningOneIsNot() async {
        #expect(await SSHLocal.refusesConnections(host: "127.0.0.1", port: closedPort()))

        let listener = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(listener) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        #expect(bound == 0 && listen(listener, 1) == 0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &length) }
        }
        let port = UInt16(bigEndian: address.sin_port)
        #expect(await SSHLocal.refusesConnections(host: "127.0.0.1", port: port) == false)
    }

    @Test func aNameThatDoesNotResolveIsNotARefusal() async {
        #expect(await SSHLocal.refusesConnections(host: "no-such-host.invalid", port: 22) == false)
    }

    @MainActor @Test func theWordsSayTheDeviceAnsweredAndNeverThatItIsOff() {
        let text = SSHTabController.refusedText("192.0.2.10:2222")
        #expect(text.contains("192.0.2.10:2222"))
        #expect(!text.contains(LS("Check that the device is on and that the network or VPN to it works, then reconnect.")))
        let ended = SSHTabController.describe(.unreachable(SSHOutcome.refusedConnection)).0
        #expect(ended == LS("The device answered and refused the connection. The port may be wrong, or the service is down."))
        let timedOut = SSHTabController.describe(.unreachable("Connection timed out")).0
        #expect(timedOut != ended)
    }
}
