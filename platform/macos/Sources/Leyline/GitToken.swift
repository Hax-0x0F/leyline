import AppKit
import LeylineFFI
import LeylineKit

/// How a remote over HTTPS is reached (ADR 0033, section 10; ADR 0025,
/// section 3): with a token that the core keeps in the keychain under the
/// host, and gives to git through the askpass program. No call returns the
/// token, and nothing here logs it or what a person typed.
@MainActor
enum GitHTTPS {
    /// The askpass program in the app bundle. Tests name the built one.
    static var askpass = LoginsHub.askpassHelper

    /// Where the core makes the private socket of the hand-over, as for SSH.
    static var socketFolder: String { NSTemporaryDirectory() }

    nonisolated static func isHTTPS(_ url: String) -> Bool {
        url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("https://")
    }

    /// The host of the HTTPS address for which git says that the server did
    /// not accept the login, or `nil` for any other failure. Git runs with
    /// `LC_ALL=C`, so its words are fixed; checked with git 2.54.0 against a
    /// local server on 2026-12-22: a 401 gives `Authentication failed for
    /// '<url>'`, a 403 `unable to access '<url>': The requested URL returned
    /// error: 403`. Only git's own `fatal:` lines count: what a server writes
    /// comes with `remote:` before it. The host is for a sentence; the token
    /// step always takes the remote's own address.
    nonisolated static func refusedHost(_ message: String) -> String? {
        // The core's words for any failed call come first (`GitError::Failed`).
        let text = message.hasPrefix("git failed: ") ? String(message.dropFirst("git failed: ".count)) : message
        for line in text.split(separator: "\n") where line.hasPrefix("fatal: ") {
            let denied = line.hasPrefix("fatal: Authentication failed for 'https://")
                || (line.hasPrefix("fatal: unable to access 'https://")
                    && (line.hasSuffix("returned error: 401") || line.hasSuffix("returned error: 403")))
            guard denied, let start = line.firstIndex(of: "'") else { continue }
            let rest = line[line.index(after: start)...]
            guard let end = rest.firstIndex(of: "'"), let url = URLComponents(string: String(rest[..<end])),
                  let host = url.host else { continue }
            return url.port.map { "\(host):\($0)" } ?? host
        }
        return nil
    }

    /// Says that the server did not accept the token, and offers to replace
    /// it. `true` when a new one was saved: the caller runs its operation
    /// once more.
    static func offerNewToken(for url: String, host: String, in window: NSWindow?) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = LGf("The server did not accept the token for %@", D(host))
        alert.informativeText = LG("It may have expired, been revoked, or lack read and write access to this repository.")
        alert.addButton(withTitle: LG("Replace Token…"))
        alert.addButton(withTitle: LG("Cancel")).keyEquivalent = "\u{1b}"
        DebugBridge.log("git token refused")
        guard Alerts.index(await Alerts.run(alert, in: window)) == 0 else { return false }
        return await tokenStep(for: url, in: window, replacing: true)
    }

    /// The repository of `core`, which may reach an HTTPS remote.
    static func open(_ core: OpenWorkspace, paths: GitPaths) async -> Result<GitRepo, GitFailure> {
        let askpass = askpass
        let folder = socketFolder
        let keychain = LoginsHub.keychain
        return await NoteWrites.shared.git { try core.openGitHttps(paths: paths, askpass: askpass, socketFolder: folder, keychain: keychain) }
    }

    /// The guided step for the token of `url`'s host: what to make on the
    /// server, a secure field, and for a kept token Replace and Remove.
    /// `true` when a token for the host is kept and the person goes on.
    /// `replacing`: the kept one was refused, so a new one is asked for.
    static func tokenStep(for url: String, in window: NSWindow?, replacing: Bool = false) async -> Bool {
        let keychain = LoginsHub.keychain
        guard let shown = try? gitRemoteView(url: url) else { return false }
        let host = shown.port.map { "\(D(shown.host)):\($0)" } ?? D(shown.host)
        var problem: String?
        while true {
            let kept = await offMain { () -> Result<Bool, GitFailure> in
                Self.attempt { try gitTokenKept(keychain: keychain, url: url) }
            }
            guard case let .success(isKept) = kept else {
                if case let .failure(failure) = kept { await tell(LG("The token cannot be read"), GitText.failure(failure), in: window) }
                return false
            }
            let alert = NSAlert()
            alert.messageText = LGf("Access token for %@", host)
            alert.informativeText = (problem.map { $0 + "\n\n" } ?? "")
                + LGf("Make an access token on your git server with read and write access to repositories, only to this one if the server can. Leyline keeps it in your keychain and gives it to %@ only.", host)
            let form = TokenForm(host: host, kept: isKept && !replacing)
            alert.accessoryView = form.view
            alert.addButton(withTitle: LG("Continue"))
            alert.addButton(withTitle: LG("Cancel")).keyEquivalent = "\u{1b}"
            if !isKept || replacing { alert.window.initialFirstResponder = form.field }
            DebugBridge.log("git token step shown host=\(shown.host) kept=\(isKept) replacing=\(replacing)")
            let answer = Alerts.index(await Alerts.run(alert, in: window))
            var token = form.field.stringValue
            form.field.stringValue = ""
            guard answer == 0 else {
                DebugBridge.log("git token step cancelled")
                return false
            }
            if form.removed {
                let cleared = await offMain { () -> Result<Void, GitFailure> in
                    Self.attempt { try gitTokenClear(keychain: keychain, url: url) }
                }
                if case let .failure(failure) = cleared {
                    await tell(LG("The token was not removed"), GitText.failure(failure), in: window)
                    return false
                }
                DebugBridge.log("git token removed host=\(shown.host)")
                // Without a new token there is nothing to go on with.
                if token.isEmpty { return false }
            }
            // A kept token that nobody replaces is used as it is.
            if token.isEmpty, isKept, !replacing, !form.removed { return true }
            token = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else {
                problem = LG("Type the token first.")
                continue
            }
            let typed = token
            let saved = await offMain { () -> Result<GitTokenHost, GitFailure> in
                Self.attempt { try gitTokenSet(keychain: keychain, url: url, token: typed) }
            }
            switch saved {
            case .success:
                DebugBridge.log("git token saved host=\(shown.host)")
                return true
            case .failure(.LocalState):
                // The core's words name no token; these say what to do.
                problem = LG("The token was not saved. It has only visible characters, without spaces or line breaks.")
            case let .failure(failure):
                await tell(LG("The token was not saved"), GitText.failure(failure), in: window)
                return false
            }
        }
    }

    private nonisolated static func attempt<T>(_ work: () throws -> T) -> Result<T, GitFailure> {
        do { return .success(try work()) } catch let failure as GitFailure { return .failure(failure) } catch {
            return .failure(.LocalState(message: error.localizedDescription))
        }
    }

    private static func tell(_ title: String, _ text: String, in window: NSWindow?) async {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: LG("OK"))
        _ = await Alerts.run(alert, in: window)
    }
}

