import AppKit
import LeylineKit
import WebKit

/// The Debug bridge's actions for the web tab (scripts/ui.sh, web-*).
/// Release builds contain none of it.
///
/// `web-js` runs a script in the page, as the page's own script would, and
/// writes its result to the bridge's log, so a Debug build must not be used
/// for real panels. `web-login` fills in the HTTP login form; the password
/// is never written to the log. `web-focus` focuses a field as a click
/// would, in the top-level page or a frame; `web-fill-here` and
/// `web-log-in-as` run Session › Fill Here and Log In As…; `web-fill-state`
/// says what the fill did on this connection, never a value.
@MainActor
enum WebDebug {
    #if DEBUG
    static func handle(_ action: String, _ info: [String: String], request id: String, main: MainWindowController) -> Bool {
        let log = { (text: String) in DebugBridge.log(text, request: id) }
        guard action.hasPrefix("web-") else { return false }
        if action == "web-stores-remove" {
            removeStores(log: log)
            return true
        }
        if action == "web-new-tab" {
            // Session › Open in New Tab, as the menu item runs it.
            main.openAccessInNewTab(nil)
            log("web new tab asked tabs=\(main.tabs.count)")
            return true
        }
        guard let web = main.selectedWeb else { log("error the selected tab is not a web session"); return true }
        switch action {
        case "web-state":
            log("web \(web.debugState) panel=\(web.debugPanel.debugDescription) message=\(web.debugMessage.debugDescription)")
        case "web-consent":
            web.debugPressPanel()
            log("web panel pressed")
        case "web-reload":
            main.reconnectSession(nil)
            log("web reload asked")
        case "web-back":
            main.webBack(nil)
            log("web back asked")
        case "web-js":
            guard let view = web.webView else { log("error no page"); return true }
            Task {
                do {
                    let result = try await view.callAsyncJavaScript(info["value"] ?? "", contentWorld: .page)
                    log("web js result=\(String(describing: result ?? "nil").debugDescription)")
                } catch {
                    log("web js error=\(error.localizedDescription.debugDescription)")
                }
            }
        case "web-login":
            guard let form = WebDebugHooks.loginForm else { log("error no login form"); return true }
            if let user = info["user"] { form.user.stringValue = user }
            if let password = info["password"] { form.password.stringValue = password }
            log("web login form user=\(form.user.stringValue.debugDescription) password-set=\(!form.password.stringValue.isEmpty)")
        case "web-fill-state":
            log("web fill \(web.filler.debugState)")
        case "web-fill-here":
            main.fillHereInSession(nil)
            log("web fill here asked")
        case "web-log-in-as":
            main.logInAsSession(nil)
            log("web log in as asked")
        case "web-focus":
            focus(info["value"] ?? "", child: info["frame"] == "child", web: web, log: log)
        case "web-paste":
            paste(info["value"] ?? "", focus: info["focus"] ?? "", web: web, log: log)
        default:
            log("error unknown action \(action)")
        }
        return true
    }

    /// Pastes text with ⌘V as a person does: through the main menu's key
    /// equivalents, which is how AppKit reaches the web view (prototype 4).
    /// The pasteboard's contents are put back afterwards.
    private static func paste(_ text: String, focus: String, web: WebTabController, log: @escaping (String) -> Void) {
        guard let view = web.webView, let window = view.window else { log("error no page"); return }
        // A page has focus only in the key window, and a window is key only in
        // the active app, as when a person types. So this activates the app
        // even in a GUI loop; only ui-web.sh reaches it (web-paste).
        NSApp.activate()
        AppActivation.show(window)
        window.makeFirstResponder(view)
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            _ = try? await view.callAsyncJavaScript("document.getElementById(id).focus()", arguments: ["id": focus], contentWorld: .page)
            let board = NSPasteboard.general
            let saved = (board.pasteboardItems ?? []).map { item -> NSPasteboardItem in
                let copy = NSPasteboardItem()
                for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
                return copy
            }
            board.clearContents()
            board.setString(text, forType: .string)
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                         context: nil, characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9)
            let keyWindow = window.isKeyWindow
            let handled = event.map { NSApp.mainMenu?.performKeyEquivalent(with: $0) ?? false } ?? false
            try? await Task.sleep(for: .milliseconds(500))
            board.clearContents()
            if !saved.isEmpty { board.writeObjects(saved) }
            log("web paste menu-handled=\(handled) key-window=\(keyWindow) active=\(NSApp.isActive)")
        }
    }

    /// Focuses a field by its id as a click would: the window is made key,
    /// so the page gets the focus event that Fill Here needs.
    private static func focus(_ id: String, child: Bool, web: WebTabController, log: @escaping (String) -> Void) {
        guard let view = web.webView, let window = view.window else { log("error no page"); return }
        let frame = child ? web.filler.childFrames.last : nil
        if child && frame == nil { log("error no frame"); return }
        // The page gets the focus event only in the key window, which needs
        // the active app. It activates the app even in a GUI loop; only
        // ui-web.sh reaches it (web-focus).
        NSApp.activate()
        AppActivation.show(window)
        window.makeFirstResponder(view)
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            let script = "const e = document.getElementById(id); if (!e) return false; e.focus(); return document.activeElement === e;"
            let focused = (try? await view.callAsyncJavaScript(script, arguments: ["id": id], in: frame, contentWorld: .page)) as? Bool ?? false
            try? await Task.sleep(for: .milliseconds(300))
            log("web focus id=\(id) child=\(child) focused=\(focused) key-window=\(window.isKeyWindow)")
        }
    }

    /// Removes the stores that this run used: a test's own stores only.
    private static func removeStores(log: @escaping (String) -> Void) {
        let ids = WebLocal.usedStores
        Task {
            var removed = 0
            for id in ids {
                for _ in 0..<30 {
                    do {
                        try await WKWebsiteDataStore.remove(forIdentifier: id)
                        removed += 1
                        break
                    } catch {
                        // In use until its web views are gone (prototype 4, G6d).
                        try? await Task.sleep(for: .milliseconds(500))
                    }
                }
            }
            log("web stores removed=\(removed) of=\(ids.count)")
        }
    }
    #else
    static func handle(_ action: String, _ info: [String: String], request id: String, main: MainWindowController) -> Bool { false }
    #endif
}

#if DEBUG
extension WebTabController {
    var debugPanel: String {
        guard let panel = view.subviews.first(where: { $0.accessibilityIdentifier() == "web.panel" }), !panel.isHidden else { return "-" }
        return panel.accessibilityLabel() ?? "-"
    }

    var debugMessage: String {
        guard let label = findLabel("web.message", in: view), label.superview?.isHidden == false else { return "-" }
        return label.stringValue
    }

    func debugPressPanel() {
        guard let button = findButton("web.panel.button", in: view), !button.isHidden else { return }
        button.performClick(nil)
    }

    private func findLabel(_ id: String, in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.accessibilityIdentifier() == id { return field }
        for sub in view.subviews { if let found = findLabel(id, in: sub) { return found } }
        return nil
    }

    private func findButton(_ id: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.accessibilityIdentifier() == id { return button }
        for sub in view.subviews { if let found = findButton(id, in: sub) { return found } }
        return nil
    }
}
#endif
