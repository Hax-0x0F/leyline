import Darwin
import Foundation

/// Whether a connection to a host goes to the local network, as the core
/// counts it for reachability checks (core/docs/library.md, Reachability):
/// private, link-local, multicast and shared (100.64/10) addresses, IPv6
/// unique local and link-local, and `.local` names. Loopback is not the
/// local network.
public enum LocalAddress {
    /// The answer for an address or a `.local` name, without a lookup;
    /// `nil` for any other name.
    public static func isLocalLiteral(_ host: String) -> Bool? {
        var text = host
        if text.hasPrefix("["), text.hasSuffix("]") { text = String(text.dropFirst().dropLast()) }
        if let percent = text.firstIndex(of: "%") { text = String(text[..<percent]) }
        let name = text.hasSuffix(".") ? String(text.dropLast()) : text
        if name.lowercased().hasSuffix(".local") { return true }
        var v4 = in_addr()
        if inet_pton(AF_INET, text, &v4) == 1 {
            return isLocal(v4: withUnsafeBytes(of: v4.s_addr) { Array($0) })
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, text, &v6) == 1 {
            return isLocal(v6: withUnsafeBytes(of: v6) { Array($0) })
        }
        return nil
    }

    static func isLocal(v4 b: [UInt8]) -> Bool {
        b[0] == 10 || (b[0] == 172 && (16...31).contains(b[1])) || (b[0] == 192 && b[1] == 168)
            || (b[0] == 169 && b[1] == 254) || (224...239).contains(b[0]) || (b[0] == 100 && (64...127).contains(b[1]))
    }

    static func isLocal(v6 b: [UInt8]) -> Bool {
        // An IPv4 address in IPv6 form counts as the IPv4 address.
        if b[0..<10].allSatisfy({ $0 == 0 }), b[10] == 0xff, b[11] == 0xff { return isLocal(v4: Array(b[12...])) }
        return (b[0] & 0xfe) == 0xfc || (b[0] == 0xfe && (b[1] & 0xc0) == 0x80) || b[0] == 0xff
    }

    /// As `isLocalLiteral`, and looks a name up. **Blocks: worker-only.**
    public static func isLocalLookingUp(_ host: String) -> Bool {
        if let literal = isLocalLiteral(host) { return literal }
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, nil, &list) == 0 else { return false }
        defer { freeaddrinfo(list) }
        var next = list
        while let info = next {
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(info.pointee.ai_addr, info.pointee.ai_addrlen, &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0,
               isLocalLiteral(String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)) == true {
                return true
            }
            next = info.pointee.ai_next
        }
        return false
    }
}