extension GitWorkspaceModel {
    /// For a failure of an operation that a person started: when the server
    /// refused the token of an HTTPS remote, offers a new one, once. `nil`
    /// for any other failure; otherwise whether to run the operation again
    /// (`false`: the person stopped here).
    func replaceRefusedToken(_ failure: GitFailure, repo: GitRepo, logins: Logins, tried: inout Bool) async -> Bool? {
        guard !tried, case let .Failed(message) = failure, let host = GitHTTPS.refusedHost(message) else { return nil }
        // The remote's own address, read now: never one from git's words.
        let read = await offMain { (try? repo.pushInfo(logins: logins))?.url }
        guard let url = read ?? remote?.url, GitHTTPS.isHTTPS(url) else { return nil }
        tried = true
        return await GitHTTPS.offerNewToken(for: url, host: host, in: sheetWindow)
    }
}

/// The alert's fields: for a new token the secure field; for a kept one
/// "Saved for <host>" with Replace, which shows the field, and Remove.
@MainActor
final class TokenForm: NSObject {
    let view: NSView
    let field = NSSecureTextField(string: "")
    /// The person chose Remove; Continue does it.
    private(set) var removed = false
    private let status: NSTextField
    private let replace = NSButton(title: LG("Replace"), target: nil, action: nil)
    private let remove = NSButton(title: LG("Remove"), target: nil, action: nil)

    init(host: String, kept: Bool) {
        status = NSTextField(labelWithString: LGf("Saved for %@", host))
        field.placeholderString = LG("Token")
        field.setAccessibilityLabel(LGf("Access token for %@", host))
        field.setAccessibilityIdentifier("gitToken.field")
        field.widthAnchor.constraint(equalToConstant: 300).isActive = true
        status.setAccessibilityIdentifier("gitToken.status")
        replace.setAccessibilityIdentifier("gitToken.replace")
        remove.setAccessibilityIdentifier("gitToken.remove")
        for button in [replace, remove] { button.controlSize = .small }
        let row = NSStackView(views: [status, replace, remove])
        row.spacing = 8
        let stack = NSStackView(views: [row, field])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        view = stack
        super.init()
        replace.target = self
        replace.action = #selector(replacePressed(_:))
        remove.target = self
        remove.action = #selector(removePressed(_:))
        row.isHidden = !kept
        field.isHidden = kept
        // The alert lays the accessory view out at this size: one line for a
        // new token, and room for the field under a kept one.
        stack.setFrameSize(NSSize(width: 320, height: kept ? 56 : 24))
    }

    @objc private func replacePressed(_ sender: Any?) {
        field.isHidden = false
        field.window?.makeFirstResponder(field)
        DebugBridge.log("git token replace chosen")
    }

    @objc private func removePressed(_ sender: Any?) {
        removed = true
        status.stringValue = LG("The token will be removed.")
        remove.isEnabled = false
        replace.isEnabled = false
        field.isHidden = false
        DebugBridge.log("git token remove chosen")
    }
}
