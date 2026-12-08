import Foundation

/// The key exchange that OpenSSH negotiated, read from its log file
/// (issue #49). `SSHCommand.arguments` asks for exactly one debug line for
/// it with `LogVerbose=kex.c:choose_kex():*`, which OpenSSH 10.5p1 writes
/// as
///
///     debug1: kex.c:choose_kex():871 (bin=/usr/bin/ssh, pid=123): kex: algorithm: mlkem768x25519-sha256
///
/// and `ssh -v` as `debug1: kex: algorithm: mlkem768x25519-sha256`. The
/// name comes from the client's own list of algorithms, so it is no text of
/// the server's. Only the SSH tab has it: sftp keeps no log file.
enum SSHKeyExchange {
    static let marker = "kex: algorithm: "

    /// The name in the last such line (a rekey logs it again), or `nil`
    /// when there is none or it is not a plain algorithm name.
    static func read(log: String) -> String? {
        for line in log.split(whereSeparator: \.isNewline).reversed() {
            guard line.hasPrefix("debug1: "), let range = line.range(of: marker) else { continue }
            let name = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            return isName(name) ? name : nil
        }
        return nil
    }

    /// An algorithm name as OpenSSH lists them: lower-case letters, digits
    /// and `-`, `.`, `_`, and `@` before a domain. Nothing else is shown.
    static func isName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 64
            && name.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.lowercaseLetters.contains($0)
                    || CharacterSet.decimalDigits.contains($0) || "@.-_".unicodeScalars.contains($0)) }
    }
}
