import AppKit
import LeylineFFI
import LeylineKit
import Testing
@testable import Leyline

/// The texts and the picker of logins from vaults (ADR 0004).
@MainActor
@Suite struct LoginFlowTests {
    /// Every code the core can give has its own text, never the fallback.
    @Test func everyCodeHasItsOwnText() {
        for code in SSHLoginFlow.refusalCodes {
            let text = SSHLoginFlow.refusalText(code)
            #expect(!text.isEmpty && !text.contains("(\(code))"), "\(code)")
        }
        for code in SSHLoginFlow.pickerCodes {
            let text = SSHLoginFlow.pickerText(code)
            #expect(!text.isEmpty && !text.contains("(\(code))"), "\(code)")
        }
        #expect(SSHLoginFlow.refusalText("something-new").contains("something-new"))
        for failure in [HandFailure.UnknownToken, .Locked, .Missing, .Stale, .Unavailable, .Socket, .NotFilled, .AlreadyFilled] {
            #expect(!SSHLoginFlow.handText(failure).isEmpty)
        }
        for failure in [UnlockFailure.NotMapped, .NoBwProgram, .WrongPassword, .ProgramUnsafe, .Unavailable,
                        .Refused(code: "x"), .Cancelled, .NeedsTypedPassword, .MappingChanged] {
            #expect(!SSHLoginFlow.unlockText(failure).isEmpty)
        }
    }

    /// When a workspace's logins cannot be opened, the screens that fall
    /// back to typing the login say why, and never that slots or vaults are
    /// not built.
    @Test func everyReasonLoginsCannotBeUsedSaysWhy() {
        let errors: [LoginsError] = [.NoWorkspaceId, .LocalState(message: "synthetic reason"), .UnknownToken, .AutoLockOutOfRange]
        for error in errors {
            let text = LoginsHub.unavailableText(error)
            #expect(!text.isEmpty && !text.contains("%") && !text.contains("not set up yet"), "\(error)")
        }
        #expect(LoginsHub.unavailableText(.LocalState(message: "synthetic reason")).contains("synthetic reason"))
    }

