import AppKit
import LeylineKit
import LeylineTerminal

/// The Debug bridge's actions for the SSH tab (scripts/ui.sh, ssh-*).
/// Release builds contain none of it.
///
/// `ssh-type` sends text to the session as if typed, so a test can type a
/// synthetic password at OpenSSH's prompt. Its text is never written to the
/// bridge's log. `ssh-screen` writes the visible screen to the log, so a
/// Debug build must not be used for real sessions.
@MainActor
enum SSHDebug {
    #if DEBUG
    static func handle(_ action: String, _ info: [String: String], request id: String, main: MainWindowController) -> Bool {
        let log = { (text: String) in DebugBridge.log(text, request: id) }
        switch action {
        case "ssh-open", "ssh-log-in-as":
            // ssh-log-in-as: as the entry's Log In As… in the sidebar's
            // context menu.
            guard let w = main.currentWorkspace else { log("error no workspace"); return true }
            main.openAccess(w, file: info["file"] ?? "", accessID: info["access"] ?? "", logInAs: action == "ssh-log-in-as")
            log(action == "ssh-log-in-as" ? "ssh log in as asked" : "ssh open asked")
        case "sidebar-open":
            // As Return on a selected row: select it, then open it.
            guard main.sidebar.select(objectID: info["id_value"] ?? "") else { log("error no tree item"); return true }
            main.sidebar.openSelectedRow()
            log("sidebar open asked")
        case "ssh-login":
            guard let form = SSHDebugHooks.loginForm else { log("error no login form"); return true }
            if let user = info["user"] { form.user.stringValue = user }
            if let index = info["method"].flatMap(Int.init), index < form.method.numberOfItems { form.method.selectItem(at: index) }
            log("ssh login form user=\(form.user.stringValue.debugDescription) methods=\(form.method.itemTitles) selected=\(form.method.indexOfSelectedItem) selectedTitle=\((form.method.titleOfSelectedItem ?? "-").debugDescription)")
        case "logins-lock":
            // As a screen lock: every vault locks, typed passwords and the
            // web tabs' HTTP logins are forgotten.
            LoginsHub.shared.lockAll(.screenLocked)
            log("logins lock asked")
        case "logins-picker":
            // Chooses a row of the open picker: `typed-here` (with
            // `password`, never logged), `key:<fingerprint>`,
            // `entry:<id>` or `unlock:<vault>`; and the user name.
            guard let picker = SSHDebugHooks.picker else { log("error no picker"); return true }
            let wanted = info["row"] ?? ""
            let index = picker.rows.firstIndex { row in
                switch row {
                case .typedHere?: wanted == "typed-here"
                case let .key(key)?: wanted == "key:\(key.fingerprint)"
                case let .entry(entry, _)?: wanted == "entry:\(entry.id)"
                case let .unlock(vault)?: wanted == "unlock:\(vault)"
                case nil: false
                }
            }
            if let index {
                picker.popup.selectItem(at: index)
                picker.choiceChanged(nil)
            } else if !wanted.isEmpty {
                log("error no picker row \(wanted)")
                return true
            }
            if let user = info["user"], picker.user.isEnabled { picker.user.stringValue = user }
            if let password = info["password"], picker.password.isEnabled { picker.password.stringValue = password }
            // Text set here sends no change to the field's delegate.
            picker.update()
            let focus = (picker.popup.window?.firstResponder as? NSView).map(Self.focusName) ?? "-"
            log("logins picker rows=\(picker.popup.itemTitles.map(\.debugDescription)) selected=\((picker.popup.titleOfSelectedItem ?? "-").debugDescription) user=\(picker.user.stringValue.debugDescription) remember=\(!picker.remember.isHidden) connect=\(picker.connect?.isEnabled ?? false) note=\(picker.rememberNote.stringValue.debugDescription) focus=\(focus)")
        case "ssh-state":
            guard let s = main.selectedSession else { log("error the selected tab is not a session"); return true }
            // The sidebar's width changes the terminal's size, so the UI
            // loop pins it at launch and checks it here.
            let sidebar = sidebarWidth(below: s.view.window?.contentView).map { String(Int($0.rounded())) } ?? "-"
            log("ssh \(s.debugState) size=\(s.engine.cols)x\(s.engine.rows) sidebar=\(sidebar) bar=\(s.view.accessibilityLabel()?.debugDescription ?? "-")")
        case "ssh-type":
            guard let s = main.selectedSession else { log("error the selected tab is not a session"); return true }
            s.terminal.send(Array((info["value"] ?? "").utf8))
            log("ssh typed")
        case "ssh-key":
            guard let s = main.selectedSession else { log("error the selected tab is not a session"); return true }
            let name = info["value"] ?? ""
            if name.hasPrefix("ctrl-"), let letter = name.last {
                s.terminal.send(s.terminal.controlBytes(letter))
            } else if let key = TerminalView.SpecialKey(rawValue: name) {
                s.terminal.send(s.terminal.bytes(for: key))
            } else {
                log("error unknown key \(name)")
                return true
            }
            log("ssh key \(name)")
        case "ssh-screen":
            guard let s = main.selectedSession else { log("error the selected tab is not a session"); return true }
            let screen = s.engine.screenText().split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.replacingOccurrences(of: " +$", with: "", options: .regularExpression) }
                .filter { !$0.isEmpty }
            log("ssh screen \(screen.map(\.debugDescription).joined(separator: " | "))")
        case "ssh-resize":
            guard let window = main.window, let width = Double(info["width"] ?? ""), let height = Double(info["height"] ?? "") else {
                log("error width and height")
                return true
            }
            window.setContentSize(NSSize(width: width, height: height))
            window.contentView?.layoutSubtreeIfNeeded()
            if let s = main.selectedSession { log("ssh resized size=\(s.engine.cols)x\(s.engine.rows)") } else { log("ssh resized") }
        case "ssh-disconnect":
            main.disconnectSession(nil)
            log("ssh disconnect asked")
        case "ssh-reconnect":
            main.reconnectSession(nil)
            log("ssh reconnect asked")
        case "ssh-tab-log-in-as":
            // As Session › Log In As… on the selected tab.
            main.logInAsSession(nil)
            log("ssh tab log in as asked")
        case "sessions":
            let iso = ISO8601DateFormatter()
            let lines = SSHLocal.sessionLog.records.map {
                "start=\(iso.string(from: $0.start)) end=\($0.end.map { iso.string(from: $0) } ?? "-") resource=\($0.resourceID) access=\($0.accessID) account=\($0.account) method=\($0.method.rawValue) key=\($0.keyFingerprint ?? "-") emergency=\($0.emergency) result=\($0.result ?? "-")"
            }
            log("sessions count=\(lines.count)")
            for line in lines { log("session \(line)") }
            log("sessions done")
        default:
            return false
        }
        return true
    }

    /// The accessibility identifier of the focused field. A text field's
    /// editor is its field editor, an NSTextView inside it.
    static func focusName(_ view: NSView) -> String {
        var current: NSView? = view
        while let v = current {
            let id = v.accessibilityIdentifier()
            if !id.isEmpty { return id }
            if let editor = v as? NSTextView, let field = editor.delegate as? NSView {
                current = field
                continue
            }
            current = v.superview
        }
        return "-"
    }

    /// The width of the first pane of the split view that the main window
    /// saves as `LeylineMainSplit`, the sidebar, found at or below `view`.
    static func sidebarWidth(below view: NSView?) -> CGFloat? {
        guard let view else { return nil }
        if let split = view as? NSSplitView, split.autosaveName == "LeylineMainSplit" {
            return split.arrangedSubviews.first?.frame.width
        }
        for child in view.subviews {
            if let width = sidebarWidth(below: child) { return width }
        }
        return nil
    }
    #else
    static func handle(_ action: String, _ info: [String: String], request id: String, main: MainWindowController) -> Bool { false }
    #endif
}
