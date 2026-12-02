import AppKit

/// `--snapshot <folder>`: a check for development. It draws the app's own
/// windows into PNG files in several appearances, lists text that does not fit,
/// and quits. It renders the app's views itself and does not capture the screen,
/// so it needs no screen recording permission and sees nothing outside the app.
@MainActor
enum Snapshot {
    static func run(into folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Task { @MainActor in
            guard let main = AppState.shared.main, let window = main.window else { return }
            window.setContentSize(NSSize(width: 1280, height: 800))
            await pause()
            let appearances: [(String, NSAppearance.Name)] = [
                ("light", .aqua), ("dark", .darkAqua),
                ("contrast-light", .accessibilityHighContrastAqua), ("contrast-dark", .accessibilityHighContrastDarkAqua),
            ]
            // The default window, then the same window with the right panel open.
            for (name, appearance) in appearances {
                NSApp.appearance = NSAppearance(named: appearance)
                await pause()
                render(window, folder, "default-\(name)")
            }
            main.showRightPanel(.info)
            await pause(0.8)
            for (name, appearance) in appearances.prefix(2) {
                NSApp.appearance = NSAppearance(named: appearance)
                await pause()
                render(window, folder, "default-panel-\(name)")
            }
            main.toggleRightPanel(nil)
            await pause(0.8)
            NSApp.appearance = NSAppearance(named: .aqua)

            main.openMoreDemoTabs()
            await pause()
            render(window, folder, "split")
            main.showRightPanel(.info)
            await pause(0.8)
            render(window, folder, "info-panel")
            report(window, "main window with Info")

            main.showRightPanel(.claude)
            await pause(0.8)
            render(window, folder, "claude-panel")
            report(window, "main window with Claude")

            NSApp.appearance = NSAppearance(named: .darkAqua)
            await pause()
            render(window, folder, "claude-panel-dark")
            NSApp.appearance = NSAppearance(named: .aqua)

            if let r = MockData.resourceNamed("router01") {
                main.askClaude(for: r, from: main.area.allTabs.first { $0.isTerminal })
                await pause(1)
                if let sheet = window.attachedSheet { render(sheet, folder, "sheet-ask-claude"); window.endSheet(sheet) }
            }
            await pause(0.5)
            main.reviewPlan(nil)
            await pause(1)
            if let sheet = window.attachedSheet { render(sheet, folder, "sheet-plan"); window.endSheet(sheet) }
            await pause(0.5)

            AppState.shared.open(.document("proc-peer"))
            await pause()
            render(window, folder, "reading")

            AppState.shared.openOverview(spaceID: "11111111-1111-4111-8111-111111111102", locationID: nil)
            await pause(0.8)
            render(window, folder, "overview-light")
            NSApp.appearance = NSAppearance(named: .darkAqua)
            await pause()
            render(window, folder, "overview-dark")
            NSApp.appearance = NSAppearance(named: .aqua)
            await pause()

            main.toggleReadingLayout(nil)
            await pause(0.8)
            render(window, folder, "reading-layout")
            main.toggleReadingLayout(nil)
            await pause(0.8)

            window.setContentSize(NSSize(width: 820, height: 560))
            await pause()
            render(window, folder, "narrow")
            report(window, "narrow main window")

            CommandPalette.shared.show()
            await pause()
            if let palette = NSApp.windows.first(where: { $0 is NSPanel && $0.isVisible }) { render(palette, folder, "palette") }

            print("snapshot: done, files in \(folder.path)")
            NSApp.terminate(nil)
        }
    }