    /// A GUI loop's empty `--logins-state` file is a new person, as a
    /// missing file is, not a damaged state that turns logins off.
    @Test func anEmptyLoginsStateFileIsANewPerson() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let empty = folder.appendingPathComponent("empty.json")
        try Data().write(to: empty)
        let stored = folder.appendingPathComponent("stored.json")
        try Data("{}".utf8).write(to: stored)
        #expect(MemoryLocalState.seed(atPath: empty.path) == nil)
        #expect(MemoryLocalState.seed(atPath: folder.appendingPathComponent("missing.json").path) == nil)
        #expect(MemoryLocalState.seed(atPath: stored.path) == Data("{}".utf8))
    }

    /// Every way a quick unlock ends with the password field says why,
    /// except the person's own cancel; turning it on lists what it adds.
    @MainActor @Test func everyQuickUnlockEndHasItsText() {
        let reasons: [QuickUnlock.Reason] = [.cancelled, .failed("synthetic"), .invalidated, .rejected, .needsLogin,
                                             .mappingChanged, .core(.Unavailable), .notOffered]
        #expect(Set(reasons.map(QuickUnlockText.code)).count == reasons.count)
        for reason in reasons where reason != .cancelled {
            let text = QuickUnlockText.problem(reason) ?? ""
            #expect(!text.isEmpty && !text.contains("%"), "\(reason)")
        }
        #expect(QuickUnlockText.problem(.cancelled) == nil)
        #expect(QuickUnlockText.threats.count == 4)
        #expect(QuickUnlockText.unlockReason("kdbx:lab").contains("lab"))
        #expect(QuickUnlockText.turnOnReason("vaultwarden").contains("Vaultwarden"))
    }

    /// The codes that the brief names for SFTP, Telnet and VNC: SFTP is no
    /// longer refused, the other two are.
    @Test func telnetAndVncKeepTheirRefusals() {
        #expect(SSHLoginFlow.refusalCodes.contains("plain-text-typed-only"))
        #expect(SSHLoginFlow.refusalCodes.contains("opens-outside-leyline"))
        #expect(!SSHLoginFlow.refusalCodes.contains("sftp-not-yet"))
    }

    /// Issue #5: on the first use one emergency screen also shows the
    /// binding; the emergency sentence comes first, and every fact has its
    /// own line for VoiceOver.
    @Test func theEmergencyScreenShowsItsBindingOnTheFirstUse() {
        let root = ShownText(text: "root", cut: false, suspicious: false)
        let binding = BindingSummary(access: "break-glass", protocol: .ssh, origin: nil, address: "192.0.2.21", port: 22, account: root,
                                     method: "key", credentialKind: "key", credential: "SHA256:synthetic", unverifiedTarget: false,
                                     emergency: true)
        let first = SSHLoginFlow.emergencyLines(target: "192.0.2.21", port: binding.port, account: root, accessName: "Break-glass",
                                                binding: binding)
        let again = SSHLoginFlow.emergencyLines(target: "192.0.2.21", port: binding.port, account: root, accessName: "Break-glass",
                                                binding: nil)
        let emergency = LL("This login is for emergencies. Leyline never uses it by itself, and asks for every new connection.")
        #expect(first.first == emergency && again.first == emergency)
        #expect(first.contains { $0.contains(LLf("key %@", "SHA256:synthetic")) })
        #expect(first.contains(LLf("Method: %@", LL("Key from your SSH agent"))))
        #expect(!again.contains { $0.contains("SHA256") })
        for line in first + again {
            #expect(!line.isEmpty && !line.contains("%") && !line.contains("\n"), "\(line)")
        }
    }

    /// Issue #75: what a login uses is named in the person's language; the
    /// core gives only a code for the kind, and the fingerprint or item.
    @Test func whatALoginUsesIsNamedInEachLanguage() throws {
        let root = ShownText(text: "root", cut: false, suspicious: false)
        func summary(_ kind: String, _ credential: String) -> BindingSummary {
            BindingSummary(access: "a", protocol: .ssh, origin: nil, address: "192.0.2.21", port: 22, account: root,
                           method: "key", credentialKind: kind, credential: credential, unverifiedTarget: false,
                           emergency: false)
        }
        #expect(SSHLoginFlow.credentialText(summary("key", "SHA256:synthetic")) == LLf("key %@", "SHA256:synthetic"))
        #expect(SSHLoginFlow.credentialText(summary("vault", "KeePassXC lab entry")) == "KeePassXC lab entry")
        let polish = try #require(Bundle.module.path(forResource: "pl", ofType: "lproj").flatMap(Bundle.init(path:)))
        let words = ["key %@": "klucz %@", "certificate %@": "certyfikat %@",
                     "Kerberos ticket %@": "bilet Kerberos %@", "slot %@": "miejsce logowania %@"]
        for (en, pl) in words {
            #expect(polish.localizedString(forKey: en, value: "-", table: "Logins") == pl)
        }
    }

    /// Issue #10: the confirmations show the port as plain digits in every
    /// language, and the access entry by its title, never its id.
    @Test func theConfirmationsShowThePortAndTheEntryTitle() {
        let root = ShownText(text: "root", cut: false, suspicious: false)
        let id = "aaaaaaaa-0000-4000-8000-000000002222"
        let binding = BindingSummary(access: id, protocol: .ssh, origin: nil, address: "192.0.2.21", port: 2222, account: root,
                                     method: "password", credentialKind: "vault", credential: "lab / router", unverifiedTarget: false,
                                     emergency: false)
        let lines = SSHLoginFlow.bindingLines(binding, accessName: "SSH as admin")
            + SSHLoginFlow.emergencyLines(target: "192.0.2.21", port: binding.port, account: root, accessName: "SSH as admin", binding: binding)
            + SSHLoginFlow.emergencyLines(target: "192.0.2.21", port: binding.port, account: root, accessName: "SSH as admin", binding: nil)
        let text = lines.joined(separator: "\n")
        #expect(SSHLoginFlow.bindingLines(binding, accessName: "SSH as admin").contains { $0.contains("port 2222") })
        #expect(!text.contains("2,222") && !text.contains("2 222") && !text.contains("2\u{A0}222"))
        #expect(!text.contains(id))
        #expect(lines.filter { $0.contains("SSH as admin") }.count == 3)
    }

    /// ADR 0028: a slot's password goes to SSH, web and RDP entries, so
    /// the first-use screen names the protocol, and for a web entry the
    /// address with its scheme, before the target. The emergency screen
    /// shows the same lines on the first use.
    @Test func theConfirmationNamesTheProtocolAndTheWebAddress() {
        let ops = ShownText(text: "ops", cut: false, suspicious: false)
        let web = BindingSummary(access: "panel", protocol: .web, origin: "https://srv-desk.example.com:8443",
                                 address: "srv-desk.example.com", port: 8443, account: ops, method: "password",
                                 credentialKind: "vault", credential: "vaultwarden / item", unverifiedTarget: false, emergency: false)
        let rdp = BindingSummary(access: "desktop", protocol: .rdp, origin: nil, address: "srv-desk.example.com",
                                 port: 3389, account: ops, method: "password", credentialKind: "vault", credential: "vaultwarden / item",
                                 unverifiedTarget: false, emergency: false)
        let webLines = SSHLoginFlow.bindingLines(web, accessName: "Panel")
        let webTarget = SSHLoginFlow.targetLine(address: "srv-desk.example.com", port: 8443, accessName: "Panel")
        let protocolLine = LLf("Protocol: %@", Format.accessProtocol(.web))
        let addressLine = LLf("Web address: %@", "https://srv-desk.example.com:8443")
        let at = { (line: String) in webLines.firstIndex(of: line) ?? -1 }
        #expect(at(protocolLine) >= 0 && at(protocolLine) + 1 == at(addressLine) && at(addressLine) + 1 == at(webTarget))
        let rdpLines = SSHLoginFlow.bindingLines(rdp, accessName: "Desktop")
        #expect(rdpLines.contains(LLf("Protocol: %@", Format.accessProtocol(.rdp))))
        #expect(!rdpLines.contains { $0.contains("https://") })
        let emergency = SSHLoginFlow.emergencyLines(target: "srv-desk.example.com", port: 8443, account: ops,
                                                    accessName: "Panel", binding: web)
        #expect(emergency.contains(protocolLine) && emergency.contains(addressLine))
        for line in webLines + rdpLines + emergency {
            #expect(!line.isEmpty && !line.contains("%") && !line.contains("\n"), "\(line)")
        }
    }

    /// Issue #4: every use shows the port, the facts come in the binding
    /// screen's order on both screens, and the screen says once that each
    /// new connection asks.
    @Test func theEmergencyScreenShowsThePortAndTheBindingOrder() {
        let root = ShownText(text: "root", cut: false, suspicious: false)
        let binding = BindingSummary(access: "break-glass", protocol: .ssh, origin: nil, address: "192.0.2.21", port: 32804, account: root,
                                     method: "password", credentialKind: "vault", credential: "lab / root", unverifiedTarget: false,
                                     emergency: true)
        let first = SSHLoginFlow.emergencyLines(target: "192.0.2.21", port: 32804, account: root, accessName: "Break-glass",
                                                binding: binding)
        let again = SSHLoginFlow.emergencyLines(target: "192.0.2.21", port: 32804, account: root, accessName: "Break-glass",
                                                binding: nil)
        let target = SSHLoginFlow.targetLine(address: "192.0.2.21", port: 32804, accessName: "Break-glass")
        #expect(again.contains(target) && first.contains(target))
        #expect(target.contains("32804"))
        // The same order as the binding screen, which starts with its
        // emergency mark.
        let facts = { (lines: [String]) in
            lines.filter { [LLf("Account: %@", "root"), LLf("Method: %@", LL("Password")), LLf("Uses: %@", "lab / root"), target].contains($0) }
        }
        let binding0 = SSHLoginFlow.bindingLines(binding, accessName: "Break-glass")
        #expect(facts(first) == facts(binding0) && facts(first).count == 4)
        #expect(facts(again) == [LLf("Account: %@", "root"), target])
        let asks = LL("This login is for emergencies. Leyline never uses it by itself, and asks for every new connection.")
        #expect(first.filter { $0 == asks }.count == 1)
        #expect(!(first + again).contains {
            $0 != asks && ($0.contains("every new connection") || $0.contains("każdym nowym połączeniu"))
        })
    }

    @Test func vaultNamesSayWhichVault() {
        #expect(SSHLoginFlow.vaultName("kdbx:own").contains("own"))
        #expect(SSHLoginFlow.vaultName("vaultwarden:team").contains("team"))
        #expect(SSHLoginFlow.vaultName("vaultwarden") == LL("Vaultwarden"))
    }

    /// Untrusted names are made safe, and flagged when they hide text.
    @Test func suspiciousNamesAreFlagged() {
        let plain = SSHLoginFlow.shown(ShownText(text: "ops", cut: false, suspicious: false))
        #expect(plain == "ops")
        let flagged = SSHLoginFlow.shown(ShownText(text: "op\u{202E}s", cut: true, suspicious: true))
        #expect(!flagged.contains("\u{202E}"))
        #expect(flagged.contains("…"))
        #expect(flagged.count > plain.count + 5)
    }

    private func entry(_ id: String, user: String?, deleted: Bool = false) -> PickerEntry {
        PickerEntry(vault: "kdbx:own", id: id, title: ShownText(text: "router \(id)", cut: false, suspicious: false),
                    user: user.map { ShownText(text: $0, cut: false, suspicious: false) }, urls: [],
                    deleted: deleted, secretFields: ["Password"])
    }

    /// A vault entry is used with its own user name only, and the picker
    /// lists emergency accounts apart and never remembers them.
    @Test func thePickerKeepsEntriesWithTheirOwnUserName() {
        let model = PickerModel(popup: NSPopUpButton(), user: NSTextField(), password: NSSecureTextField(),
                                remember: NSButton(checkboxWithTitle: "", target: nil, action: nil))
        let results = PickerResults(entries: [entry("1", user: "ops"), entry("2", user: "old", deleted: true)],
                                    emergency: [entry("3", user: "breakglass")])
        model.fill(results: results, keys: [], locked: ["vaultwarden"])
        // The first usable row is chosen: the first entry, with its user.
        #expect(model.selected == .entry(entry("1", user: "ops"), emergency: false))
        #expect(model.user.stringValue == "ops")
        #expect(!model.user.isEnabled)
        #expect(model.remember.isEnabled)
        #expect(!model.password.isEnabled)
        // Headers are not choices; the deleted entry is shown but disabled.
        let titles = model.popup.itemArray.map(\.title)
        #expect(titles.contains(LL("Emergency access")))
        #expect(titles.contains(LL("Locked vaults")))
        let deleted = model.popup.itemArray.first { $0.title.contains("router 2") }
        #expect(deleted?.isEnabled == false)
        // An emergency account cannot be remembered.
        let emergencyRow = model.rows.firstIndex { $0 == .entry(entry("3", user: "breakglass"), emergency: true) }!
        model.popup.selectItem(at: emergencyRow)
        model.choiceChanged(nil)
        #expect(!model.remember.isEnabled)
        #expect(model.rememberNote.stringValue == LL("Emergency access is never remembered."))
        // Typing by hand: the user name is the person's, the password field
        // opens only for the one typed row, and is emptied when left.
        let typedHere = model.rows.firstIndex { $0 == .typedHere }!
        model.popup.selectItem(at: typedHere)
        model.choiceChanged(nil)
        #expect(model.user.isEnabled && model.password.isEnabled)
        #expect(model.rememberNote.stringValue == LL("A typed password is used for this connection only and never saved."))
        model.password.stringValue = "fake-typed"
        model.popup.selectItem(at: model.rows.firstIndex { $0 == .entry(entry("1", user: "ops"), emergency: false) }!)
        model.choiceChanged(nil)
        #expect(!model.password.isEnabled)
        #expect(model.password.stringValue.isEmpty)
    }

    /// Issue #89: one way to type a password, after a separator and with
    /// no header; with nothing else to choose it is the only row, and focus
    /// goes to the user name, then the password.
    @Test func thePickerOffersOnePasswordRow() {
        let model = PickerModel(popup: NSPopUpButton(), user: NSTextField(), password: NSSecureTextField(),
                                remember: NSButton(checkboxWithTitle: "", target: nil, action: nil))
        model.fill(results: PickerResults(entries: [], emergency: []), keys: [], locked: [])
        #expect(model.rows == [.typedHere])
        #expect(model.popup.itemArray.map(\.title) == [LL("Type a password")])
        #expect(model.firstField(search: nil) === model.user)
        model.user.stringValue = "alice"
        #expect(model.firstField(search: nil) === model.password)
        #expect(!model.remember.isEnabled)
        // With other rows, a separator comes before it, never a header.
        model.fill(results: PickerResults(entries: [entry("1", user: "ops")], emergency: []), keys: [], locked: [])
        #expect(model.popup.itemArray.last?.title == LL("Type a password"))
        #expect(model.popup.itemArray.dropLast().last?.isSeparatorItem == true)
        #expect(model.rows.filter { $0 == .typedHere }.count == 1)
    }

    /// Issue #94 and #89: the picker says where keys come from when the
    /// agent offers none, and names emergency access only when it lists
    /// some.
    @Test func thePickerSaysWhereKeysComeFrom() {
        let none = SSHLoginFlow.pickerInfo(reason: "person-asked", accessName: "SSH", emergencyListed: false, ssh: true,
                                           agentKeys: [], agent: .available)
        #expect(none.contains(SSHLoginFlow.agentText(.available)))
        #expect(none.contains("ssh-add") && none.contains("~/.ssh/config"))
        #expect(!none.contains(LL("Emergency access is listed apart.")))
        let listed = SSHLoginFlow.pickerInfo(reason: "person-asked", accessName: "SSH", emergencyListed: true, ssh: true,
                                             agentKeys: [], agent: .none)
        #expect(listed.contains(LL("Emergency access is listed apart.")))
        #expect(listed.contains(SSHLoginFlow.agentText(.none)))
        // A web or RDP picker says nothing about SSH keys.
        let web = SSHLoginFlow.pickerInfo(reason: "nothing-to-use", accessName: "Web", emergencyListed: false, ssh: false,
                                          agentKeys: [], agent: .available)
        #expect(!web.contains("ssh-add"))
        for agent in [SSHLoginFlow.AgentState.none, .unusable, .available] {
            #expect(SSHLoginFlow.agentText(agent) != SSHLoginFlow.agentText(.available) || agent == .available)
        }
    }

    /// Issue #10: VoiceOver could choose a section header, and Connect then
    /// cancelled without a word. Headers are disabled, and a header that is
    /// selected anyway gives way to the next usable row.
    @Test func pickerHeadersAreNeverTheChoice() {
        let model = PickerModel(popup: NSPopUpButton(), user: NSTextField(), password: NSSecureTextField(),
                                remember: NSButton(checkboxWithTitle: "", target: nil, action: nil))
        let results = PickerResults(entries: [entry("1", user: "ops")], emergency: [entry("3", user: "breakglass")])
        model.fill(results: results, keys: [], locked: [])
        // Two headers and the separator before the typed password.
        let headers = model.rows.indices.filter { model.rows[$0] == nil }
        #expect(headers.count == 3)
        for index in headers {
            #expect(model.popup.item(at: index)?.isEnabled == false)
            model.popup.selectItem(at: index)
            model.choiceChanged(nil)
            #expect(model.selected != nil)
        }
        // The emergency header gives way to the emergency entry below it.
        model.popup.selectItem(at: headers[1])
        model.choiceChanged(nil)
        #expect(model.selected == .entry(entry("3", user: "breakglass"), emergency: true))
    }
}

