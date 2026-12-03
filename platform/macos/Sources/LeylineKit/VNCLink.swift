import Foundation

/// The link that opens a VNC access entry in macOS Screen Sharing, for a
/// person only, outside Leyline. It holds only the host and port: never a
/// user name or a password.
public enum VNCLink {
    /// `vnc://host[:port]`, or `nil` for a host that is not a plain name or
    /// address (the core's `ssh_host_is_valid`).
    public static func url(host: String, port: UInt16?) -> URL? {
        guard SSHCommand.safeHost(host) else { return nil }
        // An IPv6 address goes in brackets, with its zone's `%` encoded.
        let name = host.contains(":") ? "[\(host.replacingOccurrences(of: "%", with: "%25"))]" : host
        let text = "vnc://\(name)" + (port.map { ":\($0)" } ?? "")
        guard let url = URL(string: text), url.user == nil, url.password == nil, url.path.isEmpty, url.query == nil else {
            return nil
        }
        return url
    }
}