    private static func pause(_ seconds: Double = 0.5) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private static func render(_ window: NSWindow, _ folder: URL, _ name: String) {
        guard let view = window.contentView?.superview ?? window.contentView else { return }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        let url = folder.appendingPathComponent("\(name).png")
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    /// Lists single-line AppKit text that is cut off. SwiftUI text is not covered.
    private static func report(_ window: NSWindow, _ label: String) {
        var found: [String] = []
        func walk(_ v: NSView) {
            guard !v.isHidden, v.alphaValue > 0 else { return }
            if let t = v as? NSTextField, !(t.cell?.wraps ?? false), !t.stringValue.isEmpty,
               t.intrinsicContentSize.width > t.bounds.width + 1, t.bounds.width > 0, !t.visibleRect.isEmpty {
                found.append("text \"\(t.stringValue)\" needs \(Int(t.intrinsicContentSize.width)) pt, has \(Int(t.bounds.width))")
            } else if let b = v as? NSButton, !b.title.isEmpty, b.intrinsicContentSize.width > b.bounds.width + 1, b.bounds.width > 0, !b.visibleRect.isEmpty {
                found.append("button \"\(b.title)\" needs \(Int(b.intrinsicContentSize.width)) pt, has \(Int(b.bounds.width))")
            }
            if v.hasAmbiguousLayout, !String(describing: type(of: v)).hasPrefix("_") { found.append("ambiguous layout: \(type(of: v))") }
            v.subviews.forEach(walk)
        }
        if let root = window.contentView { walk(root) }
        print("snapshot: \(label): \(found.count) cut-off or ambiguous item(s)")
        for f in found { print("  - \(f)") }
    }
}

/// `--selftest`: runs menu commands from inside the app and checks the result,
/// then lists the focus order and any menu item that has no target. It stands
/// in for clicking, which needs an accessibility permission from outside.
@MainActor
enum SelfTest {
    static func run() {
        Task { @MainActor in
            var failures = 0
            @MainActor func check(_ ok: Bool, _ what: String) {
                print("selftest: \(ok ? "ok  " : "FAIL") \(what)")
                if !ok { failures += 1 }
            }
            func pause(_ s: Double = 0.4) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
            guard let main = AppState.shared.main, let window = main.window else { return }
            // Walk the main window's responder chain, as the menu bar would when the
            // window is key. This works even when the app was started in the background.
            @MainActor func target(_ action: Selector) -> AnyObject? {
                var r: NSResponder? = window.firstResponder
                while let responder = r {
                    if responder.responds(to: action) { return responder }
                    r = responder.nextResponder
                }
                for other in [window.delegate as AnyObject?, window.windowController, NSApp, NSApp.delegate as AnyObject?] {
                    if let o = other, o.responds(to: action) { return o }
                }
                return nil
            }
            @MainActor func send(_ action: Selector, tag: Int = 0) {
                let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
                item.tag = tag
                NSApp.sendAction(action, to: target(action), from: item)
            }
            window.makeKeyAndOrderFront(nil)
            await pause(0.8)

            check(main.area.panes.count == 1 && main.area.allTabs.count == 1, "the default window shows one session")
            main.openMoreDemoTabs()
            await pause()
            check(main.area.panes.count == 2 && main.area.allTabs.count == 3, "a tab opens beside the first one")
            check(main.split.splitViewItems[2].isCollapsed, "right panel is hidden at start")

            // Every menu item has a target in the main window.
            var missing: [String] = []
            @MainActor func walk(_ menu: NSMenu) {
                for item in menu.items {
                    if let sub = item.submenu { walk(sub); continue }
                    // Text commands act on a focused text view, so they are off without one.
                    guard let action = item.action, ![#selector(NSText.cut(_:)), #selector(NSText.copy(_:)), #selector(NSText.paste(_:)), #selector(NSTextView.performFindPanelAction(_:))].contains(action) else { continue }
                    if item.target == nil && target(action) == nil { missing.append(item.title) }
                }
            }
            if let menu = NSApp.mainMenu { walk(menu) }
            check(missing.isEmpty, "every menu command has a target (missing: \(missing.joined(separator: ", ")))")

            // Tabs
            let first = main.area.panes[0]
            main.area.activePane = first
            send(#selector(SessionWindowController.selectTabByNumber(_:)), tag: 2)
            check(first.selectedIndex == 1, "⌘2 selects the second tab")
            send(#selector(SessionWindowController.selectNextTab(_:)))
            check(first.selectedIndex == 0, "Show Next Tab wraps around")
            send(#selector(SessionWindowController.splitRight(_:)))
            check(main.area.panes.count == 3, "Split Right adds a pane")
            send(#selector(SessionWindowController.moveTabToOtherSide(_:)))
            await pause()
            check(main.area.panes.count == 2, "moving the only tab of a pane removes the empty pane")

            // A tab in its own window and back
            send(#selector(SessionWindowController.moveTabToNewWindow(_:)))
            await pause()
            let detached = AppState.shared.detached.first
            check(detached != nil && detached?.window?.isVisible == true, "Move Tab to New Window opens a window")
            if let d = detached, let tab = d.area.allTabs.first {
                AppState.shared.moveToMainWindow(tab)
                await pause()
                check(TabRegistry.tabs.contains(tab) && tab.window === window, "the tab moves back to the main window")
                check(AppState.shared.detached.isEmpty, "the empty window closes")
            }

            // Right panel: edge, tab, window, edge
            send(#selector(MainWindowController.toggleRightPanel(_:)))
            await pause()
            check(!main.split.splitViewItems[2].isCollapsed, "⌥⌘I shows the right panel")
            send(#selector(MainWindowController.showClaudePanel(_:)))
            check(main.rightPanel.selectedKind == .claude, "⌥⌘2 shows Claude")
            send(#selector(MainWindowController.openPanelAsTab(_:)))
            await pause()
            check(AppState.shared.panels.placement(.claude) == .tab, "Open Panel as Tab")
            send(#selector(MainWindowController.openPanelInNewWindow(_:)))
            await pause()
            check(AppState.shared.panels.placement(.claude) == .window, "Open Panel in New Window")
            AppState.shared.panels.moveToEdge(.claude)
            await pause()
            check(AppState.shared.panels.placement(.claude) == .edge && AppState.shared.panels.claude.view.window === window, "the panel moves back to the edge")

            // Reading layout
            send(#selector(MainWindowController.toggleReadingLayout(_:)))
            await pause(0.8)
            check(main.split.splitViewItems[0].isCollapsed && main.split.splitViewItems[2].isCollapsed, "reading layout hides the sidebar and the right panel")
            send(#selector(MainWindowController.toggleReadingLayout(_:)))
            await pause(0.8)
            check(!main.split.splitViewItems[0].isCollapsed && !main.split.splitViewItems[2].isCollapsed, "reading layout restores both")

            // Overview: a space, then one of its locations in the same tab
            AppState.shared.openOverview(spaceID: "11111111-1111-4111-8111-111111111102", locationID: nil)
            await pause()
            let overviews = { TabRegistry.tabs.filter { if case .overview = $0.content { return true }; return false } }
            check(overviews().count == 1 && main.area.selectedTab?.title.contains("Org A") == true, "selecting a space opens its overview")
            AppState.shared.openOverview(spaceID: "11111111-1111-4111-8111-111111111102", locationID: "11111111-1111-4111-8111-111111111103")
            await pause()
            check(overviews().count == 1 && main.area.selectedTab?.title.contains("Rack") == true, "selecting a location narrows the same overview tab")
            if let o = overviews().first { AppState.shared.moveToNewWindow(o, at: nil) }
            await pause()
            check(overviews().first?.window?.windowController is DetachedWindowController, "an overview can open in its own window")
            if let o = overviews().first { o.pane?.close(o) }
            await pause()

            // Sheets and palette
            main.reviewPlan(nil)
            await pause(0.8)
            check(window.attachedSheet != nil, "Review Plan opens a sheet")
            if let s = window.attachedSheet { window.endSheet(s) }
            await pause()
            CommandPalette.shared.show()
            await pause()
            check(NSApp.windows.contains { $0 is NSPanel && $0.isVisible }, "⌘K opens Open Quickly")
            CommandPalette.shared.toggle()
            await pause()

            // Focus order with Tab, as Full Keyboard Access would follow it
            window.makeKeyAndOrderFront(nil)
            await pause()
            var order: [String] = []
            var v: NSView? = window.initialFirstResponder ?? window.contentView?.nextValidKeyView
            var seen = Set<ObjectIdentifier>()
            while let view = v, !seen.contains(ObjectIdentifier(view)), order.count < 40 {
                seen.insert(ObjectIdentifier(view))
                let name = (view.accessibilityLabel() ?? "").isEmpty ? String(describing: type(of: view)) : view.accessibilityLabel()!
                order.append(name)
                v = view.nextValidKeyView
            }
            print("selftest: focus order (Full Keyboard Access \(NSApp.isFullKeyboardAccessEnabled ? "on" : "off")): \(order.joined(separator: " → "))")

            print("selftest: \(failures == 0 ? "all passed" : "\(failures) failed")")
            NSApp.terminate(nil)
        }
    }
}