/// Log In As…, the emergency refusal, the picker's layout.
@MainActor
@Suite struct LogInAsTests {
    /// The refusal names a command that exists, without a doubled full stop
    /// after the ellipsis, in EN and PL.
    @Test func theEmergencyRefusalNamesTheRealCommand() {
        let text = SSHLoginFlow.refusalText("emergency-never-automatic")
        #expect(text.contains(LL("Log In As…")))
        #expect(!text.contains("…."))
    }

    /// The person-initiated picker has its own words.
    @Test func thePickerOnRequestHasItsOwnText() {
        #expect(SSHLoginFlow.pickerCodes.contains("person-asked"))
        #expect(!SSHLoginFlow.pickerText("person-asked").contains("(person-asked)"))
    }

    /// The picker's grid is as wide as its longest label needs, so the PL
    /// "Nazwa użytkownika:" is not clipped.
    @Test func thePickerGridFitsLongLabels() {
        let field = NSTextField(string: "")
        field.widthAnchor.constraint(greaterThanOrEqualToConstant: 320).isActive = true
        let long = "Nazwa użytkownika bardzo długa etykieta:"
        let grid = SSHLoginFlow.labelledGrid([("Szukaj:", NSTextField(string: "")), (long, field), (nil, NSButton(checkboxWithTitle: "Zapamiętaj", target: nil, action: nil))])
        let label = NSTextField(labelWithString: long)
        #expect(grid.frame.width >= label.fittingSize.width + 320)
        grid.layoutSubtreeIfNeeded()
        let drawn = grid.cell(atColumnIndex: 0, rowIndex: 1).contentView
        #expect((drawn?.frame.width ?? 0) >= label.fittingSize.width - 0.5)
    }
}

