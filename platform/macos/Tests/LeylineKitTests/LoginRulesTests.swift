import Foundation
import LeylineFFI
import Testing
@testable import LeylineKit

@Suite struct LoginRulesTests {
    @Test func autoLockIsFifteenMinutesUnlessSetInRange() {
        #expect(LoginRules.autoLockMinutes(nil) == 15)
        #expect(LoginRules.autoLockMinutes(1) == 1)
        #expect(LoginRules.autoLockMinutes(240) == 240)
        for wrong in [0, -5, 241, 10_000] { #expect(LoginRules.autoLockMinutes(wrong) == 15) }
    }

    /// Only an accepted login is accepted; anything else stops the entry
    /// in the core, as a rejection does.
    @Test func outcomesMapToTheServersAnswer() {
        #expect(LoginRules.result(.authenticated) == .accepted)
        #expect(LoginRules.result(.rejected) == .rejected)
        #expect(LoginRules.result(.hostKeyRefused) == .unknown)
        #expect(LoginRules.result(.unreachable("timeout")) == .unknown)
        #expect(LoginRules.result(.other(code: 255)) == .unknown)
    }

    @Test func helpersLiveInTheBundle() {
        let bundle = URL(fileURLWithPath: "/Applications/Leyline.app")
        let paths = LoginRules.helperPaths(bundle: bundle, support: URL(fileURLWithPath: "/tmp/support"), bwProgram: "")
        #expect(paths.vaultHelper == "/Applications/Leyline.app/Contents/Helpers/leyline-vault-helper")
        #expect(paths.bwProgram == nil, "an empty setting is no program")
        #expect(paths.bwData == "/tmp/support/bw")
        #expect(LoginRules.askpassHelper(bundle: bundle) == "/Applications/Leyline.app/Contents/Helpers/leyline-askpass")
        #expect(LoginRules.helperPaths(bundle: bundle, support: bundle, bwProgram: "/opt/homebrew/bin/bw").bwProgram
            == "/opt/homebrew/bin/bw")
    }

    /// The binding names the port OpenSSH really uses.
    @Test func thePortIsTheOneOpenSSHUses() {
        #expect(LoginRules.port(nil) == 22)
        #expect(LoginRules.port(2222) == 2222)
    }

    /// A handed password reaches OpenSSH only through the askpass helper:
    /// the environment names the helper and the socket, never a value.
    @Test func askpassEnvironmentNamesOnlyTheHelperAndTheSocket() {
        let askpass = SSHAskpass(helper: "/Applications/Leyline.app/Contents/Helpers/leyline-askpass",
                                 socket: "/tmp/ley-1-2-3/s")
        let env = SSHCommand.environment(home: "/tmp/x", language: "en_US.UTF-8", askpass: askpass)
        #expect(env["SSH_ASKPASS"] == askpass.helper)
        #expect(env["SSH_ASKPASS_REQUIRE"] == "force")
        #expect(env["LEYLINE_ASKPASS_SOCKET"] == "/tmp/ley-1-2-3/s")
        #expect(env["DISPLAY"] == nil)
        #expect(env["SSH_AUTH_SOCK"] == nil)
        #expect(Set(env.keys) == ["PATH", "HOME", "TERM", "LANG", "SSH_ASKPASS", "SSH_ASKPASS_REQUIRE", "LEYLINE_ASKPASS_SOCKET"])
        // Without a handed password, OpenSSH asks only in the terminal.
        let typed = SSHCommand.environment(home: "/tmp/x", language: nil)
        #expect(typed["SSH_ASKPASS_REQUIRE"] == "never")
        #expect(typed["LEYLINE_ASKPASS_SOCKET"] == nil)
    }

    @Test func typedTextBecomesBytes() {
        #expect(LoginRules.bytes("zażółć") == Data("zażółć".utf8))
    }
}
