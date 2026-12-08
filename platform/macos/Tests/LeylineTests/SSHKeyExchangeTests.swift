import Testing

@testable import Leyline

/// Issue #49: the key exchange is read from OpenSSH's log file. The lines
/// are synthetic, in the forms that OpenSSH 10.5p1 wrote on 2026-12-08 for a
/// throwaway `sshd` on 127.0.0.1 with `KexAlgorithms` set to each algorithm.
@Suite struct SSHKeyExchangeTests {
    /// With `LogVerbose=kex.c:choose_kex():*` and `LogLevel=VERBOSE`, as the
    /// SSH tab runs it, after a post-quantum and a classic key exchange.
    static let postQuantum = """
        debug1: kex.c:choose_kex():871 (bin=/usr/bin/ssh, pid=10707): kex: algorithm: mlkem768x25519-sha256
        Authenticated to 192.0.2.10 ([192.0.2.10]:22) using "password".
        """
    static let classic = """
        debug1: kex.c:choose_kex():871 (bin=/usr/bin/ssh, pid=10715): kex: algorithm: curve25519-sha256
        ** WARNING: connection is not using a post-quantum key exchange algorithm.
        ** This session may be vulnerable to "store now, decrypt later" attacks.
        ** The server may need to be upgraded. See https://openssh.com/pq.html
        Authenticated to 192.0.2.10 ([192.0.2.10]:22) using "publickey".
        """

    @Test func aPostQuantumKeyExchangeIsRead() {
        #expect(SSHKeyExchange.read(log: Self.postQuantum) == "mlkem768x25519-sha256")
    }

    @Test func aClassicKeyExchangeIsRead() {
        #expect(SSHKeyExchange.read(log: Self.classic) == "curve25519-sha256")
    }

    /// Another line number in another OpenSSH version, and the form of
    /// `ssh -v`, give the same name.
    @Test func otherFormsOfTheLineAreRead() {
        #expect(SSHKeyExchange.read(log: "debug1: kex.c:choose_kex():902 (bin=/usr/bin/ssh, pid=1): kex: algorithm: sntrup761x25519-sha512\n")
            == "sntrup761x25519-sha512")
        // A name with a domain, as OpenSSH's own extensions have.
        #expect(SSHKeyExchange.read(log: "debug1: kex: algorithm: kex-name-v1@example.com") == "kex-name-v1@example.com")
        #expect(SSHKeyExchange.read(log: "debug1: kex: algorithm: mlkem768x25519-sha256\r\n") == "mlkem768x25519-sha256")
    }

    /// A rekey logs it again: the last one counts.
    @Test func theLastLineCounts() {
        let log = Self.classic + "\ndebug1: kex.c:choose_kex():871 (bin=/usr/bin/ssh, pid=1): kex: algorithm: mlkem768x25519-sha256"
        #expect(SSHKeyExchange.read(log: log) == "mlkem768x25519-sha256")
    }

    @Test func noLineGivesNothing() {
        #expect(SSHKeyExchange.read(log: "") == nil)
        #expect(SSHKeyExchange.read(log: "Authenticated to 192.0.2.10 ([192.0.2.10]:22) using \"password\".") == nil)
        // The host key algorithm's line is not the key exchange.
        #expect(SSHKeyExchange.read(log: "debug1: kex: host key algorithm: ssh-ed25519") == nil)
    }

    /// Only a debug line counts, and only a plain algorithm name is shown.
    @Test func otherTextIsNeverShown() {
        #expect(SSHKeyExchange.read(log: "Received disconnect: kex: algorithm: mlkem768x25519-sha256") == nil)
        #expect(SSHKeyExchange.read(log: "debug1: kex: algorithm: Click here") == nil)
        #expect(SSHKeyExchange.read(log: "debug1: kex: algorithm: mlkem768\u{202E}x25519") == nil)
        #expect(SSHKeyExchange.read(log: "debug1: kex: algorithm: " + String(repeating: "a", count: 65)) == nil)
        #expect(SSHKeyExchange.read(log: "debug1: kex: algorithm: ") == nil)
    }
}