/// The automatic lock stepper's value.
@MainActor
@Suite struct LockMinutesTests {
    @Test func theStepperReadsTheMinutesShown() {
        let model = SettingsModel()
        model.minutesText = "30"
        #expect(model.lockMinutes == 30)
        model.minutesText = "0"
        #expect(model.lockMinutes == Int(LoginsHub.autoLockMinutes))
        #expect(SettingsModel.lockMinutesRange == 1...240)
    }
}

/// Polish text of the logins screens, read from its catalogue.
@Suite struct LoginsCatalogueTests {
    @Test func everyStringHasPolish() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Leyline/Resources/Logins.xcstrings")
        let catalogue = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let strings = catalogue?["strings"] as? [String: [String: Any]] ?? [:]
        #expect(strings.count > 50)
        for (key, entry) in strings {
            let pl = ((entry["localizations"] as? [String: Any])?["pl"] as? [String: Any])?["stringUnit"] as? [String: Any]
            let value = pl?["value"] as? String ?? ""
            #expect(!value.isEmpty, "\(key)")
            // The same format arguments in both languages.
            let args = { (s: String) in s.matches(of: /%(\d\$)?[@d]/).count }
            #expect(args(key) == args(value), "\(key)")
        }
        // The glossary's terms: the picker is "Wybierz logowanie…".
        let polish = strings.values.compactMap {
            ((($0["localizations"] as? [String: Any])?["pl"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
        }
        #expect(polish.contains { $0.hasPrefix("Wybierz logowanie…") })
        #expect(polish.contains("Dostęp awaryjny"))
        // No doubled full stop after an ellipsis, and the
        // emergency refusal names the command as the menu does.
        #expect(!polish.contains { $0.contains("….") }, "a doubled full stop")
        #expect(!strings.keys.contains { $0.contains("….") }, "a doubled full stop")
        #expect(polish.contains { $0.contains("Sesja › Wybierz logowanie…") })
    }
}
